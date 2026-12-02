import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tasktap_mobile/core/i18n/domain_lexicon.dart';

void main() {
  test('returns the Italian defaults before the fetch resolves', () {
    final container = ProviderContainer(
      overrides: [
        domainLexiconAsyncProvider.overrideWith((ref) => Completer<Map<String, DomainTerm>>().future),
      ],
    );
    addTearDown(container.dispose);

    expect(container.read(domainLexiconProvider).interventi, 'Interventi');
  });

  test('applies a fetched override', () async {
    final container = ProviderContainer(
      overrides: [
        domainLexiconAsyncProvider.overrideWith(
          (ref) async => {'intervento': const DomainTerm('Pratica', 'Pratiche')},
        ),
      ],
    );
    addTearDown(container.dispose);

    await container.read(domainLexiconAsyncProvider.future);
    expect(container.read(domainLexiconProvider).interventi, 'Pratiche');
  });

  test('falls back to defaults when the fetch fails', () async {
    final container = ProviderContainer(
      overrides: [
        domainLexiconAsyncProvider.overrideWith((ref) async => throw Exception('offline')),
      ],
    );
    addTearDown(container.dispose);

    expect(container.read(domainLexiconProvider).interventi, 'Interventi');
  });
}
