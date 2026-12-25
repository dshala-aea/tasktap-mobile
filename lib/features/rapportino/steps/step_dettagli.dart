// dart format width=100
import 'package:flutter/material.dart';
import 'package:tasktap_mobile/core/icons/app_lucide_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/dictation/dictate_button.dart';
import '../../../core/location/location_service.dart';
import '../../../core/widgets/geo_map_card.dart';
import '../../../core/widgets/widgets.dart';

// Uses StepLabel (the padding-free sibling of SectionTitle) — these headings sit inside cards
// that already carry their own padding.
import '../../../data/reports/draft_report_repository.dart';
import '../../../presentation/providers/report_editor_providers.dart';
import '../../../presentation/providers/schedule_providers.dart';

import 'package:tasktap_mobile/core/theme/app_palette.dart';
import 'package:tasktap_mobile/core/theme/app_spacing.dart';

// ══════════════════════════════════════════════════════════════════════════════
// Step 1 — Dettagli
//
// Folds the old step_dati content (title, description, cliente, work-address,
// ticket/cantiere, GPS) into the new 4-step shell.
// All notifier calls are identical to the old step_dati — only presentation
// is restyled to use AppCard / SectionTitle / AppTextField from the DS.
// ══════════════════════════════════════════════════════════════════════════════

class StepDettagli extends ConsumerStatefulWidget {
  const StepDettagli({super.key, required this.reportId});

  final String reportId;

  @override
  ConsumerState<StepDettagli> createState() => _StepDettagliState();
}

class _StepDettagliState extends ConsumerState<StepDettagli> {
  late final TextEditingController _titleCtrl;
  late final TextEditingController _detailsCtrl;
  late final TextEditingController _diagnosiCtrl;
  late final TextEditingController _soluzioneCtrl;
  late final TextEditingController _technicianNotesCtrl;
  late final TextEditingController _workAddressCtrl;

  /// Whether the optional ticket/cantiere link is expanded.
  ///
  /// Starts closed. A rapportino is almost always opened from the thing it is about, so the link
  /// is already made; when it is not, it is genuinely optional and does not deserve two pickers
  /// and an "— oppure —" divider sitting between the technician and the next step.
  bool _showCollegamento = false;

