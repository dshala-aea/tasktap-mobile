import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/api/dio_client.dart';
import '../../data/i18n/domain_lexicon_api.dart';

/// One domain concept's labels.
class DomainTerm {
  const DomainTerm(this.singular, this.plural);

  final String singular;
  final String plural;
}

/// The fixed domain lexicon: the same 20 concepts (and Italian defaults) as backend/web.
const Map<String, DomainTerm> domainTermDefaults = {
  'intervento': DomainTerm('Intervento', 'Interventi'),
  'rapporto': DomainTerm('Rapporto', 'Rapporti'),
  'pianificazione': DomainTerm('Pianificazione', 'Pianificazioni'),
  'cantiere': DomainTerm('Cantiere', 'Cantieri'),
  'squadra': DomainTerm('Squadra', 'Squadre'),
  'tecnico': DomainTerm('Operatore', 'Operatori'),
  'controllo': DomainTerm('Controllo', 'Controlli'),
  'strumento': DomainTerm('Strumento', 'Strumenti'),
  'cliente': DomainTerm('Cliente', 'Clienti'),
  'sede': DomainTerm('Sede', 'Sedi'),
  'agente': DomainTerm('Riferimento', 'Riferimenti'),
  'asset': DomainTerm('Asset', 'Asset'),
  'materiale': DomainTerm('Materiale', 'Materiali'),
  'magazzino': DomainTerm('Magazzino', 'Magazzini'),
  'articolo': DomainTerm('Articolo', 'Articoli'),
  'contratto': DomainTerm('Contratto', 'Contratti'),
  'commessa': DomainTerm('Commessa', 'Commesse'),
  'fattura': DomainTerm('Fattura', 'Fatture'),
  'presenza': DomainTerm('Presenza', 'Presenze'),
  'ferie': DomainTerm('Ferie e Permessi', 'Ferie e Permessi'),
};

/// Resolved labels for the active tenant, falling back to [domainTermDefaults].
class DomainLexicon {
  const DomainLexicon([this._terms = const {}]);

  final Map<String, DomainTerm> _terms;

  DomainTerm term(String key) => _terms[key] ?? domainTermDefaults[key]!;

  String get interventi => term('intervento').plural;
  String get clienti => term('cliente').plural;
  String get sedi => term('sede').plural;
  String get cantieri => term('cantiere').plural;
  String get asset => term('asset').plural;
  String get magazzino => term('magazzino').singular;
  String get contratti => term('contratto').plural;
  String get squadre => term('squadra').plural;
  String get pianificazioni => term('pianificazione').plural;
  String get ferie => term('ferie').singular;
}

final domainLexiconApiProvider = Provider<DomainLexiconApi>(
  (ref) => DomainLexiconApi(ref.watch(dioProvider)),
);

/// The overrides for the current tenant. Kept separate from [domainLexiconProvider] so the
/// latter can expose the defaults synchronously while this resolves (or fails).
final domainLexiconAsyncProvider = FutureProvider<Map<String, DomainTerm>>((ref) async {
  try {
    return await ref.watch(domainLexiconApiProvider).fetch('it');
  } catch (_) {
    return domainTermDefaults;
  }
});

/// Always available: defaults until the fetch resolves, and on failure.
final domainLexiconProvider = Provider<DomainLexicon>((ref) {
  final overrides = switch (ref.watch(domainLexiconAsyncProvider)) {
    AsyncData(:final value) => value,
    _ => null,
  };
  return DomainLexicon(overrides ?? const {});
});
