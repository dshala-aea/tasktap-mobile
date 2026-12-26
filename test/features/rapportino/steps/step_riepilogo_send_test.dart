// Signing page: total hours, customer copy address (audit D11) and deleting the customer's
// signature (D20).
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tasktap_mobile/core/widgets/app_button.dart';
import 'package:tasktap_mobile/data/local/app_database.dart';
import 'package:tasktap_mobile/data/reports/customer_copy_recipient_store.dart';
import 'package:tasktap_mobile/data/reports/draft_report_repository.dart';
import 'package:tasktap_mobile/data/sync/connectivity_provider.dart';
import 'package:tasktap_mobile/data/sync/sync_service.dart';
import 'package:tasktap_mobile/data/users/user_signature_api_client.dart';
import 'package:tasktap_mobile/features/rapportino/steps/step_riepilogo.dart';
import 'package:tasktap_mobile/presentation/providers/report_editor_providers.dart';
import 'package:tasktap_mobile/presentation/providers/schedule_providers.dart';

import 'dart:typed_data';

const _reportId = 'draft-s';

class _NoSignature implements UserSignatureApiClient {
  const _NoSignature();
  @override
  Future<Uint8List?> fetchSavedSignatureContent() async => null;
  @override
  Future<UserSignatureUploadResult> uploadSignature(Uint8List bytes) => throw UnimplementedError();
}

void main() {
  late ProviderContainer container;

  Future<void> pump(WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({
      'customer_copy.recipient.$_reportId': 'cliente@example.com',
    });
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await db
        .into(db.draftReports)
        .insert(
          DraftReportsCompanion.insert(
            id: _reportId,
            tenantId: 'tenant-1',
            createdAt: DateTime.utc(2026, 1, 1),
            title: 'T',
            insertedUserId: 'user-1',
            locationId: 'loc-1',
            customerId: const Value('cust-1'),
            materialiNotRequired: const Value(true),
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
            hoursWorked: const Value(0.25),
          ),
        );
    container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        isOnlineProvider.overrideWithValue(true),
        userSignatureApiClientProvider.overrideWithValue(const _NoSignature()),
        allCustomersProvider.overrideWith((ref) => Stream.value(const <Customer>[])),
        reportEditorProvider(_reportId).overrideWith(
          (ref) => ReportEditorNotifier(
            initialState: ReportEditorState(
              reportId: _reportId,
              tenantId: 'tenant-1',
              insertedUserId: 'user-1',
              title: 'T',
              customerId: 'cust-1',
              locationId: 'loc-1',
              materialiNotRequired: true,
              customerSignatureAllegatoId: 'sig-1',
              customerSignatureLocalPath: '/nowhere.png',
            ),
            repo: DraftReportRepository(db),
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    tester.view.physicalSize = const Size(400, 2600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          home: Scaffold(body: StepRiepilogo(reportId: _reportId)),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump(const Duration(milliseconds: 200));
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 10));
  }

  Future<String?> stored() => container.read(customerCopyRecipientStoreProvider).read(_reportId);

  VoidCallback? invia(WidgetTester tester) => tester
      .widget<AppButton>(find.widgetWithText(AppButton, 'Invia rapporto di intervento'))
      .onPressed;

  testWidgets('total hours keep a quarter hour', (tester) async {
    await pump(tester);
    expect(find.text('0,25 h'), findsOneWidget);
    await finish(tester);
  });

  testWidgets('an emptied or invalid copy address is forgotten and blocks sending', (
    tester,
  ) async {
    await pump(tester);
    expect(invia(tester), isNotNull);
    final email = find.byKey(const ValueKey('customer-copy-email'));
    // The name a screen reader gives the field, not only the text above it.
    expect(tester.getSemantics(email).label, contains('EMAIL DEL CLIENTE'));

    await tester.enterText(email, '');
    await tester.pump();
    expect(await stored(), '');
    expect(find.text('Inserisci un indirizzo email valido'), findsOneWidget);
    expect(invia(tester), isNull);

    await tester.enterText(email, 'mario@');
    await tester.pump();
    expect(await stored(), '');
    expect(invia(tester), isNull);

    await tester.enterText(email, 'mario@example.com');
    await tester.pump();
    expect(await stored(), 'mario@example.com');
    expect(invia(tester), isNotNull);

    await tester.enterText(email, '');
    await tester.pump();
    await tester.tap(find.byType(SwitchListTile));
    await tester.pump();
    expect(await stored(), '');
    expect(invia(tester), isNotNull);
    await finish(tester);
  });

  testWidgets('deleting the signature lifts the copy-address block', (tester) async {
    await pump(tester);
    await tester.enterText(find.byKey(const ValueKey('customer-copy-email')), '');
    await tester.pump();
    expect(invia(tester), isNull);

    await tester.tap(find.widgetWithText(TextButton, 'Cancella'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Elimina firma'));
    await tester.pumpAndSettle();
    expect(invia(tester), isNotNull);
    await finish(tester);
  });

  testWidgets('deleting the customer signature asks first', (tester) async {
    await pump(tester);
    ReportEditorState state() => container.read(reportEditorProvider(_reportId));
    final clear = find.widgetWithText(TextButton, 'Cancella');

    await tester.tap(clear);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Annulla'));
    await tester.pumpAndSettle();
    expect(state().customerSignatureAllegatoId, 'sig-1');

    await tester.tap(clear);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Elimina firma'));
    await tester.pumpAndSettle();
    expect(state().customerSignatureAllegatoId, isNull);
    await finish(tester);
  });
}
