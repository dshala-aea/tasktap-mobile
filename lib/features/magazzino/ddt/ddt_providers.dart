// dart format width=100
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:rxdart/rxdart.dart';

import '../../../data/local/app_database.dart';
import '../../../data/magazzino/ddt_api_client.dart';
import '../../../data/magazzino/ddt_ordini_cache.dart';
import '../../../data/magazzino/ddt_upload_queue_watcher.dart'
    show ddtPendingRepositoryProvider;
import '../../../data/sync/connectivity_provider.dart';

/// One queued DDT as the list renders it: the outbox row plus its ordered pages.
class DdtPendingUploadItem {
  const DdtPendingUploadItem({required this.upload, required this.files});

  final PendingDdtUpload upload;
  final List<PendingDdtFile> files;
}

/// The arguments the DDT list is keyed on. A value type with real equality, like GiacenzeQuery.
class DdtListQuery {
  const DdtListQuery({this.stato, this.q, this.pageSize = 50, this.page = 1});

  /// Backend enum name (`Caricato`, `InElaborazione`, …) or null for all.
  final String? stato;
  final String? q;
  final int pageSize;
  final int page;

  @override
  bool operator ==(Object other) =>
      other is DdtListQuery &&
      other.stato == stato &&
      other.q == q &&
      other.pageSize == pageSize &&
      other.page == page;

  @override
  int get hashCode => Object.hash(stato, q, pageSize, page);
}

/// Thrown by the DDT reads when the device has no backend to ask. The screens render their own
/// offline copy rather than a generic transport error.
class DdtOfflineException implements Exception {
  const DdtOfflineException();

  @override
  String toString() => 'DDT non disponibili offline.';
}

/// The tenant's DDT d'ingresso list, straight from the server (newest first). Online-only, same
/// reasoning as giacenze: a stale DDT status would hide that the extraction already needs review.
/// Watches [isOnlineProvider] so a reconnect refreshes the list on its own.
final ddtListProvider = FutureProvider.autoDispose
    .family<DdtListPage, DdtListQuery>((ref, query) async {
      if (!ref.watch(isOnlineProvider)) throw const DdtOfflineException();
      final client = ref.watch(ddtApiClientProvider);
      return client.listDdt(
        stato: query.stato,
        q: query.q,
        page: query.page,
        pageSize: query.pageSize,
      );
    });

/// One DDT's full detail (allegati + extracted righe), straight from the server.
final ddtDetailProvider = FutureProvider.autoDispose
    .family<DdtIngressoDto, String>((ref, id) async {
      if (!ref.watch(isOnlineProvider)) throw const DdtOfflineException();
      final client = ref.watch(ddtApiClientProvider);
      return client.getDdt(id);
    });

/// Active suppliers for the optional "Fornitore" field. Requires `magazzino.supplier.read`; a
/// refusal is shown as an unavailable picker, never blocks the DDT itself.
final ddtFornitoriProvider = FutureProvider.autoDispose<List<DdtFornitoreDto>>((
  ref,
) async {
  if (!ref.watch(isOnlineProvider)) throw const DdtOfflineException();
  return ref.watch(ddtApiClientProvider).getFornitori();
});

/// Open purchase orders for the optional "Ordine" field: the cached list first, then the fresh one
/// when the server answers. Never an error — any failure leaves the cached list in place.
final ddtOrdiniApertiProvider = StreamProvider.autoDispose<List<DdtOrdineApertoDto>>((ref) async* {
  final cache = ref.watch(ddtOrdiniApertiCacheProvider);
  final client = ref.watch(ddtApiClientProvider);
  final online = ref.watch(isOnlineProvider);
  var disposed = false;
  ref.onDispose(() => disposed = true);

  yield await cache.read();
  if (!online) return;
  try {
    final fresh = await client.getOrdiniAperti();
    // A late answer must not repopulate preferences that a sign-out has just cleared.
    if (disposed) return;
    await cache.write(fresh);
    yield fresh;
  } catch (_) {
    // Offline in practice, no permission, endpoint not deployed: the cache stands.
  }
});

/// Local outbox rows still on this device (pending, uploading, failed), paired with their pages.
final ddtPendingUploadsProvider =
    StreamProvider.autoDispose<List<DdtPendingUploadItem>>((ref) {
      final repo = ref.watch(ddtPendingRepositoryProvider);
      return Rx.combineLatest2(
        repo.watchActive(),
        repo.watchAllFiles(),
        (List<PendingDdtUpload> uploads, List<PendingDdtFile> files) {
          final byUpload = <String, List<PendingDdtFile>>{};
          for (final file in files) {
            byUpload.putIfAbsent(file.uploadId, () => <PendingDdtFile>[]).add(file);
          }
          return [
            for (final upload in uploads)
              DdtPendingUploadItem(
                upload: upload,
                files: byUpload[upload.id] ?? const <PendingDdtFile>[],
              ),
          ];
        },
      );
    });
