import 'package:flutter/material.dart';

import '../../core/theme/app_rack.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:tasktap_mobile/core/icons/app_lucide_icons.dart';

import '../../core/config/app_info_provider.dart';
import '../../core/location/location_service.dart';
import '../../core/dictation/dictation_service.dart';
import '../../core/notifications/notification_service.dart';
import '../../core/router/app_router.dart';
import '../../core/time/last_sync_label.dart';
import '../../core/widgets/widgets.dart';
import '../../data/sync/sync_service.dart' show lastSyncProvider;
import '../../presentation/providers/auth_providers.dart';
import 'biometric_setup.dart';
import 'identity_portal.dart';
import 'impostazioni_provider.dart';
import 'logout_action.dart';

import 'package:tasktap_mobile/core/theme/app_palette.dart';
import 'package:tasktap_mobile/core/theme/app_spacing.dart';
import 'package:tasktap_mobile/core/theme/app_text_styles.dart';

// ══════════════════════════════════════════════════════════════════════════════
// ImpostazioniScreen
// ══════════════════════════════════════════════════════════════════════════════

/// Impostazioni screen — P4 spec.
///
/// Sections: profilo card → Notifiche → App → Account → Sistema → version.
class ImpostazioniScreen extends ConsumerWidget {
  const ImpostazioniScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(currentUserProvider);
    final settings = ref.watch(impostazioniProvider);
    final notifier = ref.read(impostazioniProvider.notifier);
    final tenantGpsEnabled = ref.watch(tenantGpsEnabledProvider);
    final appInfoAsync = ref.watch(appInfoProvider);

    final displayName = user?.displayName ?? user?.email ?? '';

