// dart format width=100
import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/widgets/widgets.dart';

import 'package:tasktap_mobile/core/icons/app_lucide_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/location/location_service.dart';
import '../../core/theme/app_rack.dart';
import '../../core/widgets/app_compartment_tile.dart';
import '../../data/reports/ticket_controls_cache_repository.dart';
import '../../presentation/providers/auth_providers.dart';
import '../../presentation/providers/report_editor_providers.dart';
import '../checklist/checklist_providers.dart';
import '../ticket/ticket_detail_api_client.dart' show flattenTicketControls;
import 'ai_draft_action.dart';
import 'ai_draft_feed_card.dart';
import 'report_extension_validation.dart';
import 'steps/step_allegati.dart';
import 'steps/step_dettagli.dart';
import 'steps/step_materiali_fold.dart';
import 'steps/step_ore.dart';
import 'steps/step_riepilogo.dart';
import 'steps/step_strumenti.dart';
import '../../presentation/providers/strumenti_selection_providers.dart';

import 'package:tasktap_mobile/core/theme/app_palette.dart';
import 'package:tasktap_mobile/core/theme/app_spacing.dart';
import 'package:tasktap_mobile/core/theme/app_text_styles.dart';

// ══════════════════════════════════════════════════════════════════════════════
// RapportinoFormScreen
//
// A checklist of three compartments (Dettagli / Ore / Materiali), not a stepper — see
// _openStep's own doc comment for why this replaced the sequential wizard. Riepilogo is not a
// fourth peer tile: it is what the completion card itself opens, because reviewing the draft and
// fixing whatever's missing is one action, not a checklist item you tick off in advance of doing
// it. Reuses the M4/M5 reportEditorProvider backbone unchanged, and each step widget unchanged:
// the same StepDettagli/StepOre/StepMaterialiFold/StepRiepilogo the stepper rendered inline now
// render inside a bottom sheet instead.
//
// Two entry points are pre-empted rather than left as plain taps, on the same principle: don't
// make the technician do something the flow already knows the answer to.
//  - Dettagli opens itself on first arrival at a still-empty draft — there's nothing to decide
//    before seeing it, so requiring a tap first is pure friction.
//  - Ore no longer arrives pre-populated with the creating technician's hours row (that used to
//    happen at draft-creation time, before this screen even opened — a row existing before the
//    technician had done anything was the "prefilled with a stranger" bug this fixed). Instead the
//    row is added the moment the technician actually opens Ore, and only if it's still empty —
//    added on genuine entry into the step, not fabricated ahead of it.
//
// GPS auto-capture is a third, independent one-shot concern, deliberately NOT piggybacked on the
// Dettagli auto-open above. Every real draft-creation entry point (ticket detail's "Crea
// rapportino", the rapportini list's "Nuovo rapportino", create_draft.dart's
// createCantiereReportDraft) pre-fills a non-empty title, so the title-empty gate on the Dettagli
// auto-open is already false on first build and it never fires — which used to mean GPS, wired into
// StepDettagli.initState, never fired either unless the technician manually tapped an already-
// checkmarked Dettagli tile. Firing it here instead, gated only by the same preconditions
// captureGpsSilently's callers already use (preference on, no coordinate yet), makes it reachable
// regardless of whether Dettagli ever opens. StepDettagli no longer captures GPS itself — this is
// now the only trigger, so there's nothing to race or double-fire.
// ══════════════════════════════════════════════════════════════════════════════

import '../../core/theme/app_motion.dart';
class RapportinoFormScreen extends ConsumerStatefulWidget {
  const RapportinoFormScreen({super.key, required this.reportId});

  final String reportId;

  @override
  ConsumerState<RapportinoFormScreen> createState() => _RapportinoFormScreenState();
}

class _RapportinoFormScreenState extends ConsumerState<RapportinoFormScreen> {
  bool _hasAutoOpenedDettagli = false;
  bool _hasAttemptedGpsCapture = false;

  Future<void> _openOre(BuildContext context) async {
    final reportId = widget.reportId;
    final state = ref.read(reportEditorProvider(reportId));

    if (state.staffRows.isEmpty) {
      final internalUserId = await ref.read(internalUserIdProvider.future);
      // Silently skip the seed (never blocks opening Ore) when the internal id hasn't resolved
      // yet — the technician can still add themselves manually via "Aggiungi tecnico", the same
      // picker every other staff row already goes through.
      if (internalUserId != null) {
        await ref
            .read(reportEditorProvider(reportId).notifier)
            .addStaff(StaffRow(id: 'staff-$internalUserId', userId: internalUserId));
      }
    }

    if (!context.mounted) return;
    openCompartmentSheet(
      context,
      label: 'Ore',
      content: StepOre(reportId: reportId),
    );
  }

