// dart format width=100
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:tasktap_mobile/core/icons/app_lucide_icons.dart';

import '../../../core/router/app_router.dart';
import '../../../core/theme/app_palette.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/time/business_time.dart' show formatWorkDate, parseDateOnly;
import '../../../core/utils/error_message.dart';
import '../../../core/widgets/widgets.dart';
import '../../../l10n/app_localizations.dart';
import '../../../data/entitlements/entitlement_providers.dart'
    show cachedEntitlementProvider;
import '../../../data/magazzino/ddt_api_client.dart';
import '../../../data/magazzino/ddt_pending_state.dart';
import '../../../data/magazzino/ddt_upload_queue_watcher.dart'
    show ddtUploadQueueProvider;
import '../../../data/sync/connectivity_provider.dart';
import 'ddt_providers.dart';
import 'ddt_status.dart';

/// DDT d'ingresso list (EPIC 25 D-2): what is still queued on this device + the server's documents
/// with their processing status. Polls while any server document is `Caricato`/`InElaborazione`
/// (the backend worker moves it to `DaRivedere` or `ErroreElaborazione`), and refreshes on pull.
class DdtListScreen extends ConsumerStatefulWidget {
  const DdtListScreen({super.key, this.pollInterval = const Duration(seconds: 5)});

  final Duration pollInterval;

  @override
  ConsumerState<DdtListScreen> createState() => _DdtListScreenState();
}

class _DdtListScreenState extends ConsumerState<DdtListScreen> {
  String? _statoFilter;
  Timer? _pollTimer;
  final List<DdtIngressoListItemDto> _extraItems = [];
  bool _loadingMore = false;
  int _maxLoadedPage = 1;
  int? _totalPages;

  DdtListQuery get _query => DdtListQuery(stato: _statoFilter);

  void _selectFilter(String? stato) {
    setState(() {
      _statoFilter = stato;
      _extraItems.clear();
      _maxLoadedPage = 1;
      _totalPages = null;
    });
  }

