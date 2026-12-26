import 'package:drift/drift.dart' show OrderingTerm, Value;
import 'package:flutter/material.dart';
import 'package:tasktap_mobile/core/icons/app_lucide_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';

import '../../core/utils/phone_launcher.dart';
import '../../core/utils/read_settled.dart';
import '../../core/auth/access.dart';
import '../../core/files/capture_store.dart';
import '../../core/router/app_router.dart';
import '../../core/theme/app_rack.dart';
import '../../core/theme/app_text_styles.dart';
import '../../core/time/business_time.dart' show formatWorkDate;
import '../../core/time/business_time_providers.dart' show businessTimeProvider;
import '../../core/utils/error_message.dart' show humanErrorMessage;
import '../../core/widgets/app_compartment_tile.dart';
import '../../core/widgets/detail/detail_activity_timeline.dart';
import '../../core/widgets/detail/detail_attachment_row.dart';
import '../../core/widgets/detail/detail_facts_grid.dart';
import '../../core/widgets/detail/detail_hero.dart';
import '../../core/widgets/detail/detail_scaffold.dart';
import '../../core/widgets/detail/detail_section.dart';
import '../../core/widgets/geo_map_card.dart';
import '../../core/widgets/widgets.dart';
import '../../data/api/dio_client.dart';
import '../../data/attachments/attachment_content_cache.dart';
import '../../data/entitlements/entitlement_providers.dart'
    show cachedEntitlementProvider;
import '../../data/local/app_database.dart';
import '../../data/sync/connectivity_provider.dart';
import '../../data/sync/sync_service.dart';
import '../../data/tickets/pending_ticket_attachment_state.dart';
import '../../data/tickets/ticket_attachment_upload_queue_watcher.dart';
import '../../data/tickets/ticket_deletion.dart';
import '../../presentation/providers/clock_disagreement_provider.dart';
import '../../presentation/providers/schedule_providers.dart';
import '../admin/admin_api_client.dart';
import '../calendario/calendario_providers.dart' show formatMinutes;
import '../calendario/widgets/schedule_info_sheet.dart';
import '../cantiere/cantiere_providers.dart';
import '../checklist/checklist_providers.dart';
import '../checklist/ticket_asset_checklists_card.dart';
import '../rapportino/create_draft.dart';
import '../rapportino/draft_for_ticket.dart';
import 'schedule_report_draft.dart';
import '../timbra/clock_disagreement_note.dart';
import 'control_group_accordion.dart';
import 'edit_ticket_screen.dart';
import 'ticket_detail_api_client.dart';
import 'ticket_label.dart';
import 'ticket_materiali_editor.dart';
import 'ticket_providers.dart';
import 'ticket_timer_hero.dart';
import 'steps/step_assegnazione.dart' show techniciansProvider;
import 'ticket_workflow_api_client.dart';

import 'package:uuid/uuid.dart';
import 'package:tasktap_mobile/core/theme/app_palette.dart';
import 'package:tasktap_mobile/core/theme/app_spacing.dart';
import '../../core/i18n/domain_lexicon.dart';
import '../../l10n/app_localizations.dart';

class TicketDetailScreen extends ConsumerStatefulWidget {
  const TicketDetailScreen({super.key, required this.ticketId});

  final String ticketId;

  @override
  ConsumerState<TicketDetailScreen> createState() => _TicketDetailScreenState();
}

class _TicketDetailScreenState extends ConsumerState<TicketDetailScreen> {
  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final ticketAsync = ref.watch(ticketByIdProvider(widget.ticketId));
    final statusMap = ref.watch(ticketStatusMapProvider).value ?? {};
    final typeMap = ref.watch(ticketTypeMapProvider).value ?? {};

    return ticketAsync.when(
      loading: () => DetailScaffold.loading(screenTitle: l10n.ticketDetailScreenTitle),
      // This reads the local mirror, so a failure here is the device's database, not the network.
      // It used to render `Errore: $e` — a Drift exception, full width, as the entire screen.
      // There is nothing a technician can do about it except back out, so say that.
      error: (e, _) => DetailScaffold.unavailable(
        screenTitle: l10n.ticketDetailScreenTitle,
        icon: LucideIcons.alertTriangle,
        title: l10n.ticketDetailUnreadableTitle,
        reason: l10n.ticketDetailUnreadableReason,
      ),
      data: (ticket) {
        if (ticket == null) {
          return DetailScaffold.unavailable(
            screenTitle: l10n.ticketDetailScreenTitle,
            icon: LucideIcons.xCircle,
            title: l10n.ticketDetailNotFoundTitle,
            reason: l10n.ticketDetailNotFoundReason,
          );
        }
        return _TicketDetailBody(
          ticket: ticket,
          statusMap: statusMap,
          typeMap: typeMap,
        );
      },
    );
  }
}

class _TicketDetailBody extends ConsumerWidget {
  const _TicketDetailBody({
    required this.ticket,
    required this.statusMap,
    required this.typeMap,
  });

  final Ticket ticket;
  final Map<int, String> statusMap;
  final Map<int, String> typeMap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final domain = ref.watch(domainLexiconProvider);
    final statusName = statusMap[ticket.statusId] ?? '';
    final typeName = typeMap[ticket.typeId] ?? '';
    final entitlement = ref.watch(cachedEntitlementProvider).value;
    // Editing the ticket, assigning it, taking it in charge and moving its status are all one
    // write permission server-side (`interventi.ticket.write`). Starting a rapportino is a
    // different catalogue entry: a technician may be able to document work on a ticket without
    // being allowed to rewrite the ticket itself.
    final canWriteTicket = capabilityHeld(
      entitlement,
      'interventi.ticket.write',
    );
    final canWriteReport = capabilityHeld(
      entitlement,
      'rapportini.report.write',
    );
    // `/altro/commesse/:id` requires `commesse.commessa.read`; without it the fact stays readable
    // text instead of a link that only dead-ends at /forbidden.
    final canReadCommessa = capabilityHeld(
      entitlement,
      'commesse.commessa.read',
    );
    final reference = ticketReference(ticket.numero);
    final dateLabel = DateFormat(
      'dd/MM/yyyy HH:mm',
      'it',
    ).format(ticket.createdAt.toLocal());
    final closedLabel = ticket.closedAt != null
        ? DateFormat('dd/MM/yyyy', 'it').format(ticket.closedAt!.toLocal())
        : '—';

    // A closed ticket is finished work: no report and no AI draft may be started on it. Decided
    // from the tenant's own closing status flag (plus `closedAt`, for the sync-lag cases — see
    // [ticketIsClosed]), not from `closedAt` alone: closing from this very screen writes the new
    // `statusId`, and that is what the hero actions have to react to immediately.
    final closed = ticketIsClosed(
      ticket,
      ref.watch(closedTicketStatusIdsProvider).value ?? const {},
    );

    final customerAsync = ref.watch(customerByIdProvider(ticket.customerId));
    final locationAsync = ref.watch(locationByIdProvider(ticket.locationId));

    final customerName = _syncedName(
      customerAsync.whenData((c) => c?.companyName),
      'Cliente non ancora scaricato',
    );
    final locationName = _syncedName(
      locationAsync.whenData((l) => l?.name),
      'Sede non ancora scaricata',
    );
    final phone = dialableNumber([
      locationAsync.value?.phone,
      customerAsync.value?.cellulare,
      customerAsync.value?.phone,
    ]);
    final locationAddress = [
      locationAsync.value?.address,
      locationAsync.value?.city,
      locationAsync.value?.postalCode,
    ].where((s) => s != null && s.isNotEmpty).join(', ');
    // Was the raw `assignedUserId` — a GUID, rendered at a technician as the answer to "who has
    // this job". Resolved from the synced colleagues mirror, so it still reads offline.
    final assignedId = ticket.assignedUserId;
    final tecnicoLabel = assignedId == null
        ? '—'
        : _syncedName(
            ref.watch(colleagueNameProvider(assignedId)),
            _unknownColleague,
          );

    // Feature audit module #11, Gap D: a technician working this ticket had no way to see the
    // contract it's tied to — contracts are only reachable via the admin-only /altro/contratti
    // route. This is read-only and deliberately small (name here, name/scadenza/condizioni in
    // the sheet it opens) — not a route to a full contract editor.
    final contractId = ticket.contractId;
    final contractAsync = contractId == null
        ? null
        : ref.watch(contractByIdProvider(contractId));
    // Same offline-vs-error distinction the contract row draws: offline with nothing in the
    // mirror is its own state ("Non disponibile offline"), not the same as the server saying the
    // contract does not exist.
    final contractLabel = contractAsync?.when(
      data: (c) => c?['name'] as String? ?? '—',
      loading: () => 'Caricamento…',
      error: (e, _) =>
          e is TicketDetailOfflineException ? 'Non disponibile offline' : '—',
    );

    // Feature audit module #13, Gap 6: mobile already syncs `Ticket.commessaId` but showed it
    // nowhere. Resolved the same way as the contract row above — through commessaByIdProvider,
    // which is online-then-mirror over the `commesse` reference cache.
    final commessaId = ticket.commessaId;
    final commessaAsync = commessaId == null
        ? null
        : ref.watch(commessaByIdProvider(commessaId));
    final commessaLabel = commessaAsync?.when(
      data: (c) => c?['codice'] as String? ?? '—',
      loading: () => 'Caricamento…',
      error: (e, _) =>
          e is TicketDetailOfflineException ? 'Non disponibile offline' : '—',
    );

    final disagreement = ref.watch(clockDisagreementProvider)[ticket.id];
    final runningWorklog = ref.watch(runningTicketWorklogProvider(ticket.id));
    final hasOwner = ticket.assignedUserId != null;

    // The label is the key for both the tile's icon and the sheet it opens, so the grid and its
    // content can never drift apart by position. 'Dettagli' needs fields already resolved here
    // rather than a ticketId-keyed provider, so its call site builds `_DettagliSheet` directly.
    Widget compartmentContent(String label) => label == 'Dettagli'
        ? _DettagliSheet(
            dateLabel: dateLabel,
            closedLabel: closedLabel,
            description: ticket.description,
            technicianNotes: ticket.technicianNotes,
          )
        : _sectionContent(label, ticket);

    // Everything the hero used to carry plus the contract / commessa it never could, in the order
    // the mockup's Sintesi grid reads: customer, site, technician, then the commercial links.
    final synthesisFacts = [
      DetailFact(
        label: domain.term('cliente').singular,
        value: customerName,
        onTap: () => context.push(AppRoutes.clientiDetail(ticket.customerId)),
      ),
      DetailFact(label: domain.term('sede').singular, value: locationName),
      DetailFact(label: domain.term('tecnico').singular, value: tecnicoLabel),
      if (commessaLabel != null)
        DetailFact(
          label: domain.term('commessa').singular,
          value: commessaLabel,
          onTap: commessaId == null || !canReadCommessa
              ? null
              : () => context.push('/altro/commesse/$commessaId'),
        ),
      if (contractLabel != null)
        DetailFact(
          label: domain.term('contratto').singular,
          value: contractLabel,
          onTap: () => _showContractSummarySheet(context, contractId!),
        ),
    ];

