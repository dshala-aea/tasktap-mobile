// dart format width=100
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/icons/app_lucide_icons.dart';
import '../../core/theme/app_palette.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/widgets/widgets.dart';
import '../../data/auth/session_recovery_providers.dart';
import '../../data/auth/unsent_work_counter.dart';
import '../../data/local/app_database.dart';
import '../../data/sync/connectivity_provider.dart';
import '../../data/sync/pending_sync_count_provider.dart';
import '../../data/timbratura/cantiere_timbra_sync_service.dart';
import '../../data/timbratura/sync_queue_repository.dart';
import '../../data/timbratura/work_session_repository.dart' show syncFailedMarker;
import '../../data/sync/sync_service.dart' show appDatabaseProvider;

final syncQueueRepositoryProvider = Provider<SyncQueueRepository>(
  (ref) => SyncQueueRepository(ref.watch(appDatabaseProvider)),
);

final syncQueueProvider = StreamProvider.autoDispose<List<WorkSession>>(
  (ref) => ref.watch(syncQueueRepositoryProvider).watchQueue(),
);

/// Every queue on this phone, recounted whenever the banner's own count moves.
final _queueCountsProvider = FutureProvider.autoDispose<_Counts>((ref) async {
  ref.watch(pendingSyncCountProvider);
  final counter = ref.watch(unsentWorkCounterProvider);
  final siteSync = ref.watch(cantiereTimbraSyncServiceProvider);
  return (work: await counter.count(), office: (await siteSync.heldForOffice()).length);
});

/// [office] is the share of refused site punches no retry will send.
typedef _Counts = ({UnsentWorkBreakdown work, int office});

typedef _Queue = ({String label, int queued, int failed});

/// The queues other than personal punches, which are listed one by one.
List<_Queue> _queuesOf(UnsentWorkBreakdown b, {required int office}) => [
  (label: 'Rapporti', queued: b.queuedReports, failed: b.failedReports),
  (label: 'Ticket', queued: b.pendingTickets - b.failedTickets, failed: b.failedTickets),
  (
    label: 'Allegati dei ticket',
    queued: b.pendingAttachments - b.failedAttachments,
    failed: b.failedAttachments,
  ),
  (label: 'DDT', queued: b.pendingDdtUploads - b.failedDdtUploads, failed: b.failedDdtUploads),
  (
    label: 'Timbrature cantiere',
    queued: b.cantierePunches - b.refusedCantierePunches,
    failed: b.refusedCantierePunches - office,
  ),
  (
    label: 'Timer dei ticket',
    queued: b.ticketTimers - b.refusedTicketTimers,
    failed: b.refusedTicketTimers,
  ),
];

String _stateText(int queued, int failed) => [
  if (queued > 0) '$queued in coda',
  if (failed > 0) failed == 1 ? '1 non inviato' : '$failed non inviati',
].join(', ');

String _kindLabel(String type) => switch (type) {
  'ingresso' => 'Inizio turno',
  'fine' => 'Fine turno',
  'pausa' => 'Pausa',
  'ripresa' => 'Ripresa',
  _ => type,
};

String _two(int n) => n.toString().padLeft(2, '0');

String _when(DateTime t) {
  final l = t.toLocal();
  return '${_two(l.day)}/${_two(l.month)} ${_two(l.hour)}:${_two(l.minute)}';
}

/// "Coda di sincronizzazione": everything this phone still owes the server. Personal punches are
/// listed one by one (in attesa / rifiutata) with delete; the other queues by kind.
///
/// Delete safety — see [SyncQueueRepository.canDelete]: a waiting punch can only be removed when it
/// is the newest waiting one; a refused punch can always be removed. Anything else is refused with a
/// message instead of deleting a chain by surprise.
class SyncQueueScreen extends ConsumerStatefulWidget {
  const SyncQueueScreen({super.key});

  @override
  ConsumerState<SyncQueueScreen> createState() => _SyncQueueScreenState();
}

