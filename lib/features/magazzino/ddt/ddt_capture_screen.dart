// dart format width=100
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:tasktap_mobile/core/icons/app_lucide_icons.dart';

import '../../../core/files/capture_store.dart';
import '../../../core/router/app_router.dart';
import '../../../core/theme/app_palette.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/widgets/widgets.dart';
import '../../../data/entitlements/entitlement_providers.dart';
import '../../../data/magazzino/ddt_api_client.dart';
import '../../../data/magazzino/ddt_file_sniff.dart';
import '../../../data/magazzino/ddt_pending_repository.dart';
import '../../../data/magazzino/ddt_upload_queue_watcher.dart'
    show ddtUploadQueueProvider;
import '../../../data/magazzino/magazzino_api_client.dart';
import '../../../data/sync/connectivity_provider.dart';
import '../../../l10n/app_localizations.dart';
import '../magazzino_providers.dart' show magazziniProvider;
import 'ddt_capture_picker.dart';
import 'ddt_crop_screen.dart';
import 'ddt_ordine_picker.dart';
import 'ddt_providers.dart';

/// Capture/upload screen for a supplier delivery note (DDT d'ingresso, EPIC 25 D-2):
/// multi-page camera/gallery/PDF capture, optional per-page crop to the document area, header
/// fields, and the durable offline upload queue (`POST /api/ddt-ingressi`).
class DdtCaptureScreen extends ConsumerStatefulWidget {
  const DdtCaptureScreen({super.key});

  @override
  ConsumerState<DdtCaptureScreen> createState() => _DdtCaptureScreenState();
}

class _DdtCaptureScreenState extends ConsumerState<DdtCaptureScreen> {
  final _numeroCtrl = TextEditingController();
  /// What the technician picked by hand; the selected order's values only fill in around it.
  String? _magazzinoId;
  String? _fornitoreId;
  DdtOrdineApertoDto? _ordine;
  DateTime? _dataDocumento;
  final List<CapturedFile> _pages = [];
  bool _picking = false;
  bool _submitting = false;
  late final Future<CaptureStore> _storeFuture;

  static final _dateFormat = DateFormat('dd/MM/yyyy');

  @override
  void initState() {
    super.initState();
    _storeFuture = ref.read(captureStoreProvider.future);
  }

  @override
  void dispose() {
    // Backing out of the form must not leak the durable captures it picked. While a submit is in
    // flight the queue may already own these files, so leave them to the queue row instead.
    if (!_submitting) {
      final pages = List<CapturedFile>.of(_pages);
      _pages.clear();
      if (pages.isNotEmpty) unawaited(_discardAll(pages));
    }
    _numeroCtrl.dispose();
    super.dispose();
  }

  Future<void> _safeDiscard(CaptureStore store, CapturedFile file) async {
    try {
      await store.discard(file);
    } catch (_) {
      // Best effort: an orphan capture is harmless; failing the flow over it is not.
    }
  }

  Future<void> _discardAll(Iterable<CapturedFile> files) async {
    if (files.isEmpty) return;
    try {
      final store = await _storeFuture;
      for (final file in files) {
        await _safeDiscard(store, file);
      }
    } catch (_) {
      // best effort
    }
  }

  /// Saves the picked source into the app store and corrects its name/type from the real bytes.
  ///
  /// `image_picker` re-encodes picked photos to JPEG when `imageQuality` is set (Android's
  /// ImageResizer keeps the old file name, so a PNG/WebP/HEIC name may hold JPEG bytes). The
  /// backend sniffs the content against the declared type and rejects a mismatch permanently, so
  /// the declared type/extension must follow the bytes actually saved.
  Future<CapturedFile> _saveAndNormalize(
    CaptureStore store,
    String sourcePath,
    String originalName, {
    required String fallbackContentType,
  }) async {
    final raw = await store.save(
      sourcePath,
      fileName: originalName,
      contentType: contentTypeForFileName(originalName, fallback: fallbackContentType),
    );
    try {
      final normalized = await sniffAndNormalizeDdtFile(
        path: raw.path,
        originalFileName: raw.fileName,
        fallbackContentType: raw.contentType,
        sizeBytes: raw.sizeBytes,
      );
      return CapturedFile(
        path: normalized.path,
        fileName: normalized.fileName,
        contentType: normalized.contentType,
        sizeBytes: normalized.sizeBytes,
      );
    } catch (_) {
      await _safeDiscard(store, raw);
      rethrow;
    }
  }

