import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/dictation/dictation_service.dart';
import '../../../core/notifications/notification_service.dart';
import '../../../core/i18n/domain_lexicon.dart';
import '../../../core/theme/app_rack.dart';
import '../../../core/widgets/widgets.dart';
import '../../../l10n/app_localizations.dart';
import '../../../data/auth/auth_reconnect_watcher.dart';
import '../../../core/navigation/module_tabs.dart';
import '../../../core/router/app_router.dart' show AppRoutes;
import '../../../data/entitlements/entitlement_providers.dart';
import '../../../data/entitlements/entitlement_repository.dart';
import '../../../data/realtime/realtime_connection.dart';
import '../../../data/realtime/realtime_event_router.dart';
import '../../../data/sync/connectivity_provider.dart';
import '../../../data/sync/sync_service.dart';
import '../../../data/tickets/ticket_attachment_upload_queue_watcher.dart';
import '../../../data/tickets/ticket_creation_queue_watcher.dart';
import '../../../data/timbratura/cantiere_timbra_sync_service.dart'
    show cantiereTimbraSyncServiceProvider;
import '../../../data/timbratura/cantiere_timbra_sync_watcher.dart';
import '../../../data/timbratura/cantiere_work_log_reconcile_watcher.dart';
import '../../../data/timbratura/cantiere_work_log_reconciler.dart';
import '../../../data/magazzino/ddt_upload_queue_watcher.dart';
import '../../../data/sync/submission_queue_watcher.dart';
import '../../../data/timbratura/ticket_timer_sync_watcher.dart';
import '../../../data/timbratura/timbra_notice.dart';
import '../../../data/timbratura/timbra_sync_watcher.dart';
import '../../../data/timbratura/work_log_reconcile_watcher.dart';
import '../../../data/timbratura/work_log_refresh_coordinator.dart';
import '../../../features/altro/notifiche_provider.dart';
import '../../../features/timbra/site_stop_notice_banner.dart';

/// The main app shell with the 5-tab floating-pill bottom navigation.
///
/// Hosts: Dashboard / Ticket / Cantieri / Calendario / Altro.
/// Uses [StatefulNavigationShell] to preserve each branch's state.
///
/// Sync triggers:
/// - On first mount (post-login): calls [SyncNotifier.performSync].
/// - On app foreground resume: calls [SyncNotifier.performSync].
/// - On reconnect, and every 60s while foregrounded: same call, added alongside the worklog
///   reconcilers below so a rapportino status change (e.g. an office rejection —
///   SyncService's `submittedReports` upsert) surfaces without waiting for the next resume.
///
/// Worklog reconciliation triggers (see work_log_reconciler.dart for why this exists — in short,
/// the same account clocking out on the web must not leave mobile showing "on shift" forever).
/// [CantiereWorkLogReconciler] gets the identical treatment for the cantiere (worksite) session:
/// - On first mount and on reconnect: see [initWorkLogReconcileWatcher] /
///   [initCantiereWorkLogReconcileWatcher].
/// - On app foreground resume: both reconcile immediately.
/// - Every 60s while foregrounded: matches the dashboard's activeTrackersProvider poll cadence.
///   Cancelled while backgrounded — this is a foreground fallback, not a background service.
///
/// Cantiere timbra also gets the personal-timbra offline push treatment: [initTimbraSyncWatcher] /
/// [initCantiereTimbraSyncWatcher] push locally-queued punches as soon as connectivity allows.
///
/// Realtime: [initRealtimeEventWatcher] opens the one persistent SignalR connection for this
/// shell's lifetime and routes each pushed event to the existing provider(s)/sync it should
/// trigger — see realtime_event_router.dart. Best-effort: a device that never connects, or loses
/// the connection, keeps working exactly as it does today via the triggers above. On every
/// foreground resume (not just an offline→online transition — see `didChangeAppLifecycleState`)
/// this also forces [RealtimeConnection.reconnect], since the SignalR client's own
/// automatic-reconnect gives up permanently after a fixed retry window shorter than a typical
/// backgrounding.
class HomeShell extends ConsumerStatefulWidget {
  const HomeShell({super.key, required this.navigationShell});

  final StatefulNavigationShell navigationShell;