    final l10n = AppLocalizations.of(context)!;
    return DetailScaffold(
      screenTitle: l10n.ticketDetailScreenTitle,
      headerActions: [
        if (canWriteTicket)
          HeaderIconBtn(
            icon: LucideIcons.pencil,
            label: l10n.ticketDetailEdit,
            glass: true,
            onTap: () => _openEditTicket(context, ticket),
          ),
        if (canWriteTicket)
          HeaderIconBtn(
            icon: LucideIcons.userCheck,
            label: l10n.ticketDetailAssign,
            glass: true,
            onTap: () => _showAssignSheet(context, ref, ticket),
          ),
        // Delete sits here, beside the ticket's other actions, for the one person who may
        // perform it: a tenant admin, the same `sistema.tenant.admin` capability the server's
        // own `[RequirePermission]` on DELETE /api/tickets/{id} enforces. Not a swipe — a
        // swipe is triggerable by accident one-handed on a site and cannot be performed by a
        // keyboard/TalkBack user at all; this is a labelled header action behind a
        // confirmation dialog. See [_confirmDeleteServerTicket].
        CapabilityGate(
          capability: 'sistema.tenant.admin',
          child: HeaderIconBtn(
            icon: LucideIcons.trash2,
            label: l10n.ticketDetailDelete,
            glass: true,
            onTap: () => _confirmDeleteServerTicket(context, ref, ticket),
          ),
        ),
      ],
      // The job leads; the reference supports it. A long, dense detail page reads better at high
      // contrast outdoors than it would crammed onto a dark ground, so the shell stays light.
      hero: DetailHeroData(
        variant: DetailHeroVariant.operational,
        title: ticket.title,
        kicker: reference == null ? 'Ticket' : 'Ticket · $reference',
        kickerContext: _kickerContext(ticket.createdAt),
        // Who and where, two lines, under the title; the labelled fields live in Sintesi.
        subtitle:
            '$customerName · $locationName${locationAddress.isEmpty ? '' : ', $locationAddress'}\n'
            '${assignedId == null ? l10n.ticketDetailUnassigned : l10n.ticketDetailAssignedTo(tecnicoLabel)}',
        status: DetailStatus(label: statusName),
        heroCopy: runningWorklog == null
            ? null
            : Text.rich(
                TextSpan(
                  children: [
                    const TextSpan(text: 'Ingresso alle '),
                    TextSpan(
                      text: _clock(runningWorklog.startTime),
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        color: context.colors.ink,
                      ),
                    ),
                    const TextSpan(text: ' · sessione aperta'),
                  ],
                ),
              ),
        liveValue: TicketTimerLiveValue(ticketId: ticket.id),
        primaryAction: ticketTimerAction(
          context,
          ref,
          ticket.id,
          isClosed: closed,
        ),
        // Both report secondary actions mint a rapportino for this ticket, and a closed ticket is
        // finished work: the server would take the submit and leave the ticket closed. The
        // expanded row says why and where the way back is (the status pill reopens it).
        //
        // "Timbra cantiere" is independent of the ticket's own workflow: it only makes sense when
        // this ticket is linked to a cantiere, and it opens the cantiere clock rather than
        // pretending the ticket timer is a cantiere punch.
        secondaryActions: [
          if (hasOwner && !closed && canWriteReport) ...[
            // Two ways to the same outcome, and the assistant leads: on site the technician can
            // TALK the report into existence instead of filling four tiles with a gloved hand.
            // The hero's timer stays the screen's primary action; this is the first of the
            // secondaries, so it keeps the filled style and the manual form follows as the ghost.
            DetailAction(
              label: 'Assistente AI',
              icon: const Icon(LucideIcons.sparkles, size: 16),
              onPressed: () => context.push(
                AppRoutes.rapportiniCopilot(ticketId: ticket.id),
              ),
            ),
            DetailAction(
              label: 'Crea report',
              icon: const Icon(LucideIcons.fileEdit, size: 16),
              onPressed: () =>
                  _createRapportino(context, ref, ticket, locationAddress),
            ),
          ],
          if (ticket.cantiereId != null)
            DetailAction(
              label: 'Timbra cantiere',
              onPressed: () => context.push(
                AppRoutes.cantiereTimbraPath(
                  cantiereId: ticket.cantiereId!,
                  ticketId: ticket.id,
                ),
              ),
            ),
        ],
      ),
      expandedExtra: Padding(
        padding: const EdgeInsets.only(bottom: AppSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Status pill + type chip + the two workflow controls. Changing a status is editing
            // the thing the pill displays, so they belong in the same row.
            _TicketStatusRow(
              ticket: ticket,
              statusName: statusName,
              typeName: typeName,
              canWrite: canWriteTicket,
            ),

            if (hasOwner && closed)
              Padding(
                padding: const EdgeInsets.only(top: AppSpacing.md),
                child: InlineAlert(
                  icon: LucideIcons.lock,
                  color: context.colors.amber,
                  message:
                      'Intervento chiuso: per registrare ore o un nuovo rapporto riaprilo '
                      'dallo stato qui sopra.',
                ),
              ),

            // The old timer bar surfaced this; the hero's live value cannot, because the warning
            // is about a completed session rather than the timer's current state.
            if (disagreement != null)
              Padding(
                padding: const EdgeInsets.only(top: AppSpacing.md),
                child: ClockDisagreementNote(
                  seconds: disagreement,
                  onDismiss: () => ref
                      .read(clockDisagreementProvider.notifier)
                      .dismiss(ticket.id),
                ),
              ),
          ],
        ),
      ),
      sections: [
        // Ordered by who is holding the phone.
        //
        // This was a pinned horizontal strip (four tabs fit a phone, the rest sat past the visible
        // edge), then an accordion (every name on screen, but the page grew as long as whichever
        // section was open, and a technician had to scroll past a long one to reach the next).
        // Now a grid of compartments: every name is on screen at a constant size regardless of
        // what is open, and opening one is a bottom sheet over the ticket rather than the ticket
        // itself growing and shrinking underneath you. The order survives from the tab era for the
        // same reason it was chosen then — Dettagli/Report/Controllo/Allegati/Ore is the
        // technician's own path through a ticket; Pianificazioni, Fabbisogno, Asset and Storico are
        // office/lookup concerns and sit lower, not removed.
        DetailSectionData(
          title: l10n.ticketDetailSectionActivity,
          trailing: DetailSectionLink(
            label: l10n.ticketDetailOpen,
            onTap: () => openCompartmentSheet(
              context,
              label: 'Ore',
              content: compartmentContent('Ore'),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // The latest worklog and history events, from the providers the Ore / Storico
              // compartments below already read. The compartments keep the full detail.
              _TicketActivityTimeline(ticketId: ticket.id),
              _TicketCompartmentGrid(
                labels: [l10n.ticketDetailTabOre, l10n.ticketDetailTabHistory],
                contentBuilder: compartmentContent,
              ),
            ],
          ),
        ),
        DetailSectionData(
          title: l10n.ticketDetailSectionSummary,
          trailing: DetailSectionMeta('${synthesisFacts.length} campi'),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              DetailFactsGrid(facts: synthesisFacts),
              const SizedBox(height: AppSpacing.base),
              _TicketCompartmentGrid(
                labels: [l10n.ticketDetailTabDetails],
                contentBuilder: compartmentContent,
              ),
            ],
          ),
        ),
        DetailSectionData(
          title: l10n.ticketDetailSectionRelations,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Cantiere chip — a one-line contextual fact. Only shown when this ticket is
              // actually linked to a cantiere; tapping it opens CantiereDetailScreen, which owns
              // "Timbra cantiere".
              if (ticket.cantiereId != null) ...[
                Consumer(
                  builder: (context, ref, _) {
                    final cantiereAsync = ref.watch(
                      cantiereByIdProvider(ticket.cantiereId!),
                    );
                    // Neutral fallback, not the raw GUID — the permanent label whenever the
                    // linked cantiere falls outside this technician's synced scope.
                    final label =
                        cantiereAsync.value?.name ?? 'Cantiere collegato';
                    return AppChip(
                      label: 'Cantiere: $label',
                      onTap: () => context.push(
                        AppRoutes.cantieriDetailPath(
                          ticket.cantiereId!,
                          ticketId: ticket.id,
                        ),
                      ),
                    );
                  },
                ),
                const SizedBox(height: AppSpacing.md),
              ],
              _TicketCompartmentGrid(
                labels: [domain.term('pianificazione').plural, l10n.ticketDetailTabNeeds, domain.term('asset').plural],
                contentBuilder: compartmentContent,
              ),
            ],
          ),
        ),
        DetailSectionData(
          title: 'Allegati',
          onTitleTap: () => openCompartmentSheet(
            context,
            label: 'Allegati',
            content: compartmentContent('Allegati'),
          ),
          trailing: _InlineAttachmentsMeta(
            ticketId: ticket.id,
            onOpen: () => openCompartmentSheet(
              context,
              label: 'Allegati',
              content: compartmentContent('Allegati'),
            ),
          ),
          child: _InlineAttachments(ticketId: ticket.id),
        ),
        DetailSectionData(
          title: l10n.ticketDetailSectionDocsMap,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Map / Naviga — a real gap the Vetro mockup's own `.mapcard` called for: an
              // address shown with no way to act on it.
              if (locationAddress.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: AppSpacing.base),
                  child: GeoMapCard(
                    pointAsync: ref.watch(
                      locationGeocodedLocationProvider(ticket.locationId),
                    ),
                    address: locationAddress,
                  ),
                ),
              if (phone != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: AppSpacing.base),
                  child: AppButton.ghost(
                    label: 'Chiama $phone',
                    onPressed: () => _call(context, phone),
                  ),
                ),
              _TicketCompartmentGrid(
                labels: [l10n.ticketDetailTabReport, domain.term('controllo').singular],
                contentBuilder: compartmentContent,
              ),
              SizedBox(height: context.fabSafeBottom),
            ],
          ),
        ),
      ],
      // Everything this body renders — the ticket, its customer, sede, contract, commessa and
      // cantiere — is read from the synced mirror, so a delta sync is the whole refresh; there is
      // no server read behind this screen to re-issue. The compartment sheets fetch when opened.
      onRefresh: () => refreshWithFeedback(context, ref),
    );
  }

  Future<void> _call(BuildContext context, String number) async {
    var opened = false;
    try {
      opened = await openDialer(number);
    } catch (_) {
      // Reported below: a device with no dialler throws instead of answering false.
    }
    if (!opened && context.mounted) {
      showAppToast(
        context,
        message: 'Impossibile avviare la chiamata al numero $number.',
        tone: ToastTone.error,
      );
    }
  }

  Future<void> _createRapportino(
    BuildContext context,
    WidgetRef ref,
    Ticket ticket,
    String locationAddress,
  ) async {
    // Same rule the bar applies, re-checked at the point of use: a closure that lands between the
    // rebuild and the tap must not slip a rapportino onto work the office considers finished.
    if (ticketIsClosed(
      ticket,
      ref.read(closedTicketStatusIdsProvider).value ?? const {},
    )) {
      showAppToast(
        context,
        message:
            'Intervento chiuso: riaprilo dal suo stato per creare un rapporto.',
        tone: ToastTone.warning,
      );
      return;
    }

    // A ticket can already have a Bozza — this button used to mint a second one silently on every
    // press, leaving rows indistinguishable to the office and to the technician. Ask before
    // creating; a dismissed dialog creates nothing.
    final existing = await editableDraftsForTicket(
      ref.read(appDatabaseProvider),
      ticket.id,
    );
    if (!context.mounted) return;
    if (existing.isNotEmpty) {
      // Built here rather than inline in the switch: this is the only use of `context`, and it now
      // happens strictly before the await, so the mounted check above covers it.
      final asking = askAboutExistingDraft(context, drafts: existing);
      switch (await asking) {
        case ExistingDraftChoice.openExisting:
          if (!context.mounted) return;
          await openEditableDraft(context, ref, existing.first);
          return;
        case ExistingDraftChoice.createNew:
          break;
        case ExistingDraftChoice.cancelled:
          return;
      }
    }
    final id = await createLocalDraft(
      ref,
      title: 'Rapporto di intervento — ${ticket.title}',
      locationId: ticket.locationId,
      ticketId: ticket.id,
      customerId: ticket.customerId,
      // The ticket's own tenant, rather than whatever row the mirror lookup finds first.
      tenantId: ticket.tenantId,
      // Same address GeoMapCard already shows on this screen — a technician who needed it
      // typed by hand every single time is exactly the friction "prefill everything possible"
      // is about.
      workAddress: locationAddress.isEmpty ? null : locationAddress,
    );
    if (!context.mounted) return;
    if (id == null) {
      showAppToast(
        context,
        message: 'Accedi per creare un rapporto di intervento.',
        tone: ToastTone.warning,
      );
      return;
    }
    context.push(AppRoutes.rapportiniEditor(id));
  }

  /// Pushed rather than a sheet: [EditTicketScreen] reuses the create-wizard's own step widgets
  /// (StepClienteSede / StepDettagliTicket), which are built to fill a page, not to sit inside a
  /// DraggableScrollableSheet the way the compartment tabs do.
  void _openEditTicket(BuildContext context, Ticket ticket) {
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => EditTicketScreen(ticketId: ticket.id)),
    );
  }

  void _showAssignSheet(BuildContext context, WidgetRef ref, Ticket ticket) {
    final api = ref.read(adminApiClientProvider);
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) => _AssignSheet(api: api, ticket: ticket),
    );
  }

  /// Permanently deletes a server-side ticket, after confirmation.
  ///
  /// The action that reaches here is hidden behind [CapabilityGate] on `sistema.tenant.admin` — the
  /// exact permission the backend's `[RequirePermission]` on `DELETE /api/tickets/{id}` enforces —
  /// so the two agree on who may delete.
  ///
  /// Offline, [TicketDeletionService] refuses rather than queueing (there is no delete outbox), and
  /// that refusal is shown plainly. Any other failure shows the server's own sentence
  /// ([TicketWorkflowFailure.message]) rather than a generic line — the backend wrote it to explain
  /// a refusal a technician can act on.
  Future<void> _confirmDeleteServerTicket(
    BuildContext context,
    WidgetRef ref,
    Ticket ticket,
  ) async {
    final confirmed = await confirmDeleteDialog(
      context,
      title: 'Eliminare il ticket?',
      message:
          '"${ticket.title}" verrà eliminato definitivamente, anche sul server.',
    );
    if (!confirmed || !context.mounted) return;

    try {
      await ref
          .read(ticketDeletionServiceProvider)
          .deleteServerTicket(
            ticketId: ticket.id,
            isOnline: ref.read(isOnlineProvider),
          );
      if (context.mounted) {
        showAppToast(
          context,
          message: 'Ticket eliminato',
          tone: ToastTone.success,
        );
        context.pop(true);
      }
    } on TicketDeleteOfflineException catch (e) {
      if (context.mounted) {
        showAppToast(context, message: e.toString(), tone: ToastTone.error);
      }
    } on TicketWorkflowFailure catch (e) {
      if (context.mounted) {
        showAppToast(context, message: e.message, tone: ToastTone.error);
      }
    } catch (e) {
      if (context.mounted) {
        showAppToast(
          context,
          message: humanErrorMessage(e, azione: 'eliminare il ticket'),
          tone: ToastTone.error,
        );
      }
    }
  }

  /// Feature audit module #11, Gap D — read-only contract summary, opened from the "Contratto"
  /// row above. Deliberately just a sheet, not a route: the contract editor itself stays behind
  /// the admin-only /altro/contratti path, and this technician-facing surface only needs to
  /// answer "what contract is this ticket under, and when/on what terms".
  void _showContractSummarySheet(BuildContext context, String contractId) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) => _ContractSummarySheet(contractId: contractId),
    );
  }
}

