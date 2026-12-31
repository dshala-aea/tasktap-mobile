import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/utils/error_message.dart' show humanErrorMessage, isTransportOrServerFault;
import '../../data/local/app_database.dart';
import '../../data/magazzino/magazzino_api_client.dart';
import '../../data/sync/connectivity_provider.dart';
import '../../data/sync/sync_service.dart';
import '../materiali/conversioni.dart' show ConversioniArticolo;

/// All active materiali, alphabetical by name.
///
/// The materiali catalogue, from the local mirror the sync fills — readable offline.
final materialiCatalogProvider =
    StreamProvider.autoDispose<List<MaterialiData>>((ref) {
      final db = ref.watch(appDatabaseProvider);
      return (db.select(db.materiali)
            ..where((m) => m.isActive.equals(true))
            ..orderBy([(m) => OrderingTerm.asc(m.name)]))
          .watch();
    });

/// Current stock: the server's answer online, the last synced copy when it cannot be reached.
///
/// A stale quantity can send a technician out without the part, so the server always wins when it
/// answers, and the screen dates the copy it shows offline ([giacenzeMirrorSyncedAtProvider]). A
/// phone that has never synced has no copy to show: that is [MagazzinoOfflineException], never an
/// empty list, which the screens read as "nothing is short".
///
/// It watches [isOnlineProvider] — not for the value, but because that watch is what replaces the
/// offline copy on its own when the signal comes back.
///
/// Autodisposed and family-keyed on the search term so switching filters does not hold a stale
/// page alive behind the new one.
final giacenzeProvider = FutureProvider.autoDispose
    .family<PagedResult<GiacenzaDto>, GiacenzeQuery>((ref, query) async {
      PagedResult<GiacenzaDto> page;
      if (ref.watch(isOnlineProvider)) {
        final client = ref.watch(magazzinoApiClientProvider);
        try {
          page = await client.getGiacenze(
            q: query.q,
            magazzinoId: query.magazzinoId,
            // The shortage question is answered by the server, over the whole warehouse. Filtering
            // here a page asked for without the flag only looked at its first `pageSize` lines, and
            // the screen then said "tutte sopra soglia" for shortages further down the list. The
            // lines only this phone knows are short are added below, by [_onlyShort].
            sottoScorta: query.soloSottoScorta ? true : null,
            pageSize: query.pageSize,
          );
        } catch (e) {
          // A transport/server fault falls back to the last synced mirror; a 4xx (permission,
          // validation) must surface, because the mirror would hide a real refusal.
          if (!isTransportOrServerFault(e)) rethrow;
          if (!await _hasStockMirror(ref)) rethrow;
          page = await _giacenzeFromMirror(ref, query);
        }
      } else {
        // Never synced: an empty page here made the screens say every material is above its minimum.
        if (!await _hasStockMirror(ref)) throw const MagazzinoOfflineException();
        page = await _giacenzeFromMirror(ref, query);
      }
      final pending = await _pendingScarichi(ref);
      return query.soloSottoScorta
          ? _onlyShort(ref, query, page, pending)
          : _netPendingDrafts(page, pending);
    });

/// Timestamp of the last stock payload applied to this device, for the offline "aggiornato alle
/// HH:MM" label. Null when the device has never synced stock.
final giacenzeMirrorSyncedAtProvider = FutureProvider.autoDispose<DateTime?>((ref) async {
  final db = ref.watch(appDatabaseProvider);
  final row = await (db.selectOnly(db.giacenze)
        ..addColumns([db.giacenze.lastSyncedAt.max()])
        ..limit(1))
      .getSingleOrNull();
  return row?.read(db.giacenze.lastSyncedAt.max());
});

/// Whether the mirror can speak for the tenant's stock. Once something has synced, an empty mirror
/// is the real answer (no stock lines); before that it only means "not downloaded yet". Same rule as
/// [magazziniProvider].
Future<bool> _hasStockMirror(Ref ref) async {
  final db = ref.watch(appDatabaseProvider);
  return await (db.select(db.giacenze)..limit(1)).getSingleOrNull() != null ||
      await db.getLastSync() != null;
}

