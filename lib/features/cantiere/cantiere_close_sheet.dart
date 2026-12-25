import '../../data/timbratura/gps_enabled_flag.dart';
// dart format width=100
// lib/features/cantiere/cantiere_close_sheet.dart
//
// The clock-out flow as a bottom sheet on the cantiere detail, per the "Il giorno" redesign. The
// session-ending call is intentionally the same sequence as ChiudiTurnoScreen: GPS-purpose
// confirmation, CantiereVisitRecorder, and the same error humanising. Keeping it here lets the technician close the visit without leaving the day's
// ledger they are looking at.

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/location/location_service.dart';
import '../../core/theme/app_palette.dart';
import '../../core/widgets/widgets.dart';
import '../../data/timbratura/cantiere_visit_recorder.dart';
import '../timbra/cantiere_timbra_screen.dart'
    show
        TimbraErrorBanner,
        activeCantiereLogProvider,
        cantiereNetworkErrorMessage,
        requestGpsPermission,
        siteVisitStopMessage;
import '../timbra/gps_status_indicator.dart';
import 'cantiere_day.dart';
import 'cantiere_design.dart';

Future<void> showCantiereCloseSheet(
  BuildContext context, {
  required String cantiereId,
  required String cantiereName,
  required DateTime startTime,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    builder: (_) => CantiereCloseSheet(
      cantiereId: cantiereId,
      cantiereName: cantiereName,
      startTime: startTime,
    ),
  );
}

class CantiereCloseSheet extends ConsumerStatefulWidget {
  const CantiereCloseSheet({
    super.key,
    required this.cantiereId,
    required this.cantiereName,
    required this.startTime,
  });

  final String cantiereId;
  final String cantiereName;
  final DateTime startTime;

  @override
  ConsumerState<CantiereCloseSheet> createState() => _CantiereCloseSheetState();
}

class _CantiereCloseSheetState extends ConsumerState<CantiereCloseSheet> {
  final _descriptionCtrl = TextEditingController();
  final _safetyNotesCtrl = TextEditingController();

  bool _isConfirmLoading = false;
  bool _isSkipLoading = false;
  bool get _isBusy => _isConfirmLoading || _isSkipLoading;

  String? _errorMessage;

  @override
  void dispose() {
    _descriptionCtrl.dispose();
    _safetyNotesCtrl.dispose();
    super.dispose();
  }

  String? _blankToNull(String v) => v.trim().isEmpty ? null : v.trim();

  Future<void> _confirm({bool skipNotes = false}) async {
    // The tap is the event: read before the permission dialog, the GPS fix and the network.
    final tappedAt = DateTime.now().toUtc();
    // Read before the first await: the technician may leave while the phone is still trying, and
    // the punch must be recorded all the same.
    final recorder = ref.read(cantiereVisitRecorderProvider);
    final locationService = ref.read(locationServiceProvider);
    final container = ProviderScope.containerOf(context, listen: false);
    await requestGpsPermission(ref);
    if (!mounted) return;

    setState(() {
      if (skipNotes) {
        _isSkipLoading = true;
      } else {
        _isConfirmLoading = true;
      }
      _errorMessage = null;
    });

    final description = skipNotes ? null : _blankToNull(_descriptionCtrl.text);
    final safetyNotes = skipNotes ? null : _blankToNull(_safetyNotesCtrl.text);

    // `LocationService` never throws (see its own doc comment).
    final location = await locationService.getCurrentPosition();
    final gpsAllowed = container.read(gpsEnabledProvider).value ?? true;

    String error;
    try {
      final outcome = await recorder.stop(
        tappedAt: tappedAt,
        visitStart: widget.startTime,
        cantiereId: widget.cantiereId,
        description: description,
        safetyNotes: safetyNotes,
        departureLatitude: gpsAllowed ? location?.lat : null,
        departureLongitude: gpsAllowed ? location?.lng : null,
      );
      _onEnded(outcome);
      return;
    } on DioException catch (e) {
      error = cantiereNetworkErrorMessage(e, closing: true);
    } catch (_) {
      error = 'Errore imprevisto. Riprova.';
    }
    if (mounted) {
      setState(() {
        _isConfirmLoading = false;
        _isSkipLoading = false;
        _errorMessage = error;
      });
    }
  }

  void _onEnded(SiteVisitOutcome outcome) {
    if (!mounted) return;
    ref.read(activeCantiereLogProvider.notifier).clearActive();
    showAppToast(
      context,
      message: siteVisitStopMessage(outcome),
      tone: outcome.delivery == SiteVisitDelivery.sent ? ToastTone.success : ToastTone.warning,
    );
    Navigator.of(context).pop();
  }

  InputDecoration _fieldDecoration(BuildContext context, String hint) {
    final c = context.colors;
    OutlineInputBorder border() => OutlineInputBorder(
      borderRadius: BorderRadius.circular(2),
      borderSide: BorderSide(color: c.borderLight),
    );
    return InputDecoration(
      hintText: hint,
      hintStyle: cantiereBody(context, 10.5, color: c.inkMuted),
      filled: true,
      fillColor: c.bg2,
      isDense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
      border: border(),
      enabledBorder: border(),
      focusedBorder: border(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      // `.sheet`: sheet fill, a 1px rule on top only, square corners.
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: c.surface,
          border: Border(top: BorderSide(color: c.borderLight)),
        ),
        child: SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 9, 16, 18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Center(
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 9),
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: c.borderLight,
                        borderRadius: BorderRadius.circular(2),
                      ),
                      child: const SizedBox(width: 34, height: 4),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Text(
                    'Chiudi turno',
                    style: cantiereDisplay(context, 17, weight: FontWeight.w700),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Text('TEMPO TRASCORSO', style: cantiereMini(context)),
                      CantiereLiveElapsed(
                        start: widget.startTime,
                        clock: true,
                        style: cantiereTimer(context, size: 19),
                      ),
                    ],
                  ),
                ),
                const GpsStatusIndicator(),
                const SizedBox(height: 8),
                TextField(
                  controller: _descriptionCtrl,
                  minLines: 1,
                  maxLines: 3,
                  textCapitalization: TextCapitalization.sentences,
                  style: cantiereBody(context, 10.5),
                  decoration: _fieldDecoration(context, 'Lavoro svolto…'),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _safetyNotesCtrl,
                  minLines: 1,
                  maxLines: 3,
                  textCapitalization: TextCapitalization.sentences,
                  style: cantiereBody(context, 10.5),
                  decoration: _fieldDecoration(context, 'Note di sicurezza…'),
                ),
                const SizedBox(height: 8),
                if (_errorMessage != null) ...[
                  TimbraErrorBanner(message: _errorMessage!),
                  const SizedBox(height: 8),
                ],
                CantiereButton(
                  label: 'Conferma uscita',
                  loading: _isConfirmLoading,
                  onPressed: _isBusy ? null : () => _confirm(),
                ),
                const SizedBox(height: 10),
                Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 44),
                    child: AppTappable(
                      onTap: _isBusy ? null : () => _confirm(skipNotes: true),
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      child: _isSkipLoading
                          ? const SizedBox(
                              width: 13,
                              height: 13,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : Text(
                              'Esci senza aggiungere note',
                              style: cantiereBody(context, 10, color: c.inkMuted),
                            ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