/// Read-only Nome/Scadenza/Condizioni for the contract a ticket is tied to. See
/// [_TicketDetailBody._showContractSummarySheet]'s doc comment for why this is a sheet and not a
/// route into the admin contract editor.
class _ContractSummarySheet extends ConsumerWidget {
  const _ContractSummarySheet({required this.contractId});

  final String contractId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(contractByIdProvider(contractId));

    return SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Padding(
            padding: EdgeInsets.only(top: 10, bottom: AppSpacing.xs),
            child: SheetHandle(),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.pagePadding,
              AppSpacing.base,
              AppSpacing.pagePadding,
              AppSpacing.base,
            ),
            child: async.when(
              loading: () => const Padding(
                padding: EdgeInsets.symmetric(vertical: AppSpacing.xxl),
                child: Center(child: CircularProgressIndicator()),
              ),
              error: (e, _) => const UnavailableState(
                titolo: 'Contratto non disponibile',
                motivo: 'Impossibile leggere i dati del contratto. Riprova quando torni online.',
              ),
              data: (contract) {
                if (contract == null) {
                  return const EmptyState(
                    icon: LucideIcons.fileText,
                    title: 'Contratto non trovato',
                    body: 'Il contratto collegato non è disponibile.',
                  );
                }
                final name = contract['name'] as String? ?? '—';
                final endDate = contract['endDate'] as String?;
                final scadenzaLabel = endDate != null
                    ? DateFormat(
                        'dd/MM/yyyy',
                        'it',
                      ).format(DateTime.parse(endDate))
                    : 'Nessuna data fine';
                final condizioni = contract['condizioni'] as String?;
                return Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    StepLabel(title: 'Contratto'),
                    const SizedBox(height: 4),
                    KeyVal(label: 'Nome', value: name),
                    KeyVal(label: 'Scadenza', value: scadenzaLabel),
                    KeyVal(
                      label: 'Condizioni',
                      value: condizioni != null && condizioni.isNotEmpty
                          ? condizioni
                          : '—',
                      showDivider: false,
                    ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// A titled paragraph inside the ticket's fact card.
///
/// Uses [StepLabel], the in-card heading, rather than [SectionTitle], the page-level one that was
/// nested here before — 18px with its own 20/19/10 padding, inside a card that already pads.
class _Prose extends StatelessWidget {
  const _Prose({required this.title, required this.body});

  final String title;
  final String body;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          StepLabel(title: title),
          const SizedBox(height: 4),
          Text(
            body,
            style: TextStyle(
              fontFamily: 'Archivo',
              fontSize: 13,
              color: context.colors.ink,
              height: 1.5,
            ),
          ),
        ],
      ),
    );
  }
}

/// Maps a compartment's label to its content widget. A switch on the label, not an index, so the
/// tile grid and its content can never drift apart by position — the label is the key both here
/// and in [_sectionIcon]. 'Dettagli' isn't here: it needs ticket fields already resolved by
/// `_TicketDetailBody`, not a ticketId-keyed provider, so its call site builds `_DettagliSheet`
/// directly instead of routing through this switch.
Widget _sectionContent(String label, Ticket ticket) => switch (label) {
  'Report' => _ReportTab(ticketId: ticket.id),
  'Controllo' => _ControlloTab(ticketId: ticket.id),
  'Asset' => _ProdottiTab(ticketId: ticket.id),
  'Allegati' => _AllegatiTab(ticketId: ticket.id),
  'Ore' => _OreTab(ticketId: ticket.id),
  'Pianificazioni' => _PianificazioniTab(ticket: ticket),
  'Fabbisogno' => _FabbisognoTab(ticketId: ticket.id),
  'Storico' => _StoricoTab(ticketId: ticket.id),
  _ => const SizedBox.shrink(),
};

/// Icon for a compartment tile. A switch on the same label set as [_sectionContent], kept
/// separate because the grid needs it before a tile is ever tapped (unlike the content, which is
/// built lazily on tap).
IconData _sectionIcon(String label) => switch (label) {
  'Dettagli' => LucideIcons.clipboardList,
  'Report' => LucideIcons.fileText,
  'Controllo' => LucideIcons.clipboardCheck,
  'Asset' => LucideIcons.wrench,
  'Allegati' => LucideIcons.paperclip,
  'Ore' => LucideIcons.clock,
  'Pianificazioni' => LucideIcons.calendarDays,
  'Fabbisogno' => LucideIcons.package,
  'Storico' => LucideIcons.history,
  _ => LucideIcons.circle,
};

/// The record's compartment grid, shared by all four sections. Same fixed geometry the ticket
/// screen always used; the caller supplies the labels and the builder that turns a tapped label
/// into its sheet content, so the grid stays a layout helper and never knows what a compartment
/// means.
class _TicketCompartmentGrid extends StatelessWidget {
  const _TicketCompartmentGrid({
    required this.labels,
    required this.contentBuilder,
  });

  final List<String> labels;
  final Widget Function(String label) contentBuilder;

  @override
  Widget build(BuildContext context) {
    return GridView(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 180,
        mainAxisSpacing: 10,
        crossAxisSpacing: 10,
        childAspectRatio: 1.5,
      ),
      children: [
        for (final label in labels)
          AppCompartmentTile(
            icon: _sectionIcon(label),
            label: label,
            onTap: () => openCompartmentSheet(
              context,
              label: label,
              content: contentBuilder(label),
            ),
          ),
      ],
    );
  }
}

/// The Dettagli compartment: what used to sit above the fold on every ticket, now read on demand.
class _DettagliSheet extends StatelessWidget {
  const _DettagliSheet({
    required this.dateLabel,
    required this.closedLabel,
    required this.description,
    required this.technicianNotes,
  });

  final String dateLabel;
  final String closedLabel;
  final String? description;
  final String? technicianNotes;

  @override
  Widget build(BuildContext context) {
    final hasDescription = description?.isNotEmpty ?? false;
    final hasNotes = technicianNotes?.isNotEmpty ?? false;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.pagePadding,
        AppSpacing.sm,
        AppSpacing.pagePadding,
        AppSpacing.xl,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          KeyVal(label: 'Data', value: dateLabel),
          KeyVal(
            label: 'Chiusura',
            value: closedLabel,
            showDivider: hasDescription || hasNotes,
          ),
          if (hasDescription) _Prose(title: 'Descrizione', body: description!),
          if (hasNotes) _Prose(title: 'Note tecnico', body: technicianNotes!),
        ],
      ),
    );
  }
}

/// Centered spinner used by every fetch-on-demand tab while loading.
class _TabLoading extends StatelessWidget {
  const _TabLoading();

  @override
  Widget build(BuildContext context) {
    return const Center(
      child: Padding(
        padding: EdgeInsets.all(AppSpacing.xxl),
        child: CircularProgressIndicator(),
      ),
    );
  }
}

/// Shown when a fetch-on-demand tab's request fails. Distinguishes "offline"
/// ([TicketDetailOfflineException] — say so plainly) from any other error
/// (network hiccup, 500, …), so neither is mistaken for the other and
/// neither is mistaken for a genuine empty list.
String _formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
}

String _formatQty(double qty) => qty == qty.truncateToDouble()
    ? qty.toStringAsFixed(0)
    : qty.toStringAsFixed(1);

// ── Report tab ───────────────────────────────────────────────────────────────

class _ReportTab extends ConsumerWidget {
  const _ReportTab({required this.ticketId});

  final String ticketId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final reportsAsync = ref.watch(ticketReportsProvider(ticketId));

    return reportsAsync.when(
      loading: () => const _TabLoading(),
      error: (e, _) => UnavailableState.forFetchError(
        icon: LucideIcons.fileText,
        offline: e is TicketDetailOfflineException,
        // Offline the tab reads the local mirror (O-8a/O-8b): it only lands here when none of the
        // ticket's reports has reached this phone yet — a download awaited, not a missing report.
        offlineTitle: 'Rapporti di intervento non ancora sul telefono',
        offlineBody:
            'I rapporti di intervento di questo ticket si sincronizzano quando '
            'torni online. Riprova più tardi.',
        errorTitle: 'Impossibile caricare i rapporti di intervento',
        errorBody: 'Si è verificato un errore durante il caricamento. Riprova più tardi.',
      ).paddedForTab(),
      data: (reports) {
        if (reports.isEmpty) {
          return const _EmptyTab(
            icon: LucideIcons.fileText,
            label: 'Nessun rapporto di intervento',
            body: 'Non ci sono rapporti di intervento registrati per questo ticket.',
          );
        }
        return Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.pagePadding,
            AppSpacing.md,
            AppSpacing.pagePadding,
            0,
          ),
          child: Column(
            children: reports.map((r) {
              final dateLabel = DateFormat(
                'dd/MM/yyyy HH:mm',
                'it',
              ).format(r.createdAt.toLocal());
              return ListRow(
                leading: Icon(
                  LucideIcons.fileText,
                  size: 20,
                  color: context.colors.inkMuted,
                ),
                title: r.title.isNotEmpty ? r.title : 'Rapporto di intervento',
                subtitle: dateLabel,
                meta: StatusPill(stato: r.statoLabel, small: true),
                showDivider: r != reports.last,
                // The row used to be inert: a technician could list a ticket's rapportini but never
                // read one. The read-only view loads the local mirror by id and says so plainly when
                // the report has not reached this phone yet (same destination the push deep-link uses).
                onTap: () => context.push(AppRoutes.rapportiniView(r.id)),
              );
            }).toList(),
          ),
        );
      },
    );
  }
}

