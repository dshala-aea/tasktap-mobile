// dart format width=100
import 'dart:async';

import 'package:flutter/material.dart';

import '../../../core/widgets/widgets.dart';

import 'package:tasktap_mobile/core/icons/app_lucide_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/time/business_time.dart';
import '../../../core/time/business_time_providers.dart';
// Uses StepLabel — the padding-free sibling of SectionTitle, for headings inside a padded card.
import '../../../presentation/providers/report_editor_providers.dart';
import '../../../presentation/providers/schedule_providers.dart';
import '../../materiali/materiale_qty_field.dart';
import '../removed_toast.dart';

import 'package:tasktap_mobile/core/theme/app_palette.dart';
import 'package:tasktap_mobile/core/theme/app_rack.dart';
import 'package:tasktap_mobile/core/theme/app_spacing.dart';

// ══════════════════════════════════════════════════════════════════════════════
// Step 2 — Ore
//
// Per-technician hours tiles (HH/MM) + km/travel + start/stop timer.
// Dark "Totale ore" summary card at the bottom.
// Folds old step_staff.dart logic with design-system styling.
// ══════════════════════════════════════════════════════════════════════════════

class StepOre extends ConsumerWidget {
  const StepOre({super.key, required this.reportId});

  final String reportId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(reportEditorProvider(reportId));
    final businessTime = ref.watch(businessTimeProvider);
    final notifier = ref.read(reportEditorProvider(reportId).notifier);
    final totalOre = state.staffRows.fold<double>(0, (sum, r) => sum + r.effectiveHours);

    // A Column, not a ListView: this sits inside the compartment sheet's own ambient
    // SingleChildScrollView now, not a screen-height-bounded Expanded body — an inner scrollable
    // here would fight the outer one for an unbounded height and crash on layout.
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.pagePadding,
        AppSpacing.base,
        AppSpacing.pagePadding,
        AppSpacing.xl,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          StepLabel(title: 'Tecnici / Ore lavorate'),
          const SizedBox(height: 12),
          if (state.staffRows.isEmpty)
            Padding(
              padding: EdgeInsets.symmetric(vertical: AppSpacing.xxl),
              child: Center(
                child: Text(
                  'Nessun tecnico aggiunto.\nPremi il pulsante per aggiungere.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: context.colors.inkMuted, fontSize: 15),
                ),
              ),
            )
          else
            ...state.staffRows.map((row) {
              return Padding(
                // Keyed: the tile owns its text fields, which must not move to another
                // technician when a row above is removed.
                key: ValueKey(row.id),
                padding: const EdgeInsets.only(bottom: AppSpacing.md),
                child: _StaffTile(
                  row: row,
                  businessTime: businessTime,
                  onUpdate: (updated) => notifier.updateStaff(updated),
                  onRemove: () async {
                    final undo = await notifier.removeStaff(row.id);
                    if (context.mounted) showRemovedToast(context, 'Tecnico rimosso', undo);
                  },
                  onStartTimer: () => notifier.startTimer(row.id),
                  onStopTimer: () => notifier.stopTimer(row.id),
                ),
              );
            }),

          // Add staff button
          AppButton.secondary(
            label: 'Aggiungi tecnico',
            icon: const Icon(LucideIcons.userPlus),
            onPressed: () => _showAddStaffDialog(context, ref),
          ),
          const SizedBox(height: 20),