  void _openDettagli(BuildContext context) {
    openCompartmentSheet(
      context,
      label: 'Dettagli',
      content: StepDettagli(reportId: widget.reportId),
    );
  }

  @override
  Widget build(BuildContext context) {
    final reportId = widget.reportId;
    final editorState = ref.watch(reportEditorProvider(reportId));
    final subtitle = editorState.title.isEmpty ? null : editorState.title;

    // Title alone doesn't count: every draft-creation path pre-fills it, so the tile would read
    // "done" before the technician wrote anything. Done means real details text exists.
    final dettagliDone = editorState.title.isNotEmpty && editorState.details.trim().isNotEmpty;
    // Opening Ore adds the technician by itself, so a row is not the work: hours are.
    final oreDone = editorState.staffRows.fold<double>(0, (sum, r) => sum + r.effectiveHours) > 0;
    final materialiDone = editorState.materialeRows.isNotEmpty || editorState.materialiNotRequired;

    // Vacuously done when there's no ticket to hang controls on (a determined state, not an
    // unknown one) or the ticket's maintenance template genuinely has none — see
    // controlliCompletionFor's own doc comment. While the async read is still in flight with
    // nothing cached yet, this deliberately reads as NOT done rather than falling through to the
    // same empty-list default a genuine zero-controls ticket gets — the alternative was a
    // false-positive "done" dot on first paint that could flip to incomplete once the real
    // control list loaded, the exact "flash of wrong information" this screen's own isLoading
    // gate (below) already guards against for the other three tiles.
    final ticketId = editorState.ticketId;
    final ticketLevelDone = ticketId == null
        ? true
        : ref
              .watch(cachedTicketControlsProvider(ticketId))
              .maybeWhen(
                data: (groups) => controlliCompletionFor(
                  requiredControlIds: flattenTicketControls(groups)
                      .map((f) => f.control.id)
                      .toList(),
                  recordedRows: editorState.controlloRows,
                ),
                orElse: () => false,
              );
    // Asset level: done only when no required asset row is still empty (the server gate mirror).
    final assetMissing = ref.watch(assetChecklistStatusProvider(reportId))?.missing.length ?? 0;
    final controlliDone = ticketLevelDone && assetMissing == 0;

    // The same rules Riepilogo applies before it enables "Invia", so the card never says ready
    // for a report that cannot be sent. Plus the tiles it does not cover.
    final validation = editorState.validation.withMissingExtensionFields(
      ref.watch(reportMissingExtensionFieldsProvider(reportId)).value ?? const <String>[],
    );
    final missing = [
      ...validation.italianMessages,
      if (editorState.details.trim().isEmpty) 'Descrizione mancante',
      if (!oreDone && editorState.staffRows.isNotEmpty) 'Ore a zero',
      if (!controlliDone) 'Controlli da compilare',
      // The server refuses an expired instrument that was not confirmed.
      if (ref.watch(strumentiSelectionProvider(reportId)).unacknowledgedExpired > 0)
        'Strumento con taratura scaduta da confermare',
    ];

    // Once per screen lifetime, after the first frame (a BuildContext for showModalBottomSheet
    // isn't valid mid-build) — and only for a draft with no title yet, so reopening an
    // already-detailed report to check Materiali doesn't get interrupted by an unwanted sheet.
    if (!_hasAutoOpenedDettagli && !editorState.isLoading && editorState.title.isEmpty) {
      _hasAutoOpenedDettagli = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!context.mounted) return;
        _openDettagli(context);
      });
    }

    // Independent one-shot: capture GPS silently the moment the draft's data has finished loading,
    // regardless of whether Dettagli ever opens — see this file's own header comment for why this
    // can no longer piggyback on the auto-open above. No postFrameCallback needed here (unlike
    // Dettagli's sheet, this touches no BuildContext), and the gpsLatitude == null guard is what
    // keeps this a true one-shot: once a coordinate lands, this never fires again for this draft,
    // rework or otherwise.
    if (!_hasAttemptedGpsCapture &&
        !editorState.isLoading &&
        ref.read(gpsPreferenceProvider) &&
        editorState.gpsLatitude == null) {
      _hasAttemptedGpsCapture = true;
      unawaited(ref.read(reportEditorProvider(reportId).notifier).captureGpsSilently());
    }

    return Scaffold(
      backgroundColor: context.colors.bg2,
      appBar: ScreenHeaderBar(
        title: 'Rapporto',
        subtitle: subtitle,
        actions: [
          // Autosave indicator. Words, not a cloud: a cloud reads as "uploaded", and this only
          // ever means written to the phone. Flips on every field edit, hence the fade.
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
            child: Semantics(
              liveRegion: true,
              child: AnimatedSwitcher(
                duration: AppMotion.duration(context, AppMotion.base),
                child: _SaveState(
                  key: ValueKey((editorState.isSaving, editorState.saveError != null)),
                  isSaving: editorState.isSaving,
                  failed: editorState.saveError != null,
                ),
              ),
            ),
          ),
        ],
      ),
      // While the draft's saved data is still loading from Drift, the grid's done/not-done dots
      // and the completion count would read as blank/incomplete regardless of what's actually
      // saved — a flash of wrong information is worse than a brief spinner. See
      // ReportEditorNotifier._hydrate's own doc comment for why this load exists at all.
      body: editorState.isLoading
          ? const Center(child: CircularProgressIndicator())
          : SafeArea(
              top: false,
              child: SingleChildScrollView(
                padding: EdgeInsets.fromLTRB(
                  AppSpacing.pagePadding,
                  AppSpacing.lg,
                  AppSpacing.pagePadding,
                  // fabSafeBottom, not navClearance: this route is pushed full-screen
                  // (rootNavigatorKey) — the shell's floating pill nav is never drawn here.
                  context.fabSafeBottom,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Primary AI-assist action first, then the manual checklist below it — natural
                    // reading order for a technician who just opened the report. Always visible (no
                    // tile tap required), unlike the old buried-in-Dettagli button it replaces.
                    AiDraftAction(reportId: reportId),
                    // Only for a rapportino fed by a live AI draft (Task 12): sync hand edits back.
                    AiDraftFeedCard(reportId: reportId),
                    GridView.count(
                      // 2 columns on a phone, 4 on a tablet/wide window — same width-driven
                      // breakpoint (AppBottomNav.wideBreakpoint) altro_hub_screen.dart's Gestione
                      // grid already uses, reused here rather than inventing a second one. This
                      // used to be a flat 4-at-every-width (see git history for that reasoning:
                      // a 3-on-phone/4-on-wide split once wrapped a 4th tile to an orphaned lone
                      // row). With exactly 4 tiles, 2 columns produces two full, even rows — not
                      // an orphan — so DESIGN.md's "never more than one row of primary choices"
                      // rule no longer applies here; this is a deliberate 2x2 block, not a regression
                      // back to the old wrap bug.
                      crossAxisCount:
                          MediaQuery.sizeOf(context).width >= AppBottomNav.wideBreakpoint ? 4 : 2,
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      mainAxisSpacing: AppSpacing.md,
                      crossAxisSpacing: AppSpacing.md,
                      childAspectRatio: 1.0,
                      children: [
                        _StepTile(
                          icon: LucideIcons.fileText,
                          label: 'Dettagli',
                          done: dettagliDone,
                          onTap: () => _openDettagli(context),
                        ),
                        _StepTile(
                          icon: LucideIcons.clock,
                          label: 'Ore',
                          done: oreDone,
                          onTap: () => _openOre(context),
                        ),
                        _StepTile(
                          icon: LucideIcons.clipboardCheck,
                          label: 'Controlli',
                          done: controlliDone,
                          onTap: () => openCompartmentSheet(
                            context,
                            label: 'Controlli',
                            content: StepControlli(reportId: reportId, ticketId: ticketId),
                          ),
                        ),
                        _StepTile(
                          icon: LucideIcons.package,
                          label: 'Materiali',
                          done: materialiDone,
                          onTap: () => openCompartmentSheet(
                            context,
                            label: 'Materiali',
                            content: StepMaterialiFold(reportId: reportId),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: AppSpacing.md),
                    // Optional step, so a full-width row under the grid rather than a fifth tile
                    // (an orphan in the 2-column layout) and not part of the completion count.
                    _StrumentiRow(
                      count: ref.watch(strumentiSelectionProvider(reportId)).items.length,
                      onTap: () => openCompartmentSheet(
                        context,
                        label: 'Strumenti',
                        content: StepStrumenti(reportId: reportId),
                      ),
                    ),
                    const SizedBox(height: 20),
                    _CompletionCard(
                      missing: missing,
                      completed: [
                        dettagliDone,
                        oreDone,
                        controlliDone,
                        materialiDone,
                      ].where((d) => d).length,
                      onTap: () => openCompartmentSheet(
                        context,
                        label: 'Riepilogo',
                        content: StepRiepilogo(reportId: reportId),
                      ),
                    ),

                    const SizedBox(height: AppSpacing.sm),
                    _AllegatiRow(
                      count: editorState.allegatoRows.where((a) => !a.isSignature).length,
                      onTap: () => openCompartmentSheet(
                        context,
                        label: 'Allegati',
                        content: StepAllegati(reportId: reportId),
                      ),
                    ),
                  ],
                ),
              ),
            ),
    );
  }
}

