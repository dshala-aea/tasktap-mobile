import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tasktap_mobile/core/theme/app_motion.dart';

void main() {
  testWidgets('normal motion uses the standard tokens', (tester) async {
    late Duration duration;
    late Curve curve;

    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(),
        child: Builder(
          builder: (context) {
            duration = AppMotion.duration(context, AppMotion.base);
            curve = AppMotion.curve(context, AppMotion.standard);
            return const SizedBox();
          },
        ),
      ),
    );

    expect(duration, AppMotion.base);
    expect(curve, AppMotion.standard);
  });

  testWidgets('reduced motion collapses duration and curve', (tester) async {
    late Duration duration;
    late Curve curve;

    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: Builder(
          builder: (context) {
            duration = AppMotion.duration(context, AppMotion.base);
            curve = AppMotion.curve(context, AppMotion.standard);
            return const SizedBox();
          },
        ),
      ),
    );

    expect(duration, Duration.zero);
    expect(curve, Curves.linear);
  });
}
