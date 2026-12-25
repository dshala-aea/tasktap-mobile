// dart format width=100
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tasktap_mobile/core/files/capture_store.dart';
import 'package:tasktap_mobile/data/local/app_database.dart';
import 'package:tasktap_mobile/data/magazzino/ddt_api_client.dart';
import 'package:tasktap_mobile/data/magazzino/ddt_ordini_cache.dart';
import 'package:tasktap_mobile/data/magazzino/ddt_upload_queue_watcher.dart'
    show ddtUploadQueueProvider;
import 'package:tasktap_mobile/data/magazzino/magazzino_api_client.dart';
import 'package:tasktap_mobile/data/sync/connectivity_provider.dart';
import 'package:tasktap_mobile/data/sync/sync_service.dart' show appDatabaseProvider;
import 'package:tasktap_mobile/features/magazzino/ddt/ddt_capture_picker.dart';
import 'package:tasktap_mobile/features/magazzino/ddt/ddt_capture_screen.dart';
import 'package:tasktap_mobile/features/magazzino/ddt/ddt_providers.dart';
import 'package:tasktap_mobile/features/magazzino/magazzino_providers.dart';
import 'package:tasktap_mobile/l10n/app_localizations.dart';

class _FakeCapturePicker extends DdtCapturePicker {
  List<XFile> camera = const [];
  List<XFile> gallery = const [];

  @override
  Future<List<XFile>> pickImages({required ImageSource source}) async =>
      source == ImageSource.camera ? camera : gallery;

  @override
  Future<List<PlatformFile>> pickDocuments() async => const [];
}

class _FakeDdtApiClient extends DdtApiClient {
  _FakeDdtApiClient() : super(Dio());

  final List<({String clientId, String? numeroDocumento, DateTime? dataDocumento, int files})>
  calls = [];
  final List<({String magazzinoId, String? fornitoreId, String? ordineFornitoreId})> refs = [];

  /// What the lookup answers; null = the request fails.
  List<DdtOrdineApertoDto>? ordini = const [];
  final List<String?> ordiniQueries = [];
  Object? uploadFailureOnce;

  @override
  Future<List<DdtOrdineApertoDto>> getOrdiniAperti({String? q, int take = kDdtOrdiniTake}) async {
    ordiniQueries.add(q);
    final answer = ordini;
    if (answer == null) throw StateError('no network');
    if (q == null) return answer;
    return answer.where((o) => o.numero.contains(q)).toList();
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
    refs.add((
      magazzinoId: magazzinoId,
      fornitoreId: fornitoreId,
      ordineFornitoreId: ordineFornitoreId,
    ));
    final failure = uploadFailureOnce;
    if (failure != null) {
      uploadFailureOnce = null;
      throw failure;
    }
    calls.add((
      clientId: clientId,
      numeroDocumento: numeroDocumento,
      dataDocumento: dataDocumento,
      files: files.length,
    ));
    return DdtIngressoDto(
      id: 'srv-ddt-1',
      stato: 'Caricato',
      magazzinoId: magazzinoId,
      clientId: clientId,
      createdBy: 'u1',
      createdAt: DateTime.utc(2026, 12, 20),
    );
  }
}

Uint8List _pngBytes() => Uint8List.fromList(img.encodePng(img.Image(width: 4, height: 4)));

