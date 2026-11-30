// dart format width=100

/// The draft a technician creates for one day of a ticket's planning.
///
/// The day is a real `Schedule` row — for a multi-day block, one of its occupancy rows — so the
/// report can carry that `scheduleId` and the office sees which day the work belongs to. Kept as a
/// plain mapping, away from widgets and the database, so the linkage is testable without a device.
typedef ScheduleReportDraft = ({
  String title,
  String? scheduleId,
  String? ticketId,
  String? customerId,
  String locationId,
  String? tenantId,
});

ScheduleReportDraft scheduleReportDraft({
  required String ticketTitle,
  required String ticketId,
  required String ticketCustomerId,
  required String ticketLocationId,
  required String ticketTenantId,
  required String scheduleId,
  required String scheduleLocationId,
  required String scheduleDayLabel,
}) {
  return (
    title: '$ticketTitle — $scheduleDayLabel',
    scheduleId: scheduleId,
    ticketId: ticketId,
    customerId: ticketCustomerId,
    locationId: scheduleLocationId.isNotEmpty ? scheduleLocationId : ticketLocationId,
    tenantId: ticketTenantId,
  );
}