    return Scaffold(
      backgroundColor: context.colors.bg2,
      body: SafeArea(
        child: CustomScrollView(
          slivers: [
            SliverToBoxAdapter(
              child: ScreenHeader(title: 'Impostazioni', showBack: true),
            ),

            // ── Profile card ───────────────────────────────────────────────
            SliverToBoxAdapter(
              child: _ProfileCard(displayName: displayName, email: user?.email),
            ),

            // ── Notifiche — canali ────────────────────────────────────────
            const SliverToBoxAdapter(
              child: _SettingsSectionTitle(title: 'Notifiche'),
            ),
            SliverToBoxAdapter(
              child: _SettingsGroup(
                children: [
                  // The OS prompt now happens here, at the moment the technician asks for
                  // notifications, and only after a sheet has said what will be sent. It used to
                  // fire during `runTaskTapApp()` — the first thing on screen at first launch,
                  // before any context existed to judge it by.
                  _ToggleRow(
                    icon: LucideIcons.bell,
                    title: 'Notifiche push',
                    subtitle: 'Ricevi avvisi in tempo reale',
                    value: settings.pushAbilitate,
                    onChanged: (_) =>
                        _togglePush(context, settings.pushAbilitate, notifier),
                  ),
                  _ToggleRow(
                    icon: LucideIcons.mail,
                    title: 'Email',
                    subtitle: 'Ricevi notifiche via email',
                    value: settings.notificheEmail,
                    onChanged: (_) => notifier.toggle(key: 'notificheEmail'),
                  ),
                  _ToggleRow(
                    icon: LucideIcons.inbox,
                    title: 'Notifiche in app',
                    subtitle: 'Mostra gli avvisi nell\'elenco notifiche',
                    value: settings.notificheInApp,
                    onChanged: (_) => notifier.toggle(key: 'notificheInApp'),
                    showDivider: false,
                  ),
                ],
              ),
            ),

            // ── Notifiche — categorie ─────────────────────────────────────
            const SliverToBoxAdapter(
              child: _SettingsSectionTitle(title: 'Notifiche attive'),
            ),
            SliverToBoxAdapter(
              child: _SettingsGroup(
                children: [
                  _ToggleRow(
                    icon: LucideIcons.clipboardList,
                    title: 'Interventi',
                    subtitle: 'Nuovi interventi assegnati',
                    value: settings.notificheInterventi,
                    onChanged: (_) =>
                        notifier.toggle(key: 'notificheInterventi'),
                  ),
                  _ToggleRow(
                    icon: LucideIcons.alertTriangle,
                    title: 'Ticket in ritardo',
                    subtitle: 'Avviso quando un ticket supera la scadenza',
                    value: settings.notificheTicketRitardo,
                    onChanged: (_) =>
                        notifier.toggle(key: 'notificheTicketRitardo'),
                  ),
                  _ToggleRow(
                    icon: LucideIcons.calendar,
                    title: 'Pianificazione',
                    subtitle: 'Promemoria e cambi di programmazione',
                    value: settings.notifichePianificazione,
                    onChanged: (_) =>
                        notifier.toggle(key: 'notifichePianificazione'),
                  ),
                  _ToggleRow(
                    icon: LucideIcons.shieldCheck,
                    title: 'Licenza e abbonamento',
                    subtitle: 'Scadenze di licenza e abbonamento',
                    value: settings.notificheLicenza,
                    onChanged: (_) => notifier.toggle(key: 'notificheLicenza'),
                  ),
                  _ToggleRow(
                    icon: LucideIcons.clock,
                    title: 'Ore e presenze',
                    subtitle: 'Invio e approvazione di ore e presenze',
                    value: settings.notificheOrePresenze,
                    onChanged: (_) =>
                        notifier.toggle(key: 'notificheOrePresenze'),
                  ),
                  _ToggleRow(
                    icon: LucideIcons.fileText,
                    title: 'Rapporti di intervento',
                    subtitle: 'Aggiornamenti sui rapporti di intervento',
                    value: settings.notificheRapportini,
                    onChanged: (_) =>
                        notifier.toggle(key: 'notificheRapportini'),
                  ),
                  _ToggleRow(
                    icon: LucideIcons.atSign,
                    title: 'Menzioni',
                    subtitle: 'Quando vieni menzionato in un commento',
                    value: settings.notificheMenzioni,
                    onChanged: (_) => notifier.toggle(key: 'notificheMenzioni'),
                    showDivider: false,
                  ),
                ],
              ),
            ),

            // ── Notifiche — per tipo ──────────────────────────────────────
            //
            // The switches above are families; this opens one switch per event. Hidden unless the
            // user holds `sistema.notification.read` (the route is guarded by the same capability).
            SliverToBoxAdapter(
              child: CapabilityGate(
                capability: 'sistema.notification.read',
                child: Padding(
                  padding: const EdgeInsets.only(top: AppSpacing.md),
                  child: _SettingsGroup(
                    children: [
                      _LinkRow(
                        icon: LucideIcons.bell,
                        title: 'Preferenze notifiche',
                        subtitle: 'Scegli quali avvisi ricevere, uno per uno',
                        onTap: () =>
                            context.push(AppRoutes.altroPreferenzeNotifiche),
                        showDivider: false,
                      ),
                    ],
                  ),
                ),
              ),
            ),

            // ── App ───────────────────────────────────────────────────────
            const SliverToBoxAdapter(
              child: _SettingsSectionTitle(title: 'App'),
            ),
            SliverToBoxAdapter(
              child: _SettingsGroup(
                children: [
                  // Bound in main.dart to offlineModeProvider. What it gates changed with owner
                  // decision D7: it no longer stops background sync (freshness must never be
                  // switchable off — a technician with the toggle on still gets current data the
                  // moment the phone has signal), it only stops the speculative download of
                  // attachments nobody has opened yet. The subtitle says what it now does; the
                  // old one promised a behaviour that is deliberately gone.
                  _ToggleRow(
                    icon: LucideIcons.wifiOff,
                    title: 'Modalità offline',
                    subtitle: 'Risparmia dati: nessun download anticipato',
                    value: settings.syncOffline,
                    onChanged: (_) => notifier.toggle(key: 'syncOffline'),
                  ),
                  _ToggleRow(
                    icon: LucideIcons.mapPin,
                    title: 'Geolocalizzazione',
                    subtitle: tenantGpsEnabled
                        ? 'Registra la posizione a inizio e fine cantiere'
                        : "Disattivata dall'azienda",
                    value: tenantGpsEnabled && settings.geoLocazione,
                    enabled: tenantGpsEnabled,
                    onChanged: (_) => notifier.toggle(key: 'geoLocazione'),
                  ),
                  _ToggleRow(
                    icon: LucideIcons.moon,
                    title: 'Tema scuro',
                    subtitle: 'Interfaccia scura',
                    value: settings.temaScuro,
                    onChanged: (_) => notifier.toggle(key: 'temaScuro'),
                    showDivider: false,
                  ),
                ],
              ),
            ),

            const SliverToBoxAdapter(child: _GpsNotice()),

            // ── Account ───────────────────────────────────────────────────
            const SliverToBoxAdapter(
              child: _SettingsSectionTitle(title: 'Account'),
            ),
            SliverToBoxAdapter(
              child: _SettingsGroup(
                children: [
                  _ToggleRow(
                    icon: LucideIcons.fingerprint,
                    title: 'Autenticazione biometrica',
                    subtitle: 'Richiedi impronta o Face ID all\'apertura',
                    value: settings.autenticazioneBiometrica,
                    onChanged: (_) => _toggleBiometrics(context, ref, settings),
                    showDivider: false,
                  ),
                ],
              ),
            ),

            // ── Passkey e account ─────────────────────────────────────────
            //
            // Passkeys and the account are managed at the identity service, in the browser: the
            // app has no passkey list/register/delete of its own (see identity_portal.dart).
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.only(top: AppSpacing.md),
                child: _SettingsGroup(
                  children: [
                    _LinkRow(
                      icon: LucideIcons.fingerprint,
                      title: 'Gestisci passkey e account',
                      subtitle: 'Si apre nel browser',
                      showDivider: false,
                      onTap: () async {
                        final opened = await openIdentityPortalFrom(ref);
                        if (!opened && context.mounted) {
                          showAppToast(
                            context,
                            message: 'Impossibile aprire il browser. Riprova tra poco.',
                            tone: ToastTone.warning,
                          );
                        }
                      },
                    ),
                  ],
                ),
              ),
            ),

            // ── Privacy ───────────────────────────────────────────────────
            //
            // A real gap the Vetro mockup called for: a Privacy entry point from Impostazioni.
            // "I miei dati" already covers identity/categories/consents/rights on one combined
            // screen (see i_miei_dati_screen.dart's own header comment) — one row here, not the
            // mockup's separate "Esporta"/"Consensi" pair, since both would point at the same
            // real screen.
            const SliverToBoxAdapter(
              child: _SettingsSectionTitle(title: 'Privacy'),
            ),
            SliverToBoxAdapter(
              child: _SettingsGroup(
                children: [
                  _LinkRow(
                    icon: LucideIcons.shieldCheck,
                    title: 'I miei dati',
                    subtitle: 'Cosa registra l\'azienda su di te',
                    onTap: () => context.push(AppRoutes.altroIMieiDati),
                    showDivider: false,
                  ),
                ],
              ),
            ),

            // ── Dettatura ─────────────────────────────────────────────────
            //
            // A readout, not a switch. Whether dictation works is decided by the handset — an
            // on-device recogniser, the Italian language pack, microphone permission — and none
            // of that is something the app can turn on. What it can do is say which part is
            // missing, so a technician who cannot find the microphone gets an answer instead of
            // filing a bug, and so a fleet can be checked without instrumenting a build.
            const SliverToBoxAdapter(
              child: _SettingsSectionTitle(title: 'Dettatura'),
            ),
            const SliverToBoxAdapter(
              child: _SettingsGroup(children: [_DictationDiagnosticsRow()]),
            ),

            // ── Sistema ───────────────────────────────────────────────────
            const SliverToBoxAdapter(
              child: _SettingsSectionTitle(title: 'Sistema'),
            ),
            SliverToBoxAdapter(
              child: _SettingsGroup(
                children: [
                  _LastSyncRow(),
                  _LinkRow(
                    icon: LucideIcons.clock,
                    title: 'Coda di sincronizzazione',
                    subtitle: 'Tutto ciò che non è ancora stato inviato: controlla e riprova',
                    onTap: () => context.push(AppRoutes.altroCodaSync),
                  ),
                  _LinkRow(
                    icon: LucideIcons.fileText,
                    title: 'Diagnostica',
                    subtitle: 'Log dell\'app da copiare o condividere per segnalare un problema',
                    onTap: () => context.push(AppRoutes.altroDiagnostica),
                  ),
                  _LogoutSettingRow(ref: ref),
                ],
              ),
            ),

            // ── Version footer ─────────────────────────────────────────────
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.pagePadding,
                  AppSpacing.xxl,
                  AppSpacing.pagePadding,
                  0,
                ),
                child: Center(
                  child: appInfoAsync.when(
                    loading: () => const SizedBox.shrink(),
                    error: (_, _) => const SizedBox.shrink(),
                    data: (info) => Text(
                      'TaskTap v${info.displayVersion}',
                      style: TextStyle(
                        fontFamily: 'Archivo',
                        fontSize: 11,
                        color: context.colors.inkDisabled,
                      ),
                    ),
                  ),
                ),
              ),
            ),

            SliverPadding(
              padding: EdgeInsets.only(bottom: context.navClearance),
            ),
          ],
        ),
      ),
    );
  }

  /// Turning push on is the moment to ask the OS — and the moment to say why first.
  ///
  /// Turning it *off* asks nothing: an OS permission the technician granted once is theirs to keep,
  /// and revoking the app's own setting is not a reason to touch it.
  ///
  /// A denial reverts the switch rather than leaving it on. A control that reports a state the
  /// system will not honour is the same defect as the biometric toggle below, and the same defect
  /// as a settings switch wired to nothing: it tells the technician they will be notified when they
  /// will not be.
  Future<void> _togglePush(
    BuildContext context,
    bool currentlyOn,
    ImpostazioniNotifier notifier,
  ) async {
    if (currentlyOn) {
      notifier.toggle(key: 'pushAbilitate');
      return;
    }

    if (!NotificationService.isAvailable) {
      // Firebase never initialised — an explicitly supported degraded path. Say so instead of
      // flipping a switch that cannot deliver anything.
      //
      // The recorded cause is appended when there is one. Without it this message is a dead end on
      // a handset with no attached console, which is every TestFlight install: a Firebase config
      // error, a bootstrap timeout and a failed APNs token fetch all land here reading identically.
      final reason = NotificationService.lastError;
      showAppToast(
        context,
        message: reason == null
            ? 'Le notifiche non sono disponibili su questo dispositivo.'
            : 'Le notifiche non sono disponibili su questo dispositivo.\n$reason',
        tone: ToastTone.warning,
      );
      return;
    }

    final service = NotificationService.instance;

    // Already granted in a previous run: no OS dialog, just honour the switch. Otherwise the
    // system permission dialog is the only ask (no in-app pre-prompt).
    if (!await service.hasPermission()) {
      if (!await service.ensurePermission()) {
        if (!context.mounted) return;
        showAppToast(
          context,
          message:
              'Le notifiche restano bloccate dal sistema. Puoi consentirle dalle impostazioni '
              'del telefono.',
          tone: ToastTone.warning,
        );
        return;
      }
    }

    notifier.toggle(key: 'pushAbilitate');
  }
}

