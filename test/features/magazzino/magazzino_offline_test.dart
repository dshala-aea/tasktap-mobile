// The rapportino material line's source, offline: `magazziniProvider` and `furgoneDiUserProvider`.
//
// Both were pure REST reads, so with no signal the add-material dialog opened with no default van
// and the "cambia magazzino" picker errored — the line was saved with a null magazzino and the
// report lost which warehouse the part came from.
//
// Online each one still reads through: criterion 1 is that a connected device shows the server's
// copy, never a mirror that may be a sync behind. Offline they answer from the `magazzini` mirror,
// and an empty mirror on a device that never synced is reported as "not downloaded yet" rather
// than as an empty tenant (a *synced* empty mirror is the tenant's real, empty answer).

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tasktap_mobile/data/local/app_database.dart';
import 'package:tasktap_mobile/data/magazzino/magazzino_api_client.dart';
import 'package:tasktap_mobile/data/sync/connectivity_provider.dart';
import 'package:tasktap_mobile/data/sync/sync_service.dart';
import 'package:tasktap_mobile/features/magazzino/magazzino_providers.dart';

/// Stands in for the network. [calls] proves whether the provider touched it at all — an offline
/// read must leave it at zero.
class _FakeApiClient extends MagazzinoApiClient {
  _FakeApiClient({this.magazzini, this.furgone, this.error, this.giacenze}) : super(Dio());

  final List<MagazzinoDto>? magazzini;
  final MagazzinoDto? furgone;
  final Object? error;
  final PagedResult<GiacenzaDto>? giacenze;
  int calls = 0;
  bool? lastSottoScorta;

  @override
  Future<PagedResult<GiacenzaDto>> getGiacenze({
    String? magazzinoId,
    bool? sottoScorta,
    String? q,
    int page = 1,
    int pageSize = 50,
  }) async {
    calls++;
    lastSottoScorta = sottoScorta;
    final failure = error;
    if (failure != null) throw failure;
    return giacenze!;
  }

  @override
  Future<List<MagazzinoDto>> getMagazzini({
    bool? isActive,
    String? tipo,
  }) async {
    calls++;
    final failure = error;
    if (failure != null) throw failure;
    return magazzini ?? const [];
  }

  @override
  Future<MagazzinoDto?> getFurgoneByUser(String userId) async {
    calls++;
    final failure = error;
    if (failure != null) throw failure;
    return furgone;
  }
}

const _liveSede = MagazzinoDto(
  id: 'live-w',
  nome: 'Solo dal server',
  tipo: 'Sede',
  isActive: true,
);

