// dart format width=100
import 'dart:io';

import 'package:flutter/material.dart';

import '../../../core/widgets/widgets.dart';
import '../../materiali/materiale_picker_dialog.dart';
import '../../materiali/materiale_qty_field.dart';

import 'package:tasktap_mobile/core/icons/app_lucide_icons.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';

import '../../../core/files/capture_store.dart';
import '../../admin/admin_widgets.dart';
// Uses StepLabel — the padding-free sibling of SectionTitle, for headings inside a padded card.
import '../../../data/reports/ticket_controls_cache_repository.dart';
import '../../../presentation/providers/report_editor_providers.dart';
import '../../../presentation/providers/schedule_providers.dart';
import '../report_image_picker.dart';
import '../../checklist/asset_checklist_entry_card.dart';
import '../../checklist/checklist_providers.dart';
import '../../ticket/control_group_accordion.dart';
import '../../ticket/ticket_detail_api_client.dart';

import 'package:tasktap_mobile/core/theme/app_palette.dart';
import 'package:tasktap_mobile/core/theme/app_spacing.dart';

// ══════════════════════════════════════════════════════════════════════════════
// Step 3 — Materiali  (folds Foto/Allegati as a sub-section)
//
// - Qty steppers (− value +) per MaterialeRow
// - "Aggiungi materiale" opens picker dialog
// - "Nessun materiale" toggle (setMaterialiNotRequired)
// - Foto/allegati sub-section (addAllegato/removeAllegato)
//
// Controlli used to fold in here too — it's its own compartment tile now (StepControlli, bottom
// of this file); see that class's own doc comment for why.
// ══════════════════════════════════════════════════════════════════════════════

class StepMaterialiFold extends ConsumerWidget {
  const StepMaterialiFold({super.key, required this.reportId, this.attachmentsOnly = false});

  final String reportId;

