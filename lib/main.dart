import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';

import 'dart:ui' show PlatformDispatcher;

import 'firebase_options.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'l10n/app_localizations.dart';
import 'core/diagnostics/app_log.dart';
import 'core/location/location_service.dart';
import 'core/security/biometric_lock.dart';
import 'data/sync/sync_service.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:intl/intl.dart';
import 'package:sentry_flutter/sentry_flutter.dart';

import 'core/config/env.dart';
import 'core/crash_reporting/crash_reporter.dart';
import 'core/crash_reporting/pii_scrubber.dart';
import 'core/time/business_time.dart';
import 'core/crash_reporting/sentry_crash_reporter.dart';
import 'core/notifications/deep_link_drainer.dart';
import 'core/notifications/notification_service.dart';
import 'core/notifications/push_launch_permission.dart';
import 'core/notifications/push_reporting.dart';
import 'features/altro/notifiche_provider.dart';
import 'core/router/app_router.dart';
import 'core/theme/app_theme.dart';
import 'core/theme/tenant_accent_provider.dart';
import 'core/widgets/account_deactivated_screen.dart';
import 'core/widgets/app_toast.dart' show showAppToast;
import 'core/widgets/startup_watchdog.dart';
import 'core/widgets/suspended_banner.dart';
import 'data/entitlements/entitlement_providers.dart';
import 'presentation/providers/auth_providers.dart';
import 'presentation/screens/update/update_gate.dart';
import 'features/altro/impostazioni_provider.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // ── Crash reporting (Sentry) ────────────────────────────────────────────────
  //
  // Sentry is only initialised when SENTRY_DSN is provided via --dart-define.
  // Without the DSN the app uses a no-op CrashReporter so that unit tests and
  // local development runs work without any Sentry account.
  //
  // Build / release example:
  //   flutter build apk
  //     --dart-define=SENTRY_DSN=https://...@sentry.io/...
  //     --dart-define=SUPABASE_URL=...
  //     --dart-define=SUPABASE_ANON_KEY=...
  //     --dart-define=API_BASE_URL=...
  if (Env.sentryDsn.isNotEmpty) {
    await SentryFlutter.init(
      (options) {
        options.dsn = Env.sentryDsn;
        // Only send traces in release mode to keep dev logs clean.
        options.tracesSampleRate = 0.2;
        // Attach stack traces to all captured messages.
        options.attachStacktrace = true;
        // No print breadcrumbs; tokens and emails stripped from everything that is sent.
        applySentryPrivacy(options);
      },
      // appRunner wraps the whole app so Sentry can catch Flutter framework
      // errors (FlutterError.onError) and async zone errors automatically.
      appRunner: () => runTaskTapApp(),
    );
    // Register the Sentry implementation as the active CrashReporter.
    CrashReporter.setInstance(const SentryCrashReporter());
  } else {
    // No DSN — use the default no-op CrashReporter; still start the app.
    await runTaskTapApp();
  }
}

/// Bounded push bootstrap. Both awaits run BEFORE `runApp`, so a Firebase/APNs call that never
/// returns would mean the first frame is never drawn (App Store rejection of build 1.0 (50):
/// stuck on the splash screen). Each step gets [timeout]; any failure or timeout just leaves
/// push disabled ([NotificationService.isAvailable] stays false). A step that finishes after its
/// timeout is not cancelled and can only touch Firebase's own state — [isAvailable] is not set
/// for it.
@visibleForTesting
Future<void> initializePush({
  required Future<void> Function() initFirebase,
  required Future<void> Function() initNotifications,
  Duration timeout = const Duration(seconds: 5),
}) async {
  // The two steps are caught separately so that the recorded failure names which one broke. They
  // used to share a single catch, so "Firebase is not configured" and "the APNs token fetch
  // failed" produced the same sentence in the log and the same silent `false` at every call site.
  //
  // Both are also reported: this is the only place that can tell "push is off on this build" from
  // "push is on and failing later", and on a store build that distinction exists nowhere else.
  try {
    await initFirebase().timeout(timeout);
  } catch (e, st) {
    NotificationService.lastError = 'Firebase: $e';
    debugPrint('Firebase init failed (push disabled): $e');
    reportPushFailure(
      PushStage.firebaseInit,
      e,
      stackTrace: st,
      onceKey: 'bootstrap-firebase',
    );
    return;
  }

  try {
    await initNotifications().timeout(timeout);
  } catch (e, st) {
    NotificationService.lastError = 'Notifiche: $e';
    debugPrint('Notification init failed (push disabled): $e');
    reportPushFailure(
      PushStage.messagingInit,
      e,
      stackTrace: st,
      onceKey: 'bootstrap-notifications',
    );
    return;
  }

  NotificationService.isAvailable = true;
  pushBreadcrumb('push available: Firebase started and listeners are wired');
}

