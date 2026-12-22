// dart format width=100
import 'dart:io';

import 'package:drift/drift.dart';

import '../local/app_database.dart';
import 'ddt_pending_state.dart';

/// One queued DDT page as kept in the local outbox.
class DdtPendingFileInput {
  const DdtPendingFileInput({
    required this.localPath,
    required this.fileName,
    required this.contentType,
    required this.sizeBytes,
  });

  final String localPath;
  final String fileName;
  final String contentType;
  final int sizeBytes;
}

/// All CRUD for the pending_ddt_uploads / pending_ddt_files outbox. Zero network — mirrors
/// PendingTicketAttachmentRepository's shape.
class DdtPendingRepository {
  DdtPendingRepository(this._db);

  final AppDatabase _db;

  /// Insert a queued DDT upload row with its ordered pages in one transaction.
  ///
  /// [clientId] is both the row id and the multipart idempotency key; it is generated once by the
  /// caller and never changed on retry.
  Future<void> insert({
    required String clientId,
    required String magazzinoId,
    String? fornitoreId,
    String? ordineFornitoreId,
    String? numeroDocumento,
    String? dataDocumento,
    required List<DdtPendingFileInput> files,
    required DdtUploadState state,
  }) async {
    final now = DateTime.now().toUtc();
    await _db.transaction(() async {
      await _db
          .into(_db.pendingDdtUploads)
          .insert(
            PendingDdtUploadsCompanion.insert(
              id: clientId,
              createdAt: now,
              magazzinoId: magazzinoId,
              fornitoreId: fornitoreId == null ? const Value.absent() : Value(fornitoreId),
              ordineFornitoreId: ordineFornitoreId == null
                  ? const Value.absent()
                  : Value(ordineFornitoreId),
              numeroDocumento: numeroDocumento == null
                  ? const Value.absent()
                  : Value(numeroDocumento),
              dataDocumento: dataDocumento == null ? const Value.absent() : Value(dataDocumento),
              state: Value(state.toPersistedString()),
              updatedAt: Value(now),
            ),
          );
      var numero = 0;
      for (final file in files) {
        numero++;
        await _db
            .into(_db.pendingDdtFiles)
            .insert(
              PendingDdtFilesCompanion.insert(
                id: '$clientId:$numero',
                uploadId: clientId,
                numero: numero,
                localPath: file.localPath,
                fileName: file.fileName,
                contentType: file.contentType,
                sizeBytes: file.sizeBytes,
              ),
            );
      }
    });
  }

  Future<PendingDdtUpload?> getById(String id) {
    return (_db.select(_db.pendingDdtUploads)..where((u) => u.id.equals(id))).getSingleOrNull();
  }

  Future<List<PendingDdtFile>> getFiles(String uploadId) {
    return (_db.select(_db.pendingDdtFiles)
          ..where((f) => f.uploadId.equals(uploadId))
          ..orderBy([(f) => OrderingTerm.asc(f.numero)]))
        .get();
  }

  Future<List<PendingDdtUpload>> getByState(DdtUploadState state) {
    return (_db.select(_db.pendingDdtUploads)
          ..where((u) => u.state.equals(state.toPersistedString()))
          ..orderBy([(u) => OrderingTerm.asc(u.createdAt)]))
        .get();
  }

  /// Every row not yet acknowledged by the server, newest first — what the DDT list shows above
  /// the server documents.
  Stream<List<PendingDdtUpload>> watchActive() {
    return (_db.select(_db.pendingDdtUploads)
          ..where(
            (u) => u.state.equals(DdtUploadState.submitted.toPersistedString()).not(),
          )
          ..orderBy([(u) => OrderingTerm.desc(u.createdAt)]))
        .watch();
  }

  /// Every page row, watched so the list can show page counts and refresh after edits.
  Stream<List<PendingDdtFile>> watchAllFiles() {
    return (_db.select(_db.pendingDdtFiles)..orderBy([(f) => OrderingTerm.asc(f.numero)])).watch();
  }

  Future<void> updateState({
    required String id,
    required DdtUploadState state,
    String? error,
    bool clearError = false,
  }) async {
    await (_db.update(_db.pendingDdtUploads)..where((u) => u.id.equals(id))).write(
      PendingDdtUploadsCompanion(
        state: Value(state.toPersistedString()),
        error: clearError || error == null ? const Value(null) : Value(error),
        updatedAt: Value(DateTime.now().toUtc()),
      ),
    );
  }

  /// Detaches a queued upload from a purchase order the server no longer accepts.
  Future<void> clearOrdine(String id) async {
    await (_db.update(_db.pendingDdtUploads)..where((u) => u.id.equals(id))).write(
      PendingDdtUploadsCompanion(
        ordineFornitoreId: const Value(null),
        updatedAt: Value(DateTime.now().toUtc()),
      ),
    );
  }

  /// Marks the upload acknowledged and removes its pending page rows, returning the durable
  /// capture paths so the caller can delete those files too (nothing is needed locally once the
  /// server has accepted the document — the DDT detail lives on the server).
  Future<List<String>> markSubmitted({required String id, required String serverDdtId}) async {
    final files = await getFiles(id);
    await _db.transaction(() async {
      await (_db.update(_db.pendingDdtUploads)..where((u) => u.id.equals(id))).write(
        PendingDdtUploadsCompanion(
          state: Value(DdtUploadState.submitted.toPersistedString()),
          serverDdtId: Value(serverDdtId),
          error: const Value(null),
          updatedAt: Value(DateTime.now().toUtc()),
        ),
      );
      await (_db.delete(_db.pendingDdtFiles)..where((f) => f.uploadId.equals(id))).go();
    });
    return files.map((f) => f.localPath).toList(growable: false);
  }

  /// Removes a queued row and its pages from the outbox, returning the local file paths so the
  /// caller can delete them. Only used for an explicit user discard of a permanently refused row.
  Future<List<String>> delete(String id) async {
    final files = await getFiles(id);
    await _db.transaction(() async {
      await (_db.delete(_db.pendingDdtFiles)..where((f) => f.uploadId.equals(id))).go();
      await (_db.delete(_db.pendingDdtUploads)..where((u) => u.id.equals(id))).go();
    });
    return files.map((f) => f.localPath).toList(growable: false);
  }

  /// Best-effort deletion of local capture files after [delete]; a missing file is not an error.
  static Future<void> deleteFiles(Iterable<String> paths) async {
    for (final path in paths) {
      try {
        final file = File(path);
        if (await file.exists()) await file.delete();
      } catch (_) {
        // Best effort: the outbox row is already gone and an orphan capture is harmless.
      }
    }
  }
}
