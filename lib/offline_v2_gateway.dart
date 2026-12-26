import 'dart:async';
import 'dart:convert';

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

/// Account-scoped durable and in-memory capture-fence and terminal-uncertainty
/// state shared across all controllers and workspace views for a single Staff
/// account.
///
/// Explicitly distinguishes:
/// - [confirmedTerminalEvents]: events where Backend authoritatively reported
///   `SYNCING` or `FINALIZED`.
/// - [uncertainEvents] / [accountUncertain]: unresolved write-ahead or storage
///   uncertainty that fails offline capture closed until authoritative
///   reconciliation succeeds (never permanently locks an event on transient
///   network or storage errors).
/// - [fencedPreparations]: preparation-specific authorization or contradiction
///   fences (e.g. `42501`, `55000`, revoked assignment) scoped strictly to the
///   exact preparation ID so distinct valid replacement assignments for the
///   same event remain permitted.
class V2CaptureFenceState {
  V2CaptureFenceState(this.owner);

  static const int schemaVersion = 1;
  static const String keyPrefix = 'hnu_dash_v2_fence_uncertainty_v1_';

  static String storageKeyFor(String staffUserId) => '$keyPrefix$staffUserId';

  final String owner;
  final Set<String> confirmedTerminalEvents = <String>{};
  final Set<String> uncertainEvents = <String>{};
  final Set<String> fencedPreparations = <String>{};
  bool accountUncertain = false;

  /// True when durable marker storage could not be read or parsed on open.
  /// While true, offline capture fails closed and durable storage MUST NOT be
  /// overwritten or deleted until a subsequent read succeeds and merges any
  /// previously persisted terminal/fence state.
  bool unrecoveredDurableState = false;

  /// Events whose uncertainty or terminal state is confirmed persisted in
  /// durable storage. Distinguished from in-memory [uncertainEvents] so a
  /// failed marker write is never mistaken for confirmed durable persistence.
  final Set<String> durableUncertainEvents = <String>{};
  final Set<String> durableTerminalEvents = <String>{};

  /// Operation-scoped active reconciliation lease tokens per event ID
  /// (R7-B01). An event's uncertainty is never removed while another active
  /// lease still owns protection for it.
  final Map<String, Set<Object>> activeReconciliationLeases =
      <String, Set<Object>>{};

  /// Events with unresolved uncertainty loaded from durable storage or
  /// retained after a failed persistence write. Rollback of a later in-flight
  /// lease must never clear pre-existing unresolved uncertainty.
  final Set<String> preExistingUncertainEvents = <String>{};

  void registerLease(V2ReconciliationLease lease) {
    if (lease.isEmpty) return;
    final token = lease.token!;
    for (final id in lease.eventIds) {
      if (confirmedTerminalEvents.contains(id)) continue;
      if (uncertainEvents.contains(id) &&
          !activeReconciliationLeases.containsKey(id)) {
        preExistingUncertainEvents.add(id);
      }
      activeReconciliationLeases.putIfAbsent(id, () => <Object>{}).add(token);
      uncertainEvents.add(id);
    }
  }

  /// Releases [lease]'s ownership for [eventIds] (or all [lease.eventIds] when
  /// [eventIds] is omitted, e.g. on full transport rollback).
  ///
  /// When [authoritative] is true, [eventIds] scopes release strictly to the
  /// events that actually received authoritative reconciliation (R8-F01);
  /// omitted or failed events retain both their lease ownership and durable
  /// uncertainty.
  void releaseLease(
    V2ReconciliationLease lease, {
    Iterable<String>? eventIds,
    bool authoritative = false,
  }) {
    if (lease.isEmpty) return;
    final token = lease.token!;
    final targets = eventIds == null
        ? lease.eventIds
        : lease.eventIds.intersection(eventIds.toSet());
    for (final id in targets) {
      final owners = activeReconciliationLeases[id];
      owners?.remove(token);
      if (owners != null && owners.isEmpty) {
        activeReconciliationLeases.remove(id);
      }
      if (authoritative) {
        preExistingUncertainEvents.remove(id);
      }
      if (!confirmedTerminalEvents.contains(id) &&
          !preExistingUncertainEvents.contains(id) &&
          !activeReconciliationLeases.containsKey(id)) {
        uncertainEvents.remove(id);
      }
    }
  }

