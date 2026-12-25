import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tasktap_mobile/data/ai/ai_api_client.dart';
import 'package:tasktap_mobile/data/badge/badge_models.dart';
import 'package:tasktap_mobile/data/badge/badge_api_client.dart';
import 'package:tasktap_mobile/data/clienti/customer_contact_api_client.dart';
import 'package:tasktap_mobile/data/ferie/absence_request_api_client.dart';
import 'package:tasktap_mobile/data/notifications/notification_api_client.dart';
import 'package:tasktap_mobile/data/settings/notification_preferences_api_client.dart';
import 'package:tasktap_mobile/data/settings/notification_settings_api_client.dart';
import 'package:tasktap_mobile/data/smart_working/smart_working_request_api_client.dart';
import 'package:tasktap_mobile/data/trasferta/trasferta_request_api_client.dart';
import 'package:tasktap_mobile/data/timbratura/cantiere_worklog_api_client.dart';
import 'package:tasktap_mobile/data/timbratura/ticket_timer_api_client.dart';
import 'package:tasktap_mobile/data/timbratura/worklog_api_client.dart';
import 'package:tasktap_mobile/data/magazzino/magazzino_api_client.dart';
import 'package:tasktap_mobile/features/admin/admin_api_client.dart';
import 'package:tasktap_mobile/features/ticket/ticket_api_client.dart';
import 'package:tasktap_mobile/features/ticket/ticket_detail_api_client.dart';
import 'package:tasktap_mobile/features/ticket/ticket_workflow_api_client.dart';

// ══════════════════════════════════════════════════════════════════════════════
// Request bodies, against the server's own schema
//
// `openapi_contract_test.dart` already guards one payload — `SubmitReportRequest`
// — because that is where the `controlId` / `ticketControlId` break happened. It
// checks a hand-built literal. Thirty-five other write routes had nothing.
//
// This file takes the other approach and drives the **real client methods**
// through a Dio whose adapter records the request and refuses it, so what gets
// checked is what would actually go on the wire, including every key the method
// adds on its way past. A body assembled inline inside an api client cannot
// drift from its test, because there is no second copy of it here.
//
// Three surfaces, all of which have produced a live bug in this app:
//
//   1. **Body keys.** An unknown key is a real break: the server binds its own
//      missing non-nullable field to a default — `Guid.Empty` for an id, which
//      belongs to nothing and fails ownership checks — and answers 200 or 400
//      with nothing naming the field.
//   2. **Query parameter names.** Unchecked until now.
//   3. **`sort` grammar.** The backend reads a leading minus (`-createdAt`), not
//      SQL (`createdAt desc`). Sent the SQL spelling, it misses the allowlist and
//      raises `invalid_sort`, and a technician clocked into a cantiere never saw
//      their running clock. That was guarded on the one client it broke; here it
//      is guarded on every route the app sorts.
//
// And a fourth thing, which is what keeps this file honest: `every write route
// is either covered here or listed as unguarded`. A new POST added to any api
// client fails that test until someone writes a case or states a reason.
//
// **Refreshing:** `cp ../docs/api/openapi.snapshot.json test/contract/openapi.snapshot.json`.
// ══════════════════════════════════════════════════════════════════════════════

/// A GUID-shaped sentinel, so path normalisation can tell an id segment from a
/// route segment without knowing the route.
String _id(int n) => '00000000-0000-0000-0000-${n.toString().padLeft(12, '0')}';

/// Records the request and refuses it.
///
/// Refusing rather than answering is deliberate: thirty methods parse thirty
/// different response shapes, and a canned body that satisfies all of them does
/// not exist. The request has already been captured by the time the failure
/// propagates, which is the only part this file is about.
class _CapturingAdapter implements HttpClientAdapter {
  RequestOptions? last;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    last = options;
    throw const _RequestCaptured();
  }

  @override
  void close({bool force = false}) {}
}

class _RequestCaptured implements Exception {
  const _RequestCaptured();
}

/// What one call put on the wire.
class Sent {
  const Sent({
    required this.method,
    required this.path,
    required this.body,
    required this.query,
  });

  final String method;
  final String path;
  final Map<String, dynamic>? body;
  final Map<String, dynamic> query;
}