/// Initialise Supabase and launch the Flutter widget tree.
///
/// Extracted so it can be called both from inside the Sentry [appRunner]
/// callback and from the no-DSN code path.
Future<void> runTaskTapApp() async {
  // Record uncaught framework errors in the on-device diagnostics log, then keep whatever
  // handler was installed (Sentry, or Flutter's default presenter).
  final previousFlutterOnError = FlutterError.onError;
  FlutterError.onError = (details) {
    AppLog.error('flutter', details.exceptionAsString(), details.stack);
    previousFlutterOnError?.call(details);
  };
  final previousPlatformOnError = PlatformDispatcher.instance.onError;
  PlatformDispatcher.instance.onError = (error, stack) {
    AppLog.error('platform', 'uncaught error', error);
    return previousPlatformOnError?.call(error, stack) ?? false;
  };

  // ── Firebase ────────────────────────────────────────────────────────────────
  //
  // Firebase is initialised FIRST so that FirebaseMessaging can be used
  // immediately after Supabase auth completes. The platform-specific config
  // files (google-services.json / GoogleService-Info.plist) must be present.
  // Firebase is optional: when the dart-define FIREBASE_ENABLED is absent or
  // "false", push notifications are silently disabled.
  const firebaseEnabled = String.fromEnvironment(
    'FIREBASE_ENABLED',
    defaultValue: 'true',
  );
  if (firebaseEnabled == 'true') {
    await initializePush(
      initFirebase: () async {
        // Explicit options, not native-config auto-discovery: DefaultFirebaseOptions is what
        // `flutterfire configure` actually generated and keeps in sync going forward; relying on
        // google-services.json/GoogleService-Info.plist alone works on Android today but
        // silently has nothing to find on a platform whose native config file isn't present.
        await Firebase.initializeApp(
          options: DefaultFirebaseOptions.currentPlatform,
        );
        // Must be registered here, before runApp, and with a top-level/static function — the OS
        // can spawn a fresh isolate to run this handler while the app is backgrounded/terminated,
        // which has no access to anything set up after this point. It was defined but never
        // actually wired to FirebaseMessaging, so background/terminated pushes never reached it.
        FirebaseMessaging.onBackgroundMessage(
          firebaseMessagingBackgroundHandler,
        );
      },
      initNotifications: () => NotificationService.instance.initialize(),
    );
  }

  // ── Date formatting ─────────────────────────────────────────────────────────
  //
  // Every screen that shows a date builds it with DateFormat(..., 'it'), and intl ships no locale
  // data until it is asked to load some. Without this the first such widget throws
  //
  //     LocaleDataException: Locale data has not been initialized,
  //     call initializeDateFormatting(<locale>).
  //
  // which is an exception during build, so the screen is replaced by an error box rather than
  // showing a wrong date. Twenty-five call sites across the app depend on this one line.
  //
  // Intl.defaultLocale is set alongside it so the handful of DateFormat calls that pass no locale
  // format the same way as the ones that do, instead of falling back to en_US.
  await initializeDateFormatting('it', null);
  ensureTimeZonesInitialized();
  Intl.defaultLocale = 'it';

  // Auth is Zitadel OIDC (see ZitadelAuthRepository) — no SDK init needed here;
  // the session is restored from the stored refresh token by the repository.
  // FCM device-token registration is driven off the Riverpod auth state inside
  // TaskTapApp (a listener needs the ProviderScope, created below).

  // Portrait only — every screen is designed and tested for it; a rotated layout is unsupported,
  // not merely untested, and would break the bottom-nav pill / stepper layouts.
  await SystemChrome.setPreferredOrientations([
    DeviceOrientation.portraitUp,
    DeviceOrientation.portraitDown,
  ]);

  runApp(
    ProviderScope(
      retry: (_, _) => null,
      overrides: [
        // Bind the core GPS gate to the Impostazioni setting. Declared in core so
        // core/location does not import a feature; bound here, once, so no call site has to
        // remember the setting exists — which is exactly how it ended up controlling nothing.
        gpsPreferenceProvider.overrideWith(
          (ref) =>
              ref.watch(impostazioniProvider.select((s) => s.geoLocazione)),
        ),
        // Impostazioni → "Modalità offline" ("Sincronizza dati in background"). Gates speculative
        // downloads only, never freshness — see offlineModeProvider's own doc comment (D7). Note
        // the polarity: `syncOffline == true` IS offline mode, so this is not a "sync allowed"
        // flag and must never be negated at the override.
        offlineModeProvider.overrideWith(
          (ref) => ref.watch(impostazioniProvider.select((s) => s.syncOffline)),
        ),
      ],
      child: const TaskTapApp(),
    ),
  );
}