  /// Retires [lease]'s active operation ownership for any events it still
  /// owns, promoting those unresolved events to [preExistingUncertainEvents]
  /// so durable uncertainty remains until authoritative reconciliation while
  /// preventing abandoned leases from blocking future recovery (R8-F02).
  ///
  /// Idempotent: events already released by authoritative reconciliation or
  /// rollback are untouched.
  void cancelLease(V2ReconciliationLease lease) {
    if (lease.isEmpty) return;
    final token = lease.token!;
    for (final id in lease.eventIds) {
      final owners = activeReconciliationLeases[id];
      if (owners == null || !owners.remove(token)) continue;
      if (owners.isEmpty) {
        activeReconciliationLeases.remove(id);
      }
      if (!confirmedTerminalEvents.contains(id)) {
        preExistingUncertainEvents.add(id);
        uncertainEvents.add(id);
      }
    }
  }

  bool canClearNonTerminalUncertainty(String eventId) =>
      !confirmedTerminalEvents.contains(eventId) &&
      !activeReconciliationLeases.containsKey(eventId);

  bool get isEmpty =>
      !unrecoveredDurableState &&
      !accountUncertain &&
      confirmedTerminalEvents.isEmpty &&
      uncertainEvents.isEmpty &&
      fencedPreparations.isEmpty;

  bool get hasUnresolvedUncertainty =>
      unrecoveredDurableState || accountUncertain || uncertainEvents.isNotEmpty;

  bool isEventConfirmedTerminal(String eventId) =>
      confirmedTerminalEvents.contains(eventId);

  bool isEventUncertain(String eventId) =>
      unrecoveredDurableState ||
      accountUncertain ||
      uncertainEvents.contains(eventId);

  bool isPreparationFenced(String preparationId) =>
      fencedPreparations.contains(preparationId);

  bool isCaptureBlocked({
    required String eventId,
    required String preparationId,
  }) =>
      unrecoveredDurableState ||
      accountUncertain ||
      confirmedTerminalEvents.contains(eventId) ||
      uncertainEvents.contains(eventId) ||
      fencedPreparations.contains(preparationId);

  /// Records the current sets as confirmed persisted after a successful
  /// durable write or delete.
  void markDurablySynced() {
    durableUncertainEvents
      ..clear()
      ..addAll(uncertainEvents);
    durableTerminalEvents
      ..clear()
      ..addAll(confirmedTerminalEvents);
  }

  /// Merges a freshly recovered durable state into this in-memory state
  /// without losing any newer in-memory terminal or preparation restrictions.
  void mergeRecovered(V2CaptureFenceState recovered) {
    confirmedTerminalEvents.addAll(recovered.confirmedTerminalEvents);
    uncertainEvents.addAll(recovered.uncertainEvents);
    preExistingUncertainEvents.addAll(recovered.uncertainEvents);
    fencedPreparations.addAll(recovered.fencedPreparations);
    accountUncertain = accountUncertain || recovered.accountUncertain;
    durableUncertainEvents
      ..clear()
      ..addAll(recovered.uncertainEvents);
    durableTerminalEvents
      ..clear()
      ..addAll(recovered.confirmedTerminalEvents);
    unrecoveredDurableState = recovered.unrecoveredDurableState;
  }

  String toJson() => jsonEncode({
    'v': schemaVersion,
    'owner': owner,
    'terminal_events': confirmedTerminalEvents.toList()..sort(),
    'uncertain_events': uncertainEvents.toList()..sort(),
    'fenced_preps': fencedPreparations.toList()..sort(),
    'account_uncertain': accountUncertain,
  });

