// dart format width=100
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/widgets/widgets.dart';
import '../../core/theme/app_motion.dart';
import '../../l10n/app_localizations.dart';
import '../../data/local/app_database.dart';
import '../../data/sync/connectivity_provider.dart';
import '../../data/sync/sync_service.dart';
import '../../data/tickets/ticket_creation_queue_watcher.dart';
import 'steps/step_assegnazione.dart';
import 'steps/step_cliente_sede.dart';
import 'steps/step_dettagli_ticket.dart';
import 'new_ticket_form_state.dart';
import 'steps/step_riepilogo_ticket.dart';
import 'ticket_providers.dart';

import 'package:tasktap_mobile/core/theme/app_palette.dart';
import 'package:tasktap_mobile/core/theme/app_spacing.dart';

// ══════════════════════════════════════════════════════════════════════════════
// Form steps enum
// ══════════════════════════════════════════════════════════════════════════════

enum _FormStep { clienteSede, dettagli, assegnazione, riepilogo }

const _kSteps = [
  StepperStep(label: 'Cliente'),
  StepperStep(label: 'Dettagli'),
  StepperStep(label: 'Assegna'),
  StepperStep(label: 'Riepilogo'),
];

// ══════════════════════════════════════════════════════════════════════════════
// NewTicketFormScreen
// ══════════════════════════════════════════════════════════════════════════════


class NewTicketFormScreen extends ConsumerStatefulWidget {
  const NewTicketFormScreen({super.key, this.repairRow});

  /// The outbox row this wizard is repairing, or null for an ordinary create.
  ///
  /// Set when the server refused a queued ticket over one of its references and the ticket list
  /// routes it here (`ticket_list_screen.dart`): the form is seeded from this row — less the field
  /// [PendingTicket.repairableField] names — and saving writes the correction back onto the SAME
  /// row instead of creating a new one. See [TicketCreationQueue.repair].
  final PendingTicket? repairRow;

  @override
  ConsumerState<NewTicketFormScreen> createState() => _NewTicketFormScreenState();
}

class _NewTicketFormScreenState extends ConsumerState<NewTicketFormScreen> {
  _FormStep _step = _FormStep.clienteSede;
  NewTicketFormState _formState = const NewTicketFormState();
  bool _isSubmitting = false;

  /// Whether leaving would lose something: set by the technician's own edits only, never by the
  /// default status or the repair seeding.
  bool _touched = false;

  late final ProviderSubscription<AsyncValue<List<TicketStatuse>>> _statusListener;

  int get _stepIndex => _FormStep.values.indexOf(_step);
  bool get _isFirst => _step == _FormStep.clienteSede;
  bool get _isLast => _step == _FormStep.riepilogo;
  bool get _isRepair => widget.repairRow != null;

  /// The request field the server refused, or null. Read from the row, never guessed: the queue
  /// decided it, the wizard only has to render it.
  String? get _blamedField => widget.repairRow?.repairableField;

  /// The step that owns the refused field, so the repair opens where the work is. Fields this step
  /// list does not name — `customerId`, `locationId`, `contractId`, `commessaId` — all live on step 1,
  /// which is also the answer when the row carries no field at all.
  static _FormStep _stepOwning(String? field) => switch (field) {
    'agentId' || 'typeId' || 'prodottoAssistenzaIds' => _FormStep.dettagli,
    'assignedUserId' => _FormStep.assegnazione,
    _ => _FormStep.clienteSede,
  };

  /// Auto-select the default status once the status list has loaded.
  ///
  /// Uses `ref.listenManual` rather than a single post-frame check: the
  /// underlying StreamProvider reads from Drift and its first emission is
  /// not guaranteed to land within the very first frame (cold start, slow
  /// device, or simply a scheduling race). A one-shot check that ran before
  /// the data arrived left `statusId` null forever — the submit button
  /// stayed tappable but `_onSubmit` silently no-opped on `isValid == false`,
  /// which is exactly the kind of silent data loss this screen must avoid.
  @override
  void initState() {
    super.initState();
    final row = widget.repairRow;
    if (row != null) {
      // Seeded here rather than lazily in build: the status listener below runs on the first frame
      // and only fills statusId when it is still null, so the row's own status has to be in place
      // before it can decide anything.
      _formState = NewTicketFormState.fromPendingRow(row);
      _step = _stepOwning(row.repairableField);
    }
    _statusListener = ref.listenManual(
      ticketStatusesProvider,
      (previous, next) => next.whenData(_applyDefaultStatus),
      fireImmediately: true,
    );
  }