/// Turn the biometric lock on only if this device can actually honour it.
///
/// The toggle used to flip a bool unconditionally, with no biometrics package in the project at
/// all — a technician could switch it on and believe the data on their phone was protected. Two
/// things have to be true before it may go on: the hardware exists with something enrolled, and
/// the technician can pass the prompt right now. Enabling a lock nobody can open is its own
/// failure mode.
Future<void> _toggleBiometrics(
  BuildContext context,
  WidgetRef ref,
  ImpostazioniState settings,
) async {
  final notifier = ref.read(impostazioniProvider.notifier);

  // Turning it off needs no ceremony: the user is already past the lock.
  if (settings.autenticazioneBiometrica) {
    notifier.toggle(key: 'autenticazioneBiometrica');
    return;
  }

  await enableBiometricLock(context, ref);
}

// ══════════════════════════════════════════════════════════════════════════════
// Profile Card
// ══════════════════════════════════════════════════════════════════════════════

class _ProfileCard extends StatelessWidget {
  const _ProfileCard({required this.displayName, this.email});

  final String displayName;
  final String? email;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.pagePadding),
      child: AppCard(
        child: Row(
          children: [
            AppAvatar(
              name: displayName.isNotEmpty ? displayName : (email ?? '?'),
              size: 48,
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    displayName.isNotEmpty ? displayName : (email ?? '—'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontFamily: 'Archivo Narrow',
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: context.colors.ink,
                    ),
                  ),
                  if (displayName.isNotEmpty && email != null)
                    Text(
                      email!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontFamily: 'Archivo',
                        fontSize: 12,
                        color: context.colors.inkMuted,
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ══════════════════════════════════════════════════════════════════════════════
// Section title
// ══════════════════════════════════════════════════════════════════════════════

class _SettingsSectionTitle extends StatelessWidget {
  const _SettingsSectionTitle({required this.title});
  final String title;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.pagePadding,
        AppSpacing.lg,
        AppSpacing.pagePadding,
        AppSpacing.sm,
      ),
      child: Text(
        title.toUpperCase(),
        style: TextStyle(
          fontFamily: 'Archivo',
          fontSize: 10,
          fontWeight: FontWeight.w700,
          color: context.colors.inkMuted,
          letterSpacing: 0.8,
        ),
      ),
    );
  }
}

// ══════════════════════════════════════════════════════════════════════════════
// Settings group card
// ══════════════════════════════════════════════════════════════════════════════

class _SettingsGroup extends StatelessWidget {
  const _SettingsGroup({required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.pagePadding),
      child: AppCard(
        padding: EdgeInsets.zero,
        child: Column(children: children),
      ),
    );
  }
}

