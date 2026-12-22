import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:tasktap_mobile/core/icons/app_lucide_icons.dart';

import '../../core/auth/access.dart';
import '../../core/i18n/domain_lexicon.dart';
import '../../l10n/app_localizations.dart';
import '../../core/router/app_router.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_rack.dart';
import '../../core/widgets/app_compartment_tile.dart';
import '../../core/widgets/widgets.dart';
import '../../data/entitlements/entitlement_providers.dart';
import '../../data/entitlements/entitlement_repository.dart';
import '../../presentation/providers/auth_providers.dart';
import 'logout_action.dart';

import 'package:tasktap_mobile/core/theme/app_palette.dart';
import 'package:tasktap_mobile/core/theme/app_spacing.dart';

// ══════════════════════════════════════════════════════════════════════════════
// AltroHubScreen
// ══════════════════════════════════════════════════════════════════════════════

/// Altro tab hub — P4 "Altro" spec.
///
/// Dark user card → Gestione 2-col grid → Sistema list → Logout.
class AltroHubScreen extends ConsumerWidget {
  const AltroHubScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(currentUserProvider);
    final displayName = user?.displayName ?? user?.email ?? '';

    return Scaffold(
      backgroundColor: context.colors.bg2,
      body: SafeArea(
        child: CustomScrollView(
          slivers: [
            // No ScreenHeader here — this is a top-level tab, not a pushed route (no back
            // chevron to draw), and a flat CHARCOAL "Altro" bar sitting directly above the same
            // dark user card below it doubled up two dark bands with nothing between them and no
            // second thing for the label to say. The user card already opens the screen.
            const SliverPadding(padding: EdgeInsets.only(top: AppSpacing.base)),

            // ── Dark user card ─────────────────────────────────────────────
            SliverToBoxAdapter(
              child: _UserCard(displayName: displayName, email: user?.email),
            ),

            // ── Gestione section ───────────────────────────────────────────
            const SliverToBoxAdapter(child: SectionTitle(title: 'Gestione')),
            SliverPadding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.pagePadding,
              ),
              sliver: SliverGrid(
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  // 2 on a phone, more on a tablet/wide window — same width-driven breakpoint
                  // rapportino_form_screen.dart's materiali grid already uses, so a fixed count
                  // doesn't stretch two tiles across a much wider viewport.
                  crossAxisCount: MediaQuery.sizeOf(context).width > 600
                      ? 4
                      : 2,
                  mainAxisSpacing: 12,
                  crossAxisSpacing: 12,
                  // Was 1.4 — tall enough that VetroCompartmentTile's icon-top/label-bottom
                  // layout (a deliberate "drawer" composition, not a mistake — see that widget's
                  // own doc comment) had to stretch across mostly empty middle, since a
                  // MainAxisAlignment.spaceBetween Column fills whatever height the grid cell
                  // hands it. 1.9 and 1.7 both overflowed a two-line label — confirmed on a real
                  // narrow phone, not just the test runner's default wide surface (see the
                  // 360dp-viewport regression test this fix added). 1.5, paired with
                  // VetroCompartmentTile's own tightened internal spacing, is the shortest that
                  // clears it with real margin at that width.
                  childAspectRatio: 1.5,
                ),
                delegate: SliverChildListDelegate(
                  _buildGestioneTiles(
                    context,
                    ref,
                    ref.watch(cachedEntitlementProvider).value,
                  ),
                ),
              ),
            ),

            // ── Sistema section ────────────────────────────────────────────
            const SliverToBoxAdapter(child: SectionTitle(title: 'Sistema')),
            SliverToBoxAdapter(child: _SistemaSection()),

            // ── Danger: Logout ─────────────────────────────────────────────
            SliverToBoxAdapter(child: _LogoutRow(ref: ref)),

            SliverPadding(
              padding: EdgeInsets.only(bottom: context.navClearance),
            ),
          ],
        ),
      ),
    );
  }

  /// The hub's tiles, minus the modules this tenant does not hold.
  ///
  /// Every one of these used to be drawn for everybody. Cantieri, Contratti, Prodotti and
  /// Magazzino are sold separately, so on a tenant without them the tile led to a screen the
  /// server answers with a refusal — a technician found out three taps in, and could not tell
  /// "not for you" from "broken". PRODUCT.md's rule is that the client renders what the server
  /// allows; it was not being applied to modules at all.
  ///
  /// Keys are `ModuleKeys` from the backend (`src/TaskTapAPI.Core/Billing/ModuleKeys.cs`).
  /// Never gate on a key that is not in that file — a typo reads as "not entitled" and silently
  /// removes a screen.
  ///
  /// The office-admin tiles additionally require the same `.read` capability their route requires
  /// (see `_routeRequirements` in `app_router.dart`), so a tile never offers a screen the guard
  /// will refuse. Fail-closed when no entitlement is cached, like `CapabilityGate`.
  List<Widget> _buildGestioneTiles(
    BuildContext context,
    WidgetRef ref,
    Entitlement? entitlement,
  ) {
    final l10n = AppLocalizations.of(context)!;
    final domain = ref.watch(domainLexiconProvider);
    final tiles =
        <
          ({
            IconData icon,
            String label,
            String module,
            String? capability,
            VoidCallback onTap,
          })
        >[
          (
            icon: LucideIcons.clipboardList,
            label: l10n.navInterventi(domain.interventi),
            module: 'interventi',
            capability: null,
            // Pushed, not `go`: the ticket list is a root-level route now, so the shell branch this
            // tile used to open no longer exists.
            onTap: () => context.push(AppRoutes.ticket),
          ),
          (
            icon: LucideIcons.users,
            label: l10n.navClienti(domain.clienti),
            module: 'clienti',
            capability: 'clienti.customer.read',
            onTap: () => context.push(AppRoutes.altroClienti),
          ),
          // Sedi are customer sites: the same always-on module, not one of its own.
          (
            icon: LucideIcons.mapPin,
            label: l10n.navSedi(domain.sedi),
            module: 'clienti',
            capability: 'clienti.location.read',
            onTap: () => context.push('/altro/sedi'),
          ),
          (
            icon: LucideIcons.hardHat,
            label: l10n.navCantieri(domain.cantieri),
            module: 'cantieri',
            capability: null,
            // The technician-scoped Cantieri tab (with "Timbrato oggi" badges and proper
            // empty/error states), not the office CRUD screen under /altro/cantieri.
            onTap: () => context.go(AppRoutes.cantieri),
          ),
          (
            icon: LucideIcons.package,
            label: l10n.navAsset(domain.asset),
            module: 'prodotti',
            capability: null,
            onTap: () => context.push('/altro/prodotti'),
          ),
          (
            icon: LucideIcons.warehouse,
            label: l10n.navMagazzino(domain.magazzino),
            module: 'magazzino',
            capability: 'magazzino.article.read',
            onTap: () => context.push(AppRoutes.altroMagazzino),
          ),
          (
            icon: LucideIcons.fileSignature,
            label: l10n.navContratti(domain.contratti),
            module: 'contratti',
            capability: 'contratti.contract.read',
            onTap: () => context.push('/altro/contratti'),
          ),
          // Squadre is crew management — the always-on `team` module.
          (
            icon: LucideIcons.users2,
            label: l10n.navSquadre(domain.squadre),
            module: 'team',
            capability: 'team.squadra.read',
            onTap: () => context.push('/altro/squadre'),
          ),
          (
            icon: LucideIcons.calendarDays,
            label: l10n.navPianificazioni(domain.pianificazioni),
            module: 'pianificazione',
            capability: 'pianificazione.schedule.read',
            onTap: () => context.push('/altro/pianificazioni'),
          ),
          (
            icon: LucideIcons.calendarX,
            label: l10n.navFeriePermessi(domain.ferie),
            module: 'presenze',
            capability: null,
            onTap: () => context.push(AppRoutes.altroFerie),
          ),
          // Smart working is the same `presenze` module as Ferie: a request is a marker for a remote
          // day, not a timesheet entry, so it belongs beside the absences rather than under Timbra.
          (
            icon: LucideIcons.laptop,
            label: l10n.navSmartWorking,
            module: 'presenze',
            capability: null,
            onTap: () => context.push(AppRoutes.altroSmartWorking),
          ),
          // Trasferta (travel time recognised as worked time) sits beside the other presenze requests.
          (
            icon: LucideIcons.mapPin,
            label: l10n.navTrasferta,
            module: 'presenze',
            capability: null,
            onTap: () => context.push(AppRoutes.altroTrasferta),
          ),
        ];

    final canApprove = capabilityHeld(entitlement, 'presenze.absence.approve');
    final canDdtRead = capabilityHeld(entitlement, 'magazzino.ddt.read');
    final canDdtWrite = capabilityHeld(entitlement, 'magazzino.ddt.write');

    return [
      for (final t in tiles)
        if (moduleIsOffered(t.module, entitlement) &&
            (t.capability == null ||
                capabilityHeld(entitlement, t.capability!)))
          AppCompartmentTile(icon: t.icon, label: t.label, onTap: t.onTap),
      // DDT d'ingresso (EPIC 25 D-2) — visible to a reader or a write-only capturer; a write-only
      // role goes straight to capture, since the server list requires ddt.read.
      if (moduleIsOffered('magazzino', entitlement) && (canDdtRead || canDdtWrite))
        AppCompartmentTile(
          icon: LucideIcons.receipt,
          label: l10n.ddtInIngresso,
          onTap: () => context.push(
            canDdtRead
                ? AppRoutes.altroMagazzinoDdt
                : AppRoutes.altroMagazzinoDdtNuova,
          ),
        ),
      // Approving is office work, not part of either self-service screen: the tile appears only
      // for a capability holder (fail-closed when the cache is missing), like the route guard.
      if (canApprove)
        AppCompartmentTile(
          icon: LucideIcons.clipboardCheck,
          label: l10n.navApprovazioni,
          onTap: () => context.push(AppRoutes.altroApprovazioni),
        ),
    ];
  }
}

