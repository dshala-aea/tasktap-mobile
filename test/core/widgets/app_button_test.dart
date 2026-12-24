import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tasktap_mobile/core/theme/app_colors.dart';
import 'package:tasktap_mobile/core/theme/app_rack.dart';
import 'package:tasktap_mobile/core/widgets/app_button.dart';

Widget _wrap(Widget child) => MaterialApp(home: Scaffold(body: child));

void main() {
  group('AppButton variants', () {
    testWidgets('primary renders and is tappable', (tester) async {
      var tapped = false;
      await tester.pumpWidget(_wrap(AppButton(label: 'Salva', onPressed: () => tapped = true)));
      expect(find.text('Salva'), findsOneWidget);
      await tester.tap(find.text('Salva'));
      expect(tapped, isTrue);
    });

    testWidgets('primary variant has no gradient fill', (tester) async {
      await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: AppButton(label: 'Salva', onPressed: () {}))),
      );

      final decoratedBox = tester.widget<DecoratedBox>(find.byType(DecoratedBox).first);
      final decoration = decoratedBox.decoration as BoxDecoration;
      expect(decoration.gradient, isNull);
      expect(decoration.color, AppColors.Y);
    });

    testWidgets('secondary variant renders', (tester) async {
      await tester.pumpWidget(_wrap(AppButton.secondary(label: 'Annulla', onPressed: () {})));
      expect(find.text('Annulla'), findsOneWidget);
      // BG3 background
      final container = tester.widget<DecoratedBox>(
        find.descendant(of: find.byType(AppButton), matching: find.byType(DecoratedBox)).first,
      );
      final box = container.decoration as BoxDecoration;
      expect(box.color, equals(AppColors.BG3));
    });

    testWidgets('dark variant has DARK background', (tester) async {
      await tester.pumpWidget(_wrap(AppButton.dark(label: 'Dark', onPressed: () {})));
      final container = tester.widget<DecoratedBox>(
        find.descendant(of: find.byType(AppButton), matching: find.byType(DecoratedBox)).first,
      );
      final box = container.decoration as BoxDecoration;
      expect(box.color, equals(AppColors.DARK));
    });

    testWidgets('ghost variant renders without background colour', (tester) async {
      await tester.pumpWidget(_wrap(AppButton.ghost(label: 'Salta', onPressed: () {})));
      expect(find.text('Salta'), findsOneWidget);
      final container = tester.widget<DecoratedBox>(
        find.descendant(of: find.byType(AppButton), matching: find.byType(DecoratedBox)).first,
      );
      final box = container.decoration as BoxDecoration;
      expect(box.color, equals(Colors.transparent));
    });

    testWidgets('danger variant has REDSOFT background', (tester) async {
      await tester.pumpWidget(_wrap(AppButton.danger(label: 'Elimina', onPressed: () {})));
      final container = tester.widget<DecoratedBox>(
        find.descendant(of: find.byType(AppButton), matching: find.byType(DecoratedBox)).first,
      );
      final box = container.decoration as BoxDecoration;
      expect(box.color, equals(AppColors.REDSOFT));
    });
  });

  group('AppButton sizes', () {
    testWidgets('lg size renders label', (tester) async {
      await tester.pumpWidget(
        _wrap(AppButton(label: 'Large', onPressed: () {}, size: AppButtonSize.lg)),
      );
      expect(find.text('Large'), findsOneWidget);
    });

    testWidgets('md size renders label', (tester) async {
      await tester.pumpWidget(
        _wrap(AppButton(label: 'Medium', onPressed: () {}, size: AppButtonSize.md)),
      );
      expect(find.text('Medium'), findsOneWidget);
    });

    testWidgets('sm size renders label', (tester) async {
      await tester.pumpWidget(
        _wrap(AppButton(label: 'Small', onPressed: () {}, size: AppButtonSize.sm)),
      );
      expect(find.text('Small'), findsOneWidget);
    });
  });

  group('AppButton options', () {
    testWidgets('icon appears when provided', (tester) async {
      await tester.pumpWidget(
        _wrap(
          AppButton(label: 'Con icona', onPressed: () {}, icon: const Icon(Icons.add, size: 16)),
        ),
      );
      expect(find.byIcon(Icons.add), findsOneWidget);
      expect(find.text('Con icona'), findsOneWidget);
    });

    testWidgets('fullWidth wraps in SizedBox.expand', (tester) async {
      await tester.pumpWidget(_wrap(AppButton(label: 'Full', onPressed: () {}, fullWidth: true)));
      expect(find.byType(SizedBox), findsWidgets);
    });

    testWidgets('isLoading shows CircularProgressIndicator', (tester) async {
      await tester.pumpWidget(_wrap(AppButton(label: 'Loading', isLoading: true)));
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
    });

    testWidgets('disabled (onPressed null) still renders', (tester) async {
      await tester.pumpWidget(_wrap(const AppButton(label: 'Disabled')));
      expect(find.text('Disabled'), findsOneWidget);
    });

    testWidgets('md/lg minimum touch target is at least 44pt', (tester) async {
      for (final size in [AppButtonSize.md, AppButtonSize.lg]) {
        await tester.pumpWidget(
          _wrap(AppButton(label: 'X', onPressed: () {}, size: size, fullWidth: false)),
        );
        final constraints = tester.widget<ConstrainedBox>(
          find.descendant(of: find.byType(AppButton), matching: find.byType(ConstrainedBox)).first,
        );
        expect(constraints.constraints.minHeight, greaterThanOrEqualTo(44));
        expect(constraints.constraints.minWidth, greaterThanOrEqualTo(44));
      }
    });

    testWidgets('sm draws a compact key inside a 44pt touch area', (tester) async {
      var taps = 0;
      await tester.pumpWidget(
        _wrap(
          Column(
            children: [
              AppButton(
                label: 'X',
                onPressed: () => taps++,
                size: AppButtonSize.sm,
                fullWidth: false,
              ),
            ],
          ),
        ),
      );
      final button = tester.getRect(find.byType(AppButton));
      final key = tester.getRect(
        find.descendant(of: find.byType(AppButton), matching: find.byType(DecoratedBox)).first,
      );
      expect(button.height, 44);
      expect(button.width, greaterThanOrEqualTo(44));
      expect(key.height, 32);

      // Above and below the drawn key still presses it, once.
      await tester.tapAt(Offset(button.center.dx, button.top + 2));
      await tester.tapAt(Offset(button.center.dx, button.bottom - 2));
      await tester.tapAt(button.center);
      expect(taps, 3);
    });

    testWidgets('a full-width sm key stays full width', (tester) async {
      await tester.pumpWidget(
        _wrap(AppButton(label: 'X', onPressed: () {}, size: AppButtonSize.sm)),
      );
      final key = tester.getSize(
        find.descendant(of: find.byType(AppButton), matching: find.byType(DecoratedBox)).first,
      );
      expect(key.width, tester.getSize(find.byType(Scaffold)).width);
    });

    testWidgets('sm label is 12pt and every size uses the 2px corner', (tester) async {
      await tester.pumpWidget(
        _wrap(AppButton(label: 'Piccolo', onPressed: () {}, size: AppButtonSize.sm)),
      );
      expect(tester.widget<Text>(find.text('Piccolo')).style!.fontSize, 12);

      for (final size in AppButtonSize.values) {
        await tester.pumpWidget(_wrap(AppButton(label: 'X', onPressed: () {}, size: size)));
        final box = tester.widget<DecoratedBox>(
          find.descendant(of: find.byType(AppButton), matching: find.byType(DecoratedBox)).first,
        );
        expect((box.decoration as BoxDecoration).borderRadius, AppRack.freeShape);
      }
    });

    testWidgets('backward-compat: AppButton.danger named constructor', (tester) async {
      var tapped = false;
      await tester.pumpWidget(
        _wrap(
          AppButton.danger(
            label: 'Disconnetti',
            icon: const Icon(Icons.logout, size: 18),
            onPressed: () => tapped = true,
          ),
        ),
      );
      expect(find.text('Disconnetti'), findsOneWidget);
      expect(find.byIcon(Icons.logout), findsOneWidget);
      await tester.tap(find.text('Disconnetti'));
      expect(tapped, isTrue);
    });
  });
}
