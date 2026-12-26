import 'package:flutter_test/flutter_test.dart';

import 'widget_test_timeout.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized() as AutomatedTestWidgetsFlutterBinding;
  late Timeout before;
  setUp(() => before = binding.defaultTestTimeout);
  tearDown(() => binding.defaultTestTimeout = before);

  test('the framework default is lowered to two minutes', () {
    binding.defaultTestTimeout = const Timeout(Duration(minutes: 10));
    limitWidgetTests();
    expect(binding.defaultTestTimeout.duration, const Duration(minutes: 2));
  });

  test('a limit set on purpose is left alone', () {
    for (final chosen in [const Timeout(Duration(minutes: 15)), Timeout.none]) {
      binding.defaultTestTimeout = chosen;
      limitWidgetTests();
      expect(binding.defaultTestTimeout, chosen);
    }
  });
}
