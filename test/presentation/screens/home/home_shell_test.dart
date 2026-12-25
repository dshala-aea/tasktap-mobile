// dart format width=100
import 'dart:async';

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' hide Column;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mocktail/mocktail.dart';

import 'package:tasktap_mobile/core/i18n/domain_lexicon.dart';
import 'package:tasktap_mobile/core/router/app_router.dart' show AppRoutes;
import 'package:tasktap_mobile/core/widgets/widgets.dart';
import 'package:tasktap_mobile/data/api/dio_client.dart';
import 'package:tasktap_mobile/data/local/app_database.dart';
import 'package:tasktap_mobile/data/sync/connectivity_provider.dart';
import 'package:tasktap_mobile/data/sync/pending_sync_count_provider.dart';
import 'package:tasktap_mobile/data/sync/sync_service.dart' show appDatabaseProvider;
import 'package:tasktap_mobile/data/timbratura/cantiere_timbra_sync_service.dart';
import 'package:tasktap_mobile/l10n/app_localizations.dart';
import 'package:tasktap_mobile/presentation/screens/home/home_shell.dart';

class MockDio extends Mock implements Dio {}

/// Same fake as offline_sync_banner_test.dart's own — [OfflineSyncBanner] reads this provider
/// directly, and HomeShell's own initState watchers (entitlement refresh, reconnect hooks) also
/// read it, so it must be overridden regardless of what the banner itself needs.
class _FakeConnectivity extends ConnectivityNotifier {
  _FakeConnectivity(this._value);
  final bool _value;

  @override
  Future<bool> build() async => _value;
}

/// A minimal stand-in for a real tab screen. HomeShell's own tree (nav + Stack + banner) is what
/// this test exercises — not real branch content, which would drag in each tab's own provider
/// graph for no benefit here.
MediaQueryData? handedDown;

class _BranchScreen extends StatelessWidget {
  const _BranchScreen(this.label);
  final String label;

  @override
  Widget build(BuildContext context) {
    // Read above this tab's own Scaffold: what the shell hands down.
    handedDown = MediaQuery.of(context);
    return Scaffold(
      body: SafeArea(
        child: Column(children: [Text(label), const Expanded(child: _Counter())]),
      ),
    );
  }
}

/// Holds tab state, to prove the banner appearing does not rebuild the tab from scratch.
class _Counter extends StatefulWidget {
  const _Counter();

  @override
  State<_Counter> createState() => _CounterState();
}

class _CounterState extends State<_Counter> {
  int _taps = 0;

  @override
  Widget build(BuildContext context) =>
      TextButton(onPressed: () => setState(() => _taps++), child: Text('tocchi $_taps'));
}

/// Builds a real [StatefulNavigationShell] via a 2-branch [StatefulShellRoute.indexedStack] — the
/// same construct app_router.dart wires HomeShell into (with 5 branches there), just trimmed to
/// the minimum that still produces the real go_router object HomeShell's constructor requires.
GoRouter _buildTestRouter() {
  return GoRouter(
    initialLocation: '/a',
    routes: [
      StatefulShellRoute.indexedStack(
        builder: (context, state, navigationShell) => HomeShell(navigationShell: navigationShell),
        branches: [
          StatefulShellBranch(
            routes: [GoRoute(path: '/a', builder: (_, _) => const _BranchScreen('A'))],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(path: '/b', builder: (_, _) => const _BranchScreen('B')),
              GoRoute(
                path: AppRoutes.altroCodaSync,
                builder: (_, _) => const Scaffold(body: Text('coda')),
              ),
            ],
          ),
        ],
      ),
    ],
  );
}

class _CountingSiteSync extends Mock implements CantiereTimbraSyncService {
  int runs = 0;

  @override
  Future<void> syncNow({bool manual = false}) async => runs++;
}

