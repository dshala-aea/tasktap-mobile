// dart format width=100
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:tasktap_mobile/core/icons/app_lucide_icons.dart';

import '../../../core/theme/app_palette.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/widgets/widgets.dart';
import '../../../data/magazzino/ddt_api_client.dart';
import '../../../data/sync/connectivity_provider.dart';
import '../../../l10n/app_localizations.dart';
import 'ddt_providers.dart';

String _nessunOrdine(BuildContext context) =>
    AppLocalizations.of(context)?.ddtOrdineNessuno ?? 'Nessun ordine';

/// The optional "incoming purchase order" field of the DDT capture screen.
class DdtOrdineField extends StatelessWidget {
  const DdtOrdineField({
    super.key,
    required this.selected,
    required this.enabled,
    required this.onChanged,
  });

  final DdtOrdineApertoDto? selected;
  final bool enabled;
  final ValueChanged<DdtOrdineApertoDto?> onChanged;

  Future<void> _open(BuildContext context) async {
    // Null = dismissed; a record holding null = "Nessun ordine".
    final choice = await showModalBottomSheet<({DdtOrdineApertoDto? ordine})>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => const _DdtOrdineSheet(),
    );
    if (choice != null) onChanged(choice.ordine);
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final ordine = selected;
    return AppFieldShell(
      label: AppLocalizations.of(context)?.ddtOrdineLabel ?? 'Ordine di acquisto (opzionale)',
      child: AppCard(
        key: const Key('ddtOrdinePicker'),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
        onTap: enabled ? () => _open(context) : null,
        child: Row(
          children: [
            Expanded(
              child: Text(
                ordine == null ? _nessunOrdine(context) : '${ordine.numero} · ${ordine.fornitore}',
                style: TextStyle(
                  fontSize: 13,
                  color: ordine == null ? colors.inkMuted : colors.ink,
                ),
              ),
            ),
            Icon(LucideIcons.chevronDown, size: 16, color: colors.inkMuted),
          ],
        ),
      ),
    );
  }
}

class _DdtOrdineSheet extends ConsumerStatefulWidget {
  const _DdtOrdineSheet();

  @override
  ConsumerState<_DdtOrdineSheet> createState() => _DdtOrdineSheetState();
}

class _DdtOrdineSheetState extends ConsumerState<_DdtOrdineSheet> {
  static final _dateFormat = DateFormat('dd/MM/yyyy');

  Timer? _debounce;
  String _query = '';

  /// Server matches for [_query]; null until (and unless) the server answers, in which case the
  /// cached list is filtered on the device instead.
  List<DdtOrdineApertoDto>? _matches;

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  void _onQuery(String value) {
    final query = value.trim();
    if (query == _query) return;
    _debounce?.cancel();
    setState(() {
      _query = query;
      _matches = null;
    });
    if (query.isEmpty || !ref.read(isOnlineProvider)) return;
    // The server search reaches orders beyond the cached page.
    _debounce = Timer(const Duration(milliseconds: 350), () async {
      try {
        final found = await ref.read(ddtApiClientProvider).getOrdiniAperti(q: query);
        if (mounted && query == _query) setState(() => _matches = found);
      } catch (_) {
        // The local filter is already on screen.
      }
    });
  }

  String? _date(String? iso) {
    final parsed = iso == null ? null : DateTime.tryParse(iso);
    return parsed == null ? null : _dateFormat.format(parsed);
  }

  String _subtitle(AppLocalizations? l10n, DdtOrdineApertoDto ordine) {
    final ordinato = _date(ordine.dataOrdine);
    final consegna = _date(ordine.dataConsegnaPrevista);
    return [
      if (ordinato != null) l10n?.ddtOrdineData(ordinato) ?? 'Ordine del $ordinato',
      if (consegna != null)
        l10n?.ddtOrdineConsegna(consegna) ?? 'Consegna prevista $consegna',
    ].join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final colors = context.colors;
    final cached = ref.watch(ddtOrdiniApertiProvider).value ?? const <DdtOrdineApertoDto>[];
    final needle = _query.toLowerCase();
    final items =
        _matches ??
        cached
            .where(
              (o) =>
                  o.numero.toLowerCase().contains(needle) ||
                  o.fornitore.toLowerCase().contains(needle),
            )
            .toList();

    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: FractionallySizedBox(
        heightFactor: 0.8,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(AppSpacing.pagePadding),
              child: TextField(
                key: const Key('ddtOrdineSearch'),
                onChanged: _onQuery,
                decoration: InputDecoration(
                  prefixIcon: const Icon(LucideIcons.search, size: 18),
                  hintText: l10n?.ddtOrdineCerca ?? 'Cerca per numero o fornitore',
                ),
              ),
            ),
            Expanded(
              child: ListView(
                children: [
                  ListTile(
                    key: const Key('ddtOrdineNessuno'),
                    title: Text(_nessunOrdine(context)),
                    onTap: () => Navigator.of(context).pop((ordine: null)),
                  ),
                  for (final ordine in items)
                    ListTile(
                      key: ValueKey('ddt-ordine-${ordine.id}'),
                      title: Text('${ordine.numero} · ${ordine.fornitore}'),
                      subtitle: Text(_subtitle(l10n, ordine)),
                      onTap: () => Navigator.of(context).pop((ordine: ordine)),
                    ),
                  if (items.isEmpty)
                    Padding(
                      padding: const EdgeInsets.all(AppSpacing.pagePadding),
                      child: Text(
                        l10n?.ddtOrdineVuoto ?? 'Nessun ordine aperto disponibile.',
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 12, color: colors.inkMuted),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
