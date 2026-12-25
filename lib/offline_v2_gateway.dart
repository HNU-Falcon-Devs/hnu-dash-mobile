import 'package:supabase_flutter/supabase_flutter.dart';

import 'development_scan_policy.dart';
import 'entry_v2.dart';
import 'offline_capture.dart';
import 'offline_roster_metadata.dart';
import 'offline_v2.dart';
import 'scan_ingestion.dart';
import 'secure_attendance_store.dart';

enum V2Rpc {
  prepare('prepare_offline_capture_v2'),
  status('get_offline_preparation_status_v2'),
  submit('submit_offline_capture_v2'),
  complete('complete_offline_preparation_v2');

  const V2Rpc(this.nameOnServer);

  final String nameOnServer;
}

typedef V2RpcCall = Future<dynamic> Function(
  V2Rpc operation,
  Map<String, dynamic> parameters,
  String bearer,
);

Future<dynamic> pinnedV2Rpc(
  SupabaseClient client,
  V2Rpc operation,
  Map<String, dynamic> parameters,
  String bearer,
) => client
    .rpc(operation.nameOnServer, params: parameters)
    .setHeader('Authorization', 'Bearer $bearer');

enum V2RecoveryReason { uploadPaused, countMismatch, completionClosed }

class V2RecoveryRestriction extends StateError {
  V2RecoveryRestriction(this.reason) : super('Original recovery restricted.');

  final V2RecoveryReason reason;
}

class V2PendingQr {
  const V2PendingQr._(
    this.studentId,
    this.checkpointId,
    this.observation,
    this.warning,
  );

  final String studentId, checkpointId;
  final V2Observation observation;
  final V2Warning? warning;
}

/// Owner-bound policy-2 capture and synchronization. Runtime entry uses
/// validated registered discovery; existing synthetic fixtures remain tests.
/// Account epoch must change on sign-out/switch, including A -> B -> A.
class OfflineV2Controller {
  factory OfflineV2Controller({
    required SecureAttendanceStore store,
    required CurrentStaffId currentStaffId,
    required int Function() accountEpoch,
    required CurrentStaffSession liveSession,
    required bool Function() foreground,
    required V2RpcCall rpc,
    RosterMetadataRpc? rosterRpc,
    V2Clock clock = observeAndroidClock,
    Iterable<String> initialTerminalEvents = const {},
  }) => OfflineV2Controller._(
    store,
    currentStaffId,
    accountEpoch,
    liveSession,
    foreground,
    rpc,
    rosterRpc,
    clock,
    Set<String>.from(initialTerminalEvents),
  );

  OfflineV2Controller._(
    this._store,
    this._currentStaffId,
    this._accountEpoch,
    this._liveSession,
    this._foreground,
    this._rpc,
    this._rosterRpc,
    this._clock,
    this._fencedTerminalEvents,
  ) : _owner = _store.staffUserId,
      _ownerEpoch = _accountEpoch();

  final SecureAttendanceStore _store;
  final String _owner;
  final CurrentStaffId _currentStaffId;
  final int Function() _accountEpoch;
  final int _ownerEpoch;
  final CurrentStaffSession _liveSession;
  final bool Function() _foreground;
  final V2RpcCall _rpc;
  final RosterMetadataRpc? _rosterRpc;
  final V2Clock _clock;
  final Set<String> _fencedTerminalEvents;

  V2Scope? _scope;
  String? _selected;
  String? _checkpoint;
  bool _prepareAllowed = false;
  bool _replayOnly = false;
  bool _knownClosed = false;
  bool _observedOpen = false;
  bool _collecting = false;
  bool _invalidated = false;
  bool _busy = false;
  bool _captureOperation = false;
  int _networkEpoch = 0;
  int _rosterEpoch = 0;
  int? _activeRosterRevalidationEpoch;
  int _segment = 0;
  V2PendingQr? _pending;
  bool _warningAccepted = false;
  final _warnings = V2Warnings();

  bool get collecting => _collecting;
  String? get selectedCheckpoint => _checkpoint;
  bool get accountAvailable =>
      !_invalidated &&
      _currentStaffId() == _owner &&
      _accountEpoch() == _ownerEpoch;

