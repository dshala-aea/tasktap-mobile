// dart format width=100
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tasktap_mobile/data/local/app_database.dart';
import 'package:tasktap_mobile/data/magazzino/ddt_api_client.dart';
import 'package:tasktap_mobile/data/magazzino/magazzino_api_client.dart';
import 'package:tasktap_mobile/data/sync/connectivity_provider.dart';
import 'package:tasktap_mobile/data/sync/pending_sync_count_provider.dart';
import 'package:tasktap_mobile/data/sync/sync_service.dart'
    show appDatabaseProvider, lastSyncProvider;
import 'package:tasktap_mobile/features/magazzino/ddt/ddt_detail_screen.dart';
import 'package:tasktap_mobile/features/magazzino/magazzino_providers.dart';

class _FakeConnectivity extends ConnectivityNotifier {
  _FakeConnectivity(this._value);
  final bool _value;

  @override
  Future<bool> build() async => _value;
}

class _FakeDdtApiClient extends DdtApiClient {
  _FakeDdtApiClient() : super(Dio());

  final List<DdtIngressoDto> details = [];
  Object? getError;
  int getDdtCalls = 0;
  int listCalls = 0;
  DdtIngressoListItemDto? listItem;
  List<DdtFornitoreDto> fornitori = const [];

  @override
  Future<DdtIngressoDto> getDdt(String id) async {
    getDdtCalls++;
    final error = getError;
    if (error != null) throw error;
    if (details.isNotEmpty) return details.removeAt(0);
    return DdtIngressoDto(
      id: id,
      stato: 'Caricato',
      magazzinoId: 'm1',
      clientId: 'c1',
      createdBy: 'u1',
      createdAt: DateTime.utc(2026, 12, 20, 9, 30),
    );
  }

  @override
  Future<DdtListPage> listDdt({
    String? stato,
    String? fornitoreId,
    String? q,
    int page = 1,
    int pageSize = 50,
  }) async {
    listCalls++;
    final item = listItem;
    final items = item == null
        ? const <DdtIngressoListItemDto>[]
        : [item];
    return DdtListPage(
      items: items,
      page: 1,
      pageSize: pageSize,
      totalItems: items.length,
      totalPages: items.isEmpty ? 0 : 1,
    );
  }

  @override
  Future<List<DdtFornitoreDto>> getFornitori({String? q, int pageSize = 100}) async =>
      fornitori;
}

final DateTime _detailCreatedAt = DateTime.utc(2026, 12, 20, 9, 30);