          // ── Totale ore dark card ───────────────────────────────────────
          _TotalOreCard(totalOre: totalOre, staffCount: state.staffRows.length),
          const SizedBox(height: 8),
        ],
      ),
    );
  }

  /// Picks a colleague from the synced list.
  ///
  /// This used to be two text boxes — a name, and the colleague's **user id**. Nobody on a roof
  /// knows a UUID, so the id was left blank, and the code then invented `user-<timestamp>`. Those
  /// hours reached payroll and the customer's invoice attributed to a person who does not exist,
  /// and nothing anywhere said so.
  ///
  /// A picker also means no keyboard: one thumb, gloves on, in the rain.
  void _showAddStaffDialog(BuildContext context, WidgetRef ref) {
    final notifier = ref.read(reportEditorProvider(reportId).notifier);
    final alreadyAdded = ref
        .read(reportEditorProvider(reportId))
        .staffRows
        .map((r) => r.userId)
        .toSet();

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => Consumer(
        builder: (ctx, innerRef, _) {
          final colleagues = innerRef.watch(allColleaguesProvider);

          return SafeArea(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.7),
              child: colleagues.when(
                loading: () => const Padding(
                  padding: EdgeInsets.all(AppSpacing.xxl),
                  child: Center(child: CircularProgressIndicator()),
                ),
                error: (_, _) =>
                    const _StaffPickerMessage(text: 'Impossibile leggere l\'elenco dei colleghi.'),
                data: (all) {
                  // Someone already on this rapportino is not offered again — re-adding them
                  // would double their hours, and the list is short enough that a disabled row
                  // would just be noise.
                  final selectable = all.where((c) => !alreadyAdded.contains(c.id)).toList();

                  if (all.isEmpty) {
                    return const _StaffPickerMessage(
                      text:
                          'Nessun collega disponibile.\n\n'
                          'L\'elenco arriva dalla sincronizzazione: collegati a internet una '
                          'volta e riprova.',
                    );
                  }
                  if (selectable.isEmpty) {
                    return const _StaffPickerMessage(
                      text: 'Hai già aggiunto tutti i colleghi disponibili.',
                    );
                  }

                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Padding(
                        padding: EdgeInsets.fromLTRB(
                          AppSpacing.lg,
                          AppSpacing.xs,
                          AppSpacing.lg,
                          AppSpacing.md,
                        ),
                        child: Text(
                          'Chi ha lavorato con te?',
                          style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
                        ),
                      ),
                      Flexible(
                        child: ListView.builder(
                          shrinkWrap: true,
                          itemCount: selectable.length,
                          itemBuilder: (_, i) {
                            final c = selectable[i];
                            return ListTile(
                              // 56dp, not the Material default — this list is tapped with a
                              // gloved thumb, one-handed, and a mis-tap adds the wrong person's
                              // hours to a customer's invoice.
                              minVerticalPadding: 16,
                              leading: const Icon(LucideIcons.user, size: 28),
                              title: Text(
                                c.displayName,
                                style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
                              ),
                              onTap: () {
                                notifier.addStaff(
                                  StaffRow(
                                    id: 'staff-${c.id}',
                                    userId: c.id,
                                    displayName: c.displayName,
                                  ),
                                );
                                Navigator.pop(ctx);
                              },
                            );
                          },
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          );
        },
      ),
    );
  }
}

/// Anything the picker has to say instead of a list — always a reason and a way forward, never a
/// bare empty box. A technician who cannot add a colleague needs to know whether to wait for
/// signal or call the office.
class _StaffPickerMessage extends StatelessWidget {
  const _StaffPickerMessage({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.xl,
        AppSpacing.sm,
        AppSpacing.xl,
        AppSpacing.xxl,
      ),
      child: Text(
        text,
        style: TextStyle(fontSize: 16, height: 1.4, color: context.colors.inkFaint),
      ),
    );
  }
}

// ── Staff tile ─────────────────────────────────────────────────────────────────

class _StaffTile extends StatefulWidget {
  const _StaffTile({
    required this.row,
    required this.businessTime,
    required this.onUpdate,
    required this.onRemove,
    required this.onStartTimer,
    required this.onStopTimer,
  });

  final BusinessTime businessTime;
  final StaffRow row;
  final ValueChanged<StaffRow> onUpdate;
  final VoidCallback onRemove;
  final VoidCallback onStartTimer;
  final VoidCallback onStopTimer;