  /// When true this widget renders only the photo/PDF attachment section.
  final bool attachmentsOnly;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(reportEditorProvider(reportId));
    final notifier = ref.read(reportEditorProvider(reportId).notifier);
    if (attachmentsOnly) {
      return _buildAttachments(context, ref, state, notifier);
    }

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
          // ── "Nessun materiale" toggle ──────────────────────────────────────
          AppCard(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.base,
              AppSpacing.xs,
              AppSpacing.base,
              AppSpacing.xs,
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    'Nessun materiale utilizzato',
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 14,
                      color: context.colors.ink,
                    ),
                  ),
                ),
                AppToggle(
                  value: state.materialiNotRequired,
                  onChanged: (v) => notifier.setMaterialiNotRequired(v),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),

          if (!state.materialiNotRequired) ...[
            // ── Materiali list ──────────────────────────────────────────────
            StepLabel(title: 'Materiali (${state.materialeRows.length})'),
            const SizedBox(height: 8),
            if (state.materialeRows.isEmpty)
              Padding(
                padding: EdgeInsets.symmetric(vertical: AppSpacing.md),
                child: Text(
                  'Nessun materiale aggiunto.',
                  style: TextStyle(color: context.colors.inkMuted),
                ),
              )
            else
              ...state.materialeRows.map(
                (row) => Padding(
                  key: ValueKey(row.id),
                  padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                  child: _MaterialeQtyStepper(
                    row: row,
                    onQtyChanged: (qty) => notifier.updateMateriale(row.copyWith(quantity: qty)),
                    onNotesChanged: (notes) =>
                        notifier.updateMateriale(row.copyWith(notes: notes)),
                    onRemove: () => notifier.removeMateriale(row.id),
                  ),
                ),
              ),
            const SizedBox(height: 8),
            AppButton.secondary(
              label: 'Aggiungi materiale',
              icon: const Icon(LucideIcons.plusSquare),
              onPressed: () => _showAddMaterialeDialog(context, ref, state.ticketId),
            ),
            const SizedBox(height: 24),
          ],

          // Controlli moved to its own compartment tile (see StepControlli, bottom of this file)
          // — it used to live here, bundling a third unrelated sub-flow (a server-driven
          // checklist with its own loading/error/empty states) into a tile already carrying
          // materials-picking and photo capture. Densest screen in the rapportino, on the one
          // task where a mis-tap has real cost; splitting it was the fix, not just a nice-to-have.

        ],
      ),
    );
  }

  Widget _buildAttachments(
    BuildContext context,
    WidgetRef ref,
    ReportEditorState state,
    ReportEditorNotifier notifier,
  ) {
    final photos = state.allegatoRows.where((a) => !a.isSignature).toList();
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
          // ── Foto / Allegati sub-section ────────────────────────────────────
          StepLabel(title: 'Foto / Allegati (${photos.length})'),
          const SizedBox(height: 8),
          if (photos.isNotEmpty) ...[
            GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 3,
                crossAxisSpacing: 8,
                mainAxisSpacing: 8,
              ),
              itemCount: photos.length,
              itemBuilder: (ctx, i) => _PhotoThumb(
                row: photos[i],
                onRemove: () => notifier.removeAllegato(photos[i].id),
              ),
            ),
            const SizedBox(height: 12),
          ],
          Row(
            children: [
              Expanded(
                child: AppButton.secondary(
                  label: 'Galleria',
                  icon: const Icon(LucideIcons.image),
                  onPressed: () => _pickImage(context, ref, ImageSource.gallery),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: AppButton(
                  label: 'Fotocamera',
                  icon: const Icon(LucideIcons.camera),
                  onPressed: () => _pickImage(context, ref, ImageSource.camera),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          // Item 7: image_picker only ever offers camera/gallery, so a PDF (a datasheet, a signed
          // delivery note, a manufacturer certificate) could never be attached from here at all —
          // separate from any backend-side content-type restriction, which a backend agent is
          // relaxing concurrently. Goes through the same addAllegato path images already use.
          AppButton.secondary(
            label: 'Documento (PDF)',
            icon: const Icon(LucideIcons.fileText),
            onPressed: () => _pickDocument(context, ref),
          ),
        ],
      ),
    );
  }

  Future<void> _showAddMaterialeDialog(
    BuildContext context,
    WidgetRef ref,
    String? ticketId,
  ) async {
    final result = await showMaterialePickerDialog(context, ticketId: ticketId);
    if (result == null || !context.mounted) return;
    final notifier = ref.read(reportEditorProvider(reportId).notifier);
    await notifier.addMateriale(
      MaterialeRow(
        id: 'mat-${DateTime.now().millisecondsSinceEpoch}',
        reportId: reportId,
        materialeId: result.materialeId,
        freeTextName: result.materialeId == null ? result.freeTextName : null,
        quantity: result.quantity,
        unitOfMeasure: result.unitOfMeasure,
        magazzinoId: result.magazzinoId,
      ),
    );
  }

  Future<void> _pickImage(BuildContext context, WidgetRef ref, ImageSource source) async {
    final notifier = ref.read(reportEditorProvider(reportId).notifier);
    try {
      final images = await pickReportImages(source: source);
      if (images.isEmpty) return;
      for (var index = 0; index < images.length; index++) {
        final xfile = images[index];
        // Copy into the app's own `captures/` BEFORE anything points at it: the picker's path lives
        // in purgeable temp storage, and a purge between now and submit is a rapportino that can
        // never be sent (audit F6). A copy failure throws into the catch below, so a temp path is
        // never what the draft ends up holding.
        final captured = await (await ref.read(captureStoreProvider.future)).save(
          xfile.path,
          fileName: xfile.name,
          // The plugin re-encodes a picked image to JPEG (imageQuality is set), so an unknown
          // extension is still jpeg rather than the octet-stream default.
          contentType: contentTypeForFileName(xfile.name, fallback: 'image/jpeg'),
        );
        final id = 'photo-${DateTime.now().microsecondsSinceEpoch}-$index';
        await notifier.addAllegato(
          AllegatoRow(
            id: id,
            localPath: captured.path,
            fileName: captured.fileName,
            contentType: captured.contentType,
            sizeBytes: captured.sizeBytes,
          ),
        );
      }
    } catch (e) {
      // Local capture and file write — never a server call, so there is no status to interpret and
      // one honest sentence covers every way it fails. It used to print the exception, which on a
      // full phone read as the app crashing rather than the storage being full.
      if (context.mounted) {
        showAppToast(
          context,
          message: 'Foto non salvata. Riprova, e controlla lo spazio libero sul telefono.',
          tone: ToastTone.error,
        );
      }
    }
  }

  /// Item 7: a document (PDF) alongside the camera/gallery photo pickers above. Goes through the
  /// same `addAllegato` path — same local row shape, same pending-upload flag, same eventual
  /// upload — images already use; only the source and the resulting `contentType` differ.
  Future<void> _pickDocument(BuildContext context, WidgetRef ref) async {
    final notifier = ref.read(reportEditorProvider(reportId).notifier);
    try {
      final dynamic result = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['pdf'],
      );
      // file_picker's static pickFiles has returned both a FilePickerResult and, in 12.x, the
      // picked list directly. Accept both without naming the result type: the type is absent from
      // the version CI resolves, and naming it there is a compile error, not a graceful fallback.
      final List<PlatformFile> files;
      if (result is List<PlatformFile>) {
        files = result;
      } else {
        files = (result?.files as List<PlatformFile>?) ?? const <PlatformFile>[];
      }
      if (files.isEmpty) return;
      final picked = files.first;
      // Path-based, like image_picker's XFile above — this app ships mobile-only (no web/
      // target), where FilePicker always returns a real file path.
      if (picked.path == null) return;
      // Same durable-copy rule as the photo picker above (audit F6): the picked document is
      // copied into `captures/` now, and only that path is stored on the draft.
      final captured = await (await ref.read(captureStoreProvider.future)).save(
        picked.path!,
        fileName: picked.name,
        contentType: contentTypeForFileName(picked.name, fallback: 'application/pdf'),
      );
      final id = 'doc-${DateTime.now().millisecondsSinceEpoch}';
      await notifier.addAllegato(
        AllegatoRow(
          id: id,
          localPath: captured.path,
          fileName: captured.fileName,
          contentType: captured.contentType,
          sizeBytes: captured.sizeBytes,
        ),
      );
    } catch (e) {
      // Same reasoning as _pickImage's own catch above — local pick + file read, no server call.
      if (context.mounted) {
        showAppToast(
          context,
          message: 'Documento non salvato. Riprova, e controlla lo spazio libero sul telefono.',
          tone: ToastTone.error,
        );
      }
    }
  }
}

