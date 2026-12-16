import 'package:flutter_test/flutter_test.dart';
import 'package:tasktap_mobile/core/diagnostics/app_log.dart';

void main() {
  setUp(AppLog.clear);

  test('records entries newest-last and formats a shareable block', () {
    AppLog.info('sync', 'first');
    AppLog.warn('http', 'second');
    AppLog.error('sync', 'third', 'boom');

    final entries = AppLog.entries;
    expect(entries.map((e) => e.message), [
      'first',
      'second',
      'third — boom',
    ]);

    final text = AppLog.asText(entries);
    expect(text, contains('INFO  [sync] first'));
    expect(text, contains('WARN  [http] second'));
    expect(text, contains('ERROR [sync] third — boom'));
  });

  test('a persisted line round-trips through tryParse', () {
    final entry = AppLogEntry(
      at: DateTime.utc(2026, 12, 16, 15, 0, 1),
      level: AppLogLevel.error,
      tag: 'sync',
      message: 'performSync failed — timeout',
    );

    final parsed = AppLogEntry.tryParse(entry.line);

    expect(parsed, isNotNull);
    expect(parsed!.at, entry.at);
    expect(parsed.level, AppLogLevel.error);
    expect(parsed.tag, 'sync');
    expect(parsed.message, 'performSync failed — timeout');
  });
}
