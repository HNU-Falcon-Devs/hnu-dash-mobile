import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'development_scan_policy.dart';
import 'entry_v2.dart';
import 'offline_capture.dart';
import 'offline_completion.dart';
import 'offline_roster_metadata.dart';
import 'offline_v2.dart';
import 'offline_v2_gateway.dart';
import 'secure_attendance_store.dart';
import 'secure_value_store.dart';

/// Account-scoped read-only snapshot of a saved Policy-2 preparation.
class V2PreparationSummary {
  const V2PreparationSummary({required this.saved, required this.counts});

  final V2SavedPreparation saved;
  final V2Counts counts;
}

class ScanAttemptResult {
  const ScanAttemptResult({
    required this.record,
    required this.message,
    required this.retryAllowed,
  });

  final ScanRecord? record;
  final String message;
  final bool retryAllowed;
}

abstract interface class StaffScanGateway {
  Future<void> openForAccount(String staffUserId);
  Future<void> close();
  Future<List<ScanRecord>> readRecent();
  Future<bool> hasUnresolvedRecords();
  Future<ScanAttemptResult> capture({
    required String eventId,
    required String checkpointId,
    required String studentId,
  });
  Future<ScanAttemptResult> retry(String scanId);
}

/// Separate opt-in path; the existing online interface remains unchanged.
abstract interface class OfflineScanGateway {
  OfflinePreparation? get activePreparation;
  void invalidateOffline();
  void suspendOffline();
  Future<bool> resumeOffline(
    String preparationId,
    bool Function() shouldContinue,
  );
  List<OfflinePreparationSummary> preparations({int offset = 0});
  Future<OfflinePreparationStatus> preparationStatus(
    String preparationId,
    bool Function() shouldContinue,
  );
  Future<String> completePreparation(
    String preparationId,
    int count,
    bool Function() shouldContinue,
  );
  bool canCaptureOffline(String preparationId, String checkpointId);
  Future<String> prepareOffline({
    required String eventId,
    required String assignmentId,
    required String title,
    required DateTime starts,
    required DateTime ends,
    required DateTime cutoff,
    required List<OfflineCheckpoint> checkpoints,
  });
  OfflineClaim captureOffline({
    required String preparationId,
    required String checkpointId,
    required String studentId,
  });
  OfflineQueueCounts offlineCounts();
  List<OfflineSyncGroup> offlineSyncGroups();
  List<OfflineClaim> recentOffline({int offset = 0});
  Future<String> syncOffline(
    void Function(OfflineQueueCounts) onProgress, {
    required String preparationId,
    required bool Function() shouldContinue,
  });
}

/// Optional display-only roster metadata boundary implemented by the
/// SQLCipher-backed scan gateway (DASH-MOBILE-UX2-ROSTER-INTEGRATION-001).
abstract interface class OfflineRosterMetadataGateway {
  Future<OfflineRosterStudent?> lookupOfflineRosterStudent(
    String preparationId,
    String studentId,
  );
  Future<RosterDownloadOutcome> revalidateOfflineRosterMetadata(
    String preparationId,
    bool Function() shouldContinue,
  );
  void clearRosterMetadataForAccountChange();
}

/// Optional account-scoped display-name cache backed by SQLCipher so cold
/// offline launches retain human-readable organization names.
abstract interface class OrganizationNameCacheGateway {
  Map<String, String> readOrganizationNames();
  void saveOrganizationNames(Map<String, String> names);
}

typedef CurrentStaffId = String? Function();

/// Immutable identity and bearer token captured for one RPC submission.
class StaffScanSession {
  const StaffScanSession({
    required this.staffUserId,
    required this.accessToken,
  });

  final String staffUserId;
  final String accessToken;
}

typedef CurrentStaffSession = Future<StaffScanSession?> Function();
typedef AttendanceScanRpc = Future<dynamic> Function(
  Map<String, dynamic> parameters,
  String accessToken,
);

/// A per-request Authorization header is preserved by Supabase Dart 2.16.5's
/// AuthHttpClient (putIfAbsent), even if its shared auth session changes while
/// the request is preparing to send. No global client header is modified.
Future<dynamic> submitPinnedAttendanceRpc(
  SupabaseClient client,
  Map<String, dynamic> parameters,
  String accessToken,
) => client
    .rpc('ingest_attendance_scan', params: parameters)
    .setHeader('Authorization', 'Bearer $accessToken');
Future<dynamic> preparePinnedOfflineRpc(
  SupabaseClient client,
  Map<String, dynamic> parameters,
  String accessToken,
) => client
    .rpc('prepare_offline_capture', params: parameters)
    .setHeader('Authorization', 'Bearer $accessToken');

Future<dynamic> submitPinnedOfflineRpc(
  SupabaseClient client,
  Map<String, dynamic> parameters,
  String accessToken,
) => client
    .rpc('submit_offline_capture', params: parameters)
    .setHeader('Authorization', 'Bearer $accessToken');

Future<dynamic> statusPinnedOfflineRpc(
  SupabaseClient client,
  Map<String, dynamic> parameters,
  String accessToken,
) => client
    .rpc('get_offline_preparation_status', params: parameters)
    .setHeader('Authorization', 'Bearer $accessToken');

Future<dynamic> completePinnedOfflineRpc(
  SupabaseClient client,
  Map<String, dynamic> parameters,
  String accessToken,
) => client
    .rpc('complete_offline_preparation', params: parameters)
    .setHeader('Authorization', 'Bearer $accessToken');

typedef AttendanceStoreOpener = Future<SecureAttendanceStore> Function(
  String staffUserId,
);

