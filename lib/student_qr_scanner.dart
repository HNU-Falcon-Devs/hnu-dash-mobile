import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:permission_handler/permission_handler.dart';

import 'dash_theme.dart';
import 'development_scan_policy.dart';
import 'ui/dash_components.dart';

enum ScannerProblem { permissionDenied, unavailable }

typedef ScannerSurfaceBuilder = Widget Function(
  BuildContext context,
  ValueChanged<String?> onValue,
  ValueChanged<ScannerProblem> onProblem,
);

class ScannerCheckpointOption {
  const ScannerCheckpointOption({
    required this.id,
    required this.label,
    required this.direction,
    required this.windowLabel,
  });

  final String id;
  final String label;
  final String direction;
  final String windowLabel;
}

class ScannerObservation {
  const ScannerObservation({
    required this.studentId,
    required this.maskedStudentId,
    required this.checkpointLabel,
    required this.checkpointDirection,
    this.warningTitle,
    this.warningMessage,
    this.requiresWarningAck = false,
  });

  final String studentId;
  final String maskedStudentId;
  final String checkpointLabel;
  final String checkpointDirection;
  final String? warningTitle;
  final String? warningMessage;
  final bool requiresWarningAck;
}

class ScannerCommitResult {
  const ScannerCommitResult({
    required this.feedbackMessage,
    this.savedCount,
    this.isWarning = false,
    this.closeScanner = false,
  });

  final String feedbackMessage;
  final int? savedCount;
  final bool isWarning;
  final bool closeScanner;
}

/// Configuration for continuous contextual scanning with inline confirmation.
class ScannerSessionConfig {
  const ScannerSessionConfig({
    required this.eventTitle,
    required this.organizationLabel,
    required this.checkpoints,
    required this.initialCheckpointId,
    required this.initialSavedCount,
    required this.isLocalOnly,
    required this.confirmTitle,
    required this.confirmActionLabel,
    required this.confirmNotice,
    required this.onObserve,
    required this.onConfirm,
    required this.onCancel,
    this.onAcknowledgeWarning,
    this.onSelectCheckpoint,
    this.isSessionValid,
    this.accountChanges,
    this.savedCountLabel = 'queued',
    this.onDetectionActiveChanged,
  });

  final String eventTitle;
  final String organizationLabel;
  final List<ScannerCheckpointOption> checkpoints;
  final String initialCheckpointId;
  final int initialSavedCount;
  final bool isLocalOnly;
  final String confirmTitle;
  final String confirmActionLabel;
  final String confirmNotice;
  final Future<ScannerObservation> Function(String studentId) onObserve;
  final VoidCallback? onAcknowledgeWarning;
  final Future<ScannerCommitResult> Function() onConfirm;
  final VoidCallback onCancel;
  final void Function(String checkpointId)? onSelectCheckpoint;
  final bool Function()? isSessionValid;
  final Stream<String?>? accountChanges;
  final String savedCountLabel;
  final ValueChanged<bool>? onDetectionActiveChanged;
}

String? canonicalStudentId(String? value) {
  if (!isCanonicalStudentId(value)) {
    return null;
  }
  return value;
}

String maskStudentId(String studentId) {
  if (studentId.length <= 4) return '••••';
  return '••••${studentId.substring(studentId.length - 4)}';
}

enum _ScanPhase { scanning, observing, confirming, persisting, error, closed }

class StudentQrScannerPage extends StatefulWidget {
  const StudentQrScannerPage({
    super.key,
    this.scannerBuilder,
    this.openSettings = openAppSettings,
    this.onObservation,
    this.session,
    this.contextTitle,
    this.contextSubtitle,
  });

  final ScannerSurfaceBuilder? scannerBuilder;
  final Future<bool> Function() openSettings;
  final Future<void> Function(String studentId)? onObservation;
  final ScannerSessionConfig? session;
  final String? contextTitle;
  final String? contextSubtitle;

  @override
  State<StudentQrScannerPage> createState() => _StudentQrScannerPageState();
}

