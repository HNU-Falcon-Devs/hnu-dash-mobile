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
  String? _message;
  DashStatus _messageStatus = DashStatus.info;
  Route<dynamic>? _activeRoute;
  V2Status? _verifiedStatus;
  String? _verifiedPreparationId;
  bool _leaving = false;
  bool _leavePromptOpen = false;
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
    _backgrounded = true;
    _epoch++;
    controller.suspend();
    if (mounted) {
      _dismissActiveRoute();
      setState(() {
        if (_loading) {
          _discoveryError = 'Discovery interrupted. Refresh explicitly.';
        }
        _loading = false;
        _message = null;
        _organizationNames = const {};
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
    FutureOr<void> Function(int epoch) action,
  ) async {
    if (_busy || _leaving || !_foreground || !controller.accountAvailable) {
      return;
    }
    final epoch = ++_epoch;
    setState(() {
      _busy = true;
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
      if (mounted) setState(() => _busy = false);
    }
  }

  String _failure(String operation, Object error) {
    const support = 'Contact the owning event Head or support.';
    if (error is PostgrestException) {
      switch (error.code) {
        case '42501':
          return '$operation: server denied access to the original scope. '
              '$support Recheck status after access is restored.';
        case '55000':
          return '$operation: server lifecycle restriction. '
              'Check server status before retrying. $support';
        case '23505':
        case '22023':
          return '$operation: server rejected the original request or payload. '
              'Do not create replacement evidence. $support';
      }
    }
    if (error is V2StatusContradiction) {
      return '$operation: server status contradicts retained evidence. '
          'Do not assume success. Check the original saved scope. $support';
    }
    if (error is FormatException) {
      return '$operation: response or retained context could not be validated. '
          'Do not assume success. Check the original saved scope. $support';
    }
    if (error is V2RecoveryRestriction) {
      return switch (error.reason) {
        V2RecoveryReason.uploadPaused =>
          '$operation: upload paused by saved evidence or server status. '
              'Check status or contact support; do not replace evidence.',
        V2RecoveryReason.countMismatch =>
          '$operation: local and server counts do not agree. '
              'Check status and resolve the original queue. $support',
        V2RecoveryReason.completionClosed =>
          '$operation: current lifecycle does not permit completion. '
              'Check server status. $support',
      };
    }
    if (error is StateError) {
      return '$operation not confirmed. Check the original saved scope. '
          '$support';
    }
    return '$operation not confirmed; the server outcome may be unknown. '
        'Check connectivity and retry only the original request or evidence. '
        '$support';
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
    try {
      if (clearExistingSelection) {
        controller.clearSelection();
      }
      final events = await widget.discovery.list(() => _current(epoch));
      if (!_current(epoch)) return;
      for (final event in events) {
        controller.observeAssignment(event);
      }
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
      if (_current(epoch)) {
        setState(
          () => _discoveryError =
              '${_failure('Assignment discovery', error)} '
              'Saved recovery remains separate.',
        );
      }
    } finally {
      if (mounted && epoch == _epoch) {
        setState(() {
          _loading = false;
          if (!_foreground && _discoveryError == null) {
            _discoveryError = 'Discovery interrupted. Refresh explicitly.';
          }
        });
      }
    }
  }

  Future<V2AssignedEvent> _readDetail(V2AssignedEvent event, int epoch) async {
    try {
      return await widget.discovery.detail(event, () => _current(epoch));
    } on PostgrestException catch (error) {
      final denied = error.code == '42501' || error.code == '55000';
      if (_current(epoch) && denied) {
        controller.fenceAssignment(event);
      }
      rethrow;
    } on FormatException {
      if (_current(epoch)) controller.fenceAssignment(event);
      rethrow;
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
      });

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
          ? 'Event prepared for offline scanning. Start local collection when ready.'
          : 'Original preparation saved. Capture is closed for this event.';
    });
  });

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
          title: const Text('Leave pending operation?'),
          content: const Text(
            'The server outcome may be unknown. Original evidence and request '
            'identifiers are retained. Check status or retry only the original '
            'saved evidence when you return.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Stay'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Leave and retain evidence'),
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
        confirmTitle: 'Confirm local capture',
        confirmActionLabel: 'Save & next',
        confirmNotice:
            'Saves to encrypted storage on this device. Backend verifies '
            'eligibility after sync — not finalized attendance.',
        savedCountLabel: 'queued',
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
                ? 'already scanned and submitted'
                : 'already scanned locally';
            throw ScannerDuplicateException(
              '$masked is $statusNote for this checkpoint. '
              'Existing evidence is preserved.',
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
            V2Warning.early => 'Before the planned checkpoint window. Continue collecting unverified local evidence?',
            V2Warning.late => 'At or after the planned checkpoint end. Continue collecting unverified local evidence?',
            V2Warning.unknown => 'The observation clock is unavailable. Continue collecting unverified local evidence?',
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
            warningTitle: pending.warning != null ? 'Schedule warning' : null,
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
                ? 'already scanned and submitted'
                : 'already scanned locally';
            throw ScannerDuplicateException(
              '$masked is $statusNote for this checkpoint. '
              'Existing evidence is preserved.',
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
                  ? 'Saved locally ($masked) with uncertain timing. Not finalized attendance.'
                  : 'Scan saved locally ($masked). Sync after collection closes.';
            });
          }
          return ScannerCommitResult(
            feedbackMessage: uncertain
                ? 'Saved locally · $masked (timing uncertain)'
                : 'Saved locally · $masked',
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
        ),
      );
      _activeRoute = route;
      await Navigator.of(context, rootNavigator: true).push(route);
      if (identical(_activeRoute, route)) _activeRoute = null;
    } finally {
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
        label: 'Sync open',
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
            'No new uploads or declarations are accepted. Retained unresolved '
            'evidence stays preserved for support.',
      );
    }
    if (saved.disposition == 'completed') {
      return const DashNotice(
        status: DashStatus.success,
        icon: Icons.task_alt_rounded,
        title: 'Preparation accounted as completed',
        message:
            'This preparation is accounted as completed. Other preparations '
            'and final attendance are decided separately by your Head.',
      );
    }
    if (saved.disposition != null) {
      return const DashNotice(
        status: DashStatus.warning,
        icon: Icons.info_outline_rounded,
        title: 'Terminal accounting recorded',
        message:
            'This preparation has terminal accounting. Retain local evidence '
            'and contact the owning event Head or support.',
      );
    }
    if (counts.blocked > 0) {
      return DashNotice(
        status: DashStatus.error,
        icon: Icons.gpp_bad_outlined,
        title: 'Blocked evidence retained',
        message:
            '${counts.blocked} ${counts.blocked == 1 ? "scan is" : "scans are"} '
            'blocked by a server conflict. Do not create replacement scans; '
            'share the Preparation ID below with support.',
      );
    }
    if (counts.unresolved == 0 &&
        currentStatus?.state == 'SYNCING' &&
        currentStatus?.disposition == null &&
        currentStatus?.count != counts.submitted) {
      return const DashNotice(
        status: DashStatus.error,
        icon: Icons.sync_problem_rounded,
        title: 'Completion paused',
        message:
            'Local acknowledgements and server counts differ. Contact the '
            'owning event Head or support.',
      );
    }
    if (saved.intent != null && saved.completionReceipt == null) {
      return DashNotice(
        status: DashStatus.warning,
        icon: Icons.pending_actions_rounded,
        title: 'Completion declaration unconfirmed',
        message:
            'Original completion receipt is not saved (${saved.intent} '
            '${saved.intent == 1 ? "scan" : "scans"}). The server may already '
            'have recorded it. Check status or retry the original count.',
      );
    }
    if (currentStatus?.state == 'OPEN' || currentStatus?.state == 'DRAFT') {
      return const DashNotice(
        status: DashStatus.info,
        icon: Icons.hourglass_bottom_rounded,
        title: 'Collection still open on server',
        message:
            'Wait for the event Head to close collection before syncing. '
            'Reconnecting alone does not enable new uploads or completion.',
      );
    }
    if (currentStatus?.sealed == true) {
      return const DashNotice(
        status: DashStatus.warning,
        icon: Icons.lock_clock_outlined,
        title: 'Uploads are sealed',
        message:
            'New uploads are sealed. Completion may still be declared if all '
            'original scans are acknowledged and server counts agree.',
      );
    }
    if (currentStatus?.permitsNewUpload == true) {
      return DashNotice(
        status: DashStatus.info,
        icon: Icons.cloud_upload_outlined,
        title: 'Sync open on server',
        message: completionEligible
            ? 'All local scans are acknowledged by the server. You can declare '
                  'completion for this preparation; your Head still reconciles '
                  'and finalizes attendance.'
            : 'Last check: SYNCING, uploads open. Sync explicitly; the server '
                  'rechecks eligibility and deadline. Check status again before '
                  'completing.',
      );
    }
    return const DashNotice(
      status: DashStatus.neutral,
      icon: Icons.help_outline_rounded,
      title: 'Server status not checked yet',
      message:
          'Current eligibility is unknown. Stop collecting and check server '
          'status before uploading or declaring completion.',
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
                        label: 'Needs prep',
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
            title: 'Event is still in Draft',
            message:
                'Preparing saves the event context ahead of time, but does not '
                'open attendance. Backend validates actual opening and timing.',
          ),
        ],
        if ((detail.checkpoints ?? []).isNotEmpty) ...[
          const SizedBox(height: DashSpace.lg),
          const DashSectionHeader(
            title: 'Checkpoints',
            trailing: 'Advisory windows',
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
                  ? 'Recover original preparation receipt'
                  : 'Prepare offline',
            ),
          )
        else if (detail.preparationExists)
          const DashNotice(
            status: DashStatus.error,
            icon: Icons.error_outline_rounded,
            title: 'Original local preparation unavailable',
            message:
                'Contact support; do not prepare a replacement for this event.',
          )
        else
          const DashNotice(
            status: DashStatus.neutral,
            icon: Icons.block_rounded,
            title: 'Preparation unavailable',
            message: 'Preparation is not currently available for this event.',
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
            label: 'Collecting locally',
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
            label: 'Blocked',
          )
        : currentStatus?.state == 'SYNCING'
        ? const DashStatusPill(
            status: DashStatus.info,
            icon: Icons.cloud_upload_outlined,
            label: 'Sync open',
          )
        : saved.canCapture
        ? const DashStatusPill(
            status: DashStatus.success,
            icon: Icons.offline_pin_outlined,
            label: 'Ready offline',
          )
        : const DashStatusPill(
            status: DashStatus.neutral,
            icon: Icons.lock_outline_rounded,
            label: 'Capture closed',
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
            }),
      icon: const Icon(Icons.sync_rounded, size: 18),
      label: const Text('Check server status'),
    );

    final syncLabel = hasAttempted && !newUploadEligible
        ? 'Recover original attempted uploads'
        : counts.queued > 0
        ? 'Sync ${counts.queued} queued ${counts.queued == 1 ? "scan" : "scans"}'
        : 'Synchronize preparation';

    Future<void> triggerSync() => _run(
      'Synchronization',
      (_) => controller.sync(recoveryOnly: !newUploadEligible),
    );

    Future<void> triggerComplete() => _run('Completion', (epoch) async {
      final count = counts.submitted;
      final acknowledged = count == 1
          ? '1 scan has been acknowledged by the server.'
          : '$count scans have been acknowledged by the server.';
      final countLabel = '$count ${count == 1 ? "scan" : "scans"}';
      final intent = saved.intent;
      final retryNotice = intent == null
          ? ''
          : 'Retry the original saved declaration of '
                '$intent ${intent == 1 ? "scan" : "scans"}. ';
      if (await _confirm(
        'Complete preparation?',
        '$title\n'
            'Preparation: ${saved.preparation.id}\n'
            '$acknowledged '
            '$retryNotice'
            'Completing this preparation permanently ends '
            'collection for it. The Head still needs to '
            'reconcile and finalize attendance.',
        intent == null
            ? 'Complete with $countLabel'
            : 'Retry declaration ($countLabel)',
      )) {
        if (!_current(epoch)) return;
        await controller.complete(count);
        if (_current(epoch)) {
          setState(() {
            _messageStatus = DashStatus.success;
            _message =
                'Preparation completed ($countLabel acknowledged). '
                'Final attendance is determined by your Head.';
          });
        }
      }
    });

    final completeLabel =
        saved.intent == null || saved.completionReceipt != null
        ? 'Complete preparation'
        : 'Retry saved declaration';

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
                    'Server acknowledged: ${currentStatus.count} · '
                    '${currentStatus.sealed ? "Uploads sealed" : "Uploads open"}'
                    '${currentStatus.deadline != null ? "\nSync deadline: ${manilaTime(offlineInstant(currentStatus.deadline))}" : ""}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
                const SizedBox(height: DashSpace.lg),
                Semantics(
                  liveRegion: true,
                  label:
                      'Queued locally: ${counts.queued}, '
                      'Upload unconfirmed: ${counts.attempted}, '
                      'Submitted for review: ${counts.submitted}, '
                      'Blocked: ${counts.blocked}',
                  child: DashMetricStrip(
                    items: [
                      DashMetricItem(
                        label: 'Queued',
                        count: counts.queued,
                        status: DashStatus.warning,
                      ),
                      DashMetricItem(
                        label: 'Retry',
                        count: counts.attempted,
                        status: DashStatus.warning,
                      ),
                      DashMetricItem(
                        label: 'Submitted',
                        count: counts.submitted,
                        status: DashStatus.success,
                      ),
                      DashMetricItem(
                        label: 'Blocked',
                        count: counts.blocked,
                        status: DashStatus.error,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: DashSpace.sm),
                Text(
                  'Queued = local only · Submitted = acknowledged for review, '
                  'not finalized attendance.',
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
            trailing: 'Advisory windows',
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
            title: 'Local capture mode',
            message: currentStatus == null
                ? 'Server status unknown. Scans save encrypted on this device. '
                      'Stop collecting and check status before syncing.'
                : 'Last checked state: ${currentStatus.state}. Scans save '
                      'locally only; stop collecting and check status before sync.',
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
                  : 'Scan QR',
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
            label: const Text('Stop collecting'),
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
              title: 'Upload acknowledgement unconfirmed',
              message:
                  'Original upload acknowledgement is unconfirmed: '
                  '${counts.attempted} '
                  '${counts.attempted == 1 ? "scan" : "scans"}. '
                  'The server may already have received this evidence. '
                  'Retry the same saved evidence; never replace it.',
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
                'Sync all queued scans before declaring completion.',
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
                label: const Text('Resume local collection'),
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
                label: const Text('Resume local collection'),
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
            (
              label: 'Preparation ID',
              value: saved.preparation.id,
              copyable: true,
            ),
            (
              label: 'State at issuance (historical)',
              value: '${saved.preparation.receipt['prepared_event_state']}',
              copyable: false,
            ),
            (
              label: 'Retained accounting',
              value: saved.disposition ?? 'Not declared',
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
              title: 'Original Staff session unavailable.',
              message:
                  'Sign back in with the original account to review retained '
                  'local evidence.',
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
                content: Text('Stop collecting before leaving this workspace.'),
              ),
            );
          } else if (_busy) {
            unawaited(_leavePending());
          }
        },
        child: Scaffold(
          appBar: AppBar(
            title: Text(
              widget.focusedMode ? 'Event Operations' : 'Offline attendance',
            ),
            actions: [
              if (!collecting && !widget.focusedMode)
                IconButton(
                  tooltip: 'Refresh assignments',
                  onPressed: _busy || _loading ? null : () => _refresh(),
                  icon: const Icon(Icons.refresh_rounded),
                ),
            ],
          ),
          body: Column(
            children: [
              const DashAlphaStrip(),
              if (_busy || _loading) const LinearProgressIndicator(),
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
                                          label: 'Prepared',
                                        )
                                      : event.canPrepare
                                      ? const DashStatusPill(
                                          status: DashStatus.warning,
                                          icon: Icons
                                              .download_for_offline_outlined,
                                          label: 'Needs prep',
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
                            title: 'Saved preparations on this device',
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
                                    'Other organizations — retained recovery',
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
                                    schedule: preparation.canCapture
                                        ? 'Saved locally · Ready for offline scanning'
                                        : 'Capture closed · Evidence retained',
                                    primaryPill: preparation.canCapture
                                        ? const DashStatusPill(
                                            status: DashStatus.success,
                                            icon: Icons.offline_pin_outlined,
                                            label: 'Ready offline',
                                          )
                                        : const DashStatusPill(
                                            status: DashStatus.neutral,
                                            icon: Icons.lock_outline_rounded,
                                            label: 'Capture closed',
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
              title: 'Secure context unavailable.',
              message: 'Existing local evidence is retained.',
            ),
          ),
        ),
      );
    }
  }
}
