import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:permission_handler/permission_handler.dart';

import 'dash_theme.dart';
import 'development_scan_policy.dart';
import 'secure_attendance_store.dart';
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
    this.studentFullName,
    this.studentYearLevel,
    this.rosterDisplayLease,
    this.warningTitle,
    this.warningMessage,
    this.requiresWarningAck = false,
  });

  final String studentId;
  final String maskedStudentId;
  final String checkpointLabel;
  final String checkpointDirection;

  /// Presentation-only student display metadata when provided by an authorized
  /// projection or synthetic test fixture. Never used as local eligibility.
  final String? studentFullName;
  final String? studentYearLevel;
  final RosterDisplayLease? rosterDisplayLease;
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

/// Signals that a scan was suppressed because a demonstrably redundant capture
/// already exists for the current scope.
class ScannerDuplicateException implements Exception {
  const ScannerDuplicateException(this.message);

  final String message;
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
    this.openSettings = defaultOpenSettings,
    this.onObservation,
    this.session,
    this.contextTitle,
    this.contextSubtitle,
    this.onAwaitingSettingsChanged,
  });

  static Future<bool> defaultOpenSettings() => openAppSettings();

  final ScannerSurfaceBuilder? scannerBuilder;
  final Future<bool> Function() openSettings;
  final Future<void> Function(String studentId)? onObservation;
  final ScannerSessionConfig? session;
  final String? contextTitle;
  final String? contextSubtitle;
  final ValueChanged<bool>? onAwaitingSettingsChanged;

  @override
  State<StudentQrScannerPage> createState() => _StudentQrScannerPageState();
}