// ── Prodotti tab ─────────────────────────────────────────────────────────────

/// The prodotti in assistenza this ticket covers, each opening its card. Before this a technician
/// on a ticket had no way to see which machines the job was for, short of the Controllo checklist.
class _ProdottiTab extends ConsumerWidget {
  const _ProdottiTab({required this.ticketId});

  final String ticketId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final prodottiAsync = ref.watch(ticketProdottiProvider(ticketId));

    return prodottiAsync.when(
      loading: () => const _TabLoading(),
      error: (e, _) => UnavailableState.forFetchError(
        icon: LucideIcons.wrench,
        offline: e is TicketDetailOfflineException,
        offlineTitle: 'Asset non disponibili offline',
        offlineBody:
            'Gli asset di questo ticket non sono ancora stati scaricati su questo dispositivo: '
            'riprova quando torni online.',
        errorTitle: 'Impossibile caricare gli asset',
        errorBody: 'Si è verificato un errore durante il caricamento. Riprova più tardi.',
      ).paddedForTab(),
      data: (prodotti) {
        if (prodotti.isEmpty) {
          return const _EmptyTab(
            icon: LucideIcons.wrench,
            label: 'Nessun asset',
            body: 'Nessun asset è collegato a questo ticket.',
          );
        }
        return Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.pagePadding,
            AppSpacing.md,
            AppSpacing.pagePadding,
            0,
          ),
          child: Column(
            children: [
              for (var i = 0; i < prodotti.length; i++)
                _ProdottoRow(
                  prodotto: prodotti[i],
                  isLast: i == prodotti.length - 1,
                ),
            ],
          ),
        );
      },
    );
  }
}

class _ProdottoRow extends StatelessWidget {
  const _ProdottoRow({required this.prodotto, required this.isLast});

  final Map<String, dynamic> prodotto;
  final bool isLast;

  @override
  Widget build(BuildContext context) {
    String? text(String key) {
      final v = prodotto[key] as String?;
      return (v == null || v.trim().isEmpty) ? null : v.trim();
    }

    final name = text('name') ?? 'Asset';
    final codice = text('codice');
    final serial = text('serialNumber');
    final brandModel = [
      text('marchio'),
      text('modello'),
    ].whereType<String>().join(' ');
    final subtitle = [
      ?codice,
      if (serial != null) 'S/N: $serial',
      if (brandModel.isNotEmpty) brandModel,
    ].join(' · ');
    final id = prodotto['id'] as String?;

    return ListRow(
      leading: const RowIconTile(icon: LucideIcons.wrench),
      title: name,
      subtitle: subtitle.isEmpty ? null : subtitle,
      showDivider: !isLast,
      // The card is the same screen the Altro > Prodotti list opens; passing the row as `extra`
      // saves it a second fetch.
      onTap: id == null
          ? null
          : () => context.push('/altro/prodotti/$id', extra: prodotto),
    );
  }
}

// ── Controllo tab ────────────────────────────────────────────────────────────

class _ControlloTab extends ConsumerWidget {
  const _ControlloTab({required this.ticketId});

  final String ticketId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final controlsAsync = ref.watch(ticketControlsProvider(ticketId));
    // Asset checklists come from the local mirror; the ticket-level list below is answered by
    // [ticketControlsProvider] from the REST read online and from that same mirror offline. A
    // ticket without assets renders exactly as before — [TicketChecklist.hasAssetChecklists], not
    // `hasAnything`, so ticket-level rows alone never put the asset card on this tab.
    final showAssets =
        ref
            .watch(ticketChecklistProvider(ticketId))
            .value
            ?.hasAssetChecklists ??
        false;
    final assetCard = TicketAssetChecklistsCard(ticketId: ticketId);
    Widget wrap(Widget ticketLevel) => showAssets
        ? Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [assetCard, ticketLevel],
          )
        : ticketLevel;

    return controlsAsync.when(
      loading: () => wrap(const _TabLoading()),
      error: (e, _) => wrap(
        UnavailableState.forFetchError(
          icon: LucideIcons.clipboardCheck,
          offline: e is TicketDetailOfflineException,
          offlineTitle: 'Controlli non disponibili offline',
          offlineBody:
              'Il checklist di questo ticket non è ancora stato scaricato su questo dispositivo: '
              'riprova quando torni online.',
          errorTitle: 'Impossibile caricare i controlli',
          errorBody: 'Si è verificato un errore durante il caricamento. Riprova più tardi.',
        ).paddedForTab(),
      ),
      data: (groups) {
        final flat = flattenTicketControls(groups);
        if (flat.isEmpty) {
          return showAssets
              ? assetCard
              : const _EmptyTab(
                  icon: LucideIcons.clipboardCheck,
                  label: 'Nessun controllo previsto',
                  body:
                      'Questo ticket non ha un template di manutenzione collegato: non è previsto '
                      'alcun controllo per questo intervento.',
                );
        }
        return wrap(
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.pagePadding,
              AppSpacing.md,
              AppSpacing.pagePadding,
              0,
            ),
            child: ControlGroupAccordion(
              groups: groups,
              controlBuilder: (f) => _TicketControlStatusCard(flat: f),
              summaryFor: (controls) =>
                  '${controls.where((c) => c.status != 'Pending').length}/${controls.length}',
            ),
          ),
        );
      },
    );
  }
}

class _TicketControlStatusCard extends StatelessWidget {
  const _TicketControlStatusCard({required this.flat});

  final FlatTicketControl flat;

  @override
  Widget build(BuildContext context) {
    final c = flat.control;
    final (icon, color) = switch (c.status) {
      'Completed' => (LucideIcons.checkCircle, context.colors.green),
      'NotApplicable' => (LucideIcons.xCircle, context.colors.inkMuted),
      _ => (LucideIcons.square, context.colors.inkDisabled),
    };
    final valueLabel = _valueLabel(c);

    return AppCard(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.base,
        vertical: 10,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (flat.groupPath.isNotEmpty)
                  Text(
                    flat.groupPath,
                    style: TextStyle(
                      color: context.colors.inkMuted,
                      fontSize: 11,
                    ),
                  ),
                Text(
                  c.label,
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 13,
                    color: context.colors.ink,
                  ),
                ),
                if (valueLabel != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      valueLabel,
                      style: TextStyle(
                        color: context.colors.inkMuted,
                        fontSize: 12,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  String? _valueLabel(TicketControlDto c) {
    switch (c.type) {
      // Same split as the editable field: a tick is an assertion read back as "Spuntato", only a
      // TrueFalse control answers Sì/No. Collapsing them here made a checkbox look like the
      // wrong control type on the one screen a technician re-reads after the fact.
      case ControlType.checkbox:
        if (c.boolValue == null) return null;
        return c.boolValue! ? 'Spuntato' : 'Non spuntato';
      case ControlType.trueFalse:
        if (c.boolValue == null) return null;
        return c.boolValue! ? 'Sì' : 'No';
      case ControlType.dateTime:
        if (c.dateValue == null) return null;
        return DateFormat('dd/MM/yyyy', 'it').format(c.dateValue!.toLocal());
      case ControlType.number:
        return c.numberValue?.toString();
      case ControlType.text:
      case ControlType.options:
      case ControlType.unknown:
        return c.stringValue;
    }
  }
}

/// `HH:mm` for a time-of-day [Duration] (a worklog's start/end).
String _clock(Duration d) =>
    '${d.inHours.toString().padLeft(2, '0')}:${d.inMinutes.remainder(60).toString().padLeft(2, '0')}';

/// The muted part of the hero's kicker row: `OGGI` for a ticket opened today, else its date.
String _kickerContext(DateTime createdAt) {
  final created = createdAt.toLocal();
  final now = DateTime.now();
  if (created.year == now.year &&
      created.month == now.month &&
      created.day == now.day) {
    return 'Oggi';
  }
  return DateFormat('dd/MM/yyyy', 'it').format(created);
}

/// How many timeline events the Attività section shows before deferring to the full compartments.
const int _timelineLimit = 4;

/// The latest activity on a ticket, newest [_timelineLimit] events in chronological order.
///
/// Computed once per input change, not per build. Worklogs come from [ticketWorklogsProvider]
/// (already watched by the hero's timer, so it adds no request); field changes come from
/// [ticketHistoryMirrorProvider], the local mirror, so opening the page never fetches history —
/// the Storico sheet does that on demand. An error or empty answer contributes no events.
///
/// Times are instants shown in the device zone: a worklog's `workDate` + `startTime` is a Rome
/// wall-clock label, converted with `BusinessTime.instantOfLegacyLabel` exactly as the hero's
/// elapsed clock does, and history instants are UTC; both go through `.toLocal()`.
final _ticketTimelineProvider = Provider.autoDispose
    .family<List<DetailActivityEvent>, String>((ref, ticketId) {
      final worklogs =
          ref.watch(ticketWorklogsProvider(ticketId)).value ?? const [];
      final history =
          ref.watch(ticketHistoryMirrorProvider(ticketId)).value ?? const [];
      final statusMap = ref.watch(ticketStatusMapProvider).value ?? const {};
      final typeMap = ref.watch(ticketTypeMapProvider).value ?? const {};
      final businessTime = ref.watch(businessTimeProvider);
      final colleagueNames = _namesById(ref.watch(allColleaguesProvider).value);
      final now = DateTime.now();

      String when(DateTime t) {
        final sameDay =
            t.year == now.year && t.month == now.month && t.day == now.day;
        return DateFormat(sameDay ? 'HH:mm' : 'dd/MM HH:mm', 'it').format(t);
      }

      final entries = <(DateTime, DetailActivityEvent)>[];
      for (final w in worklogs) {
        final start = businessTime
            .instantOfLegacyLabel(w.workDate, w.startTime)
            .toLocal();
        entries.add((
          start,
          DetailActivityEvent(
            time: when(start),
            title: w.isRunning ? 'Intervento in corso' : 'Intervento avviato',
            meta: [
              if (w.isManualEntry) 'inserimento manuale',
              if (w.description != null && w.description!.isNotEmpty)
                w.description!,
            ].join(' · ').nullIfEmpty,
            tone: DetailEventTone.good,
          ),
        ));
        if (!w.isRunning && w.endTime != null) {
          // Closed-session end = start instant + duration when known (survives an overnight
          // session); otherwise the end label in the same frame.
          final end =
              (w.duration != null
                      ? businessTime
                            .instantOfLegacyLabel(w.workDate, w.startTime)
                            .add(w.duration!)
                      : businessTime.instantOfLegacyLabel(
                          w.workDate,
                          w.endTime!,
                        ))
                  .toLocal();
          entries.add((
            end,
            DetailActivityEvent(
              time: when(end),
              // A stopped timer, not a closed ticket.
              title: 'Lavoro terminato',
              meta: w.duration == null ? null : 'Durata ${_hhmm(w.duration!)}',
            ),
          ));
        }
      }
      for (final h in history) {
        final at = h.changedAt.toLocal();
        entries.add((
          at,
          DetailActivityEvent(
            time: when(at),
            title: _StoricoTab._fieldLabel(h.fieldName),
            meta: _StoricoTab._change(h, statusMap, typeMap, colleagueNames),
            tone: h.fieldName == 'StatusId'
                ? DetailEventTone.warn
                : DetailEventTone.neutral,
          ),
        ));
      }

      entries.sort((a, b) => b.$1.compareTo(a.$1));
      return [
        for (final e in entries.take(_timelineLimit).toList().reversed) e.$2,
      ];
    });

class _TicketActivityTimeline extends ConsumerWidget {
  const _TicketActivityTimeline({required this.ticketId});

  final String ticketId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final events = ref.watch(_ticketTimelineProvider(ticketId));
    if (events.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.base),
      child: DetailActivityTimeline(events: events),
    );
  }
}

const _unknownColleague = 'Nome non ancora scaricato';

/// A name read from the mirror, never the record's id: blank-ish while the read is still running,
/// [missing] once the mirror has answered that it does not have it.
String _syncedName(AsyncValue<String?> name, String missing) => name.when(
  data: (n) => n ?? missing,
  error: (_, _) => missing,
  loading: () => '…',
);

/// Null until the colleagues have been read.
Map<String, String>? _namesById(List<Colleague>? colleagues) => colleagues == null
    ? null
    : {for (final c in colleagues) c.id: c.displayName};

extension on String {
  String? get nullIfEmpty => isEmpty ? null : this;
}

/// The trailing slot of the Allegati header: `N file` and the `APRI` link to the full list.
class _InlineAttachmentsMeta extends ConsumerWidget {
  const _InlineAttachmentsMeta({required this.ticketId, required this.onOpen});