class SupabaseStaffScanGateway
    implements
        StaffScanGateway,
        OfflineScanGateway,
        OfflineRosterMetadataGateway,
        OrganizationNameCacheGateway {
  SupabaseStaffScanGateway.forSupabase(
    SupabaseClient client, {
    required SecureValueStore secureValues,
  }) : this._(
         currentStaffId: () => client.auth.currentUser?.id,
         currentSession: () async {
           final session = await client.auth.getSession();
           if (session == null) return null;
           return StaffScanSession(
             staffUserId: session.user.id,
             accessToken: session.accessToken,
           );
         },
         ingest: (parameters, token) =>
             submitPinnedAttendanceRpc(client, parameters, token),
         prepare: (parameters, token) =>
             preparePinnedOfflineRpc(client, parameters, token),
         upload: (parameters, token) =>
             submitPinnedOfflineRpc(client, parameters, token),
         status: (parameters, token) =>
             statusPinnedOfflineRpc(client, parameters, token),
         complete: (parameters, token) =>
             completePinnedOfflineRpc(client, parameters, token),
         v2Rpc: (operation, parameters, token) =>
             pinnedV2Rpc(client, operation, parameters, token),
         rosterRpc: (name, parameters, token) =>
             pinnedRosterMetadataRpc(client, name, parameters, token),
         rosterClock: observeAndroidClock,
         secureValues: secureValues,
         openStore: (staffUserId) => SecureAttendanceStore.openOnDevice(
           staffUserId: staffUserId,
           keyStore: secureValues,
         ),
       );

  @visibleForTesting
  SupabaseStaffScanGateway.test({
    required CurrentStaffId currentStaffId,
    required CurrentStaffSession currentSession,
    required AttendanceScanRpc ingest,
    required AttendanceStoreOpener openStore,
    AttendanceScanRpc? prepare,
    AttendanceScanRpc? upload,
    AttendanceScanRpc? status,
    AttendanceScanRpc? complete,
    V2RpcCall? v2Rpc,
    RosterMetadataRpc? rosterRpc,
    V2Clock rosterClock = observeAndroidClock,
    SecureValueStore? secureValues,
  }) : this._(
         currentStaffId: currentStaffId,
         currentSession: currentSession,
         ingest: ingest,
         prepare: prepare,
         upload: upload,
         status: status,
         complete: complete,
         v2Rpc: v2Rpc,
         rosterRpc: rosterRpc,
         rosterClock: rosterClock,
         secureValues: secureValues,
         openStore: openStore,
       );

  SupabaseStaffScanGateway._({
    required this._currentStaffId,
    required this._currentSession,
    required this._ingest,
    required this._prepare,
    required this._upload,
    required this._status,
    required this._complete,
    required this._openStore,
    required this._v2Rpc,
    required this._rosterRpc,
    required this._rosterClock,
    required this._secureValues,
  });

  final CurrentStaffId _currentStaffId;
  final CurrentStaffSession _currentSession;
  final AttendanceScanRpc _ingest;
  final AttendanceScanRpc? _prepare, _upload, _status, _complete;
  final AttendanceStoreOpener _openStore;
  final V2RpcCall? _v2Rpc;
  final RosterMetadataRpc? _rosterRpc;
  final V2Clock _rosterClock;
  final SecureValueStore? _secureValues;
  OfflineV2Controller? _v2Workspace;
  SecureAttendanceStore? _store;
  String? _staffUserId;
  int _bindingEpoch = 0;
  V2CaptureFenceState? _activeFenceState;
  final Map<String, Future<void>> _markerQueueByOwner =
      <String, Future<void>>{};

  /// Serializes all durable marker read/write/delete operations for [owner]
  /// across concurrent calls (R6-F04) and across A -> B -> A binding
  /// generations (R6-F06) so stale async writes can never reorder behind or
  /// overwrite newer durable knowledge.
  Future<T> _runSerializedMarkerOp<T>(
    String owner,
    Future<T> Function() action,
  ) {
    final previous = _markerQueueByOwner[owner];
    final completer = Completer<T>();
    Future<void> run() async {
      try {
        completer.complete(await action());
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      }
    }

    final Future<void> next = previous == null
        ? run()
        : previous.then<void>((_) => run());
    _markerQueueByOwner[owner] = next;
    unawaited(
      next.whenComplete(() {
        if (identical(_markerQueueByOwner[owner], next)) {
          _markerQueueByOwner.remove(owner);
        }
      }),
    );
    return completer.future;
  }

  bool _rosterRevalidating = false;
  Future<void> _opening = Future<void>.value();
  Object? _operation;
  int _offlineEpoch = 0;
  OfflineTimeGuard? _offlineGuard;
  bool _captureReady = false;
  int _captureEpoch = 0;
  final _requestClocks = <String, _PreparationClock>{};

  Future<T> _exclusive<T>(Future<T> Function() action) async {
    if (_operation != null) {
      throw StateError('Another attendance operation is in progress.');
    }
    final token = Object();
    _operation = token;
    try {
      return await action();
    } finally {
      if (identical(_operation, token)) _operation = null;
    }
  }

  @override
  Future<void> openForAccount(String staffUserId) async {
    if (_currentStaffId() != staffUserId) {
      throw StateError('The authenticated Staff account changed.');
    }
    if (_staffUserId == staffUserId && _store != null) return;

    final closing = close();
    final generation = _bindingEpoch;
    await closing;
    final opening = _opening.then((_) async {
      if (generation != _bindingEpoch) {
        throw StateError('The authenticated Staff account changed.');
      }
      final store = await _openStore(staffUserId);
      if (generation != _bindingEpoch || _currentStaffId() != staffUserId) {
        await store.close();
        throw StateError('The authenticated Staff account changed.');
      }
      V2CaptureFenceState fenceState;
      final secure = _secureValues;
      if (secure == null) {
        fenceState = V2CaptureFenceState(staffUserId);
      } else {
        // R6-F06: Serialize open-time marker read behind any prior in-flight
        // durable marker write for the same account across A -> B -> A.
        fenceState = await _runSerializedMarkerOp(staffUserId, () async {
          try {
            final raw = await secure.read(
              V2CaptureFenceState.storageKeyFor(staffUserId),
            );
            // R7-B02: Treat ONLY null as an absent marker. Empty strings and
            // all other non-null payloads must undergo strict validation.
            return raw == null
                ? V2CaptureFenceState(staffUserId)
                : V2CaptureFenceState.fromJson(staffUserId, raw);
          } catch (_) {
            // R6-F05: Marker storage read failed. Mark unrecoveredDurableState
            // so capture fails closed and durable storage is never overwritten
            // or erased until a subsequent read succeeds.
            return V2CaptureFenceState(staffUserId)
              ..accountUncertain = true
              ..unrecoveredDurableState = true;
          }
        });
      }
      if (generation != _bindingEpoch || _currentStaffId() != staffUserId) {
        await store.close();
        throw StateError('The authenticated Staff account changed.');
      }
      // Bounded SQLCipher reconciliation for previously confirmed terminal
      // events and preparation-specific fences. Never clears unresolved
      // uncertainty (uncertainEvents / accountUncertain /
      // unrecoveredDurableState) without authoritative server reconciliation.
      if (!fenceState.unrecoveredDurableState &&
          (fenceState.confirmedTerminalEvents.isNotEmpty ||
              fenceState.fencedPreparations.isNotEmpty)) {
        var changed = false;
        try {
          final savedList = store.savedV2Preparations();
          for (final saved in savedList) {
            final id = saved.preparation.id;
            final shouldClose =
                saved.canCapture &&
                (fenceState.confirmedTerminalEvents.contains(
                      saved.scope.eventId,
                    ) ||
                    fenceState.fencedPreparations.contains(id));
            if (!shouldClose) continue;
            try {
              store.stopV2Capture(id);
              if (fenceState.fencedPreparations.remove(id)) changed = true;
            } catch (_) {
              // Keep durable marker active; do not block store opening.
            }
          }
          final afterList = store.savedV2Preparations();
          for (final eventId in fenceState.confirmedTerminalEvents.toList()) {
            final stillOpen = afterList.any(
              (s) => s.scope.eventId == eventId && s.canCapture,
            );
            if (!stillOpen) {
              fenceState.confirmedTerminalEvents.remove(eventId);
              fenceState.uncertainEvents.remove(eventId);
              changed = true;
            }
          }
        } catch (_) {
          // Keep durable marker active; do not block store opening.
        }
        if (changed && secure != null) {
          await _runSerializedMarkerOp(staffUserId, () async {
            if (generation != _bindingEpoch ||
                _currentStaffId() != staffUserId) {
              return;
            }
            try {
              final key = V2CaptureFenceState.storageKeyFor(staffUserId);
              if (fenceState.isEmpty) {
                await secure.delete(key);
              } else {
                await secure.write(key, fenceState.toJson());
              }
              fenceState.markDurablySynced();
            } catch (_) {
              fenceState.accountUncertain = true;
            }
          });
        }
      }
      if (generation != _bindingEpoch || _currentStaffId() != staffUserId) {
        await store.close();
        throw StateError('The authenticated Staff account changed.');
      }
      _store = store;
      _staffUserId = staffUserId;
      _activeFenceState = fenceState;
    });
    _opening = opening.then<void>((_) {}, onError: (Object _) {});
    await opening;
  }

  bool _isBoundOwner(String owner, int epoch) =>
      _bindingEpoch == epoch &&
      _staffUserId == owner &&
      _currentStaffId() == owner &&
      _activeFenceState != null &&
      _activeFenceState!.owner == owner;

  /// Read-only account-scoped snapshot of saved Policy-2 preparations so
  /// Events and Sync can display local readiness without holding the exclusive
  /// workspace mutation lease.
  List<V2PreparationSummary> readV2Preparations() {
    _ensureCurrentAccount();
    final store = _store!;
    return [
      for (final saved in store.savedV2Preparations())
        V2PreparationSummary(
          saved: saved,
          counts: store.v2Counts(saved.preparation.id),
        ),
    ];
  }

  /// Account-scoped confirmed terminal events known for the currently bound
  /// owner (distinguished from unresolved uncertainty).
  Set<String> fencedV2EventsForCurrentAccount() {
    final staff = _staffUserId;
    final state = _activeFenceState;
    if (staff == null ||
        state == null ||
        state.owner != staff ||
        _currentStaffId() != staff) {
      return const {};
    }
    return Set<String>.unmodifiable(state.confirmedTerminalEvents);
  }

  /// Account-scoped events with unresolved durable uncertainty (distinguished
  /// from confirmed terminal status).
  Set<String> uncertainV2EventsForCurrentAccount() {
    final staff = _staffUserId;
    final state = _activeFenceState;
    if (staff == null ||
        state == null ||
        state.owner != staff ||
        _currentStaffId() != staff) {
      return const {};
    }
    return Set<String>.unmodifiable(state.uncertainEvents);
  }

  /// True when marker storage itself failed for the current account, requiring
  /// fail-closed offline capture until authoritative reconciliation succeeds.
  bool get isCurrentAccountCaptureUncertain {
    final staff = _staffUserId;
    final state = _activeFenceState;
    if (staff == null ||
        state == null ||
        state.owner != staff ||
        _currentStaffId() != staff) {
      return false;
    }
    return state.accountUncertain;
  }

  /// True only when both persisted SQLCipher state AND shared account-scoped
  /// terminal/uncertainty/preparation fences permit capture.
  bool isV2PreparationCapturePermitted(V2SavedPreparation saved) {
    final staff = _staffUserId;
    final state = _activeFenceState;
    if (staff == null ||
        state == null ||
        state.owner != staff ||
        _currentStaffId() != staff) {
      return false;
    }
    return saved.canCapture &&
        !state.isCaptureBlocked(
          eventId: saved.scope.eventId,
          preparationId: saved.preparation.id,
        );
  }

  /// Establishes a durable write-ahead uncertainty marker in secure storage
  /// BEFORE a network discovery operation can leave the client dependent on
  /// its result. Returns an operation-scoped [V2ReconciliationLease] whose
  /// rollback releases only its own claim (R7-B01). Fails closed for offline
  /// capture if marker persistence throws.
  Future<V2ReconciliationLease> beginV2Reconciliation(
    Iterable<String> eventIds,
  ) async {
    _ensureCurrentAccount();
    final staff = _staffUserId!;
    final epoch = _bindingEpoch;
    return _GatewayFencePersistence(
      this,
      staff,
      epoch,
    ).beginReconciliation(eventIds);
  }

  /// Releases only [lease]'s reconciliation ownership after a clean transport
  /// failure that delivered no server response. Never clears pre-existing
  /// uncertainty, confirmed terminal state, or uncertainty still owned by
  /// another unresolved operation (R7-B01).
  Future<void> rollbackV2Reconciliation(V2ReconciliationLease lease) async {
    final staff = _staffUserId;
    if (staff == null || _currentStaffId() != staff || lease.isEmpty) {
      return;
    }
    final epoch = _bindingEpoch;
    await _GatewayFencePersistence(
      this,
      staff,
      epoch,
    ).rollbackReconciliation(lease);
  }

  /// Retires [lease]'s active operation ownership on cancellation, navigation
  /// invalidation, or partial completion without erasing durable event-level
  /// uncertainty (R8-F02).
  Future<void> cancelV2Reconciliation(V2ReconciliationLease lease) async {
    final staff = _staffUserId;
    if (staff == null || _currentStaffId() != staff || lease.isEmpty) {
      return;
    }
    final epoch = _bindingEpoch;
    await _GatewayFencePersistence(
      this,
      staff,
      epoch,
    ).cancelReconciliation(lease);
  }

  /// Applies the capture fence to saved Policy-2 preparations when event
  /// discovery observes terminal, non-terminal, or contradictory status.
  /// Updates the shared account-scoped [V2CaptureFenceState] synchronously
  /// BEFORE attempting SQLCipher writes so all controllers fail closed even if
  /// persistence throws.
  ///
  /// Returns `true` when all durable SQLCipher fence writes succeeded (or none
  /// were needed), and `false` if any durable write failed while the shared
  /// fence remains enforced. Never treats a failed write as durable.
  bool observeV2Discovery(List<V2AssignedEvent> events) {
    final result = _observeV2DiscoveryDetailed(events);
    final staff = _staffUserId;
    final epoch = _bindingEpoch;
    if (staff != null && _secureValues != null && _isBoundOwner(staff, epoch)) {
      unawaited(_GatewayFencePersistence(this, staff, epoch).persist());
    }
    return result.persistedAll;
  }

  ({bool persistedAll, Set<String> reconciledEventIds})
  _observeV2DiscoveryDetailed(List<V2AssignedEvent> events) {
    final store = _store;
    final staff = _staffUserId;
    final state = _activeFenceState;
    if (store == null ||
        staff == null ||
        state == null ||
        state.owner != staff ||
        _currentStaffId() != staff) {
      return (persistedAll: false, reconciledEventIds: const <String>{});
    }
    for (final event in events) {
      if (event.terminal) {
        state.confirmedTerminalEvents.add(event.eventId);
        state.preExistingUncertainEvents.add(event.eventId);
        state.uncertainEvents.add(event.eventId);
      }
    }
    final savedList = store.savedV2Preparations();
    var persistedAll = true;
    final failedTerminalEvents = <String>{};
    final failedNonTerminalEvents = <String>{};
    final reconciledEventIds = <String>{};

    // Bounded reconciliation for any previously known terminal events or
    // preparation-specific fences whose durable SQLCipher write failed earlier.
    for (final saved in savedList) {
      final id = saved.preparation.id;
      final eventId = saved.scope.eventId;
      if (saved.canCapture &&
          (state.confirmedTerminalEvents.contains(eventId) ||
              state.fencedPreparations.contains(id))) {
        try {
          store.stopV2Capture(id);
          state.fencedPreparations.remove(id);
        } catch (_) {
          persistedAll = false;
          if (state.confirmedTerminalEvents.contains(eventId)) {
            failedTerminalEvents.add(eventId);
          }
        }
      }
    }

    for (final event in events) {
      var eventSqlOk = true;
      for (final saved in savedList) {
        final scope = saved.scope;
        if (scope.eventId != event.eventId) continue;
        final id = saved.preparation.id;
        if (event.terminal) {
          try {
            store.stopV2Capture(id);
            state.fencedPreparations.remove(id);
          } catch (_) {
            persistedAll = false;
            eventSqlOk = false;
            failedTerminalEvents.add(event.eventId);
          }
          continue;
        }
        if (scope.assignmentId != event.assignmentId) continue;
        if (scope.organizationId != event.organizationId ||
            !event.preparationExists) {
          state.fencedPreparations.add(id);
          try {
            store.stopV2Capture(id);
            state.fencedPreparations.remove(id);
          } catch (_) {
            persistedAll = false;
            eventSqlOk = false;
            failedNonTerminalEvents.add(event.eventId);
          }
        } else {
          try {
            if (!store.recordV2DiscoveryState(id, event.state)) {
              state.fencedPreparations.add(id);
            }
          } catch (_) {
            // R9-B01 / R10-F01 / R11-B01: Failed discovery persistence retains
            // durable recoverable uncertainty so rollback cannot reopen
            // capture. Only add a permanent preparation fence when
            // authoritative lifecycle evidence establishes a genuine
            // regression/contradiction (event already progressed beyond
            // DRAFT), never for a temporary SQLCipher failure on legitimate
            // DRAFT or OPEN discovery.
            persistedAll = false;
            eventSqlOk = false;
            final isLifecycleContradiction =
                event.state == 'DRAFT' &&
                (saved.hasProgressedBeyondDraft ||
                    state.confirmedTerminalEvents.contains(event.eventId));
            if (isLifecycleContradiction) {
              state.fencedPreparations.add(id);
            }
            state.preExistingUncertainEvents.add(event.eventId);
            state.uncertainEvents.add(event.eventId);
            failedNonTerminalEvents.add(event.eventId);
          }
        }
      }
      if (!event.terminal && !eventSqlOk) {
        state.preExistingUncertainEvents.add(event.eventId);
        state.uncertainEvents.add(event.eventId);
      }
      if (event.terminal &&
          eventSqlOk &&
          !failedTerminalEvents.contains(event.eventId)) {
        state.activeReconciliationLeases.remove(event.eventId);
        state.preExistingUncertainEvents.remove(event.eventId);
        state.uncertainEvents.remove(event.eventId);
        reconciledEventIds.add(event.eventId);
        if (!store.savedV2Preparations().any(
          (s) => s.scope.eventId == event.eventId && s.canCapture,
        )) {
          state.confirmedTerminalEvents.remove(event.eventId);
        }
      } else if (!event.terminal &&
          eventSqlOk &&
          !failedNonTerminalEvents.contains(event.eventId) &&
          !state.confirmedTerminalEvents.contains(event.eventId)) {
        reconciledEventIds.add(event.eventId);
        if (state.canClearNonTerminalUncertainty(event.eventId)) {
          state.preExistingUncertainEvents.remove(event.eventId);
          state.uncertainEvents.remove(event.eventId);
        }
      }
    }

    return (persistedAll: persistedAll, reconciledEventIds: reconciledEventIds);
  }

  /// Async variant of [observeV2Discovery] that awaits durable persistence of
  /// shared fence/uncertainty state in secure storage before returning.
  ///
  /// When [lease] is provided, releases ONLY the exact events whose
  /// authoritative reconciliation succeeded (R8-F01); omitted or failed events
  /// retain protection and durable uncertainty.
  Future<bool> observeV2DiscoveryAsync(
    List<V2AssignedEvent> events, {
    V2ReconciliationLease lease = V2ReconciliationLease.empty,
  }) async {
    final staff = _staffUserId;
    final epoch = _bindingEpoch;
    final result = _observeV2DiscoveryDetailed(events);
    final sqlOk = result.persistedAll;
    if (staff == null || !_isBoundOwner(staff, epoch)) return false;
    final state = _activeFenceState!;
    if (lease.isNotEmpty && result.reconciledEventIds.isNotEmpty) {
      state.releaseLease(
        lease,
        eventIds: result.reconciledEventIds,
        authoritative: true,
      );
    }
    final persistence = _GatewayFencePersistence(this, staff, epoch);
    final persisted = await persistence.persist();
    if (!_isBoundOwner(staff, epoch)) return false;
    if (!persisted) {
      for (final event in events) {
        if (!event.terminal &&
            !state.confirmedTerminalEvents.contains(event.eventId)) {
          state.preExistingUncertainEvents.add(event.eventId);
          state.uncertainEvents.add(event.eventId);
        }
      }
      state.accountUncertain = true;
      return false;
    }
    if (sqlOk &&
        !state.unrecoveredDurableState &&
        state.accountUncertain &&
        state.uncertainEvents.isEmpty &&
        state.confirmedTerminalEvents.isEmpty &&
        state.fencedPreparations.isEmpty) {
      state.accountUncertain = false;
      final cleared = await persistence.persist();
      if (!_isBoundOwner(staff, epoch)) return false;
      if (!cleared) {
        state.accountUncertain = true;
        return false;
      }
    }
    return sqlOk;
  }

  /// Read-only installation-wide unresolved count (development guard).
  int readInstallationUnresolved() {
    _ensureCurrentAccount();
    return _store!.installationUnresolvedCount();
  }

  /// Reads account-scoped organization display names cached in SQLCipher for
  /// cold offline launches.
  @override
  Map<String, String> readOrganizationNames() {
    final store = _store;
    final staff = _staffUserId;
    if (store == null || staff == null || _currentStaffId() != staff) {
      return const {};
    }
    try {
      return store.readOrganizationDisplayNames();
    } catch (_) {
      return const {};
    }
  }

  /// Saves account-scoped organization display names into SQLCipher so cold
  /// offline launches retain human-readable names instead of raw IDs.
  @override
  void saveOrganizationNames(Map<String, String> names) {
    final store = _store;
    final staff = _staffUserId;
    if (names.isEmpty ||
        store == null ||
        staff == null ||
        _currentStaffId() != staff) {
      return;
    }
    try {
      store.saveOrganizationDisplayNames(names);
    } catch (_) {
      // Display names are advisory only; never fail workspace loading.
    }
  }

  /// Exclusive lease for the ordinary policy-2 route; legacy operations
  /// cannot run while the successor controller holds the shared handle.
  OfflineV2Controller openV2Workspace(
    bool Function() foreground, {
    Iterable<String> initialTerminalEvents = const {},
  }) {
    _ensureCurrentAccount();
    final rpc = _v2Rpc;
    if (rpc == null || _operation != null) {
      throw StateError('Another attendance operation is in progress.');
    }
    suspendOffline();
    final staff = _staffUserId!;
    final epoch = _bindingEpoch;
    final state = _activeFenceState ??= V2CaptureFenceState(staff);
    state.confirmedTerminalEvents.addAll(initialTerminalEvents);
    // Bounded reconciliation before opening workspace; failures keep the
    // shared durable fence active without blocking upload recovery.
    if (state.confirmedTerminalEvents.isNotEmpty ||
        state.fencedPreparations.isNotEmpty) {
      try {
        for (final saved in _store!.savedV2Preparations()) {
          final id = saved.preparation.id;
          if (saved.canCapture &&
              (state.confirmedTerminalEvents.contains(saved.scope.eventId) ||
                  state.fencedPreparations.contains(id))) {
            try {
              _store!.stopV2Capture(id);
              state.fencedPreparations.remove(id);
            } catch (_) {
              // Keep fail-closed shared fence active; do not block recovery.
            }
          }
        }
      } catch (_) {
        // Keep fail-closed shared fence active; do not block recovery.
      }
    }
    final controller = OfflineV2Controller(
      store: _store!,
      currentStaffId: _currentStaffId,
      accountEpoch: () => _bindingEpoch,
      liveSession: _currentSession,
      foreground: foreground,
      rpc: rpc,
      rosterRpc: _rosterRpc,
      clock: _rosterClock,
      fenceState: state,
      fencePersistence: _GatewayFencePersistence(this, staff, epoch),
    );
    _v2Workspace = controller;
    _operation = controller;
    return controller;
  }

  void releaseV2Workspace(OfflineV2Controller controller) {
    if (!identical(_v2Workspace, controller)) return;
    controller.detach();
    _v2Workspace = null;
    if (identical(_operation, controller)) _operation = null;
  }

  @override
  void clearRosterMetadataForAccountChange() {
    final store = _store;
    if (store == null) return;
    try {
      store.clearAllRosterMetadataForOwner();
    } catch (_) {
      // Store may already be closed; evidence tables are never modified.
    }
  }

  Future<RosterDownloadOutcome> _downloadPolicy1Roster(
    SecureAttendanceStore store,
    String staff,
    OfflinePreparation prep,
    bool Function() shouldContinue,
  ) async {
    final rpc = _rosterRpc;
    if (rpc == null) return RosterDownloadOutcome.transportOrInterrupted;
    return downloadAndSaveRosterMetadata(
      store: store,
      policyVersion: 1,
      preparationId: prep.id,
      eventId: prep.eventId,
      assignmentId: prep.assignmentId,
      staffUserId: staff,
      expectedLeaseExpiry: prep.expires,
      session: _currentSession,
      shouldContinue: () =>
          shouldContinue() &&
          identical(_store, store) &&
          _staffUserId == staff &&
          _currentStaffId() == staff,
      rpc: rpc,
      clock: _rosterClock,
    );
  }

  @override
  Future<OfflineRosterStudent?> lookupOfflineRosterStudent(
    String preparationId,
    String studentId,
  ) async {
    final store = _store;
    final staff = _staffUserId;
    if (store == null ||
        staff == null ||
        _currentStaffId() != staff ||
        !_captureReady ||
        _offlineGuard?.preparation.id != preparationId) {
      return null;
    }
    try {
      final sinceObservation = Stopwatch()..start();
      final now = await _rosterClock();
      if (!identical(_store, store) ||
          _staffUserId != staff ||
          _currentStaffId() != staff ||
          !_captureReady ||
          _offlineGuard?.preparation.id != preparationId) {
        return null;
      }
      return store.lookupRosterMetadata(
        policyVersion: 1,
        preparationId: preparationId,
        studentId: studentId,
        clockNow: now,
        sinceObservation: sinceObservation,
      );
    } catch (_) {
      return null;
    }
  }

  @override
  Future<RosterDownloadOutcome> revalidateOfflineRosterMetadata(
    String preparationId,
    bool Function() shouldContinue,
  ) async {
    final store = _store;
    final staff = _staffUserId;
    final guard = _offlineGuard;
    if (store == null ||
        staff == null ||
        guard == null ||
        guard.preparation.id != preparationId ||
        !_captureReady ||
        _rosterRevalidating ||
        !shouldContinue()) {
      return RosterDownloadOutcome.transportOrInterrupted;
    }
    final captureEpoch = _captureEpoch;
    final bindingEpoch = _bindingEpoch;
    _rosterRevalidating = true;
    try {
      return await _downloadPolicy1Roster(
        store,
        staff,
        guard.preparation,
        () =>
            shouldContinue() &&
            _captureReady &&
            identical(_offlineGuard, guard) &&
            captureEpoch == _captureEpoch &&
            bindingEpoch == _bindingEpoch,
      );
    } catch (_) {
      return RosterDownloadOutcome.transportOrInterrupted;
    } finally {
      _rosterRevalidating = false;
    }
  }

  @override
  Future<void> close() async {
    _bindingEpoch++;
    _v2Workspace?.detach();
    _v2Workspace = null;
    invalidateOffline();
    _operation = null;
    final store = _store;
    _store = null;
    _staffUserId = null;
    _activeFenceState = null;
    if (store != null) await store.close();
  }

  @override
  Future<List<ScanRecord>> readRecent() async {
    _ensureCurrentAccount();
    return _store!.readRecent();
  }

  @override
  Future<bool> hasUnresolvedRecords() async {
    _ensureCurrentAccount();
    return _store!.hasUnresolvedRecords();
  }

  @override
  Future<ScanAttemptResult> capture({
    required String eventId,
    required String checkpointId,
    required String studentId,
  }) => _exclusive(
    () => _captureOnline(
      eventId: eventId,
      checkpointId: checkpointId,
      studentId: studentId,
    ),
  );

  Future<ScanAttemptResult> _captureOnline({
    required String eventId,
    required String checkpointId,
    required String studentId,
  }) async {
    _ensureCurrentAccount();
    final store = _store!;
    final staffUserId = _staffUserId!;

    if (!isApprovedDevelopmentStudentId(studentId)) {
      return const ScanAttemptResult(
        record: null,
        message: 'Unsupported Student ID for this build.',
        retryAllowed: false,
      );
    }

    if (await store.hasUnresolvedRecords()) {
      _ensureBoundAccount(store, staffUserId);
      return const ScanAttemptResult(
        record: null,
        message:
            'Retry the pending scan in Uploads before scanning another ID.',
        retryAllowed: false,
      );
    }

    // Pin the account's store across awaits. An auth change must never redirect
    // an in-flight capture into the next account's database.
    _ensureBoundAccount(store, staffUserId);
    final record = await store.createPending(
      eventId: eventId,
      checkpointId: checkpointId,
      studentId: studentId,
    );
    _ensureRecordAccount(record, store, staffUserId);
    return _submit(record, store: store, staffUserId: staffUserId);
  }

  @override
  Future<ScanAttemptResult> retry(String scanId) =>
      _exclusive(() => _retryOnline(scanId));

  Future<ScanAttemptResult> _retryOnline(String scanId) async {
    _ensureCurrentAccount();
    final store = _store!;
    final staffUserId = _staffUserId!;
    final record = await store.findPending(scanId);
    _ensureBoundAccount(store, staffUserId);
    if (record == null) {
      return const ScanAttemptResult(
        record: null,
        message:
            'This pending attempt is no longer available for this account.',
        retryAllowed: false,
      );
    }
    _ensureRecordAccount(record, store, staffUserId);
    if (!isApprovedDevelopmentStudentId(record.studentId)) {
      return ScanAttemptResult(
        record: record,
        message: 'This saved attempt is not supported by this build. It has been preserved for support and cannot be submitted.',
        retryAllowed: false,
      );
    }
    return _submit(record, store: store, staffUserId: staffUserId);
  }

  Future<ScanAttemptResult> _submit(
    ScanRecord record, {
    required SecureAttendanceStore store,
    required String staffUserId,
  }) async {
    _ensureRecordAccount(record, store, staffUserId);
    try {
      // getSession refreshes an expired token if possible. Recheck the bound
      // account after the await and require the returned session's own UUID.
      final session = await _currentSession();
      _ensureRecordAccount(record, store, staffUserId);
      if (session == null ||
          session.staffUserId != staffUserId ||
          session.accessToken.isEmpty) {
        throw StateError('The submission session does not match its owner.');
      }

      // The shared Supabase client's mutable session is NOT the request's
      // authority. A pinned Authorization header sends this exact token.
      final response = await _ingest({
        'p_scan_id': record.scanId,
        'p_event_id': record.eventId,
        'p_checkpoint_id': record.checkpointId,
        'p_student_id': record.studentId,
      }, session.accessToken);
      _ensureRecordAccount(record, store, staffUserId);
      final receipt = _parseReceipt(response, record.scanId);
      await store.recordReceipt(
        scanId: record.scanId,
        outcome: receipt.outcome,
        receivedAt: receipt.receivedAt,
        replayed: receipt.replayed,
      );
      final saved = ScanRecord(
        scanId: record.scanId,
        eventId: record.eventId,
        checkpointId: record.checkpointId,
        studentId: record.studentId,
        staffUserId: record.staffUserId,
        status: receipt.outcome,
        receivedAt: receipt.receivedAt,
        replayed: receipt.replayed,
      );
      return ScanAttemptResult(
        record: saved,
        message: _receiptMessage(receipt),
        retryAllowed: false,
      );
    } on PostgrestException catch (error) {
      // Ignore a late terminal error after sign-out or account switch: the
      // original pending record must remain available to its owner.
      try {
        _ensureRecordAccount(record, store, staffUserId);
      } catch (_) {
        return _pendingResult(record);
      }
      return await _handleBackendFailure(record, error.code, store: store);
    } catch (_) {
      return _pendingResult(record);
    }
  }

  @override
  OfflinePreparation? get activePreparation {
    _ensureCurrentAccount();
    final guard = _offlineGuard;
    return guard != null &&
            guard.isLeaseUsable &&
            !_store!.preparationSummary(guard.preparation.id).captureStopped
        ? guard.preparation
        : null;
  }

  @override
  bool canCaptureOffline(String preparationId, String checkpointId) {
    _ensureCurrentAccount();
    final guard = _offlineGuard;
    return _operation == null &&
        _captureReady &&
        guard != null &&
        guard.preparation.id == preparationId &&
        !_store!.preparationSummary(preparationId).captureStopped &&
        guard.claimTime(checkpointId) != null;
  }

  @override
  void invalidateOffline() {
    suspendOffline();
    _offlineEpoch++;
    _offlineGuard = null;
    _requestClocks.clear();
  }

  @override
  Future<String> prepareOffline({
    required String eventId,
    required String assignmentId,
    required String title,
    required DateTime starts,
    required DateTime ends,
    required DateTime cutoff,
    required List<OfflineCheckpoint> checkpoints,
  }) => _exclusive(() async {
    _ensureCurrentAccount();
    final store = _store!;
    final staff = _staffUserId!;
    final prepare = _prepare;
    if (prepare == null) throw StateError('Offline preparation unavailable.');
    final current = activePreparation;
    if (current != null &&
        current.eventId == eventId &&
        current.assignmentId == assignmentId) {
      return 'This event is already saved for offline scanning. Open Uploads to start offline mode.';
    }
    suspendOffline();
    final epoch = ++_offlineEpoch;
    final captureEpoch = _captureEpoch;
    _offlineGuard = null;

    void ensureContext() {
      _ensureBoundAccount(store, staff);
      if (epoch != _offlineEpoch) {
        throw StateError('Offline preparation context changed.');
      }
    }

    try {
      if (await store.hasUnresolvedRecords()) {
        ensureContext();
        return 'Retry the pending scan in Uploads before saving this event for offline use.';
      }
      ensureContext();
      final request = store.offlineRequest(eventId, assignmentId);
      final session = await _currentSession();
      ensureContext();
      if (session == null ||
          session.staffUserId != staff ||
          session.accessToken.isEmpty) {
        throw StateError('The preparation session does not match its owner.');
      }
      final dispatch = _PreparationClock();
      if (request.created) _requestClocks[request.id] = dispatch;
      final response = await prepare({
        'p_event_id': eventId,
        'p_request_id': request.id,
      }, session.accessToken);
      ensureContext();
      final parsed = OfflinePreparation.parse(
        response,
        eventId: eventId,
        assignmentId: assignmentId,
        staffId: staff,
        requestId: request.id,
      );
      if (parsed.title != title ||
          parsed.starts != starts.toUtc() ||
          parsed.ends != ends.toUtc() ||
          parsed.cutoff != cutoff.toUtc() ||
          parsed.checkpoints.length != checkpoints.length ||
          !parsed.checkpoints.every(
            (c) => checkpoints.any(
              (expected) =>
                  expected.id == c.id &&
                  expected.label == c.label &&
                  expected.direction == c.direction &&
                  expected.opens == c.opens &&
                  expected.closes == c.closes,
            ),
          )) {
        throw const FormatException('Preparation schedule changed.');
      }
      store.saveOfflinePreparation(parsed);
      final original = _requestClocks.remove(request.id);
      // A fresh issuance can use the current dispatch. An identical replay
      // needs the original dispatch from this account's uninterrupted process.
      final anchor = parsed.replayed ? original : dispatch;
      if (anchor == null) {
        return 'This event was restored, but offline scanning cannot start right now. Your saved scans are still on this device.';
      }
      _offlineGuard = OfflineTimeGuard(
        preparation: parsed,
        elapsed: () => anchor.stopwatch.elapsed,
        wallNow: () => DateTime.now().toUtc(),
        requestWall: anchor.wall,
        receivedElapsed: anchor.stopwatch.elapsed,
      );
      // Fresh issuance establishes the initial context. A metadata replay
      // is never permission to resume without an authoritative status check.
      _captureReady =
          !parsed.replayed &&
          captureEpoch == _captureEpoch &&
          !store.preparationSummary(parsed.id).captureStopped;
      if (_captureReady && _rosterRpc != null) {
        await _downloadPolicy1Roster(
          store,
          staff,
          parsed,
          () => captureEpoch == _captureEpoch && _offlineEpoch == epoch,
        );
      }
      return 'Event saved for offline scanning. Open Uploads to start offline mode.';
    } on PostgrestException catch (error) {
      ensureContext();
      if (error.code == '42501') {
        invalidateOffline();
        return 'Your organization access needs to be updated. Contact your organization Head.';
      }
      if (error.code == '55000') {
        return 'This event cannot be saved for offline scanning right now. Refresh your events and try again.';
      }
      return 'Could not save this event for offline scanning. Check your connection and try again.';
    } catch (_) {
      ensureContext();
      return 'Could not save this event for offline scanning. Check your connection and try again.';
    }
  });

  @override
  OfflineClaim captureOffline({
    required String preparationId,
    required String checkpointId,
    required String studentId,
  }) {
    _ensureCurrentAccount();
    if (_operation != null) {
      throw StateError('Another attendance operation is in progress.');
    }
    final store = _store!;
    final staff = _staffUserId!;
    final guard = _offlineGuard;
    if (!_captureReady ||
        guard == null ||
        guard.preparation.id != preparationId) {
      throw const OfflineCaptureException(
        'This event is no longer available for offline scanning. Connect to the internet and save it again.',
      );
    }
    _ensureBoundAccount(store, staff);
    return store.createOfflineClaim(
      guard: guard,
      checkpointId: checkpointId,
      studentId: studentId,
    );
  }

  @override
  void suspendOffline() {
    _captureReady = false;
    _captureEpoch++;
  }

  void _stopPreparation(String id, {bool terminal = false}) {
    if (terminal) {
      try {
        _store?.clearRosterMetadata(policyVersion: 1, preparationId: id);
      } catch (_) {}
    }
    if (_offlineGuard?.preparation.id != id) return;
    suspendOffline();
    if (terminal) _offlineGuard = null;
  }

  @override
  List<OfflinePreparationSummary> preparations({int offset = 0}) {
    _ensureCurrentAccount();
    return _store!.preparations(offset: offset);
  }

  Future<StaffScanSession> _accountSession(
    SecureAttendanceStore store,
    String staff,
    bool Function() shouldContinue,
  ) async {
    final session = await _currentSession();
    _ensureBoundAccount(store, staff);
    if (!shouldContinue() ||
        session == null ||
        session.staffUserId != staff ||
        session.accessToken.isEmpty) {
      throw StateError('Live owner session unavailable.');
    }
    return session;
  }

  Future<OfflinePreparationStatus> _readPreparationStatus(
    SecureAttendanceStore store,
    String staff,
    String id,
    bool Function() shouldContinue,
  ) async {
    final prep = store.preparationSummary(id).preparation;
    try {
      final session = await _accountSession(store, staff, shouldContinue);
      _ensureBoundAccount(store, staff);
      if (!shouldContinue()) throw StateError('Status check interrupted.');
      final rpc = _status;
      if (rpc == null) throw StateError('Preparation status unavailable.');
      final raw = await rpc({'p_preparation_id': id}, session.accessToken);
      _ensureBoundAccount(store, staff);
      if (!shouldContinue()) throw StateError('Status check interrupted.');
      final status = OfflinePreparationStatus.parse(raw, prep);
      final known = store.preparationSummary(id).accounting;
      if (known != null && status.accounting == null) {
        throw StateError('Server accounting contradicts retained evidence.');
      }
      if (status.accounting != null) {
        store.recordAccounting(id, status.accounting!);
      }
      if (!status.permitsCapture) {
        _stopPreparation(id, terminal: true);
      } else if (_rosterRpc != null) {
        await _downloadPolicy1Roster(store, staff, prep, shouldContinue);
      }
      return status;
    } on PostgrestException catch (error) {
      _ensureBoundAccount(store, staff);
      if (error.code == '42501' || error.code == '55000') {
        try {
          store.clearRosterMetadata(policyVersion: 1, preparationId: id);
        } catch (_) {}
      }
      _stopPreparation(id);
      rethrow;
    } catch (_) {
      _ensureBoundAccount(store, staff);
      _stopPreparation(id);
      rethrow;
    }
  }

  @override
  Future<OfflinePreparationStatus> preparationStatus(
    String preparationId,
    bool Function() shouldContinue,
  ) => _exclusive(() async {
    _ensureCurrentAccount();
    return _readPreparationStatus(
      _store!,
      _staffUserId!,
      preparationId,
      shouldContinue,
    );
  });

  @override
  Future<bool> resumeOffline(
    String preparationId,
    bool Function() shouldContinue,
  ) => _exclusive(() async {
    _ensureCurrentAccount();
    final store = _store!;
    final staff = _staffUserId!;
    suspendOffline();
    final epoch = _captureEpoch;
    final guard = _offlineGuard;
    if (guard == null ||
        guard.preparation.id != preparationId ||
        !guard.isLeaseUsable ||
        store.preparationSummary(preparationId).captureStopped) {
      return false;
    }
    final status = await _readPreparationStatus(
      store,
      staff,
      preparationId,
      shouldContinue,
    );
    _ensureBoundAccount(store, staff);
    if (epoch != _captureEpoch ||
        !shouldContinue() ||
        !status.permitsCapture ||
        !identical(guard, _offlineGuard) ||
        !guard.isLeaseUsable ||
        store.preparationSummary(preparationId).captureStopped) {
      return false;
    }
    _captureReady = true;
    return true;
  });

  @override
  Future<String> completePreparation(
    String preparationId,
    int count,
    bool Function() shouldContinue,
  ) => _exclusive(() async {
    _ensureCurrentAccount();
    final store = _store!;
    final staff = _staffUserId!;
    completionCount(count);
    _stopPreparation(preparationId);
    try {
      final before = store.preparationSummary(preparationId);
      if (!before.drained ||
          before.counts.submitted != count ||
          (before.intent != null && before.intent != count)) {
        return 'Upload all waiting scans before finishing this event.';
      }
      final status = await _readPreparationStatus(
        store,
        staff,
        preparationId,
        shouldContinue,
      );
      _ensureBoundAccount(store, staff);
      final current = store.preparationSummary(preparationId);
      if (status.accounting != null) {
        return status.accounting!.disposition == 'completed' &&
                status.accounting!.declared == count
            ? 'Your final scan count is already recorded. Your saved scans stay on this device.'
            : 'Your uploaded count doesn\'t match the event total. Contact your organization Head or support.';
      }
      if (!status.canComplete ||
          status.uploaded != count ||
          !current.drained ||
          current.counts.submitted != count ||
          !shouldContinue()) {
        return 'This event can\'t be finished right now. Check event status and try again.';
      }
      final rpc = _complete;
      if (rpc == null) throw StateError('Completion unavailable.');
      final session = await _accountSession(store, staff, shouldContinue);
      _ensureBoundAccount(store, staff);
      if (!shouldContinue()) throw StateError('Completion interrupted.');
      // Atomic local intent is committed before the network mutation.
      store.persistCompletionIntent(preparationId, count);
      _stopPreparation(preparationId, terminal: true);
      final raw = await rpc({
        'p_preparation_id': preparationId,
        'p_acknowledged_count': count,
      }, session.accessToken);
      _ensureBoundAccount(store, staff);
      if (!shouldContinue()) {
        return 'We couldn\'t confirm your final count. Check event status to see if it went through.';
      }
      final accounting = OfflineAccounting.acknowledgement(
        raw,
        current.preparation,
        count,
      );
      store.recordAccounting(preparationId, accounting);
      return 'Finished uploading. Your organization Head will review and finalize attendance.';
    } catch (_) {
      _ensureBoundAccount(store, staff);
      return 'We couldn\'t confirm your final count. Check event status or retry submitting the same count.';
    }
  });

  @override
  OfflineQueueCounts offlineCounts() {
    _ensureCurrentAccount();
    return _store!.offlineCounts();
  }

  @override
  List<OfflineSyncGroup> offlineSyncGroups() {
    _ensureCurrentAccount();
    return _store!.offlineSyncGroups();
  }

  @override
  List<OfflineClaim> recentOffline({int offset = 0}) {
    _ensureCurrentAccount();
    return _store!.readRecentOffline(offset: offset);
  }

  @override
  Future<String> syncOffline(
    void Function(OfflineQueueCounts) onProgress, {
    required String preparationId,
    required bool Function() shouldContinue,
  }) => _exclusive(() async {
    _ensureCurrentAccount();
    final store = _store!;
    final staff = _staffUserId!;
    final upload = _upload;
    if (upload == null) throw StateError('Offline upload unavailable.');
    // Snapshot only the explicitly selected preparation for this owner.
    // Do not filter by client time: an authorized replay can outlive expiry.
    final queued = store.readQueuedOffline(preparationId);
    if (queued.isEmpty) {
      return 'No saved scans are waiting to upload for this event.';
    }
    for (final claim in queued) {
      _ensureBoundAccount(store, staff);
      if (!shouldContinue()) {
        return 'Upload paused because the app left the screen. Your saved scans are still on this device — tap Upload to continue.';
      }
      if (claim.staffId != staff || claim.preparationId != preparationId) {
        throw StateError('Offline claim owner mismatch.');
      }
      try {
        final session = await _currentSession();
        _ensureBoundAccount(store, staff);
        if (session == null ||
            session.staffUserId != staff ||
            session.accessToken.isEmpty) {
          return 'Upload paused. Sign in with the same HNU account to continue. Your saved scans are still on this device.';
        }
        if (!shouldContinue()) {
          return 'Upload paused because the app left the screen. Your saved scans are still on this device — tap Upload to continue.';
        }
        final response = await upload(claim.parameters, session.accessToken);
        _ensureBoundAccount(store, staff);
        final acknowledgement = OfflineAcknowledgement.parse(response, claim);
        store.acknowledgeOffline(claim, acknowledgement);
        onProgress(store.offlineCounts());
      } on PostgrestException catch (error) {
        _ensureBoundAccount(store, staff);
        if (error.code == '23505' || error.code == '22023') {
          store.blockOffline(claim);
          onProgress(store.offlineCounts());
          return 'A saved scan could not be accepted. It has been kept on this device — contact your organization Head or support with the scan details.';
        }
        if (error.code == '42501') {
          _stopPreparation(preparationId, terminal: true);
          return 'Your organization access needs to be updated. Contact your organization Head.';
        }
        if (error.code == '55000') {
          _stopPreparation(preparationId, terminal: true);
          return 'This event is not accepting uploads right now. Your saved scans are still on this device — contact your organization Head.';
        }
        return 'Attendance couldn\'t be uploaded. Your saved scans are still on this device — check your connection and try again.';
      } catch (_) {
        _ensureBoundAccount(store, staff);
        return 'Attendance couldn\'t be uploaded. Your saved scans are still on this device — check your connection and try again.';
      }
    }
    return 'Saved scans uploaded. Your organization Head will review and finalize attendance.';
  });

  ScanAttemptResult _pendingResult(ScanRecord record) => ScanAttemptResult(
    record: record,
    message: 'Attendance couldn\'t be uploaded. Your saved scan is still on this device — retry it in Uploads.',
    retryAllowed: true,
  );

  Future<ScanAttemptResult> _handleBackendFailure(
    ScanRecord record,
    String? code, {
    required SecureAttendanceStore store,
  }) async {
    Future<void> markBlocked() async {
      try {
        await store.markBlocked(record.scanId);
      } catch (_) {
        // Preserve the pending record if the original account store is closed
        // or the local state cannot be updated.
      }
    }

    switch (code) {
      case '23505':
        await markBlocked();
        final blocked = ScanRecord(
          scanId: record.scanId,
          eventId: record.eventId,
          checkpointId: record.checkpointId,
          studentId: record.studentId,
          staffUserId: record.staffUserId,
          status: ScanStatus.blocked,
        );
        return ScanAttemptResult(
          record: blocked,
          message: 'This scan could not be accepted because of a conflict. It has been kept on this device — contact your organization Head or support.',
          retryAllowed: false,
        );
      case '42501':
        if (_offlineGuard?.preparation.eventId == record.eventId) {
          invalidateOffline();
        }
        return ScanAttemptResult(
          record: record,
          message: 'Your organization access needs to be updated. Contact your organization Head before retrying.',
          retryAllowed: true,
        );
      case '55000':
        if (_offlineGuard?.preparation.eventId == record.eventId) {
          invalidateOffline();
        }
        return ScanAttemptResult(
          record: record,
          message: 'This event is no longer available for scanning. Retry this scan only if the event reopens.',
          retryAllowed: true,
        );
      case '22023':
        await markBlocked();
        return ScanAttemptResult(
          record: ScanRecord(
            scanId: record.scanId,
            eventId: record.eventId,
            checkpointId: record.checkpointId,
            studentId: record.studentId,
            staffUserId: record.staffUserId,
            status: ScanStatus.blocked,
          ),
          message: 'This scan could not be accepted. It has been kept on this device — contact your organization Head or support.',
          retryAllowed: false,
        );
      case '40001':
        return ScanAttemptResult(
          record: record,
          message: 'Attendance couldn\'t be uploaded. Your saved scan is still on this device — retry it in Uploads.',
          retryAllowed: true,
        );
      default:
        return ScanAttemptResult(
          record: record,
          message: 'Attendance couldn\'t be uploaded. Your saved scan is still on this device — retry it in Uploads.',
          retryAllowed: true,
        );
    }
  }

  _ParsedReceipt _parseReceipt(dynamic response, String expectedScanId) {
    if (response is! Map) {
      throw const FormatException('The Backend receipt was not an object.');
    }
    final json = Map<String, dynamic>.from(response);
    final scanId = json['scan_id'];
    final outcome = json['outcome'];
    final receivedAt = json['received_at'];
    final replayed = json['replayed'];
    if (scanId != expectedScanId ||
        outcome is! String ||
        !['accepted', 'rejected', 'duplicate'].contains(outcome) ||
        receivedAt is! String ||
        DateTime.tryParse(receivedAt) == null ||
        replayed is! bool) {
      throw const FormatException('The Backend receipt was malformed.');
    }
    return _ParsedReceipt(
      outcome: ScanStatus.values.byName(outcome),
      receivedAt: receivedAt,
      replayed: replayed,
    );
  }

  String _receiptMessage(_ParsedReceipt receipt) {
    final replay = receipt.replayed
        ? ' Your earlier upload was confirmed.'
        : '';
    switch (receipt.outcome) {
      case ScanStatus.accepted:
        return 'Scan uploaded. Your organization Head will finalize attendance.$replay';
      case ScanStatus.rejected:
        return 'Scan was not accepted for this event.$replay';
      case ScanStatus.duplicate:
        return 'This student was already scanned for this checkpoint.$replay';
      case ScanStatus.pending:
      case ScanStatus.blocked:
      case ScanStatus.legacy:
        throw StateError('A non-receipt status cannot be shown as a receipt.');
    }
  }

  void _ensureBoundAccount(SecureAttendanceStore store, String staffUserId) {
    if (!identical(_store, store) ||
        _staffUserId != staffUserId ||
        _currentStaffId() != staffUserId) {
      throw StateError('The authenticated Staff account changed.');
    }
  }

  void _ensureRecordAccount(
    ScanRecord record,
    SecureAttendanceStore store,
    String staffUserId,
  ) {
    if (record.staffUserId != staffUserId) {
      throw StateError(
        'The scan does not belong to the currently authenticated Staff account.',
      );
    }
    _ensureBoundAccount(store, staffUserId);
  }

  void _ensureCurrentAccount() {
    final staffId = _staffUserId;
    if (_store == null || staffId == null || _currentStaffId() != staffId) {
      throw StateError('The authenticated Staff account is unavailable.');
    }
  }
}