// ══════════════════════════════════════════════════════════════════════════════
// Toggle row
// ══════════════════════════════════════════════════════════════════════════════

class _ToggleRow extends StatelessWidget {
  const _ToggleRow({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onChanged,
    this.enabled = true,
    this.showDivider = true,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;
  final bool enabled;
  final bool showDivider;

  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: const BoxConstraints(minHeight: 56),
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.base,
        vertical: 10,
      ),
      decoration: BoxDecoration(
        border: showDivider
            ? Border(bottom: BorderSide(color: context.colors.borderLight))
            : null,
      ),
      child: Row(
        children: [
          RowIconTile(icon: icon, size: 34, iconSize: 17),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  style: AppTextStyles.titleMedium.copyWith(
                    color: context.colors.ink,
                  ),
                ),
                Text(
                  subtitle,
                  style: TextStyle(
                    fontFamily: 'Archivo',
                    fontSize: 11,
                    color: context.colors.inkMuted,
                  ),
                ),
              ],
            ),
          ),
          AppToggle(value: value, onChanged: onChanged),
        ],
      ),
    );
  }
}

// ══════════════════════════════════════════════════════════════════════════════
// Link row — same shape as _ToggleRow, navigates instead of toggling.
// ══════════════════════════════════════════════════════════════════════════════

