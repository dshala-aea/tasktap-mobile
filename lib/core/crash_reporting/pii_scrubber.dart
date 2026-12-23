// dart format width=100

// ══════════════════════════════════════════════════════════════════════════════
// PII scrubber — the last gate before anything leaves the device for Sentry.
//
// Call sites are expected not to hand personal data to logs or captures in the first place; this
// is the net under them, mostly for text nobody wrote on purpose (exception messages, backend
// error snippets, SQL statement parameters).
//
// It recognises SHAPES: tokens, emails, SQL parameters, and the keys below. It cannot recognise
// arbitrary free text such as a customer's name or the body of a notification, so never
// interpolate those into a message. Nor into a span or transaction NAME: the SDK also copies the
// segment's name into the envelope header, which no callback reaches.
// ══════════════════════════════════════════════════════════════════════════════

import 'package:sentry_flutter/sentry_flutter.dart';

const _redacted = '[redacted]';
const _email = '[email]';
const _token = '[token]';

/// Map keys whose value is dropped whole, compared lower-cased and without `_ - .`.
const _sensitiveKeys = {
  'email',
  'useremail',
  'token',
  'accesstoken',
  'refreshtoken',
  'idtoken',
  'devicetoken',
  'authorization',
  'password',
  'cookie',
  'title',
  'body',
  'notificationtitle',
  'notificationbody',
};

/// Applied in order: the whole-tail rules first, then the specific token shapes.
final List<(RegExp, String Function(Match))> _rules = [
  // sqlite3 appends the bound values (notification text, customer data) to its exceptions.
  (RegExp(r'(Causing statement[\s\S]*?parameters:)[\s\S]*'), (m) => '${m[1]} $_redacted'),
  (RegExp(r'(FCM foreground:)[\s\S]*'), (m) => '${m[1]} $_redacted'),
  // JWT (access, refresh and id tokens).
  (RegExp(r'eyJ[\w-]+\.[\w-]+\.[\w-]*'), (_) => _token),
  // FCM registration token.
  (RegExp(r'(?:[\w-]+:)?APA91[\w-]{10,}'), (_) => _token),
  // APNs device token and other long hex secrets.
  (RegExp(r'\b[0-9a-fA-F]{64,}\b'), (_) => _token),
  (RegExp(r'\b(bearer)\s+[\w.~+/=:-]{8,}', caseSensitive: false), (m) => '${m[1]} $_token'),
  // Secrets in a query string.
  (
    RegExp(r'([?&](?:code|token|access_token|refresh_token|id_token_hint|login_hint)=)[^&\s"]+'),
    (m) => '${m[1]}$_token',
  ),
  // `token=…`, `"deviceToken": "…"`. A digit is required so that words are left alone.
  (
    RegExp(
      r'''((?:token|authorization|client_secret|code_verifier|password|api_?key)["']?\s*[:=]\s*["']?)(?=[\w.~+/=:-]*\d)[\w.~+/=:-]{8,}''',
      caseSensitive: false,
    ),
    (m) => '${m[1]}$_token',
  ),
  (
    RegExp(r'[\p{L}\p{N}._%+-]+(?:@|%40)[\p{L}\p{N}-]+(?:\.[\p{L}\p{N}-]+)*\.\p{L}{2,}',
        unicode: true),
    (_) => _email,
  ),
];

/// [input] with tokens, emails and SQL parameters replaced. Pure.
String scrubPii(String input) {
  var out = input;
  for (final (pattern, replace) in _rules) {
    out = out.replaceAllMapped(pattern, replace);
  }
  return out;
}

String? _scrubOrNull(String? input) => input == null ? null : scrubPii(input);

bool _isSensitive(Object? key) =>
    _sensitiveKeys.contains('$key'.toLowerCase().replaceAll(RegExp(r'[_.-]'), ''));

Object? _scrubEntry(Object? key, Object? value) =>
    value != null && _isSensitive(key) ? _redacted : _scrubValue(value);

/// Strings, maps and lists are copied and scrubbed; anything else is returned untouched.
Object? _scrubValue(Object? value) => switch (value) {
  final String s => scrubPii(s),
  final Map<dynamic, dynamic> m => <String, dynamic>{
    for (final e in m.entries) '${e.key}': _scrubEntry(e.key, e.value),
  },
  final Iterable<dynamic> i => [for (final v in i) _scrubValue(v)],
  _ => value,
};

Map<String, dynamic>? _scrubMap(Map<String, dynamic>? map) =>
    map == null ? null : _scrubValue(map) as Map<String, dynamic>;

Map<String, String>? _scrubStrings(Map<String, String>? map) => map == null
    ? null
    : {for (final e in map.entries) e.key: _isSensitive(e.key) ? _redacted : scrubPii(e.value)};

