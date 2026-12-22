// dart format width=100
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tasktap_mobile/data/local/app_database.dart';
import 'package:tasktap_mobile/data/magazzino/ddt_api_client.dart';
import 'package:tasktap_mobile/data/magazzino/ddt_pending_repository.dart';
import 'package:tasktap_mobile/data/magazzino/ddt_pending_state.dart';
import 'package:tasktap_mobile/data/magazzino/ddt_upload_queue.dart';

class _FakeDdtApiClient extends DdtApiClient {
  _FakeDdtApiClient() : super(Dio());

  final List<
    ({
      String clientId,
      String magazzinoId,
      String? fornitoreId,
      String? ordineFornitoreId,
      String? numeroDocumento,
      DateTime? dataDocumento,
      List<DdtUploadFile> files,
    })
  >
  calls = [];

  final List<Object> failures = [];
  DdtIngressoDto? response;

  @override
  Future<DdtIngressoDto> uploadDdt({
    required String clientId,
    required String magazzinoId,
    String? fornitoreId,
    String? ordineFornitoreId,
    String? numeroDocumento,
    DateTime? dataDocumento,
    required List<DdtUploadFile> files,
  }) async {
    calls.add((
      clientId: clientId,
      magazzinoId: magazzinoId,
      fornitoreId: fornitoreId,
      ordineFornitoreId: ordineFornitoreId,
      numeroDocumento: numeroDocumento,
      dataDocumento: dataDocumento,
      files: List.of(files),
    ));
    if (failures.isNotEmpty) throw failures.removeAt(0);
    return response ??
        DdtIngressoDto(
          id: 'srv-${calls.length}',
          stato: 'Caricato',
          magazzinoId: magazzinoId,
          clientId: clientId,
          createdBy: 'u1',
          createdAt: DateTime.utc(2026, 12, 20),
        );
  }
}

DioException _dioError({int? status, Object? data, DioExceptionType? type}) => DioException(
  requestOptions: RequestOptions(path: '/api/ddt-ingressi'),
  type: type ?? DioExceptionType.badResponse,
  response: status == null
      ? null
      : Response(
          requestOptions: RequestOptions(path: '/api/ddt-ingressi'),
          statusCode: status,
          data: data,
        ),
);

class _ThrowOnceUpdateRepository extends DdtPendingRepository {
  _ThrowOnceUpdateRepository(super.db);

  int updateCalls = 0;

  @override
  Future<void> updateState({
    required String id,
    required DdtUploadState state,
    String? error,
    bool clearError = false,
  }) async {
    updateCalls++;
    if (updateCalls == 1) throw StateError('transient db hiccup');
    return super.updateState(
      id: id,
      state: state,
      error: error,
      clearError: clearError,
    );
  }
}

AppDatabase _makeDb() => AppDatabase(NativeDatabase.memory());

