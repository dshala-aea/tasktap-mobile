// dart format width=100
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../../../core/utils/decimal_input.dart';
import '../../../core/theme/app_rack.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';
import 'package:tasktap_mobile/core/icons/app_lucide_icons.dart';

import '../../../core/constants/catalog_constants.dart';
import '../../../core/scanner/barcode_scan_sheet.dart';
import '../../../core/utils/offline_guard.dart';
import '../../../core/widgets/widgets.dart';
import '../../../data/sync/sync_freshness_provider.dart';
import '../../../data/sync/sync_service.dart';
import '../../materiali/unita_misura_providers.dart';
import '../admin_api_client.dart';

import 'package:tasktap_mobile/core/theme/app_palette.dart';
import 'package:tasktap_mobile/core/theme/app_spacing.dart';

/// Admin materiale form — create or edit.
class AdminMaterialeFormScreen extends ConsumerStatefulWidget {
  const AdminMaterialeFormScreen({super.key, this.materialeId});

  final String? materialeId;

  @override
  ConsumerState<AdminMaterialeFormScreen> createState() => _AdminMaterialeFormScreenState();
}

class _AdminMaterialeFormScreenState extends ConsumerState<AdminMaterialeFormScreen> {
  final _formKey = GlobalKey<FormState>();
  final _codeCtrl = TextEditingController();
  final _nameCtrl = TextEditingController();
  final _descriptionCtrl = TextEditingController();
  final _purchasePriceCtrl = TextEditingController();
  final _salePriceCtrl = TextEditingController();
  final _aliquotaIvaCtrl = TextEditingController();
  bool _isSaving = false;

  // ── Unità di misura — picked from the company's list, not free text. ─────────────
  String? _unitOfMeasure;

  // ── Marca/Categoria — pick an existing value or type a new one (Group 2: not validated
  // against the list). AppLookupField owns its own TextEditingController; state here is just
  // the current string, kept in sync via its onSelected/onFreeText callbacks. Marca/Categoria
  // have no real "id" distinct from their text — LookupItem(id: v, name: v) below.
  String _marca = '';
  String _category = '';
  List<LookupItem> _marcheItems = [];
  List<LookupItem> _categorieItems = [];
  // AppLookupField only reads initialText/selectedId once, in initState (see its own doc
  // comment) — bumped whenever an async prefill (Drift load) lands so a fresh instance picks
  // the loaded value up, same trick step_materiali_fold.dart uses for the same reason.
  var _lookupFieldGeneration = 0;

  /// True once an edit-mode load has completed and found nothing in the
  /// local cache. `db.materiali` IS populated by sync (`sync_service.dart`
  /// mirrors it, and `magazzino_screen.dart`'s Articoli tab reads the same
  /// table) — this used to claim otherwise, citing a doc gap that was fixed.
  /// This flag is still worth surfacing explicitly, just for a narrower
  /// reason: a materialeId can legitimately be missing from the mirror (not
  /// yet synced, or created directly on the server moments ago) and a save
  /// on a blank-prefilled form would overwrite the real record with empty
  /// values, so we refuse to silently render one.
  bool _prefillFailed = false;

  // ── Barcodes + image (Gap 5) ────────────────────────────────────────────────
  // Neither is mirrored in Drift (no local table for either), so in edit mode both are read live
  // from `GET /api/materiali/{id}` on open — best-effort: offline just leaves this section
  // unavailable for the session rather than blocking the base-field prefill above, which already
  // comes from Drift and works offline.
  //
  // In create mode there is no materialeId yet to hang either on, so barcodes are held here as a
  // local pending list (no server 'id', flagged by the 'local-' prefix on ours) and flushed to
  // `POST /api/materiali/{id}/barcodes` right after the create call returns its new id — see
  // [_save]. The image section stays edit-only: uploading needs a materialeId to attach to and,
  // unlike a barcode, there's no local-preview-then-upload pattern established elsewhere to reuse
  // for it here without inventing one — out of scope for this fix.
  List<Map<String, dynamic>> _barcodes = [];
  String? _imageContentUrl;
  late bool _detailLoaded = !_isEditing;
  bool _isUploadingImage = false;