class _LinkRow extends StatelessWidget {
  const _LinkRow({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.showDivider = true,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;
  final bool showDivider;

  @override
  Widget build(BuildContext context) {
    return AppTappable(
      onTap: onTap,
      child: Container(
        constraints: const BoxConstraints(minHeight: 56),
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.base,
          vertical: 10,
        ),
        decoration: BoxDecoration(
          border: showDivider
              ? Border(bottom: BorderSide(color: context.colors.borderLight))
              : null,
        ),
        child: Row(
          children: [
            RowIconTile(icon: icon, size: 34, iconSize: 17),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    title,
                    style: AppTextStyles.titleMedium.copyWith(
                      color: context.colors.ink,
                    ),
                  ),
                  Text(
                    subtitle,
                    style: TextStyle(
                      fontFamily: 'Archivo',
                      fontSize: 11,
                      color: context.colors.inkMuted,
                    ),
                  ),
                ],
              ),
            ),
            Icon(
              LucideIcons.chevronRight,
              size: 16,
              color: context.colors.inkMuted,
            ),
          ],
        ),
      ),
    );
  }
}

// ══════════════════════════════════════════════════════════════════════════════
// Last sync row
// ══════════════════════════════════════════════════════════════════════════════

/// When this phone last refreshed what it shows. Read-only, and deliberately so: a sync is a
/// consequence of being online, not a preference, and nothing here lets the technician start one
/// that the background poll would not start anyway.
///
/// It exists because "is this current?" was previously answerable only by remembering. A
/// technician looking at a ticket list in a basement has no other way to tell whether they are
/// seeing this morning's office edits or last week's.
class _LastSyncRow extends ConsumerWidget {
  const _LastSyncRow();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lastSync = ref.watch(lastSyncProvider);