/// The mirror's lines for [query], shortage filter excluded: a line can become short only
/// once the unsent scarico is subtracted, so [_onlyShort] applies it — and, for the same reason, a
/// shortage query gets every line here and is cut to [GiacenzeQuery.pageSize] there.
Future<PagedResult<GiacenzaDto>> _giacenzeFromMirror(
  Ref ref,
  GiacenzeQuery query,
) async {
  final db = ref.watch(appDatabaseProvider);
  var select = db.select(db.giacenze);
  if (query.magazzinoId != null) {
    select = select..where((g) => g.magazzinoId.equals(query.magazzinoId!));
  }
  final rows = await (select
        ..orderBy([
          (g) => OrderingTerm.asc(g.materialeNome),
          (g) => OrderingTerm.asc(g.magazzinoNome),
        ]))
      .get();

  final q = query.q?.trim().toLowerCase();
  final filtered = q == null || q.isEmpty
      ? rows
      : rows
            .where(
              (g) =>
                  g.materialeNome.toLowerCase().contains(q) ||
                  (g.materialeCodice?.toLowerCase().contains(q) ?? false) ||
                  g.magazzinoNome.toLowerCase().contains(q),
            )
            .toList();

  final page = (query.soloSottoScorta ? filtered : filtered.take(query.pageSize)).map((g) {
    final min = g.stockMinimo;
    return GiacenzaDto(
      id: '${g.magazzinoId}:${g.materialeId}',
      magazzinoId: g.magazzinoId,
      materialeId: g.materialeId,
      quantita: g.quantita,
      sottoScorta: _isShort(g.quantita, min),
      magazzinoNome: g.magazzinoNome,
      materialeNome: g.materialeNome,
      unitOfMeasure: g.unitaDiMisura,
      stockMinimo: min,
    );
  }).toList();

  return PagedResult(
    elementi: page,
    pagina: 1,
    dimensionePagina: query.pageSize,
    totaleElementi: filtered.length,
    totalePagine: filtered.isEmpty
        ? 0
        : (filtered.length + query.pageSize - 1) ~/ query.pageSize,
  );
}

/// The server's own rule (`AppMagazzinoReadModel`): a line AT its minimum is already short. Needed
/// here only for the quantities the server has not judged, the mirror's and those net of drafts.
bool _isShort(double quantita, double? minimo) => minimo != null && quantita <= minimo;

String _lineKey(String magazzinoId, String materialeId) => '$magazzinoId:$materialeId';

/// Quantities on draft report lines, by [_lineKey]. They have not reached `/submit`, so the server
/// has not created their scarico yet.
Future<Map<String, double>> _pendingScarichi(Ref ref) async {
  final db = ref.watch(appDatabaseProvider);
  final drafts = await (db.select(db.draftReports)
        ..where(
          (d) =>
              d.stato.equals('Bozza') &
              d.submissionState.isNotValue('submitted'),
        ))
      .get();
  if (drafts.isEmpty) return const {};

  final reportIds = drafts.map((d) => d.id).toSet();
  final lines = await (db.select(db.reportMateriali)
        ..where(
          (m) => m.reportId.isIn(reportIds) & m.magazzinoId.isNotNull(),
        ))
      .get();

  // A converting line takes its article's units from stock, not the typed ones: 2 box of 100 pz is
  // 200. The factor confirmed on this phone, else the mirrored one for a report the server has
  // never seen; an imported row already left the server's stock and is netted as typed.
  final maiSulServer = {
    for (final d in drafts)
      if (d.expectedVersion == null) d.id,
  };
  final articoli = {
    for (final m in await db.select(db.materiali).get()) m.id: m.unitOfMeasure,
  };
  final conversioni = <String, List<ConversioniLocaliData>>{};
  for (final c in await db.select(db.conversioniLocali).get()) {
    (conversioni[c.materialeId] ??= []).add(c);
  }
  double inBase(ReportMaterialiData line) {
    final id = line.materialeId!;
    if (!line.convertiUnita ||
        (line.fattoreMostrato == null && !maiSulServer.contains(line.reportId))) {
      return line.quantity;
    }
    final fattore =
        line.fattoreMostrato ??
        ConversioniArticolo(
          unitaBase: articoli[id],
          secondarie: conversioni[id] ?? const [],
        ).fattore(line.unitOfMeasure);
    return line.quantity * (fattore ?? 1);
  }

  final pending = <String, double>{};
  for (final line in lines) {
    final magazzinoId = line.magazzinoId;
    final materialeId = line.materialeId;
    if (magazzinoId == null || materialeId == null) continue;
    final key = _lineKey(magazzinoId, materialeId);
    pending[key] = (pending[key] ?? 0) + inBase(line);
  }
  return pending;
}