  @override
  ConsumerState<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends ConsumerState<HomeShell>
    with WidgetsBindingObserver {
  Timer? _reconcilePoll;

  // Cancel functions for every connectivityProvider.onReconnect() registration made below. A
  // forced sign-out (AuthInterceptor → the shared `SessionEnder`) sends the router to /login and
  // back, disposing and recreating this whole widget — connectivityProvider itself is never
  // disposed across that cycle. Without unregistering here, each remount left the previous mount's
  // closures (closing over an already-disposed `ref`) in the listener list forever, and the next
  // reconnect threw "Cannot use ref after the widget was disposed" on those stale entries.
  final List<VoidCallback> _reconnectUnsubs = [];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // Trigger initial sync post-login.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(syncProvider.notifier).performSync();
      _reconnectUnsubs.add(initTimbraSyncWatcher(ref));
      // Offline-first cantiere (worksite) timbratura — same push-on-reconnect pattern as
      // personal attendance. See cantiere_timbra_sync_service.dart.
      _reconnectUnsubs.add(initCantiereTimbraSyncWatcher(ref));
      // Ticket timers recorded offline (features/ticket/ticket_detail_screen.dart) — same
      // push-on-reconnect treatment, because those hours are what the customer is billed from.
      _reconnectUnsubs.add(initTicketTimerSyncWatcher(ref));
      // Offline-created tickets are queued locally (see
      // features/ticket/new_ticket_form_screen.dart); this flushes the
      // ones that are safe to auto-retry as soon as connectivity returns.
      _reconnectUnsubs.add(initTicketCreationQueueWatcher(ref));
      // Same push-on-reconnect treatment for a photo/file picked from ticket detail's Allegati
      // tab while offline (features/ticket/ticket_detail_screen.dart).
      _reconnectUnsubs.add(initTicketAttachmentUploadQueueWatcher(ref));
      // DDT d'ingresso captured offline (EPIC 25 D-2): same push-on-reconnect treatment; retries
      // reuse the device clientId so a resend is deduplicated server-side.
      _reconnectUnsubs.add(initDdtUploadQueueWatcher(ref));
      // A rapportino submitted with no signal is queued (SubmissionQueue) and correctly kept as
      // retryable rather than lost — but nothing ever retried it automatically until this watcher
      // was wired up. Every other offline-write queue in this app (tickets, attachments, timbra,
      // cantiere timbra) gets this same reconnect-triggered flush; this was the one missing.
      _reconnectUnsubs.add(initSubmissionQueueWatcher(ref));
      // Retries the OIDC token refresh as soon as connectivity returns —
      // matters most right after a cold start on no signal, where auth
      // falls back to a cached, signed-in-but-offline identity (see
      // ZitadelAuthRepository._restore).
      _reconnectUnsubs.add(initAuthReconnectWatcher(ref));
      // Which modules this tenant actually bought. The whole entitlement layer — repository,
      // service, Drift table, tests — existed and was never started from anywhere, so the cache was
      // permanently empty and the Altro hub offered every office module to every technician
      // regardless. The server refused them on arrival, which is the wrong place to find out.
      _reconnectUnsubs.add(initEntitlementRefreshWatcher(ref));
      // Corrects local "on shift" state when the same account clocked out elsewhere (web).
      // See work_log_reconciler.dart.
      _reconnectUnsubs.add(initWorkLogReconcileWatcher(ref));
      // Same correction, for the cantiere (worksite) session. See
      // cantiere_work_log_reconciler.dart.
      _reconnectUnsubs.add(initCantiereWorkLogReconcileWatcher(ref));
      // One persistent SignalR connection for the lifetime of this shell, routing each pushed
      // event (ticket worklog started/stopped, ticket updated, cantiere status changed,
      // rapportino submitted) to the existing provider(s) it should refresh — never a new data
      // path. See realtime_event_router.dart's own doc comment for why this is best-effort and
      // never blocks anything else here.
      _reconnectUnsubs.add(initRealtimeEventWatcher(ref));
      // General sync already carries a submitted rapportino's server-side lifecycle back to the
      // device (SyncService's `submittedReports` upsert) — including an office rejection — but
      // until now it only ever ran on first mount and app-foreground resume (below). A
      // technician staring at a rapportino they just fixed offline, who then regains signal
      // without backgrounding the app, would not see a rejection until they happened to resume
      // it. Reconnect + the same 60s foreground poll the two worklog reconcilers already use
      // close that gap, matching their cadence exactly rather than inventing a third pattern.
      _reconnectUnsubs.add(
        ref.read(connectivityProvider.notifier).onReconnect(() {
          ref.read(syncProvider.notifier).performSync();
        }),
      );
      _startReconcilePoll();
    });
  }

  @override
  void dispose() {
    for (final unsub in _reconnectUnsubs) {
      unsub();
    }
    _reconcilePoll?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// Starts (or restarts) the 60s foreground reconciliation poll.
  ///
  /// Runs unconditionally. Impostazioni → "Modalità offline" deliberately does NOT gate it (owner
  /// decision D7): freshness is the app's promise, not a background convenience the technician can
  /// switch off — a user who turns offline mode on is asking the app to stop working around the
  /// network, and the poll is exactly what makes it work when the network is there. The setting
  /// gates speculative downloads only; see [offlineModeProvider].
  void _startReconcilePoll() {
    _reconcilePoll?.cancel();
    _reconcilePoll = Timer.periodic(const Duration(seconds: 60), (_) {
      ref.read(workLogRefreshCoordinatorProvider).refreshNow();
      // Site hours still on the phone go out by themselves: a request can fail without the phone
      // ever losing its network, and then no reconnect comes to try again.
      ref.read(cantiereTimbraSyncServiceProvider).syncNow();
      ref.read(cantiereWorkLogReconcilerProvider).reconcile();
      ref.read(syncProvider.notifier).performSync();
    });
  }

  /// Called on every app lifecycle transition.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // Unconditional, like the poll above and for the same reason (D7): coming back to the app is
      // the moment the technician expects current data, so the "Modalità offline" setting must not
      // be the thing that shows them a stale board.
      ref.read(syncProvider.notifier).performSync();
      ref.read(workLogRefreshCoordinatorProvider).refreshNow();
      ref.read(cantiereTimbraSyncServiceProvider).syncNow();
      ref.read(cantiereWorkLogReconcilerProvider).reconcile();
      // The tenant's timbratura mode (and modules, seat type) are decided by the office, not this
      // device: an admin switching the tenant to QrOnly, or overriding this user, produced a phone
      // that kept offering a button punch the server then refused — the cache was only ever
      // refreshed at app start and on reconnect, and a device that never lost signal never
      // reconnects. Resume is the moment the answer may have changed.
      unawaited(refreshEntitlements(ref));
      // A rapportino whose send failed for a transient reason (or was queued offline) is
      // retried on resume too — reconnect alone misses a device that never lost its interface.
      // Deliberately outside the background-sync gate: this is the technician's own record.
      flushSubmissionQueue(ref);
      // connectivityProvider.onReconnect (wired in initRealtimeEventWatcher) only fires on an
      // offline→online transition — it does NOT fire when the app is simply backgrounded past
      // the SignalR client's automatic-reconnect retry window (~42s) on a device that never lost
      // its network interface, which is the common case for this app. Forcing a fresh attempt on
      // every resume closes that gap regardless of what connectivity did while backgrounded.
      ref.read(realtimeConnectionProvider).reconnect();
      // The unread badge otherwise only updated on cold start, an explicit visit to Notifiche, or
      // a push arriving while foregrounded — backgrounding the app and bringing it back left it
      // stale until one of those happened to occur.
      ref.read(notificheProvider.notifier).refresh();
      // Dictation capability is cached for the process (`dictationCapabilityProvider`), and the one
      // way it can become available mid-run is the technician leaving the app to install or enable
      // an on-device speech pack in the system settings and coming back. Without this, the dictate
      // buttons stay hidden until the app is restarted — the exact "it says the microphone is
      // unavailable, so I installed the language pack, and nothing changed" complaint. It costs the
      // handful of platform-channel calls `capability()` makes, once per resume;
      // `AsyncValue.when`'s default `skipLoadingOnRefresh` keeps the dependents on the previous
      // answer while it re-resolves, so nothing flickers.
      ref.invalidate(dictationCapabilityProvider);
      // Permission granted in the phone's Settings while backgrounded, or an APNs token that was
      // late: register the device now rather than at the next cold start. Never prompts.
      if (NotificationService.isAvailable) {
        unawaited(NotificationService.instance.onAppResumed());
      }
      _startReconcilePoll();
    } else {
      // Backgrounded (paused/inactive/hidden): stop the foreground fallback poll. This is
      // deliberately not a background service — reconciliation resumes on the next foreground.
      _reconcilePoll?.cancel();
    }
  }

  void _openSyncQueue() {
    final router = GoRouter.of(context);
    if (router.state.uri.path == AppRoutes.altroCodaSync) return;
    router.push(AppRoutes.altroCodaSync);
  }

  void _onDestinationSelected(int index) {
    widget.navigationShell.goBranch(
      index,
      // Return to the initial location when re-tapping the active tab.
      initialLocation: index == widget.navigationShell.currentIndex,
    );
  }

  @override
  Widget build(BuildContext context) {
    // A tap on a shift started elsewhere was dropped/refused by the background sync (see
    // timbra_sync_service.dart): the technician must be told, not left guessing.
    ref.listen<TimbraNotice?>(timbraNoticeProvider, (prev, next) {
      if (next != null)
        showAppToast(context, message: next.message, tone: ToastTone.error);
    });

    // Rack is a passthrough now (see its own doc comment) — kept only so this one call site
    // needs no change from when it painted the van-racking rail behind every tab.
    final content = Rack(
      bottom: AppRack.navBarHeight,
      child: widget.navigationShell,
    );
    final l10n = AppLocalizations.of(context)!;
    final domain = ref.watch(domainLexiconProvider);
    final cachedEntitlement = ref.watch(cachedEntitlementProvider).value;
    final tabs = visibleModuleTabs(
      (module) => moduleIsOffered(module, cachedEntitlement),
    );
    final currentIndex = tabPositionForBranch(
      tabs,
      widget.navigationShell.currentIndex,
    );

    // The branch currently mounted is no longer offered (entitlement changed while the tab was
    // open): move to Dashboard rather than leaving the user on a tab that is not in the bar.
    if (!tabs.any((tab) => tab.branchIndex == widget.navigationShell.currentIndex)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.navigationShell.goBranch(0);
      });
    }

    final nav = AppBottomNav(
      currentIndex: currentIndex,
      onTap: (position) => _onDestinationSelected(tabs[position].branchIndex),
      items: [
        for (final tab in tabs)
          switch (tab.id) {
            'reports' => AppBottomNavItem(
                icon: AppBottomNavIcons.reports,
                label: l10n.navReports,
              ),
            'cantieri' => AppBottomNavItem(
                icon: AppBottomNavIcons.cantieri,
                label: l10n.navCantieri(domain.cantieri),
              ),
            'calendario' => AppBottomNavItem(
                icon: AppBottomNavIcons.calendario,
                label: l10n.navCalendario,
              ),
            'altro' => AppBottomNavItem(
                icon: AppBottomNavIcons.altro,
                label: l10n.navAltro,
              ),
            _ => AppBottomNavItem(
                icon: AppBottomNavIcons.dashboard,
                label: l10n.navDashboard,
              ),
          },
      ],
    );

    // ≥AppBottomNav.wideBreakpoint (tablet/expanded window): AppBottomNav itself switches to a
    // vertical rail shape at this same width (see its own doc comment on `_buildRail`), and a
    // vertical rail placed in `Scaffold.bottomNavigationBar` would still render at the bottom of
    // the screen regardless — that slot only ever puts a widget along the bottom edge. Laying it
    // out beside the content in a `Row` instead is the minimal restructuring that actually lets it
    // sit at the side.
    // In the layout, not over it: a banner is tappable and must not cover a header. The tree
    // keeps the same shape whether or not it shows, so the tabs keep their state.
    final offlineShown = offlineSyncBannerState(ref) != null;
    final bannerShown = siteStopNoticeShown(ref) || offlineShown;
    final body = Column(
      children: [
        OfflineSyncBanner(onTap: _openSyncQueue),
        SiteStopNoticeBanner(atTop: !offlineShown),
        Expanded(
          // A context below the Scaffold: the outer one would hand the tabs back the nav bar's
          // and keyboard's space that the Scaffold has already dealt with.
          child: Builder(
            builder: (context) => MediaQuery.removePadding(
              context: context,
              removeTop: bannerShown,
              child: content,
            ),
          ),
        ),
      ],
    );

    if (MediaQuery.sizeOf(context).width >= AppBottomNav.wideBreakpoint) {
      return Scaffold(
        body: Row(
          children: [
            nav,
            Expanded(child: body),
          ],
        ),
      );
    }

    return Scaffold(
      body: body,
      // Extend body behind the floating pill so the hero/content scrolls under it.
      extendBody: true,
      bottomNavigationBar: nav,
    );
  }
}