  final String ticketId;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final count = ref.watch(
      ticketAttachmentsMirrorProvider(ticketId).select((a) => a.value?.length),
    );
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (count != null && count > 0) DetailSectionMeta('$count file'),
        DetailSectionLink(label: l10n.ticketDetailOpen, onTap: onOpen),
      ],
    );
  }
}

/// The ticket's attachments as inline rows. Tapping one opens it exactly as the full list does;
/// the full list (with the upload buttons and any pending uploads) sits behind the header's link.
class _InlineAttachments extends ConsumerWidget {
  const _InlineAttachments({required this.ticketId});

  final String ticketId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Mirror only: no request at page open. An empty mirror means "not known here", not "none".
    final attachments =
        ref.watch(ticketAttachmentsMirrorProvider(ticketId)).value ?? const [];

    if (attachments.isEmpty) {
      return Text(
        'Apri per vedere o aggiungere allegati.',
        style: AppTextStyles.bodySmall.copyWith(
          fontSize: 11,
          color: context.colors.inkMuted,
        ),
      );
    }

    final dio = ref.watch(dioProvider);
    return Column(
      children: [
        for (final a in attachments)
          DetailAttachmentRow(
            name: a.fileName,
            icon: const Icon(LucideIcons.paperclip),
            size: _formatBytes(a.sizeBytes),
            isLast: a == attachments.last,
            onTap: () => openAttachment(
              context,
              dio: dio,
              fileName: a.fileName,
              contentType: a.contentType,
              url: a.contentUrl,
              cache: ref.read(attachmentContentCacheProvider),
              contentRef: (
                allegatoId: a.id,
                contentHash: null,
                sizeBytes: a.sizeBytes,
                url: a.contentUrl,
              ),
            ),
          ),
      ],
    );
  }
}

// ── Allegati tab ─────────────────────────────────────────────────────────────

class _AllegatiTab extends ConsumerWidget {
  const _AllegatiTab({required this.ticketId});

  final String ticketId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final attachmentsAsync = ref.watch(ticketAttachmentsProvider(ticketId));
    final pending =
        ref.watch(pendingTicketAttachmentsProvider(ticketId)).value ?? const [];
    // For openAttachment below — contentUrl is a path on the TaskTap API itself, not an external
    // storage URL, so it needs this same authenticated client (see openAttachment's own doc
    // comment).
    final dio = ref.watch(dioProvider);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Always offered, regardless of whether the server list loaded, errored, or says
        // offline: a technician on site with no signal is exactly who most needs to be able to
        // capture a photo now rather than be told to come back later.
        Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.pagePadding,
            AppSpacing.md,
            AppSpacing.pagePadding,
            0,
          ),
          child: _AttachmentUploadButtons(ticketId: ticketId),
        ),
        if (pending.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.pagePadding,
              AppSpacing.base,
              AppSpacing.pagePadding,
              0,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'In sospeso (${pending.length})',
                  style: TextStyle(
                    fontFamily: 'Archivo',
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: context.colors.ink,
                  ),
                ),
                const SizedBox(height: 8),
                for (final a in pending) ...[
                  _PendingAttachmentRow(attachment: a),
                  const SizedBox(height: 8),
                ],
              ],
            ),
          ),
        attachmentsAsync.when(
          loading: () => const _TabLoading(),
          error: (e, _) => UnavailableState.forFetchError(
            icon: LucideIcons.paperclip,
            offline: e is TicketDetailOfflineException,
            offlineTitle: 'Allegati non ancora sul telefono',
            offlineBody:
                'Gli allegati di questo ticket si sincronizzano quando torni online: riprova più '
                'tardi.',
            errorTitle: 'Impossibile caricare gli allegati',
            errorBody: 'Si è verificato un errore durante il caricamento. Riprova più tardi.',
          ).paddedForTab(),
          data: (attachments) {
            if (attachments.isEmpty) {
              // Never claims there really is nothing when a pending upload is sitting above —
              // the empty state is about the server-confirmed list only.
              return pending.isNotEmpty
                  ? const SizedBox.shrink()
                  : const _EmptyTab(
                      icon: LucideIcons.paperclip,
                      label: 'Nessun allegato',
                      body: 'Non ci sono allegati caricati per questo ticket.',
                    );
            }
            return Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.pagePadding,
                AppSpacing.base,
                AppSpacing.pagePadding,
                0,
              ),
              child: Column(
                children: attachments.map((a) {
                  final dateLabel = DateFormat(
                    'dd/MM/yyyy HH:mm',
                    'it',
                  ).format(a.createdAt.toLocal());
                  return ListRow(
                    leading: Icon(
                      LucideIcons.paperclip,
                      size: 20,
                      color: context.colors.inkMuted,
                    ),
                    title: a.fileName,
                    subtitle: '${_formatBytes(a.sizeBytes)} · $dateLabel',
                    showDivider: a != attachments.last,
                    // Was inert — a row could only ever be read, never opened. contentType and
                    // contentUrl already came back from the server on every row; nothing tapped
                    // them.
                    onTap: () => openAttachment(
                      context,
                      dio: dio,
                      fileName: a.fileName,
                      contentType: a.contentType,
                      url: a.contentUrl,
                      cache: ref.read(attachmentContentCacheProvider),
                      // The server's attachment DTO carries no hash (ticket attachments predate
                      // the allegati hash column): the cache falls back to the id + size key.
                      contentRef: (
                        allegatoId: a.id,
                        contentHash: null,
                        sizeBytes: a.sizeBytes,
                        url: a.contentUrl,
                      ),
                    ),
                  );
                }).toList(),
              ),
            );
          },
        ),
      ],
    );
  }
}

/// Galleria / Fotocamera — picks a photo and hands it to [TicketAttachmentUploadQueue].
///
/// Mirrors StepMaterialiFold's `_pickImage` (the rapportino's established photo-capture pattern):
/// same package (`image_picker`), same `imageQuality: 80`, same "one honest sentence" failure
/// message for a local capture/read error. What differs is what happens to the file afterwards —
/// a rapportino photo is folded into the draft and uploaded when the whole rapportino submits;
/// here there is no parent draft, so the queue uploads (or offline-queues) it immediately.
class _AttachmentUploadButtons extends ConsumerStatefulWidget {
  const _AttachmentUploadButtons({required this.ticketId});

  final String ticketId;

  @override
  ConsumerState<_AttachmentUploadButtons> createState() =>
      _AttachmentUploadButtonsState();
}

class _AttachmentUploadButtonsState
    extends ConsumerState<_AttachmentUploadButtons> {
  bool _busy = false;

  Future<void> _pickImage(ImageSource source) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final picker = ImagePicker();
      final xfile = await picker.pickImage(source: source, imageQuality: 80);
      if (xfile == null) return;

      // Copy into the app's own `captures/` BEFORE anything queues it: a ticket attachment can sit
      // in the offline outbox for days, and image_picker's path is in purgeable temp storage — a
      // purge in between turns the queued photo into a permanent "non trovato" (audit F6). A copy
      // failure throws into the catch below, so the queue never receives a temp path.
      final store = await ref.read(captureStoreProvider.future);
      final captured = await store.save(
        xfile.path,
        fileName: xfile.name,
        // The plugin re-encodes to JPEG (imageQuality is set); an unknown extension is still jpeg.
        contentType: contentTypeForFileName(xfile.name, fallback: 'image/jpeg'),
      );

      // Rejected client-side, before it is ever queued or sent: a rejection after the file sat
      // in the offline outbox for a while would read as a delayed, unexplained failure.
      if (captured.sizeBytes > kMaxTicketAttachmentBytes) {
        // The pick was refused, so nothing will ever reference this copy — don't leave a 10 MB
        // orphan in the app's documents directory.
        await store.discard(captured);
        if (!mounted) return;
        showAppToast(
          context,
          message: 'File troppo grande: il limite per gli allegati è 10 MB. Scegline uno più piccolo.',
          tone: ToastTone.error,
        );
        return;
      }

      final isOnline = ref.read(isOnlineProvider);
      final outcome = await ref
          .read(ticketAttachmentUploadQueueProvider)
          .upload(
            ticketId: widget.ticketId,
            localPath: captured.path,
            fileName: captured.fileName,
            contentType: captured.contentType,
            sizeBytes: captured.sizeBytes,
            isOnline: isOnline,
          );

      if (!mounted) return;
      if (outcome.isQueuedOffline) {
        showAppToast(
          context,
          message:
              'Sei offline: la foto è stata salvata e verrà caricata automaticamente alla '
              'riconnessione.',
          tone: ToastTone.warning,
        );
      } else if (outcome.isSubmitted) {
        showAppToast(
          context,
          message: 'Allegato caricato',
          tone: ToastTone.success,
        );
      } else {
        showAppToast(
          context,
          message: outcome.error ?? 'Caricamento non riuscito.',
          tone: ToastTone.error,
        );
      }
    } catch (e) {
      // Local capture and file read — never a server call, so there is no status to interpret.
      // Mirrors StepMaterialiFold's own _pickImage catch for exactly this reason.
      if (mounted) {
        showAppToast(
          context,
          message: 'Foto non salvata. Riprova, e controlla lo spazio libero sul telefono.',
          tone: ToastTone.error,
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: AppButton.secondary(
            label: 'Galleria',
            icon: const Icon(LucideIcons.image),
            onPressed: _busy ? null : () => _pickImage(ImageSource.gallery),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: AppButton(
            label: 'Fotocamera',
            icon: const Icon(LucideIcons.camera),
            isLoading: _busy,
            onPressed: _busy ? null : () => _pickImage(ImageSource.camera),
          ),
        ),
      ],
    );
  }
}

/// One not-yet-confirmed attachment — offline, uploading, or failed. Mirrors
/// `_PendingTicketRow` on the ticket list (same three-state read, same colours), the established
/// pattern for "something local hasn't reached the server yet" in this app.
class _PendingAttachmentRow extends ConsumerWidget {
  const _PendingAttachmentRow({required this.attachment});

  final PendingTicketAttachment attachment;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = PendingTicketAttachmentState.fromString(attachment.state);
    final isFailed = state == PendingTicketAttachmentState.failed;

