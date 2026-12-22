// dart format width=100
import 'dart:async';

import 'package:dio/dio.dart';
import 'package:uuid/uuid.dart';

import '../../core/time/business_time.dart' show formatDateOnly, parseDateOnly;
import '../../core/update/update_required_state.dart';
import '../../core/utils/error_message.dart';
import 'ddt_api_client.dart';
import 'ddt_pending_repository.dart';
import 'ddt_pending_state.dart';

// ══════════════════════════════════════════════════════════════════════════════
// DdtUploadQueue
//
// Persists every "upload a DDT" attempt locally FIRST, then decides whether it is safe to send it
// and, later, whether it is safe to retry it. Mirrors TicketCreationQueue's shape — the same
// clientId idempotency model applies here:
//
//   * The row id IS the device-generated `clientId`, generated once and reused byte-for-byte on
//     every retry. The backend returns the same document (200) for a repeated identical request
//     and only answers 409 when the same clientId carries different content.
//   * Because the retry is deduplicated server-side, EVERY transient outcome — offline, timeout,
//     5xx, 408/429, a process kill mid-upload — safely returns to `pendingSync` and is retried
//     automatically on reconnect / app start and by a bounded backoff timer while online.
//   * One 409 is recoverable: `ordine_not_receivable` (the chosen purchase order was closed while
//     the DDT waited). The server stored nothing for that clientId, so the order is removed from
//     the row and the same clientId is resent once; the user is told.
//   * Permanent 4xx refusals (including other 409s and validation errors) move the row to `failed` and
//     keep the server's sentence for the user; nothing is ever deleted automatically.
//
//   pendingSync ──(send)──► submitting ──(201/200)──► submitted
//   submitting  ──(transient / 426)──► pendingSync
//   submitting  ──(permanent 4xx)──► failed
// ══════════════════════════════════════════════════════════════════════════════

typedef DdtRetryTimerFactory = Timer Function(Duration delay, void Function() callback);

class DdtUploadQueue {
  DdtUploadQueue({
    required DdtPendingRepository repo,
    required DdtApiClient apiClient,
    void Function(DdtIngressoDto document)? onUploaded,
    void Function()? onUpdateRequired,
    void Function()? onOrdineRimosso,
    bool Function()? isUpdateRequired,
    String Function()? generateClientId,
    bool Function()? isOnline,
    List<Duration> retryBackoff = const [
      Duration(seconds: 5),
      Duration(seconds: 15),
      Duration(seconds: 60),
    ],
    DdtRetryTimerFactory? timerFactory,
  }) : _updateLatch = UpdateRequiredLatch(
         markRequired: onUpdateRequired,
         isRequired: isUpdateRequired,
       ),
       _repo = repo,
       _apiClient = apiClient,
       _onUploaded = onUploaded,
       _onOrdineRimosso = onOrdineRimosso,
       _generateClientId = generateClientId ?? (() => const Uuid().v4()),
       _isOnline = isOnline ?? (() => true),
       _retryBackoff = List.unmodifiable(retryBackoff),
       _timerFactory = timerFactory ?? ((delay, callback) => Timer(delay, callback));

  final DdtPendingRepository _repo;
  final DdtApiClient _apiClient;
  final void Function(DdtIngressoDto document)? _onUploaded;
  /// Only for background sweeps: [enqueue] and [retry] report it on their outcome instead.
  final void Function()? _onOrdineRimosso;
  final String Function() _generateClientId;
  final bool Function() _isOnline;
  final List<Duration> _retryBackoff;
  final DdtRetryTimerFactory _timerFactory;
  final UpdateRequiredLatch _updateLatch;
  final Set<String> _inFlight = {};
  Timer? _retryTimer;
  int _retryStep = 0;
  bool _running = false;
  bool _disposed = false;

  /// Persist the DDT + its durable page files locally, then — only if [isOnline] — attempt to send
  /// it immediately. When offline, the row is left in `pendingSync` for [processAll] on reconnect.
  ///
  /// A failure before the insert leaves the caller's draft untouched; a failure after the insert
  /// reconciles against the persisted row (never reporting "not saved" for a row that exists and
  /// would be resent later under a new clientId).
  Future<DdtUploadOutcome> enqueue({
    required String magazzinoId,
    String? fornitoreId,
    String? ordineFornitoreId,
    String? numeroDocumento,
    DateTime? dataDocumento,
    required List<DdtPendingFileInput> files,
    required bool isOnline,
    String? clientId,
  }) async {
    final id = clientId ?? _generateClientId();
    await _repo.insert(
      clientId: id,
      magazzinoId: magazzinoId,
      fornitoreId: fornitoreId,
      ordineFornitoreId: ordineFornitoreId,
      numeroDocumento: numeroDocumento,
      dataDocumento: formatDateOnly(dataDocumento),
      files: files,
      state: isOnline ? DdtUploadState.submitting : DdtUploadState.pendingSync,
    );

    if (!isOnline) return DdtUploadOutcome.queuedOffline(id);
    try {
      return await _attempt(id);
    } catch (_) {
      // The insert may have landed before something unexpected threw. Reconcile with the row:
      // a stored upload is reported as queued/submitted, never as "not saved", so a resubmission
      // uses the queue rather than minting a second clientId.
      final row = await _repo.getById(id);
      if (row == null) rethrow;
      final state = DdtUploadState.fromString(row.state);
      if (state == DdtUploadState.submitted) {
        return DdtUploadOutcome.submitted(id, row.serverDdtId ?? '');
      }
      if (state == DdtUploadState.submitting) {
        await _repo.updateState(id: id, state: DdtUploadState.pendingSync, clearError: true);
        _scheduleTransientRetry();
      }
      return DdtUploadOutcome.queuedOffline(id);
    }
  }

