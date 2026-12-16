// dart format width=100
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// In-app diagnostic log (live builds).
///
/// Nothing here is a telemetry upload: entries stay on the device until the user copies or
/// shares them from Impostazioni → Diagnostica. That is deliberate — the payload contains
/// request paths and error text, never response bodies or credentials.
enum AppLogLevel { info, warn, error }

class AppLogEntry {
  const AppLogEntry({
    required this.at,
    required this.level,
    required this.tag,
    required this.message,
  });

  final DateTime at;
  final AppLogLevel level;
  final String tag;
  final String message;

  String get line {
    final stamp = at.toIso8601String();
    final level = this.level.name.toUpperCase().padRight(5);
    return '$stamp $level [$tag] $message';
  }

  static AppLogEntry? tryParse(String line) {
    // 2026-12-16T15:00:00.000 INFO  [sync] text
    final match = RegExp(
      r'^(\S+)\s+(INFO|WARN|ERROR)\s+\[([^\]]+)\]\s(.*)$',
    ).firstMatch(line);
    if (match == null) return null;
    final level = switch (match.group(2)) {
      'ERROR' => AppLogLevel.error,
      'WARN' => AppLogLevel.warn,
      _ => AppLogLevel.info,
    };
    return AppLogEntry(
      at: DateTime.tryParse(match.group(1)!) ?? DateTime.now(),
      level: level,
      tag: match.group(3)!,
      message: match.group(4)!,
    );
  }
}

class AppLog {
  AppLog._();

  static const int _maxEntries = 1000;
  static const int _maxFileBytes = 512 * 1024;

  static final List<AppLogEntry> _entries = [];
  static Future<void> _writeChain = Future.value();

  static List<AppLogEntry> get entries => List.unmodifiable(_entries);

  static void info(String tag, String message) =>
      _add(AppLogLevel.info, tag, message);

  static void warn(String tag, String message) =>
      _add(AppLogLevel.warn, tag, message);

  static void error(String tag, String message, [Object? error, StackTrace? stack]) {
    final suffix = error == null ? '' : ' — $error';
    // First frames only: enough to name the DTO/field that threw, short enough for a support log.
    final frames = stack == null
        ? ''
        : '\n${stack.toString().split('\n').take(6).join('\n')}';
    _add(AppLogLevel.error, tag, '$message$suffix$frames');
  }

  static void _add(AppLogLevel level, String tag, String message) {
    final trimmed = message.length > 4000 ? '${message.substring(0, 4000)}…' : message;
    final entry = AppLogEntry(
      at: DateTime.now(),
      level: level,
      tag: tag,
      message: trimmed,
    );
    _entries.add(entry);
    if (_entries.length > _maxEntries) {
      _entries.removeRange(0, _entries.length - _maxEntries);
    }
    if (kDebugMode) {
      debugPrint(entry.line);
    }
    _writeChain = _writeChain.then((_) => _appendToFile(entry)).catchError((_) {});
  }

  /// Reads the persisted tail (older app runs) plus the current in-memory entries.
  static Future<List<AppLogEntry>> load() async {
    final persisted = <AppLogEntry>[];
    try {
      final file = await _file();
      if (await file.exists()) {
        final lines = await file.readAsLines();
        for (final line in lines) {
          final entry = AppLogEntry.tryParse(line);
          if (entry != null) persisted.add(entry);
        }
      }
    } catch (_) {
      // A diagnostics screen that cannot read its own file still shows the live buffer.
    }
    return [...persisted, ..._entries];
  }

  static Future<void> clear() async {
    _entries.clear();
    try {
      final file = await _file();
      if (await file.exists()) await file.delete();
    } catch (_) {
      // best effort
    }
  }

  /// Plain text for copy/share, newest last.
  static String asText(Iterable<AppLogEntry> entries) =>
      entries.map((e) => e.line).join('\n');

  static Future<File> _file() async {
    final dir = await getApplicationSupportDirectory();
    return File('${dir.path}/diagnostics.log');
  }

  static Future<void> _appendToFile(AppLogEntry entry) async {
    try {
      final file = await _file();
      if (await file.exists() && await file.length() > _maxFileBytes) {
        final tail = await file.readAsString();
        final cut = tail.length - (_maxFileBytes ~/ 2);
        await file.writeAsString(tail.substring(cut), flush: false);
      }
      await file.writeAsString('${entry.line}\n', mode: FileMode.append, flush: false);
    } catch (_) {
      // Logging must never break the caller.
    }
  }
}