    final String subtitle = switch (state) {
      PendingTicketAttachmentState.pendingSync =>
        'In attesa di connessione — verrà caricato automaticamente',
      PendingTicketAttachmentState.submitting => 'Caricamento…',
      PendingTicketAttachmentState.failed =>
        'Caricamento non riuscito: ${attachment.error ?? 'errore sconosciuto'}',
      PendingTicketAttachmentState.submitted => 'Caricato',
    };

    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: isFailed ? context.colors.redSoft : context.colors.bg3,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        children: [
          Icon(
            isFailed ? LucideIcons.alertTriangle : LucideIcons.wifiOff,
            size: 18,
            color: isFailed ? context.colors.red : context.colors.inkMuted,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  attachment.fileName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontFamily: 'Archivo',
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: context.colors.ink,
                  ),
                ),
                Text(
                  subtitle,
                  style: TextStyle(
                    fontSize: 11,
                    color: context.colors.inkMuted,
                  ),
                ),
              ],
            ),
          ),
          if (isFailed) ...[
            const SizedBox(width: 8),
            AppButton(
              label: 'Riprova',
              size: AppButtonSize.sm,
              fullWidth: false,
              onPressed: () => ref
                  .read(ticketAttachmentUploadQueueProvider)
                  .retry(attachment.id),
            ),
          ],
        ],
      ),
    );
  }
}

// ── Fabbisogno tab ───────────────────────────────────────────────────────────

class _FabbisognoTab extends ConsumerStatefulWidget {
  const _FabbisognoTab({required this.ticketId});

  final String ticketId;

  @override
  ConsumerState<_FabbisognoTab> createState() => _FabbisognoTabState();
}

class _FabbisognoTabState extends ConsumerState<_FabbisognoTab> {
  bool _editing = false;

  /// Replaces the ticket's planned materials server-side, then mirrors the same values into the
  /// local Drift table `ticketMateriali` reads from (see `ticketMaterialiProvider`'s own doc
  /// comment: unlike the other detail tabs, Fabbisogno IS local-Drift-backed). `setMateriali` has
  /// no per-row server id to hand back (its own doc comment explains why), so the local rows get
  /// fresh client-generated ids — fine, since nothing tracks a Fabbisogno row's identity across a
  /// save; the next real sync reconciles them to the server's own ids transparently.
  Future<void> _onSave(List<TicketMaterialeWriteRow> rows) async {
    final api = ref.read(ticketDetailApiClientProvider);
    await api.setMateriali(widget.ticketId, rows);

    final ticket = await ref.readSettled(
      ticketByIdProvider(widget.ticketId).future,
    );
    if (ticket == null) {
      if (mounted) setState(() => _editing = false);
      return;
    }

    final db = ref.read(appDatabaseProvider);
    const uuid = Uuid();
    final now = DateTime.now().toUtc();
    await db.transaction(() async {
      await (db.delete(
        db.ticketMateriali,
      )..where((m) => m.ticketId.equals(widget.ticketId))).go();
      for (final row in rows) {
        await db
            .into(db.ticketMateriali)
            .insert(
              TicketMaterialiCompanion.insert(
                id: uuid.v4(),
                tenantId: ticket.tenantId,
                createdAt: now,
                updatedAt: Value(now),
                ticketId: widget.ticketId,
                materialeId: Value(row.materialeId),
                freeTextName: Value(row.freeTextName),
                quantity: row.quantity,
                unitOfMeasure: Value(row.unitOfMeasure),
                notes: Value(row.notes),
                magazzinoId: Value(row.magazzinoId),
                // Not knowable locally without a server round trip — the next sync corrects this
                // if a catalogue article has actually gone unavailable; same "cosmetic, self-
                // corrects on next sync" tolerance as the row's own client-generated id.
                isAvailable: const Value(true),
              ),
            );
      }
    });

    if (!mounted) return;
    setState(() => _editing = false);
    showAppToast(
      context,
      message: 'Fabbisogno aggiornato',
      tone: ToastTone.success,
    );
  }

  @override
  Widget build(BuildContext context) {
    final materialiAsync = ref.watch(ticketMaterialiProvider(widget.ticketId));

    return materialiAsync.when(
      loading: () => const _TabLoading(),
      error: (e, _) => UnavailableState.forFetchError(
        icon: LucideIcons.package,
        offline: e is TicketDetailOfflineException,
        offlineTitle: 'Fabbisogno non disponibile offline',
        offlineBody:
            'I materiali pianificati per questo ticket richiedono una connessione: '
            'riprova quando torni online.',
        errorTitle: 'Impossibile caricare il fabbisogno',
        errorBody: 'Si è verificato un errore durante il caricamento. Riprova più tardi.',
      ).paddedForTab(),
      data: (materiali) {
        if (_editing) {
          return Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.pagePadding,
              AppSpacing.md,
              AppSpacing.pagePadding,
              AppSpacing.xl,
            ),
            child: TicketMaterialiEditor(
              initialRows: materiali,
              onSave: _onSave,
              onCancel: () => setState(() => _editing = false),
            ),
          );
        }

        // The empty mirror only speaks for the tenant once this ticket has actually landed on the
        // phone — a ticket the device has never synced says nothing about what the office planned.
        // `!= false`, i.e. the plain answer stands while the check is still in flight: accusing
        // the phone of missing data it may well have would be the same error pointing the other
        // way.
        final ticketKnown =
            ref.watch(ticketMirrorKnownProvider(widget.ticketId)).value !=
            false;
        final l10n = AppLocalizations.of(context)!;

        return Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.pagePadding,
            AppSpacing.md,
            AppSpacing.pagePadding,
            0,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Align(
                alignment: Alignment.centerRight,
                child: AppButton.secondary(
                  label: l10n.ticketDetailEdit,
                  icon: const Icon(LucideIcons.pencil, size: 16),
                  size: AppButtonSize.sm,
                  onPressed: () => setState(() => _editing = true),
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
              if (materiali.isEmpty && ticketKnown)
                const _EmptyTab(
                  icon: LucideIcons.package,
                  label: 'Nessun fabbisogno',
                  body: 'Non ci sono materiali pianificati per questo ticket.',
                )
              else if (materiali.isEmpty)
                const _EmptyTab(
                  icon: LucideIcons.cloudOff,
                  label: 'Fabbisogno non ancora scaricato',
                  body:
                      'Il fabbisogno di questo ticket non è ancora arrivato su questo telefono. '
                      'Comparirà qui dopo la prossima sincronizzazione.',
                )
              else
                for (final m in materiali) ...[
                  ListRow(
                    leading: Icon(
                      LucideIcons.package,
                      size: 20,
                      color: m.disponibile
                          ? context.colors.inkMuted
                          : context.colors.red,
                    ),
                    title: m.nome,
                    subtitle: m.codice != null
                        ? '${m.codice} · ${_materialeQtyLabel(m)}'
                        : _materialeQtyLabel(m),
                    meta: !m.disponibile
                        ? const AppChip(label: 'Non disponibile', active: false)
                        : null,
                    showDivider: m != materiali.last,
                  ),
                ],
            ],
          ),
        );
      },
    );
  }
}

String _materialeQtyLabel(TicketMaterialeDto m) => m.unitaMisura != null
    ? '${_formatQty(m.quantita)} ${m.unitaMisura}'
    : _formatQty(m.quantita);

class _EmptyTab extends StatelessWidget {
  const _EmptyTab({
    required this.icon,
    required this.label,
    required this.body,
  });

  final IconData icon;
  final String label;
  final String body;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.pagePadding,
        0,
        AppSpacing.pagePadding,
        0,
      ),
      child: EmptyState(icon: icon, title: label, body: body),
    );
  }
}

class _PianificazioniTab extends ConsumerWidget {
  const _PianificazioniTab({required this.ticket});

  final Ticket ticket;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final schedulesAsync = ref.watch(schedulesForTicketProvider(ticket.id));
    final reports =
        ref.watch(ticketReportsProvider(ticket.id)).value ?? const <TicketReportSummary>[];

    return schedulesAsync.when(
      loading: () => const Center(
        child: Padding(
          padding: EdgeInsets.all(AppSpacing.xxl),
          child: CircularProgressIndicator(),
        ),
      ),
      // Siblings (Allegati, Materiali, Rapportini, Storico) use UnavailableState.forFetchError,
      // which also names the offline case. That split has no meaning here: this tab reads a pure
      // Drift stream (`schedulesForTicketProvider`), so it never throws
      // TicketDetailOfflineException — an error here is the local read itself failing.
      error: (e, _) => const UnavailableState(
        icon: LucideIcons.calendar,
        titolo: 'Impossibile leggere le pianificazioni',
        motivo: 'Si è verificato un errore leggendo i dati su questo telefono. Riprova più tardi.',
      ).paddedForTab(),
      data: (schedules) => schedules.isEmpty
          ? const _EmptyTab(
              icon: LucideIcons.calendarOff,
              label: 'Nessuna pianificazione',
              body: 'Le pianificazioni collegate a questo ticket appariranno qui.',
            )
          : Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.pagePadding,
                AppSpacing.md,
                AppSpacing.pagePadding,
                0,
              ),
              child: Column(
                children: schedules.map((s) {
                  final dateLabel = _scheduleRowLabel(s);
                  TicketReportSummary? report;
                  for (final r in reports) {
                    if (r.scheduleId == s.id) {
                      report = r;
                      break;
                    }
                  }
                  return ListRow(
                    leading: Icon(
                      LucideIcons.calendarDays,
                      size: 20,
                      color: context.colors.inkMuted,
                    ),
                    title: s.title.isNotEmpty ? s.title : 'Intervento',
                    subtitle: dateLabel,
                    meta: report != null
                        ? StatusPill(stato: report.statoLabel, small: true)
                        : TextButton(
                            onPressed: () => _createForSchedule(context, ref, s),
                            child: const Text('Crea rapportino'),
                          ),
                    showDivider: s != schedules.last,
                    // The row was inert: the box listed a ticket's schedules and offered no way to
                    // read one. Opens the same read-only card the calendar shows — not
                    // `/altro/pianificazioni/:id`, which is the editable office screen behind the
                    // `pianificazione.schedule.*` capabilities, and reading your own day should
                    // not cost a permission. Mirror-backed, so it opens with no signal.
                    onTap: () => showScheduleInfoSheet(context, s),
                  );
                }).toList(),
              ),
            ),
    );
  }

  Future<void> _createForSchedule(
    BuildContext context,
    WidgetRef ref,
    Schedule schedule,
  ) async {
    final db = ref.read(appDatabaseProvider);
    final existing = (await editableDraftsForTicket(db, ticket.id))
        .where((d) => d.scheduleId == schedule.id)
        .toList();
    if (!context.mounted) return;
    if (existing.isNotEmpty) {
      final choice = await askAboutExistingDraft(context, drafts: existing);
      if (choice == ExistingDraftChoice.cancelled) return;
      if (choice == ExistingDraftChoice.openExisting) {
        if (context.mounted) await openEditableDraft(context, ref, existing.first);
        return;
      }
    }

    final draft = scheduleReportDraft(
      ticketTitle: ticket.title,
      ticketId: ticket.id,
      ticketCustomerId: ticket.customerId,
      ticketLocationId: ticket.locationId,
      ticketTenantId: ticket.tenantId,
      scheduleId: schedule.id,
      scheduleLocationId: schedule.locationId,
      scheduleDayLabel: _scheduleRowLabel(schedule),
    );
    final id = await createLocalDraft(
      ref,
      title: draft.title,
      ticketId: draft.ticketId,
      scheduleId: draft.scheduleId,
      customerId: draft.customerId,
      locationId: draft.locationId,
      tenantId: draft.tenantId,
    );
    if (id == null) {
      if (context.mounted) {
        showAppToast(
          context,
          message: 'Accedi per creare un rapporto di intervento.',
          tone: ToastTone.warning,
        );
      }
      return;
    }
    if (context.mounted) context.push(AppRoutes.rapportiniEditor(id));
  }
}

