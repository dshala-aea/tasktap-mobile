// dart format width=100
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart' show DateFormat, NumberFormat;
import 'package:path_provider/path_provider.dart';

import '../../../core/icons/app_lucide_icons.dart';
import '../../../core/router/app_router.dart';
import '../../../core/theme/app_palette.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/utils/error_message.dart';
import '../../../core/widgets/widgets.dart';
import '../../../data/sync/submission_queue.dart';
import '../../../data/sync/submission_queue_watcher.dart';
import '../../../presentation/providers/report_editor_providers.dart';
import '../../../presentation/providers/schedule_providers.dart' show customerByIdProvider;
import '../absence/customer_absence.dart';
import '../signature_pad_dialog.dart';
import 'ai_card.dart';

// ══════════════════════════════════════════════════════════════════════════════
// Step 3 of the AI report flow: "Firma del cliente".
//
// Its own route, not a third step of the flow screen: by the time it opens, Confirm has already
// resolved the AI conversation and written a real local draft, so this screen works on a report id
// like every other signing surface in the app — the same `reportEditorProvider` notifier, the same
// `saveCustomerSignature`, the same `SubmissionQueue`. Nothing AI-specific is left by the time the
// customer signs.
//
// The report stays a draft until this screen's one button sends it: "Firma e invia all'ufficio" is
// the same enqueue + forced flush the editor's own submit uses.
//
// Two lines of the design are deliberately not built, both for the same reason — there is nothing
// behind them:
//
// - the signer's name is printed, not editable (SPEC §5.2 asks for a text field). Nothing in the
//   report or in the submit payload carries a "who signed" string, so an editable field would
//   collect a correction it could not send anywhere.
// - "Invia una copia del rapporto al cliente via email" (SPEC §5.3) is absent: no route sends a
//   report by email and no report field records the request. The checkbox would be a promise the
//   backend cannot keep.
// ══════════════════════════════════════════════════════════════════════════════

class AiSignScreen extends ConsumerStatefulWidget {
  const AiSignScreen({super.key, required this.reportId});

  final String reportId;

  @override
  ConsumerState<AiSignScreen> createState() => _AiSignScreenState();
}

class _AiSignScreenState extends ConsumerState<AiSignScreen> {
  bool _capturing = false;
  bool _sending = false;
  String? _error;

  /// Set by the one failure a retry cannot fix (the report was edited in the office).
  bool _staleConflict = false;

  Future<void> _capture(ReportEditorNotifier notifier) async {
    final bytes = await showDialog<Uint8List?>(
      context: context,
      builder: (_) => const SignaturePadDialog(title: 'Firma del cliente'),
    );
    if (bytes == null || bytes.isEmpty || !mounted) return;

    setState(() => _capturing = true);
    try {
      final dir = await getApplicationDocumentsDirectory();
      final id = 'sig-cliente-${DateTime.now().millisecondsSinceEpoch}';
      final file = File('${dir.path}/$id.png');
      await file.writeAsBytes(bytes);
      await notifier.saveCustomerSignature(allegatoId: id, bytes: bytes, localPath: file.path);
      // The two are alternatives, not a pair: once the customer has signed, a recorded reason would
      // describe a report that is in fact signed, and the office would read "Senza firma cliente"
      // over a signature.
      await notifier.clearCustomerSignatureAbsence();
    } catch (e) {
      if (mounted) {
        setState(() => _error = humanErrorMessage(e, azione: 'salvare la firma'));
      }
    } finally {
      if (mounted) setState(() => _capturing = false);
    }
  }

  Future<void> _clearSignature(ReportEditorNotifier notifier) async {
    // Asked first: a customer who has already left cannot sign again.
    final confirmed = await confirmDeleteDialog(
      context,
      title: 'Eliminare la firma del cliente?',
      message: 'Per riaverla il cliente dovrà firmare di nuovo.',
      confirmLabel: 'Elimina firma',
    );
    if (confirmed && mounted) await notifier.clearCustomerSignature();
  }

  /// "Il cliente non può firmare": the reason replaces the signature pad and, per the submit gate,
  /// is what lets an unsigned report leave the phone.
  Future<void> _recordAbsence(ReportEditorState state, ReportEditorNotifier notifier) async {
    final choice = await showDialog<CustomerAbsenceChoice>(
      context: context,
      builder: (_) => CustomerAbsenceDialog(
        initialReason: state.customerSignatureAbsenceReason,
        initialNote: state.customerSignatureAbsenceNote,
      ),
    );
    if (choice == null || !mounted) return;
    await notifier.setCustomerSignatureAbsence(reason: choice.reason, note: choice.note);
  }