  @override
  State<_StaffTile> createState() => _StaffTileState();
}

class _StaffTileState extends State<_StaffTile> {
  late final TextEditingController _hoursCtrl;
  late final TextEditingController _kmCtrl;

  @override
  void initState() {
    super.initState();
    _hoursCtrl = TextEditingController(text: _fieldText(widget.row.hoursWorked));
    _kmCtrl = TextEditingController(
      text: widget.row.kmTraveled > 0 ? _fieldText(widget.row.kmTraveled) : '',
    );
  }

  @override
  void didUpdateWidget(covariant _StaffTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Keep the controller in sync when the row's hours or intervals change from outside this
    // field (a sync, or the office's edit): the readout swaps between the timer and the field.
    if (widget.row.hoursWorked != oldWidget.row.hoursWorked ||
        (oldWidget.row.segments.isNotEmpty && widget.row.segments.isEmpty)) {
      _syncText(_hoursCtrl, widget.row.hoursWorked);
    }
    if (widget.row.kmTraveled != oldWidget.row.kmTraveled) {
      _syncText(_kmCtrl, widget.row.kmTraveled);
    }
  }

  /// Rewrites a box only when it says something else than the row. A keystroke saves the value
  /// and comes straight back here: reformatting it then would change the text being typed.
  void _syncText(TextEditingController controller, double? value) {
    if ((_parseNum(controller.text) ?? 0) == (value ?? 0)) return;
    controller.text = _fieldText(value);
  }

  void _onHoursChanged(String v) {
    final row = widget.row;
    if (v.trim().isEmpty) {
      // A row with a start and end falls back to that span when it has no total, so an emptied
      // box must say zero there, or the old span would be saved as the hours.
      final hasSpan = row.startTime != null && row.endTime != null;
      widget.onUpdate(
        hasSpan ? row.copyWith(hoursWorked: 0) : row.copyWith(clearHoursWorked: true),
      );
      return;
    }
    final h = _parseNum(v);
    if (h != null) widget.onUpdate(row.copyWith(hoursWorked: h));
  }

  @override
  void dispose() {
    _hoursCtrl.dispose();
    _kmCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final row = widget.row;

    return AppCard(
      padding: const EdgeInsets.all(AppSpacing.base),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Header row
          Row(
            children: [
              const RowIconTile(icon: LucideIcons.user, size: 36, iconSize: 18, circle: true),
              const SizedBox(width: 10),
              Expanded(
                child: Consumer(
                  builder: (context, ref, _) => Text(
                    row.displayName.isNotEmpty
                        ? row.displayName
                        : (ref.watch(colleagueNameProvider(row.userId)).value ??
                              'Collega non ancora sincronizzato'),
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 15,
                      color: context.colors.ink,
                    ),
                  ),
                ),
              ),
              // Timer badge / start button
              if (row.timerRunning)
                _RunningTimerBadge(startedAt: row.timerStartedAt, onStop: widget.onStopTimer)
              else
                IconButton(
                  icon: Icon(LucideIcons.timer, color: context.colors.inkMuted),
                  tooltip: 'Avvia timer',
                  constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
                  onPressed: widget.onStartTimer,
                ),
              IconButton(
                icon: Icon(LucideIcons.trash2, color: context.colors.red),
                tooltip: 'Rimuovi',
                constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
                onPressed: widget.onRemove,
              ),
            ],
          ),
          const SizedBox(height: 12),

          // HH / MM tiles
          //
          // Ore is a readout, not a field, once the timer has recorded intervals: those hours
          // are measured, and a typed number would be silently reverted on the next save
          // (`_staffToCompanion` persists `effectiveHours`, which sums the intervals). Km has no
          // such twin and stays editable in every case.
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: row.segments.isEmpty
                    ? _NumField(
                        controller: _hoursCtrl,
                        label: 'Ore',
                        suffix: 'h',
                        onChanged: _onHoursChanged,
                      )
                    : _ReadOnlyHours(hours: row.effectiveHours),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _NumField(
                  controller: _kmCtrl,
                  label: 'Km percorsi',
                  suffix: 'km',
                  onChanged: (v) {
                    final km = _parseNum(v) ?? 0.0;
                    widget.onUpdate(row.copyWith(kmTraveled: km));
                  },
                ),
              ),
            ],
          ),

          // Full width, under both tiles: in the half-width slot beside Km this sentence wraps
          // to five lines and drags the pair out of shape.
          if (row.segments.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              'Calcolate dal timer: le ore si modificano solo sostituendo il timer.',
              style: TextStyle(color: context.colors.inkMuted, fontSize: 11, height: 1.35),
            ),
          ],

          // Timer time range display
          if (row.startTime != null) ...[
            const SizedBox(height: 8),
            Text(
              'Inizio: ${_fmtTime(row.startTime!)}'
              '${row.endTime != null ? ' → Fine: ${_fmtTime(row.endTime!)}' : ' (in corso)'}',
              style: TextStyle(color: context.colors.inkMuted, fontSize: 12),
            ),
            Text(
              'Ore effettive: ${_formatHours(row.effectiveHours)}h'
              '${row.segments.length > 1 ? ' · ${row.segments.length} intervalli' : ''}',
              style: TextStyle(
                fontWeight: FontWeight.bold,
                fontSize: 12,
                color: context.colors.ink,
              ),
            ),
          ],
        ],
      ),
    );
  }

  String _fmtTime(DateTime dt) => widget.businessTime.formatInZone(dt, 'HH:mm');
}