/// "ven 10 lug · 08:00 – 17:00" — the day the office planned plus the hours they set.
///
/// The clock comes from `timeStartMinutes`/`timeEndMinutes`, never from `activityDate`: that is a
/// midnight stamp, so reading its time through `toLocal()` printed the device's UTC offset —
/// "02:00" every time, whatever hours were planned. An all-day schedule carries placeholder
/// bounds, so it shows the day alone, the same gate Calendario's views and the dashboard apply.
String _scheduleRowLabel(Schedule s) {
  final day = DateFormat('EEE d MMM', 'it').format(s.activityDate.toLocal());
  if (s.allDay) return day;
  return '$day · ${formatMinutes(s.timeStartMinutes)} – ${formatMinutes(s.timeEndMinutes)}';
}

class _AssignSheet extends ConsumerStatefulWidget {
  const _AssignSheet({required this.api, required this.ticket});

  final AdminApiClient api;
  final Ticket ticket;

  @override
  ConsumerState<_AssignSheet> createState() => _AssignSheetState();
}

class _AssignSheetState extends ConsumerState<_AssignSheet> {
  String? _selectedUserId;
  bool _isLoading = true;
  bool _isSaving = false;
  List<Map<String, dynamic>> _technicians = [];

  @override
  void initState() {
    super.initState();
    _selectedUserId = widget.ticket.assignedUserId;
    _loadTechnicians();
  }

  Future<void> _loadTechnicians() async {
    try {
      // The shared provider, not a direct call: online it is the live list, offline (or when the
      // call fails) the synced colleagues mirror, so assigning a ticket with the radio off offers
      // the same technicians instead of an empty dropdown.
      final techs = await ref.read(techniciansProvider.future);
      if (mounted) {
        setState(() {
          _technicians = techs;
          _isLoading = false;
          // The currently-assigned technician may no longer be in this list (deactivated, or
          // otherwise out of scope — see fetchTechnicians' own [activeOnly] doc comment) even
          // though the ticket still points at them. DropdownButtonFormField asserts there is
          // exactly zero or one item matching its value, so a stale id left in place here would
          // crash the sheet the moment it renders; falling back to unassigned keeps it valid.
          if (_selectedUserId != null &&
              !_technicians.any(
                (t) => (t['id'] as String?) == _selectedUserId,
              )) {
            _selectedUserId = null;
          }
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isLoading = false;
          // No technician list at all on a failed fetch — the same "value not in items" guard
          // as the success path above applies, just with an empty list.
          _selectedUserId = null;
        });
        showAppToast(
          context,
          message: 'Impossibile caricare i tecnici. Riprova.',
          tone: ToastTone.error,
        );
      }
    }
  }

  Future<void> _save() async {
    setState(() => _isSaving = true);
    try {
      await widget.api.assignTicket(widget.ticket.id, _selectedUserId);
      if (mounted) {
        showAppToast(
          context,
          message: 'Assegnazione aggiornata',
          tone: ToastTone.success,
        );
        Navigator.of(context).pop();
      }
    } catch (e) {
      if (mounted) {
        showAppToast(
          context,
          message: 'Impossibile salvare. Riprova.',
          tone: ToastTone.error,
        );
      }
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(
        AppSpacing.pagePadding,
        AppSpacing.pagePadding,
        AppSpacing.pagePadding,
        MediaQuery.of(context).viewInsets.bottom + 19,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Padding(
            padding: EdgeInsets.only(bottom: AppSpacing.md),
            child: SheetHandle(),
          ),
          Text(
            'Assegna tecnico',
            style: TextStyle(
              fontFamily: 'Archivo Narrow',
              fontSize: 17,
              fontWeight: FontWeight.w700,
              color: context.colors.ink,
            ),
          ),
          const SizedBox(height: 16),
          if (_isLoading)
            const Center(child: CircularProgressIndicator())
          else
            AppFieldShell(
              label: 'Tecnico',
              child: DropdownButtonFormField<String>(
                initialValue: _selectedUserId,
                items: [
                  const DropdownMenuItem(
                    value: null,
                    child: Text('Non assegnato'),
                  ),
                  ..._technicians.map(
                    (t) => DropdownMenuItem(
                      value: t['id'] as String,
                      child: Text(
                        t['displayName'] as String? ??
                            t['email'] as String? ??
                            '',
                      ),
                    ),
                  ),
                ],
                onChanged: (v) => setState(() => _selectedUserId = v),
              ),
            ),
          const SizedBox(height: 16),
          AppButton(
            label: _isSaving ? 'Salvataggio…' : 'Salva',
            isLoading: _isSaving,
            onPressed: _isSaving ? null : _save,
          ),
        ],
      ),
    );
  }
}

// ══════════════════════════════════════════════════════════════════════════════
// Status row: the two workflow controls
// ══════════════════════════════════════════════════════════════════════════════

/// The status pill (tap to change it) plus "Prendi in carico" when nobody owns the ticket.
///
/// `PUT /api/Tickets/{id}/status` and `POST /api/Tickets/{id}/self-assign` were both live with no
/// caller, so a technician could see a ticket was Aperto and unassigned and had no way to take it
/// or move it along.
///
/// ## Why the two refresh differently
///
/// The screen reads its ticket from the Drift mirror, so a server-only write leaves the row on
/// screen stale until the next sync — which is what the existing assign sheet does today.
///
/// A **status** change writes through to the mirror as well: the id we send is the id the server
/// accepted, so copying it locally states nothing we do not know. A **self-assign** does not. The
/// server sets `AssignedUserId` from its own notion of the caller, and this client's `AuthUser.id`
/// is not guaranteed to be that value — writing it locally would be guessing an identifier into a
/// record, which is the one thing this app does not do. So self-assign asks for a sync and lets
/// the server's answer land.
class _TicketStatusRow extends ConsumerStatefulWidget {
  const _TicketStatusRow({
    required this.ticket,
    required this.statusName,
    required this.typeName,
    required this.canWrite,
  });

  final Ticket ticket;
  final String statusName;
  final String typeName;

  /// Whether the seat may move this ticket's status or take it in charge. Without it the status
  /// pill stays on screen — it is also how the status is read — but is no longer a control.
  final bool canWrite;

  @override
  ConsumerState<_TicketStatusRow> createState() => _TicketStatusRowState();
}

class _TicketStatusRowState extends ConsumerState<_TicketStatusRow> {
  bool _busy = false;

  void _report(String message, {bool ok = false}) {
    if (!mounted) return;
    showAppToast(
      context,
      message: message,
      tone: ok ? ToastTone.success : ToastTone.error,
    );
  }

  Future<void> _selfAssign() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await ref
          .read(ticketWorkflowApiClientProvider)
          .selfAssign(widget.ticket.id);
      _report('Ticket assegnato a te.', ok: true);
      // No local write — see the class doc. The sync brings back whatever id the server actually
      // recorded, and the Drift stream under this screen updates itself when it lands.
      await ref.read(syncProvider.notifier).performSync();
    } on TicketWorkflowFailure catch (e) {
      _report(e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _changeStatus(TicketStatuse status) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await ref
          .read(ticketWorkflowApiClientProvider)
          .updateStatus(ticketId: widget.ticket.id, statusId: status.id);

      // Safe to mirror: this is the value the server just accepted, not a value we invented.
      // `closedAt` is part of what the server writes for that status (`TicketStatusTransition`'s
      // own bookkeeping), so it is mirrored in the same write: without it, a ticket closed from
      // this screen read back with no closing date until the next sync, and everything keyed on
      // that date — the Dettagli "Chiusura" row, the closed-ticket notice in the bottom bar —
      // waited a sync to agree with what the technician had just done.
      final now = DateTime.now().toUtc();
      final db = ref.read(appDatabaseProvider);
      await (db.update(
        db.tickets,
      )..where((t) => t.id.equals(widget.ticket.id))).write(
        TicketsCompanion(
          statusId: Value(status.id),
          closedAt: Value(status.isClosed ? now : null),
          updatedAt: Value(now),
        ),
      );

      _report('Stato aggiornato: ${status.name}', ok: true);
    } on TicketWorkflowFailure catch (e) {
      _report(e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openStatusSheet() async {
    // The full rows, not `ticketStatusMapProvider`'s id→name map: changing status has to know
    // whether the chosen one closes the ticket (see [_changeStatus]). Ordered by id, so the sheet
    // lists statuses in a stable, predictable sequence instead of whatever order SQLite returns.
    //
    // Read from the table, not from [ticketStatusesProvider]: nothing in this subtree watches that
    // provider, and Riverpod pauses a stream nobody watches. Its future then never completes (the
    // tap did nothing), or answers with the list as it was when some other screen last showed it.
    final List<TicketStatuse> statuses;
    try {
      final db = ref.read(appDatabaseProvider);
      statuses = await (db.select(
        db.ticketStatuses,
      )..orderBy([(s) => OrderingTerm.asc(s.id)])).get();
    } catch (_) {
      _report('Elenco stati non disponibile. Attendi la sincronizzazione.');
      return;
    }
    if (statuses.isEmpty) {
      _report('Elenco stati non disponibile. Attendi la sincronizzazione.');
      return;
    }

    // "Solo ufficio": without `interventi.ticket.configure` the server refuses both ends of the
    // move — entering such a status, and leaving one. So the sheet lists only the statuses this
    // caller could actually enter, and a ticket the office parked on one of its own is not movable
    // at all: there the pill says why, instead of opening a sheet whose every tap would be refused.
    //
    // Fail-closed on an unknown capability, like [CapabilityGate]: nothing cached means no
    // capability, and the filter still leaves every unrestricted status selectable — so a cold
    // start degrades to the old behaviour minus the office-only rows, never to an empty sheet.
    //
    // Awaited for the same reason as the status list above: nothing in this subtree watches the
    // provider, and a synchronous read of a cold `FutureProvider` answers `AsyncLoading` — which
    // would read as "no capability" even for an office user and hide the statuses they may use.
    bool canConfigureStatuses;
    try {
      final entitlement = await ref.read(cachedEntitlementProvider.future);
      canConfigureStatuses =
          entitlement?.capabilities.contains('interventi.ticket.configure') ??
          false;
    } catch (_) {
      canConfigureStatuses = false;
    }
    final currentIsOfficeOnly = statuses.any(
      (s) => s.id == widget.ticket.statusId && s.officeOnly,
    );
    if (!canConfigureStatuses && currentIsOfficeOnly) {
      _report(
        'Questo stato è gestito solo dall\'ufficio: chiedi all\'ufficio di spostare l\'intervento.',
      );
      return;
    }
    final offered = canConfigureStatuses
        ? statuses
        : statuses.where((s) => !s.officeOnly).toList();
    if (offered.isEmpty) {
      _report('Nessuno stato disponibile.');
      return;
    }
    if (!mounted) return;

    final chosen = await showModalBottomSheet<TicketStatuse>(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(AppRack.cellRadius),
        ),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.pagePadding,
                AppSpacing.base,
                AppSpacing.pagePadding,
                AppSpacing.sm,
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'Cambia stato',
                      style: TextStyle(
                        fontFamily: 'Archivo Narrow',
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: ctx.colors.ink,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            for (final status in offered)
              ListRow(
                title: status.name,
                strapped: status.id == widget.ticket.statusId,
                meta: status.id == widget.ticket.statusId
                    ? Icon(LucideIcons.check, size: 16, color: ctx.colors.ink)
                    : null,
                onTap: () => Navigator.of(ctx).pop(status),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );

    if (chosen == null || chosen.id == widget.ticket.statusId) return;
    await _changeStatus(chosen);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final unassigned = widget.ticket.assignedUserId == null;
    final canTapStatus = widget.canWrite && !_busy;

    final row = Row(
      children: [
        if (widget.statusName.isNotEmpty)
          // A 44dp target around the pill: the pill itself is a 20dp badge, and this is now a
          // control rather than a label.
          AppTappable(
            onTap: canTapStatus ? _openStatusSheet : null,
            borderRadius: AppRack.insetShape,
            semanticLabel: widget.canWrite
                ? 'Stato: ${widget.statusName}. Tocca per cambiare.'
                : 'Stato: ${widget.statusName}.',
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  StatusPill(stato: widget.statusName),
                  if (widget.canWrite) ...[
                    const SizedBox(width: 4),
                    Icon(LucideIcons.chevronRight, size: 14, color: c.inkMuted),
                  ],
                ],
              ),
            ),
          ),
        if (widget.typeName.isNotEmpty) ...[
          const SizedBox(width: 8),
          AppChip(label: widget.typeName, active: false),
        ],
        const Spacer(),
        if (_busy)
          const SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          )
        // A seat that cannot write cannot take the ticket either. The pill above still shows the
        // state, and the reason below says why neither control is available.
        else if (unassigned && widget.canWrite)
          // fullWidth: false — same reasoning as _PendingTicketRow's own Riprova button and the
          // timer bar's Avvia/Ferma above: this sits directly in a Row with no Expanded/Flexible.
          AppButton(
            label: 'Prendi in carico',
            size: AppButtonSize.sm,
            fullWidth: false,
            onPressed: _selfAssign,
          ),
      ],
    );

    if (widget.canWrite || widget.statusName.isEmpty) return row;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        row,
        const SizedBox(height: 4),
        Text(
          noPermissionReason,
          style: TextStyle(fontSize: 11.5, color: c.inkMuted),
        ),
      ],
    );
  }
}