  void _ensureOwner() {
    if (!accountAvailable) {
      throw StateError('The original Staff session is unavailable.');
    }
  }

  void _ensureIdle() {
    _ensureOwner();
    if (_busy) throw StateError('Another operation is in progress.');
  }

  V2SavedPreparation? get selected {
    _ensureOwner();
    final id = _selected;
    return id == null ? null : _store.readV2Preparation(id);
  }

  V2Counts? get counts {
    _ensureOwner();
    final id = _selected;
    return id == null ? null : _store.v2Counts(id);
  }

  int get installationUnresolved {
    _ensureOwner();
    return _store.installationUnresolvedCount();
  }

  List<V2SavedPreparation> get savedPreparations {
    _ensureOwner();
    return _store.savedV2Preparations();
  }

  bool get canPrepare => accountAvailable && _prepareAllowed;

  /// True only when both persisted preparation state AND in-memory known
  /// terminal event fencing permit capture.
  bool isCapturePermitted(V2SavedPreparation saved) =>
      saved.canCapture && !_fencedTerminalEvents.contains(saved.scope.eventId);

  bool get canResume {
    if (!accountAvailable) return false;
    final current = selected;
    if (current == null || !isCapturePermitted(current)) return false;
    return _store.permitsV2Collection();
  }

  void clearSelection() {
    _ensureIdle();
    stop();
    _scope = null;
    _selected = null;
    _prepareAllowed = false;
    _replayOnly = false;
    _knownClosed = false;
    _observedOpen = false;
  }

  /// An exact local receipt is required for offline recovery. Never synthesize
  /// a scope from a list item or replace a missing receipt.
  void selectSaved(String id) {
    _ensureIdle();
    stop();
    _scope = null;
    _selected = null;
    _prepareAllowed = false;
    _replayOnly = false;
    _knownClosed = false;
    _observedOpen = false;
    final saved = _store.readV2Preparation(id);
    _scope = saved.scope;
    _selected = saved.preparation.id;
  }

  /// Known closure or contradictory discovery permanently fences the original
  /// capture context. Event-wide terminal state (SYNCING/FINALIZED) records an
  /// immediate fail-closed in-memory fence BEFORE attempting SQLCipher
  /// persistence, so capture/resume remain blocked even if the DB write fails.
  /// Any persistence failure is rethrown so callers never mistake it for a
  /// durable fence. Absence from a changing list is not a status receipt.
  void observeAssignment(V2AssignedEvent event) {
    _ensureIdle();
    if (event.terminal) {
      _fencedTerminalEvents.add(event.eventId);
    }
    Object? firstFailure;
    for (final saved in savedPreparations) {
      final scope = saved.scope;
      if (scope.eventId != event.eventId) continue;
      final id = saved.preparation.id;
      if (event.terminal) {
        if (_selected == id) stop();
        try {
          _store.stopV2Capture(id);
        } catch (error) {
          firstFailure ??= error;
        }
        continue;
      }
      if (scope.assignmentId != event.assignmentId) continue;
      if (scope.organizationId != event.organizationId ||
          !event.preparationExists) {
        if (_selected == id) stop();
        try {
          _store.stopV2Capture(id);
        } catch (error) {
          firstFailure ??= error;
        }
      } else {
        try {
          if (!_store.recordV2DiscoveryState(id, event.state)) {
            if (_selected == id) stop();
          }
        } catch (error) {
          firstFailure ??= error;
        }
      }
    }
    if (firstFailure != null) {
      Error.throwWithStackTrace(firstFailure, StackTrace.current);
    }
  }

  void fenceAssignment(V2AssignedEvent event) {
    _ensureIdle();
    for (final saved in savedPreparations) {
      final scope = saved.scope;
      if (scope.eventId == event.eventId &&
          scope.assignmentId == event.assignmentId) {
        _store.stopV2Capture(saved.preparation.id);
        if (_selected == saved.preparation.id) stop();
      }
    }
  }