// ── Running timer badge ────────────────────────────────────────────────────────

class _RunningTimerBadge extends StatefulWidget {
  const _RunningTimerBadge({this.startedAt, required this.onStop});

  final DateTime? startedAt;
  final VoidCallback onStop;

  @override
  State<_RunningTimerBadge> createState() => _RunningTimerBadgeState();
}

class _RunningTimerBadgeState extends State<_RunningTimerBadge> {
  // Once a second: the label has no finer digit to redraw.
  late final Timer _ticker;

  @override
  void initState() {
    super.initState();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
  }

  @override
  void dispose() {
    _ticker.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final elapsed = widget.startedAt != null
        ? DateTime.now().toUtc().difference(widget.startedAt!)
        : Duration.zero;
    final hh = elapsed.inHours.toString().padLeft(2, '0');
    final mm = (elapsed.inMinutes % 60).toString().padLeft(2, '0');
    final ss = (elapsed.inSeconds % 60).toString().padLeft(2, '0');

    final label = '$hh:$mm:$ss';
    return Semantics(
      // No live region: it would announce the running time every second.
      button: true,
      label: 'Timer in corso $label, tocca per fermare',
      child: AppTappable(
        onTap: widget.onStop,
        color: context.colors.accent.withAlpha(31),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: context.colors.accent),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        child: ExcludeSemantics(
          // The tappable's own Semantics above already carries the label; excluding
          // this Text keeps a screen reader from announcing the raw digits a second time.
          child: Text(
            label,
            style: TextStyle(
              fontFamily: 'IBM Plex Mono',
              fontWeight: FontWeight.w600,
              fontSize: 14,
              color: context.colors.ink,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ),
    );
  }
}

// ── Numeric input field ────────────────────────────────────────────────────────

/// One or two decimals, comma separator — the app's hours figure everywhere on this screen (the
/// readout, the "Ore effettive" line, the total). Two so a quarter hour is not shown as 0,3.
String _formatHours(double hours) {
  final s = hours.toStringAsFixed(2);
  return (s.endsWith('0') ? s.substring(0, s.length - 1) : s).replaceAll('.', ',');
}

/// The text of an editable box: comma separator, at most two decimals, no padding zeros so there is
/// nothing to delete before typing more.
String _fieldText(double? value) =>
    value == null ? '' : _formatHours(value).replaceFirst(RegExp(r',0$'), '');

double? _parseNum(String text) => double.tryParse(text.trim().replaceAll(',', '.'));

/// The timer's own total, in the footprint the editable Ore field occupies.
///
/// A readout rather than a disabled text field: a greyed-out box still looks like a box waiting
/// for a tap, and "disabled" reads as a missing permission. Nothing is being withheld from the
/// technician here — these hours were measured for them, and the row below says so.
class _ReadOnlyHours extends StatelessWidget {
  const _ReadOnlyHours({required this.hours});

  final double hours;

  @override
  Widget build(BuildContext context) {
    final value = _formatHours(hours);
    return Semantics(
      // One node named and valued like the editable field this replaces. AppTextField merges its
      // label into the input's own node; a bare container does not, so the visible "Ore" label has
      // to be INSIDE this subtree for `excludeSemantics` to fold it in — wrapping only the shell's
      // child leaves it a sibling announcing a second, nameless "ORE".
      //
      // Three loose Texts would read as "ORE", "2,0", "h" — a value with no name, reached by a
      // swipe and then another.
      container: true,
      excludeSemantics: true,
      label: 'Ore',
      value: '$value h',
      child: AppFieldShell(
        label: 'Ore',
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md, vertical: AppSpacing.md),
          decoration: BoxDecoration(
            color: context.colors.bg3,
            borderRadius: BorderRadius.circular(AppSpacing.inputRadius),
            border: Border.all(color: context.colors.borderLight),
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                    color: context.colors.ink,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
              Text('h', style: TextStyle(color: context.colors.inkMuted)),
            ],
          ),
        ),
      ),
    );
  }
}

