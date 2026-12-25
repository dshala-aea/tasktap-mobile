// dart format width=100
// ══════════════════════════════════════════════════════════════════════════════
// CantiereWorklogApiClient
//
// Thin Dio wrapper for the cantiere work-log backend endpoints:
//   POST /api/cantiereworklog/start        — arrive at site (open log)
//   POST /api/cantiereworklog/end          — leave site (close log)
//   GET  /api/cantiereworklog              — list logs (filtered to open ones
//                                            for the current user)
//   GET  /api/cantieri/{id}/assegnazioni   — crew assignments for a cantiere
//                                            (lead + teammates)
//   POST /api/cantiereworklog/batch-start  — a lead clocking in on behalf of
//                                            one or more assigned teammates
//
// Mirrors the style of WorklogApiClient / ReportSubmitApiClient.
// Field names match StartCantiereWorkLogRequest / EndCantiereWorkLogRequest
// in CantiereWorkLogController.cs verbatim (PascalCase from C# → camelCase
// as serialised by ASP.NET default JsonSerializerOptions).
//
// `getAssegnazioni`/`batchStart` live here rather than on a dedicated
// CantieriApiClient: they exist purely to serve this screen's own lead/batch
// flow (cantiere_timbra_screen.dart), so they follow this file's existing
// no-try/catch convention and share its Dio instance rather than adding a new
// client class for two methods.
// ══════════════════════════════════════════════════════════════════════════════

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/time/business_time.dart';
import '../../core/time/work_time.dart' show parseTimeSpan;
import '../api/dio_client.dart';
import '../entitlements/entitlement_service.dart' show internalUserIdPrefsKey;

/// The longest texts the server stores (CantiereWorkLogConfiguration). It does not check them
/// first: one character more is a 500, which looks like a fault worth retrying forever.
abstract final class CantiereTextMax {
  static const description = 2000;
  static const safetyNotes = 1000;
  static const equipmentUsed = 500;
  static const workOrderNumber = 100;
  static const weather = 100;

  /// [text] cut to [max], never through the middle of a character. For rows recorded before the
  /// fields had a limit.
  static String? clip(String? text, int max) {
    if (text == null || text.length <= max) return text;
    final splitsPair = (text.codeUnitAt(max - 1) & 0xFC00) == 0xD800;
    return text.substring(0, splitsPair ? max - 1 : max);
  }
}

// ── Mobile batch upsert DTOs (offline-first) ────────────────────────────────
//
// Mirrors MobileSessionDto/upsertSessions in worklog_api_client.dart, hitting the cantiere
// module's own idempotent batch endpoint (CantiereWorkLogController.MobileSessions). Field names
// match CantiereMobileSessionDto (backend) verbatim — see test/contract/openapi.snapshot.json's
// CantiereMobileSessionDto schema, which is what request_body_contract_test.dart checks this
// against. It carries both screens' rich fields: the clock-out set (safety note, departure GPS)
// and the clock-in set (work order, equipment, crew size, weather). The clock-in four are arrival
// data the server writes only when the punch is created, so a queued close that arrives late never
// puts back a value the office has since corrected.

/// One cantiere punch as the device recorded it, ready for the batch upsert.
class CantiereMobileSessionDto {
  const CantiereMobileSessionDto({
    required this.clientId,
    required this.cantiereId,
    required this.customerId,
    this.ticketId,
    this.description,
    required this.startTime,
    this.endTime,
    this.latitude,
    this.longitude,
    this.workLogType = 0, // 0 = Site (default)
    this.departureLatitude,
    this.departureLongitude,
    this.safetyNotes,
    this.workOrderNumber,
    this.equipmentUsed,
    this.teamSize,
    this.weatherConditions,
    this.deviceUtc,
  });

  final String clientId;
  final String cantiereId;
  final String customerId;
  final String? ticketId;
  final String? description;
  final DateTime startTime; // UTC
  final DateTime? endTime; // UTC, null if active
  final double? latitude;
  final double? longitude;

  /// Clock-out fields — the same ones [EndCantiereRequest] sends: where the phone was when the
  /// technician left site, and what they wrote about safety. Null unless the punch is closed.
  final double? departureLatitude;
  final double? departureLongitude;
  final String? safetyNotes;

