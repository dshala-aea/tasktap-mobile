import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:signature/signature.dart';

import '../../core/icons/app_lucide_icons.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_palette.dart';
import '../../core/theme/app_rack.dart';
import '../../core/theme/app_spacing.dart';

/// Full-screen signature pad, landscape, dismissed with an X. Pops the PNG bytes, or null.
///
/// Shared by the report editor's signing step and the AI wizard's signing screen. The pad is white
/// in both themes because the ink is a fixed dark: a themed background made the stroke nearly
/// invisible in dark theme. White is also what the exported PNG carries.
///
/// A Material [AppBar] rather than `ScreenHeader`: this is a modal that is cancelled with an X, not
/// a screen navigated back from.
class SignaturePadDialog extends StatefulWidget {
  const SignaturePadDialog({super.key, required this.title});

  final String title;

  @override
  State<SignaturePadDialog> createState() => _SignaturePadDialogState();
}

class _SignaturePadDialogState extends State<SignaturePadDialog> {
  // Fixed ink, not `context.colors.ink`: the theme must not be read before initState completes,
  // and the pad under it is white whatever the theme.
  final SignatureController _ctrl = SignatureController(
    penStrokeWidth: 3,
    penColor: AppColors.DARK,
    exportBackgroundColor: Colors.white,
  );

  @override
  void initState() {
    super.initState();
    // A signature is the one input where the phone's short edge is a real constraint.
    SystemChrome.setPreferredOrientations([
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
  }

  @override
  void dispose() {
    // Back to the app's portrait lock (see main.dart).
    SystemChrome.setPreferredOrientations([
      DeviceOrientation.portraitUp,
      DeviceOrientation.portraitDown,
    ]);
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _confirm() async {
    final bytes = await _ctrl.toPngBytes();
    if (mounted) Navigator.pop(context, bytes);
  }

  @override
  Widget build(BuildContext context) {
    return Dialog.fullscreen(
      child: Column(
        children: [
          AppBar(
            backgroundColor: context.colors.bg1,
            foregroundColor: context.colors.ink,
            title: Text(widget.title),
            leading: IconButton(
              icon: const Icon(LucideIcons.x),
              tooltip: 'Chiudi',
              onPressed: () => Navigator.pop(context),
            ),
            actions: [
              TextButton(
                onPressed: () => _ctrl.clear(),
                child: Text('Cancella', style: TextStyle(color: context.colors.inkMuted)),
              ),
              Padding(
                padding: const EdgeInsets.only(right: AppSpacing.sm),
                child: ListenableBuilder(
                  listenable: _ctrl,
                  builder: (context, _) => TextButton(
                    onPressed: _ctrl.isEmpty ? null : _confirm,
                    style: TextButton.styleFrom(
                      backgroundColor: context.colors.accent,
                      foregroundColor: context.colors.brandOn,
                      disabledBackgroundColor: context.colors.bg2,
                      disabledForegroundColor: context.colors.inkMuted,
                      shape: RoundedRectangleBorder(borderRadius: AppRack.insetShape),
                    ),
                    child: const Text('Conferma', style: TextStyle(fontWeight: FontWeight.bold)),
                  ),
                ),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.all(AppSpacing.md),
            child: Text(
              'Firma nell\'area sottostante',
              style: TextStyle(color: context.colors.inkMuted),
            ),
          ),
          Expanded(child: Signature(controller: _ctrl, backgroundColor: Colors.white)),
        ],
      ),
    );
  }
}
