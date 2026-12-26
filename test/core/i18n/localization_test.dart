import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tasktap_mobile/l10n/app_localizations.dart';

void main() {
  testWidgets('AppLocalizations resolves the Italian nav labels', (tester) async {
    late AppLocalizations l10n;

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('it'),
        home: Builder(
          builder: (context) {
            l10n = AppLocalizations.of(context)!;
            return const SizedBox.shrink();
          },
        ),
      ),
    );

    // The nouns come from the domain lexicon (a tenant may rename them), so they are arguments.
    expect(l10n.navInterventi('Interventi'), 'Interventi');
    expect(l10n.navFeriePermessi('Ferie e Permessi'), 'Ferie e Permessi');
  });
}
