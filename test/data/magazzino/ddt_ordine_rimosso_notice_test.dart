// dart format width=100
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tasktap_mobile/core/router/app_router.dart' show rootNavigatorKey;
import 'package:tasktap_mobile/data/local/app_database.dart';
import 'package:tasktap_mobile/data/magazzino/ddt_api_client.dart';
import 'package:tasktap_mobile/data/magazzino/ddt_pending_repository.dart';
import 'package:tasktap_mobile/data/magazzino/ddt_upload_queue_watcher.dart';
import 'package:tasktap_mobile/data/sync/connectivity_provider.dart';
import 'package:tasktap_mobile/data/sync/sync_service.dart' show appDatabaseProvider;
import 'package:tasktap_mobile/l10n/app_localizations.dart';

class _ClosedOrderApi extends DdtApiClient {
  _ClosedOrderApi() : super(Dio());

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
    if (ordineFornitoreId != null) {
      throw DioException(
        requestOptions: RequestOptions(path: '/api/ddt-ingressi'),
        type: DioExceptionType.badResponse,
        response: Response(
          requestOptions: RequestOptions(path: '/api/ddt-ingressi'),
          statusCode: 409,
          data: {'code': 'ordine_not_receivable'},
        ),
      );
    }
    return DdtIngressoDto(
      id: 'srv-1',
      stato: 'Caricato',
      magazzinoId: magazzinoId,
      clientId: clientId,
      createdBy: 'u1',
      createdAt: DateTime.utc(2026, 12, 20),
    );
  }
}

void main() {
  testWidgets('a background sweep that drops a closed order shows it on screen', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    final tmp = Directory.systemTemp.createTempSync('ddt-notice-test');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        ddtApiClientProvider.overrideWithValue(_ClosedOrderApi()),
        isOnlineProvider.overrideWithValue(true),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          navigatorKey: rootNavigatorKey,
          locale: const Locale('it'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const Scaffold(),
        ),
      ),
    );

    await tester.runAsync(() async {
      final file = File('${tmp.path}/p1.jpg')..writeAsBytesSync([1, 2, 3]);
      final queue = container.read(ddtUploadQueueProvider);
      await queue.enqueue(
        magazzinoId: 'm1',
        ordineFornitoreId: 'o1',
        files: [
          DdtPendingFileInput(
            localPath: file.path,
            fileName: 'p1.jpg',
            contentType: 'image/jpeg',
            sizeBytes: 3,
          ),
        ],
        isOnline: false,
      );
      await queue.processAll();
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(
      find.text("L'ordine scelto è stato chiuso: il DDT viene inviato senza ordine."),
      findsOneWidget,
    );
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(db.close);
  });
}