class _ParsedReceipt {
  const _ParsedReceipt({
    required this.outcome,
    required this.receivedAt,
    required this.replayed,
  });

  final ScanStatus outcome;
  final String receivedAt;
  final bool replayed;
}

class _PreparationClock {
  final wall = DateTime.now().toUtc();
  final stopwatch = Stopwatch()..start();
}

class _GatewayFencePersistence implements V2FencePersistence {
  _GatewayFencePersistence(this._gateway, this._owner, this._epoch);

  final SupabaseStaffScanGateway _gateway;
  final String _owner;
  final int _epoch;

  /// Must be called only inside [_gateway._runSerializedMarkerOp].
  /// If durable state was unread/corrupt on open (R6-F05), attempts to read
  /// and merge it before allowing any write or delete. Returns `false` if
  /// durable state still cannot be recovered.
  Future<bool> _ensureRecoveredLocked(
    V2CaptureFenceState state,
    SecureValueStore secure,
  ) async {
    if (!state.unrecoveredDurableState) return true;
    final key = V2CaptureFenceState.storageKeyFor(_owner);
    try {
      final raw = await secure.read(key);
      if (!_gateway._isBoundOwner(_owner, _epoch)) return false;
      // R7-B02: Treat ONLY null as an absent marker. Empty strings and all
      // other non-null payloads must undergo strict validation.
      if (raw == null) {
        state.unrecoveredDurableState = false;
        return true;
      }
      final recovered = V2CaptureFenceState.fromJson(_owner, raw);
      state.mergeRecovered(recovered);
      return !state.unrecoveredDurableState;
    } catch (_) {
      if (_gateway._isBoundOwner(_owner, _epoch)) {
        state.accountUncertain = true;
        state.unrecoveredDurableState = true;
      }
      return false;
    }
  }