  /// Clock-in fields — the same ones [StartCantiereRequest] sends: what the technician recorded on
  /// arrival. The server writes them when the punch is created and never on a later close.
  final String? workOrderNumber;
  final String? equipmentUsed;
  final int? teamSize;
  final String? weatherConditions;

  /// This device's clock reading at the moment the batch is sent — never the punch instant; see
  /// `MobileSessionDto.deviceUtc` for the full reasoning. The server records the gap from its own
  /// receipt time and flags it when large; it does not use the value as the worklog instant.
  final DateTime? deviceUtc;

  /// CantiereWorkLogTypeEnum: Site=0, Travel=1, Setup=2.
  final int workLogType;

  Map<String, dynamic> toJson() => {
    'clientId': clientId,
    'cantiereId': cantiereId,
    'customerId': customerId,
    if (ticketId != null) 'ticketId': ticketId,
    'description': ?CantiereTextMax.clip(description, CantiereTextMax.description),
    'startTime': startTime.toUtc().toIso8601String(),
    'endTime': endTime?.toUtc().toIso8601String(),
    if (latitude != null) 'latitude': latitude,
    if (longitude != null) 'longitude': longitude,
    'workLogType': workLogType,
    if (departureLatitude != null) 'departureLatitude': departureLatitude,
    if (departureLongitude != null) 'departureLongitude': departureLongitude,
    'safetyNotes': ?CantiereTextMax.clip(safetyNotes, CantiereTextMax.safetyNotes),
    'workOrderNumber': ?CantiereTextMax.clip(workOrderNumber, CantiereTextMax.workOrderNumber),
    'equipmentUsed': ?CantiereTextMax.clip(equipmentUsed, CantiereTextMax.equipmentUsed),
    if (teamSize != null) 'teamSize': teamSize,
    'weatherConditions': ?CantiereTextMax.clip(weatherConditions, CantiereTextMax.weather),
    if (deviceUtc != null) 'deviceUtc': deviceUtc!.toUtc().toIso8601String(),
  };
}

/// What the server holds for one punch after the upsert.
class CantiereMobileSessionResult {
  const CantiereMobileSessionResult({
    required this.clientId,
    required this.cantiereWorkLogId,
    required this.startTime,
    this.endTime,
    required this.isActive,
    this.clockDisagreementSeconds,
  });

  final String clientId;
  final String cantiereWorkLogId;

  /// The visit's start day plus a Rome wall-clock time: not instants, although the server writes
  /// some with a "Z" (it does so for every date it reads back from its database). [endTime]
  /// keeps the START day even when the visit ended after midnight, so only its time of day means
  /// anything.
  final DateTime startTime;
  final DateTime? endTime;
  final bool isActive;

  /// Signed seconds this device's clock was off by, when the server judged it a disagreement
  /// (more than ten minutes). Null for ordinary drift, for a client that sent no clock, and from
  /// an older backend — the server applies the threshold before answering, so the phone never
  /// compares anything itself.
  final int? clockDisagreementSeconds;

  factory CantiereMobileSessionResult.fromJson(Map<String, dynamic> json) =>
      CantiereMobileSessionResult(
        clientId: json['clientId'] as String,
        cantiereWorkLogId: json['cantiereWorkLogId'] as String,
        startTime: DateTime.parse(json['startTime'] as String),
        endTime: json['endTime'] != null ? DateTime.parse(json['endTime'] as String) : null,
        isActive: json['isActive'] as bool? ?? false,
        clockDisagreementSeconds: (json['clockDisagreementSeconds'] as num?)?.toInt(),
      );
}

/// What the server answers to a close.
class EndCantiereResult {
  const EndCantiereResult({this.clockDisagreementSeconds, this.alreadyClosedAt});

  /// See [CantiereMobileSessionResult.clockDisagreementSeconds].
  final int? clockDisagreementSeconds;

  /// The Rome time of day the visit had already been closed at, so that this request changed
  /// nothing. Null when it closed the visit, and when an older backend does not say.
  final Duration? alreadyClosedAt;

  factory EndCantiereResult.fromJson(Object? json) => json is! Map<String, dynamic>
      ? const EndCantiereResult()
      : EndCantiereResult(
          clockDisagreementSeconds: (json['clockDisagreementSeconds'] as num?)?.toInt(),
          alreadyClosedAt: json['alreadyClosed'] == true ? _timeOfDay(json['endTime']) : null,
        );

