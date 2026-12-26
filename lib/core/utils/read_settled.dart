import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;

/// Awaits a provider's future while keeping the provider listened to until it answers.
///
/// `ref.read(streamProvider.future)` subscribes and unsubscribes in the same call. Since Riverpod 3
/// a [StreamProvider] nobody listens to is PAUSED (and an `autoDispose` one is disposed), so when
/// no widget on screen watches it the first event never arrives: the future stays pending forever,
/// or fails with a `ProviderDisposedException`. Either way the tap that awaited it does nothing.
///
/// Use this for every one-shot read of a [StreamProvider]. A plain [FutureProvider] is not
/// affected: its future completes whether or not anyone listens.
extension ReadSettledContainer on ProviderContainer {
  Future<T> readSettled<T>(ProviderListenable<Future<T>> future) async {
    final subscription = listen<Future<T>>(future, (_, _) {});
    try {
      return await subscription.read();
    } finally {
      subscription.close();
    }
  }
}

/// [ReadSettledContainer] for a widget.
extension ReadSettled on WidgetRef {
  Future<T> readSettled<T>(ProviderListenable<Future<T>> future) =>
      ProviderScope.containerOf(context, listen: false).readSettled(future);
}
