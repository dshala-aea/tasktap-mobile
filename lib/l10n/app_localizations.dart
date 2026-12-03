import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:intl/intl.dart' as intl;

import 'app_localizations_it.dart';

// ignore_for_file: type=lint

/// Callers can lookup localized strings with an instance of AppLocalizations
/// returned by `AppLocalizations.of(context)`.
///
/// Applications need to include `AppLocalizations.delegate()` in their app's
/// `localizationDelegates` list, and the locales they support in the app's
/// `supportedLocales` list. For example:
///
/// ```dart
/// import 'l10n/app_localizations.dart';
///
/// return MaterialApp(
///   localizationsDelegates: AppLocalizations.localizationsDelegates,
///   supportedLocales: AppLocalizations.supportedLocales,
///   home: MyApplicationHome(),
/// );
/// ```
///
/// ## Update pubspec.yaml
///
/// Please make sure to update your pubspec.yaml to include the following
/// packages:
///
/// ```yaml
/// dependencies:
///   # Internationalization support.
///   flutter_localizations:
///     sdk: flutter
///   intl: any # Use the pinned version from flutter_localizations
///
///   # Rest of dependencies
/// ```
///
/// ## iOS Applications
///
/// iOS applications define key application metadata, including supported
/// locales, in an Info.plist file that is built into the application bundle.
/// To configure the locales supported by your app, you’ll need to edit this
/// file.
///
/// First, open your project’s ios/Runner.xcworkspace Xcode workspace file.
/// Then, in the Project Navigator, open the Info.plist file under the Runner
/// project’s Runner folder.
///
/// Next, select the Information Property List item, select Add Item from the
/// Editor menu, then select Localizations from the pop-up menu.
///
/// Select and expand the newly-created Localizations item then, for each
/// locale your application supports, add a new item and select the locale
/// you wish to add from the pop-up menu in the Value field. This list should
/// be consistent with the languages listed in the AppLocalizations.supportedLocales
/// property.
abstract class AppLocalizations {
  AppLocalizations(String locale)
    : localeName = intl.Intl.canonicalizedLocale(locale.toString());

  final String localeName;

  static AppLocalizations? of(BuildContext context) {
    return Localizations.of<AppLocalizations>(context, AppLocalizations);
  }

  static const LocalizationsDelegate<AppLocalizations> delegate =
      _AppLocalizationsDelegate();

  /// A list of this localizations delegate along with the default localizations
  /// delegates.
  ///
  /// Returns a list of localizations delegates containing this delegate along with
  /// GlobalMaterialLocalizations.delegate, GlobalCupertinoLocalizations.delegate,
  /// and GlobalWidgetsLocalizations.delegate.
  ///
  /// Additional delegates can be added by appending to this list in
  /// MaterialApp. This list does not have to be used at all if a custom list
  /// of delegates is preferred or required.
  static const List<LocalizationsDelegate<dynamic>> localizationsDelegates =
      <LocalizationsDelegate<dynamic>>[
        delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
      ];

  /// A list of this localizations delegate's supported locales.
  static const List<Locale> supportedLocales = <Locale>[Locale('it')];

  /// No description provided for @navInterventi.
  ///
  /// In it, this message translates to:
  /// **'{interventi}'**
  String navInterventi(String interventi);

  /// No description provided for @navClienti.
  ///
  /// In it, this message translates to:
  /// **'{clienti}'**
  String navClienti(String clienti);

  /// No description provided for @navSedi.
  ///
  /// In it, this message translates to:
  /// **'{sedi}'**
  String navSedi(String sedi);

  /// No description provided for @navCantieri.
  ///
  /// In it, this message translates to:
  /// **'{cantieri}'**
  String navCantieri(String cantieri);

  /// No description provided for @navAsset.
  ///
  /// In it, this message translates to:
  /// **'{asset}'**
  String navAsset(String asset);

  /// No description provided for @navMagazzino.
  ///
  /// In it, this message translates to:
  /// **'{magazzino}'**
  String navMagazzino(String magazzino);

  /// No description provided for @navContratti.
  ///
  /// In it, this message translates to:
  /// **'{contratti}'**
  String navContratti(String contratti);

  /// No description provided for @navSquadre.
  ///
  /// In it, this message translates to:
  /// **'{squadre}'**
  String navSquadre(String squadre);

  /// No description provided for @navPianificazioni.
  ///
  /// In it, this message translates to:
  /// **'{pianificazioni}'**
  String navPianificazioni(String pianificazioni);

  /// No description provided for @navFeriePermessi.
  ///
  /// In it, this message translates to:
  /// **'{ferie}'**
  String navFeriePermessi(String ferie);

  /// No description provided for @navSmartWorking.
  ///
  /// In it, this message translates to:
  /// **'Smart working'**
  String get navSmartWorking;

  /// No description provided for @navTrasferta.
  ///
  /// In it, this message translates to:
  /// **'Trasferta'**
  String get navTrasferta;

  /// No description provided for @navApprovazioni.
  ///
  /// In it, this message translates to:
  /// **'Approvazioni'**
  String get navApprovazioni;

  /// No description provided for @navDashboard.
  ///
  /// In it, this message translates to:
  /// **'Dashboard'**
  String get navDashboard;

  /// No description provided for @navReports.
  ///
  /// In it, this message translates to:
  /// **'Reports'**
  String get navReports;

  /// No description provided for @navCalendario.
  ///
  /// In it, this message translates to:
  /// **'Calendario'**
  String get navCalendario;

  /// No description provided for @navAltro.
  ///
  /// In it, this message translates to:
  /// **'Altro'**
  String get navAltro;
}

class _AppLocalizationsDelegate
    extends LocalizationsDelegate<AppLocalizations> {
  const _AppLocalizationsDelegate();

  @override
  Future<AppLocalizations> load(Locale locale) {
    return SynchronousFuture<AppLocalizations>(lookupAppLocalizations(locale));
  }

  @override
  bool isSupported(Locale locale) =>
      <String>['it'].contains(locale.languageCode);

  @override
  bool shouldReload(_AppLocalizationsDelegate old) => false;
}

AppLocalizations lookupAppLocalizations(Locale locale) {
  // Lookup logic when only language code is specified.
  switch (locale.languageCode) {
    case 'it':
      return AppLocalizationsIt();
  }

  throw FlutterError(
    'AppLocalizations.delegate failed to load unsupported locale "$locale". This is likely '
    'an issue with the localizations generation tool. Please file an issue '
    'on GitHub with a reproducible sample app and the gen-l10n configuration '
    'that was used.',
  );
}