  /// Read off the text, date or not: like [CantiereMobileSessionResult.endTime] it is a wall-clock
  /// time, not an instant.
  static Duration? _timeOfDay(Object? value) {
    final match = value is String
        ? RegExp(r'(?:^|T)(\d{2}):(\d{2})(?::(\d{2}))?').firstMatch(value)
        : null;
    return match == null
        ? null
        : Duration(
            hours: int.parse(match[1]!),
            minutes: int.parse(match[2]!),
            seconds: int.parse(match[3] ?? '0'),
          );
  }
}

// ── DTOs ─────────────────────────────────────────────────────────────────────

/// Mirrors StartCantiereWorkLogRequest (backend).
class StartCantiereRequest {
  const StartCantiereRequest({
    required this.cantiereId,
    required this.customerId,
    this.ticketId,
    this.description,
    this.workOrderNumber,
    this.equipmentUsed,
    this.teamSize,
    this.latitude,
    this.longitude,
    this.arrivalLatitude,
    this.arrivalLongitude,
    this.weatherConditions,
    this.workLogType = 0, // 0 = Site (default)
    this.clientId,
    this.deviceUtc,
  });

  /// The id of the local 'ingresso' row. The server stores it on the visit, so a start whose reply
  /// was lost is recognised when it is sent again (here or through the batch) instead of opening a
  /// second visit, and the batch can later close this exact visit.
  final String? clientId;

  /// This device's clock reading at the moment of sending. Becomes the session's start instant —
  /// the phone is the witness of when work began, the server is the recorder — and the gap from
  /// the server's receipt time is what gets recorded as the clock disagreement.
  final DateTime? deviceUtc;

  final String cantiereId;
  final String customerId;
  final String? ticketId;
  final String? description;
  final String? workOrderNumber;
  final String? equipmentUsed;
  final int? teamSize;
  final double? latitude;
  final double? longitude;
  final double? arrivalLatitude;
  final double? arrivalLongitude;
  final String? weatherConditions;

  /// CantiereWorkLogTypeEnum: Site=0, Travel=1, Setup=2.
  final int workLogType;

  Map<String, dynamic> toJson() => {
    'cantiereId': cantiereId,
    'customerId': customerId,
    if (ticketId != null) 'ticketId': ticketId,
    'description': ?CantiereTextMax.clip(description, CantiereTextMax.description),
    'workOrderNumber': ?CantiereTextMax.clip(workOrderNumber, CantiereTextMax.workOrderNumber),
    'equipmentUsed': ?CantiereTextMax.clip(equipmentUsed, CantiereTextMax.equipmentUsed),
    if (teamSize != null) 'teamSize': teamSize,
    if (latitude != null) 'latitude': latitude,
    if (longitude != null) 'longitude': longitude,
    if (arrivalLatitude != null) 'arrivalLatitude': arrivalLatitude,
    if (arrivalLongitude != null) 'arrivalLongitude': arrivalLongitude,
    'weatherConditions': ?CantiereTextMax.clip(weatherConditions, CantiereTextMax.weather),
    'workLogType': workLogType,
    if (clientId != null) 'clientId': clientId,
    if (deviceUtc != null) 'deviceUtc': deviceUtc!.toUtc().toIso8601String(),
  };
}

/// Mirrors EndCantiereWorkLogRequest (backend — all fields optional).
class EndCantiereRequest {
  const EndCantiereRequest({
    this.workLogId,
    this.description,
    this.departureLatitude,
    this.departureLongitude,
    this.safetyNotes,
    this.deviceUtc,
  });

  /// The visit to end ([CantiereWorkLogDto.id]). The server then ends that one and no other: 200
  /// also when it was already closed, 404 when this user has no such visit, and nothing is closed
  /// or created. Without it, the server ends whatever is open.
  final String? workLogId;
  final String? description;
  final double? departureLatitude;
  final double? departureLongitude;
  final String? safetyNotes;

  /// When the technician stopped. The server records it as the session's end instant; without it
  /// the end is the moment the request arrives. The gap from the receipt time is recorded as a
  /// clock disagreement, so for a close that waited in the queue that number is the wait, not the
  /// phone's clock, and must not be shown as one.
  final DateTime? deviceUtc;

