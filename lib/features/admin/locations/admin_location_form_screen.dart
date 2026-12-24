// dart format width=100
import 'dart:async';

import 'package:flutter/material.dart';

import '../../../core/utils/decimal_input.dart';
import '../../../core/theme/app_rack.dart';
import '../../../core/widgets/widgets.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:tasktap_mobile/core/icons/app_lucide_icons.dart';

import '../../../core/location/geocoding_service.dart';
import '../../../core/utils/offline_guard.dart';
import '../../../data/sync/sync_service.dart';
import '../../../presentation/providers/schedule_providers.dart';
import '../admin_api_client.dart';

import 'package:tasktap_mobile/core/theme/app_palette.dart';
import 'package:tasktap_mobile/core/theme/app_spacing.dart';

/// Admin location form — create or edit.
class AdminLocationFormScreen extends ConsumerStatefulWidget {
  const AdminLocationFormScreen({super.key, this.locationId, this.initialCustomerId});

  final String? locationId;
  final String? initialCustomerId;

  @override
  ConsumerState<AdminLocationFormScreen> createState() => _AdminLocationFormScreenState();
}

class _AdminLocationFormScreenState extends ConsumerState<AdminLocationFormScreen> {
  final _formKey = GlobalKey<FormState>();
  final _nameCtrl = TextEditingController();
  final _addressCtrl = TextEditingController();
  final _cityCtrl = TextEditingController();
  final _postalCodeCtrl = TextEditingController();
  final _phoneCtrl = TextEditingController();
  final _notesCtrl = TextEditingController();
  final _latitudeCtrl = TextEditingController();
  final _longitudeCtrl = TextEditingController();
  String? _selectedCustomerId;
  bool _isSaving = false;
  bool _isGeocoding = false;

  bool get _isEditing => widget.locationId != null;

  @override
  void initState() {
    super.initState();
    _selectedCustomerId = widget.initialCustomerId;
    if (_isEditing) _loadLocation();
  }