// ── Qty stepper card ──────────────────────────────────────────────────────────

class _MaterialeQtyStepper extends ConsumerStatefulWidget {
  const _MaterialeQtyStepper({
    required this.row,
    required this.onQtyChanged,
    required this.onNotesChanged,
    required this.onRemove,
  });

  final MaterialeRow row;
  final ValueChanged<double> onQtyChanged;
  final ValueChanged<String> onNotesChanged;
  final VoidCallback onRemove;

  @override
  ConsumerState<_MaterialeQtyStepper> createState() => _MaterialeQtyStepperState();
}

class _MaterialeQtyStepperState extends ConsumerState<_MaterialeQtyStepper> {
  late final TextEditingController _qtyCtrl;

  @override
  void initState() {
    super.initState();
    _qtyCtrl = TextEditingController(text: formatMaterialeQty(widget.row.quantity));
  }

  @override
  void didUpdateWidget(_MaterialeQtyStepper oldWidget) {
    super.didUpdateWidget(oldWidget);
    // The −/+ buttons (and an import) change quantity outside the field; typing writes the parsed
    // value back first, so an equal value means there is nothing to refresh.
    final typed = parseMaterialeQty(_qtyCtrl.text) ?? 0;
    if (typed != widget.row.quantity) {
      _qtyCtrl.text = formatMaterialeQty(widget.row.quantity);
    }
  }

  @override
  void dispose() {
    _qtyCtrl.dispose();
    super.dispose();
  }

  void _onChanged(String text) {
    final parsed = parseMaterialeQty(text);
    if (parsed != null) widget.onQtyChanged(parsed);
  }

