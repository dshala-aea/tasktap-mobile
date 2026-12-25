// test/data/timbratura/cantiere_worklog_api_client_test.dart
//
// Unit tests for CantiereWorklogApiClient request mapping.
// Uses mocktail to mock Dio — no real network calls.

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:tasktap_mobile/data/timbratura/cantiere_worklog_api_client.dart';

class MockDio extends Mock implements Dio {}

// Helper: build a Dio Response for a given status code + data.
Response<T> _okResponse<T>(T data, String path) => Response<T>(
  data: data,
  statusCode: 200,
  requestOptions: RequestOptions(path: path),
);

void main() {
  late MockDio mockDio;
  late CantiereWorklogApiClient client;

  setUpAll(() {
    registerFallbackValue(RequestOptions(path: '/'));
  });

  setUp(() {
    mockDio = MockDio();
    client = CantiereWorklogApiClient(mockDio, currentUserId: () async => 'me');
  });

  group('startCantiere', () {
    test('POSTs to /api/cantiereworklog/start with correct body', () async {
      when(
        () => mockDio.post<dynamic>('/api/cantiereworklog/start', data: any(named: 'data')),
      ).thenAnswer((_) async => _okResponse(null, '/api/cantiereworklog/start'));

      await client.startCantiere(
        const StartCantiereRequest(
          cantiereId: 'cant-1',
          customerId: 'cust-1',
          ticketId: 'tick-1',
          arrivalLatitude: 45.47,
          arrivalLongitude: 9.19,
        ),
      );

      final captured = verify(
        () => mockDio.post<dynamic>('/api/cantiereworklog/start', data: captureAny(named: 'data')),
      ).captured;

      final body = captured.first as Map<String, dynamic>;
      expect(body['cantiereId'], 'cant-1');
      expect(body['customerId'], 'cust-1');
      expect(body['ticketId'], 'tick-1');
      expect(body['arrivalLatitude'], 45.47);
      expect(body['arrivalLongitude'], 9.19);
    });

    test('omits null optional fields from body', () async {
      when(
        () => mockDio.post<dynamic>('/api/cantiereworklog/start', data: any(named: 'data')),
      ).thenAnswer((_) async => _okResponse(null, '/api/cantiereworklog/start'));

      await client.startCantiere(
        const StartCantiereRequest(cantiereId: 'cant-1', customerId: 'cust-1'),
      );

      final captured = verify(
        () => mockDio.post<dynamic>('/api/cantiereworklog/start', data: captureAny(named: 'data')),
      ).captured;

      final body = captured.first as Map<String, dynamic>;
      expect(body.containsKey('ticketId'), isFalse);
      expect(body.containsKey('arrivalLatitude'), isFalse);
      expect(body.containsKey('arrivalLongitude'), isFalse);
    });

    test('returns the clock disagreement the server echoes', () async {
      when(
        () => mockDio.post<dynamic>('/api/cantiereworklog/start', data: any(named: 'data')),
      ).thenAnswer(
        (_) async => _okResponse(<String, dynamic>{
          'id': 'wl-1',
          'clockDisagreementSeconds': 720,
        }, '/api/cantiereworklog/start'),
      );

      final seconds = await client.startCantiere(
        const StartCantiereRequest(cantiereId: 'cant-1', customerId: 'cust-1'),
      );

      expect(seconds, 720);
    });

    test('returns null when the server judged the clocks close enough', () async {
      when(
        () => mockDio.post<dynamic>('/api/cantiereworklog/start', data: any(named: 'data')),
      ).thenAnswer(
        (_) async =>
            _okResponse(<String, dynamic>{'id': 'wl-1'}, '/api/cantiereworklog/start'),
      );

      final seconds = await client.startCantiere(
        const StartCantiereRequest(cantiereId: 'cant-1', customerId: 'cust-1'),
      );

      expect(seconds, isNull);
    });

    test('propagates DioException on server error', () async {
      when(
        () => mockDio.post<dynamic>('/api/cantiereworklog/start', data: any(named: 'data')),
      ).thenThrow(
        DioException(
          requestOptions: RequestOptions(path: '/api/cantiereworklog/start'),
          response: Response(
            statusCode: 400,
            data: 'already active',
            requestOptions: RequestOptions(path: '/api/cantiereworklog/start'),
          ),
          type: DioExceptionType.badResponse,
        ),
      );

      expect(
        () => client.startCantiere(const StartCantiereRequest(cantiereId: 'c', customerId: 'u')),
        throwsA(isA<DioException>()),
      );
    });
  });

  group('endCantiere', () {
    test('POSTs to /api/cantiereworklog/end with departure coords', () async {
      when(
        () => mockDio.post<dynamic>('/api/cantiereworklog/end', data: any(named: 'data')),
      ).thenAnswer((_) async => _okResponse(null, '/api/cantiereworklog/end'));

      await client.endCantiere(
        const EndCantiereRequest(
          workLogId: 'wl-1',
          departureLatitude: 45.47,
          departureLongitude: 9.19,
        ),
      );

      final captured = verify(
        () => mockDio.post<dynamic>('/api/cantiereworklog/end', data: captureAny(named: 'data')),
      ).captured;

      final body = captured.first as Map<String, dynamic>;
      // Without the name the server would close whatever is open.
      expect(body['workLogId'], 'wl-1');
      expect(body['departureLatitude'], 45.47);
      expect(body['departureLongitude'], 9.19);
    });

    test('sends empty map when no request provided', () async {
      when(
        () => mockDio.post<dynamic>('/api/cantiereworklog/end', data: any(named: 'data')),
      ).thenAnswer((_) async => _okResponse(null, '/api/cantiereworklog/end'));

      await client.endCantiere();

      final captured = verify(
        () => mockDio.post<dynamic>('/api/cantiereworklog/end', data: captureAny(named: 'data')),
      ).captured;

      expect(captured.first, isEmpty);
    });

    test('returns the clock disagreement the server echoes', () async {
      when(
        () => mockDio.post<dynamic>('/api/cantiereworklog/end', data: any(named: 'data')),
      ).thenAnswer(
        (_) async => _okResponse(<String, dynamic>{
          'message': 'Work ended successfully',
          'clockDisagreementSeconds': -1800,
        }, '/api/cantiereworklog/end'),
      );

      final result = await client.endCantiere();

      expect(result.clockDisagreementSeconds, -1800);
      expect(result.alreadyClosedAt, isNull);
    });

    test('says when the visit had already been closed, by its time of day', () {
      EndCantiereResult answer(Map<String, dynamic> json) => EndCantiereResult.fromJson(json);
      for (final end in [
        '2026-11-10T12:00:30Z',
        '2026-11-10T12:00:30',
        '2026-11-10T12:00:30.1234567+01:00',
        '12:00:30',
      ]) {
        expect(
          answer({'alreadyClosed': true, 'endTime': end}).alreadyClosedAt,
          const Duration(hours: 12, seconds: 30),
          reason: end,
        );
      }
      expect(answer({'endTime': '2026-11-10T12:00:30'}).alreadyClosedAt, isNull);
      expect(
        answer({'alreadyClosed': false, 'endTime': '2026-11-10T12:00:30'}).alreadyClosedAt,
        isNull,
      );
      expect(answer({'alreadyClosed': true}).alreadyClosedAt, isNull);
      expect(EndCantiereResult.fromJson(null).alreadyClosedAt, isNull);
    });
  });

  group('upsertSessions', () {
    test('sends clientId/cantiereId/customerId/startTime and omits null optional fields',
        () async {
      when(
        () => mockDio.post<Map<String, dynamic>>(
          '/api/cantiereworklog/mobile/sessions',
          data: any(named: 'data'),
        ),
      ).thenAnswer(
        (_) async =>
            _okResponse({'sessions': <dynamic>[]}, '/api/cantiereworklog/mobile/sessions'),
      );

      await client.upsertSessions([
        CantiereMobileSessionDto(
          clientId: 'client-1',
          cantiereId: 'cant-1',
          customerId: 'cust-1',
          startTime: DateTime.utc(2026, 8, 16, 7),
        ),
      ]);

      final captured = verify(
        () => mockDio.post<Map<String, dynamic>>(
          '/api/cantiereworklog/mobile/sessions',
          data: captureAny(named: 'data'),
        ),
      ).captured;

      final body = captured.first as Map<String, dynamic>;
      final sessions = body['sessions'] as List<dynamic>;
      expect(sessions, hasLength(1));
      final session = sessions.first as Map<String, dynamic>;
      expect(session['clientId'], 'client-1');
      expect(session['cantiereId'], 'cant-1');
      expect(session['customerId'], 'cust-1');
      expect(session.containsKey('ticketId'), isFalse);
      expect(session.containsKey('description'), isFalse);
      expect(session['endTime'], isNull);
    });

    test('parses the response into CantiereMobileSessionResult', () async {
      when(
        () => mockDio.post<Map<String, dynamic>>(
          '/api/cantiereworklog/mobile/sessions',
          data: any(named: 'data'),
        ),
      ).thenAnswer(
        (_) async => _okResponse({
          'sessions': [
            {
              'clientId': 'client-1',
              'cantiereWorkLogId': 'wl-1',
              'startTime': '2026-08-16T07:00:00Z',
              'endTime': '2026-08-16T16:00:00Z',
              'isActive': false,
            },
          ],
        }, '/api/cantiereworklog/mobile/sessions'),
      );

      final result = await client.upsertSessions([
        CantiereMobileSessionDto(
          clientId: 'client-1',
          cantiereId: 'cant-1',
          customerId: 'cust-1',
          startTime: DateTime.utc(2026, 8, 16, 7),
          endTime: DateTime.utc(2026, 8, 16, 16),
        ),
      ]);

      expect(result, hasLength(1));
      expect(result.first.clientId, 'client-1');
      expect(result.first.cantiereWorkLogId, 'wl-1');
      expect(result.first.isActive, isFalse);
      // Absent from the payload = no disagreement (ordinary drift, no device clock, older backend).
      expect(result.first.clockDisagreementSeconds, isNull);
    });

    test('parses the clock disagreement the server echoes', () async {
      when(
        () => mockDio.post<Map<String, dynamic>>(
          '/api/cantiereworklog/mobile/sessions',
          data: any(named: 'data'),
        ),
      ).thenAnswer(
        (_) async => _okResponse({
          'sessions': [
            {
              'clientId': 'client-1',
              'cantiereWorkLogId': 'wl-1',
              'startTime': '2026-08-16T07:00:00Z',
              'isActive': true,
              'clockDisagreementSeconds': -1800,
            },
          ],
        }, '/api/cantiereworklog/mobile/sessions'),
      );

      final result = await client.upsertSessions([
        CantiereMobileSessionDto(
          clientId: 'client-1',
          cantiereId: 'cant-1',
          customerId: 'cust-1',
          startTime: DateTime.utc(2026, 8, 16, 7),
        ),
      ]);

      // Negative = the phone was behind the server. The phone relays this; it never re-derives it.
      expect(result.first.clockDisagreementSeconds, -1800);
    });
  });

  group('getActive', () {
    Map<String, dynamic> log(String user, {String? endTime}) => {
      'id': 'log-$user',
      'userId': user,
      'cantiereId': 'cant-1',
      'customerId': 'cust-1',
      'workDate': '2026-06-23T00:00:00Z',
      'startTime': '08:00:00',
      'endTime': endTime,
    };

    void answer(List<Map<String, dynamic>> items) => when(
      () => mockDio.get<Map<String, dynamic>>(
        '/api/cantiereworklog',
        queryParameters: any(named: 'queryParameters'),
      ),
    ).thenAnswer((_) async => _okResponse({'items': items}, '/api/cantiereworklog'));

    test('asks nothing and throws while the user is not known', () async {
      answer([log('me')]);
      for (final id in [null, '']) {
        final unknown = CantiereWorklogApiClient(mockDio, currentUserId: () async => id);
        await expectLater(unknown.getActive(), throwsStateError);
      }
      verifyNever(
        () => mockDio.get<Map<String, dynamic>>(
          any(),
          queryParameters: any(named: 'queryParameters'),
        ),
      );
    });

    test('leaves out the logs of other people', () async {
      answer([log('colleague'), log('ME')]);
      expect((await client.getActive()).single.id, 'log-ME');
    });

    test('does not say "none open" when it was answered with other people', () async {
      answer([log('colleague'), log('me', endTime: '17:00:00')]);
      await expectLater(client.getActive(), throwsStateError);
    });

    test('returns only logs with null endTime', () async {
      final paginatedResponse = {
        'items': [
          {
            'id': 'log-1',
            'userId': 'me',
            'cantiereId': 'cant-1',
            'customerId': 'cust-1',
            'workDate': '2026-06-23T00:00:00Z',
            'startTime': '08:00:00',
            'endTime': null, // active
          },
          {
            'id': 'log-2',
            'userId': 'me',
            'cantiereId': 'cant-2',
            'customerId': 'cust-2',
            'workDate': '2026-06-22T00:00:00Z',
            'startTime': '09:00:00',
            'endTime': '17:00:00', // closed — should be excluded
          },
        ],
        'total': 2,
      };

      when(
        () => mockDio.get<Map<String, dynamic>>(
          '/api/cantiereworklog',
          queryParameters: any(named: 'queryParameters'),
        ),
      ).thenAnswer((_) async => _okResponse(paginatedResponse, '/api/cantiereworklog'));

      final result = await client.getActive();
      expect(result.length, 1);
      expect(result.first.id, 'log-1');
      expect(result.first.isActive, isTrue);
    });

    test('asks for the signed-in user only: an approver would get everybody', () async {
      when(
        () => mockDio.get<Map<String, dynamic>>(
          '/api/cantiereworklog',
          queryParameters: any(named: 'queryParameters'),
        ),
      ).thenAnswer((_) async => _okResponse({'items': [], 'total': 0}, '/api/cantiereworklog'));

      await CantiereWorklogApiClient(mockDio, currentUserId: () async => 'me').getActive();

      final sent = verify(
        () => mockDio.get<Map<String, dynamic>>(
          '/api/cantiereworklog',
          queryParameters: captureAny(named: 'queryParameters'),
        ),
      ).captured.single as Map<String, dynamic>;
      expect(sent['userId'], 'me');
    });

    test('returns empty list when backend returns empty items', () async {
      when(
        () => mockDio.get<Map<String, dynamic>>(
          '/api/cantiereworklog',
          queryParameters: any(named: 'queryParameters'),
        ),
      ).thenAnswer((_) async => _okResponse({'items': [], 'total': 0}, '/api/cantiereworklog'));

      final result = await client.getActive();
      expect(result, isEmpty);
    });

    test('returns empty list on null response body', () async {
      when(
        () => mockDio.get<Map<String, dynamic>>(
          '/api/cantiereworklog',
          queryParameters: any(named: 'queryParameters'),
        ),
      ).thenAnswer(
        (_) async => Response<Map<String, dynamic>>(
          data: null,
          statusCode: 200,
          requestOptions: RequestOptions(path: '/api/cantiereworklog'),
        ),
      );

      final result = await client.getActive();
      expect(result, isEmpty);
    });
  });

  /// The server adds a Rome time of day to the visit's date. That date has a "Z" when it was read
  /// from the database and nothing when the row is new; never an offset.
  test('the end in a batch answer keeps its time of day, with or without a Z', () {
    for (final end in ['2026-11-10T16:30:00Z', '2026-11-10T16:30:00']) {
      final result = CantiereMobileSessionResult.fromJson({
        'clientId': 'v',
        'cantiereWorkLogId': 'w',
        'startTime': '2026-11-10T08:00:00Z',
        'endTime': end,
        'isActive': false,
      });
      expect((result.endTime!.hour, result.endTime!.minute), (16, 30));
    }
  });

  test('texts are cut to what the server can store, in every request', () {
    final long = 'x' * 3000;
    final start = StartCantiereRequest(
      cantiereId: 'c',
      customerId: 'u',
      description: long,
      workOrderNumber: long,
      equipmentUsed: long,
      weatherConditions: long,
    ).toJson();
    final end = EndCantiereRequest(description: long, safetyNotes: long).toJson();
    final batch = CantiereMobileSessionDto(
      clientId: 'v',
      cantiereId: 'c',
      customerId: 'u',
      startTime: DateTime.utc(2026),
      description: long,
      safetyNotes: long,
      workOrderNumber: long,
      equipmentUsed: long,
      weatherConditions: long,
    ).toJson();
    const limits = {
      'description': 2000,
      'safetyNotes': 1000,
      'equipmentUsed': 500,
      'workOrderNumber': 100,
      'weatherConditions': 100,
    };
    for (final json in [start, end, batch]) {
      for (final MapEntry(:key, :value) in limits.entries) {
        if (json[key] case final String text) expect(text, hasLength(value), reason: key);
      }
    }
    expect(batch.keys, containsAll(limits.keys));
    // Never half an emoji, which would not be valid text at all.
    expect(CantiereTextMax.clip('ab\u{1F600}', 3), 'ab');
  });
}
