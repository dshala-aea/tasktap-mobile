// dart format width=100
import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/time/business_time.dart';
import '../../core/time/business_time_providers.dart' show businessTimeProvider;
import '../../core/time/work_time.dart' show formatHoursMinutes;
import '../local/app_database.dart';
import '../sync/sync_service.dart' show appDatabaseProvider;
import 'cantiere_session_repository.dart';
import 'cantiere_timbra_sync_service.dart' show cantiereSessionRepositoryProvider;

/// A site clock-out whose time was not used: somebody else had closed the visit first.
class SiteStopNotice {
  const SiteStopNotice({
    required this.id,
    required this.site,
    required this.day,
    required this.tappedAt,
    required this.serverEnd,
  });

  /// The clock-out's row.
  final String id;

  /// The site's name; null when this phone no longer has the site.
  final String? site;

  /// The Rome day of the tap, and its time of day ("HH:mm").
  final DateTime day;
  final String tappedAt;

  /// The end the server has ("HH:mm").
  final String serverEnd;
}

/// The notices the technician has not dismissed, oldest first. They live on the clock-outs' own
/// rows, which are already synced: nothing here waits to be sent, and a restart loses nothing.
class SiteStopNotices {
  SiteStopNotices(this._db, this._repo, this._businessTime);

  final AppDatabase _db;
  final ICantiereSessionRepository _repo;
  final BusinessTime _businessTime;

  Stream<List<SiteStopNotice>> watch() =>
      (_db.select(_db.cantierePunches)
            ..where((p) => p.overruledEnd.isNotNull() & p.isPendingSync.equals(false))
            ..orderBy([(p) => OrderingTerm.asc(p.eventTime)]))
          .watch()
          .asyncMap((stops) async => [for (final stop in stops) await _noticeOf(stop)]);

  Future<SiteStopNotice> _noticeOf(CantierePunche stop) async {
    // An 'uscita' leaves the site to the clock-in it ends.
    final siteId = stop.cantiereId ?? (await _repo.getOpenerOf(stop))?.cantiereId;
    final site = siteId == null
        ? null
        : await (_db.select(_db.cantieri)..where((c) => c.id.equals(siteId))).getSingleOrNull();
    final (day, time) = _businessTime.legacyLabelOf(stop.eventTime);
    return SiteStopNotice(
      id: stop.id,
      site: site?.name,
      day: day,
      tappedAt: formatHoursMinutes(time),
      serverEnd: stop.overruledEnd!,
    );
  }

  Future<void> dismiss(String id) =>
      (_db.update(_db.cantierePunches)..where((p) => p.id.equals(id))).write(
        const CantierePunchesCompanion(overruledEnd: Value(null)),
      );
}

final siteStopNoticesRepositoryProvider = Provider<SiteStopNotices>(
  (ref) => SiteStopNotices(
    ref.watch(appDatabaseProvider),
    ref.watch(cantiereSessionRepositoryProvider),
    ref.watch(businessTimeProvider),
  ),
);

final siteStopNoticesProvider = StreamProvider.autoDispose<List<SiteStopNotice>>(
  (ref) => ref.watch(siteStopNoticesRepositoryProvider).watch(),
);