/// The page net of [pending], each touched line flagged "in attesa di invio".
PagedResult<GiacenzaDto> _netPendingDrafts(
  PagedResult<GiacenzaDto> page,
  Map<String, double> pending,
) {
  if (pending.isEmpty) return page;

  final items = page.elementi.map((g) {
    final deducted = pending[_lineKey(g.magazzinoId, g.materialeId)];
    if (deducted == null || deducted <= 0) return g;
    final net = g.quantita - deducted;
    final min = g.stockMinimo;
    return GiacenzaDto(
      id: g.id,
      magazzinoId: g.magazzinoId,
      materialeId: g.materialeId,
      quantita: net,
      // Never clear the server's own shortage verdict with client arithmetic; local netting may
      // only escalate it.
      sottoScorta: g.sottoScorta || _isShort(net, min),
      magazzinoNome: g.magazzinoNome,
      magazzinoTipo: g.magazzinoTipo,
      materialeNome: g.materialeNome,
      unitOfMeasure: g.unitOfMeasure,
      stockMinimo: min,
      inAttesaDiInvio: true,
    );
  }).toList();

  return PagedResult(
    elementi: items,
    pagina: page.pagina,
    dimensionePagina: page.dimensionePagina,
    totaleElementi: page.totaleElementi,
    totalePagine: page.totalePagine,
  );
}

/// The short lines of [page], plus the ones only this phone knows about: a draft scarico can bring a
/// line down to its minimum while the server, which has not received it, still counts it as fine and
/// leaves it out of its shortage list. Those come from the mirror.
///
/// They come first and are never cut: nothing else tells the technician about them, and after a full
/// server page they would fall off the end.
Future<PagedResult<GiacenzaDto>> _onlyShort(
  Ref ref,
  GiacenzeQuery query,
  PagedResult<GiacenzaDto> page,
  Map<String, double> pending,
) async {
  final short = <GiacenzaDto>[];
  final shortHereOnly = <GiacenzaDto>[];
  final listed = <String>{};

  void add(PagedResult<GiacenzaDto> source, {required bool alreadyShort}) {
    final netted = _netPendingDrafts(source, pending).elementi;
    for (final (i, before) in source.elementi.indexed) {
      if (!listed.add(_lineKey(before.magazzinoId, before.materialeId))) continue;
      if (before.sottoScorta) {
        if (alreadyShort) short.add(netted[i]);
      } else if (netted[i].sottoScorta) {
        shortHereOnly.add(netted[i]);
      }
    }
  }

  add(page, alreadyShort: true);
  if (pending.isNotEmpty) {
    // Short in the mirror without the draft: the server lists it, on this page or a later one.
    add(await _giacenzeFromMirror(ref, query), alreadyShort: false);
  }

  // Lines the source counted as short and did not send, because they are past its page.
  final notSent = page.totaleElementi - page.elementi.length;
  final total = shortHereOnly.length + short.length + notSent;
  return PagedResult(
    elementi: [...shortHereOnly, ...short.take(query.pageSize)],
    pagina: page.pagina,
    dimensionePagina: query.pageSize,
    totaleElementi: total,
    totalePagine: (total + query.pageSize - 1) ~/ query.pageSize,
  );
}

