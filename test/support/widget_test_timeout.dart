import 'package:flutter_test/flutter_test.dart';

/// Makes a widget test that hangs fail after two minutes.
///
/// The framework default is TEN MINUTES per widget test. One failed expectation is enough to spend
/// it: the test body stops before it unmounts the screen, and the `db.close()` in `tearDown` then
/// waits on Drift streams whose timers belong to the fake clock that just stopped. A dozen of those
/// cancelled the whole CI job at its limit, hiding every other result. No healthy test here comes
/// close to two minutes.
///
/// Only the framework default is lowered: a limit someone set on purpose (a longer one for a slow
/// file, a shorter one, or none while debugging) stays as it is.
///
/// Called by every `flutter_test_config.dart`: Flutter runs only the one nearest to the test.
void limitWidgetTests({Duration limit = const Duration(minutes: 2)}) {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  if (binding is AutomatedTestWidgetsFlutterBinding &&
      binding.defaultTestTimeout.duration == const Duration(minutes: 10)) {
    binding.defaultTestTimeout = Timeout(limit);
  }
}
