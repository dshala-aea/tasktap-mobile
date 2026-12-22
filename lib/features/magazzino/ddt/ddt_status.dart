// dart format width=100
import '../../../data/magazzino/ddt_api_client.dart';
import '../../../data/magazzino/ddt_pending_state.dart';

/// Italian display label for the backend's DdtIngressoStatoEnum name.
String ddtStatoLabel(String stato) => switch (stato) {
  kDdtStatoCaricato => 'Caricato',
  kDdtStatoInElaborazione => 'In elaborazione',
  kDdtStatoDaRivedere => 'Da rivedere',
  kDdtStatoConfermato => 'Confermato',
  kDdtStatoScartato => 'Scartato',
  kDdtStatoErroreElaborazione => 'Errore elaborazione',
  _ => stato,
};

/// Filter chips offered by the list: backend enum values (null = all).
const List<({String? stato, String label})> kDdtStatusFilters = [
  (stato: null, label: 'Tutti'),
  (stato: kDdtStatoDaRivedere, label: 'Da rivedere'),
  (stato: kDdtStatoInElaborazione, label: 'In elaborazione'),
  (stato: kDdtStatoCaricato, label: 'Caricato'),
  (stato: kDdtStatoConfermato, label: 'Confermato'),
  (stato: kDdtStatoScartato, label: 'Scartato'),
  (stato: kDdtStatoErroreElaborazione, label: 'Errore'),
];

/// Whether a server status is expected to change on its own (so the list should poll).
bool ddtStatoIsProcessing(String stato) =>
    stato == kDdtStatoCaricato || stato == kDdtStatoInElaborazione;

/// Italian label for a local outbox state.
String ddtLocalStateLabel(DdtUploadState state) => switch (state) {
  DdtUploadState.pendingSync => 'In coda',
  DdtUploadState.submitting => 'Caricamento',
  DdtUploadState.submitted => 'Caricato',
  DdtUploadState.failed => 'Da riprovare',
};