/// The arguments the giacenze list is keyed on.
///
/// A value type with real equality: a `family` keyed on a plain record or an inline object would
/// re-fetch on every rebuild, which on this screen means a network call per keystroke.
class GiacenzeQuery {
  const GiacenzeQuery({
    this.q,
    this.magazzinoId,
    this.soloSottoScorta = false,
    this.pageSize = 50,
  });

  final String? q;

  /// Scope the page to one warehouse. The detail screen uses this to answer "what is short here"
  /// without pulling every warehouse's lines; the giacenze list leaves it null.
  final String? magazzinoId;

  final bool soloSottoScorta;
  final int pageSize;

  @override
  bool operator ==(Object other) =>
      other is GiacenzeQuery &&
      other.q == q &&
      other.magazzinoId == magazzinoId &&
      other.soloSottoScorta == soloSottoScorta &&
      other.pageSize == pageSize;

  @override
  int get hashCode => Object.hash(q, magazzinoId, soloSottoScorta, pageSize);
}

/// Recent stock movements, most recent first. Online only: unlike the stock, movements
/// are not mirrored. Same reconnect watch as [giacenzeProvider].
final movimentiProvider = FutureProvider.autoDispose<PagedResult<MovimentoDto>>(
  (ref) async {
    if (!ref.watch(isOnlineProvider)) throw const MagazzinoOfflineException();
    final client = ref.watch(magazzinoApiClientProvider);
    return client.getMovimenti(pageSize: 30);
  },
);

/// Recent movements for one warehouse, most recent first.
///
/// Same online-only/reconnect contract as [movimentiProvider]; the family key is the warehouse id
/// so the magazzino detail can ask "what moved here" on demand without reading every warehouse.
final movimentiMagazzinoProvider = FutureProvider.autoDispose
    .family<PagedResult<MovimentoDto>, String>((ref, magazzinoId) async {
      if (!ref.watch(isOnlineProvider)) throw const MagazzinoOfflineException();
      final client = ref.watch(magazzinoApiClientProvider);
      return client.getMovimenti(magazzinoId: magazzinoId, pageSize: 30);
    });

/// The current technician's assigned van warehouse, from
/// `GET /api/magazzino/furgone/{userId}` — the default source for rapportino material lines
/// (`step_materiali_fold.dart`). Null when this user has no furgone assigned; the caller falls
/// back to an explicit picker in that case.
///
/// Online it reads through, so an office reassignment reaches the phone on the next visit rather
/// than after the next sync. Offline — or online with a request that never arrived / a server fault
/// — it answers from the `magazzini` mirror, where `assegnatoUserId` travels on the warehouse row
/// itself: the assignment is a device-local lookup, never a live call. Null there means either "no
/// van assigned" or "no mirror yet"; both leave the line's source unset instead of blocking the
/// add, and the picker below says why when it cannot offer the alternatives.
///
/// The fallback matters more here than the null it produces: without it a technician with a weak
/// signal got *no* default source and had to pick a warehouse by hand on every material line, for
/// an assignment the phone was already holding.
final furgoneDiUserProvider = FutureProvider.autoDispose
    .family<MagazzinoDto?, String>((ref, userId) async {
      Future<MagazzinoDto?> fromMirror() async {
        final db = ref.watch(appDatabaseProvider);
        final row =
            await (db.select(db.magazzini)
                  ..where(
                    (w) =>
                        w.tipo.equals('Furgone') &
                        w.assegnatoUserId.equals(userId),
                  )
                  ..limit(1))
                .getSingleOrNull();
        return row == null ? null : _fromMirror(row);
      }

      if (ref.watch(isOnlineProvider)) {
        try {
          return await ref
              .watch(magazzinoApiClientProvider)
              .getFurgoneByUser(userId);
        } catch (e) {
          if (!isTransportOrServerFault(e)) rethrow;
        }
      }
      return fromMirror();
    });

