import 'package:tasktap_mobile/core/time/business_time.dart';

/// [instant] the way the server writes a site visit's times: a day plus a Rome wall-clock time, not
/// an instant. A fake that echoes the instant back answers a different time of day on any device
/// that is not in Rome, and the app then rightly takes it for a visit closed by someone else.
DateTime serverTimeLabel(DateTime instant) {
  final (day, timeOfDay) = BusinessTime.fallback().legacyLabelOf(instant);
  return day.add(timeOfDay);
}