  Map<String, dynamic> toJson() => {
    'workLogId': ?workLogId,
    'description': ?CantiereTextMax.clip(description, CantiereTextMax.description),
    if (departureLatitude != null) 'departureLatitude': departureLatitude,
    if (departureLongitude != null) 'departureLongitude': departureLongitude,
    'safetyNotes': ?CantiereTextMax.clip(safetyNotes, CantiereTextMax.safetyNotes),
    if (deviceUtc != null) 'deviceUtc': deviceUtc!.toUtc().toIso8601String(),
  };
}

/// Represents one CantiereWorkLog record returned by GET /api/cantiereworklog.
class CantiereWorkLogDto {
  const CantiereWorkLogDto({
    required this.id,
    required this.cantiereId,
    required this.customerId,
    this.ticketId,
    required this.workDate,
    required this.startTime,
    this.endTime,
    this.description,
    // Defaulted, not required: tests construct this without one. An empty id is nobody's, so such
    // a log is never taken for the signed-in user's (see [CantiereWorklogApiClient.isOwn]).
    this.userId = '',
    this.clientId,
    Duration? duration,
  }) : _duration = duration;

  final String id;
  final String cantiereId;
  final String customerId;
  final String? ticketId;
  final String userId;

  /// The visit's key: the id its phone gave it (see [StartCantiereRequest]) or the one the server
  /// gave a visit opened by a lead. Null for a badge scan or a row written in the office.
  final String? clientId;
  final DateTime workDate;

  /// StartTime from backend (TimeSpan → string "HH:mm:ss").
  final String startTime;

  /// EndTime — null when the session is still open.
  final String? endTime;

  final String? description;

  /// The backend's own computed duration (`CantiereWorkLog.DurationHours`), when known — same
  /// "trust the server's overnight-aware computation, don't re-derive it" reasoning as
  /// `TicketWorkLogDto._duration`/`duration`.
  final Duration? _duration;

  bool get isActive => endTime == null;

  /// When the visit began, or null when the server's label cannot be read. [workDate] and
  /// [startTime] are Rome wall-clock, whatever the tenant's zone.
  DateTime? startedAt(BusinessTime businessTime) {
    final time = parseTimeSpan(startTime);
    return time == null ? null : businessTime.instantOfLegacyLabel(workDate, time);
  }

  /// Elapsed time for a closed entry, or null while still open. See
  /// `TicketWorkLogDto.duration`'s own doc comment — same fallback-to-null-while-running
  /// contract, same preference for the server's own `durationHours` over a naive subtraction.
  Duration? get duration => endTime == null ? null : _duration;

  factory CantiereWorkLogDto.fromJson(Map<String, dynamic> json) => CantiereWorkLogDto(
    id: json['id'] as String,
    cantiereId: json['cantiereId'] as String,
    customerId: json['customerId'] as String,
    ticketId: json['ticketId'] as String?,
    userId: json['userId'] as String? ?? '',
    clientId: json['clientId'] as String?,
    workDate: parseDateOnlyOrThrow(json['workDate']),
    startTime: json['startTime'] as String,
    endTime: json['endTime'] as String?,
    description: json['description'] as String?,
    duration: json['durationHours'] == null
        ? null
        : Duration(
            milliseconds:
                (((json['durationHours'] as num).toDouble()) * Duration.millisecondsPerHour)
                    .round(),
          ),
  );
}

// ── Crew assignments / batch-start DTOs ─────────────────────────────────────
//
// The *new* lead/teammate assignment concept (backend entity CantiereCrewAssignment), distinct
// from the older Role/StartDate/EndDate scheduling "assignments" already surfaced as a raw Map on
// GET /api/cantieri/{id} and consumed by admin_cantiere_detail_screen.dart's
// _CrewSection/_AddAssignmentSheet via AdminApiClient's own `/api/cantieri/$id/assignments`
// endpoint. Named CrewAssignment (not a bare CantiereAssignment) specifically to avoid colliding
// with that unrelated concept — do not touch or extend the older one from here.

/// One crew assignment row from GET /api/cantieri/{id}/assegnazioni.
class CantiereCrewAssignmentDto {
  const CantiereCrewAssignmentDto({required this.id, required this.userId, required this.isLead});

  final String id;
  final String userId;

  /// Whether this person is the lead for the cantiere — the current user's own row's `isLead`
  /// gates the three-way choice on CantiereTimbraScreen (see isLeadForCantiereProvider there).
  final bool isLead;

