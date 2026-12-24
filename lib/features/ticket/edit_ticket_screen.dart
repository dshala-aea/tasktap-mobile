// dart format width=100
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart' show mapEquals;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/time/business_time.dart';
import '../../core/utils/error_message.dart';
import '../../core/widgets/widgets.dart';
import '../../l10n/app_localizations.dart';
import '../../data/local/app_database.dart';
import '../../data/sync/sync_service.dart';
import '../../presentation/providers/schedule_providers.dart';
import '../admin/admin_api_client.dart';
import 'new_ticket_form_state.dart';
import 'steps/step_cliente_sede.dart';
import 'steps/step_dettagli_ticket.dart';

import 'package:tasktap_mobile/core/theme/app_palette.dart';
import 'package:tasktap_mobile/core/theme/app_spacing.dart';

// ══════════════════════════════════════════════════════════════════════════════
// EditTicketScreen
//
// Editing title/description/customer/location/type after a ticket has been
// created — mobile had no way to do this at all: the only PUT the app sent
// was assignTicket's narrow `{assignedUserId}`. This reuses the create
// wizard's own step widgets (StepClienteSede, StepDettagliTicket) rather than
// building a second, parallel form: they are already callback-driven
// (`state` in, `onChanged` out) and know nothing about *why* a value
// changed, only that it did, so pre-filling them from an existing ticket and
// submitting a PUT instead of a POST needs no changes to either widget
// itself.
//
// A 2-step mini-wizard rather than the full 4-step one: Assegnazione (who's
// on it) and Riepilogo (create-and-submit-to-the-outbox) are both
// creation-specific — this screen is not queued offline (see `_onSave`'s own
// note) and status/assignment already have their own controls on ticket
// detail.
// ══════════════════════════════════════════════════════════════════════════════

enum _EditStep { clienteSede, dettagli }

const _kEditSteps = [StepperStep(label: 'Cliente'), StepperStep(label: 'Dettagli')];

class EditTicketScreen extends ConsumerStatefulWidget {
  const EditTicketScreen({super.key, required this.ticketId});

  final String ticketId;

  @override
  ConsumerState<EditTicketScreen> createState() => _EditTicketScreenState();
}

class _EditTicketScreenState extends ConsumerState<EditTicketScreen> {
  _EditStep _step = _EditStep.clienteSede;

  /// Null until the ticket has loaded once; seeded exactly once (see [_seedIfNeeded]) so a later
  /// re-emission of the local Drift mirror (e.g. from a sync landing mid-edit) never overwrites
  /// what the technician has typed.
  NewTicketFormState? _formState;

  /// The record as the form was last seeded from it: what "changed by me" is measured against.
  NewTicketFormState? _seed;
  bool _isSaving = false;

  /// Why the last save was refused as a conflict, shown until the next save.
  String? _conflictNotice;

  late final ProviderSubscription<AsyncValue<Ticket?>> _ticketListener;

  int get _stepIndex => _EditStep.values.indexOf(_step);
  bool get _isLast => _step == _EditStep.dettagli;

  @override
  void initState() {
    super.initState();
    _ticketListener = ref.listenManual(
      ticketByIdProvider(widget.ticketId),
      (previous, next) => next.whenData(_seedIfNeeded),
      fireImmediately: true,
    );
  }

  @override
  void dispose() {
    _ticketListener.close();
    super.dispose();
  }

  void _seedIfNeeded(Ticket? ticket) {
    if (_formState != null || ticket == null) return;
    setState(() => _formState = _seed = _stateOf(ticket));
  }

  static NewTicketFormState _stateOf(Ticket ticket) => NewTicketFormState(
    customerId: ticket.customerId,
    locationId: ticket.locationId,
    // Seeded, so the two reference pickers describe the record instead of denying it: the sync
    // writes `contractId`/`commessaId` onto the local row (`sync_service.dart`).
    contractId: ticket.contractId,
    commessaId: ticket.commessaId,
    // `cantiereId` is deliberately NOT seeded: neither step in this mini-wizard draws a
    // cantiere control, so it would be state nothing reads.
    title: ticket.title,
    description: ticket.description,
    typeId: ticket.typeId,
    statusId: ticket.statusId,
    priority: ticket.priority ?? kDefaultTicketPriority,
    // `Tickets.dueDate` is a CIVIL date (`yyyy-MM-dd` TEXT) — see its doc comment. Parsed back
    // into the `DateTime` the form and the PUT both speak, with no zone conversion.
    dueDate: parseDateOnly(ticket.dueDate),
    technicianNotes: ticket.technicianNotes,
    agentId: ticket.agentId,
    tags: _decodeTags(ticket.tagsJson),
  );

