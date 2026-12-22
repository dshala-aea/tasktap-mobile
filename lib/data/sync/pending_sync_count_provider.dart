// dart format width=100
import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:rxdart/rxdart.dart';

import '../timbratura/cantiere_session_repository.dart' show cantiereReconciledOrphanMarker;
import '../timbratura/work_session_repository.dart' show reconciledOrphanMarker;
import 'sync_service.dart' show appDatabaseProvider;

typedef PendingSyncCount = ({int pending, int failed});

const _reportPending = ['readyToSubmit', 'uploadingMedia', 'submitting'];
const _queuePending = ['pendingSync', 'submitting'];

/// Aggregates how many rows across the existing offline queues (draft reports, pending tickets,
/// pending ticket attachments, ticket timer sessions, personal punches) are queued waiting to
/// sync, and how many are in a failed state — pure read-side aggregation over tables the existing
/// queues already own; this provider owns no sync logic of its own.
///
/// Personal punches are included because they are hours the office has not received. Leaving them
/// out made a held or refused break invisible everywhere except the Timbra screen: the app said
/// there was nothing unsent while the technician's pausa was still on the phone.
final pendingSyncCountProvider = StreamProvider<PendingSyncCount>((ref) {
  final db = ref.watch(appDatabaseProvider);

  final reportsStream = (db.select(
    db.draftReports,
  )..where((r) => r.submissionState.isIn([..._reportPending, 'failed']))).watch();
  final ticketsStream = (db.select(
    db.pendingTickets,
  )..where((t) => t.state.isNotValue('submitted'))).watch();
  final attachmentsStream = (db.select(
    db.pendingTicketAttachments,
  )..where((a) => a.state.isNotValue('submitted'))).watch();
  // DDT d'ingresso uploads queued on the device (EPIC 25 D-2) — same table states as the other
  // queues (`pendingSync`/`submitting`/`failed`).
  final ddtUploadsStream = (db.select(
    db.pendingDdtUploads,
  )..where((u) => u.state.isNotValue('submitted'))).watch();
  // A queued ticket timer is hours not yet on the server: a start that never left the phone, or a
  // close waiting behind the signal. `syncError` is the "we tried and were refused" flag, the same
  // meaning the other queues' `failed` state carries.
  final timersStream = (db.select(
    db.ticketTimers,
  )..where((t) => t.isPendingSync.equals(true))).watch();
  // Personal punches, excluding the reconciler's own display-only corrections (they are pending
  // by construction but are never uploaded, so counting them would report work no sync can clear).
  final workSessionsStream =
      (db.select(db.workSessions)..where(
            (w) =>
                w.isPendingSync.equals(true) &
                (w.notes.isNull() | w.notes.equals(reconciledOrphanMarker).not()),
          ))
          .watch();

  // Site punches (cantiere timbra), same rule: pending, minus the reconciler's display-only
  // `reconciled_orphan` rows that are never uploaded.
  //
  // Voice recordings (file-based pending_voice) are intentionally NOT counted here: they are not a
  // database queue and have no automatic flush, so counting them would hold the update gate open.
  final cantierePunchesStream =
      (db.select(db.cantierePunches)..where(
            (p) =>
                p.isPendingSync.equals(true) &
                (p.notes.isNull() | p.notes.equals(cantiereReconciledOrphanMarker).not()),
          ))
          .watch();

  return Rx.combineLatest7(
    reportsStream,
    ticketsStream,
    attachmentsStream,
    ddtUploadsStream,
    timersStream,
    workSessionsStream,
    cantierePunchesStream,
    (
      reports,
      tickets,
      attachments,
      ddtUploads,
      timers,
      workSessions,
      cantierePunches,
    ) {
      var pending = 0;
      var failed = 0;

      for (final r in reports) {
        if (r.submissionState == 'failed') {
          failed++;
        } else if (_reportPending.contains(r.submissionState)) {
          pending++;
        }
      }
      for (final t in tickets) {
        if (t.state == 'failed') {
          failed++;
        } else if (_queuePending.contains(t.state)) {
          pending++;
        }
      }
      for (final a in attachments) {
        if (a.state == 'failed') {
          failed++;
        } else if (_queuePending.contains(a.state)) {
          pending++;
        }
      }
      for (final d in ddtUploads) {
        if (d.state == 'failed') {
          failed++;
        } else if (_queuePending.contains(d.state)) {
          pending++;
        }
      }
      for (final t in timers) {
        if (t.syncError != null) {
          failed++;
        } else {
          pending++;
        }
      }
      // Every row selected above is a pending personal punch (the reconciler's display-only
      // corrections are excluded in the query).
      pending += workSessions.length;
      pending += cantierePunches.length;

      return (pending: pending, failed: failed);
    },
  );
});