void main() {
  late AppDatabase db;
  late DdtPendingRepository repo;
  late _FakeDdtApiClient api;
  late DdtUploadQueue queue;
  late Directory tmp;
  late List<DdtIngressoDto> uploadedDocs;

  DdtPendingFileInput fileInput(String name) => DdtPendingFileInput(
    localPath: '${tmp.path}/$name',
    fileName: name,
    contentType: name.endsWith('.pdf') ? 'application/pdf' : 'image/jpeg',
    sizeBytes: 1234,
  );

  setUp(() async {
    db = _makeDb();
    repo = DdtPendingRepository(db);
    api = _FakeDdtApiClient();
    uploadedDocs = [];
    tmp = await Directory.systemTemp.createTemp('ddt-queue-test');
    queue = DdtUploadQueue(
      repo: repo,
      apiClient: api,
      onUploaded: uploadedDocs.add,
    );
  });

  tearDown(() async {
    queue.dispose();
    await db.close();
    if (await tmp.exists()) await tmp.delete(recursive: true);
  });

  test('offline enqueue persists row + pages and never touches the network', () async {
    final outcome = await queue.enqueue(
      magazzinoId: 'm1',
      fornitoreId: 'f1',
      numeroDocumento: '123/2026',
      dataDocumento: DateTime.utc(2026, 12, 20),
      files: [fileInput('p1.jpg'), fileInput('p2.pdf')],
      isOnline: false,
    );

    expect(outcome.isQueuedOffline, isTrue);
    expect(api.calls, isEmpty);
    final row = await repo.getById(outcome.localId);
    expect(row, isNotNull);
    expect(row!.state, 'pendingSync');
    expect(row.magazzinoId, 'm1');
    expect(row.fornitoreId, 'f1');
    expect(row.numeroDocumento, '123/2026');
    expect(row.dataDocumento, '2026-12-20');
    final files = await repo.getFiles(outcome.localId);
    expect(files.map((f) => f.fileName).toList(), ['p1.jpg', 'p2.pdf']);
    expect(files.map((f) => f.numero).toList(), [1, 2]);
  });

  test('online success marks submitted with the server id and fires onUploaded', () async {
    api.response = DdtIngressoDto(
      id: 'srv-1',
      stato: 'Caricato',
      magazzinoId: 'm1',
      clientId: 'ignored',
      createdBy: 'u1',
      createdAt: DateTime.utc(2026, 12, 20),
    );
    final outcome = await queue.enqueue(
      magazzinoId: 'm1',
      files: [fileInput('p1.jpg')],
      isOnline: true,
    );

    expect(outcome.isSubmitted, isTrue);
    expect(outcome.serverDdtId, 'srv-1');
    expect(uploadedDocs.single.id, 'srv-1');
    final row = await repo.getById(outcome.localId);
    expect(row!.state, 'submitted');
    expect(row.serverDdtId, 'srv-1');
    expect(row.error, isNull);
  });

  test('transient transport/5xx failure keeps the row queued and retries with the SAME clientId', () async {
    api.failures.add(_dioError(status: 500));
    final outcome = await queue.enqueue(
      magazzinoId: 'm1',
      files: [fileInput('p1.jpg')],
      isOnline: true,
    );

    expect(outcome.isQueuedOffline, isTrue);
    var row = await repo.getById(outcome.localId);
    expect(row!.state, 'pendingSync');
    expect(row.error, isNull);

    await queue.processAll();

    row = await repo.getById(outcome.localId);
    expect(row!.state, 'submitted');
    expect(api.calls, hasLength(2));
    expect(api.calls[0].clientId, outcome.localId);
    expect(api.calls[1].clientId, outcome.localId);
    expect(api.calls[0].clientId, api.calls[1].clientId);
    expect(api.calls[1].files.single.localPath, '${tmp.path}/p1.jpg');
  });

  test('timeout is retried automatically because clientId makes the resend idempotent', () async {
    api.failures.add(_dioError(type: DioExceptionType.receiveTimeout));
    final outcome = await queue.enqueue(
      magazzinoId: 'm1',
      files: [fileInput('p1.jpg')],
      isOnline: true,
    );
    expect(outcome.isQueuedOffline, isTrue);
    expect((await repo.getById(outcome.localId))!.state, 'pendingSync');

    await queue.processAll();
    expect((await repo.getById(outcome.localId))!.state, 'submitted');
    expect(api.calls.map((c) => c.clientId).toSet(), {outcome.localId});
  });

  test('offline enqueue is flushed on reconnect by processAll', () async {
    final outcome = await queue.enqueue(
      magazzinoId: 'm1',
      files: [fileInput('p1.jpg')],
      isOnline: false,
    );
    expect(api.calls, isEmpty);

    await queue.processAll();

    final row = await repo.getById(outcome.localId);
    expect(row!.state, 'submitted');
    expect(api.calls.single.clientId, outcome.localId);
  });

  test('permanent 400 is surfaced as failed and never auto-retried', () async {
    api.failures.add(
      _dioError(status: 400, data: {'detail': 'File troppo grande'}),
    );
    final outcome = await queue.enqueue(
      magazzinoId: 'm1',
      files: [fileInput('p1.jpg')],
      isOnline: true,
    );

    expect(outcome.isFailed, isTrue);
    expect(outcome.error, contains('File troppo grande'));
    final row = await repo.getById(outcome.localId);
    expect(row!.state, 'failed');
    expect(row.error, contains('File troppo grande'));

    await queue.processAll();
    expect(api.calls, hasLength(1));
    expect((await repo.getById(outcome.localId))!.state, 'failed');
  });

  test('409 clientId reused with different content is permanent and explained', () async {
    api.failures.add(
      _dioError(status: 409, data: {'detail': 'Questo clientId è già stato usato per un altro documento'}),
    );
    final outcome = await queue.enqueue(
      magazzinoId: 'm1',
      files: [fileInput('p1.jpg')],
      isOnline: true,
    );

    expect(outcome.isFailed, isTrue);
    expect(outcome.error, contains('contenuto diverso'));
    expect((await repo.getById(outcome.localId))!.state, 'failed');
  });

  test('426 keeps the row queued, trips the latch and blocks sweeps until retry', () async {
    var marked = false;
    final latched = DdtUploadQueue(
      repo: repo,
      apiClient: api,
      onUpdateRequired: () => marked = true,
    );
    api.failures.add(
      _dioError(status: 426, data: {'code': 'app_update_required'}),
    );
    final outcome = await latched.enqueue(
      magazzinoId: 'm1',
      files: [fileInput('p1.jpg')],
      isOnline: true,
    );

    expect(outcome.isQueuedOffline, isTrue);
    expect(marked, isTrue);
    expect((await repo.getById(outcome.localId))!.state, 'pendingSync');

    await latched.processAll();
    expect(api.calls, hasLength(1));

    // Manual retry releases the latch and uses the same clientId.
    final retried = await latched.retry(outcome.localId);
    expect(retried.isSubmitted, isTrue);
    expect(api.calls[1].clientId, outcome.localId);
  });

  test('recoverInterrupted moves submitting back to pendingSync and processAll resends same clientId', () async {
    await repo.insert(
      clientId: 'client-in-flight',
      magazzinoId: 'm1',
      files: [fileInput('p1.jpg')],
      state: DdtUploadState.submitting,
    );

    final recovered = await queue.recoverInterrupted();
    expect(recovered, 1);
    expect((await repo.getById('client-in-flight'))!.state, 'pendingSync');

    await queue.processAll();
    expect((await repo.getById('client-in-flight'))!.state, 'submitted');
    expect(api.calls.single.clientId, 'client-in-flight');
  });

  test('failed row can be retried manually with the same clientId', () async {
    api.failures.add(_dioError(status: 400, data: {'detail': 'Magazzino non trovato'}));
    final outcome = await queue.enqueue(
      magazzinoId: 'm1',
      files: [fileInput('p1.jpg')],
      isOnline: true,
    );
    expect(outcome.isFailed, isTrue);

    final retried = await queue.retry(outcome.localId);
    expect(retried.isSubmitted, isTrue);
    expect(api.calls.map((c) => c.clientId).toList(), [outcome.localId, outcome.localId]);
  });

  test('successful upload removes pending page rows and deletes the local capture files', () async {
    final f = File('${tmp.path}/p1.jpg')..writeAsBytesSync([1, 2, 3]);
    final outcome = await queue.enqueue(
      magazzinoId: 'm1',
      files: [fileInput('p1.jpg')],
      isOnline: true,
    );

    expect(outcome.isSubmitted, isTrue);
    expect(await repo.getFiles(outcome.localId), isEmpty);
    expect(await f.exists(), isFalse);
    final row = await repo.getById(outcome.localId);
    expect(row!.state, 'submitted');
    expect(row.serverDdtId, 'srv-1');
  });

  test('a throwing onUploaded callback does not fail an accepted upload', () async {
    final throwing = DdtUploadQueue(
      repo: repo,
      apiClient: api,
      onUploaded: (_) => throw StateError('observer failed'),
    );
    addTearDown(throwing.dispose);

    final outcome = await throwing.enqueue(
      magazzinoId: 'm1',
      files: [fileInput('p1.jpg')],
      isOnline: true,
    );

    expect(outcome.isSubmitted, isTrue);
    expect((await repo.getById(outcome.localId))!.state, 'submitted');
  });

  test('retry of an already submitted row returns early without a second upload', () async {
    final outcome = await queue.enqueue(
      magazzinoId: 'm1',
      files: [fileInput('p1.jpg')],
      isOnline: true,
    );
    expect(api.calls, hasLength(1));

    final again = await queue.retry(outcome.localId);
    expect(again.isSubmitted, isTrue);
    expect(again.serverDdtId, outcome.serverDdtId);
    expect(api.calls, hasLength(1));
  });

  test('discard refuses a row currently submitting', () async {
    await repo.insert(
      clientId: 'client-in-flight',
      magazzinoId: 'm1',
      files: [fileInput('p1.jpg')],
      state: DdtUploadState.submitting,
    );
    expect(await queue.discard('client-in-flight'), isFalse);
    expect(await repo.getById('client-in-flight'), isNotNull);
  });

  test('transient failure retries on a bounded backoff timer while online', () async {
    final timerQueue = DdtUploadQueue(
      repo: repo,
      apiClient: api,
      isOnline: () => true,
      retryBackoff: const [Duration(milliseconds: 20), Duration(milliseconds: 20)],
    );
    addTearDown(timerQueue.dispose);
    api.failures.addAll([
      _dioError(status: 500),
      _dioError(status: 500),
    ]);

    final outcome = await timerQueue.enqueue(
      magazzinoId: 'm1',
      files: [fileInput('p1.jpg')],
      isOnline: true,
    );
    expect(outcome.isQueuedOffline, isTrue);
    expect(api.calls, hasLength(1));

    // Wait for the first backoff timer to fire, then the second, then success.
    for (var i = 0; i < 50 && (await repo.getById(outcome.localId))!.state != 'submitted'; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 15));
    }
    final row = await repo.getById(outcome.localId);
    expect(row!.state, 'submitted');
    expect(api.calls, hasLength(3));
    expect(api.calls.map((c) => c.clientId).toSet(), {outcome.localId});
  });

  test('transient retry backoff is bounded when the server keeps failing', () async {
    final timerQueue = DdtUploadQueue(
      repo: repo,
      apiClient: api,
      isOnline: () => true,
      retryBackoff: const [Duration(milliseconds: 15), Duration(milliseconds: 15)],
    );
    addTearDown(timerQueue.dispose);
    api.failures.addAll([
      _dioError(status: 500),
      _dioError(status: 500),
      _dioError(status: 500),
      _dioError(status: 500),
    ]);

    final outcome = await timerQueue.enqueue(
      magazzinoId: 'm1',
      files: [fileInput('p1.jpg')],
      isOnline: true,
    );
    await Future<void>.delayed(const Duration(milliseconds: 150));

    expect(api.calls, hasLength(3)); // initial + two bounded retries
    expect((await repo.getById(outcome.localId))!.state, 'pendingSync');
  });

  test('no automatic backoff timer is armed while offline', () async {
    final offlineQueue = DdtUploadQueue(
      repo: repo,
      apiClient: api,
      isOnline: () => false,
      retryBackoff: const [Duration(milliseconds: 15)],
    );
    addTearDown(offlineQueue.dispose);
    api.failures.add(_dioError(status: 500));

    await offlineQueue.enqueue(
      magazzinoId: 'm1',
      files: [fileInput('p1.jpg')],
      isOnline: true,
    );
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(api.calls, hasLength(1));
  });

  test('post-insert failure reconciles with the persisted row instead of asking to resubmit', () async {
    final repo = _ThrowOnceUpdateRepository(db);
    final api = _FakeDdtApiClient();
    final reconciled = DdtUploadQueue(repo: repo, apiClient: api);
    addTearDown(reconciled.dispose);

    final outcome = await reconciled.enqueue(
      magazzinoId: 'm1',
      files: [fileInput('p1.jpg')],
      isOnline: true,
    );

    expect(outcome.isQueuedOffline, isTrue);
    final row = await repo.getById(outcome.localId);
    expect(row, isNotNull);
    expect(row!.state, 'pendingSync');
    expect(api.calls, isEmpty); // the attempt aborted before the network call
  });

  test('discard removes the row and its local capture files; refuses submitted rows', () async {
    final f = File('${tmp.path}/p1.jpg')..writeAsBytesSync([1, 2, 3]);
    final outcome = await queue.enqueue(
      magazzinoId: 'm1',
      files: [fileInput('p1.jpg')],
      isOnline: false,
    );
    expect(await f.exists(), isTrue);

    final removed = await queue.discard(outcome.localId);
    expect(removed, isTrue);
    expect(await repo.getById(outcome.localId), isNull);
    expect(await repo.getFiles(outcome.localId), isEmpty);
    expect(await f.exists(), isFalse);

    final submitted = await queue.enqueue(
      magazzinoId: 'm1',
      files: [fileInput('p2.jpg')],
      isOnline: true,
    );
    expect(await queue.discard(submitted.localId), isFalse);
    expect(await repo.getById(submitted.localId), isNotNull);
  });

  group('order closed while queued (409 ordine_not_receivable)', () {
    DioException closed() => _dioError(status: 409, data: {'code': 'ordine_not_receivable'});

    Future<DdtUploadOutcome> enqueueWithOrder({bool isOnline = true}) => queue.enqueue(
      magazzinoId: 'm1',
      fornitoreId: 'f1',
      ordineFornitoreId: 'o1',
      files: [fileInput('p1.jpg')],
      isOnline: isOnline,
    );

    test('resends once without the order, same clientId and supplier', () async {
      api.failures.add(closed());
      final outcome = await enqueueWithOrder();

      expect(outcome.isSubmitted, isTrue);
      expect(outcome.ordineRimosso, isTrue);
      expect(api.calls.map((c) => c.ordineFornitoreId), ['o1', null]);
      expect(api.calls.map((c) => c.clientId).toSet(), {outcome.localId});
      expect(api.calls.last.fornitoreId, 'f1');
      expect((await repo.getById(outcome.localId))!.ordineFornitoreId, isNull);
    });

    test('a transient failure of the resend stays queued without the order', () async {
      api.failures.addAll([closed(), _dioError(status: 500)]);
      final outcome = await enqueueWithOrder();

      expect(outcome.isQueuedOffline, isTrue);
      expect(outcome.ordineRimosso, isTrue);
      var row = (await repo.getById(outcome.localId))!;
      expect(row.state, 'pendingSync');
      expect(row.ordineFornitoreId, isNull);

      await queue.processAll();
      row = (await repo.getById(outcome.localId))!;
      expect(row.state, 'submitted');
      expect(api.calls.last.ordineFornitoreId, isNull);
    });

    test('a permanent refusal of the resend fails with no third attempt', () async {
      api.failures.addAll([closed(), closed()]);
      final outcome = await enqueueWithOrder();

      expect(outcome.isFailed, isTrue);
      expect(outcome.ordineRimosso, isTrue);
      expect(api.calls, hasLength(2));
    });

    test('another 409 keeps the order and fails', () async {
      api.failures.add(_dioError(status: 409, data: {'code': 'client_id_reused'}));
      final outcome = await enqueueWithOrder();

      expect(outcome.isFailed, isTrue);
      expect(outcome.ordineRimosso, isFalse);
      expect(api.calls, hasLength(1));
      expect((await repo.getById(outcome.localId))!.ordineFornitoreId, 'o1');
    });

    test('a background sweep notifies once; the foreground paths do not', () async {
      var notices = 0;
      final notifying = DdtUploadQueue(
        repo: repo,
        apiClient: api,
        onOrdineRimosso: () => notices++,
      );
      addTearDown(notifying.dispose);

      api.failures.add(closed());
      await notifying.enqueue(
        magazzinoId: 'm1',
        ordineFornitoreId: 'o1',
        files: [fileInput('p0.jpg')],
        isOnline: true,
      );
      expect(notices, 0);

      await enqueueWithOrder(isOnline: false);
      api.failures.add(closed());
      await notifying.processAll();
      expect(notices, 1);
    });
  });
}