  @override
  Future<V2ReconciliationLease> beginReconciliation(Iterable<String> eventIds) {
    final targetIds = eventIds.toSet();
    if (!_gateway._isBoundOwner(_owner, _epoch)) {
      return Future<V2ReconciliationLease>.error(
        StateError('The authenticated Staff account changed.'),
      );
    }
    return _gateway._runSerializedMarkerOp(_owner, () async {
      if (!_gateway._isBoundOwner(_owner, _epoch)) {
        throw StateError('The authenticated Staff account changed.');
      }
      final state = _gateway._activeFenceState!;
      final secure = _gateway._secureValues;
      if (secure != null && state.unrecoveredDurableState) {
        final recovered = await _ensureRecoveredLocked(state, secure);
        if (!_gateway._isBoundOwner(_owner, _epoch)) {
          throw StateError('The authenticated Staff account changed.');
        }
        if (!recovered) {
          throw StateError('Durable terminal-state marker could not be read.');
        }
      }
      final leaseIds = <String>{
        for (final id in targetIds)
          if (!state.confirmedTerminalEvents.contains(id)) id,
      };
      final lease = leaseIds.isEmpty
          ? V2ReconciliationLease.empty
          : V2ReconciliationLease(token: Object(), eventIds: leaseIds);
      state.registerLease(lease);

      // R6-F01: Distinguish in-memory uncertainty from confirmed durable
      // persistence. Any target not yet confirmed in durable sets MUST be
      // written and confirmed before returning.
      final needsDurableWrite =
          secure != null &&
          targetIds.any(
            (id) =>
                !state.durableUncertainEvents.contains(id) &&
                !state.durableTerminalEvents.contains(id),
          );
      if (needsDurableWrite) {
        final key = V2CaptureFenceState.storageKeyFor(_owner);
        final payload = state.toJson();
        try {
          await secure.write(key, payload);
        } catch (_) {
          if (_gateway._isBoundOwner(_owner, _epoch)) {
            state.preExistingUncertainEvents.addAll(leaseIds);
            state.releaseLease(lease);
            state.accountUncertain = true;
          }
          rethrow;
        }
        if (!_gateway._isBoundOwner(_owner, _epoch)) {
          throw StateError('The authenticated Staff account changed.');
        }
        state.markDurablySynced();
      }
      return lease;
    });
  }