  Future<void> _editNote() async {
    final controller = TextEditingController(text: widget.row.notes ?? '');
    final note = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Nota materiale'),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLength: 500,
          maxLines: 3,
          decoration: const InputDecoration(
            hintText: 'Es. bollo, bolla di acquisto, riferimento fornitore…',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Annulla'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(controller.text),
            child: const Text('Salva'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (!mounted || note == null) return;
    widget.onNotesChanged(note.trim());
  }

  @override
  Widget build(BuildContext context) {
    final row = widget.row;
    // A catalog pick (materialeId set, no free text) only carries the raw id on this row — the
    // name lives in the local materiali mirror, same resolver used by rapportino_view_screen.dart
    // and the add-material picker. Without this, a technician sees a bare GUID for every catalog
    // material until the report reloads.
    final resolvedName = row.freeTextName != null || row.materialeId == null
        ? null
        : ref.watch(materialeNameProvider(row.materialeId!)).value;
    // An imported row can point at a catalog entry this device has not synced yet: say so
    // instead of showing a bare GUID (the id is still kept and submitted).
    final displayName =
        row.freeTextName ??
        resolvedName ??
        (row.materialeId != null ? 'Materiale non ancora sincronizzato' : '');

    return AppCard(
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.base, vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(LucideIcons.package, size: 18, color: context.colors.inkMuted),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      displayName,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 14,
                        color: context.colors.ink,
                      ),
                    ),
                    if (row.unitOfMeasure != null)
                      Text(
                        row.unitOfMeasure!,
                        style: TextStyle(color: context.colors.inkMuted, fontSize: 11),
                      ),
                    if (row.notes?.isNotEmpty ?? false)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(
                          row.notes!,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: context.colors.inkMuted, fontSize: 11),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              // − [typeable qty] + — the field takes the numeric keyboard and decimals; the buttons
              // remain for quick whole-unit adjustments.
              QtyStepButton(
                icon: LucideIcons.minus,
                label: 'Diminuisci quantità',
                onTap: row.quantity > 1 ? () => widget.onQtyChanged(row.quantity - 1) : null,
              ),
              const SizedBox(width: 6),
              SizedBox(
                width: 76,
                child: TextField(
                  key: const Key('materiale-qty-field'),
                  controller: _qtyCtrl,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  inputFormatters: const [DecimalQtyInputFormatter()],
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 16,
                    color: context.colors.ink,
                  ),
                  decoration: InputDecoration(
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(vertical: 10, horizontal: 6),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                  ),
                  onChanged: _onChanged,
                ),
              ),
              const SizedBox(width: 6),
              QtyStepButton(
                icon: LucideIcons.plus,
                label: 'Aumenta quantità',
                onTap: () => widget.onQtyChanged(row.quantity + 1),
              ),
              const Spacer(),
              IconButton(
                icon: Icon(
                  LucideIcons.fileText,
                  size: 18,
                  color: (row.notes?.isNotEmpty ?? false)
                      ? context.colors.accent
                      : context.colors.inkMuted,
                ),
                tooltip: 'Nota materiale',
                constraints: const BoxConstraints(minWidth: 40, minHeight: 44),
                onPressed: _editNote,
              ),
              IconButton(
                icon: Icon(LucideIcons.trash2, color: context.colors.red, size: 18),
                tooltip: 'Rimuovi materiale',
                constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
                onPressed: widget.onRemove,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// ── Photo thumbnail ───────────────────────────────────────────────────────────

class _PhotoThumb extends StatelessWidget {
  const _PhotoThumb({required this.row, required this.onRemove});

  final AllegatoRow row;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    // The grid renders these three-up (see the `SliverGridDelegateWithFixedCrossAxisCount`
    // above) at a small square tile, but a camera photo decodes at full sensor resolution —
    // easily 3000+ px on a side. Without cacheWidth/cacheHeight, Flutter decodes and holds every
    // thumbnail at that full size, which is a lot of memory for a grid of tiles this small.
    final tileWidth = (MediaQuery.sizeOf(context).width - AppSpacing.pagePadding * 2 - 8 * 2) / 3;
    final cachePx = (tileWidth * MediaQuery.devicePixelRatioOf(context)).round();
    // Item 7: a PDF attachment lands in this same grid (addAllegato doesn't distinguish photos
    // from documents) but isn't decodable as an image — Image.file's errorBuilder would already
    // catch that, just as a generic "broken image" rather than naming what the tile actually is.
    final isImage = row.contentType.startsWith('image/');
    return Stack(
      fit: StackFit.expand,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: isImage
              ? Image.file(
                  File(row.localPath),
                  fit: BoxFit.cover,
                  cacheWidth: cachePx,
                  cacheHeight: cachePx,
                  errorBuilder: (ctx, e, _) => Container(
                    color: context.colors.bg3,
                    child: Icon(LucideIcons.imageOff, color: context.colors.inkMuted),
                  ),
                )
              : Container(
                  color: context.colors.bg3,
                  padding: const EdgeInsets.all(AppSpacing.xs),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(LucideIcons.fileText, color: context.colors.inkMuted),
                      const SizedBox(height: 2),
                      Text(
                        row.fileName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 9, color: context.colors.inkMuted),
                      ),
                    ],
                  ),
                ),
        ),
        Positioned(
          top: 4,
          right: 4,
          // Destructive, and it used to be a ~22dp circle sitting between other photo
          // thumbnails — the easiest mis-tap in the app, and the one that costs a photo the
          // technician cannot retake once they have left the site.
          child: Semantics(
            button: true,
            label: 'Rimuovi foto',
            child: AppTappable(
              onTap: onRemove,
              borderRadius: BorderRadius.circular(22),
              child: SizedBox(
                width: 44,
                height: 44,
                child: Center(
                  child: Container(
                    decoration: BoxDecoration(color: context.colors.red, shape: BoxShape.circle),
                    padding: const EdgeInsets.all(AppSpacing.xs),
                    child: const Icon(LucideIcons.x, color: Colors.white, size: 14),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

// ══════════════════════════════════════════════════════════════════════════════
// Controlli checklist — the real thing, not a "type an ID" dialog.
//
// A ticket's checklist is resolved server-side from the maintenance-template
// version it materialised at creation (ADR-0012 §B.3): a fixed list of items,
// each with its own label and input type. A field technician was never meant
// to type a control ID — that requirement only existed because nothing wired
// the real checklist through. This reads it via GET
// /api/tickets/{ticketId}/controls through `cachedTicketControlsProvider`
// (ticket_controls_cache_repository.dart) — the same fetch, plus a local cache so the
// checklist is still viewable/answerable if connectivity drops mid-draft — and renders
// one input per item, driven by ControlType. Answers are still collected into
// ControlloRow / upserted the same way as before — only how the checklist itself is
// fetched changed, not the submit payload shape.
// ══════════════════════════════════════════════════════════════════════════════

/// Controlli's own compartment tile — the checklist for this intervention, resolved
/// server-side from the ticket's maintenance-template version (ADR-0012), not a free-text
/// "type an ID" box. Split out from [StepMaterialiFold] (see that class's own doc comment on
/// this sheet's build method for why): a server-driven checklist with its own loading/error/
/// empty states doesn't belong bundled into the materials-and-photos tile.
class StepControlli extends ConsumerWidget {
  const StepControlli({super.key, required this.reportId, required this.ticketId});

  final String reportId;
  final String? ticketId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ticket = ticketId;
    final hasAssets =
        ticket != null &&
        ticket.isNotEmpty &&
        (ref.watch(ticketChecklistProvider(ticket)).value?.hasAssetChecklists ?? false);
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
          if (hasAssets) AssetChecklistEntryCard(reportId: reportId, ticketId: ticket),
          _ControlliChecklist(
            reportId: reportId,
            ticketId: ticketId,
            hasAssetChecklists: hasAssets,
          ),
        ],
      ),
    );
  }
}

/// Whether every control this ticket's maintenance template requires already has a recorded
/// answer — vacuously true when the ticket has none (nothing to do), or when this report isn't
/// linked to a ticket at all. Read by the compartment grid's completion dot; see [StepControlli].
bool controlliCompletionFor({
  required List<String> requiredControlIds,
  required List<ControlloRow> recordedRows,
}) {
  if (requiredControlIds.isEmpty) return true;
  final answered = recordedRows.map((r) => r.controlId).toSet();
  return requiredControlIds.every(answered.contains);
}

class _ControlliChecklist extends ConsumerWidget {
  const _ControlliChecklist({
    required this.reportId,
    required this.ticketId,
    required this.hasAssetChecklists,
  });

  final String reportId;
  final String? ticketId;
  final bool hasAssetChecklists;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ticket = ticketId;
    if (ticket == null || ticket.isEmpty) {
      return Padding(
        padding: EdgeInsets.symmetric(vertical: AppSpacing.sm),
        child: Text(
          'I controlli sono legati al ticket: questo rapporto di intervento non è '
          'collegato a nessun ticket, quindi non è previsto alcun controllo.',
          style: TextStyle(color: context.colors.inkMuted, fontSize: 13),
        ),
      );
    }

    final controlsAsync = ref.watch(cachedTicketControlsProvider(ticket));

    return controlsAsync.when(
      loading: () => const Padding(
        padding: EdgeInsets.symmetric(vertical: AppSpacing.base),
        child: Center(child: CircularProgressIndicator()),
      ),
      error: (e, _) => Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
        child: Text(
          e is TicketDetailOfflineException
              ? 'Controlli non disponibili offline: riprova quando torni online.'
              : 'Impossibile caricare i controlli. Riprova più tardi.',
          style: TextStyle(color: context.colors.inkMuted, fontSize: 13),
        ),
      ),
      data: (groups) {
        final flat = flattenTicketControls(groups);
        if (flat.isEmpty) {
          if (hasAssetChecklists) return const SizedBox.shrink();
          return Padding(
            padding: EdgeInsets.symmetric(vertical: AppSpacing.sm),
            child: Text(
              'Nessun controllo previsto per questo intervento.',
              style: TextStyle(color: context.colors.inkMuted, fontSize: 13),
            ),
          );
        }
        // Open on arrival (collapseAbove: null): a fill-in form must not hide a required control.
        return ControlGroupAccordion(
          groups: groups,
          collapseAbove: null,
          controlBuilder: (f) =>
              _ControlloInputCard(key: ValueKey(f.control.id), reportId: reportId, flat: f),
        );
      },
    );
  }
}

/// One checklist item's input, driven by [TicketControlDto.type]. Pre-filled
/// from whatever this session has already recorded for it, falling back to
/// the ticket's last known answer (from a previous visit) as a starting
/// point — never auto-submitted until the technician actually interacts.
class _ControlloInputCard extends ConsumerStatefulWidget {
  const _ControlloInputCard({super.key, required this.reportId, required this.flat});

