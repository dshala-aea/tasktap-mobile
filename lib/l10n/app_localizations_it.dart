// ignore: unused_import
import 'package:intl/intl.dart' as intl;

import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Italian (`it`).
class AppLocalizationsIt extends AppLocalizations {
  AppLocalizationsIt([String locale = 'it']) : super(locale);

  @override
  String navInterventi(String interventi) {
    return '$interventi';
  }

  @override
  String navClienti(String clienti) {
    return '$clienti';
  }

  @override
  String navSedi(String sedi) {
    return '$sedi';
  }

  @override
  String navCantieri(String cantieri) {
    return '$cantieri';
  }

  @override
  String navAsset(String asset) {
    return '$asset';
  }

  @override
  String navMagazzino(String magazzino) {
    return '$magazzino';
  }

  @override
  String navContratti(String contratti) {
    return '$contratti';
  }

  @override
  String navSquadre(String squadre) {
    return '$squadre';
  }

  @override
  String navPianificazioni(String pianificazioni) {
    return '$pianificazioni';
  }

  @override
  String navFeriePermessi(String ferie) {
    return '$ferie';
  }

  @override
  String get navSmartWorking => 'Smart working';

  @override
  String get navTrasferta => 'Trasferta';

  @override
  String get navApprovazioni => 'Approvazioni';

  @override
  String get navDashboard => 'Dashboard';

  @override
  String get navReports => 'Reports';

  @override
  String get navCalendario => 'Calendario';

  @override
  String get navAltro => 'Altro';
}