  @override
  Future<void> rollbackReconciliation(V2ReconciliationLease lease) async {
    if (lease.isEmpty || !_gateway._isBoundOwner(_owner, _epoch)) {
      return;
    }
    await _gateway._runSerializedMarkerOp(_owner, () async {
      if (!_gateway._isBoundOwner(_owner, _epoch)) return;
      final state = _gateway._activeFenceState!;
      final hadUncertain = Set<String>.from(state.uncertainEvents);
      state.releaseLease(lease);
      // Only persist if rollback actually changed the set of uncertain events
      // (another unresolved lease may still own protection for these events).
      if (hadUncertain.length == state.uncertainEvents.length &&
          hadUncertain.containsAll(state.uncertainEvents)) {
        return;
      }
      final persisted = await _persistLocked(state);
      if (!persisted && _gateway._isBoundOwner(_owner, _epoch)) {
        for (final id in lease.eventIds) {
          if (hadUncertain.contains(id)) {
            state.preExistingUncertainEvents.add(id);
            state.uncertainEvents.add(id);
          }
        }
        state.accountUncertain = true;
      }
    });
  }

  @override
  Future<void> cancelReconciliation(V2ReconciliationLease lease) async {
    if (lease.isEmpty || !_gateway._isBoundOwner(_owner, _epoch)) {
      return;
    }
    await _gateway._runSerializedMarkerOp(_owner, () async {
      if (!_gateway._isBoundOwner(_owner, _epoch)) return;
      final state = _gateway._activeFenceState!;
      state.cancelLease(lease);
      // Persist any promoted uncertainty without deleting durable markers.
      if (state.uncertainEvents.isNotEmpty ||
          state.confirmedTerminalEvents.isNotEmpty ||
          state.fencedPreparations.isNotEmpty) {
        await _persistLocked(state);
      }
    });
  }

