// dart format width=100
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/sync/connectivity_provider.dart';
import '../../data/sync/pending_sync_count_provider.dart';
import '../../data/sync/sync_service.dart' show lastSyncProvider;
import '../theme/app_palette.dart';
import '../theme/app_spacing.dart';
import '../time/last_sync_label.dart' show formatLastSyncCompact;

/// What the banner has to say, or null when online with nothing waiting. Shared with the shell,
/// which must know whether the banner is taking the top of the screen.
({String label, bool failed})? offlineSyncBannerState(WidgetRef ref) {
  final isOnline = ref.watch(connectivityProvider).value ?? true;
  final counts = ref.watch(pendingSyncCountProvider).value ?? (pending: 0, failed: 0);

  // Same failed-wins-over-pending precedence either way — offline just also surfaces whichever
  // count applies, instead of hiding it: offline is exactly the state where the queue grows.
  final String? label;
  if (!isOnline) {
    final lastSync = ref.watch(lastSyncProvider).value;
    final parts = <String>[
      'Offline',
      if (counts.failed > 0)
        '${counts.failed} da riprovare'
      else if (counts.pending > 0)
        '${counts.pending} in coda',
      'aggiornato ${formatLastSyncCompact(lastSync)}',
    ];
    label = parts.join(' · ');
  } else if (counts.failed > 0) {
    label = '${counts.failed} da riprovare';
  } else if (counts.pending > 0) {
    label = '${counts.pending} in coda';
  } else {
    label = null;
  }

  return label == null ? null : (label: label, failed: counts.failed > 0);
}

/// A slim, persistent top banner — offline, or N-pending/N-failed. Renders nothing when online
/// and fully synced, matching this app's existing "silence is correct" convention. Place it in the
/// layout above the content, never over it: it takes the status-bar inset and a tap opens the queue.
///
/// Offline, it also says when this phone last refreshed what it is showing ("aggiornato oggi
/// 08:42", "mai"). That is the question the banner is already answering — "is this current?" — and
/// the answer lived only in Impostazioni → Sistema, several taps away from every list where a
/// technician actually asks it. Online the line is dropped: a connected phone is refreshing.
class OfflineSyncBanner extends ConsumerWidget {
  const OfflineSyncBanner({super.key, this.onTap});

  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final banner = offlineSyncBannerState(ref);
    if (banner == null) return const SizedBox.shrink();

    final isFailed = banner.failed;

    // Colour pairing verified to clear WCAG AA (4.5:1) for 12px/w600 text in BOTH themes — see
    // test/core/theme/app_palette_contrast_test.dart's method, applied to these two pairs:
    //   - failed:  context.colors.red (bg) / context.colors.inkInverse (fg) — inkInverse is this
    //     palette's documented "text on top of ... the brand colour" token; light 4.73:1,
    //     dark 5.78:1. (`Colors.white` on `context.colors.red` was the original, wrong, guess:
    //     white-on-red only clears ~2.84:1 in dark mode.)
    //   - pending/offline: context.colors.bg3 (bg) / context.colors.inkMuted (fg) — the same
    //     neutral "no state that needs colour" pairing `statusColor()` uses
    //     (lib/core/theme/status_colors.dart); light 4.69:1, dark 4.87:1.
    final Color bg = isFailed ? context.colors.red : context.colors.bg3;
    final Color fg = isFailed ? context.colors.inkInverse : context.colors.inkMuted;

    return Container(
      key: const Key('offlineSyncBannerContainer'),
      width: double.infinity,
      color: bg,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: onTap,
          child: SafeArea(
            bottom: false,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.md,
                  vertical: AppSpacing.sm,
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Flexible(
                      child: Text(
                        banner.label,
                        textAlign: TextAlign.center,
                        style: TextStyle(color: fg, fontSize: 12, fontWeight: FontWeight.w600),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.xs),
                    Icon(Icons.chevron_right, size: 16, color: fg),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