  void _toast(String message, ToastTone tone) {
    if (!mounted) return;
    showAppToast(context, message: message, tone: tone);
  }

  String _formatBytes(int bytes) {
    if (bytes >= 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    if (bytes >= 1024) return '${(bytes / 1024).round()} KB';
    return '$bytes B';
  }

  /// The technician's warehouse, else the selected order's destination when it is one of the
  /// selectable ones.
  String? _effectiveMagazzinoId(List<MagazzinoDto> magazzini) {
    if (_magazzinoId != null) return _magazzinoId;
    final destinazione = _ordine?.magazzinoDestinazioneId;
    return magazzini.any((m) => m.id == destinazione) ? destinazione : null;
  }

  int get _totalBytes => _pages.fold(0, (sum, p) => sum + p.sizeBytes);

  Future<void> _addCaptured(List<CapturedFile> saved, CaptureStore store) async {
    var added = 0;
    for (var i = 0; i < saved.length; i++) {
      final file = saved[i];
      Future<void> discardRemaining() async {
        for (var j = i; j < saved.length; j++) {
          await _safeDiscard(store, saved[j]);
        }
      }

      if (!kDdtAllowedContentTypes.contains(file.contentType)) {
        await _safeDiscard(store, file);
        _toast(
          'Formato non supportato: usa JPEG, PNG, WebP, HEIC o PDF.',
          ToastTone.error,
        );
        continue;
      }
      if (file.sizeBytes > kDdtMaxFileBytes) {
        await _safeDiscard(store, file);
        _toast('Pagina troppo grande: il limite è 10 MB ciascuna.', ToastTone.error);
        continue;
      }
      if (_pages.length >= kDdtMaxFiles) {
        await discardRemaining();
        _toast('Massimo $kDdtMaxFiles pagine per DDT.', ToastTone.error);
        break;
      }
      if (_totalBytes + file.sizeBytes > kDdtMaxTotalBytes) {
        await discardRemaining();
        _toast('Dimensione complessiva troppo grande: massimo 30 MB.', ToastTone.error);
        break;
      }
      if (!mounted) {
        await discardRemaining();
        return;
      }
      setState(() => _pages.add(file));
      added++;
    }
    if (added > 0 && mounted) {
      _toast(
        added == 1 ? 'Pagina aggiunta' : '$added pagine aggiunte',
        ToastTone.success,
      );
    }
  }

  Future<void> _pickImages(ImageSource source) async {
    if (_picking || _submitting) return;
    setState(() => _picking = true);
    final saved = <CapturedFile>[];
    var transferred = false;
    try {
      final picker = ref.read(ddtCapturePickerProvider);
      final picked = await picker.pickImages(source: source);
      if (picked.isEmpty) return;
      final store = await _storeFuture;
      for (final xfile in picked) {
        saved.add(
          await _saveAndNormalize(
            store,
            xfile.path,
            xfile.name,
            fallbackContentType: 'image/jpeg',
          ),
        );
      }
      if (!mounted) {
        await _discardAll(saved);
        return;
      }
      transferred = true;
      await _addCaptured(saved, store);
    } catch (_) {
      if (!transferred) await _discardAll(saved);
      _toast(
        'Foto non salvata. Riprova, e controlla lo spazio libero sul telefono.',
        ToastTone.error,
      );
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  Future<void> _pickDocuments() async {
    if (_picking || _submitting) return;
    setState(() => _picking = true);
    final saved = <CapturedFile>[];
    var transferred = false;
    try {
      final picker = ref.read(ddtCapturePickerProvider);
      final picked = await picker.pickDocuments();
      if (picked.isEmpty) return;
      final store = await _storeFuture;
      for (final file in picked) {
        final path = file.path;
        if (path == null) continue;
        saved.add(
          await _saveAndNormalize(
            store,
            path,
            file.name,
            fallbackContentType: 'application/octet-stream',
          ),
        );
      }
      if (!mounted) {
        await _discardAll(saved);
        return;
      }
      transferred = true;
      await _addCaptured(saved, store);
    } catch (_) {
      if (!transferred) await _discardAll(saved);
      _toast(
        'Documento non salvato. Riprova, e controlla lo spazio libero sul telefono.',
        ToastTone.error,
      );
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  Future<void> _cropPage(int index) async {
    if (index < 0 || index >= _pages.length) return;
    final page = _pages[index];
    if (!page.contentType.startsWith('image/')) return;
    final cropped = await Navigator.of(context).push<CapturedFile>(
      MaterialPageRoute(
        builder: (_) => DdtCropScreen(
          imagePath: page.path,
          fileName: page.fileName,
        ),
      ),
    );
    if (cropped == null) return;
    if (!mounted) {
      // Screen disposed while the crop was open: delete the newly saved crop.
      await _discardAll([cropped]);
      return;
    }
    if (cropped.sizeBytes > kDdtMaxFileBytes) {
      final store = await _storeFuture;
      await _safeDiscard(store, cropped);
      _toast('Pagina troppo grande: il limite è 10 MB ciascuna.', ToastTone.error);
      return;
    }
    final othersTotal = _pages.fold<int>(
      0,
      (sum, p) => identical(p, page) ? sum : sum + p.sizeBytes,
    );
    if (othersTotal + cropped.sizeBytes > kDdtMaxTotalBytes) {
      final store = await _storeFuture;
      await _safeDiscard(store, cropped);
      _toast('Dimensione complessiva troppo grande: massimo 30 MB.', ToastTone.error);
      return;
    }
    setState(() => _pages[index] = cropped);
    try {
      final store = await _storeFuture;
      await _safeDiscard(store, page);
    } catch (_) {
      // Best effort: the replaced page is no longer referenced by the draft.
    }
  }

  Future<void> _removePage(int index) async {
    if (index < 0 || index >= _pages.length) return;
    final removed = _pages[index];
    setState(() => _pages.removeAt(index));
    try {
      final store = await _storeFuture;
      await _safeDiscard(store, removed);
    } catch (_) {
      // Best effort.
    }
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _dataDocumento ?? now,
      firstDate: DateTime(2000),
      lastDate: DateTime(now.year + 2, 12, 31),
      helpText: 'Data documento',
    );
    if (picked != null && mounted) setState(() => _dataDocumento = picked);
  }

  Future<void> _submit() async {
    if (_submitting) return;
    if (_pages.isEmpty) {
      _toast('Aggiungi almeno una pagina del documento.', ToastTone.error);
      return;
    }
    final magazzinoId = _effectiveMagazzinoId(
      ref.read(magazziniProvider).value ?? const <MagazzinoDto>[],
    );
    if (magazzinoId == null || magazzinoId.isEmpty) {
      _toast('Seleziona il magazzino di destinazione.', ToastTone.error);
      return;
    }
    setState(() => _submitting = true);
    final isOnline = ref.read(isOnlineProvider);
    try {
      final numero = _numeroCtrl.text.trim();
      final outcome = await ref
          .read(ddtUploadQueueProvider)
          .enqueue(
            magazzinoId: magazzinoId,
            // Never a supplier alongside an order: the server reads one as a person's choice and
            // stops checking the supplier printed on the note. The order's name is display only.
            fornitoreId: _ordine == null ? _fornitoreId : null,
            ordineFornitoreId: _ordine?.id,
            numeroDocumento: numero.isEmpty ? null : numero,
            dataDocumento: _dataDocumento,
            files: [
              for (final page in _pages)
                DdtPendingFileInput(
                  localPath: page.path,
                  fileName: page.fileName,
                  contentType: page.contentType,
                  sizeBytes: page.sizeBytes,
                ),
            ],
            isOnline: isOnline,
          );
      // Every returned outcome means the outbox row now owns the capture files (including a
      // permanent failure, which stays on the device for retry/discard). Release them from the
      // draft so dispose does not delete files the queue still points at.
      _pages.clear();
      if (!mounted) return;
      if (outcome.ordineRimosso) {
        final errore = outcome.error ?? 'Caricamento del DDT non riuscito.';
        _toast(
          outcome.isFailed
              ? AppLocalizations.of(context)?.ddtOrdineChiusoErrore(errore) ??
                    "L'ordine scelto è stato chiuso ed è stato rimosso dal DDT. $errore"
              : AppLocalizations.of(context)?.ddtOrdineChiuso ??
                    "L'ordine scelto è stato chiuso: il DDT viene inviato senza ordine.",
          outcome.isFailed ? ToastTone.error : ToastTone.warning,
        );
      } else if (outcome.isSubmitted) {
        _toast('DDT caricato', ToastTone.success);
      } else if (outcome.isQueuedOffline) {
        _toast(
          isOnline
              ? 'DDT salvato: il caricamento riprenderà automaticamente.'
              : 'Sei offline: il DDT è salvato sul dispositivo e verrà caricato '
                    'automaticamente alla riconnessione.',
          ToastTone.warning,
        );
      } else {
        _toast(outcome.error ?? 'Caricamento del DDT non riuscito.', ToastTone.error);
      }
      _leaveAfterCapture();
    } catch (_) {
      // Thrown only before the row was inserted (post-insert failures are reconciled by the
      // queue): keep the drafted pages so the technician can retry.
      _toast(
        'DDT non salvato. Riprova, e controlla lo spazio libero sul telefono.',
        ToastTone.error,
      );
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  /// Leaving deletes the photographed pages, so it asks first. Not while submitting: the queue
  /// owns the files by then, and a slow upload must not hold the technician on the screen.
  Future<void> _onPop(bool didPop, Object? result) async {
    if (didPop) return;
    final leave = await confirmDeleteDialog(
      context,
      title: 'Vuoi uscire senza salvare?',
      message: 'Le pagine fotografate verranno eliminate.',
      confirmLabel: 'Esci',
    );
    if (leave && mounted) _leaveAfterCapture();
  }

  /// Navigates to the list only when the user can read it; a write-only role goes back where it
  /// came from (it never sees the server list).
  void _leaveAfterCapture() {
    final canRead =
        ref
            .read(cachedEntitlementProvider)
            .value
            ?.capabilities
            .contains('magazzino.ddt.read') ??
        false;
    if (Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
    } else if (canRead) {
      context.go(AppRoutes.altroMagazzinoDdt);
    } else {
      context.go(AppRoutes.altro);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final isOnline = ref.watch(isOnlineProvider);
    final magazziniAsync = ref.watch(magazziniProvider);
    final fornitoriAsync = ref.watch(ddtFornitoriProvider);
    final magazzini = magazziniAsync.value ?? const <MagazzinoDto>[];
    final fornitori = fornitoriAsync.value ?? const <DdtFornitoreDto>[];
    final magazzinoId = _effectiveMagazzinoId(magazzini);
    // Listened to from the start so the list is fetched and cached even if the picker is never
    // opened, ready for the next capture without network.
    ref.watch(ddtOrdiniApertiProvider);

    return PopScope(
      canPop: _pages.isEmpty || _submitting,
      onPopInvokedWithResult: _onPop,
      child: Scaffold(
      backgroundColor: colors.bg2,
      body: SafeArea(
        child: Column(
          children: [
            const ScreenHeader(
              title: 'Nuovo DDT',
              subtitle: 'Fotografa il documento di trasporto dal fornitore',
              showBack: true,
            ),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.only(
                  left: AppSpacing.pagePadding,
                  right: AppSpacing.pagePadding,
                  bottom: AppSpacing.xxxl,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (!isOnline)
                      Padding(
                        padding: const EdgeInsets.only(bottom: AppSpacing.md),
                        child: InlineAlert(
                          message:
                              'Sei offline: il DDT verrà salvato sul dispositivo e caricato '
                              'automaticamente quando torna la connessione.',
                          color: colors.amber,
                          icon: LucideIcons.cloudOff,
                        ),
                      ),
                    const SizedBox(height: AppSpacing.sm),
                    DdtOrdineField(
                      selected: _ordine,
                      enabled: !_submitting,
                      onChanged: (ordine) => setState(() => _ordine = ordine),
                    ),
                    const SizedBox(height: AppSpacing.md),
                    AppFieldShell(
                      label: 'Magazzino *',
                      child: magazziniAsync.isLoading
                          ? const Padding(
                              padding: EdgeInsets.symmetric(vertical: 12),
                              child: LinearProgressIndicator(),
                            )
                          : magazziniAsync.hasError && magazzini.isEmpty
                          ? Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Magazzini non disponibili. Riprova quando torni online.',
                                  style: TextStyle(fontSize: 12, color: colors.inkMuted),
                                ),
                                TextButton(
                                  onPressed: () => ref.invalidate(magazziniProvider),
                                  child: const Text('Riprova'),
                                ),
                              ],
                            )
                          : DropdownButtonFormField<String>(
                              key: const Key('ddtMagazzinoPicker'),
                              initialValue: magazzini.any((m) => m.id == magazzinoId)
                                  ? magazzinoId
                                  : null,
                              isExpanded: true,
                              hint: const Text('Seleziona magazzino'),
                              items: [
                                for (final m in magazzini)
                                  DropdownMenuItem(
                                    value: m.id,
                                    child: Text('${m.nome} (${m.tipo})'),
                                  ),
                              ],
                              onChanged: _submitting
                                  ? null
                                  : (v) => setState(() => _magazzinoId = v),
                            ),
                    ),
                    const SizedBox(height: AppSpacing.md),
                    AppFieldShell(
                      label: 'Fornitore (opzionale)',
                      child: _ordine != null
                          ? Padding(
                              key: const Key('ddtFornitoreDaOrdine'),
                              padding: const EdgeInsets.symmetric(vertical: 8),
                              child: Text(
                                _ordine!.fornitore,
                                style: TextStyle(fontSize: 13, color: colors.ink),
                              ),
                            )
                          : fornitoriAsync.isLoading
                          ? const Padding(
                              padding: EdgeInsets.symmetric(vertical: 12),
                              child: LinearProgressIndicator(),
                            )
                          : fornitori.isEmpty
                          ? Padding(
                              padding: const EdgeInsets.symmetric(vertical: 8),
                              child: Text(
                                'Nessun fornitore selezionabile (puoi caricare il DDT senza).',
                                style: TextStyle(fontSize: 12, color: colors.inkMuted),
                              ),
                            )
                          : DropdownButtonFormField<String?>(
                              key: const Key('ddtFornitorePicker'),
                              initialValue: fornitori.any((f) => f.id == _fornitoreId)
                                  ? _fornitoreId
                                  : null,
                              isExpanded: true,
                              hint: const Text('Nessuno'),
                              items: [
                                const DropdownMenuItem<String?>(
                                  value: null,
                                  child: Text('Nessuno'),
                                ),
                                for (final f in fornitori)
                                  DropdownMenuItem<String?>(
                                    value: f.id,
                                    child: Text(f.ragioneSociale),
                                  ),
                              ],
                              onChanged: _submitting
                                  ? null
                                  : (v) => setState(() => _fornitoreId = v),
                            ),
                    ),
                    const SizedBox(height: AppSpacing.md),
                    AppTextField(
                      label: 'Numero documento',
                      hint: 'Es. 123/2026',
                      controller: _numeroCtrl,
                      enabled: !_submitting,
                      maxLength: 60,
                      counterText: '',
                    ),
                    const SizedBox(height: AppSpacing.md),
                    AppFieldShell(
                      label: 'Data documento',
                      child: Row(
                        children: [
                          Expanded(
                            child: AppCard(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 12,
                              ),
                              onTap: _submitting ? null : _pickDate,
                              child: Row(
                                children: [
                                  Icon(LucideIcons.calendar, size: 16, color: colors.inkMuted),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      _dataDocumento == null
                                          ? 'Seleziona data (opzionale)'
                                          : _dateFormat.format(_dataDocumento!),
                                      style: TextStyle(
                                        fontSize: 13,
                                        color: _dataDocumento == null
                                            ? colors.inkMuted
                                            : colors.ink,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          if (_dataDocumento != null)
                            IconButton(
                              tooltip: 'Rimuovi data',
                              icon: const Icon(LucideIcons.x, size: 18),
                              onPressed: _submitting
                                  ? null
                                  : () => setState(() => _dataDocumento = null),
                            ),
                        ],
                      ),
                    ),
                    SectionTitle(
                      title: 'Pagine',
                      trailing: '${_pages.length}/$kDdtMaxFiles',
                    ),
                    Wrap(
                      spacing: AppSpacing.sm,
                      runSpacing: AppSpacing.sm,
                      children: [
                        AppButton.secondary(
                          label: 'Fotocamera',
                          icon: const Icon(LucideIcons.camera, size: 16),
                          size: AppButtonSize.sm,
                          fullWidth: false,
                          onPressed: _picking || _submitting || _pages.length >= kDdtMaxFiles
                              ? null
                              : () => _pickImages(ImageSource.camera),
                        ),
                        AppButton.secondary(
                          label: 'Galleria',
                          icon: const Icon(LucideIcons.image, size: 16),
                          size: AppButtonSize.sm,
                          fullWidth: false,
                          onPressed: _picking || _submitting || _pages.length >= kDdtMaxFiles
                              ? null
                              : () => _pickImages(ImageSource.gallery),
                        ),
                        AppButton.secondary(
                          label: 'PDF/File',
                          icon: const Icon(LucideIcons.fileText, size: 16),
                          size: AppButtonSize.sm,
                          fullWidth: false,
                          onPressed: _picking || _submitting || _pages.length >= kDdtMaxFiles
                              ? null
                              : _pickDocuments,
                        ),
                      ],
                    ),
                    const SizedBox(height: AppSpacing.md),
                    if (_pages.isEmpty)
                      EmptyState(
                        icon: LucideIcons.fileText,
                        title: 'Nessuna pagina',
                        body:
                            'Fotografa il DDT pagina per pagina oppure importa foto o PDF. '
                            'Puoi aggiungere fino a $kDdtMaxFiles pagine.',
                      )
                    else
                      for (var i = 0; i < _pages.length; i++)
                        Padding(
                          padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                          child: _DdtPageCard(
                            key: ValueKey('ddt-page-${_pages[i].path}'),
                            page: _pages[i],
                            index: i,
                            sizeLabel: _formatBytes(_pages[i].sizeBytes),
                            enabled: !_submitting && !_picking,
                            onCrop: _pages[i].contentType.startsWith('image/')
                                ? () => _cropPage(i)
                                : null,
                            onRemove: () => _removePage(i),
                          ),
                        ),
                    const SizedBox(height: AppSpacing.lg),
                    AppButton(
                      label: _submitting ? 'Caricamento DDT…' : 'Carica DDT',
                      icon: const Icon(LucideIcons.cloud, size: 16),
                      fullWidth: true,
                      onPressed: _submitting ? null : _submit,
                    ),
                    const SizedBox(height: AppSpacing.sm),
                    Text(
                      'Se la rete cade, il caricamento riprende da solo, senza doppioni.',
                      style: TextStyle(fontSize: 11, color: colors.inkMuted),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
      ),
    );
  }
}

class _DdtPageCard extends StatelessWidget {
  const _DdtPageCard({
    super.key,
    required this.page,
    required this.index,
    required this.sizeLabel,
    required this.enabled,
    required this.onCrop,
    required this.onRemove,
  });

  final CapturedFile page;
  final int index;
  final String sizeLabel;
  final bool enabled;
  final VoidCallback? onCrop;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final isImage = page.contentType.startsWith('image/');
    return AppCard(
      padding: const EdgeInsets.all(10),
      child: Row(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: SizedBox(
              width: 54,
              height: 68,
              child: isImage
                  ? Image.file(
                      File(page.path),
                      fit: BoxFit.cover,
                      cacheWidth: 160,
                      errorBuilder: (_, _, _) => ColoredBox(
                        color: colors.bg3,
                        child: Icon(LucideIcons.imageOff, size: 20, color: colors.inkMuted),
                      ),
                    )
                  : ColoredBox(
                      color: colors.bg3,
                      child: Icon(LucideIcons.fileText, size: 22, color: colors.inkMuted),
                    ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'Pagina ${index + 1}',
                  style: TextStyle(
                    fontFamily: 'Archivo Narrow',
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: colors.ink,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  page.fileName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: colors.ink),
                ),
                const SizedBox(height: 2),
                Text(
                  '$sizeLabel · ${page.contentType.split('/').last.toUpperCase()}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 10.5, color: colors.inkMuted),
                ),
              ],
            ),
          ),
          if (onCrop != null)
            IconButton(
              key: ValueKey('ddt-crop-$index'),
              tooltip: 'Ritaglia',
              icon: const Icon(LucideIcons.fileEdit, size: 18),
              onPressed: enabled ? onCrop : null,
            ),
          IconButton(
            key: ValueKey('ddt-remove-$index'),
            tooltip: 'Rimuovi',
            icon: const Icon(LucideIcons.trash2, size: 18, color: Colors.redAccent),
            onPressed: enabled ? onRemove : null,
          ),
        ],
      ),
    );
  }
}