/// All warehouses (for admin CRUD and the "cambia magazzino" override picker).
///
/// Online it reads through — the office may have just created a Sede, and a connected device
/// shows the server's copy. Offline it answers from the `magazzini` mirror, so a material line
/// picked up on site can still name the Sede it came from.
///
/// A *never-synced* device is not the same as a tenant with no warehouses: before the first sync
/// an empty mirror throws [MagazziniOfflineException] rather than returning `[]`, because the
/// picker renders an empty list as "Nessun magazzino disponibile." — a false statement about the
/// tenant's stock that a technician would act on. Once something *has* synced, an empty mirror is
/// the tenant's real answer and is returned as such.
///
/// Same online-then-mirror shape as [furgoneDiUserProvider]: a request that never arrived (5xx,
/// 408, 429, timeout) falls back to the mirror instead of failing the line.
final magazziniProvider = FutureProvider.autoDispose<List<MagazzinoDto>>((
  ref,
) async {
  Future<List<MagazzinoDto>> fromMirror() async {
    final db = ref.watch(appDatabaseProvider);
    final rows = await (db.select(
      db.magazzini,
    )..orderBy([(w) => OrderingTerm.asc(w.nome)])).get();
    if (rows.isEmpty && await db.getLastSync() == null) {
      throw const MagazziniOfflineException();
    }
    return rows.map(_fromMirror).toList(growable: false);
  }

  if (ref.watch(isOnlineProvider)) {
    try {
      return await ref.watch(magazzinoApiClientProvider).getMagazzini();
    } catch (e) {
      if (!isTransportOrServerFault(e)) rethrow;
    }
  }
  return fromMirror();
});

/// A warehouse read this phone cannot answer without the server: movements, which are not mirrored,
/// or stock on a device that has never synced.
///
/// Thrown before the request so an offline device does not queue a doomed call and report it as a
/// transport error. The list comes back by itself when [isOnlineProvider] flips — the providers
/// watch it.
class MagazzinoOfflineException implements Exception {
  const MagazzinoOfflineException();

  @override
  String toString() => 'Magazzino offline: dato non presente su questo telefono.';
}

/// Why [giacenzeProvider] has nothing to show, for the screens that render its error.
String giacenzeUnavailableMessage(Object error) => error is MagazzinoOfflineException
    ? 'Questo telefono non ha ancora scaricato le giacenze. Arrivano con la prima '
          'sincronizzazione: riprova quando hai segnale.'
    : humanErrorMessage(error);

/// The warehouses live on the server but this device has never downloaded them.
///
/// `humanErrorMessage` folds anything that is not a `DioException` into "Errore imprevisto", which
/// would be a lie about the cause here — the radio is off, not the app broken. The picker
/// (`step_materiali_fold.dart`) renders this one's own message instead.
class MagazziniOfflineException implements Exception {
  const MagazziniOfflineException();

  String get message =>
      'Magazzini non ancora scaricati su questo dispositivo: riprova quando torni online.';

  @override
  String toString() => message;
}

/// A mirror row as the DTO the rest of the app already speaks.
///
/// `indirizzo`/`note` are not in the sync member — nothing offline reads them, and the admin
/// screens that show them are live-only — so they are null here rather than guessed.
MagazzinoDto _fromMirror(MagazziniData row) => MagazzinoDto(
  id: row.id,
  nome: row.nome,
  tipo: row.tipo,
  assegnatoUserId: row.assegnatoUserId,
  isActive: row.isActive,
);

/// Distinct non-null category values from the materiali table.
final materialiCategoriesProvider = StreamProvider.autoDispose<List<String>>((
  ref,
) {
  final db = ref.watch(appDatabaseProvider);
  return (db.select(
    db.materiali,
  )..where((m) => m.isActive.equals(true))).watch().map((rows) {
    final cats =
        rows
            .map((r) => r.category)
            .whereType<String>()
            .where((c) => c.isNotEmpty)
            .toSet()
            .toList()
          ..sort();
    return cats;
  });
});