// ══════════════════════════════════════════════════════════════════════════════
// _CompletionCard — Vetro gradient summary anchoring the checklist, and its tap target
//
// The grid alone left the rest of the screen a dead void with nothing telling the technician
// where they stood. Was the CHARCOAL/AppColors.Y card Ore's own "Totale ore" card used —
// Vetro's tint gradient carries the same "readout" job now (see _TicketRow's own note on why
// the strap language moved from brand-orange to tint across every module).
//
// It is also the only way into Riepilogo. Riepilogo used to sit in the grid as a fourth
// checklist item, ticked once both signatures existed — which asked the technician to treat
// "review the draft" as a box to check before they had reviewed anything. It is the pre-confirm
// step, not a peer of Dettagli/Ore/Materiali: tapping this card always opens it, complete or not,
// because seeing what's still missing — and filling it in — is what that screen is for.
// ══════════════════════════════════════════════════════════════════════════════

class _CompletionCard extends StatelessWidget {
  const _CompletionCard({required this.completed, required this.missing, required this.onTap});

  final int completed;

  /// What still stands between this draft and a complete send, in plain words.
  final List<String> missing;
  final VoidCallback onTap;

  // Dettagli, Ore, Controlli, Materiali — Controlli split into its own tile from what used to
  // be a Materiali sub-section (see StepControlli's own doc comment).
  static const _total = 4;

