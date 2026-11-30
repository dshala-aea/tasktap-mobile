// dart format width=100

/// Whether a ticket already has a rapportino, and whether that rapportino has left the phone.
///
/// The list shows this as a meta label. It is deliberately derived from the local mirror: the
/// technician must be able to tell "already sent" from "still a draft" on site, including while
/// offline. A ticket with no report has no label at all.
enum TicketReportState {
  draft('Rapportino in bozza'),
  sent('Rapportino inviato');

  const TicketReportState(this.label);

  final String label;
}

/// Collapses every mirrored report of a ticket to the state of its most recently touched one.
///
/// A newer draft wins over an older sent report: the technician has started a fresh rapportino for
/// the same ticket, and that is the work still open. An empty ticket id (a report not born from a
/// ticket) contributes nothing.
Map<String, TicketReportState> ticketReportStatesFor(
  Iterable<({String ticketId, String stato, DateTime updatedAt})> rows,
) {
  final latest = <String, ({String stato, DateTime updatedAt})>{};
  for (final row in rows) {
    if (row.ticketId.isEmpty) continue;
    final previous = latest[row.ticketId];
    if (previous == null || row.updatedAt.isAfter(previous.updatedAt)) {
      latest[row.ticketId] = (stato: row.stato, updatedAt: row.updatedAt);
    }
  }
  return latest.map(
    (ticketId, row) =>
        MapEntry(ticketId, row.stato == 'Bozza' ? TicketReportState.draft : TicketReportState.sent),
  );
}