  @override
  Future<bool> persist() {
    if (!_gateway._isBoundOwner(_owner, _epoch)) {
      return Future<bool>.value(false);
    }
    return _gateway._runSerializedMarkerOp(_owner, () async {
      if (!_gateway._isBoundOwner(_owner, _epoch)) return false;
      return _persistLocked(_gateway._activeFenceState!);
    });
  }

  Future<bool> _persistLocked(V2CaptureFenceState state) async {
    if (!_gateway._isBoundOwner(_owner, _epoch)) return false;
    final secure = _gateway._secureValues;
    if (secure == null) {
      state.markDurablySynced();
      return true;
    }
    if (state.unrecoveredDurableState) {
      final recovered = await _ensureRecoveredLocked(state, secure);
      if (!_gateway._isBoundOwner(_owner, _epoch)) return false;
      if (!recovered) return false;
    }
    final key = V2CaptureFenceState.storageKeyFor(_owner);
    final empty = state.isEmpty;
    final payload = empty ? null : state.toJson();
    try {
      if (empty) {
        await secure.delete(key);
      } else {
        await secure.write(key, payload!);
      }
      if (!_gateway._isBoundOwner(_owner, _epoch)) return false;
      state.markDurablySynced();
      return true;
    } catch (_) {
      if (_gateway._isBoundOwner(_owner, _epoch)) {
        state.accountUncertain = true;
      }
      return false;
    }
  }
}