  /// Only a validated detail supplies a fresh registered scope. A persisted
  /// request may recover an ambiguous original receipt, not issue another.
  void selectRegistered(V2AssignedEvent event) {
    _ensureIdle();
    stop();
    _scope = null;
    _selected = null;
    _prepareAllowed = false;
    _replayOnly = false;
    _knownClosed = false;
    _observedOpen = false;
    try {
      observeAssignment(event);
    } catch (_) {
      if (!event.terminal) rethrow;
      // In-memory fail-closed fence is already active in _fencedTerminalEvents;
      // allow selecting the saved preparation so upload recovery remains usable.
    }
    if (event.checkpoints == null || event.checkpoints!.isEmpty) return;
    final scope = event.scope;
    final V2SavedPreparation? saved;
    try {
      saved = _store.findV2Preparation(scope);
    } catch (_) {
      fenceAssignment(event);
      rethrow;
    }
    _scope = scope;
    _selected = saved?.preparation.id;
    if (saved != null) return;
    _replayOnly = event.preparationExists;
    _knownClosed = event.terminal;
    _observedOpen = event.state == 'OPEN';
    _prepareAllowed =
        event.canPrepare || (_replayOnly && _store.hasV2Request(scope));
  }

  /// Select an injected fixture and recover the exact encrypted context.
  /// Does not perform login, network access, re-anchoring, or resume capture.
  void selectFixture(V2Scope scope) {
    _ensureIdle();
    stop();
    _scope = null;
    _selected = null;
    _selected = _store.findV2Preparation(scope)?.preparation.id;
    _scope = scope;
    _prepareAllowed = _selected == null;
    _replayOnly = false;
    _knownClosed = false;
    _observedOpen = false;
  }

  void stop() {
    _rosterEpoch++;
    _collecting = false;
    _checkpoint = null;
    _segment++;
    _pending = null;
    _warningAccepted = false;
    _warnings.reset();
  }

  void suspend() {
    stop();
    _networkEpoch++;
  }

  /// A new controller and newly opened owner-bound handle are required after
  /// sign-out/account change; close the original handle without deleting data.
  Future<void> invalidate() async {
    detach();
    await _store.close();
  }

  /// The ordinary Staff gateway owns the shared store and closes it itself.
  void detach() {
    suspend();
    _invalidated = true;
    _selected = null;
    _scope = null;
    _prepareAllowed = false;
    _replayOnly = false;
    _knownClosed = false;
    _observedOpen = false;
  }

  void _ensureNetwork(int epoch) {
    _ensureOwner();
    if (!_foreground() || epoch != _networkEpoch) {
      throw StateError('Foreground operation interrupted; evidence retained.');
    }
  }

  Future<T> _exclusive<T>(Future<T> Function(int epoch) operation) async {
    _ensureIdle();
    final epoch = _networkEpoch;
    _ensureNetwork(epoch);
    if (_collecting || _captureOperation) {
      throw StateError('Stop collecting before online actions.');
    }
    _busy = true;
    _rosterEpoch++;
    try {
      return await operation(epoch);
    } finally {
      _busy = false;
    }
  }

  Future<StaffScanSession> _session(int epoch) async {
    _ensureNetwork(epoch);
    final session = await _liveSession();
    _ensureNetwork(epoch);
    if (session == null ||
        session.staffUserId != _owner ||
        session.accessToken.isEmpty) {
      throw StateError('Live original Staff session is unavailable.');
    }
    return session;
  }

  Future<dynamic> _call(
    V2Rpc operation,
    Map<String, dynamic> parameters,
    StaffScanSession session,
    int epoch,
  ) async {
    _ensureNetwork(epoch);
    final result = await _rpc(operation, parameters, session.accessToken);
    _ensureNetwork(epoch);
    return result;
  }

