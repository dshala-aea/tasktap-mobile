/// App configuration loaded from --dart-define at build time.
///
/// Usage (development):
/// ```
/// flutter run \
///   --dart-define=SUPABASE_URL=https://your-project.supabase.co \
///   --dart-define=SUPABASE_ANON_KEY=your-anon-key \
///   --dart-define=API_BASE_URL=https://api.yourdomain.com
/// ```
///
/// Usage (CI / production build with crash reporting):
/// ```
/// flutter build apk \
///   --dart-define=SUPABASE_URL=$SUPABASE_URL \
///   --dart-define=SUPABASE_ANON_KEY=$SUPABASE_ANON_KEY \
///   --dart-define=API_BASE_URL=$API_BASE_URL \
///   --dart-define=SENTRY_DSN=$SENTRY_DSN
/// ```
///
/// NEVER commit real values here. The OIDC/API defaults are intentionally
/// empty so a build without the dart-define flags fails fast at runtime.
/// SENTRY_DSN is optional: when absent, crash reporting is a no-op.
abstract final class Env {
  /// Zitadel OIDC issuer — e.g. https://auth.tasktap.it
  static const String oidcIssuer = String.fromEnvironment(
    'OIDC_ISSUER',
    defaultValue: '',
  );

  /// OIDC client id of the mobile (Native) app.
  static const String oidcClientId = String.fromEnvironment(
    'OIDC_CLIENT_ID',
    defaultValue: '',
  );

  /// OIDC redirect URI (custom scheme). Must match the app's registered scheme
  /// (Android `appAuthRedirectScheme`, iOS `CFBundleURLSchemes`) and the Zitadel Native app's
  /// redirect URI.
  ///
  /// The scheme must be lowercase RFC 3986 (no underscore, no capitals), so it is NOT the
  /// Android application id (`..._mobile`) or the iOS bundle id (`...Mobile`): an underscore
  /// makes the backend reject the callback, a capital never matches Android's intent filter.
  static const String oidcRedirectUri = String.fromEnvironment(
    'OIDC_REDIRECT_URI',
    defaultValue: 'com.advantedge.tasktap.tasktapmobile://callback',
  );

  /// Extra EXACT hosts (comma-separated, e.g. `id.example.com,idp.example.org`) a server-provided
  /// OIDC issuer may use, on top of the compiled list and the compile-time issuer's own host. No
  /// subdomain matching. See `issuer_allowlist.dart`.
  static const String oidcIssuerAllowedHosts = String.fromEnvironment(
    'OIDC_ISSUER_ALLOWED_HOSTS',
    defaultValue: '',
  );

  /// TaskTap backend REST API base URL — e.g. https://api.tasktap.io
  static const String apiBaseUrl = String.fromEnvironment(
    'API_BASE_URL',
    defaultValue: '',
  );

  /// The office web app, used for links the mobile app cannot render itself (e.g. the billing
  /// page from a limit upsell). Override with --dart-define=WEB_BASE_URL=... .
  static const String webBaseUrl = String.fromEnvironment(
    'WEB_BASE_URL',
    defaultValue: 'https://app.tasktap.it',
  );

  /// Sentry DSN for crash reporting.
  ///
  /// When empty (the default), Sentry is NOT initialised and [CrashReporter]
  /// falls back to a no-op implementation.  This means unit tests and local
  /// development runs without a DSN work correctly.
  ///
  /// Obtain the DSN from your Sentry project settings and pass it at build time:
  ///   `--dart-define=SENTRY_DSN=https://<KEY>@o<ORG>.ingest.sentry.io/<PROJECT>`
  static const String sentryDsn = String.fromEnvironment(
    'SENTRY_DSN',
    defaultValue: '',
  );

  /// Returns true when all required env vars are present.
  static bool get isConfigured =>
      oidcIssuer.isNotEmpty && oidcClientId.isNotEmpty && apiBaseUrl.isNotEmpty;
}