class _StudentQrScannerPageState extends State<StudentQrScannerPage>
    with WidgetsBindingObserver {
  late MobileScannerController _controller;
  StreamSubscription<String?>? _accountSub;
  bool _checkpointPickerOpen = false;

  _ScanPhase _phase = _ScanPhase.scanning;
  bool _foreground = true;
  bool _detectionActive = true;
  bool _torchOn = false;

  ScannerProblem? _problem;
  bool _openedSettingsForPermission = false;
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
  String? _suppressedDuplicateStudentId;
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
    _controller = _newController();
    _accountSub = _session?.accountChanges?.listen((_) {
      _suppressedDuplicateStudentId = null;
      final valid = _session?.isSessionValid?.call() ?? false;
      if (!valid) {
        _terminateSafely(popRoute: true);
      }
    });
  }

  @override
  void didUpdateWidget(covariant StudentQrScannerPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.session != oldWidget.session ||
        widget.session?.initialCheckpointId !=
            oldWidget.session?.initialCheckpointId) {
      _suppressedDuplicateStudentId = null;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
  }

  MobileScannerController _newController() => MobileScannerController(
    detectionSpeed: DetectionSpeed.noDuplicates,
    formats: const [BarcodeFormat.qrCode],
    returnImage: false,
  );

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _foreground = true;
      _suppressedDuplicateStudentId = null;
      if (_phase == _ScanPhase.scanning && !_checkpointPickerOpen) {
        if (_problem == ScannerProblem.permissionDenied &&
            _openedSettingsForPermission) {
          _openedSettingsForPermission = false;
          widget.onAwaitingSettingsChanged?.call(false);
          if (_session?.isSessionValid != null &&
              !_session!.isSessionValid!()) {
            _terminateSafely(popRoute: true);
            return;
          }
          unawaited(_retryCamera());
        } else if (_problem == null) {
          _setDetectionActive(true);
        }
      }
      return;
    }
    _foreground = false;
    _suppressedDuplicateStudentId = null;
    if (state == AppLifecycleState.inactive) {
      _suspendForInactive();
      return;
    }
    if (_openedSettingsForPermission &&
        _problem == ScannerProblem.permissionDenied &&
        _phase == _ScanPhase.scanning) {
      // User explicitly left for system app settings to grant camera access.
      // No student identity or pending scan is visible; keep the route so
      // returning from settings can safely recheck session & restart camera.
      _toastTimer?.cancel();
      _setDetectionActive(false);
      unawaited(_safeStopCamera());
      return;
    }
    _terminateSafely(popRoute: true);
  }

  void _suspendForInactive() {
    if (_phase == _ScanPhase.closed) return;
    _suppressedDuplicateStudentId = null;
    _toastTimer?.cancel();
    _setDetectionActive(false);
    if (_phase == _ScanPhase.persisting) {
      // Hide visible student identity immediately without fencing the in-flight
      // commit so _confirmPending() transitions cleanly out of persisting.
      _pending = null;
      _warningAcknowledged = false;
      if (mounted) {
        setState(() {});
      }
      return;
    }
    if (_phase == _ScanPhase.scanning && _checkpointPickerOpen) {
      return;
    }
    final hadPending =
        _phase == _ScanPhase.observing ||
        _phase == _ScanPhase.confirming ||
        _phase == _ScanPhase.error;
    _sessionEpoch++;
    _pending = null;
    _warningAcknowledged = false;
    if (hadPending) {
      _phase = _ScanPhase.scanning;
      try {
        _session?.onCancel();
      } catch (_) {
        // Ignore cancellation errors during transient focus loss.
      }
    }
    if (mounted) {
      setState(() {});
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
    if (!_detectionActive ||
        !_foreground ||
        _phase != _ScanPhase.scanning ||
        !mounted) {
      return;
    }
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
    _suppressedDuplicateStudentId = null;
    final hadPending =
        _phase == _ScanPhase.observing ||
        _phase == _ScanPhase.confirming ||
        _phase == _ScanPhase.error;
    _phase = _ScanPhase.closed;
    if (_openedSettingsForPermission) {
      _openedSettingsForPermission = false;
      widget.onAwaitingSettingsChanged?.call(false);
    }
    _pending = null;
    _warningAcknowledged = false;
    _toastTimer?.cancel();
    _setDetectionActive(false);
    if (popRoute && mounted) {
      setState(() {});
    }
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
    if (!_detectionActive ||
        _phase != _ScanPhase.scanning ||
        !_foreground ||
        !mounted) {
      return;
    }
    if (capture.barcodes.length != 1) {
      unawaited(HapticFeedback.heavyImpact());
      setState(() => _inlineMessage = 'Show one Student ID QR code at a time.');
      return;
    }
    _handleValue(capture.barcodes.single.rawValue);
  }

  Future<void> _handleValue(String? rawValue) async {
    if (!_detectionActive ||
        _phase != _ScanPhase.scanning ||
        !_foreground ||
        !mounted) {
      return;
    }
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

    if (_suppressedDuplicateStudentId != null) {
      if (studentId == _suppressedDuplicateStudentId) {
        return;
      }
      _suppressedDuplicateStudentId = null;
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
    } on ScannerDuplicateException catch (e) {
      if (!mounted ||
          !_foreground ||
          epoch != _sessionEpoch ||
          _phase != _ScanPhase.observing ||
          (session.isSessionValid != null && !session.isSessionValid!())) {
        session.onCancel();
        return;
      }
      session.onCancel();
      _suppressedDuplicateStudentId = studentId;
      unawaited(HapticFeedback.selectionClick());
      _showToast(e.message, isWarning: true);
      setState(() {
        _pending = null;
        _warningAcknowledged = false;
        _errorTitle = null;
        _errorMessage = null;
        _phase = _ScanPhase.scanning;
      });
      if (_foreground && !_checkpointPickerOpen) {
        _setDetectionActive(true);
      }
    } catch (_) {
      _suppressedDuplicateStudentId = null;
      session.onCancel();
      if (!mounted || epoch != _sessionEpoch || _phase == _ScanPhase.closed) {
        return;
      }
      setState(() {
        _pending = null;
        _warningAcknowledged = false;
        _phase = _ScanPhase.error;
        _errorTitle = 'Couldn\'t prepare scan';
        _errorMessage =
            'Something went wrong while preparing this scan. Try scanning '
            'again or finish scanning.';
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
        _errorTitle = 'Please scan again';
        _errorMessage = 'That scan timed out. Tap Try again and scan the ID.';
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
    final confirmingStudentId = _pending!.studentId;
    final epoch = ++_sessionEpoch;
    setState(() => _phase = _ScanPhase.persisting);
    try {
      final result = await session.onConfirm();
      if (!mounted ||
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
      // Re-arm detection only AFTER persistence succeeded and while foregrounded.
      if (_foreground && !_checkpointPickerOpen) {
        _setDetectionActive(true);
      }
    } on ScannerDuplicateException catch (e) {
      if (!mounted ||
          epoch != _sessionEpoch ||
          _phase != _ScanPhase.persisting) {
        return;
      }
      session.onCancel();
      if (session.isSessionValid != null && !session.isSessionValid!()) {
        _terminateSafely(popRoute: true);
        return;
      }
      if (!_foreground) {
        _suppressedDuplicateStudentId = null;
        setState(() {
          _pending = null;
          _warningAcknowledged = false;
          _errorTitle = null;
          _errorMessage = null;
          _phase = _ScanPhase.scanning;
        });
        return;
      }
      _suppressedDuplicateStudentId = confirmingStudentId;
      unawaited(HapticFeedback.selectionClick());
      _showToast(e.message, isWarning: true);
      setState(() {
        _pending = null;
        _warningAcknowledged = false;
        _errorTitle = null;
        _errorMessage = null;
        _phase = _ScanPhase.scanning;
      });
      if (_foreground && !_checkpointPickerOpen) {
        _setDetectionActive(true);
      }
    } catch (_) {
      _suppressedDuplicateStudentId = null;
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
        _errorTitle = 'Couldn\'t save scan';
        _errorMessage =
            'This scan wasn\'t saved, but your earlier saved scans are safe. '
            'Tap Try again to resume scanning.';
      });
    }
  }

  void _cancelPendingAndRearm() {
    if (_phase != _ScanPhase.confirming && _phase != _ScanPhase.error) return;
    _sessionEpoch++;
    _suppressedDuplicateStudentId = null;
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
        !_detectionActive ||
        _phase != _ScanPhase.scanning ||
        session.onSelectCheckpoint == null ||
        session.checkpoints.length <= 1) {
      return;
    }
    // Synchronously lock out QR callbacks while the checkpoint picker is open.
    final epoch = ++_sessionEpoch;
    _suppressedDuplicateStudentId = null;
    _setDetectionActive(false);
    _checkpointPickerOpen = true;
    String? chosen;
    try {
      chosen = await showModalBottomSheet<String>(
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
    } finally {
      _checkpointPickerOpen = false;
    }
    if (!mounted ||
        !_foreground ||
        epoch != _sessionEpoch ||
        _phase != _ScanPhase.scanning) {
      return;
    }
    try {
      if (chosen != null && chosen != _selectedCheckpointId) {
        session.onSelectCheckpoint!(chosen);
        _suppressedDuplicateStudentId = null;
        setState(() {
          _selectedCheckpointId = chosen;
          _inlineMessage = null;
          _toastMessage = null;
        });
      }
    } finally {
      if (mounted &&
          _foreground &&
          epoch == _sessionEpoch &&
          _phase == _ScanPhase.scanning) {
        _setDetectionActive(true);
      }
    }
  }

  void _handleProblem(ScannerProblem problem) {
    if (!mounted) return;
    _setDetectionActive(false);
    setState(() {
      _problem = problem;
      _inlineMessage = null;
    });
  }

  Future<void> _retryCamera() async {
    if (!mounted || !_foreground || _phase != _ScanPhase.scanning) return;
    _suppressedDuplicateStudentId = null;
    if (_openedSettingsForPermission) {
      _openedSettingsForPermission = false;
      widget.onAwaitingSettingsChanged?.call(false);
    }
    if (widget.scannerBuilder == null) {
      // Replace the failed controller so remounting MobileScanner starts from a
      // clean state without stale MobileScannerState.error re-triggering
      // errorBuilder on the first frame.
      final old = _controller;
      _controller = _newController();
      unawaited(old.dispose());
    }
    setState(() {
      _problem = null;
      _inlineMessage = null;
    });
    if (widget.scannerBuilder != null) {
      _setDetectionActive(true);
      return;
    }
    _detectionActive = true;
    _session?.onDetectionActiveChanged?.call(true);
  }

  Future<void> _openSettings() async {
    if (_problem == ScannerProblem.permissionDenied) {
      _openedSettingsForPermission = true;
      widget.onAwaitingSettingsChanged?.call(true);
    }
    try {
      final opened = await widget.openSettings();
      if (!opened && _openedSettingsForPermission && mounted) {
        _openedSettingsForPermission = false;
        widget.onAwaitingSettingsChanged?.call(false);
      }
    } catch (_) {
      if (_openedSettingsForPermission) {
        _openedSettingsForPermission = false;
        widget.onAwaitingSettingsChanged?.call(false);
      }
    }
  }

  Widget _problemPanel(ScannerProblem problem) {
    final denied = problem == ScannerProblem.permissionDenied;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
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
                  title: denied
                      ? 'Camera access needed'
                      : 'Camera couldn\'t start',
                  message: denied
                      ? (closedAlpha
                            ? 'HNU DASH needs camera access to scan student HNU IDs.'
                            : 'HNU DASH needs camera access to scan approved test QR codes.')
                      : 'Close any other app using the camera, then try again.',
                  action: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (denied) ...[
                        DecoratedBox(
                          decoration: BoxDecoration(
                            color: scheme.surfaceContainer,
                            borderRadius: BorderRadius.circular(DashRadius.md),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.all(DashSpace.md),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'How to turn on camera access',
                                  style: theme.textTheme.labelLarge,
                                ),
                                const SizedBox(height: DashSpace.xs + 2),
                                Text(
                                  '1. Tap Open settings below.\n'
                                  '2. Open Permissions → Camera and choose Allow while using the app.\n'
                                  '3. Return here and the camera will restart automatically.',
                                  style: theme.textTheme.bodySmall,
                                ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(height: DashSpace.md),
                        FilledButton.icon(
                          onPressed: _openSettings,
                          icon: const Icon(Icons.settings_outlined),
                          label: const Text('Open settings'),
                        ),
                        const SizedBox(height: DashSpace.sm),
                        OutlinedButton.icon(
                          onPressed: _retryCamera,
                          icon: const Icon(Icons.refresh_rounded),
                          label: const Text('Check camera again'),
                        ),
                      ] else
                        FilledButton.icon(
                          onPressed: _retryCamera,
                          icon: const Icon(Icons.refresh_rounded),
                          label: const Text('Try camera again'),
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

  Widget _topChrome(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final session = _session;
    final cp = _currentCheckpoint;
    final title =
        session?.eventTitle ??
        widget.contextTitle ??
        (closedAlpha ? 'Scan HNU ID' : 'Scan synthetic Student ID');
    final subtitle = session?.organizationLabel ?? widget.contextSubtitle;
    final canSwitchCheckpoint =
        session != null &&
        _detectionActive &&
        _phase == _ScanPhase.scanning &&
        session.checkpoints.length > 1 &&
        session.onSelectCheckpoint != null;

    return DecoratedBox(
      decoration: BoxDecoration(
        color: scheme.surface,
        border: Border(bottom: BorderSide(color: scheme.outlineVariant)),
      ),
      child: SafeArea(
        bottom: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.38,
          ),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(
              DashSpace.md,
              DashSpace.sm,
              DashSpace.md,
              DashSpace.md,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    _ChromeIconButton(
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
                            style: theme.textTheme.titleMedium?.copyWith(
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
                              style: theme.textTheme.bodySmall,
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(width: DashSpace.sm),
                    _ChromeIconButton(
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
                  const SizedBox(height: DashSpace.sm + 2),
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
                          color: canSwitchCheckpoint
                              ? scheme.surfaceContainer
                              : scheme.surfaceContainerLow,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(
                              DashRadius.pill,
                            ),
                            side: BorderSide(
                              color: canSwitchCheckpoint
                                  ? scheme.outline
                                  : scheme.outlineVariant,
                            ),
                          ),
                          child: InkWell(
                            key: const Key('scanner-checkpoint-switcher'),
                            borderRadius: BorderRadius.circular(
                              DashRadius.pill,
                            ),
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
                                        style: theme.textTheme.labelLarge
                                            ?.copyWith(color: scheme.onSurface),
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    DashDirectionBadge(direction: cp.direction),
                                    if (session.checkpoints.length > 1) ...[
                                      const SizedBox(width: 4),
                                      Icon(
                                        canSwitchCheckpoint
                                            ? Icons.keyboard_arrow_down_rounded
                                            : Icons.lock_outline_rounded,
                                        size: 16,
                                        color: scheme.onSurfaceVariant,
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      DashStatusPill(
                        status: session.isLocalOnly
                            ? DashStatus.warning
                            : DashStatus.info,
                        icon: session.isLocalOnly
                            ? Icons.offline_pin_outlined
                            : Icons.cloud_upload_outlined,
                        label: session.isLocalOnly
                            ? 'Offline · $_savedCount ${session.savedCountLabel}'
                            : 'Online · $_savedCount ${session.savedCountLabel}',
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _reticleOverlay(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dark = scheme.brightness == Brightness.dark;
    final locked =
        _phase == _ScanPhase.confirming || _phase == _ScanPhase.persisting;
    final successColors = dashStatusColors(scheme, DashStatus.success);
    final toastColors = dashStatusColors(
      scheme,
      _toastWarning ? DashStatus.warning : DashStatus.success,
    );
    final cornerColor = locked
        ? (dark ? const Color(0xFF34D399) : const Color(0xFF16A34A))
        : (dark ? const Color(0xFFA78BFA) : const Color(0xFF7C3AED));

    return IgnorePointer(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final availH = (constraints.maxHeight - DashSpace.lg).clamp(
            0.0,
            224.0,
          );
          final availW = (constraints.maxWidth - DashSpace.xxl * 2).clamp(
            0.0,
            224.0,
          );
          final reticleSize = availH < availW ? availH : availW;
          return Stack(
            alignment: Alignment.center,
            children: [
              if (reticleSize >= 64)
                SizedBox(
                  width: reticleSize,
                  height: reticleSize,
                  child: CustomPaint(
                    painter: _ReticlePainter(color: cornerColor),
                    child: locked
                        ? Center(
                            child: Padding(
                              padding: const EdgeInsets.all(DashSpace.lg),
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  color: successColors.background,
                                  borderRadius: BorderRadius.circular(
                                    DashRadius.pill,
                                  ),
                                  border: Border.all(
                                    color: successColors.foreground.withValues(
                                      alpha: 0.35,
                                    ),
                                  ),
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: DashSpace.md,
                                    vertical: DashSpace.xs + 2,
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        Icons.check_circle_rounded,
                                        color: successColors.foreground,
                                        size: 18,
                                      ),
                                      const SizedBox(width: 6),
                                      Flexible(
                                        child: Text(
                                          'QR captured',
                                          overflow: TextOverflow.ellipsis,
                                          style: theme.textTheme.labelLarge
                                              ?.copyWith(
                                                color: successColors.foreground,
                                              ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          )
                        : null,
                  ),
                ),
              if (_toastMessage != null && _phase == _ScanPhase.scanning)
                Align(
                  alignment: Alignment.topCenter,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: DashSpace.md,
                      vertical: DashSpace.sm,
                    ),
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        maxHeight: (constraints.maxHeight - DashSpace.md).clamp(
                          0.0,
                          double.infinity,
                        ),
                      ),
                      child: SingleChildScrollView(
                        child: Semantics(
                          liveRegion: true,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: toastColors.background,
                              borderRadius: BorderRadius.circular(
                                DashRadius.lg,
                              ),
                              border: Border.all(
                                color: toastColors.foreground.withValues(
                                  alpha: 0.35,
                                ),
                              ),
                              boxShadow: [
                                BoxShadow(
                                  color: Colors.black.withValues(alpha: 0.18),
                                  blurRadius: 10,
                                  offset: const Offset(0, 3),
                                ),
                              ],
                            ),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: DashSpace.lg,
                                vertical: DashSpace.sm + 2,
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    _toastWarning
                                        ? Icons.warning_amber_rounded
                                        : Icons.check_circle_rounded,
                                    size: 16,
                                    color: toastColors.foreground,
                                  ),
                                  const SizedBox(width: DashSpace.sm),
                                  Flexible(
                                    child: Text(
                                      _toastMessage!,
                                      style: theme.textTheme.labelLarge
                                          ?.copyWith(
                                            color: toastColors.foreground,
                                          ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  Widget _bottomDock(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final session = _session;
    final errorColors = dashStatusColors(scheme, DashStatus.error);
    final warningColors = dashStatusColors(scheme, DashStatus.warning);

    return DecoratedBox(
      decoration: BoxDecoration(
        color: scheme.surface,
        border: Border(top: BorderSide(color: scheme.outlineVariant)),
      ),
      child: SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.28,
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    DashSpace.lg,
                    DashSpace.md,
                    DashSpace.lg,
                    DashSpace.sm + 2,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (_inlineMessage != null) ...[
                        Semantics(
                          liveRegion: true,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: errorColors.background,
                              borderRadius: BorderRadius.circular(
                                DashRadius.md,
                              ),
                              border: Border.all(
                                color: errorColors.foreground.withValues(
                                  alpha: 0.25,
                                ),
                              ),
                            ),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: DashSpace.md,
                                vertical: DashSpace.sm + 2,
                              ),
                              child: Row(
                                children: [
                                  Icon(
                                    Icons.error_outline_rounded,
                                    size: 18,
                                    color: errorColors.foreground,
                                  ),
                                  const SizedBox(width: DashSpace.sm),
                                  Expanded(
                                    child: Text(
                                      _inlineMessage!,
                                      style: theme.textTheme.bodySmall
                                          ?.copyWith(
                                            color: errorColors.foreground,
                                            fontWeight: FontWeight.w600,
                                          ),
                                    ),
                                  ),
                                ],
                              ),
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
                                ? 'Point camera at a student\'s HNU ID QR code'
                                : 'Point camera at an approved test QR code',
                            style: theme.textTheme.bodySmall,
                          ),
                          if (session != null)
                            OutlinedButton(
                              onPressed: _phase == _ScanPhase.persisting
                                  ? null
                                  : () => _terminateSafely(popRoute: true),
                              child: const Text('Done scanning'),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: warningColors.background,
                    border: Border(
                      top: BorderSide(
                        color: warningColors.foreground.withValues(alpha: 0.18),
                      ),
                    ),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: DashSpace.lg,
                      vertical: DashSpace.sm,
                    ),
                    child: Text(
                      compactDisclosureText,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: warningColors.foreground,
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

  Widget _inlineSheetOverlay(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dark = scheme.brightness == Brightness.dark;
    final session = _session!;
    final obs = _pending;
    final isError = _phase == _ScanPhase.error;
    final isPersisting = _phase == _ScanPhase.persisting;
    final needsWarning =
        obs != null && obs.requiresWarningAck && !_warningAcknowledged;

    return Positioned.fill(
      child: ColoredBox(
        color: Colors.black.withValues(alpha: dark ? 0.64 : 0.38),
        child: Align(
          alignment: Alignment.bottomCenter,
          child: Material(
            color: scheme.surface,
            shape: RoundedRectangleBorder(
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(DashRadius.xl),
              ),
              side: BorderSide(color: scheme.outlineVariant),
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
                              'This scan couldn\'t be saved. Try again.',
                        ),
                        const SizedBox(height: DashSpace.lg),
                        Wrap(
                          spacing: DashSpace.sm,
                          runSpacing: DashSpace.sm,
                          children: [
                            OutlinedButton(
                              onPressed: () => _terminateSafely(popRoute: true),
                              child: const Text('Done scanning'),
                            ),
                            FilledButton(
                              onPressed: _cancelPendingAndRearm,
                              child: const Text('Try again'),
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
                              obs.warningTitle ?? 'Outside scheduled time',
                              style: theme.textTheme.titleLarge,
                            ),
                            const DashStatusPill(
                              status: DashStatus.warning,
                              icon: Icons.warning_amber_rounded,
                              label: 'Outside schedule',
                            ),
                          ],
                        ),
                        const SizedBox(height: DashSpace.md),
                        DashNotice(
                          status: DashStatus.warning,
                          icon: Icons.schedule_rounded,
                          title: 'Check event schedule',
                          message: obs.warningMessage ?? 'This scan is outside the scheduled time. Do you still want to save it?',
                        ),
                        const SizedBox(height: DashSpace.md),
                        DashSummaryBox(
                          children: [
                            RosterIdentityVisibility(
                              lease: obs.rosterDisplayLease,
                              builder: (visible) =>
                                  _ScannerStudentIdentityBlock(
                                    fullName: visible
                                        ? obs.studentFullName
                                        : null,
                                    yearLevel: visible
                                        ? obs.studentYearLevel
                                        : null,
                                  ),
                            ),
                            const Padding(
                              padding: EdgeInsets.symmetric(
                                vertical: DashSpace.sm + 2,
                              ),
                              child: Divider(),
                            ),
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
                          confirmLabel: 'Continue anyway',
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
                                  ? 'Saved on device'
                                  : 'Uploads now',
                            ),
                          ],
                        ),
                        const SizedBox(height: DashSpace.md),
                        DashSummaryBox(
                          children: [
                            RosterIdentityVisibility(
                              lease: obs.rosterDisplayLease,
                              builder: (visible) =>
                                  _ScannerStudentIdentityBlock(
                                    fullName: visible
                                        ? obs.studentFullName
                                        : null,
                                    yearLevel: visible
                                        ? obs.studentYearLevel
                                        : null,
                                  ),
                            ),
                            const Padding(
                              padding: EdgeInsets.symmetric(
                                vertical: DashSpace.sm + 2,
                              ),
                              child: Divider(),
                            ),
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
                            DashKeyValueRow(
                              label: 'Event',
                              value: session.eventTitle,
                            ),
                            DashKeyValueRow(
                              label: 'Organization',
                              value: session.organizationLabel,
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

    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dark = scheme.brightness == Brightness.dark;
    final overlayStyle =
        (dark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark)
            .copyWith(
              statusBarColor: Colors.transparent,
              systemNavigationBarColor: Colors.transparent,
              systemNavigationBarIconBrightness: dark
                  ? Brightness.light
                  : Brightness.dark,
            );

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
          backgroundColor: theme.scaffoldBackgroundColor,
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
                          style: theme.textTheme.bodySmall,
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
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _topChrome(context),
                        Expanded(
                          child: ClipRect(
                            child: Stack(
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
                                              MobileScannerErrorCode
                                                  .permissionDenied
                                          ? ScannerProblem.permissionDenied
                                          : ScannerProblem.unavailable;
                                      WidgetsBinding.instance
                                          .addPostFrameCallback((_) {
                                            if (_problem != problem) {
                                              _handleProblem(problem);
                                            }
                                          });
                                      return ColoredBox(
                                        color: theme.scaffoldBackgroundColor,
                                      );
                                    },
                                  ),
                                _reticleOverlay(context),
                                if (_phase == _ScanPhase.observing)
                                  Positioned.fill(
                                    child: ColoredBox(
                                      color: Colors.black.withValues(
                                        alpha: dark ? 0.56 : 0.34,
                                      ),
                                      child: Center(
                                        child: DecoratedBox(
                                          decoration: BoxDecoration(
                                            color: scheme.surface,
                                            borderRadius: BorderRadius.circular(
                                              DashRadius.md,
                                            ),
                                            border: Border.all(
                                              color: scheme.outlineVariant,
                                            ),
                                          ),
                                          child: const Padding(
                                            padding: EdgeInsets.all(
                                              DashSpace.lg,
                                            ),
                                            child: SizedBox(
                                              width: 24,
                                              height: 24,
                                              child: CircularProgressIndicator(
                                                strokeWidth: 2.5,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                        if (!showSheet) _bottomDock(context),
                      ],
                    ),
                    if (showSheet) _inlineSheetOverlay(context),
                  ],
                ),
        ),
      ),
    );
  }
}

class _ChromeIconButton extends StatelessWidget {
  const _ChromeIconButton({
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
    final scheme = Theme.of(context).colorScheme;
    final dark = scheme.brightness == Brightness.dark;
    final activeBg = dark ? const Color(0xFF7C3AED) : const Color(0xFF6D28D9);
    return Tooltip(
      message: tooltip,
      child: Material(
        color: active ? activeBg : scheme.surfaceContainer,
        shape: CircleBorder(
          side: BorderSide(color: active ? activeBg : scheme.outlineVariant),
        ),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onPressed,
          child: SizedBox(
            width: 48,
            height: 48,
            child: Icon(
              icon,
              color: active ? Colors.white : scheme.onSurface,
              size: 22,
            ),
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
    final rect = Offset.zero & size;
    const radius = Radius.circular(24);
    final frameHalo = Paint()
      ..color = Colors.black.withValues(alpha: 0.28)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3;
    final borderPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.45)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    canvas.drawRRect(RRect.fromRectAndRadius(rect, radius), frameHalo);
    canvas.drawRRect(RRect.fromRectAndRadius(rect, radius), borderPaint);

    final cornerHalo = Paint()
      ..color = Colors.black.withValues(alpha: 0.35)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 6.5
      ..strokeCap = StrokeCap.round;
    final cornerPaint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round;

    const len = 30.0;
    const r = 24.0;
    final corners = [
      Path()
        ..moveTo(0, len)
        ..lineTo(0, r)
        ..arcToPoint(const Offset(r, 0), radius: radius)
        ..lineTo(len, 0),
      Path()
        ..moveTo(size.width - len, 0)
        ..lineTo(size.width - r, 0)
        ..arcToPoint(Offset(size.width, r), radius: radius)
        ..lineTo(size.width, len),
      Path()
        ..moveTo(0, size.height - len)
        ..lineTo(0, size.height - r)
        ..arcToPoint(Offset(r, size.height), radius: radius, clockwise: false)
        ..lineTo(len, size.height),
      Path()
        ..moveTo(size.width - len, size.height)
        ..lineTo(size.width - r, size.height)
        ..arcToPoint(
          Offset(size.width, size.height - r),
          radius: radius,
          clockwise: false,
        )
        ..lineTo(size.width, size.height - len),
    ];
    for (final path in corners) {
      canvas.drawPath(path, cornerHalo);
      canvas.drawPath(path, cornerPaint);
    }
  }

  @override
  bool shouldRepaint(covariant _ReticlePainter oldDelegate) =>
      oldDelegate.color != color;
}

/// Keeps a displayed identity within its original metadata deadline without
/// changing the pending scan or requiring network access.
class RosterIdentityVisibility extends StatefulWidget {
  const RosterIdentityVisibility({
    super.key,
    required this.lease,
    required this.builder,
  });

  final RosterDisplayLease? lease;
  final Widget Function(bool visible) builder;

  @override
  State<RosterIdentityVisibility> createState() =>
      _RosterIdentityVisibilityState();
}

class _RosterIdentityVisibilityState extends State<RosterIdentityVisibility> {
  Timer? _timer;
  bool _expired = false;

  @override
  void initState() {
    super.initState();
    widget.lease?.validity.addListener(_invalidate);
    _scheduleExpiry();
  }

  @override
  void didUpdateWidget(RosterIdentityVisibility oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.lease, widget.lease)) {
      oldWidget.lease?.validity.removeListener(_invalidate);
      widget.lease?.validity.addListener(_invalidate);
      _scheduleExpiry();
    }
  }

  void _invalidate() {
    if (!mounted) return;
    _timer?.cancel();
    setState(() => _expired = true);
  }

  void _scheduleExpiry() {
    _timer?.cancel();
    final remaining = widget.lease?.remaining;
    _expired = remaining != null && remaining <= Duration.zero;
    if (remaining != null && !_expired) {
      _timer = Timer(remaining, _invalidate);
    }
  }

  @override
  Widget build(BuildContext context) => widget.builder(
    !_expired &&
        (widget.lease?.remaining ?? const Duration(seconds: 1)) > Duration.zero,
  );

  @override
  void dispose() {
    _timer?.cancel();
    widget.lease?.validity.removeListener(_invalidate);
    super.dispose();
  }
}

class _ScannerStudentIdentityBlock extends StatelessWidget {
  const _ScannerStudentIdentityBlock({this.fullName, this.yearLevel});

  final String? fullName;
  final String? yearLevel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final cleanName = fullName?.trim();
    final cleanYear = yearLevel?.trim();
    final hasName = cleanName != null && cleanName.isNotEmpty;

    if (!hasName) {
      return Row(
        key: const Key('scanner-student-identity-unavailable'),
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: scheme.surface,
              shape: BoxShape.circle,
              border: Border.all(color: scheme.outlineVariant),
            ),
            alignment: Alignment.center,
            child: Icon(
              Icons.person_off_outlined,
              size: 18,
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(width: DashSpace.md - 2),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Student details unavailable',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  'Name and year level aren\'t available right now. Check the '
                  'student\'s physical ID before saving.',
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ),
          ),
        ],
      );
    }

    return Column(
      key: const Key('scanner-student-identity-resolved'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          cleanName,
          style: theme.textTheme.titleLarge?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: DashSpace.xs + 2),
        DecoratedBox(
          decoration: BoxDecoration(
            color: scheme.primaryContainer,
            borderRadius: BorderRadius.circular(DashRadius.pill),
            border: Border.all(color: scheme.primary.withValues(alpha: 0.25)),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: DashSpace.md - 2,
              vertical: DashSpace.xs,
            ),
            child: Text(
              (cleanYear != null && cleanYear.isNotEmpty)
                  ? cleanYear
                  : 'Year level unavailable',
              style: theme.textTheme.labelMedium?.copyWith(
                color: scheme.onPrimaryContainer,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ),
      ],
    );
  }
}