  @override
  void dispose() {
    _statusListener.close();
    super.dispose();
  }

  void _applyDefaultStatus(List<TicketStatuse> statuses) {
    if (_formState.statusId != null) return;
    if (statuses.isEmpty) return;
    // Pick the status actually flagged as default server-side — not the
    // first row returned, which is an arbitrary SQLite ordering with no
    // guarantee of matching the tenant's intended default (could even be a
    // status flagged isClosed, silently creating a ticket that's already
    // "closed"). Fall back to the first non-closed status if none is
    // flagged default, and only then to the first status of any kind.
    final defaultStatus =
        statuses.where((s) => s.isDefault).firstOrNull ??
        statuses.where((s) => !s.isClosed).firstOrNull ??
        statuses.first;
    setState(() {
      _formState = _formState.copyWith(statusId: defaultStatus.id);
    });
  }

  void _goNext() {
    final values = _FormStep.values;
    final idx = values.indexOf(_step);
    if (idx < values.length - 1) {
      setState(() => _step = values[idx + 1]);
    }
  }

  void _goBack() {
    final values = _FormStep.values;
    final idx = values.indexOf(_step);
    if (idx > 0) {
      setState(() => _step = values[idx - 1]);
    }
  }

  void _onFormChanged(NewTicketFormState newState) {
    setState(() {
      _formState = newState;
      _touched = true;
    });
  }

  /// Back goes one step; on the first step it leaves, asking first if something was entered. Ignored
  /// while submitting, so a dialog can never swallow the success `pop`.
  Future<void> _onPop(bool didPop, Object? result) async {
    if (didPop || _isSubmitting) return;
    if (!_isFirst) {
      _goBack();
      return;
    }
    final leave = await confirmDiscardDialog(context);
    if (leave && mounted) Navigator.of(context).pop();
  }

