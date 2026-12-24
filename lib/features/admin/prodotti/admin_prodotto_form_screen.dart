// dart format width=100
import 'dart:async';

import 'package:flutter/material.dart';

import '../../../core/utils/decimal_input.dart';
import '../../../core/theme/app_rack.dart';
import '../../../core/widgets/widgets.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../../core/utils/offline_guard.dart';
import '../../../data/sync/sync_service.dart';
import '../../../presentation/providers/schedule_providers.dart';
import '../../clienti/clienti_providers.dart';
import '../admin_api_client.dart';
import '../admin_widgets.dart';
import 'admin_prodotto_list_screen.dart' show adminProdottiAssistenzaProvider;

import 'package:tasktap_mobile/core/theme/app_palette.dart';
import 'package:tasktap_mobile/core/theme/app_spacing.dart';

/// Admin prodotto assistenza form — create or edit.
///
/// Feature audit module #10, Gaps 1/2/7: the original scaffold only ever sent name/customerId/
/// locationId/description/serialNumber/warrantyExpiryDate/notes. This form now covers the full
/// field set web's `ProdottoEditSheet.tsx` exposes (commercial + lifecycle + externalId), sent
/// through the same single create/edit screen rather than web's split create-sheet/edit-sheet —
/// matching this app's own established one-screen-for-both convention (see
/// `admin_materiale_form_screen.dart`), not web's.
class AdminProdottoFormScreen extends ConsumerStatefulWidget {
  const AdminProdottoFormScreen({super.key, this.prodotto});

  final Map<String, dynamic>? prodotto;

  @override
  ConsumerState<AdminProdottoFormScreen> createState() => _AdminProdottoFormScreenState();
}

class _AdminProdottoFormScreenState extends ConsumerState<AdminProdottoFormScreen> {
  final _formKey = GlobalKey<FormState>();
  final _nameCtrl = TextEditingController();
  final _codiceCtrl = TextEditingController();
  final _descriptionCtrl = TextEditingController();
  final _serialNumberCtrl = TextEditingController();
  final _notesCtrl = TextEditingController();
  final _marcaCtrl = TextEditingController();
  final _tipoCtrl = TextEditingController();
  final _categoriaCtrl = TextEditingController();
  final _umCtrl = TextEditingController();
  final _prezzoAcquistoCtrl = TextEditingController();
  final _prezzoVenditaCtrl = TextEditingController();
  final _externalIdCtrl = TextEditingController();

  String? _selectedCustomerId;
  String? _selectedLocationId;

  // ── Modello — pick an existing value or type a new one (Group 2: not validated against the
  // list). AppLookupField owns its own TextEditingController; this is just the current string,
  // kept in sync via its onSelected/onFreeText callbacks. Modello has no real "id" distinct
  // from its text — LookupItem(id: v, name: v) below.
  String _modello = '';
  List<LookupItem> _modelliItems = [];
  DateTime? _warrantyExpiryDate;
  DateTime? _dataInstallazione;
  DateTime? _ultimaManutenzione;
  DateTime? _prossimaManutenzione;
  bool _isActive = true;
  bool _isSaving = false;

  bool get _isEditing => widget.prodotto != null;

  @override
  void initState() {
    super.initState();
    if (_isEditing) _loadProdotto();
    _loadModelliLookup();
  }

  /// Distinct Modello values already in use across the tenant — suggestions for the Modello
  /// `AppLookupField` below. Best-effort like [_loadContratti]: offline just leaves the field
  /// without suggestions this session, free text still works.
  Future<void> _loadModelliLookup() async {
    try {
      final lookups = await ref.read(adminApiClientProvider).fetchProdottoAssistenzaLookups();
      if (!mounted || lookups == null) return;
      setState(() {
        _modelliItems = ((lookups['modelli'] as List<dynamic>? ?? const []))
            .map((v) => LookupItem(id: v as String, name: v))
            .toList();
      });
    } catch (_) {
      // Offline or transient failure — the field just behaves as plain free text this session.
    }
  }