  Future<void> prepare() => _exclusive((epoch) async {
    final scope = _scope;
    if (scope == null || _selected != null || !_prepareAllowed) {
      throw StateError('No eligible original preparation request.');
    }
    final session = await _session(epoch);
    final start = await _clock();
    _ensureNetwork(epoch);
    final request = _store.reserveV2Request(
      scope,
      start,
      requireExisting: _replayOnly,
    );
    final raw = await _call(
      V2Rpc.prepare,
      {
        'p_event_id': scope.eventId,
        'p_assignment_id': scope.assignmentId,
        'p_request_id': request.id,
      },
      session,
      epoch,
    );
    final end = await _clock();
    _ensureNetwork(epoch);
    final preparation = V2Preparation.parse(raw, scope, _owner, request.id);
    if (_replayOnly && !preparation.replayed) {
      throw const FormatException('Expected the original preparation receipt.');
    }
    final original = request.created && !preparation.replayed;
    final anchor = V2Anchor(
      request.observation,
      original ? end : null,
      original
          ? 'original'
          : preparation.replayed
          ? 'replayed'
          : 'unknown',
    );
    _store.saveV2Preparation(
      request,
      preparation,
      anchor,
      captureClosed: _knownClosed,
      observedOpen: _observedOpen,
    );
    _selected = preparation.id;
    _prepareAllowed = false;
    final saved = _store.readV2Preparation(preparation.id);
    if (saved.canCapture && _rosterRpc != null) {
      await _refreshRosterMetadataInOp(saved, epoch);
    }
  });

  Future<RosterDownloadOutcome> _refreshRosterMetadataInOp(
    V2SavedPreparation saved,
    int epoch,
  ) async {
    final rpc = _rosterRpc;
    if (rpc == null || !saved.canCapture) {
      return RosterDownloadOutcome.transportOrInterrupted;
    }
    final frozenAt = offlineInstant(
      saved.preparation.receipt['roster_frozen_at'],
    );
    return downloadAndSaveRosterMetadata(
      store: _store,
      policyVersion: 2,
      preparationId: saved.preparation.id,
      eventId: saved.scope.eventId,
      assignmentId: saved.scope.assignmentId,
      staffUserId: _owner,
      expectedRosterFrozenAt: frozenAt,
      session: _liveSession,
      shouldContinue: () =>
          accountAvailable && _foreground() && epoch == _networkEpoch,
      rpc: rpc,
      clock: _clock,
    );
  }

  /// Online revalidation of display-only roster metadata for the selected
  /// active Policy-2 preparation. Replaces only metadata/deadline; never
  /// renews the preparation or capture clock anchor.
  Future<RosterDownloadOutcome> revalidateRosterMetadata() async {
    if (_rosterRpc == null) return RosterDownloadOutcome.transportOrInterrupted;
    return _exclusive((epoch) async {
      final id = _selectedId();
      final saved = _store.readV2Preparation(id);
      if (!saved.canCapture) {
        _store.clearRosterMetadata(policyVersion: 2, preparationId: id);
        return RosterDownloadOutcome.revokedOrUnavailable;
      }
      return _refreshRosterMetadataInOp(saved, epoch);
    });
  }

  /// Non-exclusive resume-time display-only refresh while idle, kept outside
  /// the operation lock so stalled or offline networks never block resuming
  /// local collection or explicit actions.
  Future<RosterDownloadOutcome> revalidateIdleRoster() async {
    final rpc = _rosterRpc;
    final id = _selected;
    if (rpc == null ||
        id == null ||
        _activeRosterRevalidationEpoch == _rosterEpoch ||
        _busy ||
        !accountAvailable ||
        !_foreground() ||
        _collecting) {
      return RosterDownloadOutcome.transportOrInterrupted;
    }
    final generation = _rosterEpoch;
    _activeRosterRevalidationEpoch = generation;
    try {
      final saved = _store.readV2Preparation(id);
      if (!saved.canCapture) {
        _store.clearRosterMetadata(policyVersion: 2, preparationId: id);
        return RosterDownloadOutcome.revokedOrUnavailable;
      }
      return await downloadAndSaveRosterMetadata(
        store: _store,
        policyVersion: 2,
        preparationId: id,
        eventId: saved.scope.eventId,
        assignmentId: saved.scope.assignmentId,
        staffUserId: _owner,
        expectedRosterFrozenAt: offlineInstant(
          saved.preparation.receipt['roster_frozen_at'],
        ),
        session: _liveSession,
        shouldContinue: () =>
            accountAvailable &&
            _foreground() &&
            !_collecting &&
            !_busy &&
            _selected == id &&
            generation == _rosterEpoch,
        rpc: rpc,
        clock: _clock,
      );
    } catch (_) {
      return RosterDownloadOutcome.transportOrInterrupted;
    } finally {
      if (_activeRosterRevalidationEpoch == generation) {
        _activeRosterRevalidationEpoch = null;
      }
    }
  }