  /// The ticket is ALWAYS persisted to the local outbox first (see
  /// [TicketCreationQueue]), so nothing the technician typed is ever
  /// discarded — not even when this call fails.
  ///
  /// - Offline: the row is queued and sent automatically on reconnect.
  /// - Online + success: done.
  /// - Online + failure: ticket creation has no client-supplied dedup key
  ///   (unlike rapportini/worklogs), so the outcome on the server is
  ///   unknown — the ticket is kept locally as `failed` for a deliberate,
  ///   user-initiated retry from the ticket list. It is never auto-retried.
  /// - Repair ([repairRow] set): the corrected values are written back onto
  ///   the row the server refused and the flag holding it out of the retry
  ///   sweeps is cleared, then the row is sent. It takes the create's own
  ///   outcome branches, because `repair` now sends exactly like `create`
  ///   does — offline it re-queues, online it POSTs the corrected ticket.
  Future<void> _onSubmit() async {
    if (!_formState.isValid || _isSubmitting) return;

    setState(() => _isSubmitting = true);

    final isOnline = ref.read(isOnlineProvider);
    final queue = ref.read(ticketCreationQueueProvider);

    // Both branches below send the picker's own rule rather than the raw form state. The state can
    // hold a template id the catalogue no longer offers — the picker hides such a choice from what it
    // *displays* (it has to: `DropdownButtonFormField` asserts its value is one of its items), but the
    // state keeps it so that a repair does not silently rewrite a choice the user made. Sending it is
    // what must not happen: a template the server will not attach is a `400` with no `field`, which
    // `TicketCreationQueue` can never classify repairable, so the row would resend it forever. See
    // offerableMaintenanceTemplateId. Clamping here also heals the row: `repair` writes these same
    // values back onto it.
    //
    // The catalogue is read from the database rather than taken from the provider: the wizard submits
    // a snapshot of its own state, so the rule has to hold for the catalogue as it stands at that
    // moment, and a watched value can be absent (the step showing the picker may never have been built
    // this run, or may have been unmounted since) — which must not silently mean "cannot judge".
    final db = ref.read(appDatabaseProvider);
    final maintenanceTemplateId = offerableMaintenanceTemplateId(
      _formState.maintenanceTemplateId,
      await db.select(db.maintenanceTemplates).get(),
    );

    final repairRow = widget.repairRow;
    if (repairRow != null) {
      // `repair`, never `create`: an UPDATE of that same row. A create would leave the rejected
      // ticket sitting beside a second pending one, and a `PUT /api/tickets` would reach for a
      // server ticket that does not exist yet — this row has never been created.
      final outcome = await queue.repair(
        repairRow.id,
        title: _formState.title!,
        description: _formState.description,
        customerId: _formState.customerId!,
        locationId: _formState.locationId!,
        assignedUserId: _formState.assignedUserId,
        statusId: _formState.statusId!,
        typeId: _formState.typeId!,
        priorita: _formState.priority,
        dueDate: _formState.dueDate,
        technicianNotes: _formState.technicianNotes,
        agentId: _formState.agentId,
        contractId: _formState.contractId,
        commessaId: _formState.commessaId,
        cantiereId: _formState.cantiereId,
        maintenanceTemplateId: maintenanceTemplateId,
        prodottoAssistenzaIds: _formState.prodottoAssistenzaIds,
        tags: _formState.tags,
        isOnline: isOnline,
      );

      if (!mounted) return;

      // Mirrors the create branch below, one tone and one word apart: the same three outcomes, the
      // same promises.
      if (outcome.isQueuedOffline) {
        showAppToast(
          context,
          message:
              'Correzione salvata: il ticket verrà inviato automaticamente '
              'alla riconnessione.',
          tone: ToastTone.warning,
        );
        Navigator.of(context).pop(true);
      } else if (outcome.isSubmitted) {
        showAppToast(context, message: 'Ticket creato con successo', tone: ToastTone.success);
        Navigator.of(context).pop(true);
      } else {
        // Every send carries the row's own `clientId`, so a resend from here cannot create a second
        // ticket — the copy is about the failure itself, not about a risk of duplicating.
        // The correction is on the row already: leaving now loses nothing.
        setState(() {
          _isSubmitting = false;
          _touched = false;
        });
        showAppToast(
          context,
          message:
              'La correzione è salvata, ma l\'invio non è riuscito '
              '(${outcome.error}). Puoi riprovare dalla sezione "In sospeso".',
          tone: ToastTone.error,
        );
      }
      return;
    }

    final outcome = await queue.create(
      title: _formState.title!,
      description: _formState.description,
      customerId: _formState.customerId!,
      locationId: _formState.locationId!,
      assignedUserId: _formState.assignedUserId,
      statusId: _formState.statusId!,
      typeId: _formState.typeId!,
      priorita: _formState.priority,
      dueDate: _formState.dueDate,
      technicianNotes: _formState.technicianNotes,
      agentId: _formState.agentId,
      contractId: _formState.contractId,
      commessaId: _formState.commessaId,
      cantiereId: _formState.cantiereId,
      maintenanceTemplateId: maintenanceTemplateId,
      prodottoAssistenzaIds: _formState.prodottoAssistenzaIds,
      tags: _formState.tags,
      isOnline: isOnline,
    );

    if (!mounted) return;

    if (outcome.isQueuedOffline) {
      showAppToast(
        context,
        message:
            'Sei offline: il ticket è stato salvato e verrà inviato '
            'automaticamente alla riconnessione.',
        tone: ToastTone.warning,
      );
      Navigator.of(context).pop(true); // return true = created (locally)
    } else if (outcome.isSubmitted) {
      showAppToast(context, message: 'Ticket creato con successo', tone: ToastTone.success);
      Navigator.of(context).pop(true);
    } else {
      // Failed while online: the request may have already reached the
      // server, so we do NOT retry automatically. Data is safe locally.
      setState(() {
        _isSubmitting = false;
        _touched = false;
      });
      showAppToast(
        context,
        message:
            'Il ticket è stato salvato in locale, ma l\'invio non è '
            'riuscito (${outcome.error}). Per evitare duplicati, controlla '
            'la lista ticket prima di riprovare dalla sezione "In sospeso".',
        tone: ToastTone.error,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return PopScope(
      canPop: _isFirst && !_touched && !_isSubmitting,
      onPopInvokedWithResult: _onPop,
      child: Scaffold(
      backgroundColor: context.colors.bg2,
      body: Column(
        children: [
          // This was a Material AppBar, which made this the one screen in the ticket flow whose
          // chrome changed the moment a technician started entering data — the list beside it
          // uses ScreenHeader. Now the same flipping ScreenHeader every other screen uses, header
          // and stepper sharing the page's own background rather than a charcoal plate.
          SafeArea(
            bottom: false,
            child: Column(
              children: [
                ScreenHeader(title: _isRepair ? l10n.newTicketRepairTitle : l10n.newTicketTitle, showBack: true),
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    AppSpacing.pagePadding,
                    0,
                    AppSpacing.pagePadding,
                    AppSpacing.base,
                  ),
                  child: AppStepper(
                    steps: _kSteps,
                    currentIndex: _stepIndex,
                    onStepSelected: (i) => setState(() => _step = _FormStep.values[i]),
                  ),
                ),
              ],
            ),
          ),

          // ── Step content ─────────────────────────────────────────────────
          Expanded(
            child: AnimatedSwitcher(
              duration: AppMotion.duration(context, AppMotion.base),
              switchInCurve: AppMotion.curve(context, AppMotion.standard),
              switchOutCurve: AppMotion.curve(context, AppMotion.exit),
              child: _buildStep(l10n: l10n, key: ValueKey(_step)),
            ),
          ),

          // ── Bottom nav ───────────────────────────────────────────────────
          _BottomNavBar(
            isFirst: _isFirst,
            isLast: _isLast,
            onBack: _goBack,
            onNext: _goNext,
            canProceed: _canProceed,
          ),
        ],
      ),
      ),
    );
  }