class _StudentQrScannerPageState extends State<StudentQrScannerPage>
    with WidgetsBindingObserver {
  late final MobileScannerController _controller;
  StreamSubscription<String?>? _accountSub;

  _ScanPhase _phase = _ScanPhase.scanning;
  bool _foreground = true;
  bool _detectionActive = true;
  bool _torchOn = false;

  ScannerProblem? _problem;
  String? _inlineMessage;
  String? _toastMessage;
  bool _toastWarning = false;
  Timer? _toastTimer;

  ScannerObservation? _pending;
  bool _warningAcknowledged = false;
  String? _errorTitle;
  String? _errorMessage;

  late String? _selectedCheckpointId;
  int _savedCount = 0;
  int _sessionEpoch = 0;
  ModalRoute<dynamic>? _route;

  ScannerSessionConfig? get _session => widget.session;

  ScannerCheckpointOption? get _currentCheckpoint {
    final session = _session;
    if (session == null || _selectedCheckpointId == null) return null;
    for (final cp in session.checkpoints) {
      if (cp.id == _selectedCheckpointId) return cp;
    }
    return session.checkpoints.isEmpty ? null : session.checkpoints.first;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _selectedCheckpointId = _session?.initialCheckpointId;
    _savedCount = _session?.initialSavedCount ?? 0;
    _controller = MobileScannerController(
      detectionSpeed: DetectionSpeed.noDuplicates,
      formats: const [BarcodeFormat.qrCode],
      returnImage: false,
    );
    _accountSub = _session?.accountChanges?.listen((_) {
      final valid = _session?.isSessionValid?.call() ?? false;
      if (!valid) {
        _terminateSafely(popRoute: true);
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final resumed = state == AppLifecycleState.resumed;
    _foreground = resumed;
    if (!resumed) {
      _terminateSafely(popRoute: true);
    }
  }

  void _setDetectionActive(bool active) {
    if (_detectionActive == active) return;
    _detectionActive = active;
    _session?.onDetectionActiveChanged?.call(active);
    if (widget.scannerBuilder != null) return;
    if (!active) {
      unawaited(_safePauseCamera());
    } else if (_problem == null) {
      unawaited(_safeResumeCamera());
    }
  }

  Future<void> _safePauseCamera() async {
    try {
      await _controller.pause();
    } catch (_) {
      // Camera may already be stopped or unavailable.
    }
  }

  Future<void> _safeResumeCamera() async {
    if (!_foreground || _phase != _ScanPhase.scanning || !mounted) return;
    try {
      await _controller.start();
    } catch (_) {
      // Errors are surfaced via MobileScanner errorBuilder when live.
    }
  }

  Future<void> _safeStopCamera() async {
    if (widget.scannerBuilder != null) return;
    try {
      await _controller.stop();
    } catch (_) {
      // Disposing the controller still releases hardware resources.
    }
  }

  void _terminateSafely({required bool popRoute}) {
    if (_phase == _ScanPhase.closed) return;
    _sessionEpoch++;
    final hadPending =
        _phase == _ScanPhase.observing ||
        _phase == _ScanPhase.confirming ||
        _phase == _ScanPhase.error;
    _phase = _ScanPhase.closed;
    _pending = null;
    _warningAcknowledged = false;
    _toastTimer?.cancel();
    _setDetectionActive(false);
    if (hadPending || _session != null) {
      try {
        _session?.onCancel();
      } catch (_) {
        // Ignore cancellation errors during teardown.
      }
    }
    unawaited(_safeStopCamera());
    if (popRoute && mounted) {
      final route = _route;
      if (route != null && route.isActive && !route.isFirst) {
        route.navigator?.removeRoute(route);
      }
    }
  }

  void _onBarcodeCapture(BarcodeCapture capture) {
    if (_phase != _ScanPhase.scanning || !_foreground || !mounted) return;
    if (capture.barcodes.length != 1) {
      unawaited(HapticFeedback.heavyImpact());
      setState(() => _inlineMessage = 'Show one Student ID QR code at a time.');
      return;
    }
    _handleValue(capture.barcodes.single.rawValue);
  }

  Future<void> _handleValue(String? rawValue) async {
    if (_phase != _ScanPhase.scanning || !_foreground || !mounted) return;
    final studentId = canonicalStudentId(rawValue);
    if (studentId == null) {
      unawaited(HapticFeedback.heavyImpact());
      setState(() {
        _inlineMessage = 'This QR code is not a valid Student ID Number.';
      });
      return;
    }

    if (!isApprovedDevelopmentStudentId(studentId)) {
      unawaited(HapticFeedback.heavyImpact());
      setState(() {
        _inlineMessage =
            'Development scanning accepts synthetic test IDs only.';
      });
      return;
    }

    // Lock detection synchronously before any async gap so repeated frames or
    // duplicate callbacks cannot start concurrent captures.
    final epoch = ++_sessionEpoch;
    _phase = _ScanPhase.observing;
    _setDetectionActive(false);
    unawaited(HapticFeedback.mediumImpact());
    setState(() {
      _inlineMessage = null;
      _errorTitle = null;
      _errorMessage = null;
    });

    final session = _session;
    if (session == null) {
      // Legacy single-shot pop mode.
      final onObservation = widget.onObservation;
      if (onObservation != null) {
        try {
          await onObservation(studentId);
        } catch (_) {
          _terminateSafely(popRoute: true);
          return;
        }
      }
      if (!mounted || epoch != _sessionEpoch || _phase == _ScanPhase.closed) {
        return;
      }
      _phase = _ScanPhase.closed;
      await _safeStopCamera();
      if (mounted) Navigator.of(context).pop(studentId);
      return;
    }

    if (session.isSessionValid != null && !session.isSessionValid!()) {
      _terminateSafely(popRoute: true);
      return;
    }

    try {
      final observation = await session.onObserve(studentId);
      if (!mounted ||
          !_foreground ||
          epoch != _sessionEpoch ||
          _phase != _ScanPhase.observing ||
          (session.isSessionValid != null && !session.isSessionValid!())) {
        session.onCancel();
        return;
      }
      setState(() {
        _pending = observation;
        _warningAcknowledged = !observation.requiresWarningAck;
        _phase = _ScanPhase.confirming;
      });
    } catch (_) {
      session.onCancel();
      if (!mounted || epoch != _sessionEpoch || _phase == _ScanPhase.closed) {
        return;
      }
      setState(() {
        _pending = null;
        _warningAcknowledged = false;
        _phase = _ScanPhase.error;
        _errorTitle = 'Capture unavailable';
        _errorMessage =
            'This scan could not be prepared safely. Dismiss to try again or '
            'close the scanner.';
      });
    }
  }

  void _acknowledgeWarning() {
    final session = _session;
    if (_phase != _ScanPhase.confirming ||
        session == null ||
        _pending == null ||
        _warningAcknowledged) {
      return;
    }
    try {
      session.onAcknowledgeWarning?.call();
      setState(() => _warningAcknowledged = true);
    } catch (_) {
      session.onCancel();
      setState(() {
        _pending = null;
        _warningAcknowledged = false;
        _phase = _ScanPhase.error;
        _errorTitle = 'Schedule warning expired';
        _errorMessage = 'Please dismiss and scan the Student ID again.';
      });
    }
  }

  Future<void> _confirmPending() async {
    final session = _session;
    if (_phase != _ScanPhase.confirming ||
        session == null ||
        _pending == null ||
        !_warningAcknowledged ||
        !_foreground) {
      return;
    }
    if (session.isSessionValid != null && !session.isSessionValid!()) {
      _terminateSafely(popRoute: true);
      return;
    }
    final epoch = ++_sessionEpoch;
    setState(() => _phase = _ScanPhase.persisting);
    try {
      final result = await session.onConfirm();
      if (!mounted ||
          !_foreground ||
          epoch != _sessionEpoch ||
          _phase != _ScanPhase.persisting) {
        return;
      }
      unawaited(HapticFeedback.lightImpact());
      if (result.closeScanner) {
        _phase = _ScanPhase.closed;
        _pending = null;
        await _safeStopCamera();
        if (mounted) Navigator.of(context).pop(result.feedbackMessage);
        return;
      }
      _showToast(result.feedbackMessage, isWarning: result.isWarning);
      setState(() {
        if (result.savedCount != null) {
          _savedCount = result.savedCount!;
        } else {
          _savedCount++;
        }
        _pending = null;
        _warningAcknowledged = false;
        _phase = _ScanPhase.scanning;
      });
      // Re-arm detection only AFTER persistence succeeded.
      _setDetectionActive(true);
    } catch (_) {
      session.onCancel();
      if (!mounted || epoch != _sessionEpoch || _phase == _ScanPhase.closed) {
        return;
      }
      unawaited(HapticFeedback.heavyImpact());
      // Do NOT auto-rearm on persistence failure; stay paused until explicit
      // user dismissal or exit.
      setState(() {
        _pending = null;
        _warningAcknowledged = false;
        _phase = _ScanPhase.error;
        _errorTitle = 'Could not save scan';
        _errorMessage =
            'The scan was not saved securely. Existing evidence is preserved. '
            'Dismiss to resume or close the scanner.';
      });
    }
  }

  void _cancelPendingAndRearm() {
    if (_phase != _ScanPhase.confirming && _phase != _ScanPhase.error) return;
    _sessionEpoch++;
    try {
      _session?.onCancel();
    } catch (_) {
      // Keep UI recoverable.
    }
    setState(() {
      _pending = null;
      _warningAcknowledged = false;
      _errorTitle = null;
      _errorMessage = null;
      _phase = _ScanPhase.scanning;
    });
    _setDetectionActive(true);
  }

  void _showToast(String message, {bool isWarning = false}) {
    _toastTimer?.cancel();
    setState(() {
      _toastMessage = message;
      _toastWarning = isWarning;
    });
    _toastTimer = Timer(const Duration(seconds: 3), () {
      if (mounted) setState(() => _toastMessage = null);
    });
  }

  Future<void> _toggleTorch() async {
    if (widget.scannerBuilder != null) {
      setState(() => _torchOn = !_torchOn);
      return;
    }
    try {
      await _controller.toggleTorch();
      if (mounted) {
        setState(() {
          _torchOn = _controller.value.torchState == TorchState.on;
        });
      }
    } catch (_) {
      // Device may lack a torch; keep UI stable.
    }
  }

  Future<void> _openCheckpointPicker() async {
    final session = _session;
    if (session == null ||
        _phase != _ScanPhase.scanning ||
        session.onSelectCheckpoint == null ||
        session.checkpoints.length <= 1) {
      return;
    }
    // Pause detection while the checkpoint picker sheet is open.
    _setDetectionActive(false);
    final chosen = await showModalBottomSheet<String>(
      context: context,
      builder: (sheetContext) {
        final theme = Theme.of(sheetContext);
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
              DashSpace.xl,
              0,
              DashSpace.xl,
              DashSpace.xl,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Switch checkpoint', style: theme.textTheme.titleLarge),
                const SizedBox(height: DashSpace.xs),
                Text(session.eventTitle, style: theme.textTheme.bodySmall),
                const SizedBox(height: DashSpace.md),
                Flexible(
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (final cp in session.checkpoints)
                          Padding(
                            padding: const EdgeInsets.only(
                              bottom: DashSpace.sm,
                            ),
                            child: DashCheckpointCard(
                              label: cp.label,
                              direction: cp.direction,
                              windowLabel: cp.windowLabel,
                              selected: cp.id == _selectedCheckpointId,
                              onTap: () =>
                                  Navigator.of(sheetContext).pop(cp.id),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
    if (!mounted || _phase != _ScanPhase.scanning) return;
    if (chosen != null && chosen != _selectedCheckpointId) {
      session.onSelectCheckpoint!(chosen);
      setState(() {
        _selectedCheckpointId = chosen;
        _inlineMessage = null;
        _toastMessage = null;
      });
    }
    _setDetectionActive(true);
  }

  void _handleProblem(ScannerProblem problem) {
    if (!mounted) return;
    setState(() {
      _problem = problem;
      _inlineMessage = null;
    });
  }

  Future<void> _retryCamera() async {
    setState(() {
      _problem = null;
      _inlineMessage = null;
    });
    if (widget.scannerBuilder != null) return;
    try {
      await _controller.stop();
      await _controller.start();
    } on MobileScannerException catch (error) {
      _handleProblem(
        error.errorCode == MobileScannerErrorCode.permissionDenied
            ? ScannerProblem.permissionDenied
            : ScannerProblem.unavailable,
      );
    } catch (_) {
      _handleProblem(ScannerProblem.unavailable);
    }
  }

  Future<void> _openSettings() async {
    await widget.openSettings();
  }

  Widget _problemPanel(ScannerProblem problem) {
    final denied = problem == ScannerProblem.permissionDenied;
    final theme = Theme.of(context);
    return Container(
      color: theme.scaffoldBackgroundColor,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const DashAlphaStrip(),
          Expanded(
            child: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(DashSpace.xxl),
                child: DashStateCard(
                  icon: denied
                      ? Icons.no_photography_rounded
                      : Icons.videocam_off_rounded,
                  status: DashStatus.error,
                  title: denied ? 'Camera access needed' : 'Camera unavailable',
                  message: denied
                      ? (closedAlpha
                            ? 'Camera permission is required to scan an HNU ID.'
                            : 'Camera permission is required to scan an '
                                  'approved synthetic test QR code.')
                      : 'The camera is unavailable. Check camera access and '
                            'try again.',
                  action: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (denied) ...[
                        Text(
                          'Allow access in Android settings, then return and '
                          'retry.',
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodySmall,
                        ),
                        const SizedBox(height: DashSpace.md),
                        FilledButton.icon(
                          onPressed: _openSettings,
                          icon: const Icon(Icons.settings_outlined),
                          label: const Text('Open app settings'),
                        ),
                        const SizedBox(height: DashSpace.sm),
                        OutlinedButton.icon(
                          onPressed: _retryCamera,
                          icon: const Icon(Icons.refresh_rounded),
                          label: const Text('Retry camera'),
                        ),
                      ] else
                        FilledButton.icon(
                          onPressed: _retryCamera,
                          icon: const Icon(Icons.refresh_rounded),
                          label: const Text('Retry camera'),
                        ),
                      if (Navigator.of(context).canPop()) ...[
                        const SizedBox(height: DashSpace.xs),
                        TextButton(
                          onPressed: () => Navigator.of(context).pop(),
                          child: const Text('Back'),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _topOverlay(BuildContext context) {
    final session = _session;
    final cp = _currentCheckpoint;
    final title =
        session?.eventTitle ??
        widget.contextTitle ??
        (closedAlpha ? 'Scan HNU ID' : 'Scan synthetic Student ID');
    final subtitle = session?.organizationLabel ?? widget.contextSubtitle;
    final canSwitchCheckpoint =
        session != null &&
        _phase == _ScanPhase.scanning &&
        session.checkpoints.length > 1 &&
        session.onSelectCheckpoint != null;

    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xE60F0E14), Color(0x8A0F0E14), Color(0x000F0E14)],
        ),
      ),
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            DashSpace.md,
            DashSpace.sm,
            DashSpace.md,
            DashSpace.lg,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  _OverlayIconButton(
                    tooltip: 'Close scanner',
                    icon: Icons.arrow_back_rounded,
                    onPressed: _phase == _ScanPhase.persisting
                        ? null
                        : () => _terminateSafely(popRoute: true),
                  ),
                  const SizedBox(width: DashSpace.md),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                            height: 1.2,
                          ),
                        ),
                        if (subtitle != null && subtitle.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Text(
                            subtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Color(0xCCFFFFFF),
                              fontSize: 12.5,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: DashSpace.sm),
                  _OverlayIconButton(
                    tooltip: _torchOn
                        ? 'Turn off flashlight'
                        : 'Turn on flashlight',
                    icon: _torchOn
                        ? Icons.flash_on_rounded
                        : Icons.flash_off_rounded,
                    active: _torchOn,
                    onPressed: _problem == null ? _toggleTorch : null,
                  ),
                ],
              ),
              if (session != null && cp != null) ...[
                const SizedBox(height: DashSpace.md - 2),
                Wrap(
                  spacing: DashSpace.sm,
                  runSpacing: DashSpace.sm,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Semantics(
                      button: canSwitchCheckpoint,
                      enabled: canSwitchCheckpoint,
                      label:
                          'Checkpoint ${cp.label}, ${cp.direction}. '
                          '${canSwitchCheckpoint ? "Tap to switch" : "Locked during confirmation"}',
                      child: Material(
                        color: Colors.white.withValues(
                          alpha: canSwitchCheckpoint ? 0.16 : 0.09,
                        ),
                        borderRadius: BorderRadius.circular(DashRadius.pill),
                        child: InkWell(
                          key: const Key('scanner-checkpoint-switcher'),
                          borderRadius: BorderRadius.circular(DashRadius.pill),
                          onTap: canSwitchCheckpoint
                              ? _openCheckpointPicker
                              : null,
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(minHeight: 48),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: DashSpace.md + 2,
                                vertical: DashSpace.sm,
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Flexible(
                                    child: Text(
                                      cp.label,
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 13,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: const Color(0xFF7C3AED),
                                      borderRadius: BorderRadius.circular(5),
                                    ),
                                    child: Text(
                                      cp.direction,
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 10.5,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                  if (session.checkpoints.length > 1) ...[
                                    const SizedBox(width: 4),
                                    Icon(
                                      canSwitchCheckpoint
                                          ? Icons.keyboard_arrow_down_rounded
                                          : Icons.lock_outline_rounded,
                                      size: 16,
                                      color: Colors.white70,
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 11,
                        vertical: 7,
                      ),
                      decoration: BoxDecoration(
                        color: session.isLocalOnly
                            ? const Color(0x38F3D37A)
                            : const Color(0x3898D8F7),
                        borderRadius: BorderRadius.circular(DashRadius.pill),
                        border: Border.all(
                          color: session.isLocalOnly
                              ? const Color(0x70F3D37A)
                              : const Color(0x7098D8F7),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            session.isLocalOnly
                                ? Icons.offline_pin_outlined
                                : Icons.cloud_upload_outlined,
                            size: 14,
                            color: session.isLocalOnly
                                ? const Color(0xFFF3D37A)
                                : const Color(0xFF98D8F7),
                          ),
                          const SizedBox(width: 6),
                          Text(
                            session.isLocalOnly
                                ? 'Local · $_savedCount ${session.savedCountLabel}'
                                : 'Online · $_savedCount ${session.savedCountLabel}',
                            style: TextStyle(
                              color: session.isLocalOnly
                                  ? const Color(0xFFF3D37A)
                                  : const Color(0xFF98D8F7),
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _reticleOverlay() {
    final locked =
        _phase == _ScanPhase.confirming || _phase == _ScanPhase.persisting;
    final cornerColor = locked
        ? const Color(0xFF34D399)
        : const Color(0xFFA78BFA);

    return IgnorePointer(
      child: Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: DashSpace.xxl),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_toastMessage != null && _phase == _ScanPhase.scanning) ...[
                Semantics(
                  liveRegion: true,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: DashSpace.lg,
                      vertical: DashSpace.sm + 2,
                    ),
                    decoration: BoxDecoration(
                      color: _toastWarning
                          ? const Color(0xFF825A00)
                          : const Color(0xFF14633A),
                      borderRadius: BorderRadius.circular(DashRadius.pill),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          _toastWarning
                              ? Icons.warning_amber_rounded
                              : Icons.check_circle_rounded,
                          size: 16,
                          color: Colors.white,
                        ),
                        const SizedBox(width: DashSpace.sm),
                        Flexible(
                          child: Text(
                            _toastMessage!,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: DashSpace.lg),
              ],
              SizedBox(
                width: 224,
                height: 224,
                child: CustomPaint(
                  painter: _ReticlePainter(color: cornerColor),
                  child: locked
                      ? const Center(
                          child: Padding(
                            padding: EdgeInsets.all(DashSpace.lg),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.check_circle_rounded,
                                  color: Color(0xFF34D399),
                                  size: 20,
                                ),
                                SizedBox(width: 6),
                                Flexible(
                                  child: Text(
                                    'QR captured',
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: Color(0xFF34D399),
                                      fontWeight: FontWeight.w700,
                                      fontSize: 13,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        )
                      : null,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _bottomDock() {
    final session = _session;
    return Container(
      color: const Color(0xEE14131A),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            DashSpace.lg,
            DashSpace.md,
            DashSpace.lg,
            DashSpace.md,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_inlineMessage != null) ...[
                Semantics(
                  liveRegion: true,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: DashSpace.md,
                      vertical: DashSpace.sm + 2,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFF48252A),
                      borderRadius: BorderRadius.circular(DashRadius.md),
                      border: Border.all(
                        color: const Color(0xFFFFB4B8).withValues(alpha: 0.4),
                      ),
                    ),
                    child: Row(
                      children: [
                        const Icon(
                          Icons.error_outline_rounded,
                          size: 18,
                          color: Color(0xFFFFB4B8),
                        ),
                        const SizedBox(width: DashSpace.sm),
                        Expanded(
                          child: Text(
                            _inlineMessage!,
                            style: const TextStyle(
                              color: Color(0xFFFFB4B8),
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: DashSpace.md),
              ],
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: DashSpace.md,
                runSpacing: DashSpace.sm,
                children: [
                  Text(
                    closedAlpha
                        ? 'Scan one HNU ID QR · No image saved'
                        : 'Approved synthetic test QR only · No image saved',
                    style: const TextStyle(
                      color: Color(0xCCFFFFFF),
                      fontSize: 12.5,
                    ),
                  ),
                  if (session != null)
                    OutlinedButton(
                      onPressed: _phase == _ScanPhase.persisting
                          ? null
                          : () => _terminateSafely(popRoute: true),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.white,
                        side: const BorderSide(color: Color(0x55FFFFFF)),
                        minimumSize: const Size(48, 48),
                      ),
                      child: const Text('Stop scanning'),
                    ),
                ],
              ),
              const SizedBox(height: DashSpace.sm),
              Text(
                compactDisclosureText,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: Color(0xFFF3D37A),
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _inlineSheetOverlay(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final session = _session!;
    final obs = _pending;
    final isError = _phase == _ScanPhase.error;
    final isPersisting = _phase == _ScanPhase.persisting;
    final needsWarning =
        obs != null && obs.requiresWarningAck && !_warningAcknowledged;

    return Positioned.fill(
      child: ColoredBox(
        color: const Color(0x990C0B12),
        child: Align(
          alignment: Alignment.bottomCenter,
          child: Material(
            color: scheme.surface,
            borderRadius: const BorderRadius.vertical(
              top: Radius.circular(DashRadius.xl),
            ),
            elevation: 8,
            child: SafeArea(
              top: false,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(context).height * 0.72,
                ),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(
                    DashSpace.xl,
                    DashSpace.md,
                    DashSpace.xl,
                    DashSpace.xl,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Center(
                        child: Container(
                          width: 40,
                          height: 4,
                          decoration: BoxDecoration(
                            color: scheme.outlineVariant,
                            borderRadius: BorderRadius.circular(99),
                          ),
                        ),
                      ),
                      const SizedBox(height: DashSpace.md),
                      if (isError) ...[
                        DashNotice(
                          status: DashStatus.error,
                          icon: Icons.error_outline_rounded,
                          title: _errorTitle ?? 'Scan error',
                          message:
                              _errorMessage ??
                              'This scan could not be saved safely.',
                        ),
                        const SizedBox(height: DashSpace.lg),
                        Wrap(
                          spacing: DashSpace.sm,
                          runSpacing: DashSpace.sm,
                          children: [
                            OutlinedButton(
                              onPressed: () => _terminateSafely(popRoute: true),
                              child: const Text('Close scanner'),
                            ),
                            FilledButton(
                              onPressed: _cancelPendingAndRearm,
                              child: const Text('Dismiss and resume'),
                            ),
                          ],
                        ),
                      ] else if (obs != null && needsWarning) ...[
                        Wrap(
                          spacing: DashSpace.sm,
                          runSpacing: DashSpace.xs,
                          alignment: WrapAlignment.spaceBetween,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                              obs.warningTitle ?? 'Schedule warning',
                              style: theme.textTheme.titleLarge,
                            ),
                            const DashStatusPill(
                              status: DashStatus.warning,
                              icon: Icons.warning_amber_rounded,
                              label: 'Outside window',
                            ),
                          ],
                        ),
                        const SizedBox(height: DashSpace.md),
                        DashNotice(
                          status: DashStatus.warning,
                          icon: Icons.schedule_rounded,
                          title: 'Check planned timing',
                          message:
                              obs.warningMessage ??
                              'Continue collecting unverified local evidence?',
                        ),
                        const SizedBox(height: DashSpace.md),
                        DashSummaryBox(
                          children: [
                            DashKeyValueRow(
                              label: 'Student ID',
                              value: obs.maskedStudentId,
                              highlight: true,
                            ),
                            DashKeyValueRow(
                              label: 'Checkpoint',
                              value:
                                  '${obs.checkpointLabel} (${obs.checkpointDirection})',
                            ),
                          ],
                        ),
                        const SizedBox(height: DashSpace.lg),
                        _SheetActionBar(
                          cancelLabel: 'Cancel',
                          confirmLabel: 'Continue',
                          busy: false,
                          onCancel: _cancelPendingAndRearm,
                          onConfirm: _acknowledgeWarning,
                        ),
                      ] else if (obs != null) ...[
                        Wrap(
                          spacing: DashSpace.sm,
                          runSpacing: DashSpace.xs,
                          alignment: WrapAlignment.spaceBetween,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                              session.confirmTitle,
                              style: theme.textTheme.titleLarge,
                            ),
                            DashStatusPill(
                              status: session.isLocalOnly
                                  ? DashStatus.warning
                                  : DashStatus.info,
                              icon: session.isLocalOnly
                                  ? Icons.offline_pin_outlined
                                  : Icons.cloud_upload_outlined,
                              label: session.isLocalOnly
                                  ? 'Local only'
                                  : 'Online submit',
                            ),
                          ],
                        ),
                        const SizedBox(height: DashSpace.md),
                        DashSummaryBox(
                          children: [
                            DashKeyValueRow(
                              label: 'Student ID',
                              value: obs.maskedStudentId,
                              highlight: true,
                            ),
                            DashKeyValueRow(
                              label: 'Event',
                              value: session.eventTitle,
                            ),
                            DashKeyValueRow(
                              label: 'Organization',
                              value: session.organizationLabel,
                            ),
                            DashKeyValueRow(
                              label: 'Checkpoint',
                              value:
                                  '${obs.checkpointLabel} (${obs.checkpointDirection})',
                            ),
                          ],
                        ),
                        const SizedBox(height: DashSpace.md),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Padding(
                              padding: const EdgeInsets.only(top: 2),
                              child: Icon(
                                Icons.info_outline_rounded,
                                size: 16,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                            const SizedBox(width: DashSpace.sm),
                            Expanded(
                              child: Text(
                                session.confirmNotice,
                                style: theme.textTheme.bodySmall,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: DashSpace.lg),
                        _SheetActionBar(
                          cancelLabel: 'Cancel',
                          confirmLabel: session.confirmActionLabel,
                          busy: isPersisting,
                          onCancel: isPersisting
                              ? null
                              : _cancelPendingAndRearm,
                          onConfirm: isPersisting ? null : _confirmPending,
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  void dispose() {
    _terminateSafely(popRoute: false);
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_accountSub?.cancel());
    _toastTimer?.cancel();
    unawaited(_controller.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final builder = widget.scannerBuilder;
    final showSheet =
        _session != null &&
        (_phase == _ScanPhase.confirming ||
            _phase == _ScanPhase.persisting ||
            _phase == _ScanPhase.error);
    final canPop = _phase == _ScanPhase.scanning || _phase == _ScanPhase.closed;

    final overlayStyle = _problem == null
        ? SystemUiOverlayStyle.light.copyWith(
            statusBarColor: Colors.transparent,
            systemNavigationBarColor: Colors.transparent,
            systemNavigationBarIconBrightness: Brightness.light,
          )
        : (Theme.of(context).brightness == Brightness.dark
              ? SystemUiOverlayStyle.light
              : SystemUiOverlayStyle.dark);

    return PopScope<Object?>(
      canPop: canPop,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_phase == _ScanPhase.confirming || _phase == _ScanPhase.error) {
          _cancelPendingAndRearm();
        }
      },
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: overlayStyle,
        child: Scaffold(
          backgroundColor: _problem != null
              ? Theme.of(context).scaffoldBackgroundColor
              : const Color(0xFF0F0E14),
          appBar: _problem != null
              ? AppBar(
                  title: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        _session?.eventTitle ??
                            widget.contextTitle ??
                            (closedAlpha
                                ? 'Scan HNU ID'
                                : 'Scan synthetic Student ID'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (_currentCheckpoint != null)
                        Text(
                          '${_currentCheckpoint!.label} '
                          '(${_currentCheckpoint!.direction})',
                          style: Theme.of(context).textTheme.bodySmall,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                    ],
                  ),
                )
              : null,
          body: _problem != null
              ? _problemPanel(_problem!)
              : Stack(
                  fit: StackFit.expand,
                  children: [
                    if (builder != null)
                      builder(context, _handleValue, _handleProblem)
                    else
                      MobileScanner(
                        controller: _controller,
                        onDetect: _onBarcodeCapture,
                        errorBuilder: (context, error) {
                          final problem =
                              error.errorCode ==
                                  MobileScannerErrorCode.permissionDenied
                              ? ScannerProblem.permissionDenied
                              : ScannerProblem.unavailable;
                          WidgetsBinding.instance.addPostFrameCallback((_) {
                            if (_problem != problem) _handleProblem(problem);
                          });
                          return const ColoredBox(color: Color(0xFF0F0E14));
                        },
                      ),
                    _reticleOverlay(),
                    Positioned(
                      top: 0,
                      left: 0,
                      right: 0,
                      child: _topOverlay(context),
                    ),
                    if (!showSheet)
                      Positioned(
                        bottom: 0,
                        left: 0,
                        right: 0,
                        child: _bottomDock(),
                      ),
                    if (_phase == _ScanPhase.observing)
                      const Positioned.fill(
                        child: ColoredBox(
                          color: Color(0x660C0B12),
                          child: Center(
                            child: CircularProgressIndicator(
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ),
                    if (showSheet) _inlineSheetOverlay(context),
                  ],
                ),
        ),
      ),
    );
  }
}

class _OverlayIconButton extends StatelessWidget {
  const _OverlayIconButton({
    required this.tooltip,
    required this.icon,
    required this.onPressed,
    this.active = false,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback? onPressed;
  final bool active;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: active
            ? const Color(0xFF7C3AED)
            : Colors.white.withValues(alpha: 0.16),
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onPressed,
          child: SizedBox(
            width: 48,
            height: 48,
            child: Icon(icon, color: Colors.white, size: 22),
          ),
        ),
      ),
    );
  }
}

class _SheetActionBar extends StatelessWidget {
  const _SheetActionBar({
    required this.cancelLabel,
    required this.confirmLabel,
    required this.busy,
    required this.onCancel,
    required this.onConfirm,
  });

  final String cancelLabel;
  final String confirmLabel;
  final bool busy;
  final VoidCallback? onCancel;
  final VoidCallback? onConfirm;

  @override
  Widget build(BuildContext context) {
    final confirmButton = FilledButton(
      onPressed: onConfirm,
      child: busy
          ? const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(
                strokeWidth: 2.2,
                color: Colors.white,
              ),
            )
          : Text(confirmLabel),
    );
    final cancelButton = OutlinedButton(
      onPressed: onCancel,
      child: Text(cancelLabel),
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final scale = MediaQuery.textScalerOf(context).scale(14);
        if (constraints.maxWidth < 310 || scale >= 20) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              confirmButton,
              const SizedBox(height: DashSpace.sm),
              cancelButton,
            ],
          );
        }
        return Row(
          children: [
            Expanded(flex: 2, child: cancelButton),
            const SizedBox(width: DashSpace.md),
            Expanded(flex: 3, child: confirmButton),
          ],
        );
      },
    );
  }
}

class _ReticlePainter extends CustomPainter {
  const _ReticlePainter({required this.color});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final borderPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.20)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    final rect = Offset.zero & size;
    const radius = Radius.circular(24);
    canvas.drawRRect(RRect.fromRectAndRadius(rect, radius), borderPaint);

    final cornerPaint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round;

    const len = 30.0;
    const r = 24.0;
    // Top-left
    canvas.drawPath(
      Path()
        ..moveTo(0, len)
        ..lineTo(0, r)
        ..arcToPoint(const Offset(r, 0), radius: radius)
        ..lineTo(len, 0),
      cornerPaint,
    );
    // Top-right
    canvas.drawPath(
      Path()
        ..moveTo(size.width - len, 0)
        ..lineTo(size.width - r, 0)
        ..arcToPoint(Offset(size.width, r), radius: radius)
        ..lineTo(size.width, len),
      cornerPaint,
    );
    // Bottom-left
    canvas.drawPath(
      Path()
        ..moveTo(0, size.height - len)
        ..lineTo(0, size.height - r)
        ..arcToPoint(Offset(r, size.height), radius: radius, clockwise: false)
        ..lineTo(len, size.height),
      cornerPaint,
    );
    // Bottom-right
    canvas.drawPath(
      Path()
        ..moveTo(size.width - len, size.height)
        ..lineTo(size.width - r, size.height)
        ..arcToPoint(
          Offset(size.width, size.height - r),
          radius: radius,
          clockwise: false,
        )
        ..lineTo(size.width, size.height - len),
      cornerPaint,
    );
  }

  @override
  bool shouldRepaint(covariant _ReticlePainter oldDelegate) =>
      oldDelegate.color != color;
}