  factory CantiereCrewAssignmentDto.fromJson(Map<String, dynamic> json) =>
      CantiereCrewAssignmentDto(
        id: json['id'] as String,
        userId: json['userId'] as String,
        isLead: json['isLead'] as bool? ?? false,
      );
}

/// Mirrors the batch-start request body (CantiereWorkLogController.BatchStart, backend) —
/// [StartCantiereRequest]'s optional field set, but `userIds` replaces the single implicit "self"
/// the online single-person start assumes.
class BatchStartCantiereRequest {
  const BatchStartCantiereRequest({
    required this.cantiereId,
    required this.customerId,
    required this.userIds,
    this.description,
    this.workOrderNumber,
    this.equipmentUsed,
    this.teamSize,
    this.latitude,
    this.longitude,
    this.arrivalLatitude,
    this.arrivalLongitude,
    this.weatherConditions,
    this.workLogType = 0, // 0 = Site (default)
  });

  final String cantiereId;
  final String customerId;
  final List<String> userIds;
  final String? description;
  final String? workOrderNumber;
  final String? equipmentUsed;
  final int? teamSize;
  final double? latitude;
  final double? longitude;
  final double? arrivalLatitude;
  final double? arrivalLongitude;
  final String? weatherConditions;

  /// CantiereWorkLogTypeEnum: Site=0, Travel=1, Setup=2.
  final int workLogType;

  Map<String, dynamic> toJson() => {
    'cantiereId': cantiereId,
    'customerId': customerId,
    'userIds': userIds,
    'description': ?CantiereTextMax.clip(description, CantiereTextMax.description),
    'workOrderNumber': ?CantiereTextMax.clip(workOrderNumber, CantiereTextMax.workOrderNumber),
    'equipmentUsed': ?CantiereTextMax.clip(equipmentUsed, CantiereTextMax.equipmentUsed),
    if (teamSize != null) 'teamSize': teamSize,
    if (latitude != null) 'latitude': latitude,
    if (longitude != null) 'longitude': longitude,
    if (arrivalLatitude != null) 'arrivalLatitude': arrivalLatitude,
    if (arrivalLongitude != null) 'arrivalLongitude': arrivalLongitude,
    'weatherConditions': ?CantiereTextMax.clip(weatherConditions, CantiereTextMax.weather),
    'workLogType': workLogType,
  };
}

/// One person's outcome from a batch-start call — never dropped silently, per the endpoint's
/// "name every offender" contract (see BatchStartResponse.fromJson).
class BatchStartResult {
  const BatchStartResult({required this.userId, required this.success, this.workLogId, this.error});

  final String userId;
  final bool success;
  final String? workLogId;

  /// "NotAssigned" or "AlreadyOpen" when [success] is false, else null.
  final String? error;

  factory BatchStartResult.fromJson(Map<String, dynamic> json) => BatchStartResult(
    userId: json['userId'] as String,
    success: json['success'] as bool? ?? false,
    workLogId: json['workLogId'] as String?,
    error: json['error'] as String?,
  );
}

/// Response envelope from POST /api/cantiereworklog/batch-start.
class BatchStartResponse {
  const BatchStartResponse({required this.results});

  final List<BatchStartResult> results;

  factory BatchStartResponse.fromJson(Map<String, dynamic> json) {
    final raw = json['results'] as List<dynamic>? ?? [];
    return BatchStartResponse(
      results: raw.cast<Map<String, dynamic>>().map(BatchStartResult.fromJson).toList(),
    );
  }
}

// ── Failure classification ────────────────────────────────────────────────────

/// A network error the device cannot reach the server to answer — as opposed to one the server
/// answered (a conflict, a lock), which must surface rather than fall back to a local queue.
bool isOfflineFailure(DioException e) {
  final status = e.response?.statusCode;
  return status == null ||
      e.type == DioExceptionType.connectionTimeout ||
      e.type == DioExceptionType.receiveTimeout ||
      e.type == DioExceptionType.connectionError;
}

/// The start route's "a visit is already open" answer. The controller refuses with a bare English
/// sentence, and uses 400 for other things too.
bool isAlreadyOnSiteRefusal(DioException e) {
  final body = e.response?.data;
  return e.response?.statusCode == 400 &&
      body is String &&
      body.contains('active cantiere work log');
}

