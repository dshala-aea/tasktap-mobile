// dart format width=100
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:tasktap_mobile/core/icons/app_lucide_icons.dart';

import '../../../core/theme/app_palette.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/time/business_time.dart' show formatWorkDate, parseDateOnly;
import '../../../core/utils/error_message.dart';
import '../../../core/widgets/widgets.dart';
import '../../../data/magazzino/ddt_api_client.dart';
import '../../../data/sync/connectivity_provider.dart';
import '../magazzino_providers.dart' show magazziniProvider;
import 'ddt_providers.dart';
import 'ddt_status.dart';

/// One DDT's detail: header fields, processing status, uploaded pages and the extracted rows
/// (when the backend's extraction step has produced them). Polls while the document is still
/// `Caricato`/`InElaborazione`.
class DdtDetailScreen extends ConsumerStatefulWidget {
  const DdtDetailScreen({
    super.key,
    required this.id,
    this.pollInterval = const Duration(seconds: 5),
    this.pollMaxDuration = const Duration(minutes: 5),
  });

  final String id;
  final Duration pollInterval;

  /// Upper bound for automatic status polling — a stuck worker must not keep the screen
  /// requesting forever.
  final Duration pollMaxDuration;

  @override
  ConsumerState<DdtDetailScreen> createState() => _DdtDetailScreenState();
}

class _DdtDetailScreenState extends ConsumerState<DdtDetailScreen> {
  Timer? _pollTimer;
  int _pollTicks = 0;
  bool _pollBusy = false;
  bool _waitingForFinalRefresh = false;
  bool _pollExhausted = false;

  int get _maxPollTicks {
    final interval = widget.pollInterval.inMilliseconds;
    if (interval <= 0) return 60;
    final ticks = (widget.pollMaxDuration.inMilliseconds / interval).ceil();
    return ticks < 1 ? 1 : ticks;
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    super.dispose();
  }

  void _syncPolling(bool shouldPoll) {
    if (shouldPoll) {
      if (_pollExhausted) return;
      _pollTimer ??= Timer.periodic(widget.pollInterval, (_) => _pollStatus());
    } else {
      _pollTimer?.cancel();
      _pollTimer = null;
      _pollTicks = 0;
      _pollBusy = false;
    }
  }

  /// Poll the LIST endpoint, not the detail: `GET /api/ddt-ingressi/{id}` records an access in
  /// the DDT access register on every call, so polling it would flood the audit trail. The detail
  /// is re-fetched once, only when the list reports a non-processing final status.
  Future<void> _pollStatus() async {
    if (!mounted || _pollBusy || _waitingForFinalRefresh) return;
    _pollTicks++;
    if (_pollTicks >= _maxPollTicks) {
      _pollExhausted = true;
      _syncPolling(false);
      return;
    }
    if (!ref.read(isOnlineProvider)) return;
    _pollBusy = true;
    try {
      final current = ref.read(ddtDetailProvider(widget.id)).value;
      final q = current?.numeroDocumento?.trim();
      final page = await ref
          .read(ddtApiClientProvider)
          .listDdt(q: q == null || q.isEmpty ? null : q, pageSize: 50);
      DdtIngressoListItemDto? match;
      for (final item in page.items) {
        if (item.id == widget.id) {
          match = item;
          break;
        }
      }
      if (!mounted || match == null) return;
      if (!match.isProcessing) {
        _waitingForFinalRefresh = true;
        _syncPolling(false);
        ref.invalidate(ddtDetailProvider(widget.id));
      }
    } catch (_) {
      // Transient poll failure: keep the current screen until the bounded window ends.
    } finally {
      _pollBusy = false;
    }
  }