  bool get _isEditing => widget.materialeId != null;

  @override
  void initState() {
    super.initState();
    _loadLookups();
    if (_isEditing) {
      _loadMateriale();
      _loadDetail();
    }
  }

  Future<void> _loadMateriale() async {
    final db = ref.read(appDatabaseProvider);
    final mat = await (db.select(
      db.materiali,
    )..where((m) => m.id.equals(widget.materialeId!))).getSingleOrNull();
    if (!mounted) return;
    if (mat != null) {
      setState(() {
        _codeCtrl.text = mat.code;
        _nameCtrl.text = mat.name;
        _descriptionCtrl.text = mat.description ?? '';
        _unitOfMeasure = mat.unitOfMeasure?.isNotEmpty ?? false ? mat.unitOfMeasure : null;
        _category = mat.category ?? '';
        _marca = mat.marca ?? '';
        _purchasePriceCtrl.text = mat.purchasePrice?.toStringAsFixed(2) ?? '';
        _salePriceCtrl.text = mat.salePrice?.toStringAsFixed(2) ?? '';
        _lookupFieldGeneration++;
      });
    } else {
      setState(() => _prefillFailed = true);
    }
  }

  /// Distinct Marca/Category values already in use across the tenant — suggestions for the
  /// Marca/Categoria `AppLookupField`s below. Best-effort like [_loadDetail]: offline just
  /// leaves the field without suggestions this session, free text still works.
  Future<void> _loadLookups() async {
    try {
      final api = ref.read(adminApiClientProvider);
      final lookups = await api.fetchMaterialiLookups();
      if (!mounted || lookups == null) return;
      setState(() {
        _marcheItems = ((lookups['marche'] as List<dynamic>? ?? const []))
            .map((v) => LookupItem(id: v as String, name: v))
            .toList();
        _categorieItems = ((lookups['categorie'] as List<dynamic>? ?? const []))
            .map((v) => LookupItem(id: v as String, name: v))
            .toList();
      });
    } catch (_) {
      // Offline or transient failure — the fields just behave as plain free text this session.
    }
  }

  Future<void> _loadDetail() async {
    try {
      final api = ref.read(adminApiClientProvider);
      final detail = await api.fetchMaterialeDetail(widget.materialeId!);
      if (!mounted || detail == null) return;
      final iva = detail['aliquotaIVA'];
      setState(() {
        if (iva is num) _aliquotaIvaCtrl.text = iva.toStringAsFixed(2);
        _barcodes = (detail['barcodes'] as List<dynamic>? ?? const []).cast<Map<String, dynamic>>();
        _imageContentUrl = detail['imageContentUrl'] as String?;
        _detailLoaded = true;
      });
    } catch (_) {
      // Offline or transient failure — barcode/image management just stays unavailable this
      // session. The rest of the form (Drift-backed) still works.
    }
  }