  void _loadProdotto() {
    final p = widget.prodotto!;
    _nameCtrl.text = p['name'] as String? ?? '';
    _codiceCtrl.text = p['codice'] as String? ?? '';
    _descriptionCtrl.text = p['description'] as String? ?? '';
    _serialNumberCtrl.text = p['serialNumber'] as String? ?? '';
    _notesCtrl.text = p['notes'] as String? ?? '';
    _marcaCtrl.text = p['marchio'] as String? ?? '';
    _modello = p['modello'] as String? ?? '';
    _tipoCtrl.text = p['tipo'] as String? ?? '';
    _categoriaCtrl.text = p['categoria'] as String? ?? '';
    _umCtrl.text = p['um'] as String? ?? '';
    final purchasePrice = p['prezzoAcquisto'];
    if (purchasePrice is num) _prezzoAcquistoCtrl.text = purchasePrice.toStringAsFixed(2);
    final salePrice = p['prezzoVendita'];
    if (salePrice is num) _prezzoVenditaCtrl.text = salePrice.toStringAsFixed(2);
    _externalIdCtrl.text = p['externalId'] as String? ?? '';
    _selectedCustomerId = p['customerId'] as String?;
    _selectedLocationId = p['locationId'] as String?;
    _isActive = p['isActive'] as bool? ?? true;
    if (p['warrantyExpiryDate'] != null) {
      _warrantyExpiryDate = DateTime.tryParse(p['warrantyExpiryDate'] as String);
    }
    if (p['dataInstallazione'] != null) {
      _dataInstallazione = DateTime.tryParse(p['dataInstallazione'] as String);
    }
    if (p['ultimaManutenzione'] != null) {
      _ultimaManutenzione = DateTime.tryParse(p['ultimaManutenzione'] as String);
    }
    if (p['prossimaManutenzione'] != null) {
      _prossimaManutenzione = DateTime.tryParse(p['prossimaManutenzione'] as String);
    }
  }

  void _onCustomerChanged(String? customerId) {
    setState(() {
      _selectedCustomerId = customerId;
      // A sede belongs to exactly one customer: a switch must not leave the previous customer's
      // location selected. Left in place it files the prodotto against another customer's sede and
      // silently keeps a sede the scoped picker below no longer offers. The server does NOT catch
      // it: referential integrity is tenant-scoped only (`ReferentialIntegrityService`), so a
      // same-tenant customer/location mismatch is written, not rejected. Same reasoning as the
      // contract form's own `_onCustomerChanged`.
      _selectedLocationId = null;
    });
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _codiceCtrl.dispose();
    _descriptionCtrl.dispose();
    _serialNumberCtrl.dispose();
    _notesCtrl.dispose();
    _marcaCtrl.dispose();
    _tipoCtrl.dispose();
    _categoriaCtrl.dispose();
    _umCtrl.dispose();
    _prezzoAcquistoCtrl.dispose();
    _prezzoVenditaCtrl.dispose();
    _externalIdCtrl.dispose();
    super.dispose();
  }

