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

  /// No description provided for @ddtInIngresso.
  ///
  /// In it, this message translates to:
  /// **'DDT in ingresso'**
  String get ddtInIngresso;

  /// No description provided for @ddtOrdineLabel.
  ///
  /// In it, this message translates to:
  /// **'Ordine di acquisto (opzionale)'**
  String get ddtOrdineLabel;

  /// No description provided for @ddtOrdineNessuno.
  ///
  /// In it, this message translates to:
  /// **'Nessun ordine'**
  String get ddtOrdineNessuno;

  /// No description provided for @ddtOrdineCerca.
  ///
  /// In it, this message translates to:
  /// **'Cerca per numero o fornitore'**
  String get ddtOrdineCerca;

  /// No description provided for @ddtOrdineVuoto.
  ///
  /// In it, this message translates to:
  /// **'Nessun ordine aperto disponibile.'**
  String get ddtOrdineVuoto;

  /// No description provided for @ddtOrdineChiuso.
  ///
  /// In it, this message translates to:
  /// **'L\'ordine scelto è stato chiuso: il DDT viene inviato senza ordine.'**
  String get ddtOrdineChiuso;

  /// No description provided for @ddtOrdineChiusoErrore.
  ///
  /// In it, this message translates to:
  /// **'L\'ordine scelto è stato chiuso ed è stato rimosso dal DDT. {errore}'**
  String ddtOrdineChiusoErrore(String errore);

  /// No description provided for @ddtOrdineData.
  ///
  /// In it, this message translates to:
  /// **'Ordine del {data}'**
  String ddtOrdineData(String data);

  /// No description provided for @ddtOrdineConsegna.
  ///
  /// In it, this message translates to:
  /// **'Consegna prevista {data}'**
  String ddtOrdineConsegna(String data);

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

  /// No description provided for @ticketListTitle.
  ///
  /// In it, this message translates to:
  /// **'Intervento'**
  String get ticketListTitle;

  /// No description provided for @ticketListSubtitle.
  ///
  /// In it, this message translates to:
  /// **'Il lavoro aperto adesso, non l’archivio degli {interventi}.'**
  String ticketListSubtitle(String interventi);

  /// No description provided for @ticketListSearchHint.
  ///
  /// In it, this message translates to:
  /// **'Cerca interventi, {cliente}, {sede}, numero o descrizione…'**
  String ticketListSearchHint(String cliente, String sede);

  /// No description provided for @ticketListNew.
  ///
  /// In it, this message translates to:
  /// **'Nuovo'**
  String get ticketListNew;

  /// No description provided for @ticketListChipAll.
  ///
  /// In it, this message translates to:
  /// **'Tutti'**
  String get ticketListChipAll;

  /// No description provided for @ticketListChipToday.
  ///
  /// In it, this message translates to:
  /// **'Oggi'**
  String get ticketListChipToday;

  /// No description provided for @ticketListChipInProgress.
  ///
  /// In it, this message translates to:
  /// **'In corso'**
  String get ticketListChipInProgress;

  /// No description provided for @ticketListChipWaiting.
  ///
  /// In it, this message translates to:
  /// **'In attesa'**
  String get ticketListChipWaiting;

  /// No description provided for @ticketListChipClosed.
  ///
  /// In it, this message translates to:
  /// **'Chiusi'**
  String get ticketListChipClosed;

  /// No description provided for @ticketListPendingGroup.
  ///
  /// In it, this message translates to:
  /// **'In sospeso'**
  String get ticketListPendingGroup;

  /// No description provided for @ticketListEmptyTitle.
  ///
  /// In it, this message translates to:
  /// **'Nessun intervento'**
  String get ticketListEmptyTitle;

  /// No description provided for @ticketListEmptyBody.
  ///
  /// In it, this message translates to:
  /// **'Non ci sono interventi da mostrare.'**
  String get ticketListEmptyBody;

  /// No description provided for @ticketListNotDownloadedTitle.
  ///
  /// In it, this message translates to:
  /// **'Interventi non ancora scaricati'**
  String get ticketListNotDownloadedTitle;

  /// No description provided for @ticketListNotDownloadedBody.
  ///
  /// In it, this message translates to:
  /// **'Questo telefono non ha ancora completato una sincronizzazione: gli interventi compariranno qui appena i dati saranno scaricati.'**
  String get ticketListNotDownloadedBody;

  /// No description provided for @ticketListNoResultsTitle.
  ///
  /// In it, this message translates to:
  /// **'Nessun risultato'**
  String get ticketListNoResultsTitle;

  /// No description provided for @ticketListNoResultsBody.
  ///
  /// In it, this message translates to:
  /// **'Nessun intervento corrisponde ai filtri scelti.'**
  String get ticketListNoResultsBody;

  /// No description provided for @ticketListUnavailableTitle.
  ///
  /// In it, this message translates to:
  /// **'Interventi non disponibili'**
  String get ticketListUnavailableTitle;

  /// No description provided for @ticketListUnavailableBody.
  ///
  /// In it, this message translates to:
  /// **'Non è stato possibile leggere gli interventi salvati su questo dispositivo.'**
  String get ticketListUnavailableBody;

  /// No description provided for @ticketListRetry.
  ///
  /// In it, this message translates to:
  /// **'Riprova'**
  String get ticketListRetry;

  /// No description provided for @ticketListSummaryTotal.
  ///
  /// In it, this message translates to:
  /// **'{count} interventi'**
  String ticketListSummaryTotal(int count);

  /// No description provided for @ticketListSummaryInProgress.
  ///
  /// In it, this message translates to:
  /// **'{count} in corso'**
  String ticketListSummaryInProgress(int count);

  /// No description provided for @ticketDetailScreenTitle.
  ///
  /// In it, this message translates to:
  /// **'Intervento'**
  String get ticketDetailScreenTitle;

  /// No description provided for @ticketDetailUnreadableTitle.
  ///
  /// In it, this message translates to:
  /// **'Intervento non leggibile'**
  String get ticketDetailUnreadableTitle;

  /// No description provided for @ticketDetailUnreadableReason.
  ///
  /// In it, this message translates to:
  /// **'I dati salvati sul telefono non si aprono. Torna indietro e riprova; se continua, sincronizza dalla Dashboard.'**
  String get ticketDetailUnreadableReason;

  /// No description provided for @ticketDetailNotFoundTitle.
  ///
  /// In it, this message translates to:
  /// **'Intervento non trovato'**
  String get ticketDetailNotFoundTitle;

  /// No description provided for @ticketDetailNotFoundReason.
  ///
  /// In it, this message translates to:
  /// **'Il ticket richiesto non è disponibile in cache.'**
  String get ticketDetailNotFoundReason;

  /// No description provided for @ticketDetailEdit.
  ///
  /// In it, this message translates to:
  /// **'Modifica'**
  String get ticketDetailEdit;

  /// No description provided for @ticketDetailAssign.
  ///
  /// In it, this message translates to:
  /// **'Assegna'**
  String get ticketDetailAssign;

  /// No description provided for @ticketDetailDelete.
  ///
  /// In it, this message translates to:
  /// **'Elimina'**
  String get ticketDetailDelete;

  /// No description provided for @ticketDetailSectionActivity.
  ///
  /// In it, this message translates to:
  /// **'Attività'**
  String get ticketDetailSectionActivity;

  /// No description provided for @ticketDetailSectionSummary.
  ///
  /// In it, this message translates to:
  /// **'Sintesi'**
  String get ticketDetailSectionSummary;

  /// No description provided for @ticketDetailSectionRelations.
  ///
  /// In it, this message translates to:
  /// **'Relazioni'**
  String get ticketDetailSectionRelations;

  /// No description provided for @ticketDetailSectionAttachments.
  ///
  /// In it, this message translates to:
  /// **'Allegati'**
  String get ticketDetailSectionAttachments;

  /// No description provided for @ticketDetailSectionDocsMap.
  ///
  /// In it, this message translates to:
  /// **'Documenti & mappa'**
  String get ticketDetailSectionDocsMap;

  /// No description provided for @ticketDetailOpen.
  ///
  /// In it, this message translates to:
  /// **'Apri'**
  String get ticketDetailOpen;

  /// No description provided for @ticketDetailUnassigned.
  ///
  /// In it, this message translates to:
  /// **'Non assegnato'**
  String get ticketDetailUnassigned;

  /// No description provided for @ticketDetailAssignedTo.
  ///
  /// In it, this message translates to:
  /// **'Assegnato a {name}'**
  String ticketDetailAssignedTo(String name);

  /// No description provided for @ticketDetailTabOre.
  ///
  /// In it, this message translates to:
  /// **'Ore'**
  String get ticketDetailTabOre;

  /// No description provided for @ticketDetailTabHistory.
  ///
  /// In it, this message translates to:
  /// **'Storico'**
  String get ticketDetailTabHistory;

  /// No description provided for @ticketDetailTabDetails.
  ///
  /// In it, this message translates to:
  /// **'Dettagli'**
  String get ticketDetailTabDetails;

  /// No description provided for @ticketDetailTabNeeds.
  ///
  /// In it, this message translates to:
  /// **'Fabbisogno'**
  String get ticketDetailTabNeeds;

  /// No description provided for @ticketDetailTabReport.
  ///
  /// In it, this message translates to:
  /// **'Report'**
  String get ticketDetailTabReport;

  /// No description provided for @ticketGroupToday.
  ///
  /// In it, this message translates to:
  /// **'Oggi'**
  String get ticketGroupToday;

  /// No description provided for @ticketGroupInProgress.
  ///
  /// In it, this message translates to:
  /// **'In corso'**
  String get ticketGroupInProgress;

  /// No description provided for @ticketGroupOtherOpen.
  ///
  /// In it, this message translates to:
  /// **'Altri aperti'**
  String get ticketGroupOtherOpen;

  /// No description provided for @ticketGroupWaiting.
  ///
  /// In it, this message translates to:
  /// **'In attesa'**
  String get ticketGroupWaiting;

  /// No description provided for @ticketGroupClosed.
  ///
  /// In it, this message translates to:
  /// **'Chiusi'**
  String get ticketGroupClosed;

  /// No description provided for @pendingStatePending.
  ///
  /// In it, this message translates to:
  /// **'In sospeso'**
  String get pendingStatePending;

  /// No description provided for @pendingStateSubmitting.
  ///
  /// In it, this message translates to:
  /// **'Invio'**
  String get pendingStateSubmitting;

  /// No description provided for @pendingStateFix.
  ///
  /// In it, this message translates to:
  /// **'Da correggere'**
  String get pendingStateFix;

  /// No description provided for @pendingStateNotSent.
  ///
  /// In it, this message translates to:
  /// **'Non inviato'**
  String get pendingStateNotSent;

  /// No description provided for @pendingStateSent.
  ///
  /// In it, this message translates to:
  /// **'Inviato'**
  String get pendingStateSent;

  /// No description provided for @pendingSubtitlePending.
  ///
  /// In it, this message translates to:
  /// **'In attesa di connessione — verrà inviato automaticamente'**
  String get pendingSubtitlePending;

  /// No description provided for @pendingSubtitleSubmitting.
  ///
  /// In it, this message translates to:
  /// **'Invio in corso…'**
  String get pendingSubtitleSubmitting;

  /// No description provided for @pendingSubtitleRepair.
  ///
  /// In it, this message translates to:
  /// **'Un riferimento non è più valido: correggi il ticket per inviarlo'**
  String get pendingSubtitleRepair;

  /// No description provided for @pendingSubtitleSent.
  ///
  /// In it, this message translates to:
  /// **'Inviato'**
  String get pendingSubtitleSent;

  /// No description provided for @pendingActionFix.
  ///
  /// In it, this message translates to:
  /// **'Correggi'**
  String get pendingActionFix;

  /// No description provided for @pendingActionRetry.
  ///
  /// In it, this message translates to:
  /// **'Riprova'**
  String get pendingActionRetry;

  /// No description provided for @pendingActionDelete.
  ///
  /// In it, this message translates to:
  /// **'Elimina'**
  String get pendingActionDelete;

  /// No description provided for @pendingDeleteTitle.
  ///
  /// In it, this message translates to:
  /// **'Eliminare l\'intervento?'**
  String get pendingDeleteTitle;

  /// No description provided for @pendingDeletedToast.
  ///
  /// In it, this message translates to:
  /// **'Intervento eliminato'**
  String get pendingDeletedToast;

  /// No description provided for @pendingSubtitleFailed.
  ///
  /// In it, this message translates to:
  /// **'Invio non riuscito: {error}'**
  String pendingSubtitleFailed(String error);

  /// No description provided for @pendingDeleteMessage.
  ///
  /// In it, this message translates to:
  /// **'\"{title}\" verrà eliminato definitivamente da questo dispositivo.'**
  String pendingDeleteMessage(String title);

  /// No description provided for @newTicketRepairTitle.
  ///
  /// In it, this message translates to:
  /// **'Correggi intervento'**
  String get newTicketRepairTitle;

  /// No description provided for @newTicketTitle.
  ///
  /// In it, this message translates to:
  /// **'Nuovo intervento'**
  String get newTicketTitle;

  /// No description provided for @newTicketSubmitRepair.
  ///
  /// In it, this message translates to:
  /// **'Salva correzione'**
  String get newTicketSubmitRepair;

  /// No description provided for @newTicketSubmit.
  ///
  /// In it, this message translates to:
  /// **'Crea intervento'**
  String get newTicketSubmit;

  /// No description provided for @commonBack.
  ///
  /// In it, this message translates to:
  /// **'Indietro'**
  String get commonBack;

  /// No description provided for @commonNext.
  ///
  /// In it, this message translates to:
  /// **'Avanti'**
  String get commonNext;

  /// No description provided for @editTicketTitle.
  ///
  /// In it, this message translates to:
  /// **'Modifica intervento'**
  String get editTicketTitle;

  /// No description provided for @commonSaving.
  ///
  /// In it, this message translates to:
  /// **'Salvataggio…'**
  String get commonSaving;

  /// No description provided for @commonSave.
  ///
  /// In it, this message translates to:
  /// **'Salva'**
  String get commonSave;

  /// No description provided for @filterTitle.
  ///
  /// In it, this message translates to:
  /// **'Filtri'**
  String get filterTitle;

  /// No description provided for @filterSubtitle.
  ///
  /// In it, this message translates to:
  /// **'Restringi per stato, contesto e periodo. Nessun identificativo interno.'**
  String get filterSubtitle;

  /// No description provided for @filterStatus.
  ///
  /// In it, this message translates to:
  /// **'Stato'**
  String get filterStatus;

  /// No description provided for @filterPriority.
  ///
  /// In it, this message translates to:
  /// **'Priorità'**
  String get filterPriority;

  /// No description provided for @filterAllPriorities.
  ///
  /// In it, this message translates to:
  /// **'Tutte le priorità'**
  String get filterAllPriorities;

  /// No description provided for @filterPeriod.
  ///
  /// In it, this message translates to:
  /// **'Periodo'**
  String get filterPeriod;

  /// No description provided for @filterFrom.
  ///
  /// In it, this message translates to:
  /// **'Da'**
  String get filterFrom;

  /// No description provided for @filterTo.
  ///
  /// In it, this message translates to:
  /// **'A'**
  String get filterTo;

  /// No description provided for @filterOnlyMine.
  ///
  /// In it, this message translates to:
  /// **'Solo i miei interventi'**
  String get filterOnlyMine;

  /// No description provided for @filterOnlyMineUnavailable.
  ///
  /// In it, this message translates to:
  /// **'Disponibile dopo la prima sincronizzazione'**
  String get filterOnlyMineUnavailable;

  /// No description provided for @filterReset.
  ///
  /// In it, this message translates to:
  /// **'Azzera'**
  String get filterReset;

  /// No description provided for @filterApply.
  ///
  /// In it, this message translates to:
  /// **'Applica'**
  String get filterApply;

  /// No description provided for @filterAny.
  ///
  /// In it, this message translates to:
  /// **'Qualsiasi'**
  String get filterAny;

  /// No description provided for @priorityLow.
  ///
  /// In it, this message translates to:
  /// **'Bassa'**
  String get priorityLow;

  /// No description provided for @priorityMedium.
  ///
  /// In it, this message translates to:
  /// **'Media'**
  String get priorityMedium;

  /// No description provided for @priorityHigh.
  ///
  /// In it, this message translates to:
  /// **'Alta'**
  String get priorityHigh;

  /// No description provided for @priorityUrgent.
  ///
  /// In it, this message translates to:
  /// **'Urgente'**
  String get priorityUrgent;

  /// No description provided for @filterAllCustomers.
  ///
  /// In it, this message translates to:
  /// **'Tutti i {clienti}'**
  String filterAllCustomers(String clienti);

  /// No description provided for @filterAllSites.
  ///
  /// In it, this message translates to:
  /// **'Tutte le {sedi}'**
  String filterAllSites(String sedi);

  /// No description provided for @filterAllTechnicians.
  ///
  /// In it, this message translates to:
  /// **'Tutti gli {tecnici}'**
  String filterAllTechnicians(String tecnici);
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
