// dart format width=100
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../features/magazzino/magazzino_providers.dart';
import '../sync/sync_service.dart' show syncProvider;

/// Debounces `StockChanged` nudges into one giacenze/movimenti refresh (EPIC 25 M0-8).
///
/// A receipt can carry many lines, and one line can move through several warehouses; a burst of
/// events must not become a burst of API calls. Same shape as `WorkLogRefreshCoordinator`: the
/// signal only says "re-read", never carries the new quantity, so the endpoint stays the source
/// of truth.
class StockRefreshCoordinator {
  StockRefreshCoordinator(this._ref, {this.debounce = const Duration(seconds: 1)});

  final Ref _ref;
  final Duration debounce;

  Timer? _timer;

  void requestRefresh() {
    _timer?.cancel();
    _timer = Timer(debounce, refreshNow);
  }

  void refreshNow() {
    _timer?.cancel();
    _timer = null;
    _ref.invalidate(giacenzeProvider);
    _ref.invalidate(movimentiProvider);
    // Reuses the existing mirror-sync path; the next payload carries the new quantities.
    _ref.read(syncProvider.notifier).performSync();
  }

  void dispose() {
    _timer?.cancel();
    _timer = null;
  }
}

final stockRefreshCoordinatorProvider = Provider<StockRefreshCoordinator>((ref) {
  final coordinator = StockRefreshCoordinator(ref);
  ref.onDispose(coordinator.dispose);
  return coordinator;
});