  /// Connectivity-triggered display-only refresh, deliberately separate from
  /// the capture and sync operation lock. A denial invalidates only metadata.
  Future<RosterDownloadOutcome> revalidateCollectingRoster() async {
    final rpc = _rosterRpc;
    final id = _selected;
    if (rpc == null ||
        id == null ||
        _activeRosterRevalidationEpoch == _rosterEpoch ||
        !accountAvailable ||
        !_foreground() ||
        !_collecting) {
      return RosterDownloadOutcome.transportOrInterrupted;
    }
    final generation = _rosterEpoch;
    _activeRosterRevalidationEpoch = generation;
    try {
      final saved = _store.readV2Preparation(id);
      if (!saved.canCapture) return RosterDownloadOutcome.revokedOrUnavailable;
      return await downloadAndSaveRosterMetadata(
        store: _store,
        policyVersion: 2,
        preparationId: id,
        eventId: saved.scope.eventId,
        assignmentId: saved.scope.assignmentId,
        staffUserId: _owner,
        expectedRosterFrozenAt: offlineInstant(
          saved.preparation.receipt['roster_frozen_at'],
        ),
        session: _liveSession,
        shouldContinue: () =>
            accountAvailable &&
            _foreground() &&
            _collecting &&
            _selected == id &&
            generation == _rosterEpoch,
        rpc: rpc,
        clock: _clock,
      );
    } catch (_) {
      return RosterDownloadOutcome.transportOrInterrupted;
    } finally {
      if (_activeRosterRevalidationEpoch == generation) {
        _activeRosterRevalidationEpoch = null;
      }
    }
  }

  /// Exact display-only frozen student identity lookup for scanner
  /// confirmation. Nonblocking: returns null on missing, expired, rebooted,
  /// or uncertain-clock state without affecting capture authority.
  Future<OfflineRosterStudent?> lookupRosterStudent(String studentId) async {
    if (!accountAvailable || !_foreground() || !_collecting) return null;
    final id = _selected;
    if (id == null) return null;
    try {
      final saved = _store.readV2Preparation(id);
      if (!saved.canCapture) return null;
      if (_store.readRosterMetadataHeader(
            policyVersion: 2,
            preparationId: id,
          ) ==
          null) {
        return null;
      }
      final sinceObservation = Stopwatch()..start();
      final now = await _clock();
      if (!accountAvailable ||
          !_foreground() ||
          !_collecting ||
          _selected != id) {
        return null;
      }
      return _store.lookupRosterMetadata(
        policyVersion: 2,
        preparationId: id,
        studentId: studentId,
        clockNow: now,
        sinceObservation: sinceObservation,
      );
    } catch (_) {
      return null;
    }
  }

  /// Resume only the stored, originally authorized context. Offline recovery
  /// cannot refresh privileges or establish a new anchor. Backend may have
  /// closed or revoked the assignment while the device was disconnected.
  void resume() {
    _ensureIdle();
    final saved = selected;
    if (!_foreground() || saved == null || !canResume) {
      throw StateError('The original preparation cannot resume capture.');
    }
    stop();
    _collecting = true;
  }

  void selectCheckpoint(String id) {
    _ensureIdle();
    final saved = selected;
    if (!_collecting ||
        saved == null ||
        !isCapturePermitted(saved) ||
        !saved.preparation.checkpoints.any((c) => c.id == id)) {
      throw StateError('Select a checkpoint in the original preparation.');
    }
    if (_checkpoint != id) {
      _segment++;
      _pending = null;
      _warningAccepted = false;
      _warnings.reset();
      _checkpoint = id;
    }
  }

  OfflineCheckpoint _captureContext() {
    _ensureIdle();
    final saved = selected;
    if (!_foreground() ||
        !_collecting ||
        saved == null ||
        !isCapturePermitted(saved) ||
        _checkpoint == null) {
      throw StateError('Local capture is unavailable.');
    }
    return saved.preparation.checkpoints.singleWhere(
      (c) => c.id == _checkpoint,
    );
  }

