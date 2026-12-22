// dart format width=100
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:tasktap_mobile/data/magazzino/ddt_api_client.dart';

class MockDio extends Mock implements Dio {}

Response<T> _okResponse<T>(T data, String path) =>
    Response<T>(data: data, statusCode: 200, requestOptions: RequestOptions(path: path));

void main() {
  setUpAll(() => registerFallbackValue(RequestOptions(path: '/')));

  group('DTO parsing (camelCase, backend shapes)', () {
    test('DdtListPage parses PaginatedResult envelope', () {
      final page = DdtListPage.fromJson({
        'items': [
          {
            'id': 'd1',
            'stato': 'DaRivedere',
            'fornitoreId': 'f1',
            'numeroDocumento': '123/2026',
            'dataDocumento': '2026-12-20',
            'magazzinoId': 'm1',
            'pagine': 3,
            'createdBy': 'u1',
            'createdAt': '2026-12-20T09:30:00Z',
          },
        ],
        'page': 1,
        'pageSize': 50,
        'totalItems': 1,
        'totalPages': 1,
      });

      expect(page.items, hasLength(1));
      expect(page.items.first.id, 'd1');
      expect(page.items.first.stato, 'DaRivedere');
      expect(page.items.first.numeroDocumento, '123/2026');
      expect(page.items.first.dataDocumento, '2026-12-20');
      expect(page.items.first.pagine, 3);
      expect(page.items.first.createdAt.toUtc(), DateTime.utc(2026, 12, 20, 9, 30));
      expect(page.totalItems, 1);
      expect(page.hasMore, isFalse);
    });

    test('DdtIngressoDto parses allegati and extracted righe with string decimals', () {
      final dto = DdtIngressoDto.fromJson({
        'id': 'd1',
        'stato': 'DaRivedere',
        'magazzinoId': 'm1',
        'clientId': 'c1',
        'createdBy': 'u1',
        'createdAt': '2026-12-20T09:30:00Z',
        'numeroDocumento': 'DDT 77',
        'dataDocumento': '2026-12-19',
        'modelloProvider': 'openrouter',
        'modelloNome': 'vision-1',
        'allegati': [
          {
            'id': 'a1',
            'numero': 1,
            'fileName': 'pagina1.jpg',
            'contentType': 'image/jpeg',
            'sizeBytes': 1200,
            'sha256': 'abc',
          },
        ],
        'righe': [
          {
            'id': 'r1',
            'numero': 1,
            'codiceEstratto': 'ART-1',
            'descrizioneEstratta': 'Tubo',
            'quantitaEstratta': '2.5',
            'unitaEstratta': 'mt',
            'dubbio': true,
          },
        ],
      });

      expect(dto.stato, 'DaRivedere');
      expect(dto.numeroDocumento, 'DDT 77');
      expect(dto.dataDocumento, '2026-12-19');
      expect(dto.allegati.single.fileName, 'pagina1.jpg');
      expect(dto.allegati.single.sizeBytes, 1200);
      expect(dto.righe.single.quantitaEstratta, 2.5);
      expect(dto.righe.single.dubbio, isTrue);
      expect(dto.isProcessing, isFalse);
    });

    test('processing states are recognised', () {
      for (final stato in ['Caricato', 'InElaborazione']) {
        final dto = DdtIngressoDto.fromJson({'id': 'x', 'stato': stato});
        expect(dto.isProcessing, isTrue, reason: stato);
      }
      final listItem = DdtIngressoListItemDto.fromJson({'id': 'x', 'stato': 'Caricato'});
      expect(listItem.isProcessing, isTrue);
    });
  });

  group('DdtApiClient.uploadDdt', () {
    late MockDio dio;
    late DdtApiClient client;
    late Directory tmp;
    late File page1;
    late File page2;

    setUp(() async {
      dio = MockDio();
      client = DdtApiClient(dio);
      tmp = await Directory.systemTemp.createTemp('ddt-api-test');
      page1 = File('${tmp.path}/p1.jpg')..writeAsBytesSync([0xFF, 0xD8, 0xFF, 0x01]);
      page2 = File('${tmp.path}/p2.pdf')..writeAsBytesSync([0x25, 0x50, 0x44, 0x46, 0x2D]);
    });

    tearDown(() async {
      if (await tmp.exists()) await tmp.delete(recursive: true);
    });

    test('sends multipart fields and repeated files named files', () async {
      FormData? captured;
      when(
        () => dio.post<Map<String, dynamic>>(
          '/api/ddt-ingressi',
          data: any(named: 'data'),
          options: any(named: 'options'),
        ),
      ).thenAnswer((inv) async {
        captured = inv.namedArguments[#data] as FormData;
        return _okResponse({'id': 'ddt-1', 'stato': 'Caricato'}, '/api/ddt-ingressi');
      });

      final result = await client.uploadDdt(
        clientId: '11111111-1111-4111-8111-111111111111',
        magazzinoId: 'm1',
        fornitoreId: 'f1',
        numeroDocumento: '123/2026',
        dataDocumento: DateTime.utc(2026, 12, 20),
        files: [
          DdtUploadFile(localPath: page1.path, fileName: 'p1.jpg', contentType: 'image/jpeg'),
          DdtUploadFile(localPath: page2.path, fileName: 'p2.pdf', contentType: 'application/pdf'),
        ],
      );

      expect(result.id, 'ddt-1');
      expect(captured, isNotNull);
      final fields = {for (final e in captured!.fields) e.key: e.value};
      expect(fields['clientId'], '11111111-1111-4111-8111-111111111111');
      expect(fields['magazzinoId'], 'm1');
      expect(fields['fornitoreId'], 'f1');
      expect(fields['numeroDocumento'], '123/2026');
      expect(fields['dataDocumento'], '2026-12-20');
      final fileParts = captured!.files.where((e) => e.key == 'files').toList();
      expect(fileParts, hasLength(2));
      expect(fileParts[0].value.filename, 'p1.jpg');
      expect(fileParts[1].value.filename, 'p2.pdf');
      expect(fileParts[1].value.contentType.toString(), contains('application/pdf'));
    });

    test('omits absent optional fields', () async {
      FormData? captured;
      when(
        () => dio.post<Map<String, dynamic>>(
          '/api/ddt-ingressi',
          data: any(named: 'data'),
          options: any(named: 'options'),
        ),
      ).thenAnswer((inv) async {
        captured = inv.namedArguments[#data] as FormData;
        return _okResponse({'id': 'ddt-2', 'stato': 'Caricato'}, '/api/ddt-ingressi');
      });

      await client.uploadDdt(
        clientId: 'c1',
        magazzinoId: 'm1',
        files: [
          DdtUploadFile(localPath: page1.path, fileName: 'p1.jpg', contentType: 'image/jpeg'),
        ],
      );

      final fields = {for (final e in captured!.fields) e.key: e.value};
      expect(fields.keys, containsAll(['clientId', 'magazzinoId']));
      expect(fields.containsKey('fornitoreId'), isFalse);
      expect(fields.containsKey('ordineFornitoreId'), isFalse);
      expect(fields.containsKey('numeroDocumento'), isFalse);
      expect(fields.containsKey('dataDocumento'), isFalse);
    });
  });

  group('DdtApiClient reads', () {
    late MockDio dio;
    late DdtApiClient client;

    setUp(() {
      dio = MockDio();
      client = DdtApiClient(dio);
    });

    test('listDdt passes stato/filter query and parses envelope', () async {
      RequestOptions? captured;
      when(
        () => dio.get<Map<String, dynamic>>(
          '/api/ddt-ingressi',
          queryParameters: any(named: 'queryParameters'),
        ),
      ).thenAnswer((inv) async {
        captured = RequestOptions(
          path: '/api/ddt-ingressi',
          queryParameters: inv.namedArguments[#queryParameters] as Map<String, dynamic>,
        );
        return _okResponse({
          'items': <Map<String, dynamic>>[],
          'page': 1,
          'pageSize': 50,
          'totalItems': 0,
          'totalPages': 0,
        }, '/api/ddt-ingressi');
      });

      await client.listDdt(stato: 'DaRivedere', q: '123', pageSize: 50);

      expect(captured!.queryParameters['stato'], 'DaRivedere');
      expect(captured!.queryParameters['q'], '123');
      expect(captured!.queryParameters['page'], 1);
      expect(captured!.queryParameters['pageSize'], 50);
    });

    test('getDdt reads the detail document', () async {
      when(() => dio.get<Map<String, dynamic>>('/api/ddt-ingressi/d1')).thenAnswer(
        (_) async => _okResponse({
          'id': 'd1',
          'stato': 'Confermato',
          'magazzinoId': 'm1',
          'clientId': 'c1',
          'createdBy': 'u1',
          'createdAt': '2026-12-20T09:30:00Z',
          'righe': <Map<String, dynamic>>[],
          'allegati': <Map<String, dynamic>>[],
        }, '/api/ddt-ingressi/d1'),
      );

      final dto = await client.getDdt('d1');
      expect(dto.id, 'd1');
      expect(dto.stato, 'Confermato');
    });

    test('getFornitori parses the PaginatedResult envelope', () async {
      when(
        () => dio.get<dynamic>(
          '/api/fornitori',
          queryParameters: any(named: 'queryParameters'),
        ),
      ).thenAnswer(
        (_) async => _okResponse({
          'items': [
            {'id': 'f1', 'ragioneSociale': 'Ricambi Nord Srl'},
          ],
          'page': 1,
          'pageSize': 100,
          'totalItems': 1,
          'totalPages': 1,
        }, '/api/fornitori'),
      );

      final fornitori = await client.getFornitori();
      expect(fornitori.single.ragioneSociale, 'Ricambi Nord Srl');
    });

    test('getOrdiniAperti reads the bare array and sends q/take', () async {
      when(
        () => dio.get<List<dynamic>>(
          '/api/ddt-ingressi/ordini-aperti',
          queryParameters: any(named: 'queryParameters'),
        ),
      ).thenAnswer(
        (_) async => _okResponse<List<dynamic>>([
          {
            'id': 'o1',
            'numero': 'OA-7',
            'fornitoreId': 'f1',
            'fornitore': 'Ricambi Nord Srl',
            'dataOrdine': '2026-12-01',
            'dataConsegnaPrevista': null,
            'magazzinoDestinazioneId': 'm1',
          },
        ], '/api/ddt-ingressi/ordini-aperti'),
      );

      final ordine = (await client.getOrdiniAperti(q: 'nord')).single;
      expect(ordine.numero, 'OA-7');
      expect(ordine.fornitore, 'Ricambi Nord Srl');
      expect(ordine.dataConsegnaPrevista, isNull);
      expect(ordine.magazzinoDestinazioneId, 'm1');
      verify(
        () => dio.get<List<dynamic>>(
          '/api/ddt-ingressi/ordini-aperti',
          queryParameters: {'q': 'nord', 'take': 100},
        ),
      ).called(1);
    });
  });
}
