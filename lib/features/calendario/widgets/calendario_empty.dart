import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tasktap_mobile/core/icons/app_lucide_icons.dart';

import '../../../core/widgets/widgets.dart';
import '../../../data/sync/sync_freshness_provider.dart';

/// Centres [child] in the space available while staying scrollable, so pull-to-refresh still
/// works over an empty or failed view.
class PullableFill extends StatelessWidget {
  const PullableFill({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => SingleChildScrollView(
      physics: const AlwaysScrollableScrollPhysics(),
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: constraints.maxHeight),
        child: child,
      ),
    ),
  );
}

/// The empty slot of a calendar view.
class CalendarioEmpty extends ConsumerWidget {
  const CalendarioEmpty({super.key, required this.title, required this.body});

  final String title;
  final String body;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // The calendar is read from the mirror, so an empty one only means "nothing is planned" once a
    // sync has actually landed on this phone. Before that it means "the phone has nothing
    // downloaded", and saying "non ci sono interventi" turns a missing sync into news about the
    // technician's week. `== false`, never `!= true`: an unanswered check must not be read as
    // "never synced".
    final neverSynced =
        ref.watch(hasSyncedAtLeastOnceProvider).value == false;
    return PullableFill(
      child: neverSynced
          ? const EmptyState(
              icon: LucideIcons.cloudOff,
              title: 'Calendario non ancora scaricato',
              body:
                  'Questo telefono non ha ancora completato una sincronizzazione: gli '
                  'interventi compariranno qui appena i dati saranno scaricati.',
            )
          : EmptyState(icon: LucideIcons.calendarX, title: title, body: body),
    );
  }
}