class _SyncQueueScreenState extends ConsumerState<SyncQueueScreen> {
  bool _retrying = false;

  void _say(String message) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  /// Sends through the same queues as logout's "Invia ora", then recounts: the queues record their
  /// own failures and swallow the errors, so what is left is the only honest result.
  Future<void> _retry() async {
    // All read before the first await: leaving the screen must not cut the send short.
    // The reading only words the answer: the send is attempted either way, since it can be wrong.
    final online = ref.read(connectivityProvider).value ?? true;
    final siteSync = ref.read(cantiereTimbraSyncServiceProvider);
    final flusher = ref.read(unsentWorkFlusherProvider);
    final counter = ref.read(unsentWorkCounterProvider);
    final repository = ref.read(syncQueueRepositoryProvider);
    setState(() => _retrying = true);
    try {
      // The site queue runs here, as a manual sync, and only here: a second, automatic run from
      // the shared flush could send what this one deliberately left waiting.
      try {
        await siteSync.syncNow(manual: true);
      } catch (_) {
        // The recount below reports whatever did not leave.
      }
      await flusher.flush(includeSite: false);
      final counts = (work: await counter.count(), office: (await siteSync.heldForOffice()).length);
      final punches = await repository.getQueue();
      if (mounted) _say(_resultOf(counts, punches, online: online));
    } catch (_) {
      if (mounted) _say('Non è stato possibile controllare l\'esito. Riprova più tardi.');
    } finally {
      if (mounted) {
        ref.invalidate(_queueCountsProvider);
        setState(() => _retrying = false);
      }
    }
  }

  static String _resultOf(_Counts counts, List<WorkSession> punches, {required bool online}) {
    final refusedPunches = punches.where((p) => p.notes == syncFailedMarker).length;
    var queued = punches.length - refusedPunches;
    var failed = 0;
    for (final q in _queuesOf(counts.work, office: counts.office)) {
      queued += q.queued;
      failed += q.failed;
    }
    final office = refusedPunches + counts.office;
    final officeText = switch (office) {
      0 => '',
      1 => ' 1 timbratura rifiutata non viene rinviata: avvisa l\'ufficio.',
      _ => ' $office timbrature rifiutate non vengono rinviate: avvisa l\'ufficio.',
    };
    if (queued + failed > 0) {
      if (!online) return 'Nessuna connessione: tutto resta sul telefono.';
      final stays = queued + failed == 1 ? 'Resta' : 'Restano';
      return 'Non tutto è partito: ${_stateText(queued, failed)}. $stays sul telefono.$officeText';
    }
    if (office > 0) return 'Coda inviata.$officeText';
    // Drafts and recordings are not queued: nothing here sends them.
    final unsent = counts.work.unfinishedDrafts + counts.work.voiceRecordings;
    return unsent > 0 ? 'Coda inviata.' : 'Tutto inviato.';
  }