// ══════════════════════════════════════════════════════════════════════════════
// User Card
// ══════════════════════════════════════════════════════════════════════════════

class _UserCard extends StatelessWidget {
  const _UserCard({required this.displayName, this.email});

  final String displayName;
  final String? email;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.pagePadding),
      // Was a fixed CHARCOAL plate regardless of app theme — the one dark, saturated block on an
      // otherwise all-light screen (the Gestione tiles below it, the page background), with none
      // of the dashboard hero's or the header's excuse for it: it isn't a nav anchor or a primary
      // action surface, just identity info, and being the odd dark thing on the page made it
      // compete for attention it doesn't need. Flips with the app theme like every other card now.
      child: AppCard(
        padding: const EdgeInsets.all(AppSpacing.lg),
        child: Row(
          children: [
            AppAvatar(
              name: displayName.isNotEmpty ? displayName : (email ?? '?'),
              size: 52,
            ),
            const SizedBox(width: 16),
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
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: context.colors.ink,
                    ),
                  ),
                  if (displayName.isNotEmpty && email != null) ...[
                    const SizedBox(height: 2),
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
// Gestione tile
// ══════════════════════════════════════════════════════════════════════════════

/// A drawer in the parts wall.
///
/// This was a saturated colour tile — ten of them, in ten hues. The colour was decoration, not
/// information: cyan meant Rapportini and also Squadre, blue meant Interventi and also
/// Pianificazioni, so no hue identified anything and the grid read as a toybox above a list of
/// dense work screens. Operate mode spends the accent on primary actions, current selection and
/// state; this was none of those.
///
/// It is now a labelled cell like every other container in the app. What distinguishes ten
/// drawers in a real van is the label and the silhouette on it, which is exactly what is left.
// ══════════════════════════════════════════════════════════════════════════════
// Sistema section
// ══════════════════════════════════════════════════════════════════════════════

class _SistemaSection extends ConsumerWidget {
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.pagePadding),
      child: Column(
        children: [
          // Il mio badge — the worker's rotating QR for the cantiere scan.
          ListRow(
            leading: _sistemaTileIcon(
              LucideIcons.scanLine,
              context.colors.blue,
            ),
            title: 'Il mio badge',
            subtitle: 'Mostra il codice al caposquadra',
            showDivider: true,
            onTap: () => context.push(AppRoutes.altroBadge),
          ),
          // I miei dati — the subject-access surface. Above Impostazioni rather than buried in it:
          // it is not a preference, it is the answer to "what do you know about me", and the
          // backend has served it since before this app shipped with nothing on the client asking.
          ListRow(
            leading: _sistemaTileIcon(
              LucideIcons.shieldCheck,
              context.colors.blue,
            ),
            title: 'I miei dati',
            subtitle: 'Cosa registra l\'azienda su di te',
            showDivider: true,
            onTap: () => context.push(AppRoutes.altroIMieiDati),
          ),
          // Impostazioni
          ListRow(
            leading: _sistemaTileIcon(LucideIcons.settings, AppColors.CHARCOAL),
            title: 'Impostazioni',
            subtitle: 'App, notifiche, account',
            showDivider: true,
            onTap: () => context.push(AppRoutes.altroImpostazioni),
          ),
        ],
      ),
    );
  }

  Widget _sistemaTileIcon(IconData icon, Color color) {
    return Container(
      width: 36,
      height: 36,
      decoration: BoxDecoration(
        color: color.withAlpha(26),
        borderRadius: AppRack.insetShape,
      ),
      child: Icon(icon, size: 18, color: color),
    );
  }
}

// ══════════════════════════════════════════════════════════════════════════════
// Logout row
// ══════════════════════════════════════════════════════════════════════════════

class _LogoutRow extends StatelessWidget {
  const _LogoutRow({required this.ref});

  final WidgetRef ref;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.pagePadding,
        AppSpacing.xl,
        AppSpacing.pagePadding,
        0,
      ),
      child: ListRow(
        leading: Container(
          width: 36,
          height: 36,
          decoration: BoxDecoration(
            color: context.colors.redSoft,
            borderRadius: AppRack.insetShape,
          ),
          child: Icon(LucideIcons.logOut, size: 18, color: context.colors.red),
        ),
        title: 'Esci dall\'account',
        subtitle: 'Disconnetti questo dispositivo',
        showDivider: false,
        // The shared action, not a local confirm + signOut: signing out wipes Drift, so this
        // row has to name what is still unsent before it can lose it.
        onTap: () => confirmLogout(context, ref),
      ),
    );
  }
}
