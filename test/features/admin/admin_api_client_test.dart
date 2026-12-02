// test/features/admin/admin_api_client_test.dart
//
// Every create*/update* method in AdminApiClient that expects a created-entity id back from the
// backend must read the actual response shape. The backend's shared `BasicPkResponse` (and the
// one hand-rolled `Ok(new { id = ... })` in SquadreController.Create) both serialize as
// `{"id": "..."}` — never `{"<entityName>Id": "..."}`. Reading the wrong key doesn't just return
// a wrong value, it throws (`null is not a subtype of String`) on every successful create, so the
// technician/admin sees "save failed" for a write that actually succeeded server-side.
//
// This file pins the correct key for every create method that parses an id out of the response,
// so a future copy-paste of this same wrong-key mistake fails a test instead of shipping.
//
// Also covers AdminApiClient.addSquadraMember: backend `SquadraRuoloEnum` (WorkEnums.cs) has no
// [JsonStringEnumConverter] and no `TeamLead` value — it deserializes as a bare integer
// (Membro = 0, Capo = 1). Sending `ruolo` as a JSON string fails deserialization for every
// add-member/change-role call.

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:tasktap_mobile/features/admin/admin_api_client.dart';

class MockDio extends Mock implements Dio {}

Response<T> _okResponse<T>(T data, String path) =>
    Response<T>(data: data, statusCode: 200, requestOptions: RequestOptions(path: path));