  static V2CaptureFenceState fromJson(String owner, String raw) {
    final state = V2CaptureFenceState(owner);
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic> ||
          decoded['v'] != schemaVersion ||
          decoded['owner'] != owner) {
        state.accountUncertain = true;
        state.unrecoveredDurableState = true;
        return state;
      }
      final terminal = decoded['terminal_events'];
      final uncertain = decoded['uncertain_events'];
      final preps = decoded['fenced_preps'];
      final acctUncertain = decoded['account_uncertain'];
      if (terminal is! List ||
          uncertain is! List ||
          preps is! List ||
          acctUncertain is! bool) {
        state.accountUncertain = true;
        state.unrecoveredDurableState = true;
        return state;
      }
      for (final id in terminal) {
        if (id is! String || id.isEmpty) {
          state.accountUncertain = true;
          state.unrecoveredDurableState = true;
          return state;
        }
        state.confirmedTerminalEvents.add(id);
      }
      for (final id in uncertain) {
        if (id is! String || id.isEmpty) {
          state.accountUncertain = true;
          state.unrecoveredDurableState = true;
          return state;
        }
        state.uncertainEvents.add(id);
      }
      for (final id in preps) {
        if (id is! String || id.isEmpty) {
          state.accountUncertain = true;
          state.unrecoveredDurableState = true;
          return state;
        }
        state.fencedPreparations.add(id);
      }
      state.accountUncertain = acctUncertain;
      state.preExistingUncertainEvents.addAll(state.uncertainEvents);
      state.markDurablySynced();
      return state;
    } catch (_) {
      state.accountUncertain = true;
      state.unrecoveredDurableState = true;
      return state;
    }
  }
}

/// Operation-scoped ownership handle returned by
/// [V2FencePersistence.beginReconciliation].
///
/// Each acquisition carries a unique [token] so rolling back one operation
/// releases only its own claim and never removes durable uncertainty still
/// required by another unresolved operation (R7-B01).
class V2ReconciliationLease {
  V2ReconciliationLease({required this.token, required Set<String> eventIds})
    : eventIds = Set<String>.unmodifiable(eventIds);

  static const V2ReconciliationLease empty = V2ReconciliationLease._empty();

  const V2ReconciliationLease._empty()
    : token = null,
      eventIds = const <String>{};

  final Object? token;
  final Set<String> eventIds;

  bool get isEmpty => token == null || eventIds.isEmpty;
  bool get isNotEmpty => !isEmpty;
}