    return ListRow(
      leading: RowIconTile(icon: LucideIcons.refreshCw, size: 34, iconSize: 17),
      title: 'Ultima sincronizzazione',
      subtitle: lastSync.when(
        // No spinner: it resolves from one local row, so this is a frame or two, and a spinner
        // that flashes on every open reads as work happening when none is.
        loading: () => '…',
        error: (_, _) => 'Non disponibile',
        data: (value) => formatLastSyncLabel(value),
      ),
      showDivider: true,
    );
  }
}

// ══════════════════════════════════════════════════════════════════════════════
// Logout row
// ══════════════════════════════════════════════════════════════════════════════

class _LogoutSettingRow extends StatelessWidget {
  const _LogoutSettingRow({required this.ref});
  final WidgetRef ref;

  @override
  Widget build(BuildContext context) {
    return ListRow(
      leading: Container(
        width: 34,
        height: 34,
        decoration: BoxDecoration(
          color: context.colors.redSoft,
          borderRadius: AppRack.insetShape,
        ),
        child: Icon(LucideIcons.logOut, size: 17, color: context.colors.red),
      ),
      title: 'Esci dall\'account',
      subtitle: 'Disconnetti questo dispositivo',
      showDivider: false,
      onTap: () => _confirmLogout(context),
    );
  }

  /// Logout is destructive on this device (it wipes the local database), so it must say what it
  /// destroys. The shared action in `logout_action.dart` counts unsent work and decides between
  /// the generic confirmation and the count-naming dialog — the same action the Altro hub and the
  /// Profilo screen use, so no surface can offer a logout that skips the count.
  Future<void> _confirmLogout(BuildContext context) =>
      confirmLogout(context, ref);
}

/// What this handset can and cannot do about dictation, item by item.
///
/// Exists because "voice-assisted entry works" is not a property of the app — it is a property of
/// the phone in someone's hand, and it varies across a fleet. ADR-0017 accepts that and requires
/// the app to degrade honestly rather than reach for the network; this is where the honesty is
/// legible. It is also the fastest way to answer the question the ADR could not: whether offline
/// Italian is actually present on the hardware technicians carry.
class _DictationDiagnosticsRow extends ConsumerWidget {
  const _DictationDiagnosticsRow();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final capability = ref.watch(dictationCapabilityProvider);