void main() {
  late MockDio mockDio;
  late AdminApiClient client;

  setUpAll(() {
    registerFallbackValue(RequestOptions(path: '/'));
  });

  setUp(() {
    mockDio = MockDio();
    client = AdminApiClient(mockDio);
  });

  group('create* methods read the backend\'s actual `{"id": ...}` response shape', () {
    test('createCustomer reads "id", not "customerId"', () async {
      when(
        () => mockDio.post<Map<String, dynamic>>('/api/customers', data: any(named: 'data')),
      ).thenAnswer((_) async => _okResponse({'id': 'cust-1'}, '/api/customers'));

      final id = await client.createCustomer(companyName: 'Acme');

      expect(id, 'cust-1');
    });

    test('createLocation reads "id", not "locationId"', () async {
      when(
        () => mockDio.post<Map<String, dynamic>>('/api/locations', data: any(named: 'data')),
      ).thenAnswer((_) async => _okResponse({'id': 'loc-1'}, '/api/locations'));

      final id = await client.createLocation(customerId: 'cust-1', name: 'Sede');

      expect(id, 'loc-1');
    });

    test('createCantiere reads "id", not "cantiereId"', () async {
      when(
        () => mockDio.post<Map<String, dynamic>>('/api/cantieri', data: any(named: 'data')),
      ).thenAnswer((_) async => _okResponse({'id': 'cant-1'}, '/api/cantieri'));

      final id = await client.createCantiere(name: 'Cantiere A');

      expect(id, 'cant-1');
    });

    test('createSchedule reads "id", not "scheduleId"', () async {
      when(
        () => mockDio.post<Map<String, dynamic>>('/api/schedules', data: any(named: 'data')),
      ).thenAnswer((_) async => _okResponse({'id': 'sched-1'}, '/api/schedules'));

      final id = await client.createSchedule(
        activityDate: DateTime(2026, 8, 24),
        timeStartMinutes: 480,
        timeEndMinutes: 600,
        technicianIds: const ['u1'],
        statusId: 1,
        locationId: 'loc-1',
      );

      expect(id, 'sched-1');
    });

    test('createMateriale reads "id", not "materialId"', () async {
      when(
        () => mockDio.post<Map<String, dynamic>>('/api/materiali', data: any(named: 'data')),
      ).thenAnswer((_) async => _okResponse({'id': 'mat-1'}, '/api/materiali'));

      final id = await client.createMateriale(code: 'M1', name: 'Guarnizione');

      expect(id, 'mat-1');
    });

    test('createProdottoAssistenza reads "id", not "prodottoAssistenzaId"', () async {
      when(
        () => mockDio.post<Map<String, dynamic>>(
          '/api/prodottoassistenza',
          data: any(named: 'data'),
        ),
      ).thenAnswer((_) async => _okResponse({'id': 'prod-1'}, '/api/prodottoassistenza'));

      final id = await client.createProdottoAssistenza(
        name: 'Caldaia',
        customerId: 'cust-1',
        locationId: 'loc-1',
      );

      expect(id, 'prod-1');
    });

    test('createContract reads "id", not "contractId"', () async {
      when(
        () => mockDio.post<Map<String, dynamic>>('/api/contracts', data: any(named: 'data')),
      ).thenAnswer((_) async => _okResponse({'id': 'contr-1'}, '/api/contracts'));

      final id = await client.createContract(
        name: 'Manutenzione annuale',
        customerId: 'cust-1',
        startDate: DateTime(2026, 1, 1),
      );

      expect(id, 'contr-1');
    });

    test('createSquadra reads "id", not "squadraId"', () async {
      when(
        () => mockDio.post<Map<String, dynamic>>('/api/squadre', data: any(named: 'data')),
      ).thenAnswer((_) async => _okResponse({'id': 'sq-1'}, '/api/squadre'));

      final id = await client.createSquadra(nome: 'Squadra Nord');

      expect(id, 'sq-1');
    });
  });

  group('addSquadraMember sends "ruolo" as the integer the backend enum expects', () {
    test('defaults to Membro (0), not a string', () async {
      when(
        () => mockDio.post<dynamic>(any(that: contains('/membri')), data: any(named: 'data')),
      ).thenAnswer((_) async => _okResponse(null, '/api/squadre/sq-1/membri'));

      await client.addSquadraMember('sq-1', userId: 'u1');

      final captured = verify(
        () => mockDio.post<dynamic>(
          '/api/squadre/sq-1/membri',
          data: captureAny(named: 'data'),
        ),
      ).captured;

      final body = captured.first as Map<String, dynamic>;
      expect(body['userId'], 'u1');
      expect(body['ruolo'], 0);
      expect(body['ruolo'], isA<int>());
    });

    test('sends Capo as integer 1', () async {
      when(
        () => mockDio.post<dynamic>('/api/squadre/sq-1/membri', data: any(named: 'data')),
      ).thenAnswer((_) async => _okResponse(null, '/api/squadre/sq-1/membri'));

      await client.addSquadraMember('sq-1', userId: 'u1', ruolo: SquadraRuolo.capo);

      final captured = verify(
        () => mockDio.post<dynamic>(
          '/api/squadre/sq-1/membri',
          data: captureAny(named: 'data'),
        ),
      ).captured;

      final body = captured.first as Map<String, dynamic>;
      expect(body['ruolo'], 1);
    });
  });

  group('updateSquadra', () {
    test('sends isActive so a squadra can be deactivated/reactivated', () async {
      when(
        () => mockDio.put<dynamic>('/api/squadre/sq-1', data: any(named: 'data')),
      ).thenAnswer((_) async => _okResponse(null, '/api/squadre/sq-1'));

      await client.updateSquadra('sq-1', nome: 'Squadra Nord', isActive: false);

      final captured = verify(
        () => mockDio.put<dynamic>('/api/squadre/sq-1', data: captureAny(named: 'data')),
      ).captured;
      final body = captured.first as Map<String, dynamic>;
      expect(body['isActive'], isFalse);
    });
  });

  group('fetchAllUsersWithSquadraInfo', () {
    // Gaps 6/7 of the feature audit: squadra member counts and last-access display are both
    // derived from this one bulk `/api/users` fetch rather than an N+1 over squadre or members.
    test('sends isActive=true and paginates until totalPages is exhausted', () async {
      when(
        () => mockDio.get<Map<String, dynamic>>(
          '/api/users',
          queryParameters: any(named: 'queryParameters'),
        ),
      ).thenAnswer((invocation) async {
        final params =
            invocation.namedArguments[const Symbol('queryParameters')] as Map<String, dynamic>;
        final page = params['page'] as int;
        if (page == 1) {
          return _okResponse({
            'items': [
              {'id': 'u1', 'squadraId': 'sq-1', 'lastAccessAt': '2026-08-20T10:00:00Z'},
            ],
            'page': 1,
            'pageSize': 100,
            'totalItems': 2,
            'totalPages': 2,
          }, '/api/users');
        }
        return _okResponse({
          'items': [
            {'id': 'u2', 'squadraId': 'sq-1', 'lastAccessAt': null},
          ],
          'page': 2,
          'pageSize': 100,
          'totalItems': 2,
          'totalPages': 2,
        }, '/api/users');
      });

      final users = await client.fetchAllUsersWithSquadraInfo();

      expect(users.map((u) => u['id']), ['u1', 'u2']);

      final captured = verify(
        () => mockDio.get<Map<String, dynamic>>(
          '/api/users',
          queryParameters: captureAny(named: 'queryParameters'),
        ),
      ).captured;
      expect(captured.length, 2);
      expect((captured[0] as Map)['isActive'], true);
      expect((captured[0] as Map)['page'], 1);
      expect((captured[1] as Map)['page'], 2);
    });

    test('makes exactly one call when there is only one page', () async {
      when(
        () => mockDio.get<Map<String, dynamic>>(
          '/api/users',
          queryParameters: any(named: 'queryParameters'),
        ),
      ).thenAnswer(
        (_) async => _okResponse({
          'items': [
            {'id': 'u1', 'squadraId': null, 'lastAccessAt': null},
          ],
          'page': 1,
          'pageSize': 100,
          'totalItems': 1,
          'totalPages': 1,
        }, '/api/users'),
      );

      final users = await client.fetchAllUsersWithSquadraInfo();

      expect(users.length, 1);
      verify(
        () => mockDio.get<Map<String, dynamic>>(
          '/api/users',
          queryParameters: any(named: 'queryParameters'),
        ),
      ).called(1);
    });

    test('omits isActive when activeOnly is false', () async {
      when(
        () => mockDio.get<Map<String, dynamic>>(
          '/api/users',
          queryParameters: any(named: 'queryParameters'),
        ),
      ).thenAnswer(
        (_) async => _okResponse({
          'items': <Map<String, dynamic>>[],
          'page': 1,
          'pageSize': 100,
          'totalItems': 0,
          'totalPages': 1,
        }, '/api/users'),
      );

      await client.fetchAllUsersWithSquadraInfo(activeOnly: false);

      final captured = verify(
        () => mockDio.get<Map<String, dynamic>>(
          '/api/users',
          queryParameters: captureAny(named: 'queryParameters'),
        ),
      ).captured;
      expect((captured.first as Map).containsKey('isActive'), isFalse);
    });
  });

  group('delete* methods', () {
    test('deleteCustomer DELETEs /api/customers/{id}', () async {
      when(
        () => mockDio.delete<dynamic>('/api/customers/cust-1'),
      ).thenAnswer((_) async => _okResponse(null, '/api/customers/cust-1'));

      await client.deleteCustomer('cust-1');

      verify(() => mockDio.delete<dynamic>('/api/customers/cust-1')).called(1);
    });

    test('deleteCantiere DELETEs /api/cantieri/{id}', () async {
      when(
        () => mockDio.delete<dynamic>('/api/cantieri/cant-1'),
      ).thenAnswer((_) async => _okResponse(null, '/api/cantieri/cant-1'));

      await client.deleteCantiere('cant-1');

      verify(() => mockDio.delete<dynamic>('/api/cantieri/cant-1')).called(1);
    });

    // Gap 5 of the feature audit: mobile admin previously never let you deactivate a materiale.
    test('deleteMateriale DELETEs /api/materiali/{id} (soft-delete server-side)', () async {
      when(
        () => mockDio.delete<dynamic>('/api/materiali/mat-1'),
      ).thenAnswer((_) async => _okResponse(null, '/api/materiali/mat-1'));

      await client.deleteMateriale('mat-1');

      verify(() => mockDio.delete<dynamic>('/api/materiali/mat-1')).called(1);
    });
  });

  // Gap 5 of the feature audit: AliquotaIVA had no mobile field at all.
  group('materiale AliquotaIVA', () {
    test('createMateriale sends aliquotaIVA', () async {
      when(
        () => mockDio.post<Map<String, dynamic>>('/api/materiali', data: any(named: 'data')),
      ).thenAnswer((_) async => _okResponse({'id': 'mat-1'}, '/api/materiali'));

      await client.createMateriale(code: 'M1', name: 'Guarnizione', aliquotaIva: 22);

      final captured = verify(
        () => mockDio.post<Map<String, dynamic>>('/api/materiali', data: captureAny(named: 'data')),
      ).captured.single as Map;
      expect(captured['aliquotaIVA'], 22);
    });

    test('updateMateriale sends a 0.00 aliquotaIVA (reverse-charge/exempt), not omitting it', () async {
      when(
        () => mockDio.put<dynamic>('/api/materiali/mat-1', data: any(named: 'data')),
      ).thenAnswer((_) async => _okResponse(null, '/api/materiali/mat-1'));

      await client.updateMateriale('mat-1', aliquotaIva: 0);

      final captured = verify(
        () => mockDio.put<dynamic>('/api/materiali/mat-1', data: captureAny(named: 'data')),
      ).captured.single as Map;
      expect(captured['aliquotaIVA'], 0);
    });
  });

  group('materiale barcodes (Gap 5)', () {
    test('fetchMaterialeBarcodes reads the bare array GET returns', () async {
      when(() => mockDio.get<List<dynamic>>('/api/materiali/mat-1/barcodes')).thenAnswer(
        (_) async => _okResponse([
          {'id': 'b1', 'barcode': '123456', 'barcodeType': 'EAN13', 'isPrimary': true},
        ], '/api/materiali/mat-1/barcodes'),
      );

      final result = await client.fetchMaterialeBarcodes('mat-1');

      expect(result, hasLength(1));
      expect(result.single['barcode'], '123456');
    });

    test('addMaterialeBarcode posts barcode/type/isPrimary', () async {
      when(
        () => mockDio.post<dynamic>('/api/materiali/mat-1/barcodes', data: any(named: 'data')),
      ).thenAnswer((_) async => _okResponse(null, '/api/materiali/mat-1/barcodes'));

      await client.addMaterialeBarcode('mat-1', barcode: '999', barcodeType: 'EAN13', isPrimary: true);

      final captured = verify(
        () =>
            mockDio.post<dynamic>('/api/materiali/mat-1/barcodes', data: captureAny(named: 'data')),
      ).captured.single as Map;
      expect(captured['barcode'], '999');
      expect(captured['isPrimary'], isTrue);
    });

    test('deleteMaterialeBarcode DELETEs the barcode sub-resource', () async {
      when(
        () => mockDio.delete<dynamic>('/api/materiali/mat-1/barcodes/b1'),
      ).thenAnswer((_) async => _okResponse(null, '/api/materiali/mat-1/barcodes/b1'));

      await client.deleteMaterialeBarcode('mat-1', 'b1');

      verify(() => mockDio.delete<dynamic>('/api/materiali/mat-1/barcodes/b1')).called(1);
    });

    test('setPrimaryMaterialeBarcode PUTs the /primary sub-route', () async {
      when(
        () => mockDio.put<dynamic>('/api/materiali/mat-1/barcodes/b1/primary'),
      ).thenAnswer((_) async => _okResponse(null, '/api/materiali/mat-1/barcodes/b1/primary'));

      await client.setPrimaryMaterialeBarcode('mat-1', 'b1');

      verify(() => mockDio.put<dynamic>('/api/materiali/mat-1/barcodes/b1/primary')).called(1);
    });
  });

  group('materiale image (Gap 5)', () {
    test('uploadMaterialeImage reads contentUrl from the response', () async {
      when(
        () => mockDio.post<Map<String, dynamic>>(
          '/api/materiali/mat-1/image',
          data: any(named: 'data'),
          options: any(named: 'options'),
        ),
      ).thenAnswer(
        (_) async => _okResponse({
          'allegatoId': 'a1',
          'contentUrl': '/api/materiali/mat-1/image/content',
        }, '/api/materiali/mat-1/image'),
      );

      final url = await client.uploadMaterialeImage(
        'mat-1',
        bytes: [1, 2, 3],
        fileName: 'foto.jpg',
        contentType: 'image/jpeg',
      );

      expect(url, '/api/materiali/mat-1/image/content');
    });

    test('deleteMaterialeImage DELETEs /api/materiali/{id}/image', () async {
      when(
        () => mockDio.delete<dynamic>('/api/materiali/mat-1/image'),
      ).thenAnswer((_) async => _okResponse(null, '/api/materiali/mat-1/image'));

      await client.deleteMaterialeImage('mat-1');

      verify(() => mockDio.delete<dynamic>('/api/materiali/mat-1/image')).called(1);
    });
  });

  group('fetchMaterialeDetail (Gap 5 prefill)', () {
    test('reads the full MaterialeWithBarcodesDto envelope', () async {
      when(() => mockDio.get<Map<String, dynamic>>('/api/materiali/mat-1')).thenAnswer(
        (_) async => _okResponse({
          'id': 'mat-1',
          'code': 'M1',
          'name': 'Guarnizione',
          'aliquotaIVA': 22.0,
          'barcodes': <Map<String, dynamic>>[],
        }, '/api/materiali/mat-1'),
      );

      final detail = await client.fetchMaterialeDetail('mat-1');

      expect(detail?['aliquotaIVA'], 22.0);
    });
  });

  // Cantieri module #8, Gap 1: contacts CRUD (UpsertCantiereContactRequest fields — name/role/
  // phone/email/notes, camelCase per CantieriController.cs:386-393).
  group('cantiere contacts (Gap 1)', () {
    test('addCantiereContact posts to the contacts sub-route and reads "id"', () async {
      when(
        () => mockDio.post<Map<String, dynamic>>(
          '/api/cantieri/cant-1/contacts',
          data: any(named: 'data'),
        ),
      ).thenAnswer((_) async => _okResponse({'id': 'contact-1'}, '/api/cantieri/cant-1/contacts'));

      final id = await client.addCantiereContact('cant-1', name: 'Mario Rossi', phone: '333123');

      expect(id, 'contact-1');
      final captured = verify(
        () => mockDio.post<Map<String, dynamic>>(
          '/api/cantieri/cant-1/contacts',
          data: captureAny(named: 'data'),
        ),
      ).captured.single as Map;
      expect(captured['name'], 'Mario Rossi');
      expect(captured['phone'], '333123');
    });

    test('updateCantiereContact PUTs the contact sub-resource', () async {
      when(
        () => mockDio.put<dynamic>(
          '/api/cantieri/cant-1/contacts/contact-1',
          data: any(named: 'data'),
        ),
      ).thenAnswer(
        (_) async => _okResponse(null, '/api/cantieri/cant-1/contacts/contact-1'),
      );

      await client.updateCantiereContact('cant-1', 'contact-1', name: 'Mario Rossi', role: 'Titolare');

      final captured = verify(
        () => mockDio.put<dynamic>(
          '/api/cantieri/cant-1/contacts/contact-1',
          data: captureAny(named: 'data'),
        ),
      ).captured.single as Map;
      expect(captured['name'], 'Mario Rossi');
      expect(captured['role'], 'Titolare');
    });

    test('deleteCantiereContact DELETEs the contact sub-resource', () async {
      when(
        () => mockDio.delete<dynamic>('/api/cantieri/cant-1/contacts/contact-1'),
      ).thenAnswer((_) async => _okResponse(null, '/api/cantieri/cant-1/contacts/contact-1'));

      await client.deleteCantiereContact('cant-1', 'contact-1');

      verify(() => mockDio.delete<dynamic>('/api/cantieri/cant-1/contacts/contact-1')).called(1);
    });
  });

  // Cantieri module #8, Gap 2: crew/assignment CRUD (CreateCantiereAssignmentRequest — userId
  // (required)/role/startDate/endDate, CantieriController.cs:395-400).
  group('cantiere assignments (Gap 2)', () {
    test('addCantiereAssignment posts userId and reads "id"', () async {
      when(
        () => mockDio.post<Map<String, dynamic>>(
          '/api/cantieri/cant-1/assignments',
          data: any(named: 'data'),
        ),
      ).thenAnswer(
        (_) async => _okResponse({'id': 'assign-1'}, '/api/cantieri/cant-1/assignments'),
      );

      final id = await client.addCantiereAssignment('cant-1', userId: 'user-1', role: 'Elettricista');

      expect(id, 'assign-1');
      final captured = verify(
        () => mockDio.post<Map<String, dynamic>>(
          '/api/cantieri/cant-1/assignments',
          data: captureAny(named: 'data'),
        ),
      ).captured.single as Map;
      expect(captured['userId'], 'user-1');
      expect(captured['role'], 'Elettricista');
    });

    test('removeCantiereAssignment DELETEs the assignment sub-resource', () async {
      when(
        () => mockDio.delete<dynamic>('/api/cantieri/cant-1/assignments/assign-1'),
      ).thenAnswer((_) async => _okResponse(null, '/api/cantieri/cant-1/assignments/assign-1'));

      await client.removeCantiereAssignment('cant-1', 'assign-1');

      verify(
        () => mockDio.delete<dynamic>('/api/cantieri/cant-1/assignments/assign-1'),
      ).called(1);
    });
  });

  // Cantieri module #8, Gap 6: read-only linked-records sections (ore/interventi/rapportini) on
  // the cantiere detail screen — all live fetches, none of these are synced to Drift.
  group('cantiere linked records (Gap 6)', () {
    test('fetchCantiereDetail GETs /api/cantieri/{id} (contacts + assignments envelope)', () async {
      when(() => mockDio.get<Map<String, dynamic>>('/api/cantieri/cant-1')).thenAnswer(
        (_) async => _okResponse({
          'cantiere': {'id': 'cant-1', 'name': 'Cantiere A'},
          'contacts': <Map<String, dynamic>>[],
          'assignments': <Map<String, dynamic>>[],
        }, '/api/cantieri/cant-1'),
      );

      final detail = await client.fetchCantiereDetail('cant-1');

      expect(detail?['contacts'], isEmpty);
      expect(detail?['assignments'], isEmpty);
    });

    test('fetchCantiereTickets GETs /api/tickets filtered by cantiereId', () async {
      when(
        () => mockDio.get<Map<String, dynamic>>(
          '/api/tickets',
          queryParameters: any(named: 'queryParameters'),
        ),
      ).thenAnswer(
        (_) async => _okResponse({
          'items': [
            {'id': 't1', 'title': 'Guasto quadro'},
          ],
        }, '/api/tickets'),
      );

      final tickets = await client.fetchCantiereTickets('cant-1');

      expect(tickets, hasLength(1));
      final captured = verify(
        () => mockDio.get<Map<String, dynamic>>(
          '/api/tickets',
          queryParameters: captureAny(named: 'queryParameters'),
        ),
      ).captured.single as Map;
      expect(captured['cantiereId'], 'cant-1');
    });

    test('fetchCantiereWorkLogs GETs /api/cantiereworklog filtered by cantiereId', () async {
      when(
        () => mockDio.get<Map<String, dynamic>>(
          '/api/cantiereworklog',
          queryParameters: any(named: 'queryParameters'),
        ),
      ).thenAnswer(
        (_) async => _okResponse({
          'items': [
            {'id': 'wl1', 'workDate': '2026-08-20T00:00:00Z'},
          ],
        }, '/api/cantiereworklog'),
      );

      final logs = await client.fetchCantiereWorkLogs('cant-1');

      expect(logs, hasLength(1));
      final captured = verify(
        () => mockDio.get<Map<String, dynamic>>(
          '/api/cantiereworklog',
          queryParameters: captureAny(named: 'queryParameters'),
        ),
      ).captured.single as Map;
      expect(captured['cantiereId'], 'cant-1');
    });

    test('fetchReports sends cantiereId when provided, omits it otherwise', () async {
      when(
        () => mockDio.get<Map<String, dynamic>>(
          '/api/reports',
          queryParameters: any(named: 'queryParameters'),
        ),
      ).thenAnswer((_) async => _okResponse({'items': <Map<String, dynamic>>[]}, '/api/reports'));

      await client.fetchReports(cantiereId: 'cant-1');

      final captured = verify(
        () => mockDio.get<Map<String, dynamic>>(
          '/api/reports',
          queryParameters: captureAny(named: 'queryParameters'),
        ),
      ).captured.single as Map;
      expect(captured['cantiereId'], 'cant-1');
    });

    test('fetchReports forwards every supported list facet', () async {
      when(
        () => mockDio.get<Map<String, dynamic>>(
          '/api/reports',
          queryParameters: any(named: 'queryParameters'),
        ),
      ).thenAnswer((_) async => _okResponse({'items': <Map<String, dynamic>>[]}, '/api/reports'));

      await client.fetchReports(
        stato: 'Inviato',
        cantiereId: 'cant-1',
        customerId: 'cust-1',
        locationId: 'loc-1',
        ticketId: 'tick-1',
        dateFrom: DateTime.utc(2026, 11, 1),
        dateTo: DateTime.utc(2026, 11, 30, 23, 59, 59),
      );

      final captured = verify(
        () => mockDio.get<Map<String, dynamic>>(
          '/api/reports',
          queryParameters: captureAny(named: 'queryParameters'),
        ),
      ).captured.single as Map;
      expect(captured['stato'], 'Inviato');
      expect(captured['cantiereId'], 'cant-1');
      expect(captured['customerId'], 'cust-1');
      expect(captured['locationId'], 'loc-1');
      expect(captured['ticketId'], 'tick-1');
      expect(captured['dateFrom'], '2026-11-01T00:00:00.000Z');
      expect(captured['dateTo'], '2026-11-30T23:59:59.000Z');
    });
  });

  // Cantieri module #8, Gap 5: Cantiere.CommessaId existed on the backend entity but neither
  // CreateCantiereRequest nor UpdateCantiereRequest accepted it (fixed backend-side in af9039c,
  // "Accept CommessaId on cantiere create/update") — until then a mobile field here would have
  // silently no-opped, so it was deliberately left unbuilt in the prior pass.
  group('cantiere commessa (Gap 5)', () {
    test('createCantiere sends commessaId when provided', () async {
      when(
        () => mockDio.post<Map<String, dynamic>>('/api/cantieri', data: any(named: 'data')),
      ).thenAnswer((_) async => _okResponse({'id': 'cant-1'}, '/api/cantieri'));

      await client.createCantiere(name: 'Cantiere A', commessaId: 'commessa-1');

      final captured = verify(
        () => mockDio.post<Map<String, dynamic>>('/api/cantieri', data: captureAny(named: 'data')),
      ).captured.single as Map;
      expect(captured['commessaId'], 'commessa-1');
    });

    test('createCantiere omits commessaId when not provided', () async {
      when(
        () => mockDio.post<Map<String, dynamic>>('/api/cantieri', data: any(named: 'data')),
      ).thenAnswer((_) async => _okResponse({'id': 'cant-1'}, '/api/cantieri'));

      await client.createCantiere(name: 'Cantiere A');

      final captured = verify(
        () => mockDio.post<Map<String, dynamic>>('/api/cantieri', data: captureAny(named: 'data')),
      ).captured.single as Map;
      expect(captured.containsKey('commessaId'), isFalse);
    });

    test('updateCantiere sends commessaId when provided', () async {
      when(
        () => mockDio.put<dynamic>('/api/cantieri/cant-1', data: any(named: 'data')),
      ).thenAnswer((_) async => _okResponse(null, '/api/cantieri/cant-1'));

      await client.updateCantiere('cant-1', name: 'Cantiere A', commessaId: 'commessa-1');

      final captured = verify(
        () => mockDio.put<dynamic>('/api/cantieri/cant-1', data: captureAny(named: 'data')),
      ).captured.single as Map;
      expect(captured['commessaId'], 'commessa-1');
    });

    test('fetchCommesse GETs /api/commesse and reads the paginated envelope', () async {
      when(
        () => mockDio.get<Map<String, dynamic>>(
          '/api/commesse',
          queryParameters: any(named: 'queryParameters'),
        ),
      ).thenAnswer(
        (_) async => _okResponse({
          'items': [
            {'id': 'commessa-1', 'codice': 'COM-001', 'descrizione': 'Manutenzione annuale'},
          ],
        }, '/api/commesse'),
      );

      final commesse = await client.fetchCommesse();

      expect(commesse, hasLength(1));
      expect(commesse.single['codice'], 'COM-001');
    });

    // Item 2 of the admin-form audit: the cantiere form's Commessa picker showed every commessa
    // across every customer regardless of the selected client — CommesseController.GetAll already
    // accepts a `customerId` query param server-side, mobile just never sent it.
    test('fetchCommesse sends customerId as a query param when given', () async {
      when(
        () => mockDio.get<Map<String, dynamic>>(
          '/api/commesse',
          queryParameters: any(named: 'queryParameters'),
        ),
      ).thenAnswer((_) async => _okResponse({'items': <dynamic>[]}, '/api/commesse'));

      await client.fetchCommesse(customerId: 'cust-1');

      final captured = verify(
        () => mockDio.get<Map<String, dynamic>>(
          '/api/commesse',
          queryParameters: captureAny(named: 'queryParameters'),
        ),
      ).captured.single as Map;
      expect(captured['customerId'], 'cust-1');
    });

    test('fetchCommesse omits customerId when not given', () async {
      when(
        () => mockDio.get<Map<String, dynamic>>(
          '/api/commesse',
          queryParameters: any(named: 'queryParameters'),
        ),
      ).thenAnswer((_) async => _okResponse({'items': <dynamic>[]}, '/api/commesse'));

      await client.fetchCommesse();

      final captured = verify(
        () => mockDio.get<Map<String, dynamic>>(
          '/api/commesse',
          queryParameters: captureAny(named: 'queryParameters'),
        ),
      ).captured.single as Map;
      expect(captured.containsKey('customerId'), isFalse);
    });
  });

  // Gap 3 of the feature audit: create/update already existed for Locations, delete did not.
  group('deleteLocation (Gap 3)', () {
    test('DELETEs /api/locations/{id}', () async {
      when(
        () => mockDio.delete<dynamic>('/api/locations/loc-1'),
      ).thenAnswer((_) async => _okResponse(null, '/api/locations/loc-1'));

      await client.deleteLocation('loc-1');

      verify(() => mockDio.delete<dynamic>('/api/locations/loc-1')).called(1);
    });
  });

  // Gap 7/8 of the feature audit: a customer's Contratti/Prodotti sections need the backend's own
  // customerId filter, not a client-side filter over an unpaginated (default 20-item) fetch.
  group('customer-scoped fetches (Gap 7/8)', () {
    test('fetchContracts sends customerId as a query param when given', () async {
      when(
        () => mockDio.get<Map<String, dynamic>>(
          '/api/contracts',
          queryParameters: any(named: 'queryParameters'),
        ),
      ).thenAnswer((_) async => _okResponse({'items': <dynamic>[]}, '/api/contracts'));

      await client.fetchContracts(customerId: 'cust-1');

      final captured = verify(
        () => mockDio.get<Map<String, dynamic>>(
          '/api/contracts',
          queryParameters: captureAny(named: 'queryParameters'),
        ),
      ).captured.single as Map;
      expect(captured['customerId'], 'cust-1');
    });

    test('fetchContracts omits customerId when not given', () async {
      when(
        () => mockDio.get<Map<String, dynamic>>(
          '/api/contracts',
          queryParameters: any(named: 'queryParameters'),
        ),
      ).thenAnswer((_) async => _okResponse({'items': <dynamic>[]}, '/api/contracts'));

      await client.fetchContracts();

      final captured = verify(
        () => mockDio.get<Map<String, dynamic>>(
          '/api/contracts',
          queryParameters: captureAny(named: 'queryParameters'),
        ),
      ).captured.single as Map;
      expect(captured.containsKey('customerId'), isFalse);
    });

    test('fetchProdottiAssistenza sends customerId as a query param when given', () async {
      when(
        () => mockDio.get<Map<String, dynamic>>(
          '/api/prodottoassistenza',
          queryParameters: any(named: 'queryParameters'),
        ),
      ).thenAnswer((_) async => _okResponse({'items': <dynamic>[]}, '/api/prodottoassistenza'));

      await client.fetchProdottiAssistenza(customerId: 'cust-1');

      final captured = verify(
        () => mockDio.get<Map<String, dynamic>>(
          '/api/prodottoassistenza',
          queryParameters: captureAny(named: 'queryParameters'),
        ),
      ).captured.single as Map;
      expect(captured['customerId'], 'cust-1');
    });

    test('fetchProdottiAssistenza sends the search text as q, trimmed, and omits it when blank', () async {
      when(
        () => mockDio.get<Map<String, dynamic>>(
          '/api/prodottoassistenza',
          queryParameters: any(named: 'queryParameters'),
        ),
      ).thenAnswer((_) async => _okResponse({'items': <dynamic>[]}, '/api/prodottoassistenza'));

      await client.fetchProdottiAssistenza(q: '  caldaia ');
      await client.fetchProdottiAssistenza(q: '   ');

      final captured = verify(
        () => mockDio.get<Map<String, dynamic>>(
          '/api/prodottoassistenza',
          queryParameters: captureAny(named: 'queryParameters'),
        ),
      ).captured.cast<Map>();
      expect(captured[0]['q'], 'caldaia');
      expect(captured[1].containsKey('q'), isFalse);
    });
  });

  // Feature audit module #10 (Prodotti/Servizi), Gaps 1/2/7: mobile only ever sent the original
  // scaffold field set. The backend's commercial fields (W6b Task 6 migration
  // AddProdottoAssistenzaCommercialFields) and lifecycle fields (W6b Task 6) use Italian wire
  // names via [JsonPropertyName] that don't match their Dart param names — `marca` → "marchio",
  // `code` → "codice", `category` → "categoria", `unitOfMeasure` → "um", `purchasePrice` →
  // "prezzoAcquisto", `salePrice` → "prezzoVendita" — everything else (modello/tipo/
  // dataInstallazione/ultimaManutenzione/prossimaManutenzione/externalId) is already
  // camelCase-identical between Dart and wire. See ProdottoAssistenza.cs:23-89 and
  // ProdottoAssistenzaController.cs:318-391 (Create/UpdateProdottoAssistenzaRequest).
  group('ProdottoAssistenza commercial + lifecycle fields (Gaps 1/2/7)', () {
    test('createProdottoAssistenza sends every new field under its Italian wire name', () async {
      when(
        () => mockDio.post<Map<String, dynamic>>(
          '/api/prodottoassistenza',
          data: any(named: 'data'),
        ),
      ).thenAnswer((_) async => _okResponse({'id': 'prod-1'}, '/api/prodottoassistenza'));

      await client.createProdottoAssistenza(
        name: 'Caldaia',
        customerId: 'cust-1',
        locationId: 'loc-1',
        code: 'PROD-001',
        category: 'Riscaldamento',
        unitOfMeasure: 'pz',
        purchasePrice: 100.5,
        salePrice: 199.9,
        marca: 'Baxi',
        modello: 'ECO5',
        tipo: 'Caldaia',
        dataInstallazione: DateTime(2024, 1, 15),
        ultimaManutenzione: DateTime(2025, 6, 1),
        prossimaManutenzione: DateTime(2026, 6, 1),
        externalId: 'EXT-42',
      );

      final captured = verify(
        () => mockDio.post<Map<String, dynamic>>(
          '/api/prodottoassistenza',
          data: captureAny(named: 'data'),
        ),
      ).captured.single as Map;
      expect(captured['codice'], 'PROD-001');
      expect(captured['categoria'], 'Riscaldamento');
      expect(captured['um'], 'pz');
      expect(captured['prezzoAcquisto'], 100.5);
      expect(captured['prezzoVendita'], 199.9);
      expect(captured['marchio'], 'Baxi');
      expect(captured['modello'], 'ECO5');
      expect(captured['tipo'], 'Caldaia');
      expect(captured['dataInstallazione'], DateTime(2024, 1, 15).toIso8601String());
      expect(captured['ultimaManutenzione'], DateTime(2025, 6, 1).toIso8601String());
      expect(captured['prossimaManutenzione'], DateTime(2026, 6, 1).toIso8601String());
      expect(captured['externalId'], 'EXT-42');
      // Never "marca" — that's the wire name for Materiale's brand field, not this entity's.
      expect(captured.containsKey('marca'), isFalse);
    });

    test('createProdottoAssistenza omits the new fields entirely when not given', () async {
      when(
        () => mockDio.post<Map<String, dynamic>>(
          '/api/prodottoassistenza',
          data: any(named: 'data'),
        ),
      ).thenAnswer((_) async => _okResponse({'id': 'prod-1'}, '/api/prodottoassistenza'));

      await client.createProdottoAssistenza(name: 'Caldaia', customerId: 'cust-1', locationId: 'loc-1');

      final captured = verify(
        () => mockDio.post<Map<String, dynamic>>(
          '/api/prodottoassistenza',
          data: captureAny(named: 'data'),
        ),
      ).captured.single as Map;
      for (final key in [
        'codice',
        'categoria',
        'um',
        'prezzoAcquisto',
        'prezzoVendita',
        'marchio',
        'modello',
        'tipo',
        'dataInstallazione',
        'ultimaManutenzione',
        'prossimaManutenzione',
        'externalId',
      ]) {
        expect(captured.containsKey(key), isFalse, reason: '"$key" should be omitted');
      }
    });

    test('updateProdottoAssistenza sends isActive and every new field under its wire name', () async {
      when(
        () => mockDio.put<dynamic>('/api/prodottoassistenza/prod-1', data: any(named: 'data')),
      ).thenAnswer((_) async => _okResponse(null, '/api/prodottoassistenza/prod-1'));

      await client.updateProdottoAssistenza(
        'prod-1',
        isActive: false,
        code: 'PROD-001',
        category: 'Riscaldamento',
        unitOfMeasure: 'pz',
        purchasePrice: 100.5,
        salePrice: 199.9,
        marca: 'Baxi',
        modello: 'ECO5',
        tipo: 'Caldaia',
        externalId: 'EXT-42',
      );

      final captured = verify(
        () => mockDio.put<dynamic>('/api/prodottoassistenza/prod-1', data: captureAny(named: 'data')),
      ).captured.single as Map;
      expect(captured['isActive'], isFalse);
      expect(captured['codice'], 'PROD-001');
      expect(captured['categoria'], 'Riscaldamento');
      expect(captured['um'], 'pz');
      expect(captured['prezzoAcquisto'], 100.5);
      expect(captured['prezzoVendita'], 199.9);
      expect(captured['marchio'], 'Baxi');
      expect(captured['modello'], 'ECO5');
      expect(captured['tipo'], 'Caldaia');
      expect(captured['externalId'], 'EXT-42');
    });
  });

  // Gap 5: ProdottoAssistenza had no delete anywhere on mobile despite the backend's hard-delete
  // endpoint existing (ProdottoAssistenzaController.cs:230-247).
  group('deleteProdottoAssistenza (Gap 5)', () {
    test('DELETEs /api/prodottoassistenza/{id}', () async {
      when(
        () => mockDio.delete<dynamic>('/api/prodottoassistenza/prod-1'),
      ).thenAnswer((_) async => _okResponse(null, '/api/prodottoassistenza/prod-1'));

      await client.deleteProdottoAssistenza('prod-1');

      verify(() => mockDio.delete<dynamic>('/api/prodottoassistenza/prod-1')).called(1);
    });
  });

  // Gap 3: Matricole — real 1:N serial-number sub-resource, previously entirely absent on mobile
  // (ProdottoAssistenzaController.cs:253-313: GET/POST .../matricole, DELETE .../matricole/{id}).
  group('Matricole (Gap 3)', () {
    test('fetchMatricole GETs the bare array the backend returns', () async {
      when(() => mockDio.get<List<dynamic>>('/api/prodottoassistenza/prod-1/matricole')).thenAnswer(
        (_) async => _okResponse([
          {'id': 'm1', 'numero': 'SN-001', 'note': null},
        ], '/api/prodottoassistenza/prod-1/matricole'),
      );

      final result = await client.fetchMatricole('prod-1');

      expect(result, hasLength(1));
      expect(result.single['numero'], 'SN-001');
    });

    test('addMatricola posts numero/note and reads "id"', () async {
      when(
        () => mockDio.post<Map<String, dynamic>>(
          '/api/prodottoassistenza/prod-1/matricole',
          data: any(named: 'data'),
        ),
      ).thenAnswer(
        (_) async =>
            _okResponse({'id': 'm1'}, '/api/prodottoassistenza/prod-1/matricole'),
      );

      final id = await client.addMatricola('prod-1', numero: 'SN-001', note: 'Unità esterna');

      expect(id, 'm1');
      final captured = verify(
        () => mockDio.post<Map<String, dynamic>>(
          '/api/prodottoassistenza/prod-1/matricole',
          data: captureAny(named: 'data'),
        ),
      ).captured.single as Map;
      expect(captured['numero'], 'SN-001');
      expect(captured['note'], 'Unità esterna');
    });

    test('addMatricola omits note when not given', () async {
      when(
        () => mockDio.post<Map<String, dynamic>>(
          '/api/prodottoassistenza/prod-1/matricole',
          data: any(named: 'data'),
        ),
      ).thenAnswer(
        (_) async =>
            _okResponse({'id': 'm1'}, '/api/prodottoassistenza/prod-1/matricole'),
      );

      await client.addMatricola('prod-1', numero: 'SN-001');

      final captured = verify(
        () => mockDio.post<Map<String, dynamic>>(
          '/api/prodottoassistenza/prod-1/matricole',
          data: captureAny(named: 'data'),
        ),
      ).captured.single as Map;
      expect(captured.containsKey('note'), isFalse);
    });

    test('deleteMatricola DELETEs the matricola sub-resource', () async {
      when(
        () => mockDio.delete<dynamic>('/api/prodottoassistenza/prod-1/matricole/m1'),
      ).thenAnswer(
        (_) async => _okResponse(null, '/api/prodottoassistenza/prod-1/matricole/m1'),
      );

      await client.deleteMatricola('prod-1', 'm1');

      verify(() => mockDio.delete<dynamic>('/api/prodottoassistenza/prod-1/matricole/m1')).called(1);
    });
  });

  // Feature audit module #11, Gap A: numero/codice/tipo/externalId/autoRenewal/scadenzaGiorni/
  // condizioni were entirely uncollected on mobile, and frequencyUnit was sent as the ordinal int
  // (0/1/2) rather than the string ("Days"/"Months"/"Years") ContractFrequencyUnit's own
  // [JsonConverter(typeof(JsonStringEnumConverter))] actually reads/writes on the wire.
  group('Contract field parity (Gap A)', () {
    test('createContract sends the new fields under their wire names, frequencyUnit as a string', () async {
      when(
        () => mockDio.post<Map<String, dynamic>>('/api/contracts', data: any(named: 'data')),
      ).thenAnswer((_) async => _okResponse({'id': 'contr-1'}, '/api/contracts'));

      await client.createContract(
        name: 'Manutenzione annuale',
        customerId: 'cust-1',
        startDate: DateTime(2026, 1, 1),
        frequencyUnit: 'Years',
        numero: 'CTR-2026-001',
        autoRenewal: true,
        scadenzaGiorni: 30,
        condizioni: 'Pagamento a 30gg',
        tipo: 'Manutenzione',
        externalId: 'EXT-1',
        codice: 'C-001',
      );

      final captured = verify(
        () => mockDio.post<Map<String, dynamic>>('/api/contracts', data: captureAny(named: 'data')),
      ).captured.single as Map;
      expect(captured['frequencyUnit'], 'Years');
      expect(captured['frequencyUnit'], isA<String>());
      expect(captured['numero'], 'CTR-2026-001');
      expect(captured['autoRenewal'], true);
      expect(captured['scadenzaGiorni'], 30);
      expect(captured['condizioni'], 'Pagamento a 30gg');
      expect(captured['tipo'], 'Manutenzione');
      expect(captured['externalId'], 'EXT-1');
      expect(captured['codice'], 'C-001');
    });

    test('createContract defaults frequencyUnit to "Months" and autoRenewal to false', () async {
      when(
        () => mockDio.post<Map<String, dynamic>>('/api/contracts', data: any(named: 'data')),
      ).thenAnswer((_) async => _okResponse({'id': 'contr-1'}, '/api/contracts'));

      await client.createContract(
        name: 'Manutenzione annuale',
        customerId: 'cust-1',
        startDate: DateTime(2026, 1, 1),
      );

      final captured = verify(
        () => mockDio.post<Map<String, dynamic>>('/api/contracts', data: captureAny(named: 'data')),
      ).captured.single as Map;
      expect(captured['frequencyUnit'], 'Months');
      expect(captured['autoRenewal'], false);
      for (final key in ['numero', 'scadenzaGiorni', 'condizioni', 'tipo', 'externalId', 'codice']) {
        expect(captured.containsKey(key), isFalse, reason: '"$key" should be omitted');
      }
    });

    test('updateContract sends the new fields, "" clears numero/condizioni/externalId', () async {
      when(
        () => mockDio.put<dynamic>('/api/contracts/contr-1', data: any(named: 'data')),
      ).thenAnswer((_) async => _okResponse(null, '/api/contracts/contr-1'));

      await client.updateContract(
        'contr-1',
        frequencyUnit: 'Days',
        numero: '',
        autoRenewal: true,
        scadenzaGiorni: 15,
        condizioni: '',
        tipo: 'Garanzia',
        externalId: '',
        codice: null,
      );

      final captured = verify(
        () => mockDio.put<dynamic>('/api/contracts/contr-1', data: captureAny(named: 'data')),
      ).captured.single as Map;
      expect(captured['frequencyUnit'], 'Days');
      expect(captured['numero'], '');
      expect(captured['autoRenewal'], true);
      expect(captured['scadenzaGiorni'], 15);
      expect(captured['condizioni'], '');
      expect(captured['tipo'], 'Garanzia');
      expect(captured['externalId'], '');
      // codice is null here (leave untouched), never resent as "" — see the method's own doc
      // comment on the partial-unique-index trap.
      expect(captured.containsKey('codice'), isFalse);
    });

    test('updateContract omits untouched fields (null means "leave as is")', () async {
      when(
        () => mockDio.put<dynamic>('/api/contracts/contr-1', data: any(named: 'data')),
      ).thenAnswer((_) async => _okResponse(null, '/api/contracts/contr-1'));

      await client.updateContract('contr-1', name: 'Manutenzione 2026');

      final captured = verify(
        () => mockDio.put<dynamic>('/api/contracts/contr-1', data: captureAny(named: 'data')),
      ).captured.single as Map;
      for (final key in [
        'numero',
        'autoRenewal',
        'scadenzaGiorni',
        'condizioni',
        'tipo',
        'externalId',
        'codice',
        'frequencyUnit',
      ]) {
        expect(captured.containsKey(key), isFalse, reason: '"$key" should be omitted');
      }
    });
  });

  // Feature audit module #11, Gap B: DELETE /api/Contracts/{id} now returns a clean 409 when
  // blocked by linked records; humanErrorMessage already surfaces that message verbatim.
  group('deleteContract (Gap B)', () {
    test('DELETEs /api/contracts/{id}', () async {
      when(
        () => mockDio.delete<dynamic>('/api/contracts/contr-1'),
      ).thenAnswer((_) async => _okResponse(null, '/api/contracts/contr-1'));

      await client.deleteContract('contr-1');

      verify(() => mockDio.delete<dynamic>('/api/contracts/contr-1')).called(1);
    });
  });

  // Feature audit module #11, Gap C: genera-schedule had zero mobile call site at all.
  group('generaSchedule (Gap C)', () {
    test('posts userId and reads back created/message', () async {
      when(
        () => mockDio.post<Map<String, dynamic>>(
          '/api/contracts/contr-1/genera-schedule',
          data: any(named: 'data'),
        ),
      ).thenAnswer(
        (_) async => _okResponse({
          'created': 12,
          'message': '12 pianificazioni generate.',
        }, '/api/contracts/contr-1/genera-schedule'),
      );

      final result = await client.generaSchedule('contr-1', userId: 'user-1');

      expect(result.created, 12);
      expect(result.message, '12 pianificazioni generate.');
      final captured = verify(
        () => mockDio.post<Map<String, dynamic>>(
          '/api/contracts/contr-1/genera-schedule',
          data: captureAny(named: 'data'),
        ),
      ).captured.single as Map;
      expect(captured['userId'], 'user-1');
      expect(captured.containsKey('dateFrom'), isFalse);
      expect(captured.containsKey('dateTo'), isFalse);
    });
  });

  // Feature audit module #11, Gap D: a technician viewing a ticket tied to a contract has no
  // local Drift mirror to read it from — this fetches the single contract live.
  group('fetchContractById (Gap D)', () {
    test('GETs /api/contracts/{id}', () async {
      when(
        () => mockDio.get<Map<String, dynamic>>('/api/contracts/contr-1'),
      ).thenAnswer(
        (_) async => _okResponse({
          'id': 'contr-1',
          'name': 'Manutenzione annuale',
        }, '/api/contracts/contr-1'),
      );

      final result = await client.fetchContractById('contr-1');

      expect(result?['name'], 'Manutenzione annuale');
    });
  });

  // Field-parity gap: EditTicketScreen had no way to set dueDate/technicianNotes/agentId/tags —
  // web's ticket edit form has all 4, UpdateTicketRequest already accepts them.
  group('updateTicket field-parity fields', () {
    test('sends dueDate/technicianNotes/agentId/tags when provided', () async {
      when(
        () => mockDio.put<dynamic>('/api/tickets/tick-1', data: any(named: 'data')),
      ).thenAnswer((_) async => _okResponse(null, '/api/tickets/tick-1'));

      await client.updateTicket(
        'tick-1',
        dueDate: DateTime.utc(2026, 10, 1),
        technicianNotes: 'Verificare guarnizione',
        agentId: 'usr-agent-1',
        tags: const ['urgente', 'garanzia'],
      );

      final captured = verify(
        () => mockDio.put<dynamic>('/api/tickets/tick-1', data: captureAny(named: 'data')),
      ).captured;
      final body = captured.first as Map<String, dynamic>;
      expect(body['dueDate'], '2026-10-01T00:00:00.000Z');
      expect(body['technicianNotes'], 'Verificare guarnizione');
      expect(body['agentId'], 'usr-agent-1');
      expect(body['tags'], ['urgente', 'garanzia']);
    });
  });

  group('checkCustomerDuplicates', () {
    test('parses matches from the duplicate-check response', () async {
      when(
        () => mockDio.get<Map<String, dynamic>>(
          '/api/customers/duplicate-check',
          queryParameters: any(named: 'queryParameters'),
        ),
      ).thenAnswer(
        (_) async => _okResponse({
          'matches': [
            {
              'id': 'c1',
              'companyName': 'Rossi Srl',
              'taxId': '01234567890',
              'isActive': true,
              'reason': 'taxId',
            },
          ],
        }, '/api/customers/duplicate-check'),
      );

      final matches = await client.checkCustomerDuplicates(
        taxId: '01234567890',
        companyName: 'Rossi Srl',
      );

      expect(matches, hasLength(1));
      expect(matches.single.id, 'c1');
      expect(matches.single.companyName, 'Rossi Srl');
      expect(matches.single.reason, 'taxId');
    });

    test('returns empty when the response has no matches', () async {
      when(
        () => mockDio.get<Map<String, dynamic>>(
          '/api/customers/duplicate-check',
          queryParameters: any(named: 'queryParameters'),
        ),
      ).thenAnswer((_) async => _okResponse({}, '/api/customers/duplicate-check'));

      final matches = await client.checkCustomerDuplicates(taxId: '0123');

      expect(matches, isEmpty);
    });
  });
}