  final String reportId;
  final FlatTicketControl flat;

  @override
  ConsumerState<_ControlloInputCard> createState() => _ControlloInputCardState();
}

class _ControlloInputCardState extends ConsumerState<_ControlloInputCard> {
  late final TextEditingController _textCtrl;
  late final TextEditingController _numberCtrl;

  String get _rowId => 'ctrl-${widget.reportId}-${widget.flat.control.id}';

  ControlloRow? _findExisting(List<ControlloRow> rows) {
    for (final row in rows) {
      if (row.controlId == widget.flat.control.id) return row;
    }
    return null;
  }

  @override
  void initState() {
    super.initState();
    final state = ref.read(reportEditorProvider(widget.reportId));
    final existing = _findExisting(state.controlloRows);
    _textCtrl = TextEditingController(
      text: existing?.stringValue ?? widget.flat.control.stringValue ?? '',
    );
    final numberValue = existing?.numberValue ?? widget.flat.control.numberValue;
    _numberCtrl = TextEditingController(text: numberValue != null ? '$numberValue' : '');
  }

  @override
  void dispose() {
    _textCtrl.dispose();
    _numberCtrl.dispose();
    super.dispose();
  }

  void _save({String? stringValue, bool? boolValue, DateTime? dateValue, double? numberValue}) {
    final notifier = ref.read(reportEditorProvider(widget.reportId).notifier);
    notifier.upsertControllo(
      ControlloRow(
        id: _rowId,
        reportId: widget.reportId,
        controlId: widget.flat.control.id,
        stringValue: stringValue,
        boolValue: boolValue,
        dateValue: dateValue,
        numberValue: numberValue,
        // Same as the asset-checklist path: the answer keeps its own name and asset so the sent
        // report renders without the ticket checklist.
        controlLabel: widget.flat.control.label,
        assetId: widget.flat.control.prodottoAssistenzaId,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.flat.control;
    final rows = ref.watch(reportEditorProvider(widget.reportId).select((s) => s.controlloRows));
    final existing = _findExisting(rows);

    return AppCard(
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.base, vertical: AppSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (widget.flat.groupPath.isNotEmpty)
            Text(
              widget.flat.groupPath,
              style: TextStyle(color: context.colors.inkMuted, fontSize: 11),
            ),
          const SizedBox(height: 2),
          // A checkbox draws its own label beside the box (`AppCheckbox`); printing it here too
          // would show the control's name twice and leave the box under a caption.
          if (c.type != ControlType.checkbox)
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Text(
                    c.label,
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 14,
                      color: context.colors.ink,
                    ),
                  ),
                ),
                if (c.isRequired)
                  Padding(
                    padding: EdgeInsets.only(left: AppSpacing.xs),
                    child: Text(
                      '*',
                      style: TextStyle(color: context.colors.red, fontWeight: FontWeight.bold),
                    ),
                  ),
              ],
            ),
          if (c.description != null && c.description!.isNotEmpty)
            Padding(
              padding: EdgeInsets.only(
                top: c.type == ControlType.checkbox ? 0 : 2,
                bottom: AppSpacing.xs,
              ),
              child: Text(
                c.description!,
                style: TextStyle(color: context.colors.inkMuted, fontSize: 12),
              ),
            ),
          if (c.type != ControlType.checkbox) const SizedBox(height: 8),
          _buildInput(c, existing),
        ],
      ),
    );
  }

  Widget _buildInput(TicketControlDto c, ControlloRow? existing) {
    switch (c.type) {
      // Ticked, not "Sì". These two control types were collapsed here the same way they were in
      // the per-asset checklist: a checkbox is an assertion, a true/false is a choice. The web
      // editor splits them too.
      case ControlType.checkbox:
        return Align(
          alignment: Alignment.centerLeft,
          child: AppCheckbox(
            value: existing?.boolValue ?? c.boolValue ?? false,
            label: c.label,
            isRequired: c.isRequired,
            onChanged: (v) => _save(boolValue: v),
          ),
        );
      case ControlType.trueFalse:
        final value = existing?.boolValue ?? c.boolValue ?? false;
        return Row(
          children: [
            Text('No', style: TextStyle(color: context.colors.inkMuted, fontSize: 12)),
            const SizedBox(width: 8),
            AppToggle(
              value: value,
              onChanged: (v) => _save(boolValue: v),
            ),
            const SizedBox(width: 8),
            Text('Sì', style: TextStyle(color: context.colors.inkMuted, fontSize: 12)),
          ],
        );
      case ControlType.number:
        return AppTextField(
          label: 'Valore',
          controller: _numberCtrl,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          onChanged: (v) => _save(numberValue: v.trim().isEmpty ? null : double.tryParse(v.trim())),
        );
      case ControlType.dateTime:
        final value = existing?.dateValue ?? c.dateValue;
        return AdminDateField(
          label: 'Valore',
          value: value != null ? DateFormat('dd/MM/yyyy', 'it').format(value) : 'Seleziona data',
          onTap: () async {
            final picked = await showDatePicker(
              context: context,
              initialDate: value ?? DateTime.now(),
              firstDate: DateTime.now().subtract(const Duration(days: 365 * 3)),
              lastDate: DateTime.now().add(const Duration(days: 365 * 3)),
            );
            if (picked != null) _save(dateValue: picked);
          },
        );
      case ControlType.options:
        final options = c.choiceOptions;
        if (options.isEmpty) {
          // No choice list published for this item — degrade to free text
          // rather than a dropdown with nothing to pick.
          return _freeTextField();
        }
        final currentValue = existing?.stringValue ?? c.stringValue;
        return AppFieldShell(
          label: 'Valore',
          child: DropdownButtonFormField<String>(
            initialValue: options.contains(currentValue) ? currentValue : null,
            isExpanded: true,
            items: options.map((o) => DropdownMenuItem(value: o, child: Text(o))).toList(),
            onChanged: (v) {
              if (v != null) _save(stringValue: v);
            },
          ),
        );
      case ControlType.text:
      case ControlType.unknown:
        return _freeTextField();
    }
  }

  Widget _freeTextField() {
    return AppTextField(
      label: 'Valore',
      controller: _textCtrl,
      onChanged: (v) => _save(stringValue: v.trim().isEmpty ? null : v.trim()),
    );
  }
}