  Future<void> _loadMore(int totalPages) async {
    if (_loadingMore) return;
    final nextPage = _maxLoadedPage + 1;
    if (nextPage > totalPages) return;
    setState(() => _loadingMore = true);
    try {
      final result = await ref
          .read(ddtApiClientProvider)
          .listDdt(stato: _statoFilter, page: nextPage, pageSize: 50);
      if (!mounted) return;
      setState(() {
        _extraItems.addAll(result.items);
        _maxLoadedPage = result.page < nextPage ? nextPage : result.page;
        _totalPages = result.totalPages;
      });
    } catch (_) {
      _toast('Impossibile caricare altri DDT. Riprova.', ToastTone.warning);
    } finally {
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    super.dispose();
  }

  void _syncPolling(bool shouldPoll) {
    if (shouldPoll) {
      _pollTimer ??= Timer.periodic(widget.pollInterval, (_) {
        if (!mounted) return;
        if (ref.read(isOnlineProvider)) {
          ref.invalidate(ddtListProvider(_query));
        }
      });
    } else {
      _pollTimer?.cancel();
      _pollTimer = null;
    }
  }

  Future<void> _refresh() async {
    if (ref.read(isOnlineProvider)) {
      unawaited(ref.read(ddtUploadQueueProvider).processAll());
    }
    ref.invalidate(ddtListProvider);
    try {
      await ref.read(ddtListProvider(_query).future);
    } catch (_) {
      // The error branch renders the failure; letting it escape would be an uncaught
      // RefreshIndicator error.
    }
  }

  void _toast(String message, ToastTone tone) {
    if (!mounted) return;
    showAppToast(context, message: message, tone: tone);
  }

  Future<void> _retryLocal(DdtPendingUploadItem item) async {
    try {
      final outcome = await ref.read(ddtUploadQueueProvider).retry(item.upload.id);
      if (!mounted) return;
      if (outcome.ordineRimosso) {
        final errore = outcome.error ?? 'Caricamento del DDT non riuscito.';
        _toast(
          outcome.isFailed
              ? AppLocalizations.of(context)?.ddtOrdineChiusoErrore(errore) ??
                    "L'ordine scelto è stato chiuso ed è stato rimosso dal DDT. $errore"
              : AppLocalizations.of(context)?.ddtOrdineChiuso ??
                    "L'ordine scelto è stato chiuso: il DDT viene inviato senza ordine.",
          outcome.isFailed ? ToastTone.error : ToastTone.warning,
        );
        ref.invalidate(ddtListProvider);
      } else if (outcome.isSubmitted) {
        _toast('DDT caricato', ToastTone.success);
        ref.invalidate(ddtListProvider);
      } else if (outcome.isQueuedOffline) {
        _toast(
          'DDT in coda: verrà caricato automaticamente appena possibile.',
          ToastTone.warning,
        );
      } else {
        _toast(outcome.error ?? 'Caricamento del DDT non riuscito.', ToastTone.error);
      }
    } catch (_) {
      _toast('Caricamento del DDT non riuscito. Riprova.', ToastTone.error);
    }
  }

  Future<void> _discardLocal(DdtPendingUploadItem item) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Rimuovere il DDT dalla coda?'),
        content: const Text(
          'Le pagine salvate sul telefono verranno eliminate e il documento non sarà inviato.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Annulla'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Rimuovi'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    final removed = await ref.read(ddtUploadQueueProvider).discard(item.upload.id);
    if (mounted && removed) _toast('DDT rimosso dalla coda', ToastTone.info);
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final isOnline = ref.watch(isOnlineProvider);
    final query = _query;
    final listAsync = ref.watch(ddtListProvider(query));
    final pending = ref.watch(ddtPendingUploadsProvider).value ?? const [];
    final canWrite =
        ref
            .watch(cachedEntitlementProvider)
            .value
            ?.capabilities
            .contains('magazzino.ddt.write') ??
        false;

    ref.listen<AsyncValue<DdtListPage>>(ddtListProvider(query), (_, next) {
      final processing = next.value?.items.any((i) => i.isProcessing) ?? false;
      _syncPolling(processing && ref.read(isOnlineProvider));
    });
    final processingNow = listAsync.value?.items.any((i) => i.isProcessing) ?? false;
    _syncPolling(isOnline && processingNow);

    return Scaffold(
      backgroundColor: colors.bg2,
      body: SafeArea(
        child: Column(
          children: [
            const OfflineSyncBanner(),
            ScreenHeader(
              title:
                  AppLocalizations.of(context)?.ddtInIngresso ??
                  'DDT in ingresso',
              subtitle: 'Documenti di trasporto dai fornitori',
              showBack: true,
              actions: [
                HeaderIconBtn(
                  icon: LucideIcons.refreshCw,
                  label: 'Aggiorna',
                  onTap: _refresh,
                ),
                if (canWrite)
                  HeaderIconBtn(
                    icon: LucideIcons.camera,
                    label: 'Nuovo DDT',
                    onTap: () => context.push(AppRoutes.altroMagazzinoDdtNuova),
                  ),
              ],
            ),
            SizedBox(
              height: 44,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.pagePadding,
                ),
                children: [
                  for (final filter in kDdtStatusFilters)
                    Padding(
                      padding: const EdgeInsets.only(right: AppSpacing.sm),
                      child: Center(
                        child: AppChip(
                          label: filter.label,
                          active: _statoFilter == filter.stato,
                          onTap: () => _selectFilter(filter.stato),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: AppSpacing.xs),
            Expanded(
              child: RefreshIndicator(
                onRefresh: _refresh,
                child: CustomScrollView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  slivers: [
                    if (pending.isNotEmpty) ...[
                      SliverToBoxAdapter(
                        child: SectionTitle(
                          title: 'Sul dispositivo',
                          trailing: '${pending.length}',
                        ),
                      ),
                      SliverPadding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: AppSpacing.pagePadding,
                        ),
                        sliver: SliverList(
                          delegate: SliverChildBuilderDelegate(
                            (context, i) => Padding(
                              padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                              child: _PendingDdtCard(
                                key: ValueKey('ddt-pending-${pending[i].upload.id}'),
                                item: pending[i],
                                onRetry: () => _retryLocal(pending[i]),
                                onDiscard: () => _discardLocal(pending[i]),
                              ),
                            ),
                            childCount: pending.length,
                          ),
                        ),
                      ),
                    ],
                    SliverToBoxAdapter(
                      child: SectionTitle(
                        title: 'Documenti',
                        trailing: listAsync.value == null
                            ? null
                            : '${listAsync.value!.totalItems}',
                      ),
                    ),
                    ...listAsync.when(
                      loading: () => [
                        const SliverToBoxAdapter(
                          child: Padding(
                            padding: EdgeInsets.symmetric(vertical: 40),
                            child: Center(child: CircularProgressIndicator()),
                          ),
                        ),
                      ],
                      error: (e, _) => [
                        SliverToBoxAdapter(
                          child: _DdtListError(
                            error: e,
                            onRetry: () => ref.invalidate(ddtListProvider),
                          ),
                        ),
                      ],
                      data: (page) {
                        final combined = <DdtIngressoListItemDto>[];
                        final seen = <String>{};
                        for (final item in [...page.items, ..._extraItems]) {
                          if (seen.add(item.id)) combined.add(item);
                        }
                        final totalPages = _totalPages ?? page.totalPages;
                        final canLoadMore = _maxLoadedPage < totalPages;
                        if (combined.isEmpty) {
                          return [
                            SliverToBoxAdapter(
                              child: pending.isNotEmpty
                                  ? Padding(
                                      padding: const EdgeInsets.symmetric(
                                        vertical: 24,
                                        horizontal: AppSpacing.pagePadding,
                                      ),
                                      child: Text(
                                        'Nessun DDT sul server per questo filtro.',
                                        textAlign: TextAlign.center,
                                        style: TextStyle(
                                          fontSize: 12,
                                          color: colors.inkMuted,
                                        ),
                                      ),
                                    )
                                  : EmptyState(
                                      icon: LucideIcons.receipt,
                                      title: 'Nessun DDT',
                                      body: canWrite
                                          ? 'Fotografa il primo documento di trasporto dal fornitore.'
                                          : 'Non ancora caricato nessun documento di trasporto.',
                                      action: canWrite
                                          ? AppButton(
                                              label: 'Nuovo DDT',
                                              size: AppButtonSize.sm,
                                              icon: const Icon(
                                                LucideIcons.camera,
                                                size: 14,
                                              ),
                                              onPressed: () => context.push(
                                                AppRoutes.altroMagazzinoDdtNuova,
                                              ),
                                            )
                                          : null,
                                    ),
                            ),
                          ];
                        }
                        return [
                          SliverPadding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: AppSpacing.pagePadding,
                            ),
                            sliver: SliverList(
                              delegate: SliverChildBuilderDelegate(
                                (context, i) {
                                  final item = combined[i];
                                  return ListDocumentRow(
                                    data: _rowFor(context, item),
                                  );
                                },
                                childCount: combined.length,
                              ),
                            ),
                          ),
                          if (canLoadMore)
                            SliverToBoxAdapter(
                              child: Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  AppSpacing.pagePadding,
                                  AppSpacing.md,
                                  AppSpacing.pagePadding,
                                  0,
                                ),
                                child: Center(
                                  child: AppButton.secondary(
                                    label: _loadingMore
                                        ? 'Caricamento…'
                                        : 'Carica altri',
                                    size: AppButtonSize.sm,
                                    fullWidth: false,
                                    icon: const Icon(
                                      LucideIcons.chevronDown,
                                      size: 14,
                                    ),
                                    onPressed: _loadingMore
                                        ? null
                                        : () => _loadMore(totalPages),
                                  ),
                                ),
                              ),
                            ),
                        ];
                      },
                    ),
                    const SliverToBoxAdapter(child: SizedBox(height: 32)),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  ListRowData _rowFor(BuildContext context, DdtIngressoListItemDto item) {
    final numero = item.numeroDocumento?.trim();
    final title = numero != null && numero.isNotEmpty
        ? 'DDT $numero'
        : 'DDT senza numero';
    final date = parseDateOnly(item.dataDocumento);
    final dateLabel = date != null
        ? formatWorkDate(date, 'dd/MM/yyyy')
        : DateFormat('dd/MM/yyyy HH:mm').format(item.createdAt.toLocal());
    final pagine = item.pagine == 1 ? '1 pagina' : '${item.pagine} pagine';
    return ListRowData(
      rowKey: ValueKey('ddt-${item.id}'),
      title: title,
      meta: '$dateLabel · $pagine',
      secondary:
          'Caricato il ${DateFormat('dd/MM/yyyy HH:mm').format(item.createdAt.toLocal())}',
      status: ddtStatoLabel(item.stato),
      leading: Icon(
        LucideIcons.receipt,
        size: 18,
        color: context.colors.inkMuted,
      ),
      onTap: () => context.push(AppRoutes.altroMagazzinoDdtDetail(item.id)),
    );
  }
}

class _PendingDdtCard extends StatelessWidget {
  const _PendingDdtCard({
    super.key,
    required this.item,
    required this.onRetry,
    required this.onDiscard,
  });

  final DdtPendingUploadItem item;
  final VoidCallback onRetry;
  final VoidCallback onDiscard;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final upload = item.upload;
    final state = DdtUploadState.fromString(upload.state);
    final numero = upload.numeroDocumento?.trim();
    final title = numero != null && numero.isNotEmpty
        ? 'DDT $numero'
        : 'DDT in coda';
    final pagine = item.files.length == 1
        ? '1 pagina'
        : '${item.files.length} pagine';
    final when = DateFormat(
      'dd/MM HH:mm',
    ).format(upload.createdAt.toLocal());
    final hint = switch (state) {
      DdtUploadState.pendingSync => 'In attesa di connessione: invio automatico.',
      DdtUploadState.submitting => 'Invio in corso…',
      DdtUploadState.failed => 'Caricamento rifiutato dal server.',
      DdtUploadState.submitted => 'Caricato',
    };
    return AppCard(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                state == DdtUploadState.failed
                    ? LucideIcons.alertTriangle
                    : LucideIcons.cloud,
                size: 18,
                color: state == DdtUploadState.failed
                    ? colors.red
                    : colors.inkMuted,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontFamily: 'Archivo Narrow',
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: colors.ink,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '$pagine · $when',
                      style: TextStyle(fontSize: 11.5, color: colors.inkMuted),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      hint,
                      style: TextStyle(fontSize: 11, color: colors.inkFaint),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              StatusStamp(
                stato: ddtLocalStateLabel(state),
                size: StampSize.small,
              ),
            ],
          ),
          if (state == DdtUploadState.failed) ...[
            if (upload.error != null) ...[
              const SizedBox(height: 8),
              InlineAlert(
                message: upload.error!,
                icon: LucideIcons.alertCircle,
              ),
            ],
            const SizedBox(height: 8),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: onDiscard,
                  child: const Text('Rimuovi'),
                ),
                const SizedBox(width: 6),
                AppButton.secondary(
                  label: 'Riprova',
                  size: AppButtonSize.sm,
                  icon: const Icon(LucideIcons.refreshCw, size: 13),
                  fullWidth: false,
                  onPressed: onRetry,
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _DdtListError extends StatelessWidget {
  const _DdtListError({required this.error, required this.onRetry});

  final Object error;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final offline =
        error is DdtOfflineException || isTransportOrServerFault(error);
    if (offline) {
      return UnavailableState(
        icon: LucideIcons.wifiOff,
        titolo: 'DDT non disponibili offline',
        motivo:
            'L\'elenco dei DDT si legge solo online. I documenti già in coda sul dispositivo '
            'restano visibili e verranno caricati alla riconnessione.',
        action: AppButton.secondary(
          label: 'Riprova',
          size: AppButtonSize.sm,
          icon: const Icon(LucideIcons.refreshCw, size: 14),
          onPressed: onRetry,
        ),
      );
    }
    return ErrorState(
      titolo: 'Impossibile caricare i DDT',
      motivo: humanErrorMessage(error, azione: 'caricare i DDT'),
      onRetry: onRetry,
    );
  }
}