  /// Called at validated QR callback, BEFORE camera shutdown/confirmation.
  /// No live session lookup or RPC is performed in the capture path.
  Future<V2PendingQr> observeQr(String studentId) async {
    final checkpoint = _captureContext();
    if (!isApprovedDevelopmentStudentId(studentId) ||
        _pending != null ||
        _captureOperation) {
      throw StateError('Approved Student ID QR required.');
    }
    final redundant = _store.findRedundantV2Claim(
      preparationId: _selected!,
      checkpointId: checkpoint.id,
      studentId: studentId,
    );
    if (redundant != null) {
      throw redundant;
    }
    final segment = _segment;
    _captureOperation = true;
    final V2Observation qr;
    try {
      qr = await _clock();
    } finally {
      _captureOperation = false;
    }
    _captureContext();
    if (_segment != segment || _pending != null) {
      throw StateError('Collection segment changed.');
    }
    final pending = V2PendingQr._(
      studentId,
      checkpoint.id,
      qr,
      _warnings.observe(checkpoint, qr),
    );
    _pending = pending;
    _warningAccepted = false;
    return pending;
  }

  void continueAfterWarning(V2PendingQr pending) {
    _captureContext();
    if (!identical(_pending, pending) || pending.warning == null) {
      throw StateError('The warning is no longer current.');
    }
    _warnings.acknowledge();
    _warningAccepted = true;
  }

  void cancelQr() {
    _pending = null;
    _warningAccepted = false;
  }

  Future<V2Claim> confirm(V2PendingQr pending) async {
    _captureContext();
    if (_captureOperation ||
        !identical(_pending, pending) ||
        (pending.warning != null && !_warningAccepted)) {
      throw StateError(
        'Explicit warning continuation and confirmation required.',
      );
    }
    final segment = _segment;
    final id = _selected!;
    // Prevent duplicate confirmation even while the native clock is sampled.
    _pending = null;
    _warningAccepted = false;
    _captureOperation = true;
    final V2Observation confirmation;
    try {
      confirmation = await _clock();
    } finally {
      _captureOperation = false;
    }
    _captureContext();
    if (_segment != segment || _selected != id) {
      throw StateError('Collection segment changed.');
    }
    return _store.createV2Claim(
      preparationId: id,
      checkpointId: pending.checkpointId,
      studentId: pending.studentId,
      qr: pending.observation,
      confirmation: confirmation,
    );
  }

  String _selectedId() {
    final id = _selected;
    if (id == null) throw StateError('Select a saved preparation.');
    _store.readV2Preparation(id);
    return id;
  }

  Future<V2Status> _status(String id, int epoch) async {
    final eventId = _store.readV2Preparation(id).scope.eventId;
    try {
      final session = await _session(epoch);
      final raw = await _call(
        V2Rpc.status,
        {'p_preparation_id': id},
        session,
        epoch,
      );
      final status = V2Status.parse(raw, id);
      if (!status.permitsCapture) {
        _fencedTerminalEvents.add(eventId);
        if (_selected == id) stop();
      }
      try {
        _store.recordV2Status(id, status);
      } on V2StatusContradiction {
        rethrow;
      } on FormatException {
        rethrow;
      } on StateError {
        rethrow;
      } catch (_) {
        if (status.permitsCapture) rethrow;
        // Durable capture_closed write failed for a non-capturable event;
        // keep the in-memory fence active so upload recovery can still
        // proceed without requiring the fence write to succeed.
      }
      if (status.permitsCapture && _rosterRpc != null) {
        final saved = _store.readV2Preparation(id);
        if (saved.canCapture) {
          await _refreshRosterMetadataInOp(saved, epoch);
        }
      }
      return status;
    } on PostgrestException catch (error) {
      _ensureNetwork(epoch);
      if (error.code == '42501' || error.code == '55000') {
        _fencedTerminalEvents.add(eventId);
        if (_selected == id) stop();
        try {
          _store.stopV2Capture(id);
        } catch (_) {
          // Keep in-memory fence active without masking the server error.
        }
      }
      rethrow;
    } on V2StatusContradiction {
      _ensureNetwork(epoch);
      // The rejected status transaction has rolled back. Persist the capture
      // closure separately without replacing the retained server evidence.
      _fencedTerminalEvents.add(eventId);
      if (_selected == id) stop();
      try {
        _store.stopV2Capture(id);
      } catch (_) {
        // Keep in-memory fence active without masking the contradiction.
      }
      rethrow;
    } on FormatException {
      _ensureNetwork(epoch);
      // Wrong-policy/malformed responses are unsafe to recover from locally.
      _fencedTerminalEvents.add(eventId);
      if (_selected == id) stop();
      try {
        _store.stopV2Capture(id);
      } catch (_) {
        // Keep in-memory fence active without masking the format error.
      }
      rethrow;
    }
  }