  /// `Tickets.tagsJson`'s own JSON-text storage — see its doc comment for why. `null`/`""` (rows
  /// written before schema 32, or a genuinely tag-less ticket) means no tags, not a parse error.
  static List<String> _decodeTags(String? json) {
    if (json == null || json.isEmpty) return const [];
    final decoded = jsonDecode(json);
    return decoded is List ? decoded.cast<String>() : const [];
  }

  void _onFormChanged(NewTicketFormState newState) {
    setState(() => _formState = newState);
  }

  bool get _canProceed {
    final s = _formState;
    if (s == null) return false;
    return switch (_step) {
      _EditStep.clienteSede => s.customerId != null && s.locationId != null,
      _EditStep.dettagli => s.title != null && s.title!.trim().isNotEmpty && s.typeId != null,
    };
  }

  void _goNext() {
    if (_step == _EditStep.clienteSede) setState(() => _step = _EditStep.dettagli);
  }

  void _goBack() {
    if (_step == _EditStep.dettagli) setState(() => _step = _EditStep.clienteSede);
  }

  /// A direct PUT, not queued through an offline outbox: unlike ticket *creation*
  /// (TicketCreationQueue), a mid-air edit has nothing sensible to show on the ticket list while
  /// it waits — the ticket already exists and is already visible with its old values. Offline or
  /// failure both just surface the error and leave the form filled in, so nothing typed is lost;
  /// the technician retries "Salva" themselves once they have signal.
  Future<void> _onSave() async {
    final s = _formState;
    if (s == null || !_canProceed || _isSaving) return;
    if (s.customerId == null || s.locationId == null || s.title == null || s.typeId == null) {
      return;
    }

    setState(() {
      _isSaving = true;
      _conflictNotice = null;
    });
    try {
      await ref
          .read(adminApiClientProvider)
          .updateTicket(
            widget.ticketId,
            title: s.title,
            description: s.description ?? '',
            customerId: s.customerId,
            locationId: s.locationId,
            typeId: s.typeId,
            priority: s.priority,
            dueDate: s.dueDate,
            technicianNotes: s.technicianNotes,
            agentId: s.agentId,
            tags: s.tags,
            // The one reference this PUT can move. `UpdateTicketRequest` has no `ContractId` and no
            // way to clear a commessa, which is why step 1 draws Contratto read-only and refuses to
            // clear Commessa — see `StepClienteSede.contractEditable`/`commessaClearable`.
            commessaId: s.commessaId,
          );

      // Safe to mirror locally: these are the exact values the server just accepted, not values
      // this client invented — same reasoning _TicketStatusRowState._changeStatus already relies
      // on for its own PUT. Keeps the ticket detail screen current without waiting on a sync.
      final db = ref.read(appDatabaseProvider);
      await (db.update(db.tickets)..where((t) => t.id.equals(widget.ticketId))).write(
        TicketsCompanion(
          title: Value(s.title!),
          description: Value(s.description),
          customerId: Value(s.customerId!),
          locationId: Value(s.locationId!),
          typeId: Value(s.typeId!),
          priority: Value(s.priority),
          dueDate: Value(formatDateOnly(s.dueDate)),
          technicianNotes: Value(s.technicianNotes),
          agentId: Value(s.agentId),
          tagsJson: Value(jsonEncode(s.tags)),
          // Written only when the form holds one. The server applies a commessa set-only
          // (`ApplyFields`: `if (request.CommessaId.HasValue)`), so a null in the form does not mean
          // "the record now has no commessa" — it means "this request said nothing about it".
          // `Value(null)` here would make the local mirror claim a removal the server never made,
          // and the ticket would read as unlinked until the next sync silently put it back.
          commessaId: s.commessaId != null ? Value(s.commessaId) : const Value.absent(),
          updatedAt: Value(DateTime.now().toUtc()),
        ),
      );

      if (!mounted) return;
      showAppToast(context, message: 'Ticket aggiornato', tone: ToastTone.success);
      Navigator.of(context).pop(true);
    } catch (e) {
      // 409: the ticket changed server-side (another technician's edit, a status change, etc).
      // The typed values stay: see [_mergeAfterConflict]. The PUT carries no version token, so
      // saving again is not refused for having been typed against the older record.
      if (e is DioException && e.response?.statusCode == 409) {
        await _mergeAfterConflict(e);
        return;
      }
      if (!mounted) return;
      setState(() => _isSaving = false);
      showAppToast(
        context,
        message: humanErrorMessage(e, azione: 'salvare le modifiche'),
        tone: ToastTone.error,
      );
    }
  }

