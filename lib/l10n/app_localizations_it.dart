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

  @override
  String get ticketListTitle => 'Ticket';

  @override
  String ticketListSubtitle(String interventi) {
    return 'Il lavoro aperto adesso, non l’archivio degli $interventi.';
  }

  @override
  String ticketListSearchHint(String cliente, String sede) {
    return 'Cerca ticket, $cliente, $sede, numero o descrizione…';
  }

  @override
  String get ticketListNew => 'Nuovo';

  @override
  String get ticketListChipAll => 'Tutti';

  @override
  String get ticketListChipToday => 'Oggi';

  @override
  String get ticketListChipInProgress => 'In corso';

  @override
  String get ticketListChipWaiting => 'In attesa';

  @override
  String get ticketListChipClosed => 'Chiusi';

  @override
  String get ticketListPendingGroup => 'In sospeso';

  @override
  String get ticketListEmptyTitle => 'Nessun ticket';

  @override
  String get ticketListEmptyBody => 'Non ci sono ticket da mostrare.';

  @override
  String get ticketListNotDownloadedTitle => 'Ticket non ancora scaricati';

  @override
  String get ticketListNotDownloadedBody =>
      'Questo telefono non ha ancora completato una sincronizzazione: i ticket compariranno qui appena i dati saranno scaricati.';

  @override
  String get ticketListNoResultsTitle => 'Nessun risultato';

  @override
  String get ticketListNoResultsBody =>
      'Nessun ticket corrisponde ai filtri scelti.';

  @override
  String get ticketListUnavailableTitle => 'Ticket non disponibili';

  @override
  String get ticketListUnavailableBody =>
      'Non è stato possibile leggere i ticket salvati su questo dispositivo.';

  @override
  String get ticketListRetry => 'Riprova';

  @override
  String ticketListSummaryTotal(int count) {
    return '$count ticket';
  }

  @override
  String ticketListSummaryInProgress(int count) {
    return '$count in corso';
  }

  @override
  String get ticketDetailScreenTitle => 'Ticket';

  @override
  String get ticketDetailUnreadableTitle => 'Ticket non leggibile';

  @override
  String get ticketDetailUnreadableReason =>
      'I dati salvati sul telefono non si aprono. Torna indietro e riprova; se continua, sincronizza dalla Dashboard.';

  @override
  String get ticketDetailNotFoundTitle => 'Ticket non trovato';

  @override
  String get ticketDetailNotFoundReason =>
      'Il ticket richiesto non è disponibile in cache.';

  @override
  String get ticketDetailEdit => 'Modifica';

  @override
  String get ticketDetailAssign => 'Assegna';

  @override
  String get ticketDetailDelete => 'Elimina';

  @override
  String get ticketDetailSectionActivity => 'Attività';

  @override
  String get ticketDetailSectionSummary => 'Sintesi';

  @override
  String get ticketDetailSectionRelations => 'Relazioni';

  @override
  String get ticketDetailSectionAttachments => 'Allegati';

  @override
  String get ticketDetailSectionDocsMap => 'Documenti & mappa';

  @override
  String get ticketDetailOpen => 'Apri';

  @override
  String get ticketDetailUnassigned => 'Non assegnato';

  @override
  String ticketDetailAssignedTo(String name) {
    return 'Assegnato a $name';
  }

  @override
  String get ticketDetailTabOre => 'Ore';

  @override
  String get ticketDetailTabHistory => 'Storico';

  @override
  String get ticketDetailTabDetails => 'Dettagli';

  @override
  String get ticketDetailTabNeeds => 'Fabbisogno';

  @override
  String get ticketDetailTabReport => 'Report';

  @override
  String get ticketGroupToday => 'Oggi';

  @override
  String get ticketGroupInProgress => 'In corso';

  @override
  String get ticketGroupOtherOpen => 'Altri aperti';

  @override
  String get ticketGroupWaiting => 'In attesa';

  @override
  String get ticketGroupClosed => 'Chiusi';

  @override
  String get pendingStatePending => 'In sospeso';

  @override
  String get pendingStateSubmitting => 'Invio';

  @override
  String get pendingStateFix => 'Da correggere';

  @override
  String get pendingStateNotSent => 'Non inviato';

  @override
  String get pendingStateSent => 'Inviato';

  @override
  String get pendingSubtitlePending =>
      'In attesa di connessione — verrà inviato automaticamente';

  @override
  String get pendingSubtitleSubmitting => 'Invio in corso…';

  @override
  String get pendingSubtitleRepair =>
      'Un riferimento non è più valido: correggi il ticket per inviarlo';

  @override
  String get pendingSubtitleSent => 'Inviato';

  @override
  String get pendingActionFix => 'Correggi';

  @override
  String get pendingActionRetry => 'Riprova';

  @override
  String get pendingActionDelete => 'Elimina';

  @override
  String get pendingDeleteTitle => 'Eliminare il ticket?';

  @override
  String get pendingDeletedToast => 'Ticket eliminato';

  @override
  String pendingSubtitleFailed(String error) {
    return 'Invio non riuscito: $error';
  }

  @override
  String pendingDeleteMessage(String title) {
    return '\"$title\" verrà eliminato definitivamente da questo dispositivo.';
  }
}
