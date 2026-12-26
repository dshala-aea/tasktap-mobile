import 'package:flutter_test/flutter_test.dart';

/// Makes a widget test that hangs fail after two minutes.
///
/// The framework default is TEN MINUTES per widget test. One failed expectation is enough to spend
/// it: the test body stops before it unmounts the screen, and the `db.close()` in `tearDown` then
/// waits on Drift streams whose timers belong to the fake clock that just stopped. A dozen of those
/// cancelled the whole CI job at its limit, hiding every other result. No healthy test here comes
/// close to two minutes.
///
/// Called by every `flutter_test_config.dart`: Flutter runs only the one nearest to the test.
void limitWidgetTests({Duration limit = const Duration(minutes: 2)}) {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  if (binding is AutomatedTestWidgetsFlutterBinding) {
    binding.defaultTestTimeout = Timeout(limit);
  }
}