  @override
  void dispose() {
    _codeCtrl.dispose();
    _nameCtrl.dispose();
    _descriptionCtrl.dispose();
    _purchasePriceCtrl.dispose();
    _salePriceCtrl.dispose();
    _aliquotaIvaCtrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    if (!ensureOnlineOrWarn(context, ref)) return;

    // Checked here too: the Form's validators only reach fields the list still has mounted.
    if ([_purchasePriceCtrl.text, _salePriceCtrl.text, _aliquotaIvaCtrl.text].any(isInvalidDecimal)) {
      showAppToast(
        context,
        message: 'Controlla i numeri: scrivi per esempio 12,50',
        tone: ToastTone.error,
      );
      return;
    }

    setState(() => _isSaving = true);
    try {
      final api = ref.read(adminApiClientProvider);
      final purchasePrice = parseDecimal(_purchasePriceCtrl.text);
      final salePrice = parseDecimal(_salePriceCtrl.text);
      final aliquotaIva = parseDecimal(_aliquotaIvaCtrl.text);

      if (_isEditing) {
        await api.updateMateriale(
          widget.materialeId!,
          code: _codeCtrl.text.trim(),
          name: _nameCtrl.text.trim(),
          description: _descriptionCtrl.text.trim().isEmpty ? null : _descriptionCtrl.text.trim(),
          unitOfMeasure: _unitOfMeasure,
          category: _category.trim().isEmpty ? null : _category.trim(),
          marca: _marca.trim().isEmpty ? null : _marca.trim(),
          purchasePrice: purchasePrice,
          salePrice: salePrice,
          aliquotaIva: aliquotaIva,
        );
        unawaited(ref.read(syncProvider.notifier).performSync());
      } else {
        final newId = await api.createMateriale(
          code: _codeCtrl.text.trim(),
          name: _nameCtrl.text.trim(),
          description: _descriptionCtrl.text.trim().isEmpty ? null : _descriptionCtrl.text.trim(),
          unitOfMeasure: _unitOfMeasure,
          category: _category.trim().isEmpty ? null : _category.trim(),
          marca: _marca.trim().isEmpty ? null : _marca.trim(),
          purchasePrice: purchasePrice,
          salePrice: salePrice,
          aliquotaIva: aliquotaIva,
        );

        var barcodeFailures = 0;
        for (final b in _barcodes) {
          try {
            await api.addMaterialeBarcode(
              newId,
              barcode: b['barcode'] as String,
              barcodeType: b['barcodeType'] as String?,
              isPrimary: b['isPrimary'] as bool? ?? false,
            );
          } catch (_) {
            barcodeFailures++;
          }
        }

        unawaited(ref.read(syncProvider.notifier).performSync());

        if (mounted) {
          if (barcodeFailures > 0) {
            showAppToast(
              context,
              message: 'Materiale creato, ma $barcodeFailures barcode non salvati.',
              tone: ToastTone.error,
            );
          } else {
            showAppToast(context, message: 'Materiale creato', tone: ToastTone.success);
          }
          context.pop(true);
        }
        return;
      }

      if (mounted) {
        showAppToast(context, message: 'Materiale aggiornato', tone: ToastTone.success);
        context.pop(true);
      }
    } catch (e) {
      if (mounted) {
        showAppToast(context, message: 'Impossibile salvare. Riprova.', tone: ToastTone.error);
      }
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  // ── Barcodes ─────────────────────────────────────────────────────────────────

  void _showAddBarcodeDialog() {
    final barcodeCtrl = TextEditingController();
    // Closed vocabulary (catalog_constants.dart), not free text — null means "not set".
    String? barcodeType;
    var isPrimary = _barcodes.isEmpty;

    showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog.adaptive(
          title: const Text('Aggiungi barcode'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              AppFieldShell(
                label: 'Barcode',
                child: TextField(
                  key: const Key('add-barcode-dialog-barcode-field'),
                  controller: barcodeCtrl,
                  autofocus: true,
                  decoration: InputDecoration(
                    suffixIcon: IconButton(
                      icon: const Icon(LucideIcons.scanLine),
                      tooltip: 'Scansiona',
                      onPressed: () async {
                        final code = await openBarcodeScanSheet(ctx, title: 'Scansiona barcode');
                        if (code != null && code.isNotEmpty) barcodeCtrl.text = code;
                      },
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              AppFieldShell(
                label: 'Tipo',
                child: DropdownButtonFormField<String?>(
                  initialValue: barcodeType,
                  hint: const Text('EAN13, Code128…'),
                  items: [
                    const DropdownMenuItem<String?>(value: null, child: Text('Nessuno')),
                    for (final t in kBarcodeTypeOptions)
                      DropdownMenuItem<String?>(value: t, child: Text(t)),
                  ],
                  onChanged: (v) => setDialogState(() => barcodeType = v),
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  const Expanded(child: Text('Primario')),
                  AppToggle(
                    value: isPrimary,
                    onChanged: (v) => setDialogState(() => isPrimary = v),
                  ),
                ],
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Annulla')),
            AppButton(
              label: 'Aggiungi',
              size: AppButtonSize.sm,
              onPressed: () async {
                final barcode = barcodeCtrl.text.trim();
                if (barcode.isEmpty) return;
                final type = barcodeType;
                Navigator.pop(ctx);
                if (_isEditing) {
                  await _mutateBarcode(
                    () => ref
                        .read(adminApiClientProvider)
                        .addMaterialeBarcode(
                          widget.materialeId!,
                          barcode: barcode,
                          barcodeType: type,
                          isPrimary: isPrimary,
                        ),
                  );
                } else {
                  _addLocalBarcode({
                    'id': 'local-${DateTime.now().microsecondsSinceEpoch}',
                    'barcode': barcode,
                    'barcodeType': type,
                    'isPrimary': isPrimary,
                  });
                }
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _mutateBarcode(Future<void> Function() action) async {
    if (!ensureOnlineOrWarn(context, ref)) return;
    try {
      await action();
      await _loadDetail();
    } catch (e) {
      if (mounted) {
        showAppToast(
          context,
          message: 'Impossibile aggiornare i barcode. Riprova.',
          tone: ToastTone.error,
        );
      }
    }
  }

  // Not yet saved to the server — no materialeId exists until [_save] creates it. Held here and
  // flushed to POST /api/materiali/{id}/barcodes right after that call returns its new id.
  void _addLocalBarcode(Map<String, dynamic> barcode) {
    setState(() {
      if (barcode['isPrimary'] == true) {
        for (final b in _barcodes) {
          b['isPrimary'] = false;
        }
      }
      _barcodes = [..._barcodes, barcode];
    });
  }

  void _setLocalPrimary(String localId) {
    setState(() {
      for (final b in _barcodes) {
        b['isPrimary'] = b['id'] == localId;
      }
    });
  }

  void _deleteLocalBarcode(String localId) {
    setState(() {
      _barcodes = _barcodes.where((b) => b['id'] != localId).toList();
    });
  }

  // ── Image ────────────────────────────────────────────────────────────────────

  Future<void> _pickAndUploadImage(ImageSource source) async {
    if (!ensureOnlineOrWarn(context, ref)) return;
    final picker = ImagePicker();
    try {
      final xfile = await picker.pickImage(source: source, imageQuality: 85);
      if (xfile == null) return;
      final bytes = await File(xfile.path).readAsBytes();

      setState(() => _isUploadingImage = true);
      await ref
          .read(adminApiClientProvider)
          .uploadMaterialeImage(
            widget.materialeId!,
            bytes: bytes,
            fileName: xfile.name,
            contentType: 'image/jpeg',
          );
      unawaited(ref.read(syncProvider.notifier).performSync());
      await _loadDetail();
    } catch (e) {
      if (mounted) {
        showAppToast(context, message: 'Immagine non caricata. Riprova.', tone: ToastTone.error);
      }
    } finally {
      if (mounted) setState(() => _isUploadingImage = false);
    }
  }

  Future<void> _deleteImage() async {
    if (!ensureOnlineOrWarn(context, ref)) return;
    setState(() => _isUploadingImage = true);
    try {
      await ref.read(adminApiClientProvider).deleteMaterialeImage(widget.materialeId!);
      unawaited(ref.read(syncProvider.notifier).performSync());
      await _loadDetail();
    } catch (e) {
      if (mounted) {
        showAppToast(
          context,
          message: 'Impossibile rimuovere l\'immagine. Riprova.',
          tone: ToastTone.error,
        );
      }
    } finally {
      if (mounted) setState(() => _isUploadingImage = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final unita = ref.watch(unitaMisuraProvider).value ?? kUnitOfMeasureOptions;
    if (_isEditing && _prefillFailed) {
      return Scaffold(
        backgroundColor: context.colors.bg2,
        appBar: ScreenHeaderBar(title: 'Modifica materiale', showBack: true),
        // Missing on a synced device is a deletion, not a download still in flight.
        body: ref.watch(hasSyncedAtLeastOnceProvider).value == false
            ? const UnavailableState(
                icon: LucideIcons.cloudOff,
                titolo: 'Materiale non disponibile',
                motivo:
                    'Il catalogo materiali non è ancora sincronizzato sul '
                    'dispositivo, quindi non è possibile precompilare o '
                    'modificare questo materiale da qui.',
              )
            : const UnavailableState(
                icon: LucideIcons.package,
                titolo: 'Materiale non trovato',
                motivo:
                    'Questo materiale non è più nel catalogo: potrebbe essere stato eliminato. '
                    'Torna all\'elenco e aggiorna.',
              ),
      );
    }

    return Scaffold(
      backgroundColor: context.colors.bg2,
      appBar: ScreenHeaderBar(
        title: _isEditing ? 'Modifica materiale' : 'Nuovo materiale',
        showBack: true,
      ),
      body: Form(
        key: _formKey,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: ListView(
              padding: EdgeInsets.fromLTRB(
                AppSpacing.pagePadding,
                AppSpacing.pagePadding,
                AppSpacing.pagePadding,
                context.navClearance,
              ),
              children: [
                AppTextField(
                  label: 'Codice *',
                  controller: _codeCtrl,
                  validator: (v) => v == null || v.trim().isEmpty ? 'Campo obbligatorio' : null,
                ),
                const SizedBox(height: 16),

                AppTextField(
                  label: 'Nome *',
                  controller: _nameCtrl,
                  validator: (v) => v == null || v.trim().isEmpty ? 'Campo obbligatorio' : null,
                ),
                const SizedBox(height: 16),

                AppTextField(label: 'Descrizione', controller: _descriptionCtrl, maxLines: 3),
                const SizedBox(height: 16),

                Row(
                  children: [
                    Expanded(
                      child: AppFieldShell(
                        label: 'Unità di misura',
                        child: DropdownButtonFormField<String?>(
                          initialValue: _unitOfMeasure,
                          hint: const Text('pz, kg, mt…'),
                          items: [
                            const DropdownMenuItem<String?>(value: null, child: Text('Nessuna')),
                            for (final u in materialeSelectOptions(unita, _unitOfMeasure))
                              DropdownMenuItem<String?>(value: u, child: Text(u)),
                          ],
                          onChanged: (v) => setState(() => _unitOfMeasure = v),
                        ),
                      ),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: AppLookupField(
                        key: ValueKey('marca-$_lookupFieldGeneration'),
                        label: 'Marca',
                        items: _marcheItems,
                        initialText: _marca,
                        onSelected: (id) => setState(() => _marca = id),
                        onFreeText: (v) => setState(() => _marca = v),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),

                AppLookupField(
                  key: ValueKey('categoria-$_lookupFieldGeneration'),
                  label: 'Categoria',
                  items: _categorieItems,
                  initialText: _category,
                  onSelected: (id) => setState(() => _category = id),
                  onFreeText: (v) => setState(() => _category = v),
                ),
                const SizedBox(height: 16),

                Row(
                  children: [
                    Expanded(
                      child: AppTextField(
                        label: 'Prezzo acquisto (€)',
                        controller: _purchasePriceCtrl,
                        validator: optionalDecimalValidator,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      ),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: AppTextField(
                        label: 'Prezzo vendita (€)',
                        controller: _salePriceCtrl,
                        validator: optionalDecimalValidator,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),

                AppTextField(
                  label: 'Aliquota IVA (%)',
                  hint: 'Vuoto = aliquota di default del tenant',
                  controller: _aliquotaIvaCtrl,
                  validator: optionalDecimalValidator,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                ),

                if (_isEditing) ...[
                  const SizedBox(height: 24),
                  _ImageSection(
                    imageUrl: _imageContentUrl,
                    isBusy: _isUploadingImage,
                    onPickGallery: () => _pickAndUploadImage(ImageSource.gallery),
                    onPickCamera: () => _pickAndUploadImage(ImageSource.camera),
                    onDelete: _deleteImage,
                  ),
                ],
                const SizedBox(height: 24),
                _BarcodesSection(
                  barcodes: _barcodes,
                  loaded: _detailLoaded,
                  onAdd: _showAddBarcodeDialog,
                  onSetPrimary: _isEditing
                      ? (barcodeId) => _mutateBarcode(
                          () => ref
                              .read(adminApiClientProvider)
                              .setPrimaryMaterialeBarcode(widget.materialeId!, barcodeId),
                        )
                      : _setLocalPrimary,
                  onDelete: _isEditing
                      ? (barcodeId) => _mutateBarcode(
                          () => ref
                              .read(adminApiClientProvider)
                              .deleteMaterialeBarcode(widget.materialeId!, barcodeId),
                        )
                      : _deleteLocalBarcode,
                ),
                const SizedBox(height: 32),

                AppButton(
                  label: _isEditing ? 'Salva modifiche' : 'Crea materiale',
                  onPressed: _isSaving ? null : _save,
                  isLoading: _isSaving,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ── Image section ──────────────────────────────────────────────────────────────

class _ImageSection extends StatelessWidget {
  const _ImageSection({
    required this.imageUrl,
    required this.isBusy,
    required this.onPickGallery,
    required this.onPickCamera,
    required this.onDelete,
  });

  final String? imageUrl;
  final bool isBusy;
  final VoidCallback onPickGallery;
  final VoidCallback onPickCamera;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const StepLabel(title: 'Immagine'),
        const SizedBox(height: 8),
        if (imageUrl != null)
          ClipRRect(
            borderRadius: AppRack.freeShape,
            child: Image.network(
              imageUrl!,
              height: 160,
              width: double.infinity,
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => Container(
                height: 160,
                color: context.colors.bg3,
                child: Center(
                  child: Icon(LucideIcons.imageOff, size: 32, color: context.colors.inkMuted),
                ),
              ),
            ),
          ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: isBusy ? null : onPickGallery,
                icon: const Icon(LucideIcons.image),
                label: Text(imageUrl == null ? 'Galleria' : 'Sostituisci'),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: isBusy ? null : onPickCamera,
                icon: const Icon(LucideIcons.camera),
                label: const Text('Fotocamera'),
              ),
            ),
            if (imageUrl != null) ...[
              const SizedBox(width: 8),
              IconButton(
                onPressed: isBusy ? null : onDelete,
                tooltip: 'Rimuovi foto',
                icon: Icon(LucideIcons.trash2, color: context.colors.red),
              ),
            ],
          ],
        ),
        if (isBusy)
          const Padding(
            padding: EdgeInsets.only(top: AppSpacing.sm),
            child: LinearProgressIndicator(),
          ),
      ],
    );
  }
}

// ── Barcodes section ─────────────────────────────────────────────────────────

class _BarcodesSection extends StatelessWidget {
  const _BarcodesSection({
    required this.barcodes,
    required this.loaded,
    required this.onAdd,
    required this.onSetPrimary,
    required this.onDelete,
  });

  final List<Map<String, dynamic>> barcodes;
  final bool loaded;
  final ValueChanged<String> onSetPrimary;
  final ValueChanged<String> onDelete;
  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const StepLabel(title: 'Barcode'),
        const SizedBox(height: 8),
        if (!loaded)
          Text(
            'Barcode non disponibili offline.',
            style: TextStyle(color: context.colors.inkMuted, fontSize: 12),
          )
        else if (barcodes.isEmpty)
          Text('Nessun barcode.', style: TextStyle(color: context.colors.inkMuted, fontSize: 12))
        else
          AppCard(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.base),
            child: Column(
              children: [
                for (final b in barcodes)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(
                      LucideIcons.fingerprint,
                      color: (b['isPrimary'] as bool? ?? false)
                          ? context.colors.amber
                          : context.colors.inkMuted,
                    ),
                    title: Text(b['barcode'] as String? ?? ''),
                    subtitle: Text(
                      [
                        if ((b['barcodeType'] as String?)?.isNotEmpty ?? false)
                          b['barcodeType'] as String,
                        if (b['isPrimary'] as bool? ?? false) 'Primario',
                      ].join(' · '),
                    ),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (!(b['isPrimary'] as bool? ?? false))
                          IconButton(
                            tooltip: 'Imposta come primario',
                            icon: const Icon(LucideIcons.checkCircle2, size: 18),
                            onPressed: () => onSetPrimary(b['id'] as String),
                          ),
                        IconButton(
                          icon: Icon(LucideIcons.trash2, size: 18, color: context.colors.red),
                          tooltip: 'Rimuovi barcode',
                          onPressed: () => onDelete(b['id'] as String),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          onPressed: onAdd,
          icon: const Icon(LucideIcons.plusSquare),
          label: const Text('Aggiungi barcode'),
        ),
      ],
    );
  }
}
