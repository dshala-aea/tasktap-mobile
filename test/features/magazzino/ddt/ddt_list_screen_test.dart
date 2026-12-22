// dart format width=100
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:tasktap_mobile/core/router/app_router.dart';
import 'package:tasktap_mobile/data/entitlements/entitlement_providers.dart';
import 'package:tasktap_mobile/data/entitlements/entitlement_repository.dart';
import 'package:tasktap_mobile/data/local/app_database.dart' hide Entitlement;
import 'package:tasktap_mobile/data/magazzino/ddt_api_client.dart';
import 'package:tasktap_mobile/data/magazzino/ddt_pending_repository.dart';
import 'package:tasktap_mobile/data/magazzino/ddt_pending_state.dart';
import 'package:tasktap_mobile/data/sync/connectivity_provider.dart';
import 'package:tasktap_mobile/data/sync/pending_sync_count_provider.dart';
import 'package:tasktap_mobile/data/sync/sync_service.dart'
    show appDatabaseProvider, lastSyncProvider;
import 'package:tasktap_mobile/features/magazzino/ddt/ddt_list_screen.dart';

class _FakeConnectivity extends ConnectivityNotifier {
  _FakeConnectivity(this._value);
  final bool _value;

  @override
  Future<bool> build() async => _value;
}

class _FakeDdtApiClient extends DdtApiClient {
  _FakeDdtApiClient() : super(Dio());

  DdtListPage page = const DdtListPage(
    items: [],
    page: 1,
    pageSize: 50,
    totalItems: 0,
    totalPages: 0,
  );
  List<String?> listStatos = [];
  List<int> listPages = [];
  final Map<int, DdtListPage> pagesByNumber = {};
  List<DdtListPage> pages = [];
  Object? listError;
  DdtIngressoDto? detail;
  final List<({String clientId, int files})> uploads = [];
  final List<Object> uploadFailures = [];

  @override
  Future<DdtListPage> listDdt({
    String? stato,
    String? fornitoreId,
    String? q,
    int page = 1,
    int pageSize = 50,
  }) async {
    listStatos.add(stato);
    listPages.add(page);
    final error = listError;
    if (error != null) throw error;
    final byPage = pagesByNumber[page];
    if (byPage != null) return byPage;
    if (pages.isNotEmpty) return pages.removeAt(0);
    return this.page;
  }

  @override
  Future<DdtIngressoDto> getDdt(String id) async {
    final d = detail;
    if (d != null) return d;
    return DdtIngressoDto(
      id: id,
      stato: 'Caricato',
      magazzinoId: 'm1',
      clientId: 'c1',
      createdBy: 'u1',
      createdAt: DateTime.utc(2026, 12, 20),
    );
  }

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
    uploads.add((clientId: clientId, files: files.length));
    if (uploadFailures.isNotEmpty) throw uploadFailures.removeAt(0);
    return DdtIngressoDto(
      id: 'srv-new',
      stato: 'Caricato',
      magazzinoId: magazzinoId,
      clientId: clientId,
      createdBy: 'u1',
      createdAt: DateTime.utc(2026, 12, 20),
    );
  }
}

DdtIngressoListItemDto _item({
  required String id,
  required String stato,
  String? numero,
  int pagine = 1,
}) => DdtIngressoListItemDto(
  id: id,
  stato: stato,
  numeroDocumento: numero,
  dataDocumento: '2026-12-20',
  magazzinoId: 'm1',
  pagine: pagine,
  createdBy: 'u1',
  createdAt: DateTime.utc(2026, 12, 20, 9, 30),
);