void main() {
  late AppDatabase db;
  late _FakeDdtApiClient api;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    api = _FakeDdtApiClient();
  });

  tearDown(() async {
    await db.close();
  });

  Widget buildApp({
    bool online = true,
    Duration pollInterval = const Duration(seconds: 5),
    Duration pollMaxDuration = const Duration(minutes: 5),
  }) {
    return ProviderScope(
      retry: (_, _) => null,
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        ddtApiClientProvider.overrideWithValue(api),
        isOnlineProvider.overrideWithValue(online),
        connectivityProvider.overrideWith(() => _FakeConnectivity(online)),
        pendingSyncCountProvider.overrideWith(
          (ref) => Stream.value((pending: 0, failed: 0)),
        ),
        lastSyncProvider.overrideWith((ref) => Stream.value(null)),
        magazziniProvider.overrideWith(
          (ref) async => const [
            MagazzinoDto(id: 'm1', nome: 'Sede Milano', tipo: 'Sede', isActive: true),
          ],
        ),
      ],
      child: MaterialApp(
        home: DdtDetailScreen(
          id: 'd1',
          pollInterval: pollInterval,
          pollMaxDuration: pollMaxDuration,
        ),
      ),
    );
  }

  DdtIngressoDto detail({String stato = 'DaRivedere', bool withRighe = true}) =>
      DdtIngressoDto(
        id: 'd1',
        stato: stato,
        fornitoreId: 'f1',
        numeroDocumento: '123/2026',
        dataDocumento: '2026-12-20',
        ordineFornitoreId: 'ordine-raw-uuid-should-not-render',
        magazzinoId: 'm1',
        clientId: 'c1',
        modelloProvider: 'openrouter',
        modelloNome: 'vision-1',
        createdBy: 'u1',
        createdAt: DateTime.utc(2026, 12, 20, 9, 30),
        allegati: const [
          DdtAllegatoDto(
            id: 'a1',
            numero: 1,
            fileName: 'pagina1.jpg',
            contentType: 'image/jpeg',
            sizeBytes: 2048,
            sha256: 'abc',
          ),
        ],
        righe: withRighe
            ? [
                DdtRigaDto(
                  id: 'r1',
                  numero: 1,
                  codiceEstratto: 'ART-1',
                  descrizioneEstratta: 'Tubo rame',
                  quantitaEstratta: 2.5,
                  unitaEstratta: 'mt',
                  dubbio: true,
                ),
                DdtRigaDto(
                  id: 'r2',
                  numero: 2,
                  codiceEstratto: 'ART-2',
                  descrizioneEstratta: 'Valvola',
                  quantitaEstratta: 1,
                  unitaEstratta: 'pz',
                  descrizioneConfermata: 'Valvola idraulica',
                  quantitaConfermata: 2,
                ),
              ]
            : const [],
      );

  testWidgets('renders header fields, pages and extracted rows', (tester) async {
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    api.fornitori = const [
      DdtFornitoreDto(id: 'f1', ragioneSociale: 'Ricambi Nord Srl'),
    ];
    api.details.add(detail());
    await tester.pumpWidget(buildApp());
    await tester.pumpAndSettle();

    expect(find.text('DDT'), findsWidgets);
    expect(find.text('N. 123/2026'), findsOneWidget);
    expect(find.text('Da rivedere'), findsWidgets);
    expect(find.text('Sede Milano'), findsOneWidget);
    expect(find.text('Ricambi Nord Srl'), findsOneWidget);
    expect(find.text('f1'), findsNothing);
    expect(find.textContaining('ordine-raw-uuid'), findsNothing);
    expect(find.text('DATA DOCUMENTO'), findsOneWidget);
    expect(find.text('pagina1.jpg · 2 KB'), findsOneWidget);
    expect(find.text('Righe estratte'), findsOneWidget);
    expect(find.text('Tubo rame'), findsOneWidget);
    expect(find.text('DA VERIFICARE'), findsOneWidget);
    expect(find.text('Valvola idraulica'), findsOneWidget);
    expect(find.text('2 pz'), findsOneWidget);
  });

  testWidgets('shows the processing state and polls the list until reviewed', (tester) async {
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    api.listItem = DdtIngressoListItemDto(
      id: 'd1',
      stato: 'InElaborazione',
      numeroDocumento: '123/2026',
      magazzinoId: 'm1',
      pagine: 1,
      createdBy: 'u1',
      createdAt: _detailCreatedAt,
    );
    api.details.addAll([
      detail(stato: 'InElaborazione', withRighe: false),
      detail(stato: 'DaRivedere', withRighe: true),
    ]);
    await tester.pumpWidget(buildApp(pollInterval: const Duration(milliseconds: 500)));
    await tester.pump();
    await tester.pump();

    expect(find.text('Elaborazione in corso…'), findsOneWidget);
    expect(find.text('L\'estrazione delle righe non è ancora arrivata.'), findsOneWidget);
    expect(api.getDdtCalls, 1);

    // While still processing, the list poll must NOT re-fetch the detail (which writes the
    // server-side access register).
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();
    await tester.pump();
    expect(api.listCalls, 1);
    expect(api.getDdtCalls, 1);

    // The list reports the final status -> one detail refresh shows the extracted rows.
    api.listItem = DdtIngressoListItemDto(
      id: 'd1',
      stato: 'DaRivedere',
      numeroDocumento: '123/2026',
      magazzinoId: 'm1',
      pagine: 1,
      createdBy: 'u1',
      createdAt: _detailCreatedAt,
    );
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    await tester.pumpAndSettle();

    expect(find.text('Da rivedere'), findsWidgets);
    expect(find.text('Tubo rame'), findsOneWidget);
    expect(api.getDdtCalls, 2);
    expect(api.listCalls, 2);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('list polling is bounded by pollMaxDuration', (tester) async {
    api.listItem = DdtIngressoListItemDto(
      id: 'd1',
      stato: 'InElaborazione',
      numeroDocumento: '123/2026',
      magazzinoId: 'm1',
      pagine: 1,
      createdBy: 'u1',
      createdAt: _detailCreatedAt,
    );
    api.details.add(detail(stato: 'InElaborazione', withRighe: false));
    await tester.pumpWidget(
      buildApp(
        pollInterval: const Duration(milliseconds: 100),
        pollMaxDuration: const Duration(milliseconds: 350),
      ),
    );
    await tester.pump();
    await tester.pump();

    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 110));
      await tester.pump();
    }
    final callsAtBound = api.listCalls;
    expect(callsAtBound, lessThanOrEqualTo(4));
    expect(callsAtBound, greaterThan(0));

    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    expect(api.listCalls, callsAtBound);
    expect(api.getDdtCalls, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('offline detail shows the offline notice', (tester) async {
    await tester.pumpWidget(buildApp(online: false));
    await tester.pumpAndSettle();
    expect(find.text('DDT non disponibile offline'), findsOneWidget);
  });

  testWidgets('shows the extraction error code on ErroreElaborazione', (tester) async {
    api.details.add(
      DdtIngressoDto(
        id: 'd1',
        stato: 'ErroreElaborazione',
        magazzinoId: 'm1',
        clientId: 'c1',
        erroreCodice: 'model_timeout',
        createdBy: 'u1',
        createdAt: DateTime.utc(2026, 12, 20),
      ),
    );
    await tester.pumpWidget(buildApp());
    await tester.pumpAndSettle();
    expect(find.text('Errore elaborazione'), findsWidgets);
    expect(find.textContaining('model_timeout'), findsWidgets);
  });
}