  /// Pulls the current record and merges it under the form: a field the technician changed keeps
  /// their value, every other field takes the server's — the PUT sends all of them, so keeping the
  /// whole stale form would overwrite a colleague's work on fields nobody here touched.
  Future<void> _mergeAfterConflict(DioException error) async {
    Ticket? ticket;
    try {
      await ref.read(syncProvider.notifier).performSync();
      if (!mounted) return;
      // `performSync` reports failure in its state instead of throwing, and returns at once if
      // another sync is running: only a finished one makes the local row worth merging.
      if (ref.read(syncProvider).status == SyncStatus.done) {
        final db = ref.read(appDatabaseProvider);
        ticket = await (db.select(
          db.tickets,
        )..where((t) => t.id.equals(widget.ticketId))).getSingleOrNull();
      }
    } on Object {
      // No fresh record: the form stays exactly as typed.
    }
    if (!mounted) return;

    var message = humanErrorMessage(error, azione: 'salvare le modifiche');
    if (message.contains('Ricarica')) message = 'Qualcuno ha modificato questo ticket.';

    final seed = _seed!;
    final mine = _formState!;
    final theirs = ticket == null ? null : _stateOf(ticket);
    final (merged, conflicts) = theirs == null
        ? (mine, const <String>[])
        : _merge(seed: seed, mine: mine, theirs: theirs);

    setState(() {
      _isSaving = false;
      _formState = merged;
      _seed = theirs ?? seed;
      _conflictNotice = [
        message,
        if (theirs == null)
          'Le tue modifiche sono ancora qui, ma la versione aggiornata non è stata scaricata: '
              'salvando ora potresti sovrascrivere il lavoro di altri. Riprova quando hai segnale.'
        else
          'Le tue modifiche sono ancora qui: controlla e salva di nuovo.',
        if (conflicts.isNotEmpty)
          'Cambiati anche da altri: ${conflicts.join(', ')}. Salvando vale la tua versione.',
      ].join(' ');
    });
  }

  /// The fields this screen can change, by the name the technician knows them by. Customer, sede and
  /// commessa are one entry: taking half of them from each side could pair a sede with the wrong
  /// customer.
  static Map<String, String> _fields(NewTicketFormState s) => {
    'Cliente e sede': jsonEncode([s.customerId, s.locationId, s.commessaId]),
    'Titolo': s.title ?? '',
    'Descrizione': s.description ?? '',
    'Tipo': '${s.typeId}',
    'Priorità': s.priority,
    'Scadenza': formatDateOnly(s.dueDate) ?? '',
    'Note tecnico': s.technicianNotes ?? '',
    'Riferimento': s.agentId ?? '',
    'Tag': jsonEncode(s.tags),
  };

  static (NewTicketFormState, List<String>) _merge({
    required NewTicketFormState seed,
    required NewTicketFormState mine,
    required NewTicketFormState theirs,
  }) {
    final a = _fields(seed), b = _fields(mine), c = _fields(theirs);
    final changed = {
      for (final k in a.keys)
        if (a[k] != b[k]) k,
    };
    NewTicketFormState from(String field) => changed.contains(field) ? mine : theirs;
    final refs = from('Cliente e sede');
    return (
      NewTicketFormState(
        customerId: refs.customerId,
        locationId: refs.locationId,
        commessaId: refs.commessaId,
        contractId: theirs.contractId,
        statusId: theirs.statusId,
        title: from('Titolo').title,
        description: from('Descrizione').description,
        typeId: from('Tipo').typeId,
        priority: from('Priorità').priority,
        dueDate: from('Scadenza').dueDate,
        technicianNotes: from('Note tecnico').technicianNotes,
        agentId: from('Riferimento').agentId,
        tags: from('Tag').tags,
      ),
      [
        for (final k in changed)
          if (a[k] != c[k] && b[k] != c[k]) k,
      ],
    );
  }