void main() {
  late AppDatabase db;
  late Directory tmp;
  late CaptureStore store;
  late _FakeDdtApiClient api;
  late _FakeCapturePicker picker;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = AppDatabase(NativeDatabase.memory());
    tmp = await Directory.systemTemp.createTemp('ddt-capture-test');
    store = CaptureStore(Directory('${tmp.path}/captures'));
    api = _FakeDdtApiClient();
    picker = _FakeCapturePicker();
  });

  tearDown(() async {
    await db.close();
    if (await tmp.exists()) await tmp.delete(recursive: true);
  });

  XFile writeShot(String name) {
    final file = File('${tmp.path}/$name');
    final bytes = name.toLowerCase().endsWith('.png')
        ? _pngBytes()
        : Uint8List.fromList(img.encodeJpg(img.Image(width: 4, height: 4)));
    file.writeAsBytesSync(bytes);
    return XFile(file.path, name: name);
  }

  XFile writeShotBytes(String name, List<int> bytes) {
    final file = File('${tmp.path}/$name');
    file.writeAsBytesSync(bytes);
    return XFile(file.path, name: name);
  }

  /// Lets real async hops (capture store copy, Drift writes, fake API) land while pumping frames.
  Future<void> tapAndSettle(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pump();
    await tester.runAsync(() async {
      for (var i = 0; i < 120; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await tester.pump();
      }
    });
    await tester.pumpAndSettle(
      const Duration(milliseconds: 100),
      EnginePhase.sendSemanticsUpdate,
      const Duration(seconds: 4),
    );
  }

  Future<void> settleIo(WidgetTester tester) async {
    await tester.runAsync(() async {
      for (var i = 0; i < 20; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await tester.pump();
      }
    });
    await tester.pumpAndSettle(
      const Duration(milliseconds: 100),
      EnginePhase.sendSemanticsUpdate,
      const Duration(seconds: 4),
    );
  }

  Widget buildApp({required bool online}) {
    return ProviderScope(
      retry: (_, _) => null,
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        captureStoreProvider.overrideWith((ref) async => store),
        ddtCapturePickerProvider.overrideWithValue(picker),
        ddtApiClientProvider.overrideWithValue(api),
        isOnlineProvider.overrideWithValue(online),
        magazziniProvider.overrideWith(
          (ref) async => const [
            MagazzinoDto(
              id: 'm1',
              nome: 'Sede Milano',
              tipo: 'Sede',
              isActive: true,
            ),
            MagazzinoDto(id: 'm2', nome: 'Deposito Roma', tipo: 'Sede', isActive: true),
          ],
        ),
        ddtFornitoriProvider.overrideWith((ref) async => const []),
      ],
      child: MaterialApp(
        locale: const Locale('it'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(
          builder: (ctx) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () => Navigator.of(ctx).push(
                  MaterialPageRoute(builder: (_) => const DdtCaptureScreen()),
                ),
                child: const Text('apri'),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> openScreen(WidgetTester tester, {required bool online}) async {
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(buildApp(online: online));
    await settleIo(tester);
    await tester.tap(find.text('apri'));
    await tester.pumpAndSettle(
      const Duration(milliseconds: 100),
      EnginePhase.sendSemanticsUpdate,
      const Duration(seconds: 4),
    );
  }

  Future<void> chooseMagazzino(WidgetTester tester) async {
    await tester.tap(find.byKey(const Key('ddtMagazzinoPicker')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sede Milano (Sede)').last);
    await tester.pumpAndSettle();
  }

  Future<void> closeToasts(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpWidget(const SizedBox.shrink());
  }

  testWidgets('offline capture queues the DDT and pages in the durable outbox', (tester) async {
    picker.camera = [writeShot('p1.jpg')];
    await openScreen(tester, online: false);

    expect(find.text('Nuovo DDT'), findsOneWidget);
    await tapAndSettle(tester, find.text('Fotocamera'));
    expect(find.text('Pagina 1'), findsOneWidget);
    expect(find.text('p1.jpg'), findsOneWidget);

    await chooseMagazzino(tester);
    await tester.enterText(find.byType(TextFormField), '123/2026');
    await tapAndSettle(tester, find.text('Carica DDT'));

    expect(find.text('apri'), findsOneWidget); // popped back
    expect(api.calls, isEmpty);

    final rows = await tester.runAsync(() => db.select(db.pendingDdtUploads).get()) ?? [];
    expect(rows, hasLength(1));
    expect(rows.single.state, 'pendingSync');
    expect(rows.single.magazzinoId, 'm1');
    expect(rows.single.numeroDocumento, '123/2026');
    // A real UUID was generated on device and doubles as the idempotency key.
    expect(rows.single.id, matches(RegExp(r'^[0-9a-f-]{36}$')));

    final files = await tester.runAsync(() => db.select(db.pendingDdtFiles).get()) ?? [];
    expect(files, hasLength(1));
    expect(files.single.fileName, 'p1.jpg');
    expect(File(files.single.localPath).existsSync(), isTrue);
    expect(files.single.localPath, startsWith(store.directory.path));

    await closeToasts(tester);
  });

  testWidgets('online submit uploads with the queued clientId and pops back', (tester) async {
    picker.camera = [writeShot('p1.jpg')];
    await openScreen(tester, online: true);

    await tapAndSettle(tester, find.text('Fotocamera'));
    await chooseMagazzino(tester);
    await tester.enterText(find.byType(TextFormField), 'DDT-9');
    await tapAndSettle(tester, find.text('Carica DDT'));

    expect(find.text('apri'), findsOneWidget);
    expect(api.calls, hasLength(1));
    expect(api.calls.single.numeroDocumento, 'DDT-9');
    expect(api.calls.single.files, 1);

    final row = (await tester.runAsync(() => db.select(db.pendingDdtUploads).get()))!.single;
    expect(row.state, 'submitted');
    expect(row.serverDdtId, 'srv-ddt-1');
    expect(api.calls.single.clientId, row.id);

    await closeToasts(tester);
  });

  testWidgets('declared type/extension follow the actual bytes after picker re-encoding', (
    tester,
  ) async {
    // A picker that kept a .png name for bytes it re-encoded as JPEG (Android imageQuality).
    final jpegBytes = Uint8List.fromList(img.encodeJpg(img.Image(width: 4, height: 4)));
    picker.camera = [writeShotBytes('photo.png', jpegBytes)];
    await openScreen(tester, online: false);

    await tapAndSettle(tester, find.text('Fotocamera'));
    expect(find.text('photo.jpg'), findsOneWidget);
    expect(find.textContaining('· JPEG'), findsOneWidget);

    await chooseMagazzino(tester);
    await tapAndSettle(tester, find.text('Carica DDT'));

    final files = await tester.runAsync(() => db.select(db.pendingDdtFiles).get()) ?? [];
    expect(files, hasLength(1));
    expect(files.single.contentType, 'image/jpeg');
    expect(files.single.fileName, 'photo.jpg');
    expect(files.single.localPath.endsWith('.jpg'), isTrue);
    final savedBytes = File(files.single.localPath).readAsBytesSync();
    expect(savedBytes.sublist(0, 3), [0xFF, 0xD8, 0xFF]);
    expect(files.single.contentType, 'image/jpeg');
    await closeToasts(tester);
  });

  testWidgets('back with photographed pages asks before deleting them', (tester) async {
    picker.camera = [writeShot('p1.jpg')];
    await openScreen(tester, online: false);
    await tapAndSettle(tester, find.text('Fotocamera'));

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Vuoi uscire senza salvare?'), findsOneWidget);
    await tapAndSettle(tester, find.text('Annulla'));
    expect(find.text('Pagina 1'), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tapAndSettle(tester, find.text('Esci'));
    expect(find.text('apri'), findsOneWidget);
    await closeToasts(tester);
  });

  testWidgets('disposing the draft discards its durable captures', (tester) async {
    picker.camera = [writeShot('p1.jpg')];
    await openScreen(tester, online: false);
    await tapAndSettle(tester, find.text('Fotocamera'));

    final stored = store.directory.listSync().whereType<File>().toList();
    expect(stored, hasLength(1));

    await tester.runAsync(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      for (var i = 0; i < 40; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 15));
      }
    });
    expect(stored.single.existsSync(), isFalse);
  });

  testWidgets('submit without pages shows a clear error and queues nothing', (tester) async {
    await openScreen(tester, online: true);
    await chooseMagazzino(tester);
    await tapAndSettle(tester, find.text('Carica DDT'));

    expect(find.text('Aggiungi almeno una pagina del documento.'), findsOneWidget);
    expect(await tester.runAsync(() => db.select(db.pendingDdtUploads).get()), isEmpty);
    await closeToasts(tester);
  });

  testWidgets('caps pages at 10 and refuses extra picks', (tester) async {
    picker.gallery = [
      for (var i = 0; i < 12; i++) writeShot('p$i.jpg'),
    ];
    await openScreen(tester, online: false);
    await tapAndSettle(tester, find.text('Galleria'));

    expect(find.text('Pagina 10'), findsOneWidget);
    expect(find.text('Pagina 11'), findsNothing);
    expect(find.text('10/10'), findsOneWidget);
    await closeToasts(tester);
  });

  testWidgets('the queue provider is wired to the same database and API', (tester) async {
    // Sanity check that the capture screen's queue writes through the shared provider graph.
    final container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        ddtApiClientProvider.overrideWithValue(api),
      ],
    );
    addTearDown(container.dispose);
    final queue = container.read(ddtUploadQueueProvider);
    expect(queue, isNotNull);
  });

  const ordineRoma = DdtOrdineApertoDto(
    id: 'o1',
    numero: 'OA-7',
    fornitoreId: 'f1',
    fornitore: 'Ricambi Nord Srl',
    dataOrdine: '2026-12-01',
    magazzinoDestinazioneId: 'm2',
  );
  const ordineSenzaSede = DdtOrdineApertoDto(
    id: 'o2',
    numero: 'OA-8',
    fornitoreId: 'f2',
    fornitore: 'Elettro Sud',
  );

  Future<void> openOrdini(WidgetTester tester) async {
    await tester.ensureVisible(find.byKey(const Key('ddtOrdinePicker')));
    await tester.tap(find.byKey(const Key('ddtOrdinePicker')));
    await tester.pumpAndSettle();
  }

  Future<void> chooseOrdine(WidgetTester tester, String id) async {
    await openOrdini(tester);
    await tester.tap(find.byKey(ValueKey('ddt-ordine-$id')));
    await tester.pumpAndSettle();
  }

  /// The warehouse the dropdown actually shows, not just the one that would be sent.
  String? shownMagazzino(WidgetTester tester) => tester
      .state<FormFieldState<String>>(find.byKey(const Key('ddtMagazzinoPicker')))
      .value;

  testWidgets('no order by default: the upload carries none', (tester) async {
    api.ordini = [ordineRoma];
    picker.camera = [writeShot('p1.jpg')];
    await openScreen(tester, online: true);

    expect(find.text('Nessun ordine'), findsOneWidget);
    await tapAndSettle(tester, find.text('Fotocamera'));
    await chooseMagazzino(tester);
    await tapAndSettle(tester, find.text('Carica DDT'));

    expect(api.refs.single.ordineFornitoreId, isNull);
    expect(api.refs.single.fornitoreId, isNull);
    await closeToasts(tester);
  });

  testWidgets('choosing an order preselects its warehouse and sends the order, no supplier', (
    tester,
  ) async {
    api.ordini = [ordineRoma, ordineSenzaSede];
    picker.camera = [writeShot('p1.jpg')];
    await openScreen(tester, online: true);
    await tapAndSettle(tester, find.text('Fotocamera'));

    await chooseOrdine(tester, 'o1');
    expect(shownMagazzino(tester), 'm2');
    expect(find.byKey(const Key('ddtFornitoreDaOrdine')), findsOneWidget);
    expect(find.text('Ricambi Nord Srl'), findsOneWidget);

    // Another order without a destination takes the automatic choice back.
    await chooseOrdine(tester, 'o2');
    expect(shownMagazzino(tester), isNull);
    await chooseOrdine(tester, 'o1');
    expect(shownMagazzino(tester), 'm2');

    await tapAndSettle(tester, find.text('Carica DDT'));
    expect(api.refs.single, (magazzinoId: 'm2', fornitoreId: null, ordineFornitoreId: 'o1'));
    await closeToasts(tester);
  });

  testWidgets('a warehouse chosen by hand is not overridden; the order can be removed', (
    tester,
  ) async {
    api.ordini = [ordineRoma];
    picker.camera = [writeShot('p1.jpg')];
    await openScreen(tester, online: true);
    await tapAndSettle(tester, find.text('Fotocamera'));
    await chooseMagazzino(tester);

    await chooseOrdine(tester, 'o1');
    expect(shownMagazzino(tester), 'm1');

    await openOrdini(tester);
    await tester.tap(find.byKey(const Key('ddtOrdineNessuno')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('ddtFornitoreDaOrdine')), findsNothing);

    await tapAndSettle(tester, find.text('Carica DDT'));
    expect(api.refs.single, (magazzinoId: 'm1', fornitoreId: null, ordineFornitoreId: null));
    await closeToasts(tester);
  });

  testWidgets('search asks the server, and only the unfiltered list is cached', (tester) async {
    api.ordini = [ordineRoma, ordineSenzaSede];
    await openScreen(tester, online: true);
    await settleIo(tester);
    await openOrdini(tester);

    await tester.enterText(find.byKey(const Key('ddtOrdineSearch')), 'OA-8');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();

    expect(api.ordiniQueries, [null, 'OA-8']);
    expect(find.byKey(const ValueKey('ddt-ordine-o2')), findsOneWidget);
    expect(find.byKey(const ValueKey('ddt-ordine-o1')), findsNothing);
    final cached = await tester.runAsync(() => DdtOrdiniApertiCache().read());
    expect(cached!.map((o) => o.id), ['o1', 'o2']);
    await closeToasts(tester);
  });

  testWidgets('offline: the cached list is searchable and the order is queued', (tester) async {
    await DdtOrdiniApertiCache().write([ordineRoma, ordineSenzaSede]);
    picker.camera = [writeShot('p1.jpg')];
    await openScreen(tester, online: false);
    await tapAndSettle(tester, find.text('Fotocamera'));

    await openOrdini(tester);
    await tester.enterText(find.byKey(const Key('ddtOrdineSearch')), 'ricambi');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('ddt-ordine-o2')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('ddt-ordine-o1')));
    await tester.pumpAndSettle();

    await tapAndSettle(tester, find.text('Carica DDT'));

    expect(api.ordiniQueries, isEmpty);
    final row = (await tester.runAsync(() => db.select(db.pendingDdtUploads).get()))!.single;
    expect(row.ordineFornitoreId, 'o1');
    expect(row.fornitoreId, isNull);
    expect(row.magazzinoId, 'm2');
    await closeToasts(tester);
  });

  testWidgets('a failing lookup keeps the cache and never blocks the capture', (tester) async {
    await DdtOrdiniApertiCache().write([ordineRoma]);
    api.ordini = null;
    picker.camera = [writeShot('p1.jpg')];
    await openScreen(tester, online: true);
    await tapAndSettle(tester, find.text('Fotocamera'));

    await openOrdini(tester);
    expect(find.byKey(const ValueKey('ddt-ordine-o1')), findsOneWidget);
    await tester.tap(find.byKey(const Key('ddtOrdineNessuno')));
    await tester.pumpAndSettle();
    await chooseMagazzino(tester);
    await tapAndSettle(tester, find.text('Carica DDT'));

    expect(api.calls, hasLength(1));
    await closeToasts(tester);
  });

  testWidgets('an order closed meanwhile is dropped and the user is told', (tester) async {
    api.ordini = [ordineRoma];
    api.uploadFailureOnce = DioException(
      requestOptions: RequestOptions(path: '/api/ddt-ingressi'),
      type: DioExceptionType.badResponse,
      response: Response(
        requestOptions: RequestOptions(path: '/api/ddt-ingressi'),
        statusCode: 409,
        data: {'code': 'ordine_not_receivable'},
      ),
    );
    picker.camera = [writeShot('p1.jpg')];
    await openScreen(tester, online: true);
    await tapAndSettle(tester, find.text('Fotocamera'));
    await chooseOrdine(tester, 'o1');
    await tapAndSettle(tester, find.text('Carica DDT'));

    expect(api.refs.map((r) => r.ordineFornitoreId), ['o1', null]);
    expect(
      find.text("L'ordine scelto è stato chiuso: il DDT viene inviato senza ordine."),
      findsOneWidget,
    );
    await closeToasts(tester);
  });
}
