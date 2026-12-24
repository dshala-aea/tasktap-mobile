// What the AI signing screen tells the technician after "invia" (audit D03), with the real
// SubmissionQueue over an in-memory database and a fake API.
import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:tasktap_mobile/data/local/app_database.dart';
import 'package:tasktap_mobile/data/reports/draft_report_repository.dart';
import 'package:tasktap_mobile/data/reports/report_submit_api_client.dart';
import 'package:tasktap_mobile/data/reports/submit_report_request.dart';
import 'package:tasktap_mobile/data/sync/submission_queue.dart';
import 'package:tasktap_mobile/data/sync/submission_queue_watcher.dart';
import 'package:tasktap_mobile/data/sync/sync_service.dart';
import 'package:tasktap_mobile/domain/reports/customer_signature_absence_reason.dart';
import 'package:tasktap_mobile/features/rapportino/ai_report/ai_sign_screen.dart';
import 'package:tasktap_mobile/presentation/providers/report_editor_providers.dart';

const _reportId = 'draft-ai';
const _sent = 'Rapporto inviato all\'ufficio';

class _Api implements ReportSubmitApiClient {
  const _Api(this.onSubmit);
  final Future<SubmitReportResponse> Function() onSubmit;

  @override
  Future<ReportAttachmentUploadResponse> uploadAttachment({
    required String reportId,
    required String localPath,
    required String fileName,
    required String contentType,
    String? kind,
    double? capturedLatitude,
    double? capturedLongitude,
    DateTime? capturedAt,
  }) async => throw UnimplementedError();

  @override
  Future<SubmitReportResponse> submitReport({
    required SubmitReportRequest request,
    required String idempotencyKey,
  }) => onSubmit();
}

DioException _error(int? status) {
  final options = RequestOptions(path: '/api/reports/submit');
  return DioException(
    requestOptions: options,
    type: status == null ? DioExceptionType.connectionError : DioExceptionType.badResponse,
    response: status == null ? null : Response(requestOptions: options, statusCode: status),
  );
}

void main() {
  Future<AppDatabase> pump(
    WidgetTester tester, {
    required Future<SubmitReportResponse> Function() onSubmit,
    bool signed = false,
  }) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await db
        .into(db.draftReports)
        .insert(
          DraftReportsCompanion.insert(
            id: _reportId,
            tenantId: 'tenant-1',
            createdAt: DateTime.utc(2026, 1, 1),
            title: 'Caldaia',
            insertedUserId: 'user-1',
            locationId: 'loc-1',
            submissionState: const Value('draft'),
          ),
        );
    await db
        .into(db.reportStaffTable)
        .insert(
          ReportStaffTableCompanion.insert(
            id: 'staff-1',
            tenantId: 'tenant-1',
            createdAt: DateTime.utc(2026, 1, 1),
            reportId: _reportId,
            userId: 'user-1',
            // A timer row: no typed hours, only the start and end.
            startTime: Value(DateTime.utc(2026, 1, 1, 8)),
            endTime: Value(DateTime.utc(2026, 1, 1, 8, 20)),
          ),
        );
    final repo = DraftReportRepository(db);
    final container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        realSubmissionQueueProvider.overrideWithValue(
          SubmissionQueue(
            repo: repo,
            apiClient: _Api(onSubmit),
            isOnline: () => true,
            recheckOnline: () async => false,
          ),
        ),
        reportEditorProvider(_reportId).overrideWith(
          (ref) => ReportEditorNotifier(
            initialState: ReportEditorState(
              reportId: _reportId,
              tenantId: 'tenant-1',
              insertedUserId: 'user-1',
              title: 'Caldaia',
              customerSignatureAbsenceReason: signed
                  ? null
                  : CustomerSignatureAbsenceReason.values.first,
              customerSignatureAllegatoId: signed ? 'sig-1' : null,
              customerSignatureLocalPath: signed ? '/nowhere.png' : null,
            ),
            repo: repo,
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    tester.view.physicalSize = const Size(400, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(
          routerConfig: GoRouter(
            initialLocation: '/sign',
            routes: [
              GoRoute(
                path: '/sign',
                builder: (_, _) => const AiSignScreen(reportId: _reportId),
              ),
              GoRoute(
                path: '/:a(.*)',
                builder: (_, _) => const Scaffold(body: Text('altrove')),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return db;
  }

  Future<void> send(WidgetTester tester) async {
    await tester.tap(find.text('Invia senza firma'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
  }

  // Let the toast timer run out, then flush drift's stream-close timer.
  Future<void> finish(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 10));
  }

  testWidgets('a sent report is announced as sent', (tester) async {
    await pump(tester, onSubmit: () async => const SubmitReportResponse(id: _reportId, title: 'T', stato: 'Inviato', inviatoAt: null));
    await send(tester);
    expect(find.text(_sent), findsOneWidget);
    await finish(tester);
  });

  testWidgets('with nothing reachable it says queued, never sent', (tester) async {
    final db = await pump(tester, onSubmit: () async => throw _error(null));
    await send(tester);
    expect(find.text(_sent), findsNothing);
    expect(find.textContaining('verrà inviato appena possibile'), findsOneWidget);
    final row = await db.select(db.draftReports).getSingle();
    expect(row.submissionState, 'readyToSubmit');
    await finish(tester);
  });

  testWidgets('a refused report stays on screen with the error', (tester) async {
    final db = await pump(tester, onSubmit: () async => throw _error(400));
    await send(tester);
    expect(find.text(_sent), findsNothing);
    expect(find.text('altrove'), findsNothing);
    final row = await db.select(db.draftReports).getSingle();
    expect(row.submissionState, 'failed');
    expect(find.text(row.submissionError!), findsOneWidget);
    await finish(tester);
  });

  testWidgets('a stale 409 cannot be retried from here', (tester) async {
    await pump(tester, onSubmit: () async => throw _error(409));
    await send(tester);
    expect(find.text(kStaleSubmitConflictMessage), findsOneWidget);
    await tester.tap(find.text('Invia senza firma'));
    await tester.pump();
    expect(find.text('Invio in corso…'), findsNothing);
    await finish(tester);
  });

  testWidgets('hours include timer time and keep two decimals', (tester) async {
    await pump(tester, onSubmit: () async => throw UnimplementedError());
    expect(find.text('0,33 h'), findsOneWidget);
    await finish(tester);
  });

  testWidgets('deleting the signature asks first', (tester) async {
    await pump(tester, signed: true, onSubmit: () async => throw UnimplementedError());
    await tester.tap(find.byKey(const ValueKey('ai-sign-clear')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Annulla'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('ai-sign-clear')), findsOneWidget);
    await finish(tester);
  });
}