  Future<void> _loadLocation() async {
    final db = ref.read(appDatabaseProvider);
    final loc = await (db.select(
      db.locations,
    )..where((l) => l.id.equals(widget.locationId!))).getSingleOrNull();
    if (loc != null && mounted) {
      setState(() {
        _nameCtrl.text = loc.name;
        _addressCtrl.text = loc.address ?? '';
        _cityCtrl.text = loc.city ?? '';
        _postalCodeCtrl.text = loc.postalCode ?? '';
        _phoneCtrl.text = loc.phone ?? '';
        _notesCtrl.text = loc.notes ?? '';
        _latitudeCtrl.text = loc.latitude?.toString() ?? '';
        _longitudeCtrl.text = loc.longitude?.toString() ?? '';
        _selectedCustomerId = loc.customerId;
      });
    }
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _addressCtrl.dispose();
    _cityCtrl.dispose();
    _postalCodeCtrl.dispose();
    _phoneCtrl.dispose();
    _notesCtrl.dispose();
    _latitudeCtrl.dispose();
    _longitudeCtrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    if (_selectedCustomerId == null) {
      showAppToast(context, message: 'Seleziona un cliente', tone: ToastTone.warning);
      return;
    }
    if (!ensureOnlineOrWarn(context, ref)) return;

    // Checked here too: the Form's validators only reach fields the list still has mounted.
    if ([_latitudeCtrl.text, _longitudeCtrl.text].any(isInvalidDecimal)) {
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
      final latitude = parseDecimal(_latitudeCtrl.text);
      final longitude = parseDecimal(_longitudeCtrl.text);

      if (_isEditing) {
        await api.updateLocation(
          widget.locationId!,
          customerId: _selectedCustomerId,
          name: _nameCtrl.text.trim(),
          address: _addressCtrl.text.trim().isEmpty ? null : _addressCtrl.text.trim(),
          city: _cityCtrl.text.trim().isEmpty ? null : _cityCtrl.text.trim(),
          postalCode: _postalCodeCtrl.text.trim().isEmpty ? null : _postalCodeCtrl.text.trim(),
          latitude: latitude,
          longitude: longitude,
          phone: _phoneCtrl.text.trim().isEmpty ? null : _phoneCtrl.text.trim(),
          notes: _notesCtrl.text.trim().isEmpty ? null : _notesCtrl.text.trim(),
        );
      } else {
        await api.createLocation(
          customerId: _selectedCustomerId!,
          name: _nameCtrl.text.trim(),
          address: _addressCtrl.text.trim().isEmpty ? null : _addressCtrl.text.trim(),
          city: _cityCtrl.text.trim().isEmpty ? null : _cityCtrl.text.trim(),
          postalCode: _postalCodeCtrl.text.trim().isEmpty ? null : _postalCodeCtrl.text.trim(),
          latitude: latitude,
          longitude: longitude,
          phone: _phoneCtrl.text.trim().isEmpty ? null : _phoneCtrl.text.trim(),
          notes: _notesCtrl.text.trim().isEmpty ? null : _notesCtrl.text.trim(),
        );
      }

      unawaited(ref.read(syncProvider.notifier).performSync());

      if (mounted) {
        showAppToast(
          context,
          message: _isEditing ? 'Sede aggiornata' : 'Sede creata',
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

  /// Types the Indirizzo/Città/CAP fields into a free-text address and looks it up via
  /// [GeocodingService], populating the lat/lng fields on a match. The manual fields stay
  /// editable afterwards — this only fills them in, it never locks them.
  ///
  /// [GeocodingService.geocode] never throws (see its own doc comment): a failed lookup and "no
  /// match" both come back as `null`, so both are handled the same way here — a warning toast,
  /// not a crash or a silent no-op.
  Future<void> _lookupCoordinates() async {
    final address = [
      _addressCtrl.text.trim(),
      _cityCtrl.text.trim(),
      _postalCodeCtrl.text.trim(),
    ].where((s) => s.isNotEmpty).join(', ');

    if (address.isEmpty) {
      showAppToast(
        context,
        message: 'Inserisci almeno un indirizzo per cercare le coordinate.',
        tone: ToastTone.warning,
      );
      return;
    }

    setState(() => _isGeocoding = true);
    try {
      final point = await ref.read(geocodingServiceProvider).geocode(address);
      if (!mounted) return;
      if (point == null) {
        showAppToast(
          context,
          message: 'Nessuna corrispondenza trovata per questo indirizzo.',
          tone: ToastTone.warning,
        );
        return;
      }
      setState(() {
        _latitudeCtrl.text = point.lat.toString();
        _longitudeCtrl.text = point.lng.toString();
      });
      showAppToast(context, message: 'Coordinate trovate', tone: ToastTone.success);
    } finally {
      if (mounted) setState(() => _isGeocoding = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final customersAsync = ref.watch(allCustomersProvider);
    final customers = customersAsync.value ?? [];

    return Scaffold(
      backgroundColor: context.colors.bg2,
      appBar: ScreenHeaderBar(title: _isEditing ? 'Modifica sede' : 'Nuova sede', showBack: true),
      body: Form(
        key: _formKey,
        child: ListView(
          padding: EdgeInsets.fromLTRB(
            AppSpacing.pagePadding,
            AppSpacing.pagePadding,
            AppSpacing.pagePadding,
            context.navClearance,
          ),
          children: [
            // ── Customer selector ─────────────────────────────────────────
            AppFieldShell(
              label: 'Cliente *',
              child: DropdownButtonFormField<String>(
                initialValue: _selectedCustomerId,
                items: customers
                    .map((c) => DropdownMenuItem(value: c.id, child: Text(c.companyName)))
                    .toList(),
                onChanged: (v) => setState(() => _selectedCustomerId = v),
                validator: (v) => v == null ? 'Campo obbligatorio' : null,
              ),
            ),
            const SizedBox(height: 16),

            AppTextField(
              label: 'Nome sede *',
              controller: _nameCtrl,
              validator: (v) => v == null || v.trim().isEmpty ? 'Campo obbligatorio' : null,
            ),
            const SizedBox(height: 16),

            AppTextField(label: 'Indirizzo', controller: _addressCtrl),
            const SizedBox(height: 16),

            AppTextField(label: 'Città', controller: _cityCtrl),
            const SizedBox(height: 16),

            AppTextField(label: 'CAP', controller: _postalCodeCtrl),
            const SizedBox(height: 16),

            AppTextField(label: 'Telefono', controller: _phoneCtrl),
            const SizedBox(height: 16),

            // "Cerca coordinate" — geocodes Indirizzo/Città/CAP (above) via Nominatim
            // (GeocodingService, already used read-only for CantiereMapCard's preview) and fills
            // the lat/lng fields below on a match. Not a map-picker widget — no interactive
            // pin-drop map exists anywhere in this app yet (web's Sedi tab uses an inline map, but
            // that is a net-new component this pass isn't building) — just a text-search-to-
            // coordinates shortcut. The lat/lng fields stay manually editable either way.
            Align(
              alignment: Alignment.centerLeft,
              child: AppButton.secondary(
                label: _isGeocoding ? 'Ricerca…' : 'Cerca coordinate da indirizzo',
                icon: const Icon(LucideIcons.search),
                size: AppButtonSize.sm,
                isLoading: _isGeocoding,
                onPressed: _isGeocoding ? null : _lookupCoordinates,
              ),
            ),
            const SizedBox(height: 16),

            // Plain numeric fields, still manually editable — a sede with no coordinates is
            // common and not an error. "Cerca coordinate" above fills these in but never hides or
            // locks them.
            Row(
              children: [
                Expanded(
                  child: AppTextField(
                    label: 'Latitudine',
                    controller: _latitudeCtrl,
                    validator: optionalDecimalValidator,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                      signed: true,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: AppTextField(
                    label: 'Longitudine',
                    controller: _longitudeCtrl,
                    validator: optionalDecimalValidator,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                      signed: true,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),

            AppTextField(label: 'Note', controller: _notesCtrl, maxLines: 3),
            const SizedBox(height: 32),

            AppButton(
              label: _isEditing ? 'Salva modifiche' : 'Crea sede',
              onPressed: _isSaving ? null : _save,
              isLoading: _isSaving,
            ),
          ],
        ),
      ),
    );
  }
}