// ── Client ────────────────────────────────────────────────────────────────────

class CantiereWorklogApiClient {
  CantiereWorklogApiClient(this._dio, {Future<String?> Function()? currentUserId})
    : _currentUserId = currentUserId;

  final Dio _dio;

  /// The signed-in user's internal id, for [getActive] and [isOwn]. Null when not known.
  final Future<String?> Function()? _currentUserId;

  /// POST /api/cantiereworklog/start
  ///
  /// Creates an open cantiere session. Throws [DioException] on error (including
  /// 400 when a session is already active — the caller should surface this).
  Future<int?> startCantiere(StartCantiereRequest request) async {
    final response = await _dio.post<dynamic>('/api/cantiereworklog/start', data: request.toJson());
    return _clockDisagreementEcho(response.data);
  }

  /// POST /api/cantiereworklog/end
  ///
  /// Closes the visit the request names. Throws [DioException] on error, a 404
  /// included: nothing was closed.
  Future<EndCantiereResult> endCantiere([EndCantiereRequest? request]) async {
    final response = await _dio.post<dynamic>(
      '/api/cantiereworklog/end',
      data: request?.toJson() ?? {},
    );
    return EndCantiereResult.fromJson(response.data);
  }

  /// The already-filtered disagreement an online punch answers with, or null.
  ///
  /// The server applies `WorkLogClocks.IsFlagged` before answering, so there is nothing to compare
  /// here: absent, null, an older backend and ordinary drift all read the same way — "no advice".
  static int? _clockDisagreementEcho(Object? data) =>
      data is Map<String, dynamic> ? (data['clockDisagreementSeconds'] as num?)?.toInt() : null;

  /// POST /api/cantiereworklog/mobile/sessions
  ///
  /// Idempotent batch upsert: the server matches on (tenant, user, clientId) and updates the row
  /// (e.g. fills endTime) without creating duplicates — see CantiereWorkLogController.MobileSessions.
  /// The offline counterpart to [startCantiere]/[endCantiere]; used by CantiereTimbraSyncService to
  /// push punches recorded while offline. Throws [DioException] on network / server error.
  Future<List<CantiereMobileSessionResult>> upsertSessions(
    List<CantiereMobileSessionDto> sessions,
  ) async {
    final response = await _dio.post<Map<String, dynamic>>(
      '/api/cantiereworklog/mobile/sessions',
      data: {'sessions': sessions.map((s) => s.toJson()).toList()},
    );

    final data = response.data;
    if (data == null) throw StateError('Risposta vuota da upsertSessions');

    final list = data['sessions'] as List<dynamic>? ?? [];
    return list.cast<Map<String, dynamic>>().map(CantiereMobileSessionResult.fromJson).toList();
  }

  /// GET /api/cantiereworklog
  ///
  /// Returns the current user's open cantiere log (endTime == null), or an
  /// empty list if none is active.
  ///
  /// The backend does not expose a dedicated /active endpoint, so we fetch
  /// a small page and filter client-side on [CantiereWorkLogDto.isActive].
  ///
  /// Someone who can approve hours is answered with everybody's logs unless a user id is sent, and
  /// what this returns gets closed. So it returns only logs that are certainly the signed-in
  /// user's, and throws when it cannot tell: an empty list would mean their visit is over.
  Future<List<CantiereWorkLogDto>> getActive() async {
    final userId = await _knownUserId();
    if (userId == null) throw StateError('utente non ancora noto');
    final response = await _dio.get<Map<String, dynamic>>(
      '/api/cantiereworklog',
      // `-createdAt`, not `createdAt desc`. The backend's sort grammar is a leading minus for
      // descending (WorkLogService.ResolveSort), and anything else is read as the whole column
      // name, misses the allowlist and 400s — which is exactly what this call did on every
      // dashboard load, so the cantiere clock never appeared.
      queryParameters: {'pageSize': 20, 'page': 1, 'sort': '-createdAt', 'userId': userId},
    );

    final data = response.data;
    if (data == null) return [];

    // Backend returns a paginated envelope { items: [...], total: n }.
    final raw = data['items'] as List<dynamic>? ?? [];
    final logs = raw.cast<Map<String, dynamic>>().map(CantiereWorkLogDto.fromJson).toList();
    final own = logs.where((log) => _sameUser(log.userId, userId)).toList();
    final open = own.where((log) => log.isActive).toList();
    // Other people's logs were not asked for, and may have pushed this user's off the page.
    if (open.isEmpty && own.length < logs.length) throw StateError('visite di altre persone');
    return open;
  }

