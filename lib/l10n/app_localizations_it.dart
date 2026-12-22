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
  String get ddtInIngresso => 'DDT in ingresso';

  @override
  String get ddtOrdineLabel => 'Ordine di acquisto (opzionale)';

  @override
  String get ddtOrdineNessuno => 'Nessun ordine';

  @override
  String get ddtOrdineCerca => 'Cerca per numero o fornitore';

  @override
  String get ddtOrdineVuoto => 'Nessun ordine aperto disponibile.';

  @override
  String get ddtOrdineChiuso =>
      'L\'ordine scelto è stato chiuso: il DDT viene inviato senza ordine.';

  @override
  String ddtOrdineChiusoErrore(String errore) {
    return 'L\'ordine scelto è stato chiuso ed è stato rimosso dal DDT. $errore';
  }

  @override
  String ddtOrdineData(String data) {
    return 'Ordine del $data';
  }

  @override
  String ddtOrdineConsegna(String data) {
    return 'Consegna prevista $data';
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
  String get ticketListTitle => 'Intervento';

  @override
  String ticketListSubtitle(String interventi) {
    return 'Il lavoro aperto adesso, non l’archivio degli $interventi.';
  }

  @override
  String ticketListSearchHint(String cliente, String sede) {
    return 'Cerca interventi, $cliente, $sede, numero o descrizione…';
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
  String get ticketListEmptyTitle => 'Nessun intervento';

  @override
  String get ticketListEmptyBody => 'Non ci sono interventi da mostrare.';

  @override
  String get ticketListNotDownloadedTitle => 'Interventi non ancora scaricati';

  @override
  String get ticketListNotDownloadedBody =>
      'Questo telefono non ha ancora completato una sincronizzazione: gli interventi compariranno qui appena i dati saranno scaricati.';

  @override
  String get ticketListNoResultsTitle => 'Nessun risultato';

  @override
  String get ticketListNoResultsBody =>
      'Nessun intervento corrisponde ai filtri scelti.';

  @override
  String get ticketListUnavailableTitle => 'Interventi non disponibili';

  @override
  String get ticketListUnavailableBody =>
      'Non è stato possibile leggere gli interventi salvati su questo dispositivo.';

  @override
  String get ticketListRetry => 'Riprova';

  @override
  String ticketListSummaryTotal(int count) {
    return '$count interventi';
  }

  @override
  String ticketListSummaryInProgress(int count) {
    return '$count in corso';
  }

  @override
  String get ticketDetailScreenTitle => 'Intervento';

  @override
  String get ticketDetailUnreadableTitle => 'Intervento non leggibile';

  @override
  String get ticketDetailUnreadableReason =>
      'I dati salvati sul telefono non si aprono. Torna indietro e riprova; se continua, sincronizza dalla Dashboard.';

  @override
  String get ticketDetailNotFoundTitle => 'Intervento non trovato';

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
  String get pendingDeleteTitle => 'Eliminare l\'intervento?';

  @override
  String get pendingDeletedToast => 'Intervento eliminato';

  @override
  String pendingSubtitleFailed(String error) {
    return 'Invio non riuscito: $error';
  }

  @override
  String pendingDeleteMessage(String title) {
    return '\"$title\" verrà eliminato definitivamente da questo dispositivo.';
  }

  @override
  String get newTicketRepairTitle => 'Correggi intervento';

  @override
  String get newTicketTitle => 'Nuovo intervento';

  @override
  String get newTicketSubmitRepair => 'Salva correzione';

  @override
  String get newTicketSubmit => 'Crea intervento';

  @override
  String get commonBack => 'Indietro';

  @override
  String get commonNext => 'Avanti';

  @override
  String get editTicketTitle => 'Modifica intervento';

  @override
  String get commonSaving => 'Salvataggio…';

  @override
  String get commonSave => 'Salva';

  @override
  String get filterTitle => 'Filtri';

  @override
  String get filterSubtitle =>
      'Restringi per stato, contesto e periodo. Nessun identificativo interno.';

  @override
  String get filterStatus => 'Stato';

  @override
  String get filterPriority => 'Priorità';

  @override
  String get filterAllPriorities => 'Tutte le priorità';

  @override
  String get filterPeriod => 'Periodo';

  @override
  String get filterFrom => 'Da';

  @override
  String get filterTo => 'A';

  @override
  String get filterOnlyMine => 'Solo i miei interventi';

  @override
  String get filterOnlyMineUnavailable =>
      'Disponibile dopo la prima sincronizzazione';

  @override
  String get filterReset => 'Azzera';

  @override
  String get filterApply => 'Applica';

  @override
  String get filterAny => 'Qualsiasi';

  @override
  String get priorityLow => 'Bassa';

  @override
  String get priorityMedium => 'Media';

  @override
  String get priorityHigh => 'Alta';

  @override
  String get priorityUrgent => 'Urgente';

  @override
  String filterAllCustomers(String clienti) {
    return 'Tutti i $clienti';
  }

  @override
  String filterAllSites(String sedi) {
    return 'Tutte le $sedi';
  }

  @override
  String filterAllTechnicians(String tecnici) {
    return 'Tutti gli $tecnici';
  }
}
