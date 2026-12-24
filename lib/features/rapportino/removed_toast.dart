// dart format width=100
import 'package:flutter/material.dart';

import '../../core/widgets/widgets.dart';

/// After a one-tap removal on the report: says what went and offers to put it back.
void showRemovedToast(BuildContext context, String message, Future<void> Function() undo) {
  showAppToast(
    context,
    message: message,
    actionLabel: 'Annulla',
    onAction: () => undo(),
    // Longer than a plain notice: reading it and reaching the button takes a moment in gloves.
    duration: const Duration(seconds: 6),
  );
}
