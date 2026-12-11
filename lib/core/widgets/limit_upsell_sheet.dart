import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../config/env.dart';
import '../router/app_router.dart';

/// The three limit codes the API adds to a blocked operation (EPIC 29).
const _limitCodes = {'seat_limit_reached', 'module_not_entitled', 'ai_quota_exceeded'};

bool _showing = false;

/// Opens the dismissible limit upsell when a response carries one of the limit codes. Called from
/// the shared Dio interceptor, so it fires only at the moment the user attempted the operation.
void maybeShowLimitUpsell(Object? body) {
  if (body is! Map) return;
  final code = body['code'];
  if (code is! String || !_limitCodes.contains(code)) return;
  if (_showing) return;

  final context = rootNavigatorKey.currentContext;
  if (context == null) return;

  final usage = body['usage'] is Map ? body['usage'] as Map : const {};
  final upgrade = body['upgrade'] is Map ? body['upgrade'] as Map : const {};
  final canUpgrade = upgrade['canUpgrade'] == true;
  final relativeUrl = upgrade['url'] is String ? upgrade['url'] as String : '/sistema/fatturazione';

  _showing = true;
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (sheetContext) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              _title(code),
              style: Theme.of(sheetContext).textTheme.titleLarge,
            ),
            const SizedBox(height: 8),
            Text(_body(code, usage)),
            const SizedBox(height: 20),
            if (!canUpgrade)
              const Padding(
                padding: EdgeInsets.only(bottom: 12),
                child: Text('Chiedi a un amministratore per modificare il piano.'),
              ),
            OutlinedButton(
              onPressed: () => Navigator.of(sheetContext).pop(),
              child: const Text('Non ora'),
            ),
            if (canUpgrade) ...[
              const SizedBox(height: 8),
              FilledButton(
                onPressed: () {
                  Navigator.of(sheetContext).pop();
                  final base = Env.webBaseUrl.replaceAll(RegExp(r'/$'), '');
                  final url = relativeUrl.startsWith('/') ? '$base$relativeUrl' : relativeUrl;
                  launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
                },
                child: const Text('Vai ai piani'),
              ),
            ],
          ],
        ),
      ),
    ),
  ).whenComplete(() => _showing = false);
}

String _title(String code) => switch (code) {
  'seat_limit_reached' => 'Posti esauriti',
  'module_not_entitled' => 'Modulo non incluso',
  _ => 'Crediti AI esauriti',
};

String _body(String code, Map usage) {
  if (code == 'seat_limit_reached') {
    final seat = usage['seatType'] == 'Field' ? 'campo' : 'ufficio';
    final current = usage['current'];
    final max = usage['max'];
    final counts = current is int && max is int ? ' ($current su $max)' : '';
    return 'Non ci sono più postazioni $seat$counts. Rimuovi un utente oppure passa a un piano con più posti.';
  }
  if (code == 'module_not_entitled') {
    final module = usage['module'] is String ? usage['module'] as String : 'richiesto';
    return 'Il modulo $module non è incluso nel piano attuale. Aggiorna il piano per utilizzarlo.';
  }
  return 'Hai esaurito i crediti AI del periodo. Passa a un piano superiore per continuare a usare le funzioni AI.';
}
