// dart format width=100
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/router/app_router.dart' show rootNavigatorKey;
import '../../core/widgets/app_toast.dart';
import '../../features/magazzino/ddt/ddt_providers.dart';
import '../../l10n/app_localizations.dart';
import '../../core/update/update_required_state.dart';
import '../sync/connectivity_provider.dart';
import '../sync/sync_service.dart' show appDatabaseProvider;
import 'ddt_api_client.dart';
import 'ddt_pending_repository.dart';
import 'ddt_upload_queue.dart';

// ══════════════════════════════════════════════════════════════════════════════
// DdtUploadQueueWatcher
//
// Mirrors ticket_attachment_upload_queue_watcher.dart: registers a reconnect hook so a DDT
// captured while offline is uploaded automatically once connectivity returns, and flushes once
// on app start. Call [initDdtUploadQueueWatcher] once from HomeShell.initState (after auth).
// ══════════════════════════════════════════════════════════════════════════════

final ddtPendingRepositoryProvider = Provider<DdtPendingRepository>((ref) {
  return DdtPendingRepository(ref.watch(appDatabaseProvider));
});

/// Tells the user that a background sweep sent a DDT without its purchase order, which had been
/// closed in the meantime. A provider so tests can observe it.
final ddtOrdineRimossoNoticeProvider = Provider<void Function()>((ref) {
  return () {
    final overlay = rootNavigatorKey.currentState?.overlay;
    if (overlay == null) return;
    final context = overlay.context;
    showAppToast(
      context,
      overlay: overlay,
      message:
          AppLocalizations.of(context)?.ddtOrdineChiuso ??
          "L'ordine scelto è stato chiuso: il DDT viene inviato senza ordine.",
      tone: ToastTone.warning,
    );
  };
});

/// Provides the real [DdtUploadQueue]. On every successful upload it invalidates the server DDT
/// list (and that document's detail, if it was already opened) so the uploaded document appears
/// without leaving the screen.
final ddtUploadQueueProvider = Provider<DdtUploadQueue>((ref) {
  final repo = ref.watch(ddtPendingRepositoryProvider);
  final apiClient = ref.watch(ddtApiClientProvider);
  final queue = DdtUploadQueue(
    repo: repo,
    apiClient: apiClient,
    onUploaded: (document) {
      ref.invalidate(ddtListProvider);
      ref.invalidate(ddtDetailProvider(document.id));
    },
    onOrdineRimosso: () => ref.read(ddtOrdineRimossoNoticeProvider)(),
    onUpdateRequired: () => ref.read(updateRequiredProvider.notifier).markRequired(),
    isUpdateRequired: () => ref.read(updateRequiredProvider),
    isOnline: () => ref.read(isOnlineProvider),
  );
  ref.onDispose(queue.dispose);
  return queue;
});

/// Call once on app start from [HomeShell.initState]. Returns the cancel function to invoke from
/// the caller's dispose().
VoidCallback initDdtUploadQueueWatcher(WidgetRef ref) {
  final connectivity = ref.read(connectivityProvider.notifier);
  final cancel = connectivity.onReconnect(() {
    try {
      if (!ref.read(isOnlineProvider)) return;
      unawaited(
        ref
            .read(ddtUploadQueueProvider)
            .processAll(resetBackoff: true)
            .catchError((Object _) {}),
      );
    } catch (_) {
      // Watcher teardown race: nothing to send from a disposed scope.
    }
  });

  // Also attempt a flush immediately (covers DDTs queued before this watcher registered, and a
  // cold start while already online). Rows the previous process left in `submitting` are moved
  // back to `pendingSync` first — retrying them is safe because the clientId is reused. Skipped
  // when offline: the reconnect hook above will pick them up.
  Future.microtask(() async {
    try {
      final queue = ref.read(ddtUploadQueueProvider);
      await queue.recoverInterrupted();
      if (!ref.read(isOnlineProvider)) return;
      await queue.processAll(resetBackoff: true);
    } catch (_) {
      // Best-effort startup sweep; per-row outcomes are recorded by the queue itself.
    }
  });

  return cancel;
}