  /// Surface rows an app kill left mid-upload. Safe to re-queue automatically because the same
  /// clientId is resent and the backend deduplicates identical content (returns the same document).
  Future<int> recoverInterrupted() async {
    final interrupted = await _repo.getByState(DdtUploadState.submitting);
    for (final row in interrupted) {
      await _repo.updateState(
        id: row.id,
        state: DdtUploadState.pendingSync,
        clearError: true,
      );
    }
    return interrupted.length;
  }

  /// Auto-retry every queued DDT not yet acknowledged (`pendingSync`). Called on reconnect, at
  /// app start, and by the bounded online backoff timer. Never touches `failed` rows (permanent
  /// refusals need the user).
  Future<void> processAll({bool resetBackoff = false}) async {
    if (_running) return;
    if (_updateLatch.blocked) return;
    if (resetBackoff) _retryStep = 0;
    _cancelRetryTimer();
    _running = true;
    try {
      final pending = await _repo.getByState(DdtUploadState.pendingSync);
      if (pending.isEmpty) {
        _retryStep = 0;
        return;
      }
      var allSubmitted = true;
      for (final row in pending) {
        final outcome = await _attempt(row.id);
        if (outcome.ordineRimosso) {
          try {
            _onOrdineRimosso?.call();
          } catch (_) {
            // A notification failure must not stop the sweep.
          }
        }
        if (_updateLatch.blocked) {
          allSubmitted = false;
          break;
        }
        if (!outcome.isSubmitted) allSubmitted = false;
      }
      if (allSubmitted) {
        _cancelRetryTimer();
        _retryStep = 0;
      }
    } finally {
      _running = false;
    }
  }

  /// Explicit, user-initiated retry of a failed row — same clientId, same bytes.
  Future<DdtUploadOutcome> retry(String id) {
    _updateLatch.release();
    _cancelRetryTimer();
    _retryStep = 0;
    return _attempt(id);
  }

  /// Remove a locally queued row (explicit user action, e.g. discarding a permanently refused
  /// upload) together with its capture files. Refuses to discard a row already accepted by the
  /// server or currently in flight.
  Future<bool> discard(String id) async {
    final row = await _repo.getById(id);
    if (row == null) return false;
    final state = DdtUploadState.fromString(row.state);
    if (state == DdtUploadState.submitted ||
        state == DdtUploadState.submitting ||
        _inFlight.contains(id)) {
      return false;
    }
    final paths = await _repo.delete(id);
    await DdtPendingRepository.deleteFiles(paths);
    return true;
  }

  /// Stops the online backoff timer; call from the provider's onDispose.
  void dispose() {
    _disposed = true;
    _cancelRetryTimer();
  }

  void _cancelRetryTimer() {
    _retryTimer?.cancel();
    _retryTimer = null;
  }

  void _scheduleTransientRetry() {
    if (_disposed || _retryBackoff.isEmpty) return;
    if (_retryTimer != null) return;
    if (_retryStep >= _retryBackoff.length) return;
    if (!_isOnline()) return;
    final delay = _retryBackoff[_retryStep++];
    _retryTimer = _timerFactory(delay, () {
      _retryTimer = null;
      if (_disposed || _updateLatch.blocked) return;
      if (!_isOnline()) return;
      unawaited(processAll());
    });
  }