void main() {
  setUpAll(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    registerFallbackValue(RequestOptions(path: '/'));
  });

  testWidgets('OfflineSyncBanner is mounted in HomeShell regardless of active tab', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    final dio = MockDio();
    // HomeShell.initState fires an immediate entitlement refresh
    // (initEntitlementRefreshWatcher), which calls this exact endpoint with a narrow
    // `on DioException` catch — an unstubbed mock call would surface as an unhandled Future
    // rejection instead. A benign non-200 response keeps it a clean, silent no-op, matching what
    // an offline device would see.
    when(() => dio.get<Map<String, dynamic>>(any())).thenAnswer(
      (_) async => Response(requestOptions: RequestOptions(path: '/api/Auth/me'), statusCode: 401),
    );

    await tester.pumpWidget(
      ProviderScope(retry: (_, _) => null, 
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          dioProvider.overrideWithValue(dio),
          domainLexiconAsyncProvider.overrideWith((ref) async => const <String, DomainTerm>{}),
          connectivityProvider.overrideWith(() => _FakeConnectivity(false)),
          pendingSyncCountProvider.overrideWith((ref) => Stream.value((pending: 0, failed: 0))),
        ],
        child: MaterialApp.router(
          routerConfig: _buildTestRouter(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('it'),
        ),
      ),
    );
    // First frame mounts HomeShell and fires its postFrameCallback (sync + watcher init).
    await tester.pump();
    // Let the watchers' fire-and-forget Futures (entitlement refresh, reconcilers, queue
    // flushes — all either DB-empty no-ops or internally error-swallowing, see the provider
    // files under lib/data/) resolve before asserting.
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.byType(OfflineSyncBanner), findsOneWidget);
    // Fake connectivity is offline, so the banner should also actually be showing its label —
    // proof it is live-wired to the same provider, not just present-but-inert in the tree, and
    // that it sits in HomeShell's own Stack (above `content`) rather than inside one branch's
    // subtree, since the active branch here ('A') renders none of this itself.
    expect(find.textContaining('Offline'), findsOneWidget);
    expect(find.text('A'), findsOneWidget);

    // Dispose the whole tree so HomeShell.dispose() cancels its 60s reconcile-poll Timer —
    // otherwise flutter_test fails the test over a still-pending Timer.
    await tester.pumpWidget(const SizedBox.shrink());
    for (var i = 0; i < 5; i++) {
      await tester.pump(Duration.zero);
    }
    await db.close();
  });

  testWidgets('site hours on the phone are sent every minute and on resume', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    final dio = MockDio();
    when(() => dio.get<Map<String, dynamic>>(any())).thenAnswer(
      (_) async => Response(requestOptions: RequestOptions(path: '/api/Auth/me'), statusCode: 401),
    );
    final siteSync = _CountingSiteSync();
    await tester.pumpWidget(
      ProviderScope(
        retry: (_, _) => null,
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          dioProvider.overrideWithValue(dio),
          domainLexiconAsyncProvider.overrideWith((ref) async => const <String, DomainTerm>{}),
          connectivityProvider.overrideWith(() => _FakeConnectivity(false)),
          pendingSyncCountProvider.overrideWith((ref) => Stream.value((pending: 0, failed: 0))),
          cantiereTimbraSyncServiceProvider.overrideWithValue(siteSync),
        ],
        child: MaterialApp.router(
          routerConfig: _buildTestRouter(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('it'),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    final atStart = siteSync.runs;

    await tester.pump(const Duration(seconds: 60));
    expect(siteSync.runs, atStart + 1);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    expect(siteSync.runs, atStart + 2);

    await tester.pumpWidget(const SizedBox.shrink());
    for (var i = 0; i < 5; i++) {
      await tester.pump(Duration.zero);
    }
    await db.close();
  });

  /// Regression: on the wide/tablet layout, `nav` used to sit as a bare, unwrapped `Row` child
  /// (no `Expanded`/`Flexible`/size wrapper) — a plain Row child gets the full Scaffold body
  /// height as a loose-but-bounded cross-axis constraint, and `_buildRail`'s own `Center`/`Align`
  /// descendants (the same `RenderPositionedBox` mechanism behind the phone bar's "fills the
  /// whole screen" bug — see bottom_nav_test.dart) expand to fill it, so the rail silently became
  /// full-screen tall too. Now wrapped in `IntrinsicHeight` to force it back to its own natural
  /// (shrink-wrapped) content height.
  testWidgets('AppBottomNav rail stays a compact card on a wide window, does not fill the screen', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1600, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final db = AppDatabase(NativeDatabase.memory());
    final dio = MockDio();
    when(() => dio.get<Map<String, dynamic>>(any())).thenAnswer(
      (_) async => Response(requestOptions: RequestOptions(path: '/api/Auth/me'), statusCode: 401),
    );

    await tester.pumpWidget(
      ProviderScope(retry: (_, _) => null, 
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          dioProvider.overrideWithValue(dio),
          domainLexiconAsyncProvider.overrideWith((ref) async => const <String, DomainTerm>{}),
          connectivityProvider.overrideWith(() => _FakeConnectivity(false)),
          pendingSyncCountProvider.overrideWith((ref) => Stream.value((pending: 0, failed: 0))),
        ],
        child: MaterialApp.router(
          routerConfig: _buildTestRouter(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('it'),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    final height = tester.getSize(find.byType(AppBottomNav)).height;
    expect(
      height,
      lessThan(500),
      reason: 'AppBottomNav rail rendered $height logical px tall on a 1200px-tall window — it '
          'should shrink-wrap its 5 stacked items, not stretch to fill the Scaffold body',
    );

    await tester.pumpWidget(const SizedBox.shrink());
    for (var i = 0; i < 5; i++) {
      await tester.pump(Duration.zero);
    }
    await db.close();
  });

  testWidgets('the banner sits above the tab, keeps its state and opens the queue', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    final dio = MockDio();
    when(() => dio.get<Map<String, dynamic>>(any())).thenAnswer(
      (_) async => Response(requestOptions: RequestOptions(path: '/api/Auth/me'), statusCode: 401),
    );
    final counts = StreamController<PendingSyncCount>();
    final router = _buildTestRouter();
    // A phone: the default 800 wide test window gets the rail, not the bottom bar.
    tester.view.physicalSize = const Size(1170, 2532);
    tester.view.devicePixelRatio = 3;
    tester.view.padding = const FakeViewPadding(top: 90);
    tester.view.viewInsets = const FakeViewPadding(bottom: 600);
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        retry: (_, _) => null,
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          dioProvider.overrideWithValue(dio),
          domainLexiconAsyncProvider.overrideWith((ref) async => const <String, DomainTerm>{}),
          connectivityProvider.overrideWith(() => _FakeConnectivity(true)),
          pendingSyncCountProvider.overrideWith((ref) => counts.stream),
        ],
        child: MaterialApp.router(
          routerConfig: router,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('it'),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    // The shell's Scaffold has already made room for the keyboard: a tab must not do it again.
    expect(handedDown!.viewInsets.bottom, 0);
    tester.view.viewInsets = FakeViewPadding.zero;
    await tester.pump();
    final navHeight = tester.getSize(find.byType(AppBottomNav)).height;
    expect(handedDown!.padding.bottom, greaterThanOrEqualTo(navHeight));
    final topWithout = tester.getTopLeft(find.text('A')).dy;
    await tester.tap(find.text('tocchi 0'));
    await tester.pump();

    counts.add((pending: 0, failed: 3));
    await tester.pump();
    await tester.pump();

    expect(find.text('tocchi 1'), findsOneWidget);
    final banner = tester.getRect(find.byKey(const Key('offlineSyncBannerContainer')));
    final title = tester.getTopLeft(find.text('A')).dy;
    expect(title, greaterThanOrEqualTo(banner.bottom));
    // The status bar inset is taken once, by the banner, not again by the tab under it.
    expect(title, banner.bottom);
    expect(topWithout, 30);
    expect(handedDown!.padding.bottom, greaterThanOrEqualTo(navHeight));

    await tester.tap(find.text('3 da riprovare'));
    await tester.pumpAndSettle();
    expect(find.text('coda'), findsOneWidget);

    // Tapping it again on the queue itself must not stack a second copy.
    await tester.tap(find.text('3 da riprovare'));
    await tester.pumpAndSettle();
    router.pop();
    await tester.pumpAndSettle();
    expect(find.text('coda'), findsNothing);
    expect(find.text('tocchi 1'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    for (var i = 0; i < 5; i++) {
      await tester.pump(Duration.zero);
    }
    unawaited(counts.close());
    await db.close();
  });

  testWidgets('stops that were not used are told on every tab, one by one, until dismissed', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(top: 30);
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    for (final (id, hour) in [('one', 16), ('two', 17)]) {
      await db
          .into(db.cantierePunches)
          .insert(
            CantierePunchesCompanion.insert(
              id: id,
              eventTime: DateTime.utc(2026, 11, 10, hour),
              eventType: 'uscita_visita',
              cantiereId: const Value('c1'),
              isPendingSync: const Value(false),
              overruledEnd: const Value('12:00'),
            ),
          );
    }
    await db
        .into(db.cantieri)
        .insert(
          CantieriCompanion.insert(
            id: 'c1',
            tenantId: 't',
            createdAt: DateTime.utc(2026),
            name: 'Via Roma',
          ),
        );
    final dio = MockDio();
    when(() => dio.get<Map<String, dynamic>>(any())).thenAnswer(
      (_) async => Response(requestOptions: RequestOptions(path: '/api/Auth/me'), statusCode: 401),
    );
    final router = _buildTestRouter();
    await tester.pumpWidget(
      ProviderScope(
        retry: (_, _) => null,
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          dioProvider.overrideWithValue(dio),
          domainLexiconAsyncProvider.overrideWith((ref) async => const <String, DomainTerm>{}),
          connectivityProvider.overrideWith(() => _FakeConnectivity(true)),
          cantiereTimbraSyncServiceProvider.overrideWithValue(_CountingSiteSync()),
        ],
        child: MaterialApp.router(
          routerConfig: router,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('it'),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));

    String says(String time) =>
        'La visita era già chiusa alle 12:00: l\'orario $time non è stato registrato. '
        'Chiedi in ufficio.';
    expect(find.text('Via Roma · 10/11'), findsOneWidget);
    expect(find.text(says('17:00')), findsOneWidget);
    expect(find.text('C\'è un altro avviso.'), findsOneWidget);
    // Not unsent work, and the status bar's space is taken once.
    expect(find.byKey(const Key('offlineSyncBannerContainer')), findsNothing);
    final banner = tester.getRect(find.byKey(const Key('siteStopNoticeBanner')));
    expect(banner.top, 0);
    expect(tester.getTopLeft(find.text('Via Roma · 10/11')).dy, greaterThanOrEqualTo(30));
    expect(tester.getTopLeft(find.text('A')).dy, banner.bottom);

    router.go('/b');
    await tester.pumpAndSettle();
    expect(find.text(says('17:00')), findsOneWidget);

    await tester.tap(find.byKey(const Key('siteStopNoticeDismiss')));
    await tester.pumpAndSettle();
    expect(find.text(says('18:00')), findsOneWidget);
    expect(find.text('C\'è un altro avviso.'), findsNothing);
    await tester.tap(find.byKey(const Key('siteStopNoticeDismiss')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('siteStopNoticeBanner')), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    for (var i = 0; i < 5; i++) {
      await tester.pump(Duration.zero);
    }
    await db.close();
  });
}
