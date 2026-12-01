import 'package:flutter/material.dart';

import 'step_materiali_fold.dart';

/// The photo/PDF attachment compartment, split out of Materiali so the technician can find it
/// without scrolling past the material rows.
class StepAllegati extends StatelessWidget {
  const StepAllegati({super.key, required this.reportId});

  final String reportId;

  @override
  Widget build(BuildContext context) =>
      StepMaterialiFold(reportId: reportId, attachmentsOnly: true);
}