  @override
  void initState() {
    super.initState();
    final s = ref.read(reportEditorProvider(widget.reportId));
    _titleCtrl = TextEditingController(text: s.title);
    _detailsCtrl = TextEditingController(text: s.details);
    _diagnosiCtrl = TextEditingController(text: s.diagnosi ?? '');
    _soluzioneCtrl = TextEditingController(text: s.soluzione ?? '');
    _technicianNotesCtrl = TextEditingController(text: s.technicianNotes ?? '');
    _workAddressCtrl = TextEditingController(text: s.workAddress ?? '');
    _showCollegamento =
        (s.ticketFreeText?.isNotEmpty ?? false) || (s.cantiereFreeText?.isNotEmpty ?? false);

    // GPS auto-capture used to fire from here on first entry, but that made it reachable only when
    // this step actually mounted — which the auto-open on RapportinoFormScreen gates on the draft's
    // title being empty, something no real draft-creation entry point leaves true. It now fires
    // once, unconditionally, from RapportinoFormScreen itself — see that file's own header comment.
    // The manual button in _GpsCapture below stays the only way to (a) grant permission for the
    // first time, where the purpose dialog must show before any OS prompt, and (b) manually refresh
    // afterward.
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    _detailsCtrl.dispose();
    _diagnosiCtrl.dispose();
    _soluzioneCtrl.dispose();
    _technicianNotesCtrl.dispose();
    _workAddressCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final notifier = ref.read(reportEditorProvider(widget.reportId).notifier);
    final state = ref.watch(reportEditorProvider(widget.reportId));
    final customers = ref.watch(allCustomersProvider).value ?? const [];
    final locations = ref.watch(allLocationsProvider).value ?? const [];
    final tickets = ref.watch(allTicketsProvider).value ?? const [];
    final cantieri = ref.watch(allCantieriProvider).value ?? const [];

    // A rapportino opened from a ticket or a cantiere already knows what it is about. Naming it
    // once at the top and dropping the pickers is the difference between confirming a fact and
    // re-entering it.
    final linkedTicket = _findName(tickets.map((t) => (t.id, t.title)), state.ticketId);
    final linkedCantiere = _findName(cantieri.map((c) => (c.id, c.name)), state.cantiereId);

    // Cliente/sede are derived once a ticket is linked (Ticket.CustomerId/LocationId are set
    // server-side the moment the ticket exists) — locked, not re-pickable, same reasoning as
    // the ticket/cantiere chip above. Cantiere-linked reports are left editable: unlike Ticket,
    // Cantiere.CustomerId is nullable, so there isn't always a value to derive from.
    final lockedCliente = linkedTicket != null
        ? (_findName(customers.map((c) => (c.id, c.companyName)), state.customerId) ??
              state.customerFreeText)
        : null;
    final lockedSede = linkedTicket != null
        ? (_findName(locations.map((l) => (l.id, l.name)), state.locationId) ??
              state.locationFreeText)
        : null;

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.pagePadding,
        AppSpacing.base,
        AppSpacing.pagePadding,
        AppSpacing.xl,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (linkedTicket != null || linkedCantiere != null) ...[
            _LinkedChip(
              label: linkedTicket != null ? 'Ticket' : 'Cantiere',
              value: linkedTicket ?? linkedCantiere!,
            ),
            const SizedBox(height: 16),
          ],

          // No section headings above these. Every one of them restated the label of the single
          // field beneath it — "Titolo e descrizione" over a field called "Titolo", "Cliente *"
          // over a field called "Cliente". Saying it twice is not emphasis, it is one more line
          // to scroll past on a phone held in one hand.
          AppTextField(
            controller: _titleCtrl,
            label: 'Titolo *',
            hint: 'Es. Manutenzione impianto...',
            suffixIcon: DictateButton(controller: _titleCtrl, onChanged: notifier.setTitle),
            onChanged: (v) => notifier.setTitle(v),
          ),
          const SizedBox(height: 12),

          if (lockedCliente != null) ...[
            _LinkedChip(label: 'Cliente', value: lockedCliente),
            const SizedBox(height: 12),
          ] else ...[
            AppLookupField(
              label: 'Cliente *',
              hint: 'Cerca o scrivi il nome',
              items: [for (final c in customers) LookupItem(id: c.id, name: c.companyName)],
              selectedId: state.customerId,
              initialText: state.customerFreeText,
              emptyCacheHint:
                  'Nessun cliente sincronizzato — scrivi il nome, verrà collegato dopo.',
              onSelected: notifier.setCustomerFromCache,
              onFreeText: notifier.setCustomerFreeText,
            ),
            const SizedBox(height: 12),
          ],

          if (lockedSede != null) ...[
            _LinkedChip(label: 'Sede', value: lockedSede),
            const SizedBox(height: 12),
          ] else ...[
            AppLookupField(
              label: 'Sede *',
              hint: 'Scegli la sede dall\'elenco',
              emptyCacheHint:
                  'Nessuna sede sincronizzata: collegati a internet per scegliere la sede.',
              items: [for (final l in locations) LookupItem(id: l.id, name: l.name)],
              selectedId: state.locationId,
              initialText: state.locationFreeText,
              onSelected: notifier.setLocationFromCache,
              onFreeText: notifier.setLocationFreeText,
            ),
            // Sending needs a site id; typed text alone is refused at the very end.
            if ((state.locationId?.isEmpty ?? true) &&
                (state.locationFreeText?.trim().isNotEmpty ?? false))
              Padding(
                padding: const EdgeInsets.only(top: AppSpacing.xs),
                child: Text(
                  'Scegli una sede dall\'elenco: il testo scritto a mano non basta per inviare.',
                  style: TextStyle(fontSize: 12, color: context.colors.red),
                ),
              ),
            const SizedBox(height: 12),
          ],

          AppTextField(
            controller: _workAddressCtrl,
            label: 'Indirizzo di lavoro',
            hint: 'Via, numero civico...',
            suffixIcon: DictateButton(
              controller: _workAddressCtrl,
              onChanged: notifier.setWorkAddress,
            ),
            onChanged: (v) => notifier.setWorkAddress(v),
          ),
          const SizedBox(height: 12),

          AppTextField(
            controller: _detailsCtrl,
            label: 'Descrizione',
            hint: 'Cosa hai trovato, cosa hai fatto...',
            maxLines: 3,
            suffixIcon: DictateButton(controller: _detailsCtrl, onChanged: notifier.setDetails),
            onChanged: (v) => notifier.setDetails(v),
          ),

          // Diagnosi / Soluzione belong to an intervention on a ticket, so they appear for a
          // ticket-linked report — and whenever a value is already stored (e.g. imported from an
          // AI-confirmed report on a cantiere), so it can be read and corrected instead of being
          // silently re-sent. Left untouched they stay null and the server keeps its own text.
          if (state.ticketId != null || state.diagnosi != null || state.soluzione != null) ...[
            const SizedBox(height: 12),
            AppTextField(
              controller: _diagnosiCtrl,
              label: 'Diagnosi',
              hint: 'Cosa hai riscontrato...',
              maxLines: 3,
              suffixIcon: DictateButton(controller: _diagnosiCtrl, onChanged: notifier.setDiagnosi),
              onChanged: (v) => notifier.setDiagnosi(v),
            ),
            const SizedBox(height: 12),
            AppTextField(
              controller: _soluzioneCtrl,
              label: 'Soluzione',
              hint: 'Come hai risolto...',
              maxLines: 3,
              suffixIcon: DictateButton(
                controller: _soluzioneCtrl,
                onChanged: notifier.setSoluzione,
              ),
              onChanged: (v) => notifier.setSoluzione(v),
            ),
          ],

          // Internal notes: for the office, never printed on the customer's PDF. Always offered
          // (unlike Diagnosi/Soluzione) because any rapportino can carry a remark the customer
          // should not read.
          const SizedBox(height: 12),
          AppTextField(
            controller: _technicianNotesCtrl,
            label: 'Note interne',
            hint: 'Solo per l\'ufficio, non compaiono nel PDF del cliente',
            maxLines: 3,
            maxLength: 2000,
            suffixIcon: DictateButton(
              controller: _technicianNotesCtrl,
              onChanged: notifier.setTechnicianNotes,
            ),
            onChanged: (v) => notifier.setTechnicianNotes(v),
          ),

          // ── Collegamento, only when there isn't one already ─────────────────
          if (linkedTicket == null && linkedCantiere == null) ...[
            const SizedBox(height: 8),
            if (!_showCollegamento)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () => setState(() => _showCollegamento = true),
                  icon: const Icon(LucideIcons.link, size: 16),
                  label: const Text('Collega a ticket o cantiere'),
                  style: TextButton.styleFrom(minimumSize: const Size(44, 44)),
                ),
              )
            else ...[
              const SizedBox(height: 4),
              AppLookupField(
                label: 'Ticket',
                hint: 'Cerca o scrivi il riferimento',
                items: [for (final t in tickets) LookupItem(id: t.id, name: t.title)],
                initialText: state.ticketFreeText,
                selectedId: state.ticketId,
                onSelected: notifier.setTicketFromCache,
                onFreeText: notifier.setTicketFreeText,
              ),
              const SizedBox(height: 12),
              AppLookupField(
                label: 'Cantiere',
                hint: 'Cerca o scrivi il nome',
                items: [for (final c in cantieri) LookupItem(id: c.id, name: c.name)],
                initialText: state.cantiereFreeText,
                selectedId: state.cantiereId,
                onSelected: notifier.setCantiereFromCache,
                onFreeText: notifier.setCantiereFreeText,
              ),
            ],
          ],

          const SizedBox(height: 16),
          _GpsCapture(reportId: widget.reportId),

          // Tenant-configured custom fields (web-only admin config). The draft exists only on this
          // phone until it is submitted, so its values live on the draft itself (local-first:
          // identical online and offline) and travel with the submit — the server has no row to
          // GET or PUT them against yet.
          ExtensionFieldsSection(
            entityType: 'report',
            entityId: widget.reportId,
            localStore: _DraftExtensionValuesStore(
              ref.read(draftReportRepositoryProvider),
              widget.reportId,
            ),
          ),
        ],
      ),
    );
  }

  /// The display name for an id, or null when there is nothing resolved to show.
  static String? _findName(Iterable<(String, String)> pairs, String? id) {
    if (id == null || id.isEmpty) return null;
    for (final (candidateId, name) in pairs) {
      if (candidateId == id) return name;
    }
    // Resolved to an id the cache does not hold yet. Showing the raw GUID would be worse than
    // showing nothing — it reads as corruption, and it is not information.
    return null;
  }
}