  Future<void> _refresh() async {
    _pollExhausted = false;
    _pollTicks = 0;
    ref.invalidate(ddtDetailProvider(widget.id));
    try {
      await ref.read(ddtDetailProvider(widget.id).future);
    } catch (_) {
      // Rendered by the error branch.
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final isOnline = ref.watch(isOnlineProvider);
    final async = ref.watch(ddtDetailProvider(widget.id));

    ref.listen<AsyncValue<DdtIngressoDto>>(
      ddtDetailProvider(widget.id),
      (_, next) {
        final processing = next.value?.isProcessing ?? false;
        if (!processing) {
          _waitingForFinalRefresh = false;
          _pollExhausted = false;
        }
        _syncPolling(
          processing && !_waitingForFinalRefresh && ref.read(isOnlineProvider),
        );
      },
    );
    final processingNow = async.value?.isProcessing ?? false;
    _syncPolling(isOnline && processingNow && !_waitingForFinalRefresh);

    final dto = async.value;
    return Scaffold(
      backgroundColor: colors.bg2,
      body: SafeArea(
        child: Column(
          children: [
            const OfflineSyncBanner(),
            ScreenHeader(
              title: 'DDT',
              subtitle: dto?.numeroDocumento?.trim().isNotEmpty == true
                  ? 'N. ${dto!.numeroDocumento}'
                  : 'Documento senza numero',
              showBack: true,
              actions: [
                HeaderIconBtn(
                  icon: LucideIcons.refreshCw,
                  label: 'Aggiorna',
                  onTap: _refresh,
                ),
              ],
            ),
            Expanded(
              child: RefreshIndicator(
                onRefresh: _refresh,
                child: async.when(
                  loading: () => const Center(child: CircularProgressIndicator()),
                  error: (e, _) => _detailError(context, e),
                  data: (document) => _DdtDetailBody(
                    document: document,
                    magazziniNames: {
                      for (final m
                          in ref.watch(magazziniProvider).value ??
                              const [])
                        m.id: m.nome,
                    },
                    fornitoriNames: {
                      for (final f
                          in ref.watch(ddtFornitoriProvider).value ??
                              const [])
                        f.id: f.ragioneSociale,
                    },
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _detailError(BuildContext context, Object error) {
    final offline =
        error is DdtOfflineException || isTransportOrServerFault(error);
    if (offline) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          UnavailableState(
            icon: LucideIcons.wifiOff,
            titolo: 'DDT non disponibile offline',
            motivo: 'Il dettaglio del DDT si legge solo online.',
            action: AppButton.secondary(
              label: 'Riprova',
              size: AppButtonSize.sm,
              icon: const Icon(LucideIcons.refreshCw, size: 14),
              onPressed: _refresh,
            ),
          ),
        ],
      );
    }
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      children: [
        ErrorState(
          titolo: 'Impossibile caricare il DDT',
          motivo: humanErrorMessage(error, azione: 'caricare il DDT'),
          onRetry: _refresh,
        ),
      ],
    );
  }
}

class _DdtDetailBody extends StatelessWidget {
  const _DdtDetailBody({
    required this.document,
    required this.magazziniNames,
    required this.fornitoriNames,
  });

  final DdtIngressoDto document;
  final Map<String, String> magazziniNames;
  final Map<String, String> fornitoriNames;

  String _formatBytes(int bytes) {
    if (bytes >= 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    if (bytes >= 1024) return '${(bytes / 1024).round()} KB';
    return '$bytes B';
  }

  String _formatQty(double? q) {
    if (q == null) return '—';
    if (q == q.roundToDouble()) return q.toStringAsFixed(0);
    return q
        .toStringAsFixed(2)
        .replaceFirst(RegExp(r'0+$'), '')
        .replaceFirst(RegExp(r'\.$'), '');
  }

  String? _documentDateLabel() {
    final date = parseDateOnly(document.dataDocumento);
    return date == null ? null : formatWorkDate(date, 'dd/MM/yyyy');
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final statoLabel = ddtStatoLabel(document.stato);
    final created = DateFormat(
      'dd/MM/yyyy HH:mm',
    ).format(document.createdAt.toLocal());
    final magazzinoLabel =
        magazziniNames[document.magazzinoId] ?? document.magazzinoId;
    final fornitoreLabel = document.fornitoreId == null
        ? null
        : (fornitoriNames[document.fornitoreId!] ?? 'Fornitore associato');
    final dateLabel = _documentDateLabel();

    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.only(bottom: AppSpacing.xxxl),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.pagePadding,
            AppSpacing.sm,
            AppSpacing.pagePadding,
            AppSpacing.md,
          ),
          child: Row(
            children: [
              StatusStamp(stato: statoLabel, size: StampSize.medium),
              const SizedBox(width: 12),
              if (document.isProcessing) ...[
                const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Elaborazione in corso…',
                    style: TextStyle(fontSize: 12, color: colors.inkMuted),
                  ),
                ),
              ],
            ],
          ),
        ),
        if (document.stato == kDdtStatoErroreElaborazione)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.pagePadding,
              0,
              AppSpacing.pagePadding,
              AppSpacing.md,
            ),
            child: InlineAlert(
              message: document.erroreCodice == null
                  ? 'L\'elaborazione del documento non è riuscita.'
                  : 'Elaborazione non riuscita (${document.erroreCodice}).',
              icon: LucideIcons.alertTriangle,
            ),
          ),
        if (document.stato == kDdtStatoScartato)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.pagePadding,
              0,
              AppSpacing.pagePadding,
              AppSpacing.md,
            ),
            child: InlineAlert(
              message: document.motivoScarto?.trim().isNotEmpty == true
                  ? 'DDT scartato: ${document.motivoScarto}'
                  : 'DDT scartato.',
              color: colors.amber,
              icon: LucideIcons.alertCircle,
            ),
          ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.pagePadding),
          child: AppCard(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
            child: Column(
              children: [
                KeyVal(
                  label: 'Numero documento',
                  value: document.numeroDocumento?.trim().isNotEmpty == true
                      ? document.numeroDocumento!
                      : '—',
                ),
                KeyVal(label: 'Data documento', value: dateLabel ?? '—'),
                KeyVal(label: 'Stato', value: statoLabel),
                KeyVal(label: 'Magazzino', value: magazzinoLabel),
                if (fornitoreLabel != null)
                  KeyVal(label: 'Fornitore', value: fornitoreLabel),
                if (document.ricezioneMerceId != null)
                  const KeyVal(
                    label: 'Ricezione merce',
                    value: 'Registrata',
                  ),
                KeyVal(label: 'Caricato il', value: created),
                if (document.modelloNome != null)
                  KeyVal(
                    label: 'Modello',
                    value: document.modelloProvider == null
                        ? document.modelloNome!
                        : '${document.modelloProvider} · ${document.modelloNome}',
                  ),
                if (document.erroreCodice != null)
                  KeyVal(
                    label: 'Codice errore',
                    value: document.erroreCodice!,
                    showDivider: false,
                  ),
              ],
            ),
          ),
        ),
        SectionTitle(
          title: 'Pagine',
          trailing: '${document.allegati.length}',
        ),
        if (document.allegati.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.pagePadding,
            ),
            child: Text(
              'Nessuna pagina allegata.',
              style: TextStyle(fontSize: 12, color: colors.inkMuted),
            ),
          )
        else
          Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.pagePadding,
            ),
            child: AppCard(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
              child: Column(
                children: [
                  for (var i = 0; i < document.allegati.length; i++)
                    KeyVal(
                      label: 'Pagina ${document.allegati[i].numero}',
                      value:
                          '${document.allegati[i].fileName} · '
                          '${_formatBytes(document.allegati[i].sizeBytes)}',
                      showDivider: i < document.allegati.length - 1,
                    ),
                ],
              ),
            ),
          ),
        SectionTitle(
          title: 'Righe estratte',
          trailing: document.righe.isEmpty ? null : '${document.righe.length}',
        ),
        if (document.righe.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.pagePadding,
            ),
            child: Text(
              switch (document.stato) {
                kDdtStatoCaricato ||
                kDdtStatoInElaborazione =>
                  'L\'estrazione delle righe non è ancora arrivata.',
                kDdtStatoErroreElaborazione =>
                  'Nessuna riga estratta per questo documento.',
                _ => 'Nessuna riga estratta.',
              },
              style: TextStyle(fontSize: 12, color: colors.inkMuted),
            ),
          )
        else
          for (final riga in document.righe)
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.pagePadding,
                0,
                AppSpacing.pagePadding,
                AppSpacing.sm,
              ),
              child: _RigaCard(
                riga: riga,
                formatQty: _formatQty,
                colors: colors,
              ),
            ),
      ],
    );
  }
}