  Future<void> _pickDate(DateTime? current, ValueChanged<DateTime> onPicked) async {
    final picked = await showDatePicker(
      context: context,
      initialDate: current ?? DateTime.now(),
      firstDate: DateTime(2000),
      lastDate: DateTime.now().add(const Duration(days: 365 * 10)),
    );
    if (picked != null) onPicked(picked);
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    if (_selectedCustomerId == null) {
      showAppToast(context, message: 'Seleziona un cliente', tone: ToastTone.warning);
      return;
    }
    if (_selectedLocationId == null) {
      showAppToast(context, message: 'Seleziona una sede', tone: ToastTone.warning);
      return;
    }
    if (!ensureOnlineOrWarn(context, ref)) return;

    // Checked here too: the Form's validators only reach fields the list still has mounted.
    if ([_prezzoAcquistoCtrl.text, _prezzoVenditaCtrl.text].any(isInvalidDecimal)) {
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
      final purchasePrice = parseDecimal(_prezzoAcquistoCtrl.text);
      final salePrice = parseDecimal(_prezzoVenditaCtrl.text);

      if (_isEditing) {
        await api.updateProdottoAssistenza(
          widget.prodotto!['id'] as String,
          name: _nameCtrl.text.trim(),
          customerId: _selectedCustomerId,
          locationId: _selectedLocationId,
          description: _descriptionCtrl.text.trim().isEmpty ? null : _descriptionCtrl.text.trim(),
          serialNumber: _serialNumberCtrl.text.trim().isEmpty
              ? null
              : _serialNumberCtrl.text.trim(),
          warrantyExpiryDate: _warrantyExpiryDate,
          notes: _notesCtrl.text.trim().isEmpty ? null : _notesCtrl.text.trim(),
          isActive: _isActive,
          code: _codiceCtrl.text.trim().isEmpty ? null : _codiceCtrl.text.trim(),
          category: _categoriaCtrl.text.trim().isEmpty ? null : _categoriaCtrl.text.trim(),
          unitOfMeasure: _umCtrl.text.trim().isEmpty ? null : _umCtrl.text.trim(),
          purchasePrice: purchasePrice,
          salePrice: salePrice,
          marca: _marcaCtrl.text.trim().isEmpty ? null : _marcaCtrl.text.trim(),
          modello: _modello.trim().isEmpty ? null : _modello.trim(),
          tipo: _tipoCtrl.text.trim().isEmpty ? null : _tipoCtrl.text.trim(),
          dataInstallazione: _dataInstallazione,
          ultimaManutenzione: _ultimaManutenzione,
          prossimaManutenzione: _prossimaManutenzione,
          externalId: _externalIdCtrl.text.trim().isEmpty ? null : _externalIdCtrl.text.trim(),
        );
      } else {
        await api.createProdottoAssistenza(
          name: _nameCtrl.text.trim(),
          customerId: _selectedCustomerId!,
          locationId: _selectedLocationId!,
          description: _descriptionCtrl.text.trim().isEmpty ? null : _descriptionCtrl.text.trim(),
          serialNumber: _serialNumberCtrl.text.trim().isEmpty
              ? null
              : _serialNumberCtrl.text.trim(),
          warrantyExpiryDate: _warrantyExpiryDate,
          notes: _notesCtrl.text.trim().isEmpty ? null : _notesCtrl.text.trim(),
          code: _codiceCtrl.text.trim().isEmpty ? null : _codiceCtrl.text.trim(),
          category: _categoriaCtrl.text.trim().isEmpty ? null : _categoriaCtrl.text.trim(),
          unitOfMeasure: _umCtrl.text.trim().isEmpty ? null : _umCtrl.text.trim(),
          purchasePrice: purchasePrice,
          salePrice: salePrice,
          marca: _marcaCtrl.text.trim().isEmpty ? null : _marcaCtrl.text.trim(),
          modello: _modello.trim().isEmpty ? null : _modello.trim(),
          tipo: _tipoCtrl.text.trim().isEmpty ? null : _tipoCtrl.text.trim(),
          dataInstallazione: _dataInstallazione,
          ultimaManutenzione: _ultimaManutenzione,
          prossimaManutenzione: _prossimaManutenzione,
          externalId: _externalIdCtrl.text.trim().isEmpty ? null : _externalIdCtrl.text.trim(),
        );
      }

      unawaited(ref.read(syncProvider.notifier).performSync());

      // Prodotti has no local Drift mirror to sync — performSync above does nothing for this
      // screen. Without this invalidation, the list kept showing pre-save data until a manual
      // pull-to-refresh, which could plausibly read as "the save failed" and invite a duplicate
      // resubmission.
      ref.invalidate(adminProdottiAssistenzaProvider);

      if (mounted) {
        showAppToast(
          context,
          message: _isEditing ? 'Asset aggiornato' : 'Asset creato',
          tone: ToastTone.success,
        );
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

  @override
  Widget build(BuildContext context) {
    final customersAsync = ref.watch(allCustomersProvider);
    final customers = customersAsync.value ?? [];
    // Sedi are scoped to the selected customer, never the whole tenant book — `allLocationsProvider`
    // (every active location in the tenant) listed other customers' sedi and, because branch names
    // repeat across a tenant ("Sede", "Magazzino", "Milano"), rendered the same label several times
    // over. Distinct rows sharing a name, not duplicates. Same fix and same relation the contract
    // form and the customer detail screen's Sedi section use.
    final locationsAsync = _selectedCustomerId == null
        ? null
        : ref.watch(locationsForCustomerProvider(_selectedCustomerId!));
    final locations = locationsAsync?.value ?? const [];
    // A chosen sede absent from the scoped list (customer just switched, or the location is
    // inactive/not yet synced) must not be handed to the dropdown as its value — Flutter asserts
    // when the value is not among `items`. [_onCustomerChanged] nulls it on a switch; this covers
    // the inactive/unsynced case.
    final selectedLocationId =
        _selectedLocationId != null && locations.any((l) => l.id == _selectedLocationId)
        ? _selectedLocationId
        : null;

    String dateLabel(DateTime? d) =>
        d != null ? DateFormat('dd/MM/yyyy').format(d) : 'Seleziona data';

    return Scaffold(
      backgroundColor: context.colors.bg2,
      appBar: ScreenHeaderBar(title: _isEditing ? 'Modifica asset' : 'Nuovo asset', showBack: true),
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
                  label: 'Nome *',
                  controller: _nameCtrl,
                  validator: (v) => v == null || v.trim().isEmpty ? 'Campo obbligatorio' : null,
                ),
                const SizedBox(height: 16),

                AppTextField(label: 'Codice', hint: 'Es. PROD-001', controller: _codiceCtrl),
                const SizedBox(height: 16),

                AppFieldShell(
                  label: 'Cliente *',
                  child: DropdownButtonFormField<String>(
                    initialValue: _selectedCustomerId,
                    items: customers
                        .map((c) => DropdownMenuItem(value: c.id, child: Text(c.companyName)))
                        .toList(),
                    onChanged: _onCustomerChanged,
                    validator: (v) => v == null ? 'Campo obbligatorio' : null,
                  ),
                ),
                const SizedBox(height: 16),

                AppFieldShell(
                  label: 'Sede *',
                  child: DropdownButtonFormField<String>(
                    // Rekeyed by customer so a customer switch rebuilds the field. `FormField` keeps
                    // its own value across rebuilds, so merely nulling [_selectedLocationId] in
                    // [_onCustomerChanged] would leave the previous customer's sede on screen — the
                    // widget has to be recreated for the cleared value to take. Same reasoning as
                    // the contract form's Sede field and `step_cliente_sede.dart`.
                    key: ValueKey('sede-$_selectedCustomerId'),
                    initialValue: selectedLocationId,
                    items: locations
                        .map((l) => DropdownMenuItem(value: l.id, child: Text(l.name)))
                        .toList(),
                    onChanged: (v) => setState(() => _selectedLocationId = v),
                    validator: (v) => v == null ? 'Campo obbligatorio' : null,
                  ),
                ),
                const SizedBox(height: 16),

                Row(
                  children: [
                    Expanded(
                      child: AppTextField(label: 'Marca', controller: _marcaCtrl),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: AppLookupField(
                        label: 'Modello',
                        items: _modelliItems,
                        initialText: _modello,
                        onSelected: (id) => setState(() => _modello = id),
                        onFreeText: (v) => setState(() => _modello = v),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),

                Row(
                  children: [
                    Expanded(
                      child: AppTextField(label: 'Categoria', controller: _categoriaCtrl),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: AppTextField(
                        label: 'Unità di misura',
                        hint: 'pz, kg, mt…',
                        controller: _umCtrl,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),

                Row(
                  children: [
                    Expanded(
                      child: AppTextField(
                        label: 'Prezzo acquisto (€)',
                        controller: _prezzoAcquistoCtrl,
                        validator: optionalDecimalValidator,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      ),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: AppTextField(
                        label: 'Prezzo vendita (€)',
                        controller: _prezzoVenditaCtrl,
                        validator: optionalDecimalValidator,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),

                Row(
                  children: [
                    Expanded(
                      child: AppTextField(label: 'Tipo', controller: _tipoCtrl),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: AppTextField(label: 'Numero di serie', controller: _serialNumberCtrl),
                    ),
                  ],
                ),
                const SizedBox(height: 16),

                AppTextField(label: 'Descrizione', controller: _descriptionCtrl, maxLines: 3),
                const SizedBox(height: 16),

                AdminDateField(
                  label: 'Scadenza garanzia',
                  value: dateLabel(_warrantyExpiryDate),
                  onTap: () => _pickDate(
                    _warrantyExpiryDate,
                    (d) => setState(() => _warrantyExpiryDate = d),
                  ),
                ),
                const SizedBox(height: 16),

                AdminDateField(
                  label: 'Data installazione',
                  value: dateLabel(_dataInstallazione),
                  onTap: () =>
                      _pickDate(_dataInstallazione, (d) => setState(() => _dataInstallazione = d)),
                ),
                const SizedBox(height: 16),

                AdminDateField(
                  label: 'Ultima manutenzione',
                  value: dateLabel(_ultimaManutenzione),
                  onTap: () => _pickDate(
                    _ultimaManutenzione,
                    (d) => setState(() => _ultimaManutenzione = d),
                  ),
                ),
                const SizedBox(height: 16),

                AdminDateField(
                  label: 'Prossima manutenzione',
                  value: dateLabel(_prossimaManutenzione),
                  onTap: () => _pickDate(
                    _prossimaManutenzione,
                    (d) => setState(() => _prossimaManutenzione = d),
                  ),
                ),
                const SizedBox(height: 16),

                AppTextField(
                  label: 'ID gestionale',
                  hint: 'Identificativo del sistema legacy',
                  controller: _externalIdCtrl,
                ),
                const SizedBox(height: 16),

                AppTextField(label: 'Note', controller: _notesCtrl, maxLines: 3),
                const SizedBox(height: 16),

                // ── Stato — edit mode only, mirrors admin_customer_form_screen.dart's own Gap 11
                // convention: `createProdottoAssistenza` has no isActive param, every new prodotto
                // starts active server-side, so there is nothing to toggle at creation.
                if (_isEditing) ...[
                  AppCard(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.base,
                      vertical: AppSpacing.xs,
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            'Attivo',
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              color: context.colors.ink,
                            ),
                          ),
                        ),
                        AppToggle(
                          value: _isActive,
                          onChanged: (v) => setState(() => _isActive = v),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                ],

                const SizedBox(height: 16),

                AppButton(
                  label: _isEditing ? 'Salva modifiche' : 'Crea asset',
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