void main() {
  late Map<String, dynamic> paths;
  late Map<String, dynamic> schemas;
  late Dio dio;
  late _CapturingAdapter adapter;

  setUpAll(() {
    final file = File('test/contract/openapi.snapshot.json');
    expect(
      file.existsSync(),
      isTrue,
      reason: 'run from the mobile/ root; see the refresh command in this file’s header',
    );
    final doc = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
    paths = doc['paths'] as Map<String, dynamic>;
    schemas = (doc['components'] as Map<String, dynamic>)['schemas'] as Map<String, dynamic>;
  });

  setUp(() {
    adapter = _CapturingAdapter();
    dio = Dio(BaseOptions(baseUrl: 'https://contract.test'))..httpClientAdapter = adapter;
  });

  /// Runs [call] and returns what it tried to send.
  ///
  /// Every call is expected to throw — the adapter refuses it — so the throw is
  /// swallowed rather than asserted on. What must not happen is *no request at
  /// all*: a method that returns early leaves `last` null, and a silently
  /// uncovered route is exactly what this file exists to prevent.
  ///
  /// [expect] is an optional extra assertion over the captured body, for a case whose whole point
  /// is a key that must **not** be sent: the subset check below can only flag keys a schema
  /// declares, so a key that was removed from the client is invisible to it.
  ///
  /// (`fail` stands in for the top-level `expect` on the missing-request guard: naming the
  /// parameter `expect` would otherwise shadow it inside this function.)
  Future<Sent> capture(
    Future<void> Function() call, {
    void Function(Map<String, dynamic> body)? expect,
  }) async {
    try {
      await call();
    } catch (_) {
      // Expected: the adapter never answers.
    }
    final options = adapter.last;
    if (options == null) {
      fail('the method returned without issuing a request');
    }
    final body = options.data is Map<String, dynamic>
        ? options.data as Map<String, dynamic>
        : null;
    // A supplied `expect` must actually run. `expect != null && body != null` would silently pass
    // when a guard was pinned on a method that sends no JSON body — green without asserting.
    if (expect != null) {
      if (body == null) {
        fail(
          'an expect callback was supplied but the request carried no JSON body, so the guard '
          'never ran',
        );
      }
      expect(body);
    }
    return Sent(
      method: options.method.toUpperCase(),
      path: options.path,
      body: body,
      query: options.queryParameters,
    );
  }

  // ── Snapshot lookup ─────────────────────────────────────────────────────────

  /// A path reduced to what identifies the *route*: lower case, and every id
  /// segment collapsed to `{}`.
  ///
  /// The app spells controller names in lower case (`/api/cantiereworklog/start`)
  /// where the snapshot spells them as declared (`/api/CantiereWorkLog/start`).
  /// ASP.NET routing is case-insensitive so both reach the same action, and a
  /// matcher that was not would report thirty false breaks.
  String normalise(String path) {
    final segments = path.split('/').map((segment) {
      if (segment.startsWith('{') && segment.endsWith('}')) return '{}';
      if (RegExp(r'^[0-9a-fA-F-]{36}$').hasMatch(segment)) return '{}';
      if (RegExp(r'^\d+$').hasMatch(segment)) return '{}';
      return segment.toLowerCase();
    });
    return segments.join('/');
  }

  Map<String, dynamic> operationFor(Sent sent) {
    final wanted = normalise(sent.path);
    for (final entry in paths.entries) {
      if (normalise(entry.key) != wanted) continue;
      final ops = entry.value as Map<String, dynamic>;
      final op = ops[sent.method.toLowerCase()];
      if (op is Map<String, dynamic>) return op;
    }
    fail(
      'the app calls ${sent.method} ${sent.path} and the snapshot has no such route. '
      'Either it was renamed on the server, or the snapshot is stale.',
    );
  }

  /// The property names of the request body schema, or null when the route
  /// declares no JSON body or an inline one we cannot resolve.
  Set<String>? bodyPropertiesFor(Map<String, dynamic> op) {
    final content = (op['requestBody'] as Map<String, dynamic>?)?['content'];
    if (content is! Map<String, dynamic>) return null;
    final schema = (content['application/json'] as Map<String, dynamic>?)?['schema'];
    if (schema is! Map<String, dynamic>) return null;

    final ref = schema[r'$ref'];
    final resolved = ref is String
        ? schemas[ref.split('/').last] as Map<String, dynamic>?
        : schema;
    final properties = resolved?['properties'];
    return properties is Map<String, dynamic> ? properties.keys.toSet() : null;
  }

  Set<String> queryParametersFor(Map<String, dynamic> op) {
    final declared = op['parameters'];
    if (declared is! List) return const {};
    return {
      for (final p in declared)
        if (p is Map<String, dynamic> && p['in'] == 'query' && p['name'] is String)
          (p['name'] as String).toLowerCase(),
    };
  }

  // ── The assertion every case runs ───────────────────────────────────────────

  void expectMatchesContract(Sent sent) {
    final op = operationFor(sent);

    final known = bodyPropertiesFor(op);
    final body = sent.body;
    if (known != null && body != null) {
      final unknown = body.keys.where((k) => !known.contains(k)).toList()..sort();
      expect(
        unknown,
        isEmpty,
        reason:
            '${sent.method} ${sent.path} sends $unknown, which the server\'s schema does not '
            'declare. The server ignores them and binds its own fields to defaults — a '
            'non-nullable Guid becomes Guid.Empty, which belongs to nothing. '
            'Known: ${(known.toList()..sort()).join(', ')}',
      );
    }

    final declaredQuery = queryParametersFor(op);
    final undeclared = sent.query.keys
        .where((k) => !declaredQuery.contains(k.toLowerCase()))
        .toList()
      ..sort();
    expect(
      undeclared,
      isEmpty,
      reason:
          '${sent.method} ${sent.path} sends query parameters $undeclared that the route does not '
          'declare. Declared: ${(declaredQuery.toList()..sort()).join(', ')}',
    );

    // The sort grammar, on every route rather than the one that broke. The
    // backend reads a leading minus and treats anything else as a column name,
    // so `createdAt desc` misses the allowlist and raises invalid_sort.
    final sort = sent.query['sort'];
    if (sort is String) {
      expect(
        sort.contains(' '),
        isFalse,
        reason:
            '${sent.path} sorts by "$sort". The backend grammar is a leading minus for descending '
            '(-createdAt), not SQL. A value with a space is read as a column name, misses the '
            'allowlist, and the whole request fails.',
      );
    }
  }

  /// Every write route this file drives. Kept as a set so the coverage test at
  /// the bottom can compare it against what the api clients actually call.
  final covered = <String>{};

  /// The routes where a body schema was actually resolved and compared.
  ///
  /// Tracked because the most likely way this whole file rots is silently: if
  /// path normalisation stops matching, or the snapshot stops carrying `$ref`
  /// schemas, every check turns into a no-op and thirty-nine green tests prove
  /// nothing. This codebase has already shipped one test that asserted a Dart
  /// class against itself; the same shape of mistake at file scale would be
  /// worse, because it looks like coverage.
  final compared = <String>{};

  void contractTest(String description, Future<Sent> Function() run) {
    test(description, () async {
      final sent = await run();
      final key = '${sent.method} ${normalise(sent.path)}';
      covered.add(key);
      if (sent.body != null && bodyPropertiesFor(operationFor(sent)) != null) {
        compared.add(key);
      }
      expectMatchesContract(sent);
    });
  }

  // ── The technician's own write paths ────────────────────────────────────────
  //
  // These come first because they are the ones that lose work when they break:
  // a rejected timbratura is a day of pay, a rejected ticket is a job nobody
  // knows about.

  group('timbratura', () {
    contractTest('the mobile session upsert matches the server', () {
      final client = WorklogApiClient(dio);
      return capture(
        () => client.upsertSessions([
          MobileSessionDto(
            clientId: _id(1),
            startTime: DateTime.utc(2026, 8, 16, 7),
            endTime: DateTime.utc(2026, 8, 16, 16),
            latitude: 45.4642,
            longitude: 9.19,
          ),
        ]),
      );
    });

    contractTest('cantiere clock-in matches the server', () {
      final client = CantiereWorklogApiClient(dio);
      return capture(
        () => client.startCantiere(
          StartCantiereRequest(
            cantiereId: _id(2),
            customerId: _id(3),
            ticketId: _id(4),
            description: 'sostituzione pompa',
            workOrderNumber: 'WO-1',
            equipmentUsed: 'chiave dinamometrica',
            teamSize: 2,
            latitude: 45.4,
            longitude: 9.1,
            arrivalLatitude: 45.4,
            arrivalLongitude: 9.1,
            weatherConditions: 'sereno',
            clientId: _id(14),
            deviceUtc: DateTime.utc(2026, 8, 16, 7),
          ),
        ),
      );
    });

    contractTest('cantiere clock-out matches the server', () {
      final client = CantiereWorklogApiClient(dio);
      return capture(
        () => client.endCantiere(
          // `workLogId` is sent too, but the snapshot predates it: add it here at the next resync.
          EndCantiereRequest(
            clientId: _id(14),
            description: 'lavoro concluso',
            departureLatitude: 45.4,
            departureLongitude: 9.1,
            safetyNotes: 'nessuna anomalia',
          ),
        ),
      );
    });

    contractTest('the cantiere mobile session upsert matches the server', () {
      final client = CantiereWorklogApiClient(dio);
      return capture(
        () => client.upsertSessions([
          CantiereMobileSessionDto(
            clientId: _id(14),
            cantiereId: _id(15),
            customerId: _id(16),
            ticketId: _id(17),
            description: 'lavoro in corso',
            startTime: DateTime.utc(2026, 8, 16, 7),
            endTime: DateTime.utc(2026, 8, 16, 16),
            latitude: 45.4642,
            longitude: 9.19,
            // The clock-out screen's own fields. Each must be a key the server declares, or an
            // offline clock-out drops what was typed on leaving site.
            departureLatitude: 45.4660,
            departureLongitude: 9.1880,
            safetyNotes: 'nessuna anomalia',
            // The clock-in screen's own fields. Same rule: a key the server does not declare
            // would be rejected, and an offline clock-in would silently lose them.
            workOrderNumber: 'OL-2026-118',
            equipmentUsed: 'piattaforma aerea',
            teamSize: 3,
            weatherConditions: 'pioggia leggera',
          ),
        ]),
      );
    });

    contractTest('a kiosk QR scan clock-in/out matches the server', () {
      final client = WorklogApiClient(dio);
      return capture(() => client.kioskScan(token: 'tok-abc123', userId: _id(18)));
    });
  });

  group('ferie', () {
    contractTest('an absence request matches the server', () {
      final client = AbsenceRequestApiClient(dio);
      return capture(
        () => client.create(
          type: 0,
          startDate: DateTime.utc(2026, 8, 17),
          endDate: DateTime.utc(2026, 8, 21),
          reason: 'ferie estive',
        ),
      );
    });

    contractTest('cancelling an absence request matches the server', () {
      final client = AbsenceRequestApiClient(dio);
      return capture(() => client.cancel(_id(19)));
    });

    contractTest('approving an absence request matches the server', () {
      final client = AbsenceRequestApiClient(dio);
      return capture(() => client.approve(_id(30)));
    });

    contractTest('rejecting an absence request matches the server', () {
      final client = AbsenceRequestApiClient(dio);
      return capture(() => client.reject(_id(31), reason: 'Copertura insufficiente'));
    });
  });

  group('trasferta', () {
    contractTest('a trasferta request matches the server', () {
      final client = TrasfertaRequestApiClient(dio);
      return capture(
        () => client.create(
          date: DateTime(2026, 11, 3),
          startHour: 7,
          startMinute: 30,
          hours: 1.5,
          reason: 'cantiere',
        ),
      );
    });

    contractTest('the list carries the caller’s own id as a declared query parameter', () {
      final client = TrasfertaRequestApiClient(dio);
      return capture(() => client.fetchMine(userId: _id(20)));
    });

    contractTest('cancelling a trasferta matches the server', () {
      final client = TrasfertaRequestApiClient(dio);
      return capture(() => client.cancel(_id(20)));
    });
  });

  group('smart working', () {
    contractTest('a smart-working request matches the server', () {
      final client = SmartWorkingRequestApiClient(dio);
      return capture(
        () => client.create(
          startDate: DateTime.utc(2026, 9, 14),
          endDate: DateTime.utc(2026, 9, 18),
          reason: 'lavoro da casa',
        ),
      );
    });

    /// `userId` omitted means "self" only for a non-Approve caller — for an approve-holder it
    /// means the whole tenant. The screen titled "le mie richieste" sends its own id, and that
    /// only works if the route still declares the parameter under that name.
    contractTest('the list carries the caller’s own id as a declared query parameter', () {
      final client = SmartWorkingRequestApiClient(dio);
      return capture(() => client.fetchMine(userId: _id(20)));
    });

    contractTest('cancelling a smart-working request matches the server', () {
      final client = SmartWorkingRequestApiClient(dio);
      return capture(() => client.cancel(_id(20)));
    });

    contractTest('approving a smart-working request matches the server', () {
      final client = SmartWorkingRequestApiClient(dio);
      return capture(() => client.approve(_id(32)));
    });

    contractTest('rejecting a smart-working request matches the server', () {
      final client = SmartWorkingRequestApiClient(dio);
      return capture(() => client.reject(_id(33), reason: 'Servizio scoperto'));
    });

    /// The subset check above can only flag keys the schema does not declare, so a key the client
    /// stopped sending is invisible to it. Stated here because `requestedByUserId` is the one key
    /// of this schema the client must *never* send: null means "myself", and the server
    /// deliberately does not trust a client-supplied self-id.
    test('the create body is exactly the window and an optional reason, never a self-id', () async {
      final client = SmartWorkingRequestApiClient(dio);
      final sent = await capture(
        () => client.create(
          startDate: DateTime.utc(2026, 9, 14),
          endDate: DateTime.utc(2026, 9, 18),
          reason: 'lavoro da casa',
        ),
      );

      final schema = schemas['CreateSmartWorkingRequestBody'] as Map<String, dynamic>;
      final declared = (schema['properties'] as Map<String, dynamic>).keys.toSet();

      expect(sent.body!.keys.toSet(), {'startDate', 'endDate', 'reason'});
      expect(sent.body!.keys.toSet().difference(declared), isEmpty);
      expect(sent.body!.containsKey('requestedByUserId'), isFalse);
      expect(sent.body!['startDate'], '2026-09-14');
      expect(sent.body!['endDate'], '2026-09-18');
    });
  });

  group('ticket', () {
    contractTest('ticket creation matches the server', () {
      final client = TicketApiClient(dio);
      return capture(
        () => client.createTicket(
          title: 'Perdita in centrale termica',
          description: 'segnalata dal cliente',
          customerId: _id(5),
          locationId: _id(6),
          assignedUserId: _id(7),
          statusId: 1,
          typeId: 1,
          clientId: _id(8),
        ),
      );
    });

    contractTest('replacing the ticket materiali (fabbisogno) matches the server', () {
      final client = TicketDetailApiClient(dio);
      return capture(
        () => client.setMateriali(_id(62), [
          TicketMaterialeWriteRow(
            materialeId: _id(63),
            quantity: 1,
            magazzinoId: _id(64),
          ),
        ]),
      );
    });

    contractTest('a status change matches the server', () {
      final client = TicketWorkflowApiClient(dio);
      return capture(() => client.updateStatus(ticketId: _id(9), statusId: 2));
    });

    contractTest('self-assign matches the server', () {
      final client = TicketWorkflowApiClient(dio);
      return capture(() => client.selfAssign(_id(10)));
    });

    contractTest('starting the ticket timer matches the server', () {
      final client = TicketWorkflowApiClient(dio);
      return capture(() => client.startTimer(_id(11)));
    });

    contractTest('stopping the ticket timer matches the server', () {
      final client = TicketWorkflowApiClient(dio);
      return capture(() => client.stopTimer(_id(12)));
    });

    contractTest('the offline ticket timer session upsert matches the server', () {
      final client = TicketTimerApiClient(dio);
      return capture(
        () => client.upsertSessions([
          TicketMobileSessionDto(
            clientId: _id(70),
            ticketId: _id(71),
            startTime: DateTime.utc(2026, 8, 16, 7),
            endTime: DateTime.utc(2026, 8, 16, 16),
            description: 'sostituzione pompa',
          ),
        ]),
      );
    });

    contractTest('a manually entered worklog matches the server', () {
      final client = TicketWorkflowApiClient(dio);
      return capture(
        () => client.addManual(
          ticketId: _id(13),
          workDate: DateTime.utc(2026, 8, 16),
          start: const Duration(hours: 8),
          end: const Duration(hours: 12),
          description: 'intervento',
        ),
      );
    });
  });

  group('notifications and settings', () {
    contractTest('the notification settings update matches the server', () {
      final client = NotificationSettingsApiClient(dio);
      return capture(
        () => client.update(
          enablePush: true,
          ticketNotifications: true,
          documentNotifications: false,
        ),
      );
    });

    // Fails until the snapshot is re-synced from a backend that carries
    // `PUT /api/notifications/preferences` (tasktap-api#102, not merged at the time of writing).
    // That is the gate doing its job — see the PR description — not a reason to exempt the route.
    contractTest('the per-type notification preferences update matches the server', () {
      final client = NotificationPreferencesApiClient(dio);
      return capture(() => client.update({25: false}));
    });

    contractTest('marking one notification read matches the server', () {
      final client = NotificationApiClient(dio);
      return capture(() => client.markAsRead(_id(14)));
    });

    contractTest('marking everything read matches the server', () {
      final client = NotificationApiClient(dio);
      return capture(() => client.markAllAsRead());
    });
  });

  group('ai', () {
    contractTest('the draft request matches the server', () {
      final client = AiApiClient(dio);
      return capture(
        () => client.generateDraft(
          scheduleId: _id(15),
          ticketId: _id(16),
          voiceTranscript: 'sostituita la pompa di circolazione',
        ),
      );
    });

    contractTest('starting a copilot conversation matches the server', () {
      final client = AiApiClient(dio);
      return capture(() => client.startConversation(ticketId: _id(56)));
    });

    contractTest('a copilot conversation turn matches the server', () {
      final client = AiApiClient(dio);
      return capture(
        () => client.sendTurn(_id(57), 'ho sostituito la valvola di zona'),
      );
    });
  });

  // ── Office writes ───────────────────────────────────────────────────────────
  //
  // Lower stakes for a technician but the same failure mode, and these are the
  // bodies with the most fields — which is where a rename hides best.

  group('admin CRUD', () {
    contractTest('customer creation matches the server', () {
      final client = AdminApiClient(dio);
      return capture(
        () => client.createCustomer(
          companyName: 'Rossi Impianti Srl',
          taxId: 'IT01234567890',
          address: 'Via Roma 1',
          city: 'Milano',
          postalCode: '20100',
          country: 'IT',
          phone: '021234567',
          email: 'info@rossi.it',
          contactPerson: 'Mario Rossi',
        ),
      );
    });

    contractTest('customer update matches the server', () {
      final client = AdminApiClient(dio);
      return capture(() => client.updateCustomer(_id(17), companyName: 'Rossi Impianti Srl'));
    });

    contractTest('location creation matches the server', () {
      final client = AdminApiClient(dio);
      return capture(
        () => client.createLocation(
          customerId: _id(18),
          name: 'Sede centrale',
          address: 'Via Roma 1',
          city: 'Milano',
          postalCode: '20100',
          country: 'IT',
          latitude: 45.4642,
          longitude: 9.19,
        ),
      );
    });

    contractTest('location update matches the server', () {
      final client = AdminApiClient(dio);
      return capture(() => client.updateLocation(_id(19), name: 'Sede centrale'));
    });

    // CustomerContactApiClient is a separate, dedicated client (not AdminApiClient) — same
    // "labeled contacts" concept as cantiere contacts below, but on a customer instead.
    contractTest('adding a customer contact matches the server', () {
      final client = CustomerContactApiClient(dio);
      return capture(
        () => client.create(
          _id(54),
          name: 'Mario Rossi',
          role: 'Titolare',
          phone: '333123456',
          email: 'mario.rossi@example.com',
          notes: 'presente solo al mattino',
        ),
      );
    });

    contractTest('updating a customer contact matches the server', () {
      final client = CustomerContactApiClient(dio);
      return capture(
        () => client.update(_id(54), _id(55), name: 'Mario Rossi', role: 'Titolare'),
      );
    });

    contractTest('cantiere creation matches the server', () {
      final client = AdminApiClient(dio);
      return capture(
        () => client.createCantiere(
          name: 'Cantiere Centro',
          address: 'Via Verdi 2',
          city: 'Milano',
          postalCode: '20100',
          notes: 'accesso da retro',
          startDate: DateTime.utc(2026, 8, 1),
          endDate: DateTime.utc(2026, 12, 1),
          customerId: _id(20),
          // Gap 5: CommessaId landed on CreateCantiereRequest in af9039c.
          commessaId: _id(52),
        ),
      );
    });

    contractTest('cantiere update matches the server', () {
      final client = AdminApiClient(dio);
      return capture(
        // Gap 5: CommessaId landed on UpdateCantiereRequest in af9039c.
        () => client.updateCantiere(_id(21), name: 'Cantiere Centro', commessaId: _id(53)),
      );
    });

    // Cantieri module #8, Gap 1: contacts CRUD had no mobile call site at all.
    contractTest('adding a cantiere contact matches the server', () {
      final client = AdminApiClient(dio);
      return capture(
        () => client.addCantiereContact(
          _id(48),
          name: 'Mario Rossi',
          role: 'Titolare',
          phone: '333123456',
          email: 'mario.rossi@example.com',
          notes: 'presente solo al mattino',
        ),
      );
    });

    contractTest('updating a cantiere contact matches the server', () {
      final client = AdminApiClient(dio);
      return capture(
        () => client.updateCantiereContact(_id(48), _id(49), name: 'Mario Rossi', role: 'Titolare'),
      );
    });

    // Cantieri module #8, Gap 2: crew/assignment CRUD had no mobile call site at all.
    contractTest('adding a cantiere assignment matches the server', () {
      final client = AdminApiClient(dio);
      return capture(
        () => client.addCantiereAssignment(
          _id(50),
          userId: _id(51),
          role: 'Elettricista',
          startDate: DateTime.utc(2026, 8, 1),
        ),
      );
    });

    contractTest('schedule creation matches the server', () {
      final client = AdminApiClient(dio);
      return capture(
        () => client.createSchedule(
          activityDate: DateTime.utc(2026, 8, 20),
          timeStartMinutes: 480,
          timeEndMinutes: 720,
          technicianIds: [_id(22), _id(23)],
          leadUserId: _id(23),
          statusId: 1,
          locationId: _id(23),
        ),
      );
    });

    contractTest('schedule update matches the server', () {
      final client = AdminApiClient(dio);
      return capture(() => client.updateSchedule(_id(24), statusId: 2));
    });

    // The clearing case, and the reason the sentinel GUID is gone: a list can say "empty" directly,
    // where a scalar could only say it by sending an id that belongs to nothing.
    contractTest('schedule update with assignment fields matches the server', () {
      final client = AdminApiClient(dio);
      return capture(
        () => client.updateSchedule(
          _id(24),
          technicianIds: const [],
          squadraId: _id(43),
          force: true,
        ),
      );
    });

    contractTest('schedule conflict check matches the server', () {
      final client = AdminApiClient(dio);
      return capture(
        () => client.checkScheduleConflicts(
          activityDate: DateTime.utc(2026, 8, 20),
          timeStartMinutes: 480,
          timeEndMinutes: 720,
          technicianIds: [_id(41)],
          excludeScheduleId: _id(42),
        ),
      );
    });

    // The subset check cannot see a *removed* key — it only flags keys the schema does not declare,
    // so a client that kept sending `userId` would pass every case above. And the snapshot still
    // declares the legacy `staffIds`, so the subset check cannot catch its reintroduction at all.
    // This is the guard against those silent failures: ADR-0022 retired the scalar assignee fields,
    // and none of the three schedule writes may send them again.
    void expectNoRetiredAssigneeScalars(Map<String, dynamic> body) {
      expect(body.containsKey('userId'), isFalse, reason: 'userId was retired by ADR-0022');
      expect(body.containsKey('teamLeadId'), isFalse, reason: 'ADR-0022 retired teamLeadId');
      expect(body.containsKey('staffIds'), isFalse, reason: 'ADR-0022 retired staffIds');
    }

    contractTest('no schedule create sends the retired scalar assignee fields', () {
      final client = AdminApiClient(dio);
      return capture(
        () => client.createSchedule(
          activityDate: DateTime.utc(2026, 8, 20),
          timeStartMinutes: 480,
          timeEndMinutes: 720,
          technicianIds: [_id(44)],
          statusId: 1,
          locationId: _id(23),
        ),
        expect: expectNoRetiredAssigneeScalars,
      );
    });

    contractTest('no schedule update sends the retired scalar assignee fields', () {
      final client = AdminApiClient(dio);
      return capture(
        () => client.updateSchedule(_id(24), technicianIds: [_id(44)], leadUserId: _id(44)),
        expect: expectNoRetiredAssigneeScalars,
      );
    });

    contractTest('no schedule conflict check sends the retired scalar assignee fields', () {
      final client = AdminApiClient(dio);
      return capture(
        () => client.checkScheduleConflicts(
          activityDate: DateTime.utc(2026, 8, 20),
          timeStartMinutes: 480,
          timeEndMinutes: 720,
          technicianIds: [_id(45)],
        ),
        expect: expectNoRetiredAssigneeScalars,
      );
    });

    contractTest('ticket assignment matches the server', () {
      final client = AdminApiClient(dio);
      return capture(() => client.assignTicket(_id(25), _id(26)));
    });

    contractTest('materiale creation matches the server', () {
      final client = AdminApiClient(dio);
      return capture(
        () => client.createMateriale(
          code: 'MAT-1',
          name: 'Guarnizione',
          description: 'DN50',
          unitOfMeasure: 'pz',
          category: 'idraulica',
          marca: 'ACME',
          purchasePrice: 1.5,
          salePrice: 3,
        ),
      );
    });

    contractTest('materiale update matches the server', () {
      final client = AdminApiClient(dio);
      return capture(() => client.updateMateriale(_id(27), name: 'Guarnizione'));
    });

    contractTest('prodotto in assistenza creation matches the server', () {
      final client = AdminApiClient(dio);
      return capture(
        () => client.createProdottoAssistenza(
          name: 'Caldaia',
          customerId: _id(28),
          locationId: _id(29),
          description: 'a condensazione',
          serialNumber: 'SN-1',
          warrantyExpiryDate: DateTime.utc(2027, 1, 1),
          notes: 'manutenzione annuale',
          // Commercial + lifecycle fields (feature audit module #10, Gaps 1/2/7) — exercised
          // here too, not just admin_api_client_test.dart's mocked-Dio pinning, so a wrong wire
          // name (e.g. "marca" instead of the entity's actual `[JsonPropertyName("marchio")]`)
          // fails against the real server schema, not just a hand-picked expectation.
          code: 'PROD-001',
          category: 'Riscaldamento',
          unitOfMeasure: 'pz',
          purchasePrice: 100.5,
          salePrice: 199.9,
          marca: 'Baxi',
          modello: 'ECO5',
          tipo: 'Caldaia',
          dataInstallazione: DateTime.utc(2024, 1, 15),
          ultimaManutenzione: DateTime.utc(2025, 6, 1),
          prossimaManutenzione: DateTime.utc(2026, 6, 1),
          externalId: 'EXT-42',
        ),
      );
    });

    contractTest('prodotto in assistenza update matches the server', () {
      final client = AdminApiClient(dio);
      return capture(
        () => client.updateProdottoAssistenza(
          _id(30),
          name: 'Caldaia',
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
        ),
      );
    });

    contractTest('adding a matricola matches the server', () {
      final client = AdminApiClient(dio);
      return capture(() => client.addMatricola(_id(39), numero: 'SN-001', note: 'Unità esterna'));
    });

    // Feature audit module #11, Gap A: exercises the full W6b Task 6/8 field set — numero/
    // autoRenewal/scadenzaGiorni/condizioni/tipo/externalId/codice — against the real server
    // schema, not just admin_api_client_test.dart's mocked-Dio pinning. `frequencyUnit` is sent
    // as a string here on purpose: ContractFrequencyUnit carries its own
    // [JsonConverter(typeof(JsonStringEnumConverter))] (Contract.cs), so the wire shape is
    // "Months", not the ordinal int the form used to send.
    contractTest('contract creation matches the server', () {
      final client = AdminApiClient(dio);
      return capture(
        () => client.createContract(
          name: 'Manutenzione 2026',
          customerId: _id(31),
          startDate: DateTime.utc(2026, 1, 1),
          description: 'full service',
          locationId: _id(32),
          endDate: DateTime.utc(2026, 12, 31),
          frequencyUnit: 'Years',
          numero: 'CTR-2026-001',
          autoRenewal: true,
          scadenzaGiorni: 30,
          condizioni: 'Pagamento a 30gg',
          tipo: 'Manutenzione',
          externalId: 'EXT-1',
          codice: 'C-001',
        ),
      );
    });

    contractTest('contract update matches the server', () {
      final client = AdminApiClient(dio);
      return capture(
        () => client.updateContract(
          _id(33),
          name: 'Manutenzione 2026',
          frequencyUnit: 'Days',
          numero: 'CTR-2026-001',
          autoRenewal: false,
          scadenzaGiorni: 15,
          condizioni: 'Pagamento a 15gg',
          tipo: 'Assistenza',
          externalId: 'EXT-2',
          codice: 'C-002',
        ),
      );
    });

    // Feature audit module #11, Gap C: no mobile call site existed at all before this.
    contractTest('genera-schedule matches the server', () {
      final client = AdminApiClient(dio);
      return capture(
        () => client.generaSchedule(_id(59), userId: _id(60), locationId: _id(61)),
      );
    });

    contractTest('squadra creation matches the server', () {
      final client = AdminApiClient(dio);
      return capture(
        () => client.createSquadra(
          nome: 'Squadra Nord',
          descrizione: 'zona nord',
          specializzazione: 'idraulica',
          coloreCalendario: '#FFF10E',
          note: 'due mezzi',
        ),
      );
    });

    contractTest('squadra update matches the server', () {
      final client = AdminApiClient(dio);
      return capture(() => client.updateSquadra(_id(34), nome: 'Squadra Nord'));
    });

    contractTest('adding a squadra member matches the server', () {
      final client = AdminApiClient(dio);
      return capture(() => client.addSquadraMember(_id(35), userId: _id(36)));
    });

    contractTest('marking a report controllato matches the server', () {
      final client = AdminApiClient(dio);
      return capture(() => client.controllaReport(_id(37)));
    });

    contractTest('marking a report fatturato matches the server', () {
      final client = AdminApiClient(dio);
      return capture(() => client.fatturaReport(_id(38)));
    });

    // Gap 5 of the feature audit: barcode management had no mobile call site at all.
    contractTest('materiale barcode creation matches the server', () {
      final client = AdminApiClient(dio);
      return capture(
        () => client.addMaterialeBarcode(
          _id(43),
          barcode: '8001234567890',
          barcodeType: 'EAN13',
          isPrimary: true,
        ),
      );
    });

    contractTest('materiale barcode update matches the server', () {
      final client = AdminApiClient(dio);
      return capture(
        () => client.updateMaterialeBarcode(_id(44), _id(45), barcode: '8001234567890'),
      );
    });

    contractTest('setting a materiale barcode primary matches the server', () {
      final client = AdminApiClient(dio);
      return capture(() => client.setPrimaryMaterialeBarcode(_id(56), _id(57)));
    });
  });

  // Gap 1/2/3/4 of the feature audit: warehouse CRUD and stock movements had no mobile call site.
  group('magazzino', () {
    contractTest('warehouse creation matches the server', () {
      final client = MagazzinoApiClient(dio);
      return capture(
        () => client.createMagazzino(nome: 'Furgone Nord', tipo: 'Furgone', assegnatoUserId: _id(46)),
      );
    });

    contractTest('warehouse update matches the server', () {
      final client = MagazzinoApiClient(dio);
      return capture(() => client.updateMagazzino(_id(47), nome: 'Furgone Nord', isActive: true));
    });

    contractTest('carico matches the server', () {
      final client = MagazzinoApiClient(dio);
      return capture(
        () => client.carico(
          magazzinoId: _id(48),
          materialeId: _id(49),
          quantita: 5,
          note: 'rifornimento',
        ),
      );
    });

    contractTest('scarico matches the server', () {
      final client = MagazzinoApiClient(dio);
      return capture(() => client.scarico(magazzinoId: _id(50), materialeId: _id(51), quantita: 2));
    });

    contractTest('trasferimento matches the server', () {
      final client = MagazzinoApiClient(dio);
      return capture(
        () => client.trasferimento(
          magazzinoId: _id(52),
          materialeId: _id(53),
          quantita: 1,
          magazzinoDestinazioneId: _id(54),
        ),
      );
    });

    contractTest('setting a stock-minimo threshold matches the server', () {
      final client = MagazzinoApiClient(dio);
      return capture(() => client.setStockMinimo(stockId: _id(55), stockMinimo: 4));
    });
  });

  group('badge', () {
    contractTest('a badge scan matches the server', () {
      final client = BadgeApiClient(dio);
      return capture(
        () => client.scan(cantiereId: _id(60), token: 'tok-abc', clientScanId: _id(61)),
        expect: (body) {
          // The server's own required keys, sent exactly.
          final requiredKeys = ((schemas['BadgeScanRequest'] as Map<String, dynamic>)['required']
                  as List)
              .cast<String>()
              .toSet();
          expect(body.keys.toSet(), requiredKeys);
        },
      );
    });

    test('the badge response DTOs read the keys the server declares', () {
      Set<String> props(String schema) =>
          ((schemas[schema] as Map<String, dynamic>)['properties'] as Map<String, dynamic>)
              .keys
              .toSet();

      // Feed each DTO a body built from the SERVER's own property names, so a renamed key on
      // either side fails here rather than reading as null at runtime.
      final card = BadgeCard.fromJson({
        for (final k in props('BadgeCard')) k: k == 'expiresInSeconds' ? 60 : 'v-$k',
      });
      expect(card.badgeId, 'v-badgeId');
      expect(card.token, 'v-token');
      expect(card.expiresInSeconds, 60);
      expect(card.displayName, 'v-displayName');
      expect(card.photoUrl, 'v-photoUrl');
      expect(card.employerName, 'v-employerName');
      expect(card.status, 'v-status');

      final outcome = BadgeScanOutcome.fromJson({
        'result': 'Replayed',
        'action': 'Closed',
        'workLogId': 'w',
        'worker': {for (final k in props('BadgeWorker')) k: 'v-$k'},
      });
      expect(props('BadgeScanOutcome'), {'result', 'action', 'workLogId', 'worker'});
      expect(outcome.worker!.displayName, 'v-displayName');
      expect(outcome.worker!.employerName, 'v-employerName');
      expect(outcome.worker!.photoUrl, 'v-photoUrl');

      // Every server-declared enum name maps to a real member, never `unknown`.
      for (final n in ((schemas['BadgeScanResult'] as Map<String, dynamic>)['enum'] as List)) {
        expect(BadgeScanResult.fromWire(n as String), isNot(BadgeScanResult.unknown), reason: n);
      }
      for (final n in ((schemas['BadgeScanAction'] as Map<String, dynamic>)['enum'] as List)) {
        expect(BadgeScanAction.fromWire(n as String), isNot(BadgeScanAction.unknown), reason: n);
      }
    });
  });

  // ── The part that keeps this file honest ────────────────────────────────────

  group('coverage', () {
    /// Write routes that are deliberately not driven here, each with the reason.
    ///
    /// A route belongs in this map only when checking it would prove nothing —
    /// not when writing the case is inconvenient.
    const unguarded = <String, String>{
      'POST /api/worklog/end':
          'optional body, app sends none',
      // Routes added by backend PRs that landed after this repo's snapshot copy was last synced:
      // test/contract/openapi.snapshot.json does not know them yet, so there is no schema to compare the
      // body against. Promote each to a real contractTest when the copy is refreshed from the merged
      // backend (a wholesale copy has to be leaf-diffed first, see the entry below for why).
      'POST /api/worklog/punches':
          'unified punch pipeline (api #281): newer than the snapshot copy here',
      'POST /api/ai/speech':
          'spoken replies (api #277): newer than the snapshot copy here',
      'POST /api/access-requests':
          'newer than the snapshot copy here',
      // Optional `occurredAtUtc`, sent only when a queued tap is replayed; a live tap sends no
      // body at all. Promote both to a real case once the snapshot here is refreshed from a
      // merged backend — it predates BreakPunchRequest, so there is nothing to compare against
      // yet (copying a branch snapshot would delete schemas this gate asserts).
      'POST /api/worklog/break/start':
          'optional body, sent only on offline replay',
      'POST /api/worklog/break/end':
          'optional body, sent only on offline replay',
      'POST /api/reports/submit':
          'covered by openapi_contract_test.dart, which also checks the three nested DTOs',
      'POST /api/reports/{}/attachments':
          'multipart FormData, not a JSON body — there is no schema to check it against',
      'POST /api/tickets/{}/attachments':
          'multipart FormData, not a JSON body — there is no schema to check it against',
      'POST /api/ddt-ingressi':
          'multipart FormData (clientId + repeated files), not a JSON body — there is no schema '
          'to check it against',
      'POST /api/materiali/{}/image':
          'multipart FormData, not a JSON body — there is no schema to check it against',
      'POST /api/users/me/signature':
          'multipart FormData, not a JSON body — there is no schema to check it against',
      'POST /api/devices':
          'sent by NotificationService, which builds its own Dio from Env at call time rather '
          'than taking one, so there is no seam to capture without changing production code',
      'POST /api/cantiereworklog/batch-start':
          'CantiereWorkLogController.BatchStart shipped on a separate backend branch this '
          'mobile-only task (lead branching + teammate picker on CantiereTimbraScreen) must not '
          'resync — test/contract/openapi.snapshot.json still predates it, so there is no schema '
          'here to compare against yet. Add a contractTest once the snapshot is refreshed from '
          'the backend (see this file\'s header comment for the refresh command).',
      'POST /api/reports/from-cantiere-worklogs':
          'ReportsController.CreateFromCantiereWorkLogs shipped on the same cross-repo plan\'s '
          'backend branch (Task 2) that this mobile-only task (Task 3) consumes — '
          'test/contract/openapi.snapshot.json still predates it, so there is no schema here to '
          'compare against yet. Add a contractTest once the snapshot is refreshed from the '
          'backend (see this file\'s header comment for the refresh command).',
      'PUT /api/extension-fields/{}/{}/values':
          'ExtensionFieldsApiClient.saveValues sends a flat Map<String, String> keyed by '
          'whatever custom fields this tenant configured for the entity type — there is no fixed '
          'DTO, the server schema declares a free-form object, and a body-key check against it '
          'would compare nothing while reading as coverage. ExtensionValueService.SetValuesAsync '
          'already silently drops any key that is not a currently-active definition server-side.',
      'POST /api/ai/conversations/{}/confirm':
          'AiApiClient.confirmConversation sends no JSON body at all — the request carries only '
          'an Idempotency-Key header (AiConversationsController.Confirm reads nothing else off '
          'the request) — there is no schema to compare a body against.',
      'POST /api/ai/voice-captures':
          'AiApiClient.uploadVoiceCapture sends multipart/form-data (one `audio` file part plus '
          'an Idempotency-Key header), not a JSON body, so there are no body keys to compare with '
          'the snapshot schema. The part name and header are pinned by audio_recorder_service_test '
          '(uploadVoiceCapture_sends_the_idempotency_key_header_and_audio_part). The client never '
          'calls POST /api/ai/transcribe: a recording reaches the model as audio (ADR-0023).',
      'DELETE /api/ai/conversations/{}':
          'AiApiClient.abandonConversation is a bodyless DELETE — nothing to check against a '
          'request-body schema.',
    };

    /// Proof that the checks above did something.
    ///
    /// A route whose schema cannot be resolved passes `expectMatchesContract`
    /// without comparing a single key. That is the failure mode worth guarding:
    /// a green file that checks nothing reads exactly like a green file that
    /// checks everything.
    ///
    /// The floor is set below the current count on purpose — it is a tripwire
    /// for a systemic break (normalisation, `$ref` resolution, the snapshot
    /// losing its schemas), not a target to keep bumping.
    test('the body checks actually resolved a schema and compared keys', () {
      expect(
        compared.length,
        greaterThanOrEqualTo(15),
        reason:
            'only ${compared.length} route(s) had a resolvable request-body schema, so almost '
            'every check above compared nothing. Path normalisation or \$ref resolution has '
            'broken, or the snapshot no longer carries component schemas. '
            'Compared: ${(compared.toList()..sort()).join(', ')}',
      );
    });

    test('every write route the app calls is covered here or listed as unguarded', () {
      final calls = _writeRoutesInLib();
      // Not `isNotEmpty`. The scanner's first version matched 23 of the app's 36
      // write routes and this test passed anyway, because a scanner that finds
      // less has less to complain about — the failure mode of a coverage check
      // is always that it goes quiet, never that it goes loud.
      expect(
        calls.length,
        greaterThanOrEqualTo(30),
        reason:
            'the scanner found only ${calls.length} write call sites. It has stopped matching a '
            'call shape — check it against `dart run tool/extract_routes.dart` before assuming '
            'the app really lost routes.',
      );

      final exempt = {
        for (final entry in unguarded.keys)
          '${entry.split(' ').first} ${normalise(entry.split(' ').last)}',
      };

      final missing = <String>[];
      for (final call in calls) {
        final key = '${call.method} ${normalise(call.path)}';
        if (covered.contains(key) || exempt.contains(key)) continue;
        missing.add('$key  (${call.origin})');
      }
      missing.sort();

      expect(
        missing,
        isEmpty,
        reason:
            'these write routes send a body that nothing checks against the server\'s schema. '
            'Add a contractTest above, or add it to `unguarded` with the reason it cannot be '
            'checked:\n  ${missing.join('\n  ')}',
      );
    });
  });
}

