import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tasktap_mobile/core/icons/app_lucide_icons.dart';
import 'package:tasktap_mobile/core/theme/app_theme.dart';
import 'package:tasktap_mobile/core/widgets/app_fab.dart';
import 'package:tasktap_mobile/core/widgets/app_tabs.dart';
import 'package:tasktap_mobile/core/widgets/detail/detail_hero.dart';
import 'package:tasktap_mobile/core/widgets/list/list_shell.dart';
import 'package:tasktap_mobile/core/widgets/quick_action.dart';

Widget _app(Widget child) => MaterialApp(
  theme: buildAppTheme(brightness: Brightness.light),
  home: Scaffold(body: SingleChildScrollView(child: child)),
);

/// DESIGN.md: labels are 11 to 14, running text 12 and up on a secondary line.
void main() {
  double size(WidgetTester tester, String text) =>
      tester.widget<Text>(find.text(text)).style!.fontSize!;

  testWidgets('header action, tab count and quick action are at least 11', (tester) async {
    await tester.pumpWidget(
      _app(
        Column(
          children: [
            ListHeaderAction(label: 'Nuovo', onPressed: () {}),
            AppTabs(
              tabs: const [AppTab(label: 'Tutti', count: 7)],
              selectedIndex: 0,
              onSelected: (_) {},
            ),
            const QuickAction(icon: LucideIcons.plus, label: 'Scansiona'),
          ],
        ),
      ),
    );

    expect(size(tester, 'NUOVO'), 11);
    expect(size(tester, '7'), 11);
    expect(size(tester, 'Scansiona'), 11);
  });

  testWidgets('operational hero labels are 11 and its lines 12', (tester) async {
    await tester.pumpWidget(
      _app(
        const DetailHero(
          data: DetailHeroData(
            variant: DetailHeroVariant.operational,
            title: 'Titolo',
            kicker: 'Ticket 1',
            kickerContext: 'Oggi',
            subtitle: 'Sottotitolo',
            status: DetailStatus(label: 'Aperto'),
          ),
        ),
      ),
    );

    expect(size(tester, 'TICKET 1'), 11);
    expect(size(tester, 'OGGI'), 11);
    expect(size(tester, 'APERTO'), 11);
    expect(size(tester, 'Sottotitolo'), 12);
  });

  testWidgets('summary hero kind is 11 and its subtitle 12', (tester) async {
    await tester.pumpWidget(
      _app(
        const DetailHero(
          data: DetailHeroData(
            variant: DetailHeroVariant.summary,
            title: 'Rossi',
            kind: 'Cliente',
            subtitle: 'Milano',
            status: DetailStatus(label: 'Attivo'),
          ),
        ),
      ),
    );

    expect(size(tester, 'CLIENTE'), 11);
    expect(size(tester, 'Milano'), 12);
  });

  testWidgets('the fab is flat', (tester) async {
    await tester.pumpWidget(_app(AppFab(onPressed: () {})));

    final disc = tester.widget<Container>(
      find.descendant(of: find.byType(AppFab), matching: find.byType(Container)),
    );
    expect((disc.decoration! as BoxDecoration).boxShadow, isNull);
  });
}