/// Scrubs [breadcrumb] in place. `console` breadcrumbs (print output) are dropped outright:
/// free text in them cannot be told apart from personal data.
Breadcrumb? scrubBreadcrumb(Breadcrumb? breadcrumb) {
  if (breadcrumb == null || breadcrumb.category == 'console') return null;
  breadcrumb.message = _scrubOrNull(breadcrumb.message);
  breadcrumb.data = _scrubMap(breadcrumb.data);
  return breadcrumb;
}

/// Scrubs [event] in place and returns it.
T scrubEvent<T extends SentryEvent>(T event) {
  final message = event.message;
  if (message != null) {
    message.formatted = scrubPii(message.formatted);
    message.template = _scrubOrNull(message.template);
    message.params = _scrubValue(message.params) as List<dynamic>?;
  }
  for (final exception in event.exceptions ?? const <SentryException>[]) {
    exception.value = _scrubOrNull(exception.value);
    final mechanism = exception.mechanism;
    if (mechanism != null) {
      mechanism.description = _scrubOrNull(mechanism.description);
      mechanism.data = _scrubMap(mechanism.data);
    }
  }
  event.transaction = _scrubOrNull(event.transaction);
  event.culprit = _scrubOrNull(event.culprit);
  event.tags = _scrubStrings(event.tags);
  // ignore: deprecated_member_use
  event.extra = _scrubMap(event.extra);
  event.breadcrumbs = event.breadcrumbs?.map(scrubBreadcrumb).nonNulls.toList();

  final user = event.user;
  if (user != null) {
    user.email = null;
    user.username = _scrubOrNull(user.username);
    user.name = _scrubOrNull(user.name);
    user.data = _scrubMap(user.data);
  }

  final request = event.request;
  if (request != null) {
    // Rebuilt without body and cookies.
    event.request = SentryRequest(
      url: _scrubOrNull(request.url),
      method: request.method,
      queryString: _scrubOrNull(request.queryString),
      fragment: _scrubOrNull(request.fragment),
      headers: _scrubStrings(request.headers),
    );
  }

  // Only free-form contexts; the typed ones (device, os, app…) stay as they are.
  for (final key in event.contexts.keys.toList()) {
    final value = event.contexts[key];
    if (value is String || value is Map) event.contexts[key] = _scrubEntry(key, value);
  }
  final trace = event.contexts.trace;
  if (trace != null) {
    trace.description = _scrubOrNull(trace.description);
    trace.data = _scrubMap(trace.data);
  }
  return event;
}

/// [scrubEvent] plus the child spans, which a transaction carries outside the event fields.
SentryTransaction scrubTransaction(SentryTransaction transaction) {
  scrubEvent(transaction);
  for (final span in transaction.spans) {
    span.context.description = _scrubOrNull(span.context.description);
    // Mutated in place: a finished span ignores setData/setTag, its maps do not.
    for (final key in span.data.keys.toList()) {
      span.data[key] = _scrubEntry(key, span.data[key]);
    }
    for (final key in span.tags.keys.toList()) {
      span.tags[key] = _isSensitive(key) ? _redacted : scrubPii(span.tags[key]!);
    }
  }
  return transaction;
}

/// Scrubs a streamed span's name and attributes in place (the SDK's default trace mode, where
/// `beforeSendTransaction` never runs). Unlike the other callbacks this one cannot drop anything:
/// the SDK sends the span even if it throws.
void scrubSpan(SentrySpanV2 span) {
  span.name = scrubPii(span.name);
  for (final MapEntry(:key, value: attribute) in span.attributes.entries) {
    final Object? value = attribute.value;
    if (_isSensitive(key)) {
      span.setAttribute(key, SentryAttribute.string(_redacted));
    } else if (value is String) {
      span.setAttribute(key, SentryAttribute.string(scrubPii(value)));
    } else if (value is List<String>) {
      span.setAttribute(key, SentryAttribute.stringArray(value.map(scrubPii).toList()));
    }
  }
}

/// Keeps personal data out of everything the app sends from Dart. If a breadcrumb, event or
/// transaction callback throws, the SDK drops the item rather than sending it unscrubbed.
void applySentryPrivacy(SentryOptions options) {
  // `print`/`debugPrint` output must not become breadcrumbs.
  options.enablePrintBreadcrumbs = false;
  options.beforeBreadcrumb = (breadcrumb, hint) => scrubBreadcrumb(breadcrumb);
  options.beforeSend = (event, hint) => scrubEvent(event);
  options.beforeSendTransaction = (transaction, hint) => scrubTransaction(transaction);
  options.beforeSendSpan = (span, hint) => scrubSpan(span);
}
