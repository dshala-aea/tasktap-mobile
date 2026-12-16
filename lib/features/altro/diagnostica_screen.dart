// dart format width=100
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:share_plus/share_plus.dart';

import '../../core/config/app_info_provider.dart';
import '../../core/diagnostics/app_log.dart';
import '../../core/theme/app_palette.dart';
import '../../core/widgets/widgets.dart';
import '../../data/sync/sync_service.dart' show syncProvider;

/// Impostazioni → Diagnostica: the on-device log, no server upload.
///
/// Built for live builds: a technician can copy or share exactly what the app logged, and the
/// header carries the build and last sync outcome that a bug report needs first.
class DiagnosticaScreen extends ConsumerStatefulWidget {
  const DiagnosticaScreen({super.key});

  @override
  ConsumerState<DiagnosticaScreen> createState() => _DiagnosticaScreenState();
}

class _DiagnosticaScreenState extends ConsumerState<DiagnosticaScreen> {
  List<AppLogEntry> _entries = const [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    final entries = await AppLog.load();
    if (!mounted) return;
    setState(() {
      _entries = entries;
      _loading = false;
    });
  }

  String _report(AppInfo? info) {
    final sync = ref.read(syncProvider);
    final buffer = StringBuffer()
      ..writeln('TaskTap diagnostica')
      ..writeln('app: ${info?.displayVersion ?? '?'}')
      ..writeln('package: ${info?.packageName ?? '?'}')
      ..writeln('platform: ${Theme.of(context).platform.name}')
      ..writeln('sync: ${sync.status.name}${sync.errorMessage == null ? '' : ' — ${sync.errorMessage}'}')
      ..writeln('log: ${_entries.length} righe')
      ..writeln('---');
    buffer.write(AppLog.asText(_entries));
    return buffer.toString();
  }

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: _report(ref.read(appInfoProvider).value)));
    if (!mounted) return;
    showAppToast(context, message: 'Log copiati', tone: ToastTone.success);
  }

  Future<void> _share() async {
    await SharePlus.instance.share(
      ShareParams(text: _report(ref.read(appInfoProvider).value)),
    );
  }

  Future<void> _clear() async {
    await AppLog.clear();
    await _reload();
  }

  @override
  Widget build(BuildContext context) {
    final info = ref.watch(appInfoProvider).value;

    return Scaffold(
      backgroundColor: context.colors.bg2,
      body: SafeArea(
        child: Column(
          children: [
            const ScreenHeader(title: 'Diagnostica', showBack: true),
            Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Versione ${info?.displayVersion ?? '—'} · log locale, non inviato ai server',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    children: [
                      FilledButton.icon(
                        onPressed: _entries.isEmpty ? null : _share,
                        icon: const Icon(Icons.ios_share, size: 16),
                        label: const Text('Condividi'),
                      ),
                      OutlinedButton.icon(
                        onPressed: _entries.isEmpty ? null : _copy,
                        icon: const Icon(Icons.copy, size: 16),
                        label: const Text('Copia'),
                      ),
                      TextButton.icon(
                        onPressed: _entries.isEmpty ? null : _clear,
                        icon: const Icon(Icons.delete_outline, size: 16),
                        label: const Text('Cancella'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : _entries.isEmpty
                  ? const Center(child: Text('Nessun log registrato'))
                  : ListView.builder(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      itemCount: _entries.length,
                      itemBuilder: (context, index) {
                        final entry = _entries[index];
                        return SelectableText(
                          entry.line,
                          style: TextStyle(
                            fontFamily: 'monospace',
                            fontSize: 11,
                            color: entry.level == AppLogLevel.error
                                ? context.colors.red
                                : entry.level == AppLogLevel.warn
                                ? context.colors.amber
                                : context.colors.inkMuted,
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