// ── Scanning lib/ for write call sites ────────────────────────────────────────

class _Call {
  const _Call({required this.method, required this.path, required this.origin});

  final String method;
  final String path;
  final String origin;
}

/// Every POST/PUT/PATCH path literal in the api clients.
///
/// A cut-down `tool/extract_routes.dart` — same whole-file scan, because nearly
/// every call site in this codebase wraps its arguments onto the next line and a
/// per-line regex would silently match almost nothing. Interpolations become
/// `{}` so the result compares against a snapshot path directly.
List<_Call> _writeRoutesInLib() {
  // The type argument is matched as "anything up to the paren", not `[^>]*`.
  // Almost every call here is `.post<Map<String, dynamic>>(`, whose generic
  // contains a `>` of its own — so `[^>]*` stopped at `<Map<String, dynamic>`
  // and matched nothing. That silently hid thirteen of the app's write routes
  // from the coverage test below, which then passed by finding nothing to
  // complain about. A type argument cannot contain an open paren, so this is
  // the safe boundary.
  final pattern = RegExp(
    r'''\.(post|put|patch)(?:<[^(]*>)?\s*\(\s*['"]([^'"]+)['"]''',
    caseSensitive: false,
  );

  final calls = <_Call>[];
  for (final entity in Directory('lib').listSync(recursive: true)) {
    if (entity is! File || !entity.path.endsWith('.dart')) continue;
    if (entity.path.endsWith('.g.dart')) continue;

    final source = entity.readAsStringSync();
    for (final match in pattern.allMatches(source)) {
      final raw = match.group(2)!;
      if (!raw.startsWith('/')) continue;
      calls.add(
        _Call(
          method: match.group(1)!.toUpperCase(),
          // `$id` and `${widget.x}` are route parameters; the snapshot spells
          // them `{id}`, and normalise() reduces both to `{}`.
          path: raw.replaceAll(RegExp(r'\$\{[^}]*\}|\$\w+'), '00000000-0000-0000-0000-000000000000'),
          origin: entity.path.split(Platform.pathSeparator).last,
        ),
      );
    }
  }
  return calls;
}