  /// Whether [log] is the signed-in user's. False when that is not known.
  Future<bool> isOwn(CantiereWorkLogDto log) async {
    final userId = await _knownUserId();
    return userId != null && _sameUser(log.userId, userId);
  }

  Future<String?> _knownUserId() async {
    final id = await _currentUserId?.call();
    return id == null || id.isEmpty ? null : id;
  }

  static bool _sameUser(String a, String b) => a.toLowerCase() == b.toLowerCase();

  /// GET /api/cantiereworklog?userId=&cantiereId=
  ///
  /// Every CantiereWorkLog entry — open or closed — for [userId] on [cantiereId], most recent
  /// first (the backend's own default sort when `sort` is omitted: WorkDate desc, then
  /// StartTime desc — see `CantiereWorkLogController.GetAll`). Distinct from [getActive]: that
  /// one is unfiltered by cantiere and only ever returns the current user's still-open session.
  /// Backs the cantiere-tier hours suggestion in StepOre (`cantiereWorklogsProvider`). Throws
  /// [DioException] on network/server error — the caller decides what offline means here.
  Future<List<CantiereWorkLogDto>> fetchForCantiere({
    required String userId,
    required String cantiereId,
  }) async {
    final response = await _dio.get<Map<String, dynamic>>(
      '/api/cantiereworklog',
      queryParameters: {'userId': userId, 'cantiereId': cantiereId, 'pageSize': 50, 'page': 1},
    );

    final data = response.data;
    if (data == null) return [];

    final raw = data['items'] as List<dynamic>? ?? [];
    return raw.cast<Map<String, dynamic>>().map(CantiereWorkLogDto.fromJson).toList();
  }

  /// GET /api/cantieri/{id}/assegnazioni
  ///
  /// Every crew assignment for a cantiere — used to derive whether the current user is lead and
  /// to populate the teammate picker (see cantiere_timbra_screen.dart). Returns a bare JSON array
  /// (no pagination envelope), unlike [getActive]. Throws [DioException] on error, including
  /// offline — callers fall back to today's single-button flow in that case rather than blocking.
  Future<List<CantiereCrewAssignmentDto>> getAssegnazioni(String cantiereId) async {
    final response = await _dio.get<List<dynamic>>('/api/cantieri/$cantiereId/assegnazioni');
    final data = response.data ?? [];
    return data.cast<Map<String, dynamic>>().map(CantiereCrewAssignmentDto.fromJson).toList();
  }

  /// POST /api/cantiereworklog/batch-start
  ///
  /// A lead's clock-in on behalf of one or more assigned teammates at once. Never fails the whole
  /// batch for one person's failure — per-person outcomes come back inside the 200 response (see
  /// [BatchStartResult.error]). Throws [DioException] only on a request-level error (e.g. the
  /// device cannot reach the server at all) — this endpoint is online-only, with no offline queue
  /// fallback, per the plan's Global Constraints.
  Future<BatchStartResponse> batchStart(BatchStartCantiereRequest request) async {
    final response = await _dio.post<Map<String, dynamic>>(
      '/api/cantiereworklog/batch-start',
      data: request.toJson(),
    );
    final data = response.data;
    if (data == null) throw StateError('Risposta vuota da batchStart');
    return BatchStartResponse.fromJson(data);
  }
}

// ── Provider ──────────────────────────────────────────────────────────────────

/// Read from the preference on every call, not through `internalUserIdProvider`: that provider
/// caches its first answer for the life of the process, so after an account switch it would name
/// the previous technician.
Future<String?> _storedInternalUserId() async {
  try {
    return (await SharedPreferences.getInstance()).getString(internalUserIdPrefsKey);
  } catch (_) {
    return null;
  }
}

/// Provides [CantiereWorklogApiClient]. Override in tests with a fake.
final cantiereWorklogApiClientProvider = Provider<CantiereWorklogApiClient>((ref) {
  return CantiereWorklogApiClient(
    ref.watch(dioProvider),
    currentUserId: _storedInternalUserId,
  );
});