// ══════════════════════════════════════════════════════════════════════════════
// Ore tab — the time booked against this ticket
// ══════════════════════════════════════════════════════════════════════════════

/// Every worklog entry on the ticket, newest first.
///
/// The timer bar above already reads this provider, but only to answer "is a clock running". The
/// entries themselves — who booked what, and how long — had no surface at all, so a technician
/// could start and stop a timer and never see what it recorded.
class _OreTab extends ConsumerWidget {
  const _OreTab({required this.ticketId});

  final String ticketId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(ticketWorklogsProvider(ticketId));
    // The offline list is the mirror, and the sync ships only the CALLER's own worklogs
    // (`MobileUserSyncService`: `w.UserId == userId`). So offline this tab can show this
    // technician's hours but never the colleague's — and a total that silently leaves them out
    // reads exactly like the ticket's real total. Both the label and the note below say whose
    // hours they are while the radio is down.
    final offline = !ref.watch(isOnlineProvider);

    return async.when(
      loading: () => const _TabLoading(),
      error: (e, _) => UnavailableState.forFetchError(
        icon: LucideIcons.clock,
        offline: e is TicketDetailOfflineException,
        offlineTitle: 'Ore non disponibili offline',
        // O-9 made the mirror readable offline, so "solo online" would now be false: an empty
        // offline answer means this device holds none of the caller's sessions for the ticket.
        offlineBody:
            'Su questo dispositivo non risultano ancora ore sincronizzate per il ticket. '
            'Le ore degli altri tecnici si leggono con la connessione.',
        errorTitle: 'Impossibile caricare le ore',
        errorBody: 'Si è verificato un errore durante il caricamento. Riprova più tardi.',
      ).paddedForTab(),
      data: (entries) {
        if (entries.isEmpty) {
          return const _EmptyTab(
            icon: LucideIcons.clock,
            label: 'Nessuna ora registrata',
            body: 'Avvia il timer o aggiungi le ore manualmente per registrarle su questo ticket.',
          );
        }

        // Only closed entries contribute. A running one has no duration yet, and counting it as
        // zero would quietly understate the total on exactly the ticket being worked.
        final closed = entries.where((e) => !e.isRunning);
        final total = closed.fold<Duration>(
          Duration.zero,
          (a, e) => a + e.duration!,
        );
        final running = entries.where((e) => e.isRunning).length;

        return Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.pagePadding,
            AppSpacing.md,
            AppSpacing.pagePadding,
            0,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              AppCard(
                child: Row(
                  children: [
                    if (running > 0) ...[
                      const LiveDot(),
                      const SizedBox(width: 8),
                    ],
                    Expanded(
                      child: Text(
                        offline ? 'Totale delle tue ore' : 'Totale registrato',
                        style: TextStyle(
                          fontFamily: 'Archivo',
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: context.colors.inkMuted,
                        ),
                      ),
                    ),
                    Text(
                      _hhmm(total),
                      style: TextStyle(
                        fontFamily: 'Archivo Narrow',
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                        color: context.colors.ink,
                      ),
                    ),
                  ],
                ),
              ),
              if (running > 0)
                Padding(
                  padding: const EdgeInsets.only(top: 6, bottom: 2),
                  child: Text(
                    // Stated, so the total is not mistaken for the whole story while a clock runs.
                    running == 1
                        ? 'Un timer è ancora in corso e non è incluso nel totale.'
                        : '$running timer sono ancora in corso e non sono inclusi nel totale.',
                    style: TextStyle(
                      fontFamily: 'Archivo',
                      fontSize: 11,
                      color: context.colors.inkMuted,
                    ),
                  ),
                ),
              if (offline)
                Padding(
                  padding: const EdgeInsets.only(top: 6, bottom: 2),
                  child: Text(
                    // The missing hours are the point: without this line a colleague's 2h on the
                    // same ticket simply vanish from a number the technician reads as "the total".
                    'Solo le tue ore: quelle degli altri tecnici si leggono con la connessione.',
                    style: TextStyle(
                      fontFamily: 'Archivo',
                      fontSize: 11,
                      color: context.colors.inkMuted,
                    ),
                  ),
                ),
              const SizedBox(height: 10),
              for (final e in entries) TicketWorklogRow(entry: e),
            ],
          ),
        );
      },
    );
  }
}

@visibleForTesting
class TicketWorklogRow extends StatelessWidget {
  const TicketWorklogRow({super.key, required this.entry});

  final TicketWorkLogDto entry;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final dateLabel = formatWorkDate(entry.workDate, 'EEE d MMM', locale: 'it');
    final span = entry.endTime == null
        ? '${_hhmm(entry.startTime)} → in corso'
        : '${_hhmm(entry.startTime)} – ${_hhmm(entry.endTime!)}';

    return ListRow(
      leading: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (entry.isRunning) ...[const LiveDot(), const SizedBox(width: 6)],
          Icon(
            entry.isManualEntry ? LucideIcons.pencil : LucideIcons.timer,
            size: 20,
            color: entry.isRunning ? c.ink : c.inkMuted,
          ),
        ],
      ),
      title: dateLabel,
      subtitle: [
        span,
        if (entry.isManualEntry) 'inserimento manuale',
        if (entry.description != null && entry.description!.isNotEmpty)
          entry.description!,
      ].join(' · '),
      meta: Text(
        // An open entry shows a dash, not 0:00 — the same refusal to draw a stopped-looking clock
        // that the dashboard hero and TicketWorkLogDto.duration both make.
        entry.duration == null ? '—' : _hhmm(entry.duration!),
        style: TextStyle(
          fontFamily: 'Archivo Narrow',
          fontSize: 14,
          fontWeight: FontWeight.w700,
          color: entry.isRunning ? c.inkMuted : c.ink,
        ),
      ),
    );
  }
}

/// `H:MM`, counting hours past 24 rather than wrapping — an overnight entry reads 26:10, not 2:10.
String _hhmm(Duration d) {
  final h = d.inHours;
  final m = d.inMinutes.remainder(60).abs().toString().padLeft(2, '0');
  return '$h:$m';
}

// ══════════════════════════════════════════════════════════════════════════════
// Storico tab — the ticket's audit trail
// ══════════════════════════════════════════════════════════════════════════════

/// Field-by-field history, newest first.
///
/// The backend records the change as raw column names and raw values (`StatusId`, `1` → `2`),
/// because it is an audit table rather than a display projection. Rendering that verbatim would
/// put database identifiers in front of a technician, so field names are translated and the two
/// id-valued fields are resolved through the maps this screen already holds.
class _StoricoTab extends ConsumerWidget {
  const _StoricoTab({required this.ticketId});

  final String ticketId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(ticketHistoryProvider(ticketId));
    final statusMap = ref.watch(ticketStatusMapProvider).value ?? {};
    final typeMap = ref.watch(ticketTypeMapProvider).value ?? {};
    final colleagueNames = _namesById(ref.watch(allColleaguesProvider).value);

    return async.when(
      loading: () => const _TabLoading(),
      error: (e, _) => UnavailableState.forFetchError(
        icon: LucideIcons.history,
        offline: e is TicketDetailOfflineException,
        offlineTitle: 'Storico non ancora disponibile',
        // G3: state it explicitly. The mirror answers offline now, so reaching this branch means
        // this device has never received this ticket's timeline — which is not the same claim as
        // "nothing ever changed", and the audit trail is the one thing here a technician might need
        // to prove a change happened.
        offlineBody:
            'Nessuna copia dello storico su questo dispositivo. '
            'Verrà scaricato alla prossima sincronizzazione.',
        errorTitle: 'Impossibile caricare lo storico',
        errorBody: 'Si è verificato un errore durante il caricamento. Riprova più tardi.',
      ).paddedForTab(),
      data: (entries) {
        if (entries.isEmpty) {
          return const _EmptyTab(
            icon: LucideIcons.history,
            label: 'Nessuna modifica registrata',
            body: 'Le modifiche a questo ticket compariranno qui.',
          );
        }

        return Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.pagePadding,
            AppSpacing.md,
            AppSpacing.pagePadding,
            0,
          ),
          child: Column(
            children: [
              for (final e in entries)
                ListRow(
                  leading: Icon(
                    LucideIcons.history,
                    size: 20,
                    color: context.colors.inkMuted,
                  ),
                  title: _fieldLabel(e.fieldName),
                  subtitle: _change(e, statusMap, typeMap, colleagueNames),
                  meta: Text(
                    DateFormat(
                      'dd/MM HH:mm',
                      'it',
                    ).format(e.changedAt.toLocal()),
                    style: TextStyle(
                      fontSize: 11,
                      color: context.colors.inkMuted,
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  /// The audit table stores column names. Untranslated ones fall through as-is rather than being
  /// hidden: a change nobody can name still happened, and dropping it would make the trail lie.
  static String _fieldLabel(String field) => switch (field) {
    'StatusId' => 'Stato',
    'AssignedUserId' => 'Tecnico assegnato',
    'TypeId' => 'Tipo',
    'Title' => 'Titolo',
    'Description' => 'Descrizione',
    'TechnicianNotes' => 'Note tecnico',
    'InternalNotes' => 'Note interne',
    'ClosedAt' => 'Chiusura',
    _ => field,
  };

  static String _change(
    TicketHistoryEntryDto e,
    Map<int, String> statusMap,
    Map<int, String> typeMap,
    Map<String, String>? colleagueNames,
  ) {
    String render(String? v) {
      if (v == null || v.isEmpty) return '—';
      if (e.fieldName == 'AssignedUserId') {
        return colleagueNames == null ? '…' : colleagueNames[v] ?? _unknownColleague;
      }
      final asInt = int.tryParse(v);
      if (asInt != null) {
        if (e.fieldName == 'StatusId') return statusMap[asInt] ?? v;
        if (e.fieldName == 'TypeId') return typeMap[asInt] ?? v;
      }
      // Any other reference field has no name to resolve to, and its value is an internal id.
      if (e.fieldName.endsWith('Id') && asInt == null) return 'altro valore';
      return v;
    }

    return '${render(e.oldValue)} → ${render(e.newValue)}';
  }
}
