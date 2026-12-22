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
import 'package:tasktap_mobile/core/files/capture_store.dart';
import 'package:tasktap_mobile/data/local/app_database.dart';
import 'package:tasktap_mobile/data/magazzino/ddt_api_client.dart';
import 'package:tasktap_mobile/data/magazzino/ddt_upload_queue_watcher.dart'
    show ddtUploadQueueProvider;
import 'package:tasktap_mobile/data/magazzino/magazzino_api_client.dart';
import 'package:tasktap_mobile/data/sync/connectivity_provider.dart';
import 'package:tasktap_mobile/data/sync/sync_service.dart' show appDatabaseProvider;
import 'package:tasktap_mobile/features/magazzino/ddt/ddt_capture_picker.dart';
import 'package:tasktap_mobile/features/magazzino/ddt/ddt_capture_screen.dart';
import 'package:tasktap_mobile/features/magazzino/ddt/ddt_providers.dart';
import 'package:tasktap_mobile/features/magazzino/magazzino_providers.dart';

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
          ],
        ),
        ddtFornitoriProvider.overrideWith((ref) async => const []),
      ],
      child: MaterialApp(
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
    expect(find.textContaining('image/jpeg'), findsOneWidget);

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
}
