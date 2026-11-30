// dart format width=100
import 'package:flutter_test/flutter_test.dart';
import 'package:tasktap_mobile/features/ticket/schedule_report_draft.dart';

void main() {
  test('links the draft to the schedule day and names the day in the title', () {
    final draft = scheduleReportDraft(
      ticketTitle: 'Caldaia',
      ticketId: 'ticket-1',
      ticketCustomerId: 'customer-1',
      ticketLocationId: 'ticket-location',
      ticketTenantId: 'tenant-1',
      scheduleId: 'schedule-day-2',
      scheduleLocationId: 'schedule-location',
      scheduleDayLabel: 'mer 12 nov',
    );

    expect(draft.scheduleId, 'schedule-day-2');
    expect(draft.ticketId, 'ticket-1');
    expect(draft.title, 'Caldaia — mer 12 nov');
    expect(draft.locationId, 'schedule-location');
  });

  test('falls back to the ticket sede when the schedule names none', () {
    final draft = scheduleReportDraft(
      ticketTitle: 'Caldaia',
      ticketId: 'ticket-1',
      ticketCustomerId: 'customer-1',
      ticketLocationId: 'ticket-location',
      ticketTenantId: 'tenant-1',
      scheduleId: 'schedule-day-2',
      scheduleLocationId: '',
      scheduleDayLabel: 'mer 12 nov',
    );

    expect(draft.locationId, 'ticket-location');
  });
}