class _RigaCard extends StatelessWidget {
  const _RigaCard({
    required this.riga,
    required this.formatQty,
    required this.colors,
  });

  final DdtRigaDto riga;
  final String Function(double?) formatQty;
  final AppPalette colors;

  @override
  Widget build(BuildContext context) {
    final descrizione =
        riga.descrizioneConfermata ?? riga.descrizioneEstratta ?? 'Riga ${riga.numero}';
    final codice = riga.codiceConfermato ?? riga.codiceEstratto;
    final quantita = riga.quantitaConfermata ?? riga.quantitaEstratta;
    final unita = riga.unitaConfermata ?? riga.unitaEstratta;
    final hasConfirmed =
        riga.codiceConfermato != null ||
        riga.descrizioneConfermata != null ||
        riga.quantitaConfermata != null ||
        riga.unitaConfermata != null;
    return AppCard(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                'Riga ${riga.numero}',
                style: TextStyle(
                  fontFamily: 'Archivo Narrow',
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: colors.ink,
                ),
              ),
              if (riga.dubbio) ...[
                const SizedBox(width: 8),
                const StatusStamp(stato: 'Da verificare', size: StampSize.small),
              ],
              const Spacer(),
              Text(
                '${formatQty(quantita)}${unita != null && unita.isNotEmpty ? ' $unita' : ''}',
                style: TextStyle(
                  fontFamily: 'Archivo Narrow',
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: colors.ink,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            descrizione,
            style: TextStyle(fontSize: 12.5, color: colors.ink),
          ),
          if (codice != null && codice.trim().isNotEmpty) ...[
            const SizedBox(height: 2),
            Text(
              'Codice: $codice',
              style: TextStyle(fontSize: 11.5, color: colors.inkMuted),
            ),
          ],
          if (hasConfirmed) ...[
            const SizedBox(height: 4),
            Text(
              'Confermato in ufficio',
              style: TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w600,
                color: colors.inkMuted,
              ),
            ),
          ],
        ],
      ),
    );
  }
}
