// dart format width=100
// What the submit says about units.
//
// `convertiUnita` marks a row whose unit was set by a version that shows the conversion;
// `fattoreMostrato` is the factor the person saw, sent once. A row queued before the update, or one
// the server already holds and nobody touched, must go out so that it moves no stock: on the server
// a shown factor makes an unconverted row be computed again.

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:tasktap_mobile/data/local/app_database.dart';
import 'package:tasktap_mobile/data/reports/draft_report_repository.dart';
import 'package:tasktap_mobile/data/reports/import_server_report.dart';
import 'package:tasktap_mobile/data/reports/report_submit_api_client.dart';
import 'package:tasktap_mobile/data/reports/server_report_api_client.dart';
import 'package:tasktap_mobile/data/reports/server_report_dto.dart';
import 'package:tasktap_mobile/data/reports/submit_report_request.dart';
import 'package:tasktap_mobile/data/sync/submission_queue.dart';
import 'package:tasktap_mobile/presentation/providers/report_editor_providers.dart';

import '../reports/server_report_dto_test.dart' show backendFixture;

class _MockSubmit extends Mock implements ReportSubmitApiClient {}

class _FakeReq extends Fake implements SubmitReportRequest {}

class _Api extends ServerReportApiClient {
  _Api(this.materiali) : super(Dio());
  final List<Map<String, dynamic>> materiali;

  @override
  Future<ServerReportDto> fetchReport(String id) async =>
      ServerReportDto.fromJson({...backendFixture(), 'materiali': materiali});
}

const _rid = '11111111-1111-1111-1111-111111111111';

Map<String, dynamic> _server(String materialeId, {Object? fattore}) => {
  'materialeId': materialeId,
  'quantity': 2,
  'unitOfMeasure': 'box',
  'fattoreConversione': ?fattore,
};

void main() {
  setUpAll(() => registerFallbackValue(_FakeReq()));

  late AppDatabase db;
  late DraftReportRepository repo;
  late _MockSubmit api;
  SubmitReportRequest? sent;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = DraftReportRepository(db);
    api = _MockSubmit();
    sent = null;
  });
  tearDown(() => db.close());

  void serverAccepts() => when(
    () => api.submitReport(
      request: any(named: 'request'),
      idempotencyKey: any(named: 'idempotencyKey'),
    ),
  ).thenAnswer((inv) async {
    sent = inv.namedArguments[#request] as SubmitReportRequest;
    return const SubmitReportResponse(id: _rid, title: 't', stato: '1', inviatoAt: null);
  });

  void serverRefuses() => when(
    () => api.submitReport(
      request: any(named: 'request'),
      idempotencyKey: any(named: 'idempotencyKey'),
    ),
  ).thenThrow(
    DioException(
      requestOptions: RequestOptions(path: '/api/reports/submit'),
      response: Response(requestOptions: RequestOptions(path: '/'), statusCode: 500),
      type: DioExceptionType.badResponse,
    ),
  );

  Future<void> queue() => (db.update(db.draftReports)..where((r) => r.id.equals(_rid))).write(
    const DraftReportsCompanion(
      submissionState: Value('readyToSubmit'),
      idempotencyKey: Value('k'),
    ),
  );

  Future<void> localDraft({bool? converti, double? mostrato}) async {
    await db
        .into(db.draftReports)
        .insert(
          DraftReportsCompanion.insert(
            id: _rid,
            tenantId: 't1',
            createdAt: DateTime.utc(2026, 12, 30),
            title: 'Coda',
            insertedUserId: 'u1',
            locationId: 'l1',
            isLocalOnly: const Value(true),
          ),
        );
    await db
        .into(db.reportMateriali)
        .insert(
          ReportMaterialiCompanion.insert(
            id: 'm1',
            tenantId: 't1',
            createdAt: DateTime.utc(2026, 12, 30),
            reportId: _rid,
            materialeId: const Value('art-1'),
            quantity: 2,
            unitOfMeasure: const Value('box'),
            convertiUnita: converti == null ? const Value.absent() : Value(converti),
            fattoreMostrato: Value(mostrato),
          ),
        );
    await queue();
  }

  Future<Map<String, dynamic>> submitted() async {
    serverAccepts();
    await SubmissionQueue(repo: repo, apiClient: api).processAll();
    return (sent!.toJson()['materiali'] as List).single as Map<String, dynamic>;
  }

  test('a row written before the update goes out exactly as before', () async {
    await localDraft();

    expect(await submitted(), {
      'materialeId': 'art-1',
      'quantity': 2.0,
      'unitOfMeasure': 'box',
    });
  });

  test('a picked unit sends the marker and the factor shown', () async {
    await localDraft(converti: true, mostrato: 100);

    final row = await submitted();
    expect(row['convertiUnita'], isTrue);
    expect(row['fattoreMostrato'], 100);
  });

  test('a shown factor without the marker is never sent', () async {
    await localDraft(converti: false, mostrato: 100);

    final row = await submitted();
    expect(row.containsKey('convertiUnita'), isFalse);
    expect(row.containsKey('fattoreMostrato'), isFalse);
  });

  test('the shown factor is a one-time confirmation: cleared once the submit succeeds', () async {
    await localDraft(converti: true, mostrato: 100);
    await submitted();

    final row = (await repo.getMateriali(_rid)).single;
    expect(row.fattoreMostrato, isNull);
    expect(row.convertiUnita, isTrue);
  });

  test('a failed submit keeps the shown factor, so the retry says the same', () async {
    await localDraft(converti: true, mostrato: 100);
    serverRefuses();
    await SubmissionQueue(repo: repo, apiClient: api).processAll();

    expect((await repo.getMateriali(_rid)).single.fattoreMostrato, 100);
  });

  test('an imported report sent back untouched asks for nothing to be recomputed', () async {
    await importServerReport(
      db: db,
      api: _Api([_server('converted', fattore: 100), _server('unconverted')]),
      reportId: _rid,
    );
    await queue();
    serverAccepts();
    await SubmissionQueue(repo: repo, apiClient: api).processAll();

    final rows = {
      for (final m in (sent!.toJson()['materiali'] as List).cast<Map<String, dynamic>>())
        m['materialeId']: m,
    };
    expect(rows['converted']!['convertiUnita'], isTrue);
    expect(rows['unconverted']!.containsKey('convertiUnita'), isFalse);
    expect(rows.values.any((r) => r.containsKey('fattoreMostrato')), isFalse);
  });

  test('the editor reopens a row with its marker and factor, and a quantity edit keeps both', () async {
    await localDraft(converti: true, mostrato: 100);
    final notifier = ReportEditorNotifier(
      initialState: const ReportEditorState(reportId: _rid),
      repo: repo,
    );
    await notifier.ready;
    await notifier.updateMateriale(notifier.state.materialeRows.single.copyWith(quantity: 3));
    notifier.dispose();
    await queue();

    final row = await submitted();
    expect(row['quantity'], 3);
    expect(row['convertiUnita'], isTrue);
    expect(row['fattoreMostrato'], 100);
  });
}
