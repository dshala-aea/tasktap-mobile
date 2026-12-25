// dart format width=100
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tasktap_mobile/core/icons/app_lucide_icons.dart';
import 'package:tasktap_mobile/core/theme/app_palette.dart';
import 'package:tasktap_mobile/core/theme/app_spacing.dart';
import 'package:tasktap_mobile/data/timbratura/site_stop_notice.dart';

/// Whether [SiteStopNoticeBanner] is showing. The shell must know when a banner has the top of the
/// screen.
bool siteStopNoticeShown(WidgetRef ref) =>
    ref.watch(siteStopNoticesProvider).value?.isNotEmpty ?? false;

/// "Your clock-out time was not used": these are paid hours, and the technician is often not
/// looking when a queued one is sent. So it stays until dismissed, on every tab. One at a time,
/// oldest first, so that several cannot fill the screen.
class SiteStopNoticeBanner extends ConsumerWidget {
  const SiteStopNoticeBanner({super.key, required this.atTop});

  /// Whether nothing is above it, so that the status bar's space is its own to leave.
  final bool atTop;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final notices = ref.watch(siteStopNoticesProvider).value ?? const <SiteStopNotice>[];
    if (notices.isEmpty) return const SizedBox.shrink();
    final notice = notices.first;
    final others = notices.length - 1;
    final ink = context.colors.ink;
    String two(int n) => n.toString().padLeft(2, '0');
    final day = '${two(notice.day.day)}/${two(notice.day.month)}';

    return Material(
      key: const Key('siteStopNoticeBanner'),
      color: context.colors.bg3,
      child: SafeArea(
        top: atTop,
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.base,
            AppSpacing.sm,
            AppSpacing.xs,
            AppSpacing.sm,
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Icon(LucideIcons.alertTriangle, size: 16, color: ink),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${notice.site ?? 'Cantiere'} · $day',
                      style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: ink),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'La visita era già chiusa alle ${notice.serverEnd}: l\'orario '
                      '${notice.tappedAt} non è stato registrato. Chiedi in ufficio.',
                      style: TextStyle(fontSize: 13, height: 1.3, color: ink),
                    ),
                    if (others > 0) ...[
                      const SizedBox(height: 2),
                      Text(
                        others == 1 ? 'C\'è un altro avviso.' : 'Ci sono altri $others avvisi.',
                        style: TextStyle(fontSize: 13, color: context.colors.inkMuted),
                      ),
                    ],
                  ],
                ),
              ),
              IconButton(
                key: const Key('siteStopNoticeDismiss'),
                icon: Icon(LucideIcons.x, size: 18, color: ink),
                tooltip: 'Nascondi avviso',
                onPressed: () => ref.read(siteStopNoticesRepositoryProvider).dismiss(notice.id),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