  bool get _isDirty {
    final seed = _seed, s = _formState;
    if (seed == null || s == null) return false;
    return !mapEquals(_fields(seed), _fields(s));
  }

  /// Back goes one step; on the first step it leaves, asking first if something was changed. Ignored
  /// while saving, so a dialog can never swallow the success `pop`.
  Future<void> _onPop(bool didPop, Object? result) async {
    if (didPop || _isSaving) return;
    if (_step == _EditStep.dettagli) {
      _goBack();
      return;
    }
    final leave = await confirmDiscardDialog(context);
    if (leave && mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final s = _formState;
    final l10n = AppLocalizations.of(context)!;
    return PopScope(
      canPop: _step == _EditStep.clienteSede && !_isDirty && !_isSaving,
      onPopInvokedWithResult: _onPop,
      child: Scaffold(
      backgroundColor: context.colors.bg2,
      body: Column(
        children: [
          SafeArea(
            bottom: false,
            child: Column(
              children: [
                ScreenHeader(title: l10n.editTicketTitle, showBack: true),
                if (s != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                      AppSpacing.pagePadding,
                      0,
                      AppSpacing.pagePadding,
                      AppSpacing.base,
                    ),
                    child: AppStepper(
                      steps: _kEditSteps,
                      currentIndex: _stepIndex,
                      onStepSelected: (i) => setState(() => _step = _EditStep.values[i]),
                    ),
                  ),
              ],
            ),
          ),
          if (_conflictNotice != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.pagePadding,
                0,
                AppSpacing.pagePadding,
                AppSpacing.sm,
              ),
              child: Semantics(
                liveRegion: true,
                child: Text(
                  _conflictNotice!,
                  style: TextStyle(fontSize: 13, color: context.colors.amberInk),
                ),
              ),
            ),
          Expanded(
            child: s == null
                ? const Center(child: CircularProgressIndicator())
                : AnimatedSwitcher(
                    duration: MediaQuery.disableAnimationsOf(context)
                        ? Duration.zero
                        : const Duration(milliseconds: 200),
                    switchInCurve: Curves.easeInOut,
                    switchOutCurve: Curves.easeInOut,
                    child: switch (_step) {
                      _EditStep.clienteSede => StepClienteSede(
                        key: const ValueKey(_EditStep.clienteSede),
                        state: s,
                        onChanged: _onFormChanged,
                        // A contract edit is not persistable from here at all
                        // (`UpdateTicketRequest` carries no `ContractId`), and a commessa clear is
                        // not either (the server is set-only). Both are drawn, neither is offered.
                        contractEditable: false,
                        commessaClearable: false,
                        // The ticket's own Riferimento is authoritative: changing the customer
                        // here must not rewrite it.
                        prefillAgentFromCustomer: false,
                      ),
                      _EditStep.dettagli => StepDettagliTicket(
                        key: const ValueKey(_EditStep.dettagli),
                        state: s,
                        onChanged: _onFormChanged,
                        ticketId: widget.ticketId,
                        // Coverage is replaced wholesale by this PUT, and mobile holds no
                        // authoritative list of it to replace with — see `prodottiEditable`.
                        prodottiEditable: false,
                      ),
                    },
                  ),
          ),
          if (s != null)
            SafeArea(
              top: false,
              child: Container(
                color: context.colors.surface,
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.pagePadding,
                  vertical: AppSpacing.md,
                ),
                child: Row(
                  children: [
                    if (_isLast) ...[
                      Expanded(
                        child: AppButton.secondary(
                          label: l10n.commonBack,
                          onPressed: _isSaving ? null : _goBack,
                          size: AppButtonSize.lg,
                        ),
                      ),
                      const SizedBox(width: 12),
                    ],
                    Expanded(
                      child: AppButton(
                        label: _isLast ? (_isSaving ? l10n.commonSaving : l10n.commonSave) : l10n.commonNext,
                        onPressed: !_canProceed || _isSaving ? null : (_isLast ? _onSave : _goNext),
                        size: AppButtonSize.lg,
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
      ),
    );
  }
}
