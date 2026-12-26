import 'dart:async';

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'account_identity.dart';
import 'dash_theme.dart';
import 'entry_v2.dart';
import 'offline_capture.dart';
import 'offline_roster_metadata.dart';
import 'offline_v2.dart';
import 'offline_v2_gateway.dart';
import 'roster_connectivity.dart';
import 'secure_attendance_store.dart';
import 'student_qr_scanner.dart';
import 'ui/dash_components.dart';

/// Policy-2 Event Operations, offline capture, explicit synchronization and
/// account-scoped recovery workspace.
class EntryV2Workspace extends StatefulWidget {
  const EntryV2Workspace({
    super.key,
    required this.controller,
    required this.discovery,
    required this.accountChanges,
    this.scannerBuilder,
    this.organizationId,
    this.initialEvent,
    this.initialPreparationId,
    this.initialOrganizationNames = const {},
    this.autoResumeCapture = false,
    this.focusedMode = false,
    this.connectivityChanges,
  });

  final OfflineV2Controller controller;
  final V2Discovery discovery;
  final Stream<String?> accountChanges;
  final ScannerSurfaceBuilder? scannerBuilder;
  final String? organizationId;
  final V2AssignedEvent? initialEvent;
  final String? initialPreparationId;
  final Map<String, String> initialOrganizationNames;
  final bool autoResumeCapture;
  final bool focusedMode;
  final Stream<bool>? connectivityChanges;

  @override
  State<EntryV2Workspace> createState() => _EntryV2WorkspaceState();
}