  bool get _canProceed {
    return switch (_step) {
      _FormStep.clienteSede => _formState.customerId != null && _formState.locationId != null,
      _FormStep.dettagli =>
        _formState.title != null &&
            _formState.title!.trim().isNotEmpty &&
            _formState.typeId != null,
      _FormStep.assegnazione => true, // optional
      _FormStep.riepilogo => false, // submit button instead
    };
  }

  Widget _buildStep({required Key key, required AppLocalizations l10n}) {
    return switch (_step) {
      _FormStep.clienteSede => StepClienteSede(
        key: key,
        state: _formState,
        onChanged: _onFormChanged,
        blamedField: _blamedField,
      ),
      _FormStep.dettagli => StepDettagliTicket(
        key: key,
        state: _formState,
        onChanged: _onFormChanged,
        blamedField: _blamedField,
      ),
      _FormStep.assegnazione => StepAssegnazione(
        key: key,
        state: _formState,
        onChanged: _onFormChanged,
        blamedField: _blamedField,
      ),
      _FormStep.riepilogo => StepRiepilogoTicket(
        key: key,
        state: _formState,
        onSubmit: _onSubmit,
        isSubmitting: _isSubmitting,
        submitLabel: _isRepair ? l10n.newTicketSubmitRepair : l10n.newTicketSubmit,
      ),
    };
  }
}

// ══════════════════════════════════════════════════════════════════════════════
// Bottom navigation bar
// ══════════════════════════════════════════════════════════════════════════════

class _BottomNavBar extends StatelessWidget {
  const _BottomNavBar({
    required this.isFirst,
    required this.isLast,
    required this.onBack,
    required this.onNext,
    required this.canProceed,
  });

  final bool isFirst;
  final bool isLast;
  final VoidCallback onBack;
  final VoidCallback onNext;
  final bool canProceed;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return SafeArea(
      top: false,
      child: Container(
        color: context.colors.surface,
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.pagePadding,
          vertical: AppSpacing.md,
        ),
        child: Row(
          children: [
            if (!isFirst) ...[
              Expanded(
                child: AppButton.secondary(
                  label: l10n.commonBack,
                  onPressed: onBack,
                  size: AppButtonSize.lg,
                ),
              ),
              if (!isLast) const SizedBox(width: 12),
            ],
            if (!isLast)
              Expanded(
                child: AppButton(
                  label: l10n.commonNext,
                  onPressed: canProceed ? onNext : null,
                  size: AppButtonSize.lg,
                ),
              ),
          ],
        ),
      ),
    );
  }
}