  @override
  Widget build(BuildContext context) {
    final ready = completed == _total && missing.isEmpty;
    final reducedMotion = MediaQuery.of(context).disableAnimations;
    return Material(
      color: Colors.transparent,
      borderRadius: AppRack.freeShape,
      child: InkWell(
        borderRadius: AppRack.freeShape,
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(AppSpacing.lg),
          decoration: BoxDecoration(
            borderRadius: AppRack.freeShape,
            color: context.colors.accent,
            boxShadow: [
              BoxShadow(
                color: context.colors.accent.withAlpha(90),
                blurRadius: 24,
                offset: const Offset(0, 12),
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Compilazione',
                      style: TextStyle(
                        fontFamily: 'Archivo',
                        color: Colors.white.withAlpha(200),
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 4),
                    // The one number on this whole screen that actually answers "am I done" — used
                    // to jump straight from one digit to the next with no transition, on the card
                    // that is the sole way into Riepilogo. A fade-through (out then in, not a
                    // crossfade) reads as the count ticking over rather than two different cards
                    // being swapped.
                    AnimatedSwitcher(
                      duration: reducedMotion ? Duration.zero : AppMotion.base,
                      transitionBuilder: (child, animation) =>
                          FadeTransition(opacity: animation, child: child),
                      child: Text(
                        '$completed di $_total',
                        key: ValueKey(completed),
                        style: const TextStyle(
                          fontFamily: 'Archivo Narrow',
                          color: Colors.white,
                          fontSize: 28,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      AnimatedSwitcher(
                        duration: reducedMotion ? Duration.zero : AppMotion.base,
                        transitionBuilder: (child, animation) =>
                            FadeTransition(opacity: animation, child: child),
                        child: Row(
                          key: ValueKey(ready),
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              ready ? LucideIcons.checkCircle2 : LucideIcons.circleDot,
                              size: 18,
                              color: Colors.white,
                            ),
                            const SizedBox(width: 8),
                            Flexible(
                              child: Text(
                                ready ? 'Pronto per l\'invio' : 'Da completare',
                                textAlign: TextAlign.end,
                                style: AppTextStyles.titleMedium.copyWith(color: Colors.white),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 4),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(
                            child: Text(
                              'Rivedi e invia',
                              textAlign: TextAlign.end,
                              style: TextStyle(
                                fontFamily: 'Archivo',
                                color: Colors.white.withAlpha(200),
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          Icon(LucideIcons.chevronRight, size: 14, color: Colors.white.withAlpha(200)),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
              if (missing.isNotEmpty) ...[
                const SizedBox(height: AppSpacing.sm),
                Text(
                  missing.join(' · '),
                  style: AppTextStyles.bodySmall.copyWith(color: Colors.white),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// "Strumenti" entry: a full-width row with the selected count. Not a completion tile: the step is
/// optional, so there is no done/not-done dot.
class _StrumentiRow extends StatelessWidget {
  const _StrumentiRow({required this.count, required this.onTap});

  final int count;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return AppCard.pressable(
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 40),
        child: Row(
          children: [
            Icon(LucideIcons.wrench, size: 20, color: c.ink),
            const SizedBox(width: AppSpacing.md),
            Expanded(
              child: Text(
                'Strumenti',
                style: TextStyle(fontWeight: FontWeight.w600, fontSize: 15, color: c.ink),
              ),
            ),
            Text(
              count == 0 ? 'Nessuno' : '$count selezionat${count == 1 ? 'o' : 'i'}',
              style: TextStyle(fontSize: 12, color: c.inkMuted),
            ),
            const SizedBox(width: AppSpacing.xs),
            Icon(LucideIcons.chevronRight, size: 16, color: c.inkMuted),
          ],
        ),
      ),
    );
  }
}


class _AllegatiRow extends StatelessWidget {
  const _AllegatiRow({required this.count, required this.onTap});

  final int count;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return AppCard.pressable(
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 40),
        child: Row(
          children: [
            Icon(LucideIcons.paperclip, size: 20, color: c.ink),
            const SizedBox(width: AppSpacing.md),
            Expanded(
              child: Text(
                'Foto e allegati ($count)',
                style: TextStyle(fontWeight: FontWeight.w600, fontSize: 15, color: c.ink),
              ),
            ),
            const SizedBox(width: AppSpacing.xs),
            Icon(LucideIcons.chevronRight, size: 16, color: c.inkMuted),
          ],
        ),
      ),
    );
  }
}

// ══════════════════════════════════════════════════════════════════════════════
// _StepTile — CompartmentTile plus a completion mark
// ══════════════════════════════════════════════════════════════════════════════

/// A [VetroCompartmentTile] with a filled/hollow completion dot — the "what's left" read a
/// stepper's numbered discs used to give for free. No forced order and no discs to number, so
/// this is the one piece of state the grid still needs to carry per tile.
class _StepTile extends StatelessWidget {
  const _StepTile({
    required this.icon,
    required this.label,
    required this.done,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool done;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    // fit: expand — a bare Stack gives the tile loose constraints, so it shrinks to content
    // width and leaves the badge floating at the grid cell's corner instead of the tile's own
    // corner (visible as a detached circle to the right of each tile).
    // Merged so a screen reader hears "Ore, Da fare" as one thing.
    return MergeSemantics(
      child: Stack(
        fit: StackFit.expand,
        children: [
          AppCompartmentTile(icon: icon, label: label, onTap: onTap),
          Positioned(
            top: 10,
            right: 10,
            // The one confirmation that a compartment's work actually registered — returning from
            // Ore or Materiali having just filled something in, this badge used to just flip with
            // no transition at all. A scale+fade reads as the tile "catching" the checkmark rather
            // than silently being a different icon on the next frame.
            child: AnimatedSwitcher(
              duration: AppMotion.duration(context, AppMotion.base),
              transitionBuilder: (child, animation) => ScaleTransition(
                scale: animation,
                child: FadeTransition(opacity: animation, child: child),
              ),
              child: Row(
                key: ValueKey(done),
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    done ? 'Fatto' : 'Da fare',
                    style: AppTextStyles.bodySmall.copyWith(color: context.colors.inkMuted),
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  Icon(
                    done ? LucideIcons.checkCircle2 : LucideIcons.circle,
                    size: 16,
                    color: done ? context.colors.green : context.colors.borderMedium,
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// "Salvato sul telefono" in the header: what the autosave actually guarantees.
class _SaveState extends StatelessWidget {
  const _SaveState({super.key, required this.isSaving, required this.failed});

  final bool isSaving;
  final bool failed;

  @override
  Widget build(BuildContext context) {
    if (isSaving) {
      return Semantics(
        label: 'Salvataggio in corso',
        child: SizedBox(
          width: 18,
          height: 18,
          child: CircularProgressIndicator(strokeWidth: 2, color: context.colors.accent),
        ),
      );
    }
    final color = failed ? context.colors.red : context.colors.inkMuted;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(failed ? LucideIcons.alertCircle : LucideIcons.check, size: 16, color: color),
        const SizedBox(width: AppSpacing.xs),
        // Two short lines: the header's actions do not shrink, and the title needs the rest.
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 88),
          child: Text(
            failed ? 'Non salvato' : 'Salvato sul telefono',
            maxLines: 2,
            style: AppTextStyles.bodySmall.copyWith(color: color),
          ),
        ),
      ],
    );
  }
}
