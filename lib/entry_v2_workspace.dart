import 'dart:async';

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'account_identity.dart';
import 'dash_theme.dart';
import 'entry_v2.dart';
import 'offline_capture.dart';
import 'offline_v2.dart';
import 'offline_v2_gateway.dart';
import 'secure_attendance_store.dart';
import 'student_qr_scanner.dart';

/// Ordinary assigned-event navigation and original encrypted recovery.
/// No arbitrary event ID entry or fixture selector.
class EntryV2Workspace extends StatefulWidget {
  const EntryV2Workspace({
    super.key,
    required this.controller,
    required this.discovery,
    required this.accountChanges,
    this.scannerBuilder,
    this.organizationId,
  });

  final OfflineV2Controller controller;
  final V2Discovery discovery;
  final Stream<String?> accountChanges;
  final ScannerSurfaceBuilder? scannerBuilder;
  final String? organizationId;

  @override
  State<EntryV2Workspace> createState() => _EntryV2WorkspaceState();
}

class _EntryV2WorkspaceState extends State<EntryV2Workspace>
    with WidgetsBindingObserver {
  OfflineV2Controller get controller => widget.controller;
  StreamSubscription<String?>? _auth;
  List<V2AssignedEvent> _events = [];
  Map<String, String> _organizationNames = const {};
  V2AssignedEvent? _detail;
  String? _discoveryError;
  bool _discovered = false;
  bool _loading = false;
  bool _foreground = true;
  int _epoch = 0;
  bool _busy = false;
  String? _message;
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
    _auth = widget.accountChanges.listen((_) {
      if (!controller.accountAvailable) {
        controller.detach();
        _epoch++;
        if (mounted) {
          _dismissActiveRoute();
          setState(() {
            _message = null;
            _organizationNames = const {};
            _verifiedStatus = null;
            _verifiedPreparationId = null;
          });
        }
      }
    });
    unawaited(_refresh());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (!_foreground) {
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
  }

  @override
  void dispose() {
    _epoch++;
    controller.suspend();
    unawaited(_auth?.cancel());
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
        setState(() => _message = _failure(operation, error));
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

  Future<void> _refresh() async {
    if (_busy ||
        _loading ||
        !_foreground ||
        !controller.accountAvailable ||
        controller.collecting) {
      return;
    }
    final epoch = ++_epoch;
    setState(() {
      _events = [];
      _organizationNames = const {};
      _discovered = false;
      _loading = true;
      _discoveryError = null;
      _detail = null;
      _message = null;
      _verifiedStatus = null;
      _verifiedPreparationId = null;
    });
    try {
      controller.clearSelection();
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
      if (_current(epoch)) setState(() => _organizationNames = names);
    } catch (error) {
      if (_current(epoch)) {
        setState(
          () => _discoveryError =
              '${_failure('Assignment discovery', error)} '
              'Saved recovery remains separate.',
        );
      }
    } finally {
      if (_current(epoch)) setState(() => _loading = false);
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
    setState(
      () => _message = saved.canCapture
          ? 'Original preparation saved. Start explicitly.'
          : 'Original preparation saved. Capture is closed.',
    );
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
    // The controller fences every network continuation after await and every
    // local clock continuation before writing to the owner-bound store.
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

  Future<void> _scan(int epoch) async {
    V2PendingQr? observation;
    try {
      final route = MaterialPageRoute<String>(
        builder: (_) => StudentQrScannerPage(
          scannerBuilder: widget.scannerBuilder,
          onObservation: (id) async {
            observation = await controller.observeQr(id);
          },
        ),
      );
      _activeRoute = route;
      final result = await Navigator.of(
        context,
        rootNavigator: true,
      ).push(route);
      if (identical(_activeRoute, route)) _activeRoute = null;
      final pending = observation;
      if (!_current(epoch) ||
          result == null ||
          pending == null ||
          result != pending.studentId) {
        return;
      }
      if (pending.warning != null) {
        final description = switch (pending.warning!) {
          V2Warning.early => 'Before the planned checkpoint window.',
          V2Warning.late => 'At or after the planned checkpoint end.',
          V2Warning.unknown => 'The observation clock is unavailable.',
        };
        if (!await _confirm(
          'Schedule warning',
          '$description Continue collecting unverified evidence?',
          'Continue',
        )) {
          return;
        }
        controller.continueAfterWarning(pending);
      }
      final saved = controller.selected!;
      final checkpoint = saved.preparation.checkpoints.singleWhere(
        (c) => c.id == pending.checkpointId,
      );
      final organization = organizationLabel(
        saved.scope.organizationId,
        _organizationNames,
      );
      if (!await _confirm(
        'Confirm local capture',
        '${saved.preparation.receipt['event_title']}\n'
            '$organization\n'
            '${checkpoint.label} (${checkpoint.direction})\n'
            'Student ID: ${maskStudentId(pending.studentId)}\n'
            'Save locally only. The server has not verified this evidence.',
        'Save locally',
      )) {
        return;
      }
      final claim = await controller.confirm(pending);
      final clock = claim.parameters['p_clock'] as Map;
      if (_current(epoch)) {
        setState(
          () => _message = clock['anomaly'] == 'none'
              ? 'Scan saved on this device. Sync after collection closes.'
              : 'Saved locally with uncertain timing. No attendance decision.',
        );
      }
    } finally {
      controller.cancelQr();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!controller.accountAvailable) {
      return const Scaffold(
        body: Center(child: Text('Original Staff session unavailable.')),
      );
    }
    try {
      final saved = controller.selected;
      final counts = controller.counts;
      final collecting = controller.collecting;
      final visibleEvents = _events.where(
        (event) =>
            widget.organizationId == null ||
            event.organizationId == widget.organizationId,
      );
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
      final preparations = collecting
          ? const <V2SavedPreparation>[]
          : controller.savedPreparations;
      final localPreparations = preparations.where(
        (p) =>
            focusOrganization == null ||
            p.scope.organizationId == focusOrganization,
      );
      final otherPreparations = preparations.where(
        (p) =>
            focusOrganization != null &&
            p.scope.organizationId != focusOrganization,
      );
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
          appBar: AppBar(title: const Text('Offline attendance')),
          body: ListView(
            controller: _taskScroll,
            padding: const EdgeInsets.all(16),
            children: [
              const Text(developmentOnlyMessage),
              const Text(
                'Staff: collect → Head: close collection → Staff: sync and '
                'complete → Head: seal, reconcile and finalize.',
              ),
              if (!collecting && _detail != null) ...[
                if (saved == null) ...[
                  Text(
                    _detail!.title,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  Text(
                    organizationLabel(
                      _detail!.organizationId,
                      _organizationNames,
                    ),
                  ),
                  Text(
                    '${manilaTime(_detail!.starts)} – '
                    '${manilaTime(_detail!.ends)}',
                  ),
                ],
                Text(
                  detailStatus == null
                      ? 'Last assignment detail state: ${_detail!.state}'
                      : 'Latest checked preparation state: ${detailStatus.state}',
                ),
                if ((detailStatus?.state ?? _detail!.state) == 'DRAFT')
                  const Text(
                    'DRAFT is not an open event. Local evidence does not open '
                    'attendance; Backend validates actual opening and timing.',
                  ),
                if (saved == null)
                  for (final checkpoint in _detail!.checkpoints ?? [])
                    Text(
                      '${checkpoint.label} (${checkpoint.direction})\n'
                      '${manilaTime(checkpoint.opens)} – '
                      '${manilaTime(checkpoint.closes)}',
                    ),
              ],
              if (saved == null || counts == null) ...[
                if (_detail != null && controller.canPrepare)
                  FilledButton(
                    onPressed: _busy ? null : _prepare,
                    child: Text(
                      _detail!.preparationExists
                          ? 'Recover original preparation receipt'
                          : 'Prepare online',
                    ),
                  )
                else if (_detail?.preparationExists == true)
                  const Text(
                    'Original local preparation unavailable. Contact support; '
                    'do not prepare a replacement.',
                  )
                else if (_detail != null)
                  const Text('Preparation is not currently available.'),
              ] else ...[
                Text(
                  saved.preparation.receipt['event_title'] as String,
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                Text(
                  organizationLabel(
                    saved.scope.organizationId,
                    _organizationNames,
                  ),
                ),
                const Text(
                  'Local collection is unverified; the device cannot open an '
                  'event or determine official attendance.',
                ),
                if (!collecting)
                  FilledButton(
                    onPressed: _busy || !controller.canResume
                        ? null
                        : () => _run(
                            'Local recovery',
                            (_) => controller.resume(),
                          ),
                    child: const Text('Resume local collection'),
                  ),
                if (collecting) ...[
                  DropdownButton<String>(
                    isExpanded: true,
                    hint: const Text('Select checkpoint'),
                    value: controller.selectedCheckpoint,
                    items: [
                      for (final c in saved.preparation.checkpoints)
                        DropdownMenuItem(
                          value: c.id,
                          child: Text('${c.label} (${c.direction})'),
                        ),
                    ],
                    onChanged: _busy
                        ? null
                        : (id) {
                            if (id != null) {
                              setState(() => controller.selectCheckpoint(id));
                            }
                          },
                  ),
                  for (final checkpoint in saved.preparation.checkpoints)
                    if (checkpoint.id == controller.selectedCheckpoint)
                      Text(
                        'Planned window: ${manilaTime(checkpoint.opens)} – '
                        '${manilaTime(checkpoint.closes)}. Advisory only.',
                      ),
                  Text(
                    currentStatus == null
                        ? 'Server status unknown. Scans save locally. Stop '
                              'collecting and check status before sync.'
                        : currentStatus.state == 'DRAFT' ||
                              currentStatus.state == 'OPEN'
                        ? 'Last check: ${currentStatus.state}. Scans save '
                              'locally. Head must close collection before '
                              'sync; stop and check status.'
                        : 'Last check: ${currentStatus.state}. Scans save '
                              'locally; stop and check status before sync.',
                  ),
                  FilledButton(
                    onPressed: _busy || controller.selectedCheckpoint == null
                        ? null
                        : () => _run('Local capture', _scan),
                    child: const Text('Scan QR'),
                  ),
                  OutlinedButton(
                    onPressed: () => setState(() {
                      controller.stop();
                      _message = null;
                    }),
                    child: const Text('Stop collecting'),
                  ),
                ],
                if (collecting && _message != null)
                  Semantics(liveRegion: true, child: Text(_message!)),
                if (currentStatus != null && detailStatus == null)
                  Text(
                    'Latest checked preparation state: ${currentStatus.state}',
                  ),
                if (currentStatus == null)
                  const Text('Server status not checked for this selection.')
                else ...[
                  Text(
                    'Server durable claims: ${currentStatus.count}; '
                    '${currentStatus.sealed ? "sealed" : "not sealed"}',
                  ),
                  if (currentStatus.deadline != null)
                    Text(
                      'Last reported sync deadline: '
                      '${manilaTime(offlineInstant(currentStatus.deadline))}',
                    ),
                ],
                Text(
                  'State at issuance: '
                  '${saved.preparation.receipt['prepared_event_state']} '
                  '(historical, not current authority).',
                ),
                Semantics(
                  liveRegion: true,
                  child: Text(
                    'Queued locally: ${counts.queued} (not uploaded)\n'
                    'Attempted, acknowledgement unconfirmed: ${counts.attempted}\n'
                    'Submitted, acknowledgement saved: ${counts.submitted} (for review)\n'
                    'Blocked, evidence retained: ${counts.blocked}',
                  ),
                ),
                Text(
                  'Retained accounting: ${saved.disposition ?? "not declared"}',
                ),
                if (!saved.canCapture)
                  const Text(
                    'Capture is closed for this saved preparation. '
                    'Check server status; contact the owning event Head or '
                    'support if recovery is restricted.',
                  ),
                if (counts.unresolved > 0)
                  const Text(
                    'Original unresolved evidence remains saved. '
                    'Do not create replacement scans.',
                  ),
                if (currentStatus?.state == 'FINALIZED')
                  const Text(
                    'Event finalized. No new uploads or declarations. '
                    'Retain unresolved evidence for recovery or support.',
                  )
                else if (saved.disposition == 'completed')
                  const Text(
                    'This preparation is accounted as completed. Other '
                    'preparations and final attendance are separate.',
                  )
                else if (saved.disposition != null)
                  const Text(
                    'This preparation has terminal accounting. Retain '
                    'evidence and contact the owning event Head or support.',
                  )
                else if (currentStatus?.state == 'OPEN' ||
                    currentStatus?.state == 'DRAFT')
                  const Text(
                    'Wait for the event Head to close collection. '
                    'Reconnecting alone does not enable new uploads or '
                    'completion. Stop collecting and check server status.',
                  )
                else if (currentStatus?.sealed == true)
                  const Text(
                    'Uploads are sealed. Completion may still be declared '
                    'if all original claims are acknowledged and counts agree.',
                  )
                else if (currentStatus?.permitsNewUpload == true)
                  const Text(
                    'Last check: SYNCING, uploads not sealed. Sync explicitly; '
                    'the server rechecks eligibility and deadline. '
                    'Check status again before completing.',
                  )
                else
                  const Text(
                    'Current eligibility is unknown. Stop collecting and '
                    'check server status before new uploads or completion.',
                  ),
                if (counts.queued > 0 && !newUploadEligible)
                  const Text('New uploads paused. Queued evidence retained.'),
                if (counts.unresolved == 0 &&
                    currentStatus?.state == 'SYNCING' &&
                    currentStatus?.disposition == null &&
                    currentStatus?.count != counts.submitted)
                  const Text(
                    'Completion paused: local acknowledgements and server '
                    'counts differ. Contact the owning event Head or support.',
                  ),
                if (completionEligible && saved.intent == null)
                  const Text(
                    'Declare completion for this preparation only. '
                    'The Head still needs to reconcile and finalize.',
                  ),
                if (hasAttempted && !newUploadEligible)
                  const Text(
                    'Original attempted uploads may be recovered using their '
                    'saved immutable payloads; queued uploads remain paused.',
                  ),
                if (saved.intent != null)
                  Text('Retained completion count: ${saved.intent}'),
                if (saved.intent != null && saved.completionReceipt == null)
                  const Text(
                    'Original completion receipt is not saved. '
                    'The server may already have recorded it. Check status or '
                    'retry the original count.',
                  ),
                if (!collecting) ...[
                  OutlinedButton(
                    onPressed: _busy
                        ? null
                        : () => _run('Status check', (epoch) async {
                            final status = await controller.checkStatus();
                            if (_current(epoch)) {
                              setState(() {
                                _verifiedStatus = status;
                                _verifiedPreparationId =
                                    controller.selected?.preparation.id;
                                _message = null;
                              });
                            }
                          }),
                    child: const Text('Check server status'),
                  ),
                  if (hasAttempted)
                    Text(
                      'Original upload acknowledgement is unconfirmed: '
                      '${counts.attempted} '
                      '${counts.attempted == 1 ? "scan" : "scans"}. '
                      'The server may already have received this evidence. '
                      'Retry the same saved evidence; never replace it.',
                    ),
                  FilledButton(
                    onPressed: _busy || (!newUploadEligible && !hasAttempted)
                        ? null
                        : () => _run(
                            'Synchronization',
                            (_) => controller.sync(
                              recoveryOnly: !newUploadEligible,
                            ),
                          ),
                    child: Text(
                      hasAttempted && !newUploadEligible
                          ? 'Recover original attempted uploads'
                          : 'Synchronize selected preparation',
                    ),
                  ),
                  FilledButton(
                    onPressed: _busy || !completionEligible
                        ? null
                        : () => _run('Completion', (epoch) async {
                            final count = counts.submitted;
                            final acknowledged = count == 1
                                ? '1 scan has been acknowledged by the server.'
                                : '$count scans have been acknowledged by the server.';
                            final countLabel =
                                '$count ${count == 1 ? "scan" : "scans"}';
                            final intent = saved.intent;
                            final retryNotice = intent == null
                                ? ''
                                : 'Retry the original saved declaration of '
                                      '$intent ${intent == 1 ? "scan" : "scans"}. ';
                            if (await _confirm(
                              'Complete preparation?',
                              '${saved.preparation.receipt['event_title']}\n'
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
                            }
                          }),
                    child: Text(
                      saved.intent == null || saved.completionReceipt != null
                          ? 'Complete preparation'
                          : 'Retry saved declaration',
                    ),
                  ),
                ],
              ],
              if (_busy) const LinearProgressIndicator(),
              if (!collecting && _message != null)
                Semantics(liveRegion: true, child: Text(_message!)),
              if (!collecting) ...[
                const SizedBox(height: 16),
                Text(
                  'Assigned events',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                OutlinedButton(
                  onPressed: _busy || _loading ? null : _refresh,
                  child: const Text('Refresh assignments'),
                ),
                if (_loading) const LinearProgressIndicator(),
                if (_discoveryError != null) Text(_discoveryError!),
                if (!_loading && !_discovered && _discoveryError == null)
                  const Text(
                    'Connect to the internet and tap Refresh assignments.',
                  ),
                if (_discovered && visibleEvents.isEmpty)
                  Text(
                    widget.organizationId == null
                        ? 'No offline-ready events are assigned to you. Ask your organizer to check your assignment.'
                        : 'No offline-ready events are assigned to you in this organization.',
                  ),
                for (final organization in organizations) ...[
                  Text(organizationLabel(organization, _organizationNames)),
                  for (final event in visibleEvents)
                    if (event.organizationId == organization)
                      Card(
                        child: ListTile(
                          title: Text(event.title),
                          subtitle: Text(
                            'Last discovery state: ${event.state}',
                          ),
                          selected:
                              detail?.eventId == event.eventId &&
                              detail?.assignmentId == event.assignmentId,
                          onTap: _busy ? null : () => _open(event),
                        ),
                      ),
                ],
                const Text('Saved encrypted preparations — this account only'),
                for (final group in [localPreparations, otherPreparations])
                  if (group.isNotEmpty) ...[
                    if (identical(group, otherPreparations))
                      const Text('Other organizations — retained recovery')
                    else if (focusOrganization != null)
                      const Text('Current organization scope'),
                    for (final preparation in group)
                      Card(
                        child: ListTile(
                          title: Text(
                            preparation.preparation.receipt['event_title']
                                as String,
                          ),
                          subtitle: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                organizationLabel(
                                  preparation.scope.organizationId,
                                  _organizationNames,
                                ),
                              ),
                              Text(
                                preparation.canCapture
                                    ? 'Original saved scope — local recovery'
                                    : 'Capture closed — evidence retained',
                              ),
                            ],
                          ),
                          selected:
                              saved?.preparation.id ==
                              preparation.preparation.id,
                          onTap: _busy
                              ? null
                              : () => _recover(preparation.preparation.id),
                        ),
                      ),
                  ],
              ],
              Text(
                'Device unresolved claims: ${controller.installationUnresolved} / 2400 '
                '(development limit)',
              ),
              if (saved != null) Text('Preparation: ${saved.preparation.id}'),
            ],
          ),
        ),
      );
    } catch (_) {
      return const Scaffold(
        body: Center(
          child: Text('Secure context unavailable. Evidence retained.'),
        ),
      );
    }
  }
}