class _NumField extends StatelessWidget {
  const _NumField({
    required this.controller,
    required this.label,
    required this.suffix,
    required this.onChanged,
  });

  final TextEditingController controller;
  final String label;
  final String suffix;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    // AppTextField, like every other field. This one used to hand-roll a TextFormField inside
    // AppFieldShell, which duplicated AppTextField's own label-above treatment instead of reusing
    // it, and hand-rolled its border radius and padding, so an ore box did not match the box
    // beside it.
    return AppTextField(
      label: label,
      controller: controller,
      suffixIcon: suffix.isEmpty
          ? null
          : Padding(
              padding: const EdgeInsets.only(right: AppSpacing.md),
              child: Center(
                widthFactor: 1,
                child: Text(suffix, style: TextStyle(color: context.colors.inkMuted)),
              ),
            ),
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      // Both separators (an Italian keyboard offers a comma), one at most, two decimals.
      inputFormatters: const [DecimalQtyInputFormatter()],
      onChanged: onChanged,
    );
  }
}

// ── Totale ore dark card ──────────────────────────────────────────────────────

class _TotalOreCard extends StatelessWidget {
  const _TotalOreCard({required this.totalOre, required this.staffCount});

  final double totalOre;
  final int staffCount;

  @override
  Widget build(BuildContext context) {
    // Flat AppColors.Y fill — same "Compilazione N di 4" readout job as
    // rapportino_form_screen.dart's own _CompletionCard, same reasoning for the switch.
    return Container(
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
      child: Row(
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Totale ore',
                style: TextStyle(
                  fontFamily: 'Archivo',
                  color: Colors.white.withAlpha(200),
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '${_formatHours(totalOre)} h',
                style: const TextStyle(
                  fontFamily: 'Archivo Narrow',
                  color: Colors.white,
                  fontSize: 28,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ],
          ),
          const Spacer(),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                'Tecnici',
                style: TextStyle(
                  fontFamily: 'Archivo',
                  color: Colors.white.withAlpha(200),
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '$staffCount',
                style: const TextStyle(
                  fontFamily: 'Archivo Narrow',
                  color: Colors.white,
                  fontSize: 28,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