// ── GPS capture widget ────────────────────────────────────────────────────────

class _GpsCapture extends ConsumerWidget {
  const _GpsCapture({required this.reportId});

  final String reportId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(reportEditorProvider(reportId));
    final hasGps = state.gpsLatitude != null && state.gpsLongitude != null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        AppCard(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.base, vertical: AppSpacing.md),
          child: Row(
            children: [
              Icon(
                hasGps ? LucideIcons.mapPin : LucideIcons.mapPinOff,
                color: hasGps ? context.colors.green : context.colors.inkMuted,
                size: 20,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  // Never the raw lat/lng pair — see GeoMapCard below, which is the correct place
                  // to show exactly where this coordinate is.
                  hasGps ? 'Posizione GPS acquisita' : 'Posizione GPS non acquisita',
                  style: TextStyle(
                    fontSize: 13,
                    color: hasGps ? context.colors.ink : context.colors.inkMuted,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              TextButton.icon(
                onPressed: () => _captureGps(context, ref),
                icon: const Icon(LucideIcons.locateFixed, size: 16),
                label: Text(hasGps ? 'Aggiorna' : 'Acquisisci'),
                style: TextButton.styleFrom(minimumSize: const Size(44, 44)),
              ),
            ],
          ),
        ),
        // Plots the just-captured fix on a real map instead of leaving it as a fact the
        // technician has to take on faith — the point is already in hand (no address to geocode,
        // no network round trip), so this renders immediately via `AsyncValue.data`.
        if (hasGps) ...[
          const SizedBox(height: 8),
          GeoMapCard(
            pointAsync: AsyncValue.data((lat: state.gpsLatitude!, lng: state.gpsLongitude!)),
            address:
                '${state.gpsLatitude!.toStringAsFixed(6)}, ${state.gpsLongitude!.toStringAsFixed(6)}',
          ),
        ],
      ],
    );
  }

  /// Capture the real position, or record none at all.
  ///
  /// This used to write `(0.0, 0.0)` — Null Island, in the Gulf of Guinea — set the "acquired"
  /// state and render "GPS: 0.00000, 0.00000" as though it had been measured. A snackbar admitted
  /// it was a mock, but the *record* did not: a rapportino could reach an invoice carrying a
  /// coordinate that was never anywhere. The comment claiming geolocator was not wired had been
  /// stale for some time; `cantiere_timbra_screen` has been using it through this same service.
  ///
  /// There is no fallback value, deliberately. An absent position is a fact the office can act on;
  /// a fabricated one is not distinguishable from a real one.
  Future<void> _captureGps(BuildContext context, WidgetRef ref) async {
    final notifier = ref.read(reportEditorProvider(reportId).notifier);

    // Off in Impostazioni resolves to the disabled service, which answers null like a denial —
    // so say which of the two it is rather than reporting a generic failure.
    if (!ref.read(gpsPreferenceProvider)) {
      showAppToast(
        context,
        message:
            'Geolocalizzazione disattivata. Attivala in Impostazioni per registrare la posizione.',
        tone: ToastTone.warning,
      );
      return;
    }

    // No in-app explanation: getCurrentPosition() raises the system location dialog itself when
    // the permission has not been decided yet (its purpose string lives in Info.plist/manifest).
    final service = ref.read(locationServiceProvider);
    final coords = await service.getCurrentPosition();

    if (coords == null) {
      if (!context.mounted) return;
      showAppToast(
        context,
        message: 'Posizione non disponibile. Controlla il GPS e i permessi, poi riprova.',
        tone: ToastTone.error,
      );
      return;
    }

    notifier.setGps(coords.lat, coords.lng);
  }
}