    return Container(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.base,
        AppSpacing.md,
        AppSpacing.base,
        14,
      ),
      child: capability.when(
        loading: () =>
            const _DictationLine(label: 'Verifica in corso…', state: null),
        error: (_, _) =>
            const _DictationLine(label: 'Verifica non riuscita', state: false),
        data: (c) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              c.canDictate
                  ? 'Dettatura disponibile'
                  : 'Dettatura non disponibile',
              style: AppTextStyles.titleMedium.copyWith(
                color: context.colors.ink,
              ),
            ),
            const SizedBox(height: 10),
            _DictationLine(
              label: 'Riconoscimento vocale',
              state: c.recognizerAvailable,
            ),
            _DictationLine(
              label: c.italianLocaleId == null
                  ? 'Italiano'
                  : 'Italiano (${c.italianLocaleId})',
              state: c.italianAvailable,
            ),
            // The one that decides it. Everything else can be true and dictation still refused,
            // because recognition that needs a server is no use in a plant room and would send
            // site audio off the device.
            _DictationLine(
              label: 'Funziona offline (sul dispositivo)',
              state: c.onDeviceRecognitionAvailable,
            ),
            _DictationLine(
              label: 'Microfono consentito',
              state: c.microphoneGranted,
            ),
            if (!c.canDictate) ...[
              const SizedBox(height: 10),
              Text(
                c.unavailableMessage!,
                style: TextStyle(
                  fontFamily: 'Archivo',
                  fontSize: 11,
                  height: 1.4,
                  color: context.colors.inkMuted,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                'Puoi comunque compilare il rapporto di intervento scrivendo normalmente.',
                style: TextStyle(
                  fontFamily: 'Archivo',
                  fontSize: 11,
                  height: 1.4,
                  color: context.colors.inkMuted,
                ),
              ),
              // The answer is cached for the run of the app: after granting the microphone or
              // installing the Italian pack in Settings and coming back, this is how it is asked
              // again without restarting TaskTap.
              TextButton(
                key: const ValueKey('dictation-recheck'),
                onPressed: () => ref.invalidate(dictationCapabilityProvider),
                style: TextButton.styleFrom(minimumSize: const Size(44, 44)),
                child: const Text('Ricontrolla'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _DictationLine extends StatelessWidget {
  const _DictationLine({required this.label, required this.state});

  /// Null while the answer is still being fetched.
  final bool? state;
  final String label;

  @override
  Widget build(BuildContext context) {
    final (icon, colour) = switch (state) {
      true => (LucideIcons.checkCircle2, context.colors.green),
      false => (LucideIcons.alertCircle, context.colors.inkMuted),
      null => (LucideIcons.circle, context.colors.inkDisabled),
    };

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          Icon(icon, size: 14, color: colour),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              label,
              style: TextStyle(
                fontFamily: 'Archivo',
                fontSize: 12,
                color: context.colors.inkMuted,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// One-line employee information notice for the GPS control. The legal information-notice template
/// and the tenant/admin switch are handed off; this states the behaviour in the app itself.
class _GpsNotice extends StatelessWidget {
  const _GpsNotice();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.pagePadding,
        AppSpacing.sm,
        AppSpacing.pagePadding,
        0,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(LucideIcons.mapPin, size: 14, color: context.colors.inkMuted),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              'La posizione viene registrata solo in momenti puntuali (timbratura, rapporto, '
              "caricamento). Non c'è tracciamento continuo in background. Il titolare può "
              "disattivare la geolocalizzazione per tutta l'azienda.",
              style: TextStyle(
                fontSize: 11.5,
                height: 1.35,
                color: context.colors.inkMuted,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
