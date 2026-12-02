import 'package:dio/dio.dart';

import '../../core/i18n/domain_lexicon.dart';

/// Reads the tenant's domain-lexicon overrides from the backend.
class DomainLexiconApi {
  DomainLexiconApi(this._dio);

  final Dio _dio;

  Future<Map<String, DomainTerm>> fetch(String locale) async {
    final res = await _dio.get<Map<String, dynamic>>(
      '/api/settings/domain-terms',
      queryParameters: {'locale': locale},
    );
    final raw = (res.data?['terms'] as Map?)?.cast<String, dynamic>() ?? const {};
    return {
      for (final entry in raw.entries)
        entry.key: DomainTerm(
          (entry.value['singular'] as String?) ?? '',
          (entry.value['plural'] as String?) ?? '',
        ),
    };
  }
}