/// Callback interface owned by the account-bound gateway for persisting
/// [V2CaptureFenceState] durably across restarts and coordinating write-ahead
/// uncertainty markers.
abstract interface class V2FencePersistence {
  Future<V2ReconciliationLease> beginReconciliation(Iterable<String> eventIds);
  Future<void> rollbackReconciliation(V2ReconciliationLease lease);
  Future<void> cancelReconciliation(V2ReconciliationLease lease);
  Future<bool> persist();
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
    V2CaptureFenceState? fenceState,
    V2FencePersistence? fencePersistence,
  }) {
    final shared = fenceState ?? V2CaptureFenceState(store.staffUserId);
    shared.confirmedTerminalEvents.addAll(initialTerminalEvents);
    return OfflineV2Controller._(
      store,
      currentStaffId,
      accountEpoch,
      liveSession,
      foreground,
      rpc,
      rosterRpc,
      clock,
      shared,
      fencePersistence,
    );
  }

  OfflineV2Controller._(
    this._store,
    this._currentStaffId,
    this._accountEpoch,
    this._liveSession,
    this._foreground,
    this._rpc,
    this._rosterRpc,
    this._clock,
    this._fenceState,
    this._fencePersistence,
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
  final V2CaptureFenceState _fenceState;
  final V2FencePersistence? _fencePersistence;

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
  final Set<V2ReconciliationLease> _ownedLeases = <V2ReconciliationLease>{};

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

  /// True only when persisted preparation state, shared event-level
  /// terminal/uncertainty state, and preparation-specific fencing all permit
  /// capture.
  bool isCapturePermitted(V2SavedPreparation saved) =>
      saved.canCapture &&
      !_fenceState.isCaptureBlocked(
        eventId: saved.scope.eventId,
        preparationId: saved.preparation.id,
      );

  bool isEventConfirmedTerminal(String eventId) =>
      _fenceState.isEventConfirmedTerminal(eventId);

  bool isEventUncertain(String eventId) =>
      _fenceState.isEventUncertain(eventId);

  bool isPreparationFenced(String preparationId) =>
      _fenceState.isPreparationFenced(preparationId);

  /// Establishes a durable write-ahead uncertainty marker before running a
  /// discovery network call for [eventIds]. Fails closed if marker persistence
  /// throws.
  Future<V2ReconciliationLease> beginDiscoveryReconciliation(
    Iterable<String> eventIds,
  ) async {
    _ensureOwner();
    final persistence = _fencePersistence;
    if (persistence == null) return V2ReconciliationLease.empty;
    final lease = await persistence.beginReconciliation(eventIds);
    if (lease.isNotEmpty) {
      if (accountAvailable) {
        _ownedLeases.add(lease);
      } else {
        _fenceState.cancelLease(lease);
      }
    }
    return lease;
  }

  /// Releases only this operation's reconciliation ownership after a clean
  /// transport failure that delivered no server response. Never clears
  /// pre-existing uncertainty, confirmed terminal state, or uncertainty still
  /// owned by another unresolved operation (R7-B01).
  Future<void> rollbackDiscoveryReconciliation(
    V2ReconciliationLease lease,
  ) async {
    _ownedLeases.remove(lease);
    if (!accountAvailable || lease.isEmpty) return;
    await _fencePersistence?.rollbackReconciliation(lease);
  }

  /// Retires this operation's remaining lease ownership on cancellation,
  /// navigation invalidation, or partial completion without erasing durable
  /// event-level uncertainty (R8-F02).
  Future<void> cancelDiscoveryReconciliation(
    V2ReconciliationLease lease,
  ) async {
    _ownedLeases.remove(lease);
    if (lease.isEmpty) return;
    final persistence = _fencePersistence;
    if (persistence != null && accountAvailable) {
      await persistence.cancelReconciliation(lease);
    } else {
      _fenceState.cancelLease(lease);
    }
  }

  /// Persists the current shared fence/uncertainty state durably.
  Future<bool> persistFenceState() async {
    if (!accountAvailable) return false;
    final persistence = _fencePersistence;
    if (persistence == null) return true;
    return persistence.persist();
  }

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
  /// immediate fail-closed shared fence BEFORE attempting SQLCipher
  /// persistence, so capture/resume remain blocked across controllers even if
  /// the DB write fails. Any persistence failure is rethrown so callers never
  /// mistake it for a durable SQLCipher fence. Absence from a changing list is
  /// not a status receipt.
  void observeAssignment(V2AssignedEvent event) {
    _ensureIdle();
    if (event.terminal) {
      _fenceState.confirmedTerminalEvents.add(event.eventId);
      _fenceState.uncertainEvents.add(event.eventId);
    }
    Object? firstFailure;
    var allTerminalPersisted = true;
    var allNonTerminalHealthy = true;
    for (final saved in savedPreparations) {
      final scope = saved.scope;
      if (scope.eventId != event.eventId) continue;
      final id = saved.preparation.id;
      if (event.terminal) {
        if (_selected == id) stop();
        try {
          _store.stopV2Capture(id);
          _fenceState.fencedPreparations.remove(id);
        } catch (error) {
          allTerminalPersisted = false;
          firstFailure ??= error;
        }
        continue;
      }
      if (scope.assignmentId != event.assignmentId) continue;
      if (scope.organizationId != event.organizationId ||
          !event.preparationExists) {
        _fenceState.fencedPreparations.add(id);
        if (_selected == id) stop();
        try {
          _store.stopV2Capture(id);
          _fenceState.fencedPreparations.remove(id);
        } catch (error) {
          allNonTerminalHealthy = false;
          firstFailure ??= error;
        }
      } else {
        try {
          if (!_store.recordV2DiscoveryState(id, event.state)) {
            _fenceState.fencedPreparations.add(id);
            if (_selected == id) stop();
          }
        } catch (error) {
          // R9-B01 / R10-F01 / R11-B01: Failed discovery persistence retains
          // durable recoverable uncertainty so rollback cannot reopen capture.
          // Only add a permanent preparation fence when authoritative
          // lifecycle evidence establishes a genuine regression/contradiction
          // (event already progressed beyond DRAFT), never for a temporary
          // SQLCipher failure on legitimate DRAFT or OPEN discovery.
          allNonTerminalHealthy = false;
          final isLifecycleContradiction =
              event.state == 'DRAFT' &&
              (saved.hasProgressedBeyondDraft ||
                  _fenceState.confirmedTerminalEvents.contains(event.eventId));
          if (isLifecycleContradiction) {
            _fenceState.fencedPreparations.add(id);
          }
          _fenceState.preExistingUncertainEvents.add(event.eventId);
          _fenceState.uncertainEvents.add(event.eventId);
          if (_selected == id) stop();
          firstFailure ??= error;
        }
      }
    }
    if (!event.terminal && !allNonTerminalHealthy) {
      _fenceState.preExistingUncertainEvents.add(event.eventId);
      _fenceState.uncertainEvents.add(event.eventId);
    }
    if (event.terminal && allTerminalPersisted) {
      _fenceState.activeReconciliationLeases.remove(event.eventId);
      _fenceState.preExistingUncertainEvents.remove(event.eventId);
      _fenceState.uncertainEvents.remove(event.eventId);
      if (!savedPreparations.any(
        (s) => s.scope.eventId == event.eventId && s.canCapture,
      )) {
        _fenceState.confirmedTerminalEvents.remove(event.eventId);
      }
    } else if (!event.terminal &&
        allNonTerminalHealthy &&
        _fenceState.canClearNonTerminalUncertainty(event.eventId)) {
      _fenceState.preExistingUncertainEvents.remove(event.eventId);
      _fenceState.uncertainEvents.remove(event.eventId);
    }
    final persistence = _fencePersistence;
    if (persistence != null) {
      unawaited(persistence.persist());
    }
    if (firstFailure != null) {
      Error.throwWithStackTrace(firstFailure, StackTrace.current);
    }
  }

  /// Async variant of [observeAssignment] that awaits durable persistence of
  /// shared fence/uncertainty state before returning.
  ///
  /// When [lease] is provided, releases ONLY [event.eventId] on successful
  /// authoritative reconciliation (R8-F01); any other events in [lease] retain
  /// their ownership and durable uncertainty.
  Future<void> observeAssignmentAsync(
    V2AssignedEvent event, {
    V2ReconciliationLease lease = V2ReconciliationLease.empty,
  }) async {
    Object? sqlFailure;
    try {
      observeAssignment(event);
    } catch (error) {
      sqlFailure = error;
    }
    if (lease.isNotEmpty && sqlFailure == null) {
      _fenceState.releaseLease(
        lease,
        eventIds: [event.eventId],
        authoritative: true,
      );
    }
    if (accountAvailable && _fencePersistence != null) {
      final clearedOk = await _fencePersistence.persist();
      if (!clearedOk && !event.terminal) {
        _fenceState.preExistingUncertainEvents.add(event.eventId);
        _fenceState.uncertainEvents.add(event.eventId);
        _fenceState.accountUncertain = true;
      } else if (clearedOk &&
          !event.terminal &&
          sqlFailure == null &&
          !_fenceState.unrecoveredDurableState &&
          _fenceState.uncertainEvents.isEmpty &&
          _fenceState.confirmedTerminalEvents.isEmpty &&
          _fenceState.fencedPreparations.isEmpty &&
          _fenceState.accountUncertain) {
        _fenceState.accountUncertain = false;
        await _fencePersistence.persist();
      }
    }
    if (sqlFailure != null) {
      Error.throwWithStackTrace(sqlFailure, StackTrace.current);
    }
  }

  void fenceAssignment(V2AssignedEvent event) {
    _ensureIdle();
    Object? firstFailure;
    for (final saved in savedPreparations) {
      final scope = saved.scope;
      if (scope.eventId == event.eventId &&
          scope.assignmentId == event.assignmentId) {
        final id = saved.preparation.id;
        _fenceState.fencedPreparations.add(id);
        if (_selected == id) stop();
        try {
          _store.stopV2Capture(id);
          _fenceState.fencedPreparations.remove(id);
        } catch (error) {
          firstFailure ??= error;
        }
      }
    }
    final persistence = _fencePersistence;
    if (persistence != null) {
      unawaited(persistence.persist());
    }
    if (firstFailure != null) {
      Error.throwWithStackTrace(firstFailure, StackTrace.current);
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
    for (final lease in _ownedLeases.toList()) {
      _fenceState.cancelLease(lease);
    }
    _ownedLeases.clear();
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

  Future<V2Status> _status(
    String id,
    int epoch, {
    bool allowRecoveryOnMarkerFailure = false,
  }) async {
    final savedBefore = _store.readV2Preparation(id);
    final eventId = savedBefore.scope.eventId;
    var lease = V2ReconciliationLease.empty;
    final persistence = _fencePersistence;
    // R6-F03: Determine marker requirement across ALL saved preparations for
    // this event, not only the currently selected preparation.
    final eventHasCapturablePrep = _store.savedV2Preparations().any(
      (s) => s.scope.eventId == eventId && s.canCapture,
    );
    if (persistence != null &&
        (eventHasCapturablePrep || _fenceState.unrecoveredDurableState)) {
      try {
        lease = await persistence.beginReconciliation([eventId]);
        if (lease.isNotEmpty) _ownedLeases.add(lease);
      } catch (_) {
        _fenceState.accountUncertain = true;
        if (!allowRecoveryOnMarkerFailure) rethrow;
      }
    }
    var leaseHandled = false;
    try {
      _ensureNetwork(epoch);
      final session = await _session(epoch);
      final raw = await _call(
        V2Rpc.status,
        {'p_preparation_id': id},
        session,
        epoch,
      );
      final status = V2Status.parse(raw, id);
      final isTerminalEvent =
          status.state == 'SYNCING' || status.state == 'FINALIZED';
      if (isTerminalEvent) {
        _fenceState.confirmedTerminalEvents.add(eventId);
        _fenceState.preExistingUncertainEvents.add(eventId);
        _fenceState.uncertainEvents.add(eventId);
        if (_selected == id) stop();
      } else if (!status.permitsCapture) {
        _fenceState.fencedPreparations.add(id);
        if (_selected == id) stop();
      }
      var statusPersisted = true;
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
        statusPersisted = false;
        // Durable capture_closed write failed for a non-capturable status;
        // keep the shared durable fence active so upload recovery can still
        // proceed without requiring the fence write to succeed.
      }
      if (isTerminalEvent) {
        var allEventPrepsFenced = statusPersisted;
        for (final other in _store.savedV2Preparations()) {
          if (other.scope.eventId != eventId || other.preparation.id == id) {
            continue;
          }
          if (other.canCapture) {
            try {
              _store.stopV2Capture(other.preparation.id);
              _fenceState.fencedPreparations.remove(other.preparation.id);
            } catch (_) {
              allEventPrepsFenced = false;
            }
          }
        }
        if (allEventPrepsFenced) {
          _fenceState.activeReconciliationLeases.remove(eventId);
          _fenceState.preExistingUncertainEvents.remove(eventId);
          _fenceState.uncertainEvents.remove(eventId);
          _fenceState.fencedPreparations.remove(id);
          if (!_store.savedV2Preparations().any(
            (s) => s.scope.eventId == eventId && s.canCapture,
          )) {
            _fenceState.confirmedTerminalEvents.remove(eventId);
          }
        } else if (lease.isNotEmpty) {
          _fenceState.cancelLease(lease);
        }
        leaseHandled = true;
        _ownedLeases.remove(lease);
        if (persistence != null && accountAvailable) {
          final persisted = await persistence.persist();
          if (!persisted) {
            _fenceState.accountUncertain = true;
          } else if (allEventPrepsFenced &&
              !_fenceState.unrecoveredDurableState &&
              _fenceState.uncertainEvents.isEmpty &&
              _fenceState.confirmedTerminalEvents.isEmpty &&
              _fenceState.fencedPreparations.isEmpty &&
              _fenceState.accountUncertain) {
            _fenceState.accountUncertain = false;
            await persistence.persist();
          }
        }
      } else if (!status.permitsCapture) {
        if (statusPersisted) {
          _fenceState.fencedPreparations.remove(id);
          if (lease.isNotEmpty) {
            _fenceState.releaseLease(
              lease,
              eventIds: [eventId],
              authoritative: true,
            );
          } else if (_fenceState.canClearNonTerminalUncertainty(eventId)) {
            _fenceState.preExistingUncertainEvents.remove(eventId);
            _fenceState.uncertainEvents.remove(eventId);
          }
        } else if (lease.isNotEmpty) {
          _fenceState.cancelLease(lease);
        }
        leaseHandled = true;
        _ownedLeases.remove(lease);
        if (persistence != null && accountAvailable) {
          final persisted = await persistence.persist();
          if (!persisted) _fenceState.accountUncertain = true;
        }
      } else {
        // Authoritative non-terminal OPEN/DRAFT status reconciled cleanly.
        if (lease.isNotEmpty) {
          _fenceState.releaseLease(
            lease,
            eventIds: [eventId],
            authoritative: true,
          );
        } else if (_fenceState.canClearNonTerminalUncertainty(eventId)) {
          _fenceState.preExistingUncertainEvents.remove(eventId);
          _fenceState.uncertainEvents.remove(eventId);
        }
        leaseHandled = true;
        _ownedLeases.remove(lease);
        if (persistence != null && accountAvailable) {
          // R6-F05: Never clear accountUncertain while durable state remains
          // unrecovered; persist() will first attempt recovery and merge any
          // persisted terminal knowledge before deciding whether to clear.
          if (!_fenceState.unrecoveredDurableState &&
              _fenceState.uncertainEvents.isEmpty &&
              _fenceState.confirmedTerminalEvents.isEmpty &&
              _fenceState.fencedPreparations.isEmpty) {
            _fenceState.accountUncertain = false;
          }
          final persisted = await persistence.persist();
          if (!persisted) {
            _fenceState.preExistingUncertainEvents.add(eventId);
            _fenceState.uncertainEvents.add(eventId);
            _fenceState.accountUncertain = true;
          } else if (!_fenceState.unrecoveredDurableState &&
              _fenceState.accountUncertain &&
              _fenceState.uncertainEvents.isEmpty &&
              _fenceState.confirmedTerminalEvents.isEmpty &&
              _fenceState.fencedPreparations.isEmpty) {
            _fenceState.accountUncertain = false;
            final cleared = await persistence.persist();
            if (!cleared) _fenceState.accountUncertain = true;
          }
        }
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
        // R5-03: Scope authorization/state denial strictly to the affected
        // preparation ID; never convert to an event-wide terminal fence.
        _fenceState.fencedPreparations.add(id);
        if (lease.isNotEmpty) {
          _fenceState.releaseLease(lease, eventIds: [eventId]);
          leaseHandled = true;
          _ownedLeases.remove(lease);
        }
        if (_selected == id) stop();
        try {
          _store.stopV2Capture(id);
          _fenceState.fencedPreparations.remove(id);
        } catch (_) {
          // Keep shared preparation-specific fence active without masking error.
        }
        if (persistence != null && accountAvailable) {
          final persisted = await persistence.persist();
          if (!persisted) _fenceState.accountUncertain = true;
        }
      } else if (persistence != null && accountAvailable && lease.isNotEmpty) {
        leaseHandled = true;
        _ownedLeases.remove(lease);
        await persistence.rollbackReconciliation(lease);
      }
      rethrow;
    } on V2StatusContradiction {
      _ensureNetwork(epoch);
      // The rejected status transaction has rolled back. Fence strictly the
      // affected preparation without replacing retained server evidence.
      _fenceState.fencedPreparations.add(id);
      if (lease.isNotEmpty) {
        _fenceState.releaseLease(lease, eventIds: [eventId]);
        leaseHandled = true;
        _ownedLeases.remove(lease);
      }
      if (_selected == id) stop();
      try {
        _store.stopV2Capture(id);
        _fenceState.fencedPreparations.remove(id);
      } catch (_) {
        // Keep shared preparation fence active without masking contradiction.
      }
      if (persistence != null && accountAvailable) {
        final persisted = await persistence.persist();
        if (!persisted) _fenceState.accountUncertain = true;
      }
      rethrow;
    } on FormatException {
      _ensureNetwork(epoch);
      // Wrong-policy/malformed responses are unsafe to recover from locally.
      _fenceState.fencedPreparations.add(id);
      if (lease.isNotEmpty) {
        _fenceState.releaseLease(lease, eventIds: [eventId]);
        leaseHandled = true;
        _ownedLeases.remove(lease);
      }
      if (_selected == id) stop();
      try {
        _store.stopV2Capture(id);
        _fenceState.fencedPreparations.remove(id);
      } catch (_) {
        // Keep shared preparation fence active without masking format error.
      }
      if (persistence != null && accountAvailable) {
        final persisted = await persistence.persist();
        if (!persisted) _fenceState.accountUncertain = true;
      }
      rethrow;
    } catch (error) {
      // R9-B02: Suspension, backgrounding, account invalidation, or other
      // lifecycle interruptions are NOT evidence that an event is safe to
      // capture. Retire only this operation's token via cancelReconciliation
      // so durable uncertainty remains protected.
      if (persistence != null && lease.isNotEmpty) {
        leaseHandled = true;
        _ownedLeases.remove(lease);
        final interrupted =
            error is StateError ||
            !accountAvailable ||
            !_foreground() ||
            epoch != _networkEpoch;
        if (interrupted) {
          if (accountAvailable) {
            await persistence.cancelReconciliation(lease);
          } else {
            _fenceState.cancelLease(lease);
          }
        } else {
          await persistence.rollbackReconciliation(lease);
        }
      }
      rethrow;
    } finally {
      if (!leaseHandled && lease.isNotEmpty) {
        _ownedLeases.remove(lease);
        _fenceState.cancelLease(lease);
      }
    }
  }

  Future<V2Status> checkStatus() =>
      _exclusive((epoch) => _status(_selectedId(), epoch));

  /// Sequential foreground dispatch for exactly one selected preparation.
  /// The server alone decides the current deadline. A closed status permits
  /// only previously attempted immutable payloads to be replayed.
  Future<void> sync({bool recoveryOnly = false}) => _exclusive((epoch) async {
    final id = _selectedId();
    final status = await _status(id, epoch, allowRecoveryOnMarkerFailure: true);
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
        if (error.code == '42501') {
          _fenceState.fencedPreparations.add(id);
          if (_selected == id) stop();
          try {
            _store.stopV2Capture(id);
            _fenceState.fencedPreparations.remove(id);
          } catch (_) {
            // Keep shared preparation fence active without masking 42501.
          }
          if (_fencePersistence != null && accountAvailable) {
            final persisted = await _fencePersistence.persist();
            if (!persisted) _fenceState.accountUncertain = true;
          }
        }
        rethrow;
      }
    }
  });

  /// Explicit count declaration; zero is valid. A lost response retains the
  /// original intent and retries that count, even after terminal accounting.
  Future<void> complete(int confirmedCount) => _exclusive((epoch) async {
    final id = _selectedId();
    final status = await _status(id, epoch, allowRecoveryOnMarkerFailure: true);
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
