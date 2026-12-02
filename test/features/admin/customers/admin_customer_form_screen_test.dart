// test/features/admin/customers/admin_customer_form_screen_test.dart
//
// Gap 11 of the feature audit: the create/edit customer form had no isActive toggle even though
// `AdminApiClient.updateCustomer` already supports setting it.
import 'package:dio/dio.dart';
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:tasktap_mobile/core/widgets/widgets.dart';
import 'package:tasktap_mobile/data/api/dio_client.dart';
import 'package:tasktap_mobile/data/local/app_database.dart';
import 'package:tasktap_mobile/data/sync/connectivity_provider.dart';
import 'package:tasktap_mobile/data/sync/sync_service.dart';
import 'package:tasktap_mobile/features/admin/customers/admin_customer_form_screen.dart';

class MockDio extends Mock implements Dio {}

Response<T> _okResponse<T>(T data, String path) =>
    Response<T>(data: data, statusCode: 200, requestOptions: RequestOptions(path: path));

void main() {
  setUpAll(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    registerFallbackValue(RequestOptions(path: '/'));
  });

  late AppDatabase db;
  late MockDio mockDio;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    mockDio = MockDio();
  });

  tearDown(() async => db.close());

  Widget wrap(Widget child) => ProviderScope(retry: (_, _) => null, 
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      dioProvider.overrideWithValue(mockDio),
      isOnlineProvider.overrideWithValue(true),
    ],
    child: MaterialApp(home: child),
  );

  // Mirrors the `setSurfaceSize` + explicit-unmount convention documented in
  // admin_cantiere_detail_screen_test.dart: a tall surface so a field near the bottom of the
  // form's ListView isn't laid out below the fold, and an explicit unmount before the test ends
  // so any Drift stream subscription in the tree doesn't leave a pending Timer behind.
  Future<void> pump(WidgetTester tester, Widget child) async {
    await tester.binding.setSurfaceSize(const Size(800, 1600));
    await tester.pumpWidget(wrap(child));
    await tester.pumpAndSettle();
  }

  Future<void> teardown(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await tester.binding.setSurfaceSize(null);
  }

  group('AdminCustomerFormScreen — isActive toggle (Gap 11)', () {
    testWidgets('does not show the toggle in create mode', (tester) async {
      await pump(tester, const AdminCustomerFormScreen());

      expect(find.byType(AppToggle), findsNothing);

      await teardown(tester);
    });

    testWidgets('shows the toggle pre-filled from the cached customer in edit mode', (
      tester,
    ) async {
      await db
          .into(db.customers)
          .insert(
            CustomersCompanion.insert(
              id: 'cust-1',
              tenantId: 'tenant-1',
              createdAt: DateTime.utc(2026, 1, 1),
              companyName: 'ACME Srl',
              isActive: const Value(false),
            ),
          );

      await pump(tester, const AdminCustomerFormScreen(customerId: 'cust-1'));

      final toggle = tester.widget<AppToggle>(find.byType(AppToggle));
      expect(toggle.value, isFalse);

      await teardown(tester);
    });

    testWidgets('toggling and saving sends the flipped isActive to updateCustomer', (
      tester,
    ) async {
      await db
          .into(db.customers)
          .insert(
            CustomersCompanion.insert(
              id: 'cust-1',
              tenantId: 'tenant-1',
              createdAt: DateTime.utc(2026, 1, 1),
              companyName: 'ACME Srl',
              isActive: const Value(true),
            ),
          );
      when(
        () => mockDio.put<dynamic>('/api/customers/cust-1', data: any(named: 'data')),
      ).thenAnswer((_) async => _okResponse(null, '/api/customers/cust-1'));

      await pump(tester, const AdminCustomerFormScreen(customerId: 'cust-1'));

      await tester.tap(find.byType(AppToggle));
      await tester.pumpAndSettle();
      expect(tester.widget<AppToggle>(find.byType(AppToggle)).value, isFalse);

      await tester.tap(find.text('Salva modifiche'));
      await tester.pumpAndSettle();

      final captured = verify(
        () => mockDio.put<dynamic>('/api/customers/cust-1', data: captureAny(named: 'data')),
      ).captured.single as Map;
      expect(captured['isActive'], isFalse);

      await teardown(tester);
    });
  });

  group('AdminCustomerFormScreen — duplicate warning', () {
    void stubCreate() {
      when(
        () => mockDio.post<Map<String, dynamic>>(
          '/api/customers',
          data: any(named: 'data'),
        ),
      ).thenAnswer((_) async => _okResponse({'id': 'new-1'}, '/api/customers'));
    }

    void stubDuplicates(List<Map<String, dynamic>> matches) {
      when(
        () => mockDio.get<Map<String, dynamic>>(
          '/api/customers/duplicate-check',
          queryParameters: any(named: 'queryParameters'),
        ),
      ).thenAnswer(
        (_) async => _okResponse({'matches': matches}, '/api/customers/duplicate-check'),
      );
    }

    const match = {
      'id': 'c1',
      'companyName': 'Acme Srl',
      'taxId': '01234567890',
      'isActive': true,
      'reason': 'taxId',
    };

    Future<void> fillAndSubmit(WidgetTester tester) async {
      await pump(tester, const AdminCustomerFormScreen());
      await tester.enterText(find.byType(TextField).first, 'Acme');
      await tester.tap(find.text('Crea cliente'));
      await tester.pumpAndSettle();
    }

    testWidgets('shows the warning and creates anyway', (tester) async {
      stubCreate();
      stubDuplicates([match]);

      await fillAndSubmit(tester);

      expect(find.text('Possibile cliente esistente'), findsOneWidget);
      expect(find.text('Acme Srl'), findsOneWidget);

      await tester.tap(find.text('Crea comunque'));
      await tester.pumpAndSettle();

      verify(
        () => mockDio.post<Map<String, dynamic>>('/api/customers', data: any(named: 'data')),
      ).called(1);
      await teardown(tester);
    });

    testWidgets('cancelling the warning creates nothing', (tester) async {
      stubCreate();
      stubDuplicates([match]);

      await fillAndSubmit(tester);

      expect(find.text('Possibile cliente esistente'), findsOneWidget);
      await tester.tap(find.text('Annulla'));
      await tester.pumpAndSettle();

      verifyNever(
        () => mockDio.post<Map<String, dynamic>>('/api/customers', data: any(named: 'data')),
      );
      // The form is not stuck: the submit button is enabled again.
      final button = tester.widget<AppButton>(
        find.widgetWithText(AppButton, 'Crea cliente'),
      );
      expect(button.onPressed != null, isTrue);
      await teardown(tester);
    });

    testWidgets('creates directly when no duplicate', (tester) async {
      stubCreate();
      stubDuplicates([]);

      await fillAndSubmit(tester);

      expect(find.text('Possibile cliente esistente'), findsNothing);
      verify(
        () => mockDio.post<Map<String, dynamic>>('/api/customers', data: any(named: 'data')),
      ).called(1);
      await teardown(tester);
    });

    testWidgets('fails open when the check errors', (tester) async {
      stubCreate();
      when(
        () => mockDio.get<Map<String, dynamic>>(
          '/api/customers/duplicate-check',
          queryParameters: any(named: 'queryParameters'),
        ),
      ).thenThrow(
        DioException(
          requestOptions: RequestOptions(path: '/api/customers/duplicate-check'),
        ),
      );

      await fillAndSubmit(tester);

      verify(
        () => mockDio.post<Map<String, dynamic>>('/api/customers', data: any(named: 'data')),
      ).called(1);
      await teardown(tester);
    });
  });
}
