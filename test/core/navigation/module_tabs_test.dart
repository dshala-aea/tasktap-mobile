import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tasktap_mobile/core/navigation/module_tabs.dart';

void main() {
  test('all enabled modules show every tab', () {
    final tabs = visibleModuleTabs((_) => true);

    expect(tabs.map((t) => t.id), [
      'dashboard',
      'reports',
      'cantieri',
      'calendario',
      'altro',
    ]);
  });

  test('a missing module removes only its tab', () {
    final tabs = visibleModuleTabs((module) => module == 'rapportini');

    expect(tabs.map((t) => t.id), ['dashboard', 'reports', 'altro']);
  });

  test('tab position maps back to the registered branch index', () {
    final tabs = visibleModuleTabs((module) => module == 'cantieri');

    expect(tabPositionForBranch(tabs, 2), 1);
    expect(tabPositionForBranch(tabs, 1), 0, reason: 'hidden branch falls back to dashboard');
  });

  test('every tab module exists in the shared registry', () {
    final registry = jsonDecode(
      File('test/contract/module-registry.v1.json').readAsStringSync(),
    ) as Map<String, dynamic>;
    final keys = {
      for (final module in registry['modules'] as List)
        (module as Map<String, dynamic>)['key'] as String,
    };

    for (final tab in allModuleTabs) {
      if (tab.moduleKey case final module?) {
        expect(keys, contains(module));
      }
    }
  });
}
