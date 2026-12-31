import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter_test/flutter_test.dart';
import 'package:tasktap_mobile/data/ai/ai_api_client.dart';
import 'package:tasktap_mobile/data/reports/submit_report_request.dart';
import 'package:tasktap_mobile/domain/reports/customer_signature_absence_reason.dart';

/// Checks what the app actually puts on the wire against the API's own OpenAPI snapshot.
///
/// **Why this file exists.** Mobile sent `controlId` where the server reads `ticketControlId` for
/// months. Nothing caught it: the app compiled, the analyzer was clean, and the unit test named
/// "mirrors backend SubmitReportControlloDto fields" asserted the Dart class against itself. A
/// field name is invisible to every check that only looks at one side of the wire.
///
/// The office web has had this gate since it started generating its client from the snapshot.
/// Mobile hand-writes its DTOs, so it had nothing — and that is exactly where the break happened.
///
/// **What it can and cannot prove.** An unknown key is a real break: the server binds a missing
/// non-nullable field to its default (`Guid.Empty` for an id), which either fails validation or,
/// worse, binds something meaningless. That direction is asserted hard.
///
/// A key the app *omits* is usually just a feature it does not have yet, so that direction is
/// reported rather than failed — but it is reported, because "the app silently never sends this"
/// is how a field quietly stays unimplemented. Types are not checked; this catches names.
///
/// **Refreshing:** the copy in the root repo's WORKING TREE is not the source of truth — it is an
/// owner checkout that can be several merges behind. Copy the pushed branch:
///     curl -sSL "$(gh api 'repos/dshala-aea/tasktap-api/contents/docs/api/openapi.snapshot.json?ref=master' --jq '.download_url')" \
///       -o test/contract/openapi.snapshot.json
/// A plain copy is right as long as `master` is a superset of what this file pins, and it is: every
/// schema and property the gate names has landed there. When it is not — a local branch carrying a
/// contract ahead of `master` — the copy would delete schemas this gate asserts, so merge instead
/// and let the inbound half fail by name if the merge held badly. Either way, run
/// `timeout 900 flutter test test/contract/` and read what it says.
/// A diff here after an API change is the point — it means a rename reached the client.
void main() {
  late Map<String, dynamic> schemas;

  setUpAll(() {
    final file = File('test/contract/openapi.snapshot.json');
    expect(
      file.existsSync(),
      isTrue,
      reason:
          'run from the mobile/ root; see the refresh command in this file’s header',
    );
    final doc = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
    schemas =
        (doc['components'] as Map<String, dynamic>)['schemas']
            as Map<String, dynamic>;
  });

  Set<String> propertiesOf(String schemaName) {
    final schema = schemas[schemaName] as Map<String, dynamic>?;
    expect(
      schema,
      isNotNull,
      reason:
          'no schema "$schemaName" in the snapshot — renamed on the server, or the snapshot is stale',
    );
    return ((schema!['properties'] as Map<String, dynamic>?) ?? {}).keys
        .toSet();
  }

  /// The confirm response's own schema, not just the property names: the gate below reads
  /// `required` and `nullable` off the same object the server publishes.
  Map<String, dynamic> confirmResponseSchema() {
    final schema =
        schemas['AiConversationConfirmResponse'] as Map<String, dynamic>?;
    expect(
      schema,
      isNotNull,
      reason:
          'no schema "AiConversationConfirmResponse" in the snapshot — renamed on the server, '
          'or the snapshot is stale',
    );
    return schema!;
  }

  /// Every key the app sends must exist on the server's schema.
  void expectNoUnknownKeys(String schemaName, Map<String, dynamic> payload) {
    final known = propertiesOf(schemaName);
    final unknown = payload.keys.where((k) => !known.contains(k)).toList()
      ..sort();
    expect(
      unknown,
      isEmpty,
      reason:
          'sent to $schemaName but not in its schema. The server ignores these and binds its '
          'own fields to defaults — a non-nullable Guid becomes Guid.Empty, which belongs to '
          'nothing and fails ownership checks. Known: ${(known.toList()..sort()).join(', ')}',
    );
  }

  /// Not a failure — a ledger of fields the app never sends, so a gap is visible rather than assumed.
  void reportUnsentFields(String schemaName, Map<String, dynamic> payload) {
    final unsent = propertiesOf(
      schemaName,
    ).where((k) => !payload.containsKey(k)).toList()..sort();
    if (unsent.isNotEmpty) {
      printOnFailure('$schemaName: app never sends ${unsent.join(', ')}');
    }
  }

  group('rapportino submission matches the API schema', () {
    /// Every optional field populated — an all-nulls payload would assert nothing, because
    /// `toJson` drops what it has no value for and the unknown-key check would see an empty map.
    ///
    /// `customerSignatureAbsenceReason` / `...Note` cannot live here: this request carries a
    /// signature allegato, and a report has one or the other, never both, so `toJson` suppresses
    /// them. `unsignedRequest` below is the branch that does have them.
    final fullRequest = SubmitReportRequest(
      id: '00000000-0000-0000-0000-000000000001',
      scheduleId: '00000000-0000-0000-0000-000000000002',
      ticketId: '00000000-0000-0000-0000-000000000003',
      locationId: '00000000-0000-0000-0000-000000000004',
      title: 'Manutenzione',
      details: 'dettagli',
      technicianNotes: 'note',
      startedAt: DateTime.utc(2026, 6, 15, 8),
      endedAt: DateTime.utc(2026, 6, 15, 12),
      customerSignatureAllegatoId: '00000000-0000-0000-0000-000000000005',
      technicianSignatureAllegatoId: '00000000-0000-0000-0000-000000000006',
      customerSignoffText: 'accettato',
      materialiNotRequired: false,
      extensionValues: const {'zona': 'Nord'},
      photoAllegatoIds: const ['00000000-0000-0000-0000-000000000007'],
      staff: [
        SubmitReportStaffDto(
          userId: '00000000-0000-0000-0000-000000000008',
          segments: [
            SubmitReportSegmentDto(
              startTime: DateTime.utc(2026, 6, 15, 8),
              endTime: DateTime.utc(2026, 6, 15, 10),
              clientId: '00000000-0000-0000-0000-00000000000a',
            ),
          ],
        ),
      ],
      materiali: const [
        SubmitReportMaterialeDto(quantity: 2, convertiUnita: true, fattoreMostrato: 100),
      ],
      controlli: const [
        SubmitReportControlloDto(
          ticketControlId: 'ctrl-1',
          boolValue: true,
          note: 'ok',
        ),
      ],
      strumenti: const [
        SubmitReportStrumentoDto(
          strumentoId: '00000000-0000-0000-0000-000000000009',
          expiredAcknowledged: true,
          usageDescription: 'Misura di isolamento sul quadro B',
          outcome: 'Valori conformi',
        ),
      ],
    );

    /// The unsigned branch: a customer who could not sign, so the reason and note go on the wire
    /// and the signature allegato does not.
    final unsignedRequest = SubmitReportRequest(
      id: '00000000-0000-0000-0000-000000000011',
      locationId: '00000000-0000-0000-0000-000000000004',
      title: 'Manutenzione',
      customerSignatureAbsenceReason: CustomerSignatureAbsenceReason.altro,
      customerSignatureAbsenceNote: 'Il cliente era assente',
    );

    test('SubmitReportRequest sends no field the server does not have', () {
      final json = fullRequest.toJson();
      expectNoUnknownKeys('SubmitReportRequest', json);
      reportUnsentFields('SubmitReportRequest', json);
    });

    /// The absence keys were the last two the app sent that the snapshot could not vouch for.
    /// They reach the wire only here, so this is the only place the gate can check them.
    test('the unsigned report sends the absence reason as its integer, never the name', () {
      final json = unsignedRequest.toJson();

      expect(
        json['customerSignatureAbsenceReason'],
        CustomerSignatureAbsenceReason.altro.wireValue,
        reason:
            'the enum has no JsonStringEnumConverter server-side: the int is the contract, and '
            'a name would bind to the default reason or be rejected',
      );
      expect(json['customerSignatureAbsenceNote'], 'Il cliente era assente');
      expect(json.containsKey('customerSignatureAllegatoId'), isFalse);
      expectNoUnknownKeys('SubmitReportRequest', json);
    });

    test(
      'SubmitReportControlloDto sends no field the server does not have',
      () {
        final json =
            (fullRequest.toJson()['controlli'] as List).first
                as Map<String, dynamic>;
        expectNoUnknownKeys('SubmitReportControlloDto', json);
      },
    );

    test(
      'SubmitReportMaterialeDto sends no field the server does not have',
      () {
        final json =
            (fullRequest.toJson()['materiali'] as List).first
                as Map<String, dynamic>;
        expectNoUnknownKeys('SubmitReportMaterialeDto', json);
      },
    );

    test('SubmitReportStaffDto sends no field the server does not have', () {
      final json =
          (fullRequest.toJson()['staff'] as List).first as Map<String, dynamic>;
      expectNoUnknownKeys('SubmitReportStaffDto', json);
      final segment = (json['segments'] as List).first as Map<String, dynamic>;
      expectNoUnknownKeys('SubmitReportSegmentDto', segment);
    });

    /// The regression itself, stated against the server's schema rather than against our own class.
    test('the control answer names the ticket control the server reads', () {
      expect(
        propertiesOf('SubmitReportControlloDto'),
        contains('ticketControlId'),
      );
      final json =
          (fullRequest.toJson()['controlli'] as List).first
              as Map<String, dynamic>;
      expect(json.keys, contains('ticketControlId'));
    });

    test(
      'SubmitReportStrumentoDto sends no field the server does not have',
      () {
        final json =
            (fullRequest.toJson()['strumenti'] as List).first
                as Map<String, dynamic>;
        expectNoUnknownKeys('SubmitReportStrumentoDto', json);
      },
    );

    test('the instrument notes are properties the server declares, as optional text', () {
      final props = propertiesOf('SubmitReportStrumentoDto');
      expect(props, containsAll(['usageDescription', 'outcome']));
      final json =
          (fullRequest.toJson()['strumenti'] as List).first
              as Map<String, dynamic>;
      expect(json['usageDescription'], 'Misura di isolamento sul quadro B');
      expect(json['outcome'], 'Valori conformi');
    });

    test('blank instrument notes are omitted from the wire, not sent as empty strings', () {
      final json = const SubmitReportStrumentoDto(
        strumentoId: '00000000-0000-0000-0000-000000000009',
        usageDescription: '   ',
        outcome: '',
      ).toJson();
      expect(json.keys.toSet(), {'strumentoId', 'expiredAcknowledged'});
      expectNoUnknownKeys('SubmitReportStrumentoDto', json);
    });

    /// The server recomputes expiry from the report's work date and rejects anything else; a
    /// client-supplied `expiredAtUse` would be ignored at best and is never part of the contract.
    test('the instrument selection never carries expiredAtUse', () {
      final json =
          (fullRequest.toJson()['strumenti'] as List).first
              as Map<String, dynamic>;
      expect(json.keys.toSet(), {
        'strumentoId',
        'expiredAcknowledged',
        'usageDescription',
        'outcome',
      });
      expect(
        propertiesOf('SubmitReportStrumentoDto'),
        isNot(contains('expiredAtUse')),
      );
    });
  });

  /// The smart-working client hand-writes its DTO — the list and GET-by-id answers declare no
  /// response schema at all (the controller returns the raw entity, so the snapshot says
  /// `content?: never`). These three names are therefore the whole contract surface it has: the
  /// create body it sends, the decide body it deliberately does not (approve/reject belong to the
  /// office), and the enum its `status` ordinals are read against.
  group('smart-working', () {
    test('the schemas the client writes against are all in the snapshot', () {
      expect(
        propertiesOf('CreateSmartWorkingRequestBody'),
        containsAll(['startDate', 'endDate', 'reason']),
      );
      expect(propertiesOf('DecideSmartWorkingRequestBody'), contains('reason'));
      expect(schemas, contains('AbsenceRequestStatusEnum'));
    });
  });

  /// The confirm response is read, never written. This is the DIRECTED client -> server read gate:
  /// every key the client parses must exist on the schema, with the same nullability. The repo's
  /// strict policy is that a schema change reaches this client through the snapshot, so the
  /// bidirectional exact-equality pin lives in `sync_inbound_contract_test.dart` (additive server
  /// fields fail there by name, not pass silently here). `diagnosi`/`soluzione` are the two the
  /// 2026-11-16 reversal put back and the server now always emits.
  group('AI confirm response matches the API schema', () {
    test('every field the client parses exists in the confirm schema', () {
      final schema = confirmResponseSchema();
      final properties = (schema['properties'] as Map).keys.cast<String>().toSet();

      expect(properties, containsAll(AiConversationConfirmResponse.wireKeys));
      expect(properties, containsAll(['diagnosi', 'soluzione']));
    });

    test('required and nullability are consistent with the client', () {
      final schema = confirmResponseSchema();
      final required = (schema['required'] as List?)?.cast<String>().toSet() ?? {};
      final properties = schema['properties'] as Map;

      // The brief's required direction: nothing the server requires may be a key the client drops.
      for (final name in required) {
        expect(AiConversationConfirmResponse.wireKeys, contains(name));
      }

      // The snapshot expresses nullability as `type: [..., "null"]` (OpenAPI 3.1 / .NET's type
      // array), not the old `nullable: true` keyword. Read the type itself so this check runs.
      Set<String> kindsOf(String name) {
        final prop = properties[name] as Map?;
        expect(prop, isNotNull, reason: 'no property "$name" in the confirm schema');
        final type = prop!['type'];
        if (type is String) return {type};
        if (type is List) return type.whereType<String>().toSet();
        return {};
      }

      const nonNullable = {
        'title',
        'materialiNotRequired',
        'staff',
        'materials',
        'controlli',
        'strumenti',
        'warnings',
      };
      const nullable = {
        'details',
        'diagnosi',
        'soluzione',
        'customerSignoffText',
        'ticketId',
        'cantiereId',
        'locationId',
      };

      for (final name in nonNullable) {
        expect(
          kindsOf(name),
          isNot(contains('null')),
          reason: '$name is non-nullable in AiConversationConfirmResponse',
        );
      }
      for (final name in nullable) {
        final nullableType = kindsOf(name).contains('null');
        expect(
          nullableType || !required.contains(name),
          isTrue,
          reason: '$name must accept null on the wire (or stay optional)',
        );
      }
    });

    test('the snapshot names and binds the backend revision it came from', () {
      final meta = jsonDecode(File('test/contract/openapi.snapshot.meta.json').readAsStringSync())
          as Map<String, dynamic>;
      expect(meta['backendCommit'], matches(RegExp(r'^[0-9a-f]{40}$')));
      expect(meta['backendBranch'], isA<String>());
      expect((meta['backendBranch'] as String?)?.trim(), isNotEmpty);
      // Informative: when the snapshot was generated. It cannot be verified against the bytes, so
      // the hash below is what actually binds this metadata to the file it describes.
      expect(DateTime.tryParse(meta['generatedAtUtc'] as String? ?? ''), isNotNull);
      final bytes = File('test/contract/openapi.snapshot.json').readAsBytesSync();
      expect(
        meta['snapshotSha256'],
        sha256.convert(bytes).toString(),
        reason: 'snapshotSha256 must be the SHA-256 of this exact snapshot file',
      );
    });
  });
}
