// dart format width=100
// ══════════════════════════════════════════════════════════════════════════════
// Remote-origin shifts
//
// A shift is REMOTE-ORIGIN when its opener is an orphan-marked `ingresso`: the reconciler
// backfilled it because the server already had an open day this device never created (started on
// the office web or another phone). It lives on the server under a row whose clientId this device
// does not know, so the mobile batch (POST /worklog/mobile/sessions, matched by ClientId) can
// never act on it. Fine / Pausa / Ripresa taps on it go to the plain REST endpoints instead
// (see TimbraSyncService).
//
// PRODUCT NOTE — the honest fix is server-side, and for the two break punches it has landed:
// break/start and break/end now take an optional `occurredAtUtc`, so a replayed Pausa/Ripresa pair
// records the instants the technician actually tapped instead of collapsing to a zero-length paid
// break (the duration also decides short-vs-long pay, so this was a payroll bug). The server refuses
// a replayed instant older than five minutes, which is why [remoteCommandTtl] stays. `end` is still
// unfixed: it takes no client timestamp, so a late Fine is still recorded late and can still stretch
// paid time or flip the WorkDate across midnight. Until it does, these taps are ONLINE-ONLY
// (refused offline), executed immediately, retried only within [remoteCommandTtl], re-validated
// against GET /worklog/active before any send that is not the instance's first fresh one, and never
// sent as a Pausa+Ripresa pair. Backend follow-up for the product owner: `end`.
// ══════════════════════════════════════════════════════════════════════════════

import '../local/app_database.dart' show WorkSession;
import 'work_session_repository.dart';

/// A tap older than this is dropped instead of retried: the server would stamp it "now".
const remoteCommandTtl = Duration(minutes: 2);

const offlineRemoteShiftMessage =
    'Sei offline: per fermare o mettere in pausa un turno avviato su un altro dispositivo '
    'serve la connessione';

const remoteCommandDroppedMessage = 'Timbratura non inviata, riprova';

const batchConflictMessage =
    'Timbratura non sincronizzata: esiste già un turno aperto su un altro dispositivo';

/// Any other permanent refusal of the batch (403/400/404/413/422...): the events are HELD, not lost.
const serverErrorMessage = 'Timbratura non sincronizzata (errore del server). Contatta l\'ufficio.';

/// The company has no active service (402, or 403 `TenantSuspended`): the events stay pending.
const serviceInactiveMessage = 'Timbrature in attesa: il servizio non è attivo per l\'azienda.';

const payrollLockedMessage =
    'Periodo paghe chiuso: la timbratura non è stata inviata. Contatta l\'ufficio.';

/// Thrown by the punch path when a remote-origin shift is tapped while offline.
class OfflineRemoteShiftException implements Exception {
  const OfflineRemoteShiftException();
  String get message => offlineRemoteShiftMessage;
  @override
  String toString() => offlineRemoteShiftMessage;
}

/// One of this device's own taps on a remote-origin shift, waiting to be executed.
class RemoteCommand {
  const RemoteCommand({
    required this.event,
    required this.openerTime,
    required this.assumesOnBreak,
  });

  final WorkSession event;

  /// When the backfilled opener of the shift this tap acts on was placed.
  final DateTime openerTime;

  /// Whether the shift was on a break just before this tap (what the tap assumes of the server).
  final bool assumesOnBreak;
}

class RemoteShiftAnalysis {
  const RemoteShiftAnalysis({
    required this.ids,
    required this.commands,
    required this.openShiftIsRemote,
    this.openRemoteOpenerTime,
  });

  /// Opener time of the open remote-origin shift, when [openShiftIsRemote].
  final DateTime? openRemoteOpenerTime;

  /// Every event belonging to a remote-origin shift (kept out of the mobile batch).
  final Set<String> ids;

  /// Pending, unmarked fine/pausa/ripresa taps on remote-origin shifts, in order.
  final List<RemoteCommand> commands;

  /// The currently open shift (if any) is remote-origin.
  final bool openShiftIsRemote;
}

/// [sessions] must be in chronological order (as the repository returns them).
RemoteShiftAnalysis analyseRemoteShifts(List<WorkSession> sessions) {
  final ids = <String>{};
  final commands = <RemoteCommand>[];
  var remote = false;
  var open = false;
  var paused = false;
  DateTime? opener;

  for (final s in sessions) {
    switch (s.eventType) {
      case 'ingresso':
        remote = s.notes == reconciledOrphanMarker;
        open = true;
        paused = false;
        opener = s.eventTime;
        if (remote) ids.add(s.id);
      case 'pausa':
      case 'ripresa':
      case 'fine':
        if (remote) {
          ids.add(s.id);
          if (s.isPendingSync && s.notes != reconciledOrphanMarker) {
            commands.add(RemoteCommand(event: s, openerTime: opener!, assumesOnBreak: paused));
          }
        }
        if (s.eventType == 'pausa') paused = true;
        if (s.eventType == 'ripresa') paused = false;
        if (s.eventType == 'fine') {
          remote = false;
          open = false;
          paused = false;
        }
    }
  }
  return RemoteShiftAnalysis(
    ids: ids,
    commands: commands,
    openShiftIsRemote: open && remote,
    openRemoteOpenerTime: open && remote ? opener : null,
  );
}