  Future<void> _send(ReportEditorState state) async {
    setState(() {
      _sending = true;
      _error = null;
    });
    final queue = ref.read(realSubmissionQueueProvider);
    try {
      await queue.enqueue(widget.reportId);
      await queue.processAll(force: true);

      // processAll does not throw when a send fails or cannot leave the phone: what happened is
      // only on the draft row.
      final after = await ref.read(draftReportRepositoryProvider).getDraft(widget.reportId);
      if (!mounted) return;
      final sendState = DraftSubmissionState.fromString(after?.submissionState);
      if (sendState == DraftSubmissionState.failed) {
        setState(() {
          _error = after?.submissionError ?? 'Invio fallito';
          _staleConflict = isStaleSubmitConflictMessage(after?.submissionError);
        });
        return;
      }
      if (sendState == DraftSubmissionState.draft) {
        setState(() => _error = 'Il rapporto non è stato inviato. Riprova.');
        return;
      }
      // Anything short of `submitted` is still on the phone: offline, or another flush has it.
      final sent = sendState == DraftSubmissionState.submitted;
      showAppToast(
        context,
        message: sent
            ? 'Rapporto inviato all\'ufficio'
            : 'Rapporto salvato sul telefono: verrà inviato appena possibile',
        tone: sent ? ToastTone.success : ToastTone.info,
      );
      final ticketId = state.ticketId;
      if (ticketId != null && ticketId.isNotEmpty) {
        context.go(AppRoutes.ticketDetailPath(ticketId));
      } else {
        context.go(AppRoutes.rapportiniView(widget.reportId));
      }
    } catch (e) {
      if (mounted) {
        setState(() => _error = humanErrorMessage(e, azione: 'inviare il rapporto di intervento'));
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(reportEditorProvider(widget.reportId));
    final notifier = ref.read(reportEditorProvider(widget.reportId).notifier);
    final signed = state.customerSignatureAllegatoId != null;
    final absence = state.customerSignatureAbsenceReason;
    final hours = state.staffRows.fold<double>(0, (sum, r) => sum + r.effectiveHours);

    // Who the customer is, from the local cache: the name goes under "Firma qui" so the person
    // holding the phone can check it is the right one before signing, and the stamp line is what the
    // PDF will carry. Both degrade to nothing when the customer is not cached (a cantiere-bound
    // rapportino, or a first run before the first sync) — never to an invented name.
    final customer = state.customerId == null
        ? null
        : ref.watch(customerByIdProvider(state.customerId!)).value;
    final company = customer?.companyName.trim();
    final contact = customer?.contactPerson?.trim();
    final signerName = (contact != null && contact.isNotEmpty)
        ? contact
        : (company != null && company.isNotEmpty)
        ? company
        : null;
    final when = DateFormat('dd/MM/yyyy, HH:mm').format(DateTime.now());
    final stamp = (contact != null && contact.isNotEmpty && company != null && company.isNotEmpty)
        ? '$company · $when'
        : when;

    return PopScope(
      // Leaving mid-flow must not silently drop the report: it stays a draft on the phone either
      // way, but the technician should know that is what happened.
      canPop: !_sending,
      child: Scaffold(
        backgroundColor: context.colors.bg2,
        body: SafeArea(
          child: Column(
            children: [
              ScreenHeader(
                title: 'Firma del cliente',
                subtitle: state.title.isEmpty ? null : state.title,
                showBack: true,
                onBack: () => context.pop(),
              ),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(
                    AppSpacing.pagePadding,
                    AppSpacing.base,
                    AppSpacing.pagePadding,
                    AppSpacing.base,
                  ),
                  children: [
                    // ── Riepilogo ────────────────────────────────────────────────
                    AiCard(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const AiLabel('Riepilogo'),
                          AiKvRow(
                            first: true,
                            label: 'Lavoro svolto',
                            value: state.title.isEmpty ? '—' : state.title,
                          ),
                          AiKvRow(
                            label: 'Materiali',
                            value: state.materialeRows.isEmpty
                                ? 'nessuno'
                                : '${state.materialeRows.length} '
                                      '${state.materialeRows.length == 1 ? 'voce' : 'voci'}',
                          ),
                          AiKvRow(
                            label: 'Ore',
                            value: hours > 0
                                ? '${NumberFormat('0.##', 'it_IT').format(hours)} h'
                                : '—',
                          ),
                        ],
                      ),
                    ),
                    const AiCardGap(),

                    // ── Firma ────────────────────────────────────────────────────
                    // Signed pad and recorded absence are alternatives on screen exactly as they are
                    // in the model: showing the reason card while a signature exists would invite the
                    // technician to record why a signed report was not signed. `signed` wins when both
                    // are somehow set — the submit drops the absence fields in that case anyway.
                    if (absence != null && !signed)
                      CustomerAbsenceCard(
                        reason: absence,
                        note: state.customerSignatureAbsenceNote,
                        onEdit: _capturing || _sending
                            ? () {}
                            : () => _recordAbsence(state, notifier),
                      )
                    else
                      AiCard(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const AiLabel('Firma qui'),
                            if (signerName != null) ...[
                              const SizedBox(height: 4),
                              AiValue(signerName),
                            ],
                            const SizedBox(height: 2),
                            Text(
                              stamp,
                              style: TextStyle(
                                fontFamily: 'IBM Plex Mono',
                                fontSize: 11,
                                letterSpacing: 0.6,
                                color: context.colors.inkMuted,
                              ),
                            ),
                            const SizedBox(height: 10),
                            if (signed && state.customerSignatureLocalPath != null) ...[
                              ClipRRect(
                                borderRadius: BorderRadius.circular(14),
                                child: Image.file(
                                  File(state.customerSignatureLocalPath!),
                                  height: 140,
                                  fit: BoxFit.contain,
                                  errorBuilder: (ctx, e, _) => Icon(
                                    LucideIcons.imageOff,
                                    color: context.colors.inkMuted,
                                    size: 40,
                                  ),
                                ),
                              ),
                              Align(
                                alignment: Alignment.centerLeft,
                                child: TextButton(
                                  key: const ValueKey('ai-sign-clear'),
                                  onPressed: _capturing || _sending
                                      ? null
                                      : () => _clearSignature(notifier),
                                  style: TextButton.styleFrom(minimumSize: const Size(44, 44)),
                                  child: Text(
                                    'Cancella firma',
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w700,
                                      color: context.colors.red,
                                    ),
                                  ),
                                ),
                              ),
                            ] else ...[
                              AppTappable(
                                key: const ValueKey('ai-sign-capture'),
                                onTap: _capturing || _sending ? null : () => _capture(notifier),
                                borderRadius: BorderRadius.circular(16),
                                child: AiCard(
                                  todo: true,
                                  padding: EdgeInsets.zero,
                                  child: SizedBox(
                                    height: 140,
                                    child: Center(
                                      child: _capturing
                                          ? const SizedBox(
                                              width: 24,
                                              height: 24,
                                              child: CircularProgressIndicator(strokeWidth: 2),
                                            )
                                          : AiHelper('Fai firmare il cliente con il dito'),
                                    ),
                                  ),
                                ),
                              ),
                              Align(
                                alignment: Alignment.centerLeft,
                                child: TextButton(
                                  key: const ValueKey('ai-sign-absent'),
                                  onPressed: _capturing || _sending
                                      ? null
                                      : () => _recordAbsence(state, notifier),
                                  style: TextButton.styleFrom(minimumSize: const Size(44, 44)),
                                  child: Text(
                                    'Il cliente non può firmare',
                                    style: TextStyle(
                                      fontFamily: 'Archivo',
                                      fontSize: 13,
                                      fontWeight: FontWeight.w700,
                                      color: context.colors.red,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    if (_error != null) ...[
                      const AiCardGap(),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                        decoration: BoxDecoration(
                          color: context.colors.red.withAlpha(20),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Text(
                          _error!,
                          style: TextStyle(
                            fontFamily: 'Archivo',
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            height: 1.4,
                            color: context.colors.red,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.pagePadding,
                  AppSpacing.sm,
                  AppSpacing.pagePadding,
                  AppSpacing.base,
                ),
                child: AppButton(
                  // A signed report is sent to be filed; an unsigned one is sent because the customer
                  // could not sign, and the office reads that difference off the button.
                  label: _sending
                      ? 'Invio in corso…'
                      : signed
                      ? 'Firma e invia all\'ufficio'
                      : 'Invia senza firma',
                  isLoading: _sending,
                  onPressed:
                      (!signed && absence == null) || _sending || _capturing || _staleConflict
                      ? null
                      : () => _send(state),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
