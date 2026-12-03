import 'package:flutter/material.dart';
import 'package:tasktap_mobile/core/i18n/domain_lexicon.dart';
import 'package:tasktap_mobile/l10n/app_localizations.dart';

/// A [MaterialApp] with the Italian localization delegates already wired, for widget tests of
/// localized screens. Wrap it in the test's own `ProviderScope`.
Widget localizedMaterialApp({
  required Widget home,
  List<NavigatorObserver> navigatorObservers = const [],
}) {
  return MaterialApp(
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    locale: const Locale('it'),
    navigatorObservers: navigatorObservers,
    home: home,
  );
}

/// The empty (Italian-default) domain lexicon, for a test's `ProviderScope(overrides: [...])`.
final domainLexiconTestOverride = domainLexiconAsyncProvider.overrideWith(
  (ref) async => const <String, DomainTerm>{},
);