  Future<void> _delete(WorkSession item, List<WorkSession> queue) async {
    if (!SyncQueueRepository.canDelete(item, queue)) {
      _say('Elimina prima le timbrature successive: questa serve a interpretarle.');
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Eliminare la timbratura?'),
        content: Text(
          '${_kindLabel(item.eventType)} delle ${_when(item.eventTime)} verrà eliminata '
          'dal telefono e non sarà mai inviata.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Annulla')),
          TextButton(onPressed: () => Navigator.of(ctx).pop(true), child: const Text('Elimina')),
        ],
      ),
    );
    if (ok != true) return;
    await ref.read(syncQueueRepositoryProvider).delete(item.id);
  }

  @override
  Widget build(BuildContext context) {
    final punches = ref.watch(syncQueueProvider);
    // Kept alive for the retry's wording.
    ref.watch(connectivityProvider);
    final counts = ref.watch(_queueCountsProvider);
    return Scaffold(
      backgroundColor: context.colors.bg2,
      body: SafeArea(
        child: Column(
          children: [
            const ScreenHeader(title: 'Coda di sincronizzazione', showBack: true),
            Expanded(
              child: punches.isLoading || (counts.isLoading && !counts.hasValue)
                  ? const Center(child: CircularProgressIndicator())
                  : _list(punches, counts),
            ),
          ],
        ),
      ),
    );
  }

  Widget _list(AsyncValue<List<WorkSession>> punches, AsyncValue<_Counts> counts) {
    final items = punches.value ?? const <WorkSession>[];
    final read = counts.hasError ? null : counts.value;
    final breakdown = read?.work;
    final office = read?.office ?? 0;
    final queues = [
      if (breakdown != null)
        for (final q in _queuesOf(breakdown, office: office))
          if (q.queued + q.failed > 0) q,
    ];
    final drafts = breakdown?.unfinishedDrafts ?? 0;
    final recordings = breakdown?.voiceRecordings ?? 0;
    final unreadable = punches.hasError || counts.hasError;
    // Refused punches stay listed, but no retry sends them.
    final sendable =
        unreadable || items.any((p) => p.notes != syncFailedMarker) || queues.isNotEmpty;

    if (!sendable && items.isEmpty && office == 0 && drafts == 0 && recordings == 0) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(AppSpacing.pagePadding),
          child: Text('Niente in attesa di invio', textAlign: TextAlign.center),
        ),
      );
    }

    return ListView(
      padding: const EdgeInsets.all(AppSpacing.pagePadding),
      children: [
        if (unreadable)
          const Padding(
            padding: EdgeInsets.only(bottom: AppSpacing.md),
            child: Text('Impossibile controllare tutta la coda.'),
          ),
        for (final q in queues)
          _KindTile(label: q.label, state: _stateText(q.queued, q.failed), failed: q.failed > 0),
        if (office > 0)
          _KindTile(
            label: 'Uscite cantiere senza ingresso',
            state: '$office ${office == 1 ? 'rifiutata' : 'rifiutate'}: non '
                '${office == 1 ? 'viene rinviata' : 'vengono rinviate'}, avvisa l\'ufficio',
            failed: true,
          ),
        for (final item in items) _QueueTile(item: item, onDelete: () => _delete(item, items)),
        if (drafts > 0)
          _KindTile(
            label: 'Bozze di rapporto',
            state: '$drafts da completare e inviare dal rapporto',
          ),
        if (recordings > 0)
          _KindTile(
            label: 'Registrazioni vocali',
            state: '$recordings da inviare dall\'assistente AI',
          ),
        if (sendable) ...[
          const SizedBox(height: AppSpacing.md),
          FilledButton(
            onPressed: _retrying ? null : _retry,
            child: Text(_retrying ? 'Invio in corso…' : 'Riprova ora'),
          ),
        ],
      ],
    );
  }
}

class _KindTile extends StatelessWidget {
  const _KindTile({required this.label, required this.state, this.failed = false});

  final String label;
  final String state;
  final bool failed;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: ListTile(
        leading: Icon(failed ? LucideIcons.alertTriangle : LucideIcons.clock),
        title: Text(label),
        subtitle: Text(state),
      ),
    );
  }
}

class _QueueTile extends StatelessWidget {
  const _QueueTile({required this.item, required this.onDelete});

  final WorkSession item;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final failed = item.notes == syncFailedMarker;
    final kind = _kindLabel(item.eventType);
    final state = failed ? 'rifiutata: non viene rinviata, avvisa l\'ufficio' : 'in attesa';
    return Card(
      child: ListTile(
        leading: Icon(failed ? LucideIcons.alertTriangle : LucideIcons.clock),
        title: Text('$kind · ${_when(item.eventTime)}'),
        subtitle: Text(state),
        trailing: IconButton(
          tooltip: 'Elimina $kind delle ${_when(item.eventTime)}',
          icon: const Icon(LucideIcons.trash2),
          onPressed: onDelete,
        ),
      ),
    );
  }
}