void main() {
  late AppDatabase db;
  late DdtPendingRepository repo;
  late _FakeDdtApiClient api;
  late Directory tmp;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    repo = DdtPendingRepository(db);
    api = _FakeDdtApiClient();
    tmp = await Directory.systemTemp.createTemp('ddt-list-test');
  });

  tearDown(() async {
    await db.close();
    if (await tmp.exists()) await tmp.delete(recursive: true);
  });

  Entitlement entitlement() => Entitlement(
    features: const {'magazzino'},
    capabilities: const {'magazzino.ddt.read', 'magazzino.ddt.write'},
    seatType: 'office',
    fetchedAt: DateTime.utc(2026, 12, 20),
  );

  List<Override> overrides({required bool online, Entitlement? ent}) => [
    appDatabaseProvider.overrideWithValue(db),
    ddtApiClientProvider.overrideWithValue(api),
    isOnlineProvider.overrideWithValue(online),
    connectivityProvider.overrideWith(() => _FakeConnectivity(online)),
    pendingSyncCountProvider.overrideWith(
      (ref) => Stream.value((pending: 0, failed: 0)),
    ),
    lastSyncProvider.overrideWith((ref) => Stream.value(DateTime(2026, 12, 20))),
    cachedEntitlementProvider.overrideWith((ref) async => ent ?? entitlement()),
  ];

  Future<void> pumpList(
    WidgetTester tester, {
    bool online = true,
    Duration pollInterval = const Duration(seconds: 5),
  }) async {
    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => DdtListScreen(pollInterval: pollInterval),
        ),
        GoRoute(
          path: AppRoutes.altroMagazzinoDdtNuova,
          builder: (_, _) => const Scaffold(body: Text('rotta nuova')),
        ),
        GoRoute(
          path: '/altro/magazzino/ddt/:id',
          builder: (_, state) =>
              Scaffold(body: Text('detail ${state.pathParameters['id']}')),
        ),
      ],
    );
    tester.view.physicalSize = const Size(800, 1800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ProviderScope(
        retry: (_, _) => null,
        overrides: overrides(online: online),
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> waitIo(WidgetTester tester) async {
    await tester.runAsync(() async {
      for (var i = 0; i < 40; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await tester.pump();
      }
    });
    await tester.pumpAndSettle();
  }

  Future<void> cleanup(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
  }

  DdtPendingFileInput pendingFile(String name) => DdtPendingFileInput(
    localPath: '${tmp.path}/$name',
    fileName: name,
    contentType: 'image/jpeg',
    sizeBytes: 1000,
  );

  testWidgets('shows server documents with status badges and local outbox rows', (tester) async {
    api.page = DdtListPage(
      items: [
        _item(id: 'd1', stato: 'DaRivedere', numero: '123/2026', pagine: 2),
        _item(id: 'd2', stato: 'Caricato'),
      ],
      page: 1,
      pageSize: 50,
      totalItems: 2,
      totalPages: 1,
    );
    await repo.insert(
      clientId: 'local-pending',
      magazzinoId: 'm1',
      numeroDocumento: '55/2026',
      files: [pendingFile('p1.jpg')],
      state: DdtUploadState.pendingSync,
    );
    await repo.insert(
      clientId: 'local-failed',
      magazzinoId: 'm1',
      files: [pendingFile('p2.jpg')],
      state: DdtUploadState.failed,
    );
    await repo.updateState(
      id: 'local-failed',
      state: DdtUploadState.failed,
      error: 'File troppo grande.',
    );

    await pumpList(tester);
    await tester.pumpAndSettle();

    expect(find.text('DDT in ingresso'), findsOneWidget);
    expect(find.text('Sul dispositivo'), findsOneWidget);
    expect(find.text('IN CODA'), findsOneWidget);
    expect(find.text('DA RIPROVARE'), findsOneWidget);
    expect(find.text('File troppo grande.'), findsOneWidget);
    expect(find.text('DDT 123/2026'), findsOneWidget);
    expect(find.text('DDT senza numero'), findsOneWidget);
    expect(find.text('DA RIVEDERE'), findsOneWidget);
    expect(find.text('CARICATO'), findsOneWidget);
    await cleanup(tester);
  });

  testWidgets('tapping a filter chip requests the matching stato', (tester) async {
    await pumpList(tester);
    expect(api.listStatos, [null]);

    await tester.tap(find.text('Da rivedere'));
    await tester.pumpAndSettle();

    expect(api.listStatos.last, 'DaRivedere');
    await cleanup(tester);
  });

  testWidgets('loads further pages with Carica altri using totalPages', (tester) async {
    api.page = DdtListPage(
      items: [_item(id: 'd1', stato: 'DaRivedere', numero: '1')],
      page: 1,
      pageSize: 50,
      totalItems: 2,
      totalPages: 2,
    );
    api.pagesByNumber[2] = DdtListPage(
      items: [_item(id: 'd2', stato: 'Caricato', numero: '2')],
      page: 2,
      pageSize: 50,
      totalItems: 2,
      totalPages: 2,
    );
    await pumpList(tester);

    expect(find.text('DDT 1'), findsOneWidget);
    expect(find.text('Carica altri'), findsOneWidget);
    expect(api.listPages, [1]);

    await tester.tap(find.text('Carica altri'));
    await tester.pumpAndSettle();

    expect(api.listPages, contains(2));
    expect(find.text('DDT 2'), findsOneWidget);
    expect(find.text('Carica altri'), findsNothing);
    await cleanup(tester);
  });

  testWidgets('retry of a failed local upload resends the same clientId', (tester) async {
    await repo.insert(
      clientId: 'local-failed',
      magazzinoId: 'm1',
      files: [pendingFile('p2.jpg')],
      state: DdtUploadState.failed,
    );
    await tester.pumpWidget(const SizedBox.shrink()); // dispose previous tree if any

    await pumpList(tester);
    await tester.tap(find.text('Riprova'));
    await waitIo(tester);

    expect(api.uploads, hasLength(1));
    expect(api.uploads.single.clientId, 'local-failed');
    final row = await tester.runAsync(() => repo.getById('local-failed'));
    expect(row!.state, 'submitted');
    expect(row.serverDdtId, 'srv-new');
    await tester.pump(const Duration(seconds: 4));
    await cleanup(tester);
  });

  for (final refusedAgain in [false, true]) {
    testWidgets('retry of a closed order tells the user (refused again: $refusedAgain)', (
      tester,
    ) async {
      DioException refusal(String code) => DioException(
        requestOptions: RequestOptions(path: '/api/ddt-ingressi'),
        type: DioExceptionType.badResponse,
        response: Response(
          requestOptions: RequestOptions(path: '/api/ddt-ingressi'),
          statusCode: 409,
          data: {'code': code, 'detail': 'Rifiutato dal server'},
        ),
      );
      api.uploadFailures.addAll([
        refusal('ordine_not_receivable'),
        if (refusedAgain) refusal('client_id_reused'),
      ]);
      await repo.insert(
        clientId: 'local-failed',
        magazzinoId: 'm1',
        ordineFornitoreId: 'o1',
        files: [pendingFile('p1.jpg')],
        state: DdtUploadState.failed,
      );
      await pumpList(tester);
      await tester.tap(find.text('Riprova'));
      await tester.pump();
      await waitIo(tester);

      expect(api.uploads, hasLength(2));
      expect(
        find.textContaining(
          refusedAgain
              ? "L'ordine scelto è stato chiuso ed è stato rimosso dal DDT."
              : "L'ordine scelto è stato chiuso: il DDT viene inviato senza ordine.",
        ),
        findsOneWidget,
      );
      await tester.pump(const Duration(seconds: 4));
      await cleanup(tester);
    });
  }

  testWidgets('discard removes a failed local row after confirmation', (tester) async {
    final file = File('${tmp.path}/p3.jpg')..writeAsBytesSync([1, 2, 3]);
    await repo.insert(
      clientId: 'local-discard',
      magazzinoId: 'm1',
      files: [pendingFile('p3.jpg')],
      state: DdtUploadState.failed,
    );
    await pumpList(tester);

    await tester.tap(find.text('Rimuovi'));
    await tester.pumpAndSettle();
    expect(find.text('Rimuovere il DDT dalla coda?'), findsOneWidget);
    await tester.tap(find.text('Rimuovi').last);
    await waitIo(tester);

    expect(await tester.runAsync(() => repo.getById('local-discard')), isNull);
    expect(file.existsSync(), isFalse);
    await tester.pump(const Duration(seconds: 4));
    await cleanup(tester);
  });

  testWidgets('polls while a document is processing and stops on the final status', (
    tester,
  ) async {
    api.pages = [
      DdtListPage(
        items: [_item(id: 'd1', stato: 'Caricato', numero: '1')],
        page: 1,
        pageSize: 50,
        totalItems: 1,
        totalPages: 1,
      ),
      DdtListPage(
        items: [_item(id: 'd1', stato: 'DaRivedere', numero: '1')],
        page: 1,
        pageSize: 50,
        totalItems: 1,
        totalPages: 1,
      ),
    ];
    await pumpList(tester, pollInterval: const Duration(seconds: 2));
    expect(find.text('CARICATO'), findsOneWidget);
    expect(api.listStatos, hasLength(1));

    await tester.pump(const Duration(milliseconds: 2100));
    await tester.pump();
    await tester.pump();

    expect(api.listStatos.length, greaterThanOrEqualTo(2));
    expect(find.text('DA RIVEDERE'), findsOneWidget);
    await cleanup(tester);
  });

  testWidgets('offline shows the offline notice while local queue remains visible', (
    tester,
  ) async {
    await repo.insert(
      clientId: 'local-pending',
      magazzinoId: 'm1',
      numeroDocumento: '77',
      files: [pendingFile('p1.jpg')],
      state: DdtUploadState.pendingSync,
    );
    await pumpList(tester, online: false);

    expect(find.text('DDT non disponibili offline'), findsOneWidget);
    expect(find.text('Sul dispositivo'), findsOneWidget);
    expect(find.text('DDT 77'), findsOneWidget);
    expect(find.text('IN CODA'), findsOneWidget);
    await cleanup(tester);
  });

  testWidgets('tapping a server document opens its detail route', (tester) async {
    api.page = DdtListPage(
      items: [_item(id: 'd1', stato: 'DaRivedere', numero: '123')],
      page: 1,
      pageSize: 50,
      totalItems: 1,
      totalPages: 1,
    );
    await pumpList(tester);

    await tester.tap(find.text('DDT 123'));
    await tester.pumpAndSettle();

    expect(find.text('detail d1'), findsOneWidget);
    await cleanup(tester);
  });

  testWidgets('new DDT header action is hidden without ddt.write', (tester) async {
    final readOnly = Entitlement(
      features: const {'magazzino'},
      capabilities: const {'magazzino.ddt.read'},
      seatType: 'office',
      fetchedAt: DateTime.utc(2026, 12, 20),
    );
    await tester.pumpWidget(const SizedBox.shrink());
    final router = GoRouter(
      routes: [
        GoRoute(path: '/', builder: (_, _) => const DdtListScreen()),
      ],
    );
    await tester.pumpWidget(
      ProviderScope(
        retry: (_, _) => null,
        overrides: overrides(online: true, ent: readOnly),
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await tester.pumpAndSettle();
    // The camera header action is only drawn for writers.
    expect(find.bySemanticsLabel('Nuovo DDT'), findsNothing);
    await cleanup(tester);
  });
}