  Future<DdtUploadOutcome> _attempt(String id) async {
    final row = await _repo.getById(id);
    if (row == null) {
      return DdtUploadOutcome.failed(id, 'DDT in coda non trovato');
    }
    final initialState = DdtUploadState.fromString(row.state);
    if (initialState == DdtUploadState.submitted) {
      return DdtUploadOutcome.submitted(id, row.serverDdtId ?? '');
    }
    if (_inFlight.contains(id)) {
      return DdtUploadOutcome.queuedOffline(id);
    }
    _inFlight.add(id);
    try {
      final files = await _repo.getFiles(id);
      if (files.isEmpty) {
        const reason = 'Nessuna pagina allegata a questo DDT. Rimuovilo e riprova.';
        await _repo.updateState(id: id, state: DdtUploadState.failed, error: reason);
        return DdtUploadOutcome.failed(id, reason);
      }

      await _repo.updateState(id: id, state: DdtUploadState.submitting, clearError: true);

      var ordineFornitoreId = row.ordineFornitoreId;
      var ordineRimosso = false;
      DdtIngressoDto dto;
      while (true) {
        try {
          dto = await _apiClient.uploadDdt(
            clientId: row.id,
            magazzinoId: row.magazzinoId,
            fornitoreId: row.fornitoreId,
            ordineFornitoreId: ordineFornitoreId,
            numeroDocumento: row.numeroDocumento,
            dataDocumento: parseDateOnly(row.dataDocumento),
            files: [
              for (final f in files)
                DdtUploadFile(
                  localPath: f.localPath,
                  fileName: f.fileName,
                  contentType: f.contentType,
                ),
            ],
          );
          break;
        } catch (e) {
          // The order was closed while the DDT waited. Persist the removal before resending, so an
          // app kill cannot bring the refused order back. At most once: the order is null after.
          if (ordineFornitoreId != null && _isOrdineNotReceivable(e)) {
            await _repo.clearOrdine(id);
            ordineFornitoreId = null;
            ordineRimosso = true;
            continue;
          }
          // A 426 means this build may not talk to the server: the file was not stored. Put it back
          // in the queue and stop sweeps until the app updates.
          if (_updateLatch.trip(e)) {
            await _repo.updateState(
              id: id,
              state: DdtUploadState.pendingSync,
              clearError: true,
            );
            return DdtUploadOutcome.queuedOffline(id, ordineRimosso: ordineRimosso);
          }
          // Transport failures, timeouts, 408/429 and 5xx: the same clientId + same content is safe
          // to resend (either the request never landed, or the server deduplicates). Keep it queued
          // and arm the bounded backoff timer while online.
          if (isTransportOrServerFault(e)) {
            await _repo.updateState(
              id: id,
              state: DdtUploadState.pendingSync,
              clearError: true,
            );
            _scheduleTransientRetry();
            return DdtUploadOutcome.queuedOffline(id, ordineRimosso: ordineRimosso);
          }
          // Permanent 4xx: surface the server's sentence; keep the row (and its files) for the user.
          final reason = _permanentFailureMessage(e);
          await _repo.updateState(id: id, state: DdtUploadState.failed, error: reason);
          return DdtUploadOutcome.failed(id, reason, ordineRimosso: ordineRimosso);
        }
      }

      // The server accepted the document. Mark it submitted and drop the now-useless local page
      // rows/files; then notify outside any failure branch so a throwing callback cannot turn an
      // accepted upload into a "failed" row.
      List<String> paths;
      try {
        paths = await _repo.markSubmitted(id: id, serverDdtId: dto.id);
      } catch (_) {
        // The row is still `submitting`; a later startup recovery/resend reuses the same clientId
        // and reconciles idempotently instead of losing the accepted document.
        return DdtUploadOutcome.queuedOffline(id, ordineRimosso: ordineRimosso);
      }
      await DdtPendingRepository.deleteFiles(paths);
      try {
        _onUploaded?.call(dto);
      } catch (_) {
        // UI invalidation / observer failure must never undo a successful upload.
      }
      return DdtUploadOutcome.submitted(id, dto.id, ordineRimosso: ordineRimosso);
    } finally {
      _inFlight.remove(id);
    }
  }

  static bool _isOrdineNotReceivable(Object error) {
    if (error is! DioException || error.response?.statusCode != 409) return false;
    final data = error.response?.data;
    return data is Map && data['code'] == 'ordine_not_receivable';
  }

  static String _permanentFailureMessage(Object error) {
    if (error is DioException && error.response?.statusCode == 409) {
      return 'Questo invio è già stato registrato con contenuto diverso. '
          'Rimuovi il DDT dalla coda e creane uno nuovo.';
    }
    return humanErrorMessage(error, azione: 'caricare il DDT');
  }
}

enum _DdtUploadOutcomeType { queuedOffline, submitted, failed }

class DdtUploadOutcome {
  const DdtUploadOutcome._(
    this.localId,
    this._type, {
    this.serverDdtId,
    this.error,
    this.ordineRimosso = false,
  });

  factory DdtUploadOutcome.queuedOffline(String localId, {bool ordineRimosso = false}) =>
      DdtUploadOutcome._(
        localId,
        _DdtUploadOutcomeType.queuedOffline,
        ordineRimosso: ordineRimosso,
      );

  factory DdtUploadOutcome.submitted(
    String localId,
    String serverDdtId, {
    bool ordineRimosso = false,
  }) => DdtUploadOutcome._(
    localId,
    _DdtUploadOutcomeType.submitted,
    serverDdtId: serverDdtId,
    ordineRimosso: ordineRimosso,
  );

  factory DdtUploadOutcome.failed(String localId, String error, {bool ordineRimosso = false}) =>
      DdtUploadOutcome._(
        localId,
        _DdtUploadOutcomeType.failed,
        error: error,
        ordineRimosso: ordineRimosso,
      );

  final String localId;
  final _DdtUploadOutcomeType _type;
  final String? serverDdtId;
  final String? error;

  /// The chosen purchase order was closed: this attempt dropped it from the upload.
  final bool ordineRimosso;

  bool get isQueuedOffline => _type == _DdtUploadOutcomeType.queuedOffline;
  bool get isSubmitted => _type == _DdtUploadOutcomeType.submitted;
  bool get isFailed => _type == _DdtUploadOutcomeType.failed;
}