  Future<V2Status> checkStatus() =>
      _exclusive((epoch) => _status(_selectedId(), epoch));

  /// Sequential foreground dispatch for exactly one selected preparation.
  /// The server alone decides the current deadline. A closed status permits
  /// only previously attempted immutable payloads to be replayed.
  Future<void> sync({bool recoveryOnly = false}) => _exclusive((epoch) async {
    final id = _selectedId();
    final status = await _status(id, epoch);
    final claims = _store.unresolvedV2Claims(id);
    // Recover the exact attempted payloads first. A closed preparation may
    // permit those replays but must never admit a new queued upload.
    final ordered = [
      ...claims.where((claim) => claim.state == V2ClaimState.attempted),
      if (!recoveryOnly)
        ...claims.where((claim) => claim.state != V2ClaimState.attempted),
    ];
    var recoveredAttempt = false;
    for (final claim in ordered) {
      _ensureNetwork(epoch);
      if (claim.state == V2ClaimState.blocked) {
        if (recoveredAttempt) return;
        throw V2RecoveryRestriction(V2RecoveryReason.uploadPaused);
      }
      if (claim.state == V2ClaimState.queued && !status.permitsNewUpload) {
        if (recoveredAttempt) return;
        throw V2RecoveryRestriction(V2RecoveryReason.uploadPaused);
      }
      final session = await _session(epoch);
      _store.markV2Attempted(claim);
      try {
        final raw = await _call(V2Rpc.submit, claim.parameters, session, epoch);
        _store.acknowledgeV2(claim, raw);
        if (claim.state == V2ClaimState.attempted) recoveredAttempt = true;
      } on PostgrestException catch (error) {
        _ensureNetwork(epoch);
        if (error.code == '23505' || error.code == '22023') {
          _store.blockV2(claim);
        } else if (error.code == '55000' ||
            (error.code == '42501' && claim.state == V2ClaimState.queued)) {
          _store.markV2NotAdmitted(claim);
        }
        if (error.code == '42501') _store.stopV2Capture(id);
        rethrow;
      }
    }
  });

  /// Explicit count declaration; zero is valid. A lost response retains the
  /// original intent and retries that count, even after terminal accounting.
  Future<void> complete(int confirmedCount) => _exclusive((epoch) async {
    final id = _selectedId();
    final status = await _status(id, epoch);
    final saved = _store.readV2Preparation(id);
    final counts = _store.v2Counts(id);
    if (counts.unresolved != 0 ||
        counts.submitted != confirmedCount ||
        status.count != confirmedCount ||
        (saved.intent != null && saved.intent != confirmedCount)) {
      throw V2RecoveryRestriction(V2RecoveryReason.countMismatch);
    }
    if (status.disposition == 'completed' &&
        (saved.intent == null || saved.completionReceipt != null)) {
      return; // No new completion or fabricated local receipt.
    }
    if (status.disposition != null && status.disposition != 'completed' ||
        (status.disposition == null && status.state != 'SYNCING')) {
      throw V2RecoveryRestriction(V2RecoveryReason.completionClosed);
    }
    _store.persistV2CompletionIntent(id, confirmedCount);
    final session = await _session(epoch);
    final raw = await _call(
      V2Rpc.complete,
      {'p_preparation_id': id, 'p_acknowledged_count': confirmedCount},
      session,
      epoch,
    );
    _store.recordV2Completion(id, raw);
  });
}