/// Root application widget.
///
/// Wires together:
/// - [ProviderScope] (Riverpod DI root — wraps this widget in main)
/// - [buildAppTheme] (TaskTap brand design system)
/// - [buildRouter] (go_router with auth guard + bottom-nav shell)
class TaskTapApp extends ConsumerStatefulWidget {
  const TaskTapApp({super.key});

  @override
  ConsumerState<TaskTapApp> createState() => _TaskTapAppState();
}

class _TaskTapAppState extends ConsumerState<TaskTapApp> {
  late final _router = buildRouter(ref);

  /// Delivers push-tap deep-links with `push` once a user is authenticated. Null when FCM is
  /// unavailable (nothing can ever be tapped).
  DeepLinkDrainer? _deepLinks;

  @override
  void initState() {
    super.initState();
    if (!NotificationService.isAvailable) return;
    final service = NotificationService.instance;
    _deepLinks = DeepLinkDrainer(
      take: service.consumePendingDeepLink,
      isReady: () => ref.read(authStateProvider).value != null,
      push: _router.push,
      clear: service.clearPendingDeepLink,
    );
    service.onDeepLinkPending = () => _deepLinks?.drain();
    // Cold start: the tap may have been stored before this widget existed. Wait for the first
    // frame so the router is mounted; if auth is still loading, the auth listener drains later.
    WidgetsBinding.instance.addPostFrameCallback((_) => _deepLinks?.drain());
    // System notification dialog, once per install, after the first frame (never blocks bootstrap).
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _askPushPermissionAtLaunch(),
    );
  }

  Future<void> _askPushPermissionAtLaunch() async {
    final service = NotificationService.instance;
    await PushLaunchPermission(
      status: service.authorizationStatus,
      ask: service.ensurePermission,
      // A refusal must turn the in-app switch off (it defaults to on); a grant leaves it alone.
      onDone: (_) async {
        if (mounted) {
          await ref.read(impostazioniProvider.notifier).reconcilePushWithOs();
        }
      },
    ).run();
  }

  @override
  void dispose() {
    if (NotificationService.isAvailable) {
      NotificationService.instance.onDeepLinkPending = null;
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Register the FCM device token whenever a user becomes authenticated
    // (replaces the old Supabase auth-state listener). Guarded on
    // `NotificationService.isAvailable` — see its doc comment for why the
    // FIREBASE_ENABLED dart-define alone isn't a safe enough check.
    ref.listen(authStateProvider, (previous, next) {
      final user = next.value;
      if (NotificationService.isAvailable && user != null) {
        NotificationService.instance.registerDeviceToken(user.accessToken);
        // A push tapped before sign-in resolved (cold start) is parked; deliver it after the
        // frame so it does not land in the same tick as the router's own auth redirect.
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => _deepLinks?.drain(),
        );
      }
      // Session ended (or a different user signed in): a parked intent belongs to nobody now.
      final signedOut = next is AsyncData && next.value == null;
      final userChanged =
          previous?.value != null &&
          user != null &&
          previous!.value!.id != user.id;
      if (signedOut || userChanged) _deepLinks?.reset();
    });

    // A push arriving in the foreground is the moment we know there is something new; pull it
    // into the local mirror so the badge and the list update without waiting for the technician
    // to open the Notifiche screen. Nothing polled before this, despite a comment claiming it did.
    //
    // It also triggers a data sync, not just a notification refresh: the push is sent because
    // something changed on the server (a ticket assigned, a cantiere opened), so refreshing only
    // the notification list left the ticket board showing the state from before the change until
    // the next 60s tick. A push is the cheapest freshness signal the app gets — use it.
    if (NotificationService.isAvailable) {
      NotificationService.instance.onForegroundMessage = () {
        ref.read(notificheProvider.notifier).refresh();
        ref.read(syncProvider.notifier).performSync();
      };
      NotificationService.instance.onForegroundBanner = (title, body) {
        final context = rootNavigatorKey.currentContext;
        final text = [
          title,
          body,
        ].whereType<String>().where((s) => s.trim().isNotEmpty).join(' — ');
        if (context != null && text.isNotEmpty) {
          showAppToast(context, message: text);
        }
      };
    }

    // Impostazioni → "Tema scuro". The switch existed, was persisted to SharedPreferences, and
    // nothing read it — so it has been reporting a preference the app never honoured. It drives
    // themeMode now. Explicit light/dark rather than ThemeMode.system: the setting is a choice the
    // technician made, and silently overriding it with the phone's would be the same defect again.
    final darkTheme = ref.watch(
      impostazioniProvider.select((s) => s.temaScuro),
    );

    final accent = ref.watch(tenantAccentProvider);

    final biometricLock = ref.watch(
      impostazioniProvider.select((s) => s.autenticazioneBiometrica),
    );

    return MaterialApp.router(
      title: 'TaskTap',
      debugShowCheckedModeBanner: false,
      theme: buildAppTheme(accent: accent),
      darkTheme: buildAppTheme(brightness: Brightness.dark, accent: accent),
      themeMode: darkTheme ? ThemeMode.dark : ThemeMode.light,
      routerConfig: _router,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      locale: const Locale('it'),
      // Inside MaterialApp via `builder`, not around it: the lock needs the theme and the
      // Directionality, and wrapping outside would also cover the navigator the router owns.
      //
      // The suspended banner lives here rather than in HomeShell so it covers every route the
      // router owns — including pushed forms like "Nuovo ticket" — not just the 5 tab branches.
      // A technician who is mid-wizard on a suspended tenant must see the same warning a
      // dashboard visit would have shown, not discover the block only when the final submit 403s.
      //
      // A confirmed-deactivated account replaces `child` outright rather than banner-warning
      // above it, same reasoning as SuspendedBanner's own placement but taken further: unlike
      // suspension (reads still work, only writes 403), TenantMiddleware cannot resolve a tenant
      // for a deactivated user at all — every request fails the same way, so there is nothing
      // real behind the block worth showing.
      builder: (context, child) {
        final isDeactivated = ref.watch(
          cachedEntitlementProvider.select(
            (e) => e.value?.isAccountDeactivated ?? false,
          ),
        );

        // Outermost: if kiosk/auth loading never finishes, the router never leaves its initial
        // route, so this has to sit above the lock and the router's navigator.
        return StartupWatchdog(
          child: BiometricLock(
            enabled: biometricLock,
            // Themed backdrop, not transparent: SuspendedBanner now paints its own safe area (see
            // its own doc comment) and returns SizedBox.shrink() when the tenant isn't suspended —
            // with nothing behind that empty state, the status-bar strip would fall back to
            // whatever the platform default is rather than matching the page underneath.
            child: ColoredBox(
              color: Theme.of(context).scaffoldBackgroundColor,
              child: isDeactivated
                  ? const AccountDeactivatedScreen()
                  : Column(
                      children: [
                        const SuspendedBanner(),
                        // The version gate wraps the router's navigator: a banner above it, or
                        // the blocking screen over it, never a redirect (login stays reachable).
                        Expanded(
                          child: UpdateGate(child: child ?? const SizedBox.shrink()),
                        ),
                      ],
                    ),
            ),
          ),
        );
      },
    );
  }
}