class _EntryV2WorkspaceState extends State<EntryV2Workspace>
    with WidgetsBindingObserver {
  OfflineV2Controller get controller => widget.controller;
  StreamSubscription<String?>? _auth;
  StreamSubscription<bool>? _connectivity;
  final _rosterReconnect = RosterReconnectRevalidator();
  List<V2AssignedEvent> _events = [];
  Map<String, String> _organizationNames = const {};
  V2AssignedEvent? _detail;
  String? _discoveryError;
  bool _discovered = false;
  bool _loading = false;
  bool _foreground = true;
  bool _backgrounded = false;
  int _epoch = 0;
  bool _busy = false;
  String? _busyStatus;
  String? _message;
  DashStatus _messageStatus = DashStatus.info;
  Route<dynamic>? _activeRoute;
  V2Status? _verifiedStatus;
  String? _verifiedPreparationId;
  bool _leaving = false;
  bool _leavePromptOpen = false;
  bool _scannerAwaitingSettings = false;
  final _taskScroll = ScrollController();

  void _dismissActiveRoute() {
    final route = _activeRoute;
    _activeRoute = null;
    if (route != null && route.isActive) {
      Navigator.of(context, rootNavigator: true).removeRoute(route);
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _organizationNames = Map<String, String>.from(
      widget.initialOrganizationNames,
    );
    _connectivity = (widget.connectivityChanges ?? rosterConnectivity).listen((
      connected,
    ) {
      if (connected &&
          mounted &&
          _foreground &&
          controller.accountAvailable &&
          controller.collecting) {
        final epoch = _epoch;
        final id = controller.selected?.preparation.id;
        unawaited(
          _rosterReconnect.trigger(() {
            if (!_current(epoch) ||
                !controller.collecting ||
                controller.selected?.preparation.id != id) {
              return Future.value(RosterDownloadOutcome.transportOrInterrupted);
            }
            return controller.revalidateCollectingRoster();
          }),
        );
      }
    }, onError: (Object _) {});
    _auth = widget.accountChanges.listen((_) {
      if (!controller.accountAvailable) {
        controller.detach();
        _epoch++;
        _scannerAwaitingSettings = false;
        if (mounted) {
          _dismissActiveRoute();
          setState(() {
            _events = [];
            _detail = null;
            _message = null;
            _organizationNames = const {};
            _verifiedStatus = null;
            _verifiedPreparationId = null;
          });
        }
      }
    });

    if (widget.initialPreparationId != null) {
      try {
        controller.selectSaved(widget.initialPreparationId!);
        if (widget.autoResumeCapture && controller.canResume) {
          controller.resume();
          final checkpoints =
              controller.selected?.preparation.checkpoints ?? [];
          if (checkpoints.length == 1) {
            controller.selectCheckpoint(checkpoints.first.id);
          }
        }
      } catch (_) {
        // Handled cleanly in build if saved scope cannot be opened.
      }
      if (!widget.focusedMode) {
        unawaited(_refresh(clearExistingSelection: false));
      }
    } else if (widget.initialEvent != null) {
      unawaited(_open(widget.initialEvent!));
    } else {
      unawaited(_refresh());
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _foreground = true;
      final wasBackgrounded = _backgrounded;
      _backgrounded = false;
      if (wasBackgrounded &&
          mounted &&
          !_busy &&
          !controller.collecting &&
          controller.accountAvailable &&
          controller.selected?.canCapture == true) {
        unawaited(
          controller.revalidateIdleRoster().then<void>((_) {}, onError: (_) {}),
        );
      }
      return;
    }
    _foreground = false;
    _rosterReconnect.cancelQueued();
    if (state == AppLifecycleState.inactive) {
      return;
    }
    if (_scannerAwaitingSettings &&
        controller.collecting &&
        controller.accountAvailable) {
      return;
    }
    _backgrounded = true;
    _epoch++;
    controller.suspend();
    if (mounted) {
      _dismissActiveRoute();
      setState(() {
        if (_loading) {
          _discoveryError =
              'Event refresh was interrupted. Tap Refresh to try again.';
        }
        _loading = false;
        _message = null;
        _verifiedStatus = null;
        _verifiedPreparationId = null;
      });
    }
  }

  @override
  void dispose() {
    _epoch++;
    controller.suspend();
    unawaited(_auth?.cancel());
    _rosterReconnect.cancelQueued();
    unawaited(_connectivity?.cancel());
    WidgetsBinding.instance.removeObserver(this);
    _taskScroll.dispose();
    super.dispose();
  }

  Future<void> _run(
    String operation,
    FutureOr<void> Function(int epoch) action, {
    String? progressLabel,
  }) async {
    if (_busy || _leaving || !_foreground || !controller.accountAvailable) {
      return;
    }
    final epoch = ++_epoch;
    setState(() {
      _busy = true;
      _busyStatus = progressLabel;
      _loading = false;
      _message = null;
      _verifiedStatus = null;
      _verifiedPreparationId = null;
    });
    try {
      await action(epoch);
    } catch (error) {
      if (_current(epoch)) {
        setState(() {
          _message = _failure(operation, error);
          _messageStatus = DashStatus.error;
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _busyStatus = null;
        });
      }
    }
  }

  String _failure(String operation, Object error) {
    if (error is PostgrestException) {
      switch (error.code) {
        case '42501':
          return 'Your organization access needs to be updated. Contact your '
              'organization Head, then check event status again.';
        case '55000':
          return 'This event is no longer available for this action. Check '
              'event status or contact your organization Head.';
        case '23505':
        case '22023':
          return 'This request couldn\'t be accepted. Your saved scans are '
              'still on this device — contact your organization Head or support.';
      }
    }
    if (error is V2StatusContradiction) {
      return 'The event status doesn\'t match your saved scans. Keep your '
          'saved scans on this device and contact your organization Head or '
          'support.';
    }
    if (error is FormatException) {
      return 'Couldn\'t confirm the update right now. Your saved scans are '
          'still on this device — check event status and try again.';
    }
    if (error is V2RecoveryRestriction) {
      return switch (error.reason) {
        V2RecoveryReason.uploadPaused =>
          'Uploads are paused for this event. Check event status or contact '
              'your organization Head. Your saved scans are still on this device.',
        V2RecoveryReason.countMismatch =>
          'Your uploaded scan count doesn\'t match the event total yet. Check '
              'event status or contact your organization Head.',
        V2RecoveryReason.completionClosed =>
          'This event can\'t be finished right now. Check event status or '
              'contact your organization Head.',
      };
    }
    if (operation == 'Synchronization') {
      return 'Attendance couldn\'t be uploaded. Your saved scans are still on '
          'this device — check your connection and try again.';
    }
    if (error is StateError) {
      return 'Couldn\'t finish this step. Check event status or contact your '
          'organization Head.';
    }
    return 'Couldn\'t reach HNU DASH. Check your internet connection and try '
        'again. Your saved scans are still on this device.';
  }

  bool _current(int epoch) =>
      mounted && _foreground && controller.accountAvailable && epoch == _epoch;

  Future<void> _refresh({bool clearExistingSelection = true}) async {
    if (_busy ||
        _loading ||
        !_foreground ||
        !controller.accountAvailable ||
        controller.collecting) {
      return;
    }
    final epoch = ++_epoch;
    setState(() {
      _loading = true;
      _discoveryError = null;
      if (clearExistingSelection) {
        _detail = null;
        _message = null;
        _verifiedStatus = null;
        _verifiedPreparationId = null;
      }
    });
    var lease = V2ReconciliationLease.empty;
    try {
      if (clearExistingSelection) {
        controller.clearSelection();
      }
      final capturableEventIds = <String>{
        for (final saved in controller.savedPreparations)
          if (saved.canCapture) saved.scope.eventId,
      };
      if (capturableEventIds.isNotEmpty) {
        lease = await controller.beginDiscoveryReconciliation(
          capturableEventIds,
        );
        if (!_current(epoch)) return;
      }
      final events = await widget.discovery.list(() => _current(epoch));
      if (!_current(epoch)) return;
      for (final event in events) {
        try {
          await controller.observeAssignmentAsync(event, lease: lease);
        } catch (_) {
          // Durable fence write failed; shared durable/in-memory fence is
          // already enforced without blocking discovery or upload recovery.
        }
      }
      if (!_current(epoch)) return;
      setState(() {
        _events = events;
        _discovered = true;
      });
      final names = await widget.discovery.labels(
        events.map((event) => event.organizationId).toSet(),
        () => _current(epoch),
      );
      if (_current(epoch) && names.isNotEmpty) {
        setState(() {
          _organizationNames = {..._organizationNames, ...names};
        });
      }
    } catch (error) {
      if (_current(epoch) && lease.isNotEmpty) {
        await controller.rollbackDiscoveryReconciliation(lease);
        lease = V2ReconciliationLease.empty;
      }
      if (_current(epoch)) {
        setState(
          () => _discoveryError =
              'Couldn\'t refresh your assigned events. Events already saved on '
              'this device are still available.',
        );
      }
    } finally {
      // R8-F02 / R8-F01: Retire any remaining un-reconciled or cancelled lease
      // ownership without erasing durable uncertainty.
      if (lease.isNotEmpty) {
        await controller.cancelDiscoveryReconciliation(lease);
      }
      if (mounted && epoch == _epoch) {
        setState(() {
          _loading = false;
          if (!_foreground && _discoveryError == null) {
            _discoveryError =
                'Event refresh was interrupted. Tap Refresh to try again.';
          }
        });
      }
    }
  }

  Future<V2AssignedEvent> _readDetail(V2AssignedEvent event, int epoch) async {
    var lease = V2ReconciliationLease.empty;
    try {
      final hasCapturable = controller.savedPreparations.any(
        (s) => s.scope.eventId == event.eventId && s.canCapture,
      );
      if (hasCapturable) {
        lease = await controller.beginDiscoveryReconciliation([event.eventId]);
        if (!_current(epoch)) {
          throw StateError('Event detail check interrupted.');
        }
      }
      final detail = await widget.discovery.detail(
        event,
        () => _current(epoch),
      );
      if (_current(epoch) && lease.isNotEmpty) {
        try {
          await controller.observeAssignmentAsync(detail, lease: lease);
        } catch (_) {
          if (!detail.terminal) rethrow;
        }
      }
      return detail;
    } on PostgrestException catch (error) {
      final denied = error.code == '42501' || error.code == '55000';
      if (_current(epoch)) {
        if (lease.isNotEmpty) {
          await controller.rollbackDiscoveryReconciliation(lease);
          lease = V2ReconciliationLease.empty;
        }
        if (denied) {
          try {
            controller.fenceAssignment(event);
          } catch (_) {
            // Preparation-specific fence is active; do not mask server error.
          }
        }
      }
      rethrow;
    } on FormatException {
      if (_current(epoch)) {
        if (lease.isNotEmpty) {
          await controller.rollbackDiscoveryReconciliation(lease);
          lease = V2ReconciliationLease.empty;
        }
        try {
          controller.fenceAssignment(event);
        } catch (_) {
          // Preparation-specific fence is active; do not mask format error.
        }
      }
      rethrow;
    } catch (_) {
      if (_current(epoch) && lease.isNotEmpty) {
        await controller.rollbackDiscoveryReconciliation(lease);
        lease = V2ReconciliationLease.empty;
      }
      rethrow;
    } finally {
      if (lease.isNotEmpty) {
        await controller.cancelDiscoveryReconciliation(lease);
      }
    }
  }

  Future<void> _open(V2AssignedEvent event) =>
      _run('Event detail', (epoch) async {
        controller.clearSelection();
        setState(() => _detail = null);
        final detail = await _readDetail(event, epoch);
        if (!_current(epoch)) return;
        controller.selectRegistered(detail);
        setState(() => _detail = detail);
        if (_taskScroll.hasClients) _taskScroll.jumpTo(0);
        if (controller.selected?.canCapture == true) {
          try {
            await controller.revalidateRosterMetadata();
          } catch (_) {
            // Display metadata revalidation is strictly nonblocking.
          }
        }
      }, progressLabel: 'Loading event details…');

  Future<void> _prepare() => _run('Preparation', (epoch) async {
    final event = _detail;
    if (event == null) return;
    controller.clearSelection();
    setState(() => _detail = null);
    final fresh = await _readDetail(event, epoch);
    if (!_current(epoch)) return;
    controller.selectRegistered(fresh);
    setState(() => _detail = fresh);
    if (!controller.canPrepare) return;
    await controller.prepare();
    if (!_current(epoch)) return;
    final saved = controller.selected;
    if (saved == null) return;
    setState(() {
      _messageStatus = saved.canCapture
          ? DashStatus.success
          : DashStatus.warning;
      _message = saved.canCapture
          ? 'Event saved for offline scanning. You can start scanning whenever you\'re ready.'
          : 'Event saved, but scanning is closed for this event.';
    });
  }, progressLabel: 'Saving event for offline scanning…');

  Future<void> _recover(String id) => _run('Saved recovery', (_) {
    setState(() {
      _detail = null;
      _loading = false;
      _verifiedStatus = null;
      _verifiedPreparationId = null;
    });
    controller.selectSaved(id);
    if (_taskScroll.hasClients) _taskScroll.jumpTo(0);
  });

  Future<void> _leavePending() async {
    if (_leaving || _leavePromptOpen || !mounted || controller.collecting) {
      return;
    }
    _leavePromptOpen = true;
    bool? confirmed;
    try {
      confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Leave while action is running?'),
          content: const Text(
            'This update is still in progress. Your saved scans will stay '
            'safe on this device. Open Uploads later to check status or '
            'retry.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Stay'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Leave'),
            ),
          ],
        ),
      );
    } finally {
      _leavePromptOpen = false;
    }
    if (confirmed != true || !mounted || controller.collecting) return;
    _epoch++;
    controller.detach();
    _dismissActiveRoute();
    setState(() => _leaving = true);
    Navigator.of(context).pop(true);
  }

  Future<bool> _confirm(String title, String content, String action) async {
    if (!mounted || !_foreground || !controller.accountAvailable) return false;
    final epoch = _epoch;
    final route = DialogRoute<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        scrollable: true,
        content: Text(content),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(action),
          ),
        ],
      ),
    );
    _activeRoute = route;
    try {
      final confirmed = await Navigator.of(
        context,
        rootNavigator: true,
      ).push(route);
      return confirmed == true && _current(epoch);
    } finally {
      if (identical(_activeRoute, route)) _activeRoute = null;
    }
  }

  Future<void> _openContinuousScanner(int epoch) async {
    final saved = controller.selected;
    final checkpointId = controller.selectedCheckpoint;
    if (saved == null || checkpointId == null || !controller.collecting) {
      return;
    }
    final eventTitle = saved.preparation.receipt['event_title'] as String;
    final orgName = organizationLabel(
      saved.scope.organizationId,
      _organizationNames,
    );
    final options = [
      for (final cp in saved.preparation.checkpoints)
        ScannerCheckpointOption(
          id: cp.id,
          label: cp.label,
          direction: cp.direction,
          windowLabel: manilaWindow(cp.opens, cp.closes),
        ),
    ];

    V2PendingQr? activePending;
    final initialQueued = controller.counts?.queued ?? 0;

    try {
      final session = ScannerSessionConfig(
        eventTitle: eventTitle,
        organizationLabel: orgName,
        checkpoints: options,
        initialCheckpointId: checkpointId,
        initialSavedCount: initialQueued,
        isLocalOnly: true,
        confirmTitle: 'Confirm attendance',
        confirmActionLabel: 'Save & scan next',
        confirmNotice:
            'Saved on this device. Your organization Head will finalize '
            'attendance after you upload.',
        savedCountLabel: 'saved',
        accountChanges: widget.accountChanges,
        isSessionValid: () =>
            _current(epoch) &&
            controller.collecting &&
            controller.selected != null,
        onSelectCheckpoint: (id) {
          controller.selectCheckpoint(id);
          if (mounted) setState(() {});
        },
        onObserve: (studentId) async {
          final V2PendingQr pending;
          try {
            pending = await controller.observeQr(studentId);
          } on V2DuplicateCaptureException catch (e) {
            final masked = maskStudentId(e.studentId);
            final statusNote = e.existingStatus == V2ClaimState.submitted
                ? 'already scanned and uploaded'
                : 'already scanned on this device';
            throw ScannerDuplicateException(
              '$masked was $statusNote for this checkpoint. '
              'No duplicate was saved.',
            );
          }
          activePending = pending;
          final student = await controller.lookupRosterStudent(
            pending.studentId,
          );
          final cp = saved.preparation.checkpoints.singleWhere(
            (c) => c.id == pending.checkpointId,
          );
          final warningDesc = switch (pending.warning) {
            V2Warning.early => 'This scan is earlier than the scheduled checkpoint time. Do you still want to save it?',
            V2Warning.late => 'This scan is after the scheduled checkpoint end time. Do you still want to save it?',
            V2Warning.unknown => 'This device couldn\'t verify the current time. Do you still want to save this scan?',
            null => null,
          };
          return ScannerObservation(
            studentId: pending.studentId,
            maskedStudentId: maskStudentId(pending.studentId),
            studentFullName: student?.fullName,
            studentYearLevel: student?.yearLevelLabel,
            rosterDisplayLease: student?.displayLease,
            checkpointLabel: cp.label,
            checkpointDirection: cp.direction,
            warningTitle: pending.warning != null
                ? 'Outside scheduled time'
                : null,
            warningMessage: warningDesc,
            requiresWarningAck: pending.warning != null,
          );
        },
        onAcknowledgeWarning: () {
          final pending = activePending;
          if (pending == null) {
            throw StateError('No pending observation.');
          }
          controller.continueAfterWarning(pending);
        },
        onConfirm: () async {
          final pending = activePending;
          if (pending == null) {
            throw StateError('No pending observation.');
          }
          final V2Claim claim;
          try {
            claim = await controller.confirm(pending);
          } on V2DuplicateCaptureException catch (e) {
            activePending = null;
            final masked = maskStudentId(e.studentId);
            final statusNote = e.existingStatus == V2ClaimState.submitted
                ? 'already scanned and uploaded'
                : 'already scanned on this device';
            throw ScannerDuplicateException(
              '$masked was $statusNote for this checkpoint. '
              'No duplicate was saved.',
            );
          }
          activePending = null;
          final clock = claim.parameters['p_clock'] as Map;
          final counts = controller.counts;
          final uncertain = clock['anomaly'] != 'none';
          final masked = maskStudentId(pending.studentId);
          if (_current(epoch)) {
            setState(() {
              _messageStatus = uncertain
                  ? DashStatus.warning
                  : DashStatus.success;
              _message = uncertain
                  ? 'Saved $masked on this device (time couldn\'t be verified).'
                  : 'Saved $masked on this device. Upload when collection closes.';
            });
          }
          return ScannerCommitResult(
            feedbackMessage: uncertain
                ? 'Saved · $masked (time unverified)'
                : 'Saved · $masked',
            savedCount: counts?.queued,
            isWarning: uncertain,
          );
        },
        onCancel: () {
          activePending = null;
          controller.cancelQr();
        },
      );

      final route = MaterialPageRoute<void>(
        builder: (_) => StudentQrScannerPage(
          scannerBuilder: widget.scannerBuilder,
          session: session,
          onAwaitingSettingsChanged: (awaiting) {
            _scannerAwaitingSettings = awaiting;
          },
        ),
      );
      _activeRoute = route;
      await Navigator.of(context, rootNavigator: true).push(route);
      if (identical(_activeRoute, route)) _activeRoute = null;
    } finally {
      _scannerAwaitingSettings = false;
      activePending = null;
      controller.cancelQr();
    }
  }

  Widget _statePill(String state) {
    return switch (state) {
      'OPEN' => const DashStatusPill(
        status: DashStatus.success,
        icon: Icons.radio_button_checked_rounded,
        label: 'Open',
      ),
      'SYNCING' => const DashStatusPill(
        status: DashStatus.info,
        icon: Icons.cloud_upload_outlined,
        label: 'Ready to upload',
      ),
      'FINALIZED' => const DashStatusPill(
        status: DashStatus.neutral,
        icon: Icons.verified_outlined,
        label: 'Finalized',
      ),
      _ => const DashStatusPill(
        status: DashStatus.neutral,
        icon: Icons.edit_calendar_outlined,
        label: 'Draft',
      ),
    };
  }

  DashNotice _statusGuidanceNotice({
    required V2SavedPreparation saved,
    required V2Counts counts,
    required V2Status? currentStatus,
    required bool completionEligible,
  }) {
    if (currentStatus?.state == 'FINALIZED') {
      return const DashNotice(
        status: DashStatus.neutral,
        icon: Icons.verified_outlined,
        title: 'Event finalized',
        message:
            'This event is closed to new uploads. Any saved scans stay on '
            'this device if you need support.',
      );
    }
    if (saved.disposition == 'completed') {
      return const DashNotice(
        status: DashStatus.success,
        icon: Icons.task_alt_rounded,
        title: 'Upload finished',
        message:
            'Your scan count has been submitted. Your organization Head will '
            'review and finalize official attendance.',
      );
    }
    if (saved.disposition != null) {
      return const DashNotice(
        status: DashStatus.warning,
        icon: Icons.info_outline_rounded,
        title: 'This event is closed for scanning',
        message:
            'Your saved scans are still on this device. Contact your '
            'organization Head or support if you need help.',
      );
    }
    if (counts.blocked > 0) {
      return DashNotice(
        status: DashStatus.error,
        icon: Icons.gpp_bad_outlined,
        title: 'Some scans need help',
        message:
            '${counts.blocked} ${counts.blocked == 1 ? "scan couldn't" : "scans couldn't"} '
            'be uploaded. Don\'t rescan those students — share the Event ID '
            'under Support details with your organization Head.',
      );
    }
    if (counts.unresolved == 0 &&
        currentStatus?.state == 'SYNCING' &&
        currentStatus?.disposition == null &&
        currentStatus?.count != counts.submitted) {
      return const DashNotice(
        status: DashStatus.error,
        icon: Icons.sync_problem_rounded,
        title: 'Scan counts don\'t match yet',
        message:
            'Your uploaded count and the server total don\'t match. Contact '
            'your organization Head or support.',
      );
    }
    if (saved.intent != null && saved.completionReceipt == null) {
      return DashNotice(
        status: DashStatus.warning,
        icon: Icons.pending_actions_rounded,
        title: 'Finish confirmation interrupted',
        message:
            'We couldn\'t confirm your final count of ${saved.intent} '
            '${saved.intent == 1 ? "scan" : "scans"}. Check event status or '
            'retry submitting the same count.',
      );
    }
    if (currentStatus?.state == 'OPEN' || currentStatus?.state == 'DRAFT') {
      return const DashNotice(
        status: DashStatus.info,
        icon: Icons.hourglass_bottom_rounded,
        title: 'Scanning is still open',
        message:
            'Wait for your organization Head to open uploads before sending '
            'your saved scans.',
      );
    }
    if (currentStatus?.sealed == true) {
      return const DashNotice(
        status: DashStatus.warning,
        icon: Icons.lock_clock_outlined,
        title: 'Uploads are closed',
        message:
            'New scans can no longer be uploaded. You can still finish and '
            'submit your count if all your scans are already uploaded.',
      );
    }
    if (currentStatus?.permitsNewUpload == true) {
      return DashNotice(
        status: DashStatus.info,
        icon: Icons.cloud_upload_outlined,
        title: 'Ready to upload',
        message: completionEligible
            ? 'All your saved scans are uploaded. Tap Finish & submit count '
                  'when you\'re done so your organization Head can finalize '
                  'attendance.'
            : 'Tap Upload below to send your saved scans. Check event status '
                  'again before finishing.',
      );
    }
    return const DashNotice(
      status: DashStatus.neutral,
      icon: Icons.help_outline_rounded,
      title: 'Check event status first',
      message:
          'Connect to the internet and tap Check event status before '
          'uploading your saved scans or finishing.',
    );
  }

  Widget _buildDetailBeforePrep(
    BuildContext context,
    V2AssignedEvent detail,
    V2Status? detailStatus,
  ) {
    final theme = Theme.of(context);
    final effectiveState = detailStatus?.state ?? detail.state;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(DashSpace.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: DashSpace.sm,
                  runSpacing: DashSpace.xs,
                  children: [
                    _statePill(effectiveState),
                    if (detail.canPrepare)
                      const DashStatusPill(
                        status: DashStatus.warning,
                        icon: Icons.download_for_offline_outlined,
                        label: 'Not saved yet',
                      ),
                  ],
                ),
                const SizedBox(height: DashSpace.md),
                Text(
                  detail.title,
                  style: theme.textTheme.titleLarge,
                  softWrap: true,
                ),
                const SizedBox(height: DashSpace.sm),
                Text(
                  organizationLabel(detail.organizationId, _organizationNames),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                  softWrap: true,
                ),
                const SizedBox(height: DashSpace.xs),
                Text(
                  manilaWindow(detail.starts, detail.ends),
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
        ),
        if (effectiveState == 'DRAFT') ...[
          const SizedBox(height: DashSpace.md),
          const DashNotice(
            status: DashStatus.info,
            icon: Icons.info_outline_rounded,
            title: 'Event hasn\'t opened yet',
            message:
                'You can save this event for offline scanning ahead of time, '
                'but attendance won\'t count until your organization Head '
                'opens the event.',
          ),
        ],
        if ((detail.checkpoints ?? []).isNotEmpty) ...[
          const SizedBox(height: DashSpace.lg),
          const DashSectionHeader(
            title: 'Checkpoints',
            trailing: 'Scheduled times',
          ),
          const SizedBox(height: DashSpace.sm),
          for (final cp in detail.checkpoints!)
            Padding(
              padding: const EdgeInsets.only(bottom: DashSpace.sm),
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(DashSpace.lg),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: DashSpace.sm,
                        runSpacing: DashSpace.xs,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            cp.label,
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          DashDirectionBadge(direction: cp.direction),
                        ],
                      ),
                      const SizedBox(height: DashSpace.xs),
                      Text(
                        manilaWindow(cp.opens, cp.closes),
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
        const SizedBox(height: DashSpace.lg),
        if (controller.canPrepare)
          FilledButton.icon(
            onPressed: _busy ? null : _prepare,
            icon: const Icon(Icons.download_for_offline_outlined),
            label: Text(
              detail.preparationExists
                  ? 'Restore saved offline event'
                  : 'Save for offline',
            ),
          )
        else if (detail.preparationExists)
          const DashNotice(
            status: DashStatus.error,
            icon: Icons.error_outline_rounded,
            title: 'Saved on another device',
            message:
                'This event was already saved for offline scanning elsewhere. '
                'Contact your organization Head or support for help.',
          )
        else
          const DashNotice(
            status: DashStatus.neutral,
            icon: Icons.block_rounded,
            title: 'Offline saving unavailable',
            message: 'This event isn\'t available to save for offline scanning right now.',
          ),
      ],
    );
  }

  Widget _buildSavedPreparationPanel({
    required BuildContext context,
    required V2SavedPreparation saved,
    required V2Counts counts,
    required bool collecting,
    required V2Status? currentStatus,
    required bool newUploadEligible,
    required bool hasAttempted,
    required bool completionEligible,
  }) {
    final theme = Theme.of(context);
    final title = saved.preparation.receipt['event_title'] as String;
    final orgName = organizationLabel(
      saved.scope.organizationId,
      _organizationNames,
    );

    final statusPill = collecting
        ? const DashStatusPill(
            status: DashStatus.warning,
            icon: Icons.qr_code_scanner_rounded,
            label: 'Scanning offline',
          )
        : saved.disposition == 'completed'
        ? const DashStatusPill(
            status: DashStatus.success,
            icon: Icons.task_alt_rounded,
            label: 'Completed',
          )
        : counts.blocked > 0
        ? const DashStatusPill(
            status: DashStatus.error,
            icon: Icons.gpp_bad_outlined,
            label: 'Needs help',
          )
        : currentStatus?.state == 'SYNCING'
        ? const DashStatusPill(
            status: DashStatus.info,
            icon: Icons.cloud_upload_outlined,
            label: 'Ready to upload',
          )
        : controller.isCapturePermitted(saved)
        ? const DashStatusPill(
            status: DashStatus.success,
            icon: Icons.offline_pin_outlined,
            label: 'Ready offline',
          )
        : saved.canCapture &&
              !controller.isEventConfirmedTerminal(saved.scope.eventId) &&
              !controller.isPreparationFenced(saved.preparation.id) &&
              controller.isEventUncertain(saved.scope.eventId)
        ? const DashStatusPill(
            status: DashStatus.warning,
            icon: Icons.help_outline_rounded,
            label: 'Status check needed',
          )
        : const DashStatusPill(
            status: DashStatus.neutral,
            icon: Icons.lock_outline_rounded,
            label: 'Scanning closed',
          );

    final checkStatusAction = OutlinedButton.icon(
      onPressed: _busy
          ? null
          : () => _run('Status check', (epoch) async {
              final status = await controller.checkStatus();
              if (_current(epoch)) {
                setState(() {
                  _verifiedStatus = status;
                  _verifiedPreparationId = controller.selected?.preparation.id;
                  _message = null;
                });
              }
            }, progressLabel: 'Checking event status…'),
      icon: const Icon(Icons.sync_rounded, size: 18),
      label: const Text('Check event status'),
    );

    final syncLabel = hasAttempted && !newUploadEligible
        ? 'Retry interrupted uploads'
        : counts.queued > 0
        ? 'Upload ${counts.queued} saved ${counts.queued == 1 ? "scan" : "scans"}'
        : 'Upload saved scans';

    Future<void> triggerSync() => _run(
      'Synchronization',
      (_) => controller.sync(recoveryOnly: !newUploadEligible),
      progressLabel: 'Uploading saved scans…',
    );

    Future<void> triggerComplete() => _run('Completion', (epoch) async {
      final count = counts.submitted;
      final acknowledged = count == 1
          ? '1 scan has been uploaded.'
          : '$count scans have been uploaded.';
      final countLabel = '$count ${count == 1 ? "scan" : "scans"}';
      final intent = saved.intent;
      final retryNotice = intent == null
          ? ''
          : 'This retries your earlier final count of '
                '$intent ${intent == 1 ? "scan" : "scans"}. ';
      if (await _confirm(
        'Finish uploading for this event?',
        '$title\n\n'
            '$acknowledged '
            '$retryNotice'
            'Finishing stops further scanning for this event on your '
            'device. Your organization Head will still review and finalize '
            'attendance.',
        intent == null ? 'Finish ($countLabel)' : 'Retry finish ($countLabel)',
      )) {
        if (!_current(epoch)) return;
        await controller.complete(count);
        if (_current(epoch)) {
          setState(() {
            _messageStatus = DashStatus.success;
            _message =
                'Finished uploading ($countLabel). Your organization Head '
                'will finalize attendance.';
          });
        }
      }
    }, progressLabel: 'Submitting final count…');

    final completeLabel =
        saved.intent == null || saved.completionReceipt != null
        ? 'Finish & submit count'
        : 'Retry final count';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Event header & live tabular metric strip
        Card(
          child: Padding(
            padding: const EdgeInsets.all(DashSpace.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: DashSpace.sm,
                  runSpacing: DashSpace.xs,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    statusPill,
                    if (currentStatus != null)
                      _statePill(currentStatus.state)
                    else if (_detail != null)
                      _statePill(_detail!.state),
                  ],
                ),
                const SizedBox(height: DashSpace.md),
                Text(title, style: theme.textTheme.titleLarge, softWrap: true),
                const SizedBox(height: DashSpace.xs),
                Text(
                  orgName,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                  softWrap: true,
                ),
                if (currentStatus != null) ...[
                  const SizedBox(height: DashSpace.sm),
                  Text(
                    'Uploaded so far: ${currentStatus.count} · '
                    '${currentStatus.sealed ? "Uploads closed" : "Uploads open"}'
                    '${currentStatus.deadline != null ? "\nUpload deadline: ${manilaTime(offlineInstant(currentStatus.deadline))}" : ""}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
                const SizedBox(height: DashSpace.lg),
                Semantics(
                  liveRegion: true,
                  label:
                      'Waiting to upload: ${counts.queued}, '
                      'Needs retry: ${counts.attempted}, '
                      'Uploaded: ${counts.submitted}, '
                      'Needs help: ${counts.blocked}',
                  child: DashMetricStrip(
                    items: [
                      DashMetricItem(
                        label: 'Waiting',
                        count: counts.queued,
                        status: DashStatus.warning,
                      ),
                      DashMetricItem(
                        label: 'Needs retry',
                        count: counts.attempted,
                        status: DashStatus.warning,
                      ),
                      DashMetricItem(
                        label: 'Uploaded',
                        count: counts.submitted,
                        status: DashStatus.success,
                      ),
                      DashMetricItem(
                        label: 'Needs help',
                        count: counts.blocked,
                        status: DashStatus.error,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: DashSpace.sm),
                Text(
                  'Waiting scans stay on this device until you upload them. '
                  'Your organization Head will review and finalize attendance.',
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: DashSpace.lg),

        // Active collection panel OR idle operational actions
        if (collecting) ...[
          const DashSectionHeader(
            title: 'Select checkpoint',
            trailing: 'Scheduled times',
          ),
          const SizedBox(height: DashSpace.sm),
          for (final cp in saved.preparation.checkpoints)
            Padding(
              padding: const EdgeInsets.only(bottom: DashSpace.sm),
              child: DashCheckpointCard(
                label: cp.label,
                direction: cp.direction,
                windowLabel: manilaWindow(cp.opens, cp.closes),
                selected: controller.selectedCheckpoint == cp.id,
                onTap: _busy
                    ? null
                    : () => setState(() => controller.selectCheckpoint(cp.id)),
              ),
            ),
          const SizedBox(height: DashSpace.sm),
          DashNotice(
            status: DashStatus.info,
            icon: Icons.offline_pin_outlined,
            title: 'Offline scanning mode',
            message:
                'Scans save directly on this device. Tap Done scanning when '
                'you\'re finished, then check event status to upload.',
          ),
          const SizedBox(height: DashSpace.lg),
          FilledButton.icon(
            onPressed: _busy || controller.selectedCheckpoint == null
                ? null
                : () => _run('Local capture', _openContinuousScanner),
            style: FilledButton.styleFrom(minimumSize: const Size(48, 52)),
            icon: const Icon(Icons.qr_code_scanner_rounded),
            label: Text(
              controller.selectedCheckpoint == null
                  ? 'Select a checkpoint to scan'
                  : 'Open QR scanner',
            ),
          ),
          const SizedBox(height: DashSpace.sm),
          OutlinedButton.icon(
            onPressed: _busy
                ? null
                : () => setState(() {
                    controller.stop();
                    _message = null;
                  }),
            icon: const Icon(Icons.stop_circle_outlined),
            label: const Text('Done scanning'),
          ),
          if (_message != null) ...[
            const SizedBox(height: DashSpace.md),
            Semantics(
              liveRegion: true,
              child: DashNotice(
                status: _messageStatus,
                icon: _messageStatus == DashStatus.error
                    ? Icons.error_outline_rounded
                    : _messageStatus == DashStatus.warning
                    ? Icons.warning_amber_rounded
                    : Icons.check_circle_outline_rounded,
                title: 'Last scan',
                message: _message!,
              ),
            ),
          ],
        ] else ...[
          if (hasAttempted) ...[
            DashNotice(
              status: DashStatus.warning,
              icon: Icons.sync_problem_rounded,
              title: 'Some uploads were interrupted',
              message:
                  '${counts.attempted} '
                  '${counts.attempted == 1 ? "scan wasn't" : "scans weren't"} '
                  'confirmed yet. Your saved scans are still on this device — '
                  'tap $syncLabel below.',
            ),
            const SizedBox(height: DashSpace.md),
          ],
          _statusGuidanceNotice(
            saved: saved,
            counts: counts,
            currentStatus: currentStatus,
            completionEligible: completionEligible,
          ),
          if (_message != null) ...[
            const SizedBox(height: DashSpace.md),
            Semantics(
              liveRegion: true,
              child: DashNotice(
                status: _messageStatus,
                icon: _messageStatus == DashStatus.error
                    ? Icons.error_outline_rounded
                    : _messageStatus == DashStatus.warning
                    ? Icons.warning_amber_rounded
                    : Icons.check_circle_outline_rounded,
                title: _messageStatus == DashStatus.error
                    ? 'Action required'
                    : 'Update',
                message: _message!,
              ),
            ),
          ],
          const SizedBox(height: DashSpace.lg),
          // Prioritized primary action + secondary actions
          if (hasAttempted && !newUploadEligible) ...[
            FilledButton.icon(
              key: const Key('v2-sync-action'),
              onPressed: _busy ? null : triggerSync,
              icon: const Icon(Icons.restore_rounded),
              label: Text(syncLabel),
            ),
            const SizedBox(height: DashSpace.sm),
            checkStatusAction,
          ] else if (newUploadEligible) ...[
            FilledButton.icon(
              key: const Key('v2-sync-action'),
              onPressed: _busy ? null : triggerSync,
              icon: const Icon(Icons.cloud_upload_outlined),
              label: Text(syncLabel),
            ),
            const SizedBox(height: DashSpace.sm),
            checkStatusAction,
            const SizedBox(height: DashSpace.sm),
            OutlinedButton.icon(
              key: const Key('v2-complete-action'),
              onPressed: _busy || !completionEligible ? null : triggerComplete,
              icon: const Icon(Icons.task_alt_rounded, size: 18),
              label: Text(completeLabel),
            ),
            if (!completionEligible) ...[
              const SizedBox(height: DashSpace.xs),
              Text(
                'Upload all waiting scans before finishing this event.',
                style: theme.textTheme.bodySmall,
              ),
            ],
          ] else if (completionEligible) ...[
            FilledButton.icon(
              key: const Key('v2-complete-action'),
              onPressed: _busy ? null : triggerComplete,
              icon: const Icon(Icons.task_alt_rounded),
              label: Text(completeLabel),
            ),
            const SizedBox(height: DashSpace.sm),
            checkStatusAction,
            if (controller.canResume) ...[
              const SizedBox(height: DashSpace.sm),
              OutlinedButton.icon(
                onPressed: _busy
                    ? null
                    : () => _run('Local recovery', (_) => controller.resume()),
                icon: const Icon(Icons.qr_code_scanner_rounded, size: 18),
                label: const Text('Continue scanning'),
              ),
            ],
          ] else ...[
            if (controller.canResume) ...[
              FilledButton.icon(
                onPressed: _busy
                    ? null
                    : () => _run('Local recovery', (_) {
                        controller.resume();
                        final cps = saved.preparation.checkpoints;
                        if (cps.length == 1) {
                          controller.selectCheckpoint(cps.first.id);
                        }
                      }),
                icon: const Icon(Icons.qr_code_scanner_rounded),
                label: const Text('Continue scanning'),
              ),
              const SizedBox(height: DashSpace.sm),
            ],
            checkStatusAction,
            const SizedBox(height: DashSpace.sm),
            OutlinedButton.icon(
              key: const Key('v2-sync-action'),
              onPressed: null,
              icon: const Icon(Icons.cloud_upload_outlined, size: 18),
              label: Text(syncLabel),
            ),
            const SizedBox(height: DashSpace.sm),
            OutlinedButton.icon(
              key: const Key('v2-complete-action'),
              onPressed: null,
              icon: const Icon(Icons.task_alt_rounded, size: 18),
              label: Text(completeLabel),
            ),
          ],
        ],
        const SizedBox(height: DashSpace.lg),
        DashTechnicalDisclosure(
          initiallyExpanded: counts.blocked > 0,
          rows: [
            (label: 'Event ID', value: saved.scope.eventId, copyable: true),
            (
              label: 'Preparation ID',
              value: saved.preparation.id,
              copyable: true,
            ),
            (
              label: 'State at issuance (historical)',
              value: dashEventStateLabel(
                '${saved.preparation.receipt['prepared_event_state']}',
              ),
              copyable: false,
            ),
            (
              label: 'Retained accounting',
              value: saved.disposition == null
                  ? 'Not declared'
                  : dashDispositionLabel(saved.disposition!),
              copyable: false,
            ),
            if (saved.intent != null)
              (
                label: 'Saved completion declaration',
                value: '${saved.intent} acknowledged',
                copyable: false,
              ),
            (
              label: 'Device unresolved claims',
              value:
                  '${controller.installationUnresolved} / 2,400 (development limit)',
              copyable: false,
            ),
          ],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!controller.accountAvailable) {
      return const Scaffold(
        body: Center(
          child: Padding(
            padding: EdgeInsets.all(DashSpace.xxl),
            child: DashStateCard(
              icon: Icons.person_off_outlined,
              status: DashStatus.warning,
              title: 'You\'ve been signed out',
              message:
                  'Sign back in with the same HNU account to view your saved '
                  'scans.',
            ),
          ),
        ),
      );
    }

    try {
      final saved = controller.selected;
      final counts = controller.counts;
      final collecting = controller.collecting;
      final visibleEvents = _events
          .where(
            (event) =>
                widget.organizationId == null ||
                event.organizationId == widget.organizationId,
          )
          .toList();
      final organizations = visibleEvents.map((e) => e.organizationId).toSet();
      final currentStatus =
          saved != null && _verifiedPreparationId == saved.preparation.id
          ? _verifiedStatus
          : null;
      final detail = _detail;
      final focusOrganization =
          widget.organizationId ??
          detail?.organizationId ??
          saved?.scope.organizationId;
      final preparations = collecting || widget.focusedMode
          ? const <V2SavedPreparation>[]
          : controller.savedPreparations;
      final localPreparations = preparations
          .where(
            (p) =>
                focusOrganization == null ||
                p.scope.organizationId == focusOrganization,
          )
          .toList();
      final otherPreparations = preparations
          .where(
            (p) =>
                focusOrganization != null &&
                p.scope.organizationId != focusOrganization,
          )
          .toList();
      final detailStatus =
          detail != null &&
              saved != null &&
              saved.scope.eventId == detail.eventId &&
              saved.scope.assignmentId == detail.assignmentId &&
              saved.scope.organizationId == detail.organizationId
          ? currentStatus
          : null;
      final newUploadEligible =
          counts != null &&
          counts.queued > 0 &&
          currentStatus?.permitsNewUpload == true;
      final hasAttempted = counts != null && counts.attempted > 0;
      final completionEligible =
          saved != null &&
          counts != null &&
          counts.unresolved == 0 &&
          saved.completionReceipt == null &&
          (saved.disposition == null || saved.disposition == 'completed') &&
          (saved.intent != null ||
              (currentStatus?.state == 'SYNCING' &&
                  currentStatus?.disposition == null &&
                  currentStatus?.count == counts.submitted));

      return PopScope<bool>(
        canPop: _leaving || (!collecting && !_busy),
        onPopInvokedWithResult: (didPop, _) {
          if (didPop || !mounted) return;
          if (controller.collecting) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text('Tap Done scanning before leaving this screen.'),
              ),
            );
          } else if (_busy) {
            unawaited(_leavePending());
          }
        },
        child: Scaffold(
          appBar: AppBar(
            title: Text(
              widget.focusedMode ? 'Event attendance' : 'Offline events',
            ),
            actions: [
              if (!collecting && !widget.focusedMode)
                IconButton(
                  tooltip: 'Refresh events',
                  onPressed: _busy || _loading ? null : () => _refresh(),
                  icon: const Icon(Icons.refresh_rounded),
                ),
            ],
          ),
          body: Column(
            children: [
              const DashAlphaStrip(),
              if (_busy || _loading) const LinearProgressIndicator(),
              if (_busyStatus != null)
                Semantics(
                  liveRegion: true,
                  child: Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      horizontal: DashSpace.lg,
                      vertical: DashSpace.sm,
                    ),
                    color: Theme.of(context).colorScheme.surfaceContainerHigh,
                    child: Text(
                      _busyStatus!,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                ),
              Expanded(
                child: SafeArea(
                  top: false,
                  child: ListView(
                    controller: _taskScroll,
                    padding: const EdgeInsets.fromLTRB(
                      DashSpace.lg,
                      DashSpace.lg,
                      DashSpace.lg,
                      DashSpace.xxl,
                    ),
                    children: [
                      if (!collecting && detail != null && saved == null) ...[
                        _buildDetailBeforePrep(context, detail, detailStatus),
                        const SizedBox(height: DashSpace.xl),
                      ],
                      if (saved != null && counts != null) ...[
                        _buildSavedPreparationPanel(
                          context: context,
                          saved: saved,
                          counts: counts,
                          collecting: collecting,
                          currentStatus: currentStatus,
                          newUploadEligible: newUploadEligible,
                          hasAttempted: hasAttempted,
                          completionEligible: completionEligible,
                        ),
                        const SizedBox(height: DashSpace.xl),
                      ] else if (!collecting && _message != null) ...[
                        Semantics(
                          liveRegion: true,
                          child: DashNotice(
                            status: _messageStatus,
                            icon: Icons.error_outline_rounded,
                            title: 'Notice',
                            message: _message!,
                          ),
                        ),
                        const SizedBox(height: DashSpace.lg),
                      ],
                      if (!collecting && !widget.focusedMode) ...[
                        const DashSectionHeader(title: 'Assigned events'),
                        const SizedBox(height: DashSpace.sm),
                        if (_loading && _events.isEmpty && !_discovered) ...[
                          const DashSkeletonCard(),
                          const SizedBox(height: DashSpace.md),
                        ],
                        if (_discoveryError != null) ...[
                          DashNotice(
                            status: DashStatus.warning,
                            icon: Icons.cloud_off_rounded,
                            title: 'Assignment discovery unavailable',
                            message: _discoveryError!,
                            action: OutlinedButton.icon(
                              onPressed: _busy || _loading
                                  ? null
                                  : () => _refresh(),
                              icon: const Icon(Icons.refresh_rounded, size: 18),
                              label: const Text('Retry'),
                            ),
                          ),
                          const SizedBox(height: DashSpace.md),
                        ],
                        if (!_loading &&
                            !_discovered &&
                            _discoveryError == null) ...[
                          DashStateCard(
                            icon: Icons.wifi_rounded,
                            useBrandIcon: true,
                            title: 'Refresh assigned events',
                            message:
                                'Connect to the internet and tap Refresh to load '
                                'assigned events.',
                            action: OutlinedButton.icon(
                              onPressed: _busy ? null : () => _refresh(),
                              icon: const Icon(Icons.refresh_rounded, size: 18),
                              label: const Text('Refresh assignments'),
                            ),
                          ),
                          const SizedBox(height: DashSpace.md),
                        ],
                        if (_discovered && visibleEvents.isEmpty) ...[
                          DashStateCard(
                            icon: Icons.event_busy_outlined,
                            title: 'No offline-ready events assigned',
                            message: widget.organizationId == null
                                ? 'Ask your organizer to check your assignment.'
                                : 'No offline-ready events are assigned to you in '
                                      'this organization.',
                          ),
                          const SizedBox(height: DashSpace.md),
                        ],
                        for (final organization in organizations) ...[
                          for (final event in visibleEvents)
                            if (event.organizationId == organization)
                              Padding(
                                padding: const EdgeInsets.only(
                                  bottom: DashSpace.md,
                                ),
                                child: DashEventCard(
                                  title: event.title,
                                  organization: organizationLabel(
                                    event.organizationId,
                                    _organizationNames,
                                  ),
                                  schedule: manilaWindow(
                                    event.starts,
                                    event.ends,
                                  ),
                                  primaryPill: _statePill(event.state),
                                  secondaryPill: event.preparationExists
                                      ? const DashStatusPill(
                                          status: DashStatus.success,
                                          icon: Icons.offline_pin_outlined,
                                          label: 'Saved offline',
                                        )
                                      : event.canPrepare
                                      ? const DashStatusPill(
                                          status: DashStatus.warning,
                                          icon: Icons
                                              .download_for_offline_outlined,
                                          label: 'Not saved yet',
                                        )
                                      : null,
                                  highlighted:
                                      detail?.eventId == event.eventId &&
                                      detail?.assignmentId ==
                                          event.assignmentId,
                                  onTap: _busy ? null : () => _open(event),
                                ),
                              ),
                        ],
                        if (localPreparations.isNotEmpty ||
                            otherPreparations.isNotEmpty) ...[
                          const SizedBox(height: DashSpace.md),
                          const DashSectionHeader(
                            title: 'Saved on this device',
                          ),
                          const SizedBox(height: DashSpace.sm),
                          for (final group in [
                            localPreparations,
                            otherPreparations,
                          ])
                            if (group.isNotEmpty) ...[
                              if (identical(group, otherPreparations))
                                Padding(
                                  padding: const EdgeInsets.only(
                                    top: DashSpace.sm,
                                    bottom: DashSpace.sm,
                                  ),
                                  child: Text(
                                    'Other organizations',
                                    style: Theme.of(context)
                                        .textTheme
                                        .bodySmall,
                                  ),
                                ),
                              for (final preparation in group)
                                Padding(
                                  padding: const EdgeInsets.only(
                                    bottom: DashSpace.sm,
                                  ),
                                  child: DashEventCard(
                                    title:
                                        preparation
                                                .preparation
                                                .receipt['event_title']
                                            as String,
                                    organization: organizationLabel(
                                      preparation.scope.organizationId,
                                      _organizationNames,
                                    ),
                                    schedule:
                                        controller.isCapturePermitted(
                                          preparation,
                                        )
                                        ? 'Saved on this device · Ready for offline scanning'
                                        : 'Scanning closed · Saved scans kept on this device',
                                    primaryPill:
                                        controller.isCapturePermitted(
                                          preparation,
                                        )
                                        ? const DashStatusPill(
                                            status: DashStatus.success,
                                            icon: Icons.offline_pin_outlined,
                                            label: 'Ready offline',
                                          )
                                        : const DashStatusPill(
                                            status: DashStatus.neutral,
                                            icon: Icons.lock_outline_rounded,
                                            label: 'Scanning closed',
                                          ),
                                    highlighted:
                                        saved?.preparation.id ==
                                        preparation.preparation.id,
                                    onTap: _busy
                                        ? null
                                        : () => _recover(
                                            preparation.preparation.id,
                                          ),
                                  ),
                                ),
                            ],
                        ],
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    } catch (_) {
      return const Scaffold(
        body: Center(
          child: Padding(
            padding: EdgeInsets.all(DashSpace.xxl),
            child: DashStateCard(
              icon: Icons.lock_outline_rounded,
              status: DashStatus.error,
              title: 'Saved event unavailable',
              message: 'Your saved scans are still safe on this device.',
            ),
          ),
        ),
      );
    }
  }
}