void main() {
  late AppDatabase db;

  setUp(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    db = AppDatabase(NativeDatabase.memory());
  });
  tearDown(() => db.close());

  /// Mirrors as a sync would leave them.
  Future<void> seedMirror() async {
    await db
        .into(db.magazzini)
        .insert(
          MagazziniCompanion.insert(
            id: 'w-sede',
            tenantId: 'ten1',
            createdAt: DateTime.utc(2026, 10, 1),
            nome: 'Sede Milano',
            tipo: 'Sede',
          ),
        );
    await db
        .into(db.magazzini)
        .insert(
          MagazziniCompanion.insert(
            id: 'w-van',
            tenantId: 'ten1',
            createdAt: DateTime.utc(2026, 10, 1),
            nome: 'Furgone Rossi',
            tipo: 'Furgone',
            assegnatoUserId: const Value('u1'),
          ),
        );
  }

  ProviderContainer buildContainer({
    required bool online,
    required _FakeApiClient api,
  }) => ProviderContainer(
    retry: (_, _) => null,
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      isOnlineProvider.overrideWithValue(online),
      magazzinoApiClientProvider.overrideWithValue(api),
    ],
  );

  group('giacenzeProvider', () {
    test('offline answers from the synced stock mirror', () async {
      await db
          .into(db.giacenze)
          .insert(
            GiacenzeCompanion.insert(
              magazzinoId: 'w-van',
              materialeId: 'm1',
              magazzinoNome: 'Furgone Rossi',
              materialeNome: 'Tassello',
              materialeCodice: const Value('SKU-1'),
              quantita: 4,
              unitaDiMisura: const Value('pz'),
              stockMinimo: const Value(2),
              lastSyncedAt: DateTime.utc(2026, 12, 16, 9),
            ),
          );

      final api = _FakeApiClient();
      final container = buildContainer(online: false, api: api);
      addTearDown(container.dispose);

      final page = await container.read(
        giacenzeProvider(const GiacenzeQuery()).future,
      );

      expect(api.calls, 0);
      expect(page.elementi, hasLength(1));
      final row = page.elementi.single;
      expect(row.materialeNome, 'Tassello');
      expect(row.magazzinoNome, 'Furgone Rossi');
      expect(row.quantita, 4);
      expect(row.stockMinimo, 2);
      expect(row.sottoScorta, isFalse);
    });

    test('the mirror timestamp is available for the offline label', () async {
      await db
          .into(db.giacenze)
          .insert(
            GiacenzeCompanion.insert(
              magazzinoId: 'w-van',
              materialeId: 'm1',
              magazzinoNome: 'Furgone Rossi',
              materialeNome: 'Tassello',
              quantita: 4,
              lastSyncedAt: DateTime.utc(2026, 12, 16, 9),
            ),
          );

      final container = buildContainer(online: false, api: _FakeApiClient());
      addTearDown(container.dispose);

      final syncedAt = await container.read(
        giacenzeMirrorSyncedAtProvider.future,
      );
      expect(
        syncedAt?.toUtc(),
        DateTime.utc(2026, 12, 16, 9),
      );
    });

    Future<void> stockLine(String materialeId, String nome, double quantita, {double? minimo}) => db
        .into(db.giacenze)
        .insert(
          GiacenzeCompanion.insert(
            magazzinoId: 'w-van',
            materialeId: materialeId,
            magazzinoNome: 'Furgone Rossi',
            materialeNome: nome,
            quantita: quantita,
            stockMinimo: Value(minimo),
            lastSyncedAt: DateTime.utc(2026, 12, 16, 9),
          ),
        );

    /// An unsent report that takes [quantita] of a material from the van.
    Future<void> unsentScarico(
      String materialeId,
      double quantita, {
      String? unita,
      bool converti = false,
      double? mostrato,
      double? salvato,
      String? expectedVersion,
    }) async {
      await db
          .into(db.draftReports)
          .insert(
            DraftReportsCompanion.insert(
              id: 'r1',
              tenantId: 'ten1',
              createdAt: DateTime.utc(2026, 12, 16),
              title: 'Bozza',
              insertedUserId: 'u1',
              locationId: 'loc1',
              expectedVersion: Value(expectedVersion),
            ),
          );
      await db
          .into(db.reportMateriali)
          .insert(
            ReportMaterialiCompanion.insert(
              id: 'rm1',
              tenantId: 'ten1',
              createdAt: DateTime.utc(2026, 12, 16),
              reportId: 'r1',
              materialeId: Value(materialeId),
              magazzinoId: const Value('w-van'),
              quantity: quantita,
              unitOfMeasure: Value(unita),
              convertiUnita: Value(converti),
              fattoreMostrato: Value(mostrato),
              fattoreConversione: Value(salvato),
            ),
          );
    }

    for (final (name, converti, mostrato, salvato, expectedVersion, netto) in [
      ('a converting draft row nets the converted quantity', true, null, null, null, 300.0),
      ('a confirmed factor nets what was shown', true, 50.0, null, null, 400.0),
      ('a row that will not convert nets the typed quantity', false, null, null, null, 498.0),
      // A cantiere draft exists on the server before the AI adds its lines to it.
      ('a row written here on a server report nets converted', true, null, null, 'v1', 300.0),
      ('a row the server already holds converted nets as typed', true, null, 100.0, 'v1', 498.0),
    ]) {
      test('offline, $name', () async {
        await stockLine('art', 'Viti', 500);
        await db
            .into(db.conversioniLocali)
            .insert(
              ConversioniLocaliCompanion.insert(materialeId: 'art', unita: 'box', fattore: 100),
            );
        await db
            .into(db.materiali)
            .insert(
              MaterialiCompanion.insert(
                id: 'art',
                tenantId: 'ten1',
                createdAt: DateTime.utc(2026, 12, 16),
                code: 'A',
                name: 'Viti',
                unitOfMeasure: const Value('pz'),
              ),
            );
        await unsentScarico(
          'art',
          2,
          unita: 'box',
          converti: converti,
          mostrato: mostrato,
          salvato: salvato,
          expectedVersion: expectedVersion,
        );
        final container = buildContainer(online: false, api: _FakeApiClient());
        addTearDown(container.dispose);

        final page = await container.read(giacenzeProvider(const GiacenzeQuery()).future);

        expect(page.elementi.single.quantita, netto);
      });
    }

    test('offline finds a shortage past the first page of the warehouse', () async {
      for (var i = 0; i < 30; i++) {
        await stockLine('ok$i', 'A materiale $i', 10, minimo: 2);
      }
      await stockLine('short', 'Z ultimo', 1, minimo: 5);
      final container = buildContainer(online: false, api: _FakeApiClient());
      addTearDown(container.dispose);

      final page = await container.read(
        giacenzeProvider(const GiacenzeQuery(soloSottoScorta: true, pageSize: 20)).future,
      );

      expect(page.elementi.map((g) => g.materialeId), ['short']);
      expect(page.totaleElementi, 1);
    });

    test('a line exactly at its minimum is short, as it is for the server', () async {
      await stockLine('at', 'Al minimo', 5, minimo: 5);
      await stockLine('above', 'Sopra', 6, minimo: 5);
      await stockLine('drafted', 'Portato al minimo', 7, minimo: 5);
      await unsentScarico('drafted', 2);
      final container = buildContainer(online: false, api: _FakeApiClient());
      addTearDown(container.dispose);

      final page = await container.read(
        giacenzeProvider(const GiacenzeQuery(soloSottoScorta: true)).future,
      );

      expect(page.elementi.map((g) => g.materialeId), ['drafted', 'at']);
      expect(page.totaleElementi, 2);
    });

    test('a synced phone with no stock lines has nothing short; that is the real answer', () async {
      await db.setLastSync(DateTime.utc(2026, 12, 16));
      final container = buildContainer(online: false, api: _FakeApiClient());
      addTearDown(container.dispose);

      final page = await container.read(
        giacenzeProvider(const GiacenzeQuery(soloSottoScorta: true)).future,
      );

      expect(page.elementi, isEmpty);
      expect(page.totaleElementi, 0);
    });

    test('offline, a line short because of a draft is not cut off by a full page', () async {
      for (var i = 0; i < 25; i++) {
        await stockLine('s$i', 'A materiale $i', 1, minimo: 5);
      }
      await stockLine('mine', 'Z ultimo', 6, minimo: 5);
      await unsentScarico('mine', 2);
      final container = buildContainer(online: false, api: _FakeApiClient());
      addTearDown(container.dispose);

      final page = await container.read(
        giacenzeProvider(const GiacenzeQuery(soloSottoScorta: true, pageSize: 20)).future,
      );

      expect(page.elementi.first.materialeId, 'mine');
      expect(page.elementi, hasLength(21));
      expect(page.totaleElementi, 26);
    });

    test('offline with no stock ever received is unavailable, not "nothing is short"', () async {
      final container = buildContainer(online: false, api: _FakeApiClient());
      addTearDown(container.dispose);

      await expectLater(
        container.read(giacenzeProvider(const GiacenzeQuery(soloSottoScorta: true)).future),
        throwsA(isA<MagazzinoOfflineException>()),
      );
    });

    test('online the server answers what is short, and an unsent scarico can only add to it', () async {
      await stockLine('m1', 'Tassello', 3, minimo: 2); // 3 - 2 unsent = below 2
      await stockLine('m2', 'Vite', 50, minimo: 2); // far above, whatever is unsent
      await unsentScarico('m1', 2);
      final api = _FakeApiClient(
        giacenze: const PagedResult(
          elementi: [
            GiacenzaDto(
              id: 'g9',
              magazzinoId: 'w-van',
              materialeId: 'm9',
              quantita: 0,
              sottoScorta: true,
              magazzinoNome: 'Furgone Rossi',
              materialeNome: 'Guarnizione',
              stockMinimo: 5,
            ),
          ],
          pagina: 1,
          dimensionePagina: 1,
          totaleElementi: 3,
          totalePagine: 3,
        ),
      );
      final container = buildContainer(online: true, api: api);
      addTearDown(container.dispose);

      final page = await container.read(
        giacenzeProvider(const GiacenzeQuery(soloSottoScorta: true)).future,
      );

      expect(api.lastSottoScorta, isTrue, reason: 'the whole warehouse, not its first page');
      expect(page.elementi.map((g) => g.materialeId), ['m1', 'm9']);
      expect(page.elementi.first.quantita, 1);
      expect(page.elementi.first.inAttesaDiInvio, isTrue);
      expect(page.totaleElementi, 4, reason: 'the server counts 3, the phone knows one more');
    });

    test('online, a full server page hides neither its own lines nor the phone-only one', () async {
      await stockLine('m1', 'Tassello', 3, minimo: 2);
      await unsentScarico('m1', 2);
      final container = buildContainer(
        online: true,
        api: _FakeApiClient(
          giacenze: PagedResult(
            elementi: [
              for (var i = 0; i < 20; i++)
                GiacenzaDto(
                  id: 'g$i',
                  magazzinoId: 'w-van',
                  materialeId: 's$i',
                  quantita: 0,
                  sottoScorta: true,
                  stockMinimo: 5,
                ),
            ],
            pagina: 1,
            dimensionePagina: 20,
            totaleElementi: 35,
            totalePagine: 2,
          ),
        ),
      );
      addTearDown(container.dispose);

      final page = await container.read(
        giacenzeProvider(const GiacenzeQuery(soloSottoScorta: true, pageSize: 20)).future,
      );

      expect(page.elementi.map((g) => g.materialeId), ['m1', for (var i = 0; i < 20; i++) 's$i']);
      expect(page.totaleElementi, 36);
    });
  });

  group('magazziniProvider', () {
    test(
      'offline lists the mirror alphabetically and never calls the API',
      () async {
        await seedMirror();
        final api = _FakeApiClient(
          error: StateError('the network must not be touched offline'),
        );
        final container = buildContainer(online: false, api: api);
        addTearDown(container.dispose);

        container.listen(magazziniProvider, (_, _) {});
        final list = await container.read(magazziniProvider.future);

        expect(api.calls, 0);
        expect(list.map((m) => m.nome), ['Furgone Rossi', 'Sede Milano']);
        expect(list.map((m) => m.tipo), ['Furgone', 'Sede']);
      },
    );

    test('offline with an empty mirror reports "not downloaded", never an empty tenant', () async {
      final api = _FakeApiClient();
      final container = buildContainer(online: false, api: api);
      addTearDown(container.dispose);

      // The picker renders an empty list as "Nessun magazzino disponibile." — a claim about the
      // tenant's stock that would be false here.
      container.listen(magazziniProvider, (_, _) {});
      await expectLater(
        container.read(magazziniProvider.future),
        throwsA(isA<MagazziniOfflineException>()),
      );
      expect(api.calls, 0);
    });

    test('a synced-but-empty mirror is the tenant\'s real answer, not "not downloaded"', () async {
      // Something synced (so the device has seen the tenant) and the tenant has no warehouses —
      // the picker's plain empty state is then the truth, not the download warning.
      await db.setLastSync(DateTime.utc(2026, 10, 1));
      final api = _FakeApiClient();
      final container = buildContainer(online: false, api: api);
      addTearDown(container.dispose);

      expect(await container.read(magazziniProvider.future), isEmpty);
      expect(api.calls, 0);
    });

    test(
      'online, a request that never arrived falls back to the mirror',
      () async {
        await seedMirror();
        final api = _FakeApiClient(
          error: DioException(
            requestOptions: RequestOptions(path: '/api/magazzini'),
            type: DioExceptionType.connectionTimeout,
          ),
        );
        final container = buildContainer(online: true, api: api);
        addTearDown(container.dispose);

        container.listen(magazziniProvider, (_, _) {});
        final list = await container.read(magazziniProvider.future);

        expect(api.calls, 1);
        expect(list.map((m) => m.nome), ['Furgone Rossi', 'Sede Milano']);
      },
    );

    test('online, a 403 is about the account and is not papered over with the mirror', () async {
      await seedMirror();
      final api = _FakeApiClient(
        error: DioException(
          requestOptions: RequestOptions(path: '/api/magazzini'),
          response: Response(
            requestOptions: RequestOptions(path: '/api/magazzini'),
            statusCode: 403,
          ),
          type: DioExceptionType.badResponse,
        ),
      );
      final container = buildContainer(online: true, api: api);
      addTearDown(container.dispose);
      container.listen(magazziniProvider, (_, _) {});

      await expectLater(
        container.read(magazziniProvider.future),
        throwsA(isA<DioException>()),
      );
    });

    test('online the live answer wins, never merged with the mirror', () async {
      await seedMirror();
      final api = _FakeApiClient(magazzini: [_liveSede]);
      final container = buildContainer(online: true, api: api);
      addTearDown(container.dispose);

      container.listen(magazziniProvider, (_, _) {});
      final list = await container.read(magazziniProvider.future);

      expect(api.calls, 1);
      expect(list.single.id, 'live-w');
    });
  });

  group('furgoneDiUserProvider', () {
    test(
      'offline resolves the technician\'s own van from the mirror',
      () async {
        await seedMirror();
        final api = _FakeApiClient(
          error: StateError('the network must not be touched offline'),
        );
        final container = buildContainer(online: false, api: api);
        addTearDown(container.dispose);

        container.listen(furgoneDiUserProvider('u1'), (_, _) {});
        final van = await container.read(furgoneDiUserProvider('u1').future);

        expect(api.calls, 0);
        expect(van?.id, 'w-van');
        expect(van?.isFurgone, isTrue);
      },
    );

    test('offline a technician with no van gets null, not an error', () async {
      await seedMirror();
      final api = _FakeApiClient();
      final container = buildContainer(online: false, api: api);
      addTearDown(container.dispose);

      container.listen(furgoneDiUserProvider('u2'), (_, _) {});
      final van = await container.read(furgoneDiUserProvider('u2').future);

      expect(van, isNull);
      expect(api.calls, 0);
    });

    test('online the server assignment wins', () async {
      await seedMirror();
      const live = MagazzinoDto(
        id: 'live-van',
        nome: 'Furgone Bianchi',
        tipo: 'Furgone',
        assegnatoUserId: 'u1',
        isActive: true,
      );
      final api = _FakeApiClient(furgone: live);
      final container = buildContainer(online: true, api: api);
      addTearDown(container.dispose);

      container.listen(furgoneDiUserProvider('u1'), (_, _) {});
      final van = await container.read(furgoneDiUserProvider('u1').future);

      expect(api.calls, 1);
      expect(van?.id, 'live-van');
    });
  });
}