// ── Shared helper widgets (same logic as old step_dati helpers) ───────────────

/// The ticket or cantiere this rapportino belongs to, stated once.
///
/// Replaces a card that read "Collegato al ticket 3f2a1c8e-…" — a GUID presented to a technician
/// as if it were the name of something. It identified nothing they could recognise, and it was
/// the first thing on the screen.
class _LinkedChip extends StatelessWidget {
  const _LinkedChip({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Icon(LucideIcons.link, size: 14, color: context.colors.accentInk),
        const SizedBox(width: 6),
        Text('$label · ', style: TextStyle(fontSize: 12, color: context.colors.inkMuted)),
        Expanded(
          child: Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: context.colors.ink),
          ),
        ),
      ],
    );
  }
}

// ── Inline section label (no built-in padding — avoids double-pad) ─────────────

/// The draft's own `extension_values` column as the section's [ExtensionValuesStore].
class _DraftExtensionValuesStore implements ExtensionValuesStore {
  _DraftExtensionValuesStore(this._repo, this._reportId);

  final DraftReportRepository _repo;
  final String _reportId;

  @override
  Future<Map<String, String>> load() => _repo.getExtensionValues(_reportId);

  @override
  Future<void> save(Map<String, String> values) => _repo.setExtensionValues(_reportId, values);
}
