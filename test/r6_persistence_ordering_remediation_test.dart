import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hnu_dash_mobile/dash_theme.dart';
import 'package:hnu_dash_mobile/development_scan_policy.dart';
import 'package:hnu_dash_mobile/entry_v2.dart';
import 'package:hnu_dash_mobile/offline_capture.dart';
import 'package:hnu_dash_mobile/offline_v2.dart';
import 'package:hnu_dash_mobile/offline_v2_gateway.dart';
import 'package:hnu_dash_mobile/scan_ingestion.dart';
import 'package:hnu_dash_mobile/secure_attendance_store.dart';
import 'package:hnu_dash_mobile/secure_value_store.dart';
import 'package:hnu_dash_mobile/staff_workspace.dart';
import 'package:path/path.dart' as path;
import 'package:sqlite3/sqlite3.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const _staffA = '10000000-0000-4000-8000-000000000001';
const _staffB = '10000000-0000-4000-8000-000000000002';
const _orgId = '20000000-0000-4000-8000-000000000001';
const _eventA = '30000000-0000-4000-8000-000000000001';
const _eventB = '30000000-0000-4000-8000-000000000002';
const _assignA1 = '40000000-0000-4000-8000-000000000001';
const _assignA2 = '40000000-0000-4000-8000-000000000002';
const _assignB1 = '40000000-0000-4000-8000-000000000003';
const _prepA1 = '50000000-0000-4000-8000-000000000001';
const _prepA2 = '50000000-0000-4000-8000-000000000002';
const _prepB1 = '50000000-0000-4000-8000-000000000003';
const _cpId = '60000000-0000-4000-8000-000000000001';

V2Observation _obs([int elapsedMs = 2000]) => V2Observation(
  elapsedMs: elapsedMs,
  boot: 'boot-1',
  wallAt: '2026-12-26T00:10:00Z',
);

Map<String, dynamic> _assignedEventRow({
  required String eventId,
  required String assignmentId,
  required String state,
  String staffId = _staffA,
}) => {
  'event_id': eventId,
  'organization_id': _orgId,
  'assignment_id': assignmentId,
  'staff_user_id': staffId,
  'title': 'CCS General Assembly 2026',
  'starts_at': '2026-12-26T00:00:00Z',
  'ends_at': '2026-12-26T09:00:00Z',
  'state': state,
  'roster_frozen_at': '2026-12-25T21:00:00Z',
  'opened_at': '2026-12-25T22:00:00Z',
  'can_prepare': false,
  'preparation_exists': true,
};

V2AssignedEvent _assignedEvent({
  required String eventId,
  required String assignmentId,
  required String state,
  String staffId = _staffA,
}) => V2AssignedEvent.parse(
  _assignedEventRow(
    eventId: eventId,
    assignmentId: assignmentId,
    state: state,
    staffId: staffId,
  ),
  staffId,
);

Map<String, dynamic> _statusPayload(
  String prepId, {
  required String state,
  int uploadedCount = 0,
  bool sealed = false,
  String? disposition,
}) => {
  'policy_version': 2,
  'preparation_id': prepId,
  'event_state': state,
  'sync_deadline': state == 'OPEN' || state == 'DRAFT'
      ? null
      : '2026-12-27T02:00:00Z',
  'sealed': sealed,
  'uploaded_count': uploadedCount,
  'disposition': disposition,
};

Map<String, dynamic> _submitPayload(String prepId, String captureId) => {
  'policy_version': 2,
  'capture_id': captureId,
  'preparation_id': prepId,
  'received_at': '2026-12-26T10:00:00Z',
  'status': 'submitted',
  'replayed': false,
};

void _execSqlCipher(String dbPath, String key, String sql) {
  final db = sqlite3.open(dbPath);
  try {
    db.execute("PRAGMA key = \"x'$key'\";");
    db.execute(sql);
  } finally {
    db.close();
  }
}

void _installSqlCipherFenceFault(String dbPath, String key) {
  _execSqlCipher(dbPath, key, '''
    CREATE TRIGGER fail_fence_write
    BEFORE UPDATE OF capture_closed ON offline_v2_preparations
    WHEN NEW.capture_closed = 1
    BEGIN
      SELECT RAISE(ABORT, 'injected_fence_write_failure');
    END;
  ''');
}

Future<void> _seedPreparation({
  required String dbPath,
  required String legacyPath,
  required SecureValueStore secrets,
  required String staffId,
  required String eventId,
  required String assignmentId,
  required String preparationId,
  bool addQueuedClaim = true,
  bool closeCapture = false,
}) async {
  final store = await SecureAttendanceStore.open(
    databasePath: dbPath,
    legacyDatabasePath: legacyPath,
    staffUserId: staffId,
    keyStore: secrets,
  );
  try {
    final cp = OfflineCheckpoint(
      _cpId,
      'Morning Entry',
      'IN',
      DateTime.utc(2026, 12, 26, 0, 0),
      DateTime.utc(2026, 12, 26, 2, 0),
    );
    final scope = V2Scope(
      eventId: eventId,
      assignmentId: assignmentId,
      organizationId: _orgId,
      checkpoints: [cp],
    );
    final obs = _obs(1000);
    final request = store.reserveV2Request(scope, obs);
    final receipt = <String, dynamic>{
      'policy_version': 2,
      'preparation_id': preparationId,
      'request_id': request.id,
      'event_id': eventId,
      'organization_id': _orgId,
      'assignment_id': assignmentId,
      'staff_user_id': staffId,
      'event_title': 'CCS General Assembly 2026',
      'prepared_event_state': 'OPEN',
      'event_starts_at': '2026-12-26T00:00:00Z',
      'event_ends_at': '2026-12-26T09:00:00Z',
      'issued_at': '2026-12-25T23:00:00Z',
      'assignment_assigned_at': '2026-12-25T20:00:00Z',
      'roster_frozen_at': '2026-12-25T21:00:00Z',
      'replayed': false,
      'checkpoints': [cp.toJson()],
    };
    final prep = V2Preparation.parse(receipt, scope, staffId, request.id);
    store.saveV2Preparation(request, prep, V2Anchor(obs, obs, 'original'));
    if (addQueuedClaim) {
      store.createV2Claim(
        preparationId: preparationId,
        checkpointId: _cpId,
        studentId: closedAlpha ? '2024-00111' : '00000123456',
        qr: obs,
        confirmation: obs,
      );
    }
    if (closeCapture) {
      store.stopV2Capture(preparationId);
    }
  } finally {
    await store.close();
  }
}

class _ControllableSecureValues implements SecureValueStore {
  final Map<String, String> values = <String, String>{};
  bool failMarkerWrite = false;
  bool failMarkerRead = false;
  bool failMarkerDelete = false;
  Completer<void>? nextWriteGate;
  Completer<void>? nextWriteStarted;
  int markerWritesAttempted = 0;
  int markerWritesCommitted = 0;

  bool _isMarkerKey(String key) =>
      key.startsWith(V2CaptureFenceState.keyPrefix);

  @override
  Future<String?> read(String key) async {
    if (_isMarkerKey(key) && failMarkerRead) {
      throw StateError('injected_marker_read_failure');
    }
    return values[key];
  }

  @override
  Future<void> write(String key, String value) async {
    if (_isMarkerKey(key)) {
      markerWritesAttempted++;
      final started = nextWriteStarted;
      if (started != null && !started.isCompleted) {
        nextWriteStarted = null;
        started.complete();
      }
      final gate = nextWriteGate;
      if (gate != null) {
        nextWriteGate = null;
        await gate.future;
      }
      if (failMarkerWrite) {
        throw StateError('injected_marker_write_failure');
      }
      markerWritesCommitted++;
    }
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    if (_isMarkerKey(key) && failMarkerDelete) {
      throw StateError('injected_marker_delete_failure');
    }
    values.remove(key);
  }
}

class _SimpleStaffGateway implements StaffGateway {
  _SimpleStaffGateway(this.account);

  @override
  final String? account;
  @override
  Stream<String?> get authChanges => const Stream.empty();
  @override
  Future<void> signIn() async {}
  @override
  Future<void> signOut() async {}
  @override
  Future<List<StaffEvent>> events() async => const [];
  @override
  Future<List<Checkpoint>> checkpoints(String eventId) async => const [];
}

SupabaseStaffScanGateway _buildGateway({
  required String dbPath,
  required String legacyPath,
  required _ControllableSecureValues secrets,
  required CurrentStaffId currentStaffId,
  required V2RpcCall v2Rpc,
  AttendanceStoreOpener? openStoreOverride,
}) => SupabaseStaffScanGateway.test(
  currentStaffId: currentStaffId,
  currentSession: () async {
    final id = currentStaffId();
    return id == null
        ? null
        : StaffScanSession(staffUserId: id, accessToken: 'token-$id');
  },
  ingest: (_, _) async => throw UnimplementedError(),
  openStore:
      openStoreOverride ??
      (staffId) => SecureAttendanceStore.open(
        databasePath: dbPath,
        legacyDatabasePath: legacyPath,
        staffUserId: staffId,
        keyStore: secrets,
      ),
  rosterClock: () async => _obs(),
  secureValues: secrets,
  v2Rpc: v2Rpc,
);

void main() {
  group('WP-R1-06-R6: Persistence ordering, recovery & generation safety', () {
    test('R6-F01: failed marker write prevents dependent status RPC on initial call AND on retry until durable persistence succeeds; queued evidence & upload recovery remain intact', () async {
      final dir = Directory.systemTemp.createTempSync('hnu-r6-f01-');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final dbPath = path.join(dir.path, 'encrypted.db');
      final legacyPath = path.join(dir.path, 'legacy.db');
      final secrets = _ControllableSecureValues();
      var statusRpcCalls = 0;
      final uploaded = <String>[];

      await _seedPreparation(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        staffId: _staffA,
        eventId: _eventA,
        assignmentId: _assignA1,
        preparationId: _prepA1,
      );

      final gw = _buildGateway(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        currentStaffId: () => _staffA,
        v2Rpc: (op, params, _) async {
          if (op == V2Rpc.status) {
            statusRpcCalls++;
            return _statusPayload(
              params['p_preparation_id'] as String,
              state: uploaded.isEmpty ? 'SYNCING' : 'SYNCING',
              uploadedCount: uploaded.length,
            );
          }
          if (op == V2Rpc.submit) {
            final cid = params['p_capture_id'] as String;
            uploaded.add(cid);
            return _submitPayload(params['p_preparation_id'] as String, cid);
          }
          throw UnimplementedError();
        },
      );
      addTearDown(gw.close);
      await gw.openForAccount(_staffA);

      final c = gw.openV2Workspace(() => true);
      c.selectSaved(_prepA1);

      // 1. Inject marker-write failure: first checkStatus MUST fail without
      // dispatching V2Rpc.status and MUST fail capture closed.
      secrets.failMarkerWrite = true;
      await expectLater(c.checkStatus(), throwsStateError);
      expect(statusRpcCalls, 0);
      expect(c.canResume, isFalse);
      expect(c.counts!.queued, 1);

      // 2. RETRY checkStatus while marker write is STILL failing: MUST NOT
      // mistake prior in-memory uncertainty for confirmed durable persistence!
      await expectLater(c.checkStatus(), throwsStateError);
      expect(statusRpcCalls, 0);
      expect(secrets.markerWritesCommitted, 0);
      expect(c.canResume, isFalse);

      // 3. Upload recovery (sync) MUST still remain available while marker
      // storage is failing, preserving & uploading queued evidence.
      await c.sync(recoveryOnly: false);
      expect(uploaded, hasLength(1));
      expect(c.counts!.queued, 0);
      expect(c.counts!.submitted, 1);

      // 4. Storage recovers -> retry checkStatus succeeds cleanly.
      secrets.failMarkerWrite = false;
      await c.checkStatus();
      expect(c.canResume, isFalse);
      gw.releaseV2Workspace(c);
    });

    testWidgets(
      'R6-F02: initial StaffWorkspace discovery waits for delayed SQLCipher binding and writes durable marker before dispatching RPC; failed binding blocks un-markered discovery',
      (tester) async {
        final dir = Directory.systemTemp.createTempSync('hnu-r6-f02-');
        addTearDown(() {
          if (dir.existsSync()) dir.deleteSync(recursive: true);
        });
        final dbPath = path.join(dir.path, 'encrypted.db');
        final legacyPath = path.join(dir.path, 'legacy.db');
        final secrets = _ControllableSecureValues();

        await tester.runAsync(() async {
          await _seedPreparation(
            dbPath: dbPath,
            legacyPath: legacyPath,
            secrets: secrets,
            staffId: _staffA,
            eventId: _eventA,
            assignmentId: _assignA1,
            preparationId: _prepA1,
          );
        });

        // Case A: Delayed SQLCipher binding — discovery MUST wait for binding
        // AND persist durable marker BEFORE invoking list RPC.
        late final SecureAttendanceStore preOpenedStore;
        await tester.runAsync(() async {
          preOpenedStore = await SecureAttendanceStore.open(
            databasePath: dbPath,
            legacyDatabasePath: legacyPath,
            staffUserId: _staffA,
            keyStore: secrets,
          );
        });
        final openGate = Completer<void>();
        var listRpcDispatched = false;
        var markerCommittedBeforeRpc = false;

        final delayedGw = _buildGateway(
          dbPath: dbPath,
          legacyPath: legacyPath,
          secrets: secrets,
          currentStaffId: () => _staffA,
          v2Rpc: (_, _, _) async => const [],
          openStoreOverride: (_) async {
            await openGate.future;
            return preOpenedStore;
          },
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: dashTheme(Brightness.light),
            home: StaffWorkspace(
              gateway: _SimpleStaffGateway(_staffA),
              scanGateway: delayedGw,
              v2DiscoveryFactory: (owner, current) => V2Discovery(
                owner: owner,
                available: current,
                session: () async => const StaffScanSession(
                  staffUserId: _staffA,
                  accessToken: 'token',
                ),
                rpc: (name, _, _) async {
                  if (name == 'list_assigned_events_v2') {
                    listRpcDispatched = true;
                    markerCommittedBeforeRpc =
                        secrets.markerWritesCommitted > 0 &&
                        secrets.values[V2CaptureFenceState.storageKeyFor(
                              _staffA,
                            )] !=
                            null;
                    return {
                      'policy_version': 2,
                      'total_count': 1,
                      'limit': 100,
                      'offset': 0,
                      'items': [
                        _assignedEventRow(
                          eventId: _eventA,
                          assignmentId: _assignA1,
                          state: 'OPEN',
                        ),
                      ],
                    };
                  }
                  return const [];
                },
              ),
            ),
          ),
        );
        await tester.pump();

        // While SQLCipher binding is still pending, discovery RPC MUST NOT
        // have been dispatched!
        expect(listRpcDispatched, isFalse);

        // Release binding gate and let async I/O finish.
        await tester.runAsync(() async {
          openGate.complete();
          await Future<void>.delayed(const Duration(milliseconds: 100));
        });
        await tester.pumpAndSettle();

        expect(listRpcDispatched, isTrue);
        expect(markerCommittedBeforeRpc, isTrue);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.runAsync(delayedGw.close);

        // Case B: Failed SQLCipher binding — discovery MUST NOT dispatch!
        var failedBindingListCalls = 0;
        final failingGw = _buildGateway(
          dbPath: dbPath,
          legacyPath: legacyPath,
          secrets: secrets,
          currentStaffId: () => _staffA,
          v2Rpc: (_, _, _) async => const [],
          openStoreOverride: (_) async =>
              throw StateError('injected_store_open_failure'),
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: dashTheme(Brightness.light),
            home: StaffWorkspace(
              gateway: _SimpleStaffGateway(_staffA),
              scanGateway: failingGw,
              v2DiscoveryFactory: (owner, current) => V2Discovery(
                owner: owner,
                available: current,
                session: () async => const StaffScanSession(
                  staffUserId: _staffA,
                  accessToken: 'token',
                ),
                rpc: (name, _, _) async {
                  if (name == 'list_assigned_events_v2') {
                    failedBindingListCalls++;
                  }
                  return const [];
                },
              ),
            ),
          ),
        );
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        });
        await tester.pumpAndSettle();

        expect(failedBindingListCalls, 0);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.runAsync(failingGw.close);
      },
    );

    test('R6-F03: checking a closed preparation still creates an event-wide durable marker when another preparation for the same event remains capturable, while preserving 42501 isolation', () async {
      final dir = Directory.systemTemp.createTempSync('hnu-r6-f03-');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final dbPath = path.join(dir.path, 'encrypted.db');
      final legacyPath = path.join(dir.path, 'legacy.db');
      final secrets = _ControllableSecureValues();
      var statusCalls = 0;
      var return42501 = false;

      // Seed TWO preparations for the SAME event:
      // _prepA1 is already capture_closed = 1, _prepA2 is still capturable!
      await _seedPreparation(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        staffId: _staffA,
        eventId: _eventA,
        assignmentId: _assignA1,
        preparationId: _prepA1,
        closeCapture: true,
      );
      await _seedPreparation(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        staffId: _staffA,
        eventId: _eventA,
        assignmentId: _assignA2,
        preparationId: _prepA2,
        addQueuedClaim: false,
        closeCapture: false,
      );
      final dbKey = secrets.values[SecureAttendanceStore.encryptionKeyName]!;
      _installSqlCipherFenceFault(dbPath, dbKey);

      final gw1 = _buildGateway(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        currentStaffId: () => _staffA,
        v2Rpc: (op, params, _) async {
          if (op == V2Rpc.status) {
            statusCalls++;
            if (return42501) {
              throw const PostgrestException(
                message: 'Old preparation revoked',
                code: '42501',
              );
            }
            return _statusPayload(
              params['p_preparation_id'] as String,
              state: 'SYNCING',
            );
          }
          throw UnimplementedError();
        },
      );
      await gw1.openForAccount(_staffA);

      final c1 = gw1.openV2Workspace(() => true);
      c1.selectSaved(_prepA1); // Closed preparation!

      // 1. Marker write fails -> even though _prepA1 is closed, _prepA2 for
      // the SAME event is capturable, so checkStatus MUST fail without RPC!
      secrets.failMarkerWrite = true;
      await expectLater(c1.checkStatus(), throwsStateError);
      expect(statusCalls, 0);

      // 2. Marker write succeeds, _prepA1 receives 42501 -> _prepA2 (valid
      // replacement assignment for same event) MUST remain permitted!
      secrets.failMarkerWrite = false;
      return42501 = true;
      await expectLater(
        c1.checkStatus(),
        throwsA(
          isA<PostgrestException>().having((e) => e.code, 'code', '42501'),
        ),
      );
      expect(statusCalls, 1);
      expect(gw1.fencedV2EventsForCurrentAccount(), isEmpty);

      // 3. _prepA1 receives terminal SYNCING while SQLCipher capture_closed
      // write is faulted -> durable marker protects _prepA2 across restart!
      return42501 = false;
      await c1.checkStatus();
      expect(statusCalls, 2);
      c1.selectSaved(_prepA2);
      expect(c1.canResume, isFalse);
      gw1.releaseV2Workspace(c1);
      await gw1.close();

      // Reopen fresh gateway -> _prepA2 remains blocked across restart!
      final gw2 = _buildGateway(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        currentStaffId: () => _staffA,
        v2Rpc: (_, _, _) async => throw UnimplementedError(),
      );
      addTearDown(gw2.close);
      await gw2.openForAccount(_staffA);
      final c2 = gw2.openV2Workspace(() => true);
      c2.selectSaved(_prepA2);
      expect(c2.canResume, isFalse);
      expect(() => c2.resume(), throwsStateError);
      gw2.releaseV2Workspace(c2);
    });

    test('R6-F04: overlapping concurrent marker/status operations serialize behind the pending durable write and propagate failure without advancing', () async {
      final dir = Directory.systemTemp.createTempSync('hnu-r6-f04-');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final dbPath = path.join(dir.path, 'encrypted.db');
      final legacyPath = path.join(dir.path, 'legacy.db');
      final secrets = _ControllableSecureValues();

      await _seedPreparation(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        staffId: _staffA,
        eventId: _eventA,
        assignmentId: _assignA1,
        preparationId: _prepA1,
      );

      final gw = _buildGateway(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        currentStaffId: () => _staffA,
        v2Rpc: (_, _, _) async => _statusPayload(_prepA1, state: 'OPEN'),
      );
      addTearDown(gw.close);
      await gw.openForAccount(_staffA);

      // 1. Overlapping success case: Op 1 starts a gated write; Op 2 starts
      // while Op 1's write is still pending and MUST NOT resolve early!
      final writeGate = Completer<void>();
      final writeStarted = Completer<void>();
      secrets.nextWriteGate = writeGate;
      secrets.nextWriteStarted = writeStarted;

      var op1Done = false;
      var op2Done = false;
      final op1 = gw.beginV2Reconciliation([_eventA]).then((_) {
        op1Done = true;
      });
      await writeStarted.future;

      final op2 = gw.beginV2Reconciliation([_eventA]).then((_) {
        op2Done = true;
      });
      await Future<void>.delayed(Duration.zero);
      expect(op1Done, isFalse);
      expect(op2Done, isFalse);
      expect(secrets.markerWritesCommitted, 0);

      writeGate.complete();
      await Future.wait([op1, op2]);
      expect(op1Done, isTrue);
      expect(op2Done, isTrue);
      expect(secrets.markerWritesCommitted, 1);

      // 2. Overlapping failure case on a second event: Op 1's write fails ->
      // Op 2 MUST NOT silently advance without confirmed durable persistence!
      final failGate = Completer<void>();
      final failStarted = Completer<void>();
      secrets.failMarkerWrite = true;
      secrets.nextWriteGate = failGate;
      secrets.nextWriteStarted = failStarted;

      final f1 = gw.beginV2Reconciliation([_eventB]);
      await failStarted.future;
      final f2 = gw.beginV2Reconciliation([_eventB]);

      failGate.complete();
      await expectLater(f1, throwsStateError);
      await expectLater(f2, throwsStateError);
    });

    test('R6-F05: after durable marker-read failure, an unrelated OPEN response cannot erase previously persisted terminal knowledge', () async {
      final dir = Directory.systemTemp.createTempSync('hnu-r6-f05-');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final dbPath = path.join(dir.path, 'encrypted.db');
      final legacyPath = path.join(dir.path, 'legacy.db');
      final secrets = _ControllableSecureValues();

      // Seed two events: _eventA (has persisted terminal marker) and _eventB (OPEN).
      await _seedPreparation(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        staffId: _staffA,
        eventId: _eventA,
        assignmentId: _assignA1,
        preparationId: _prepA1,
      );
      await _seedPreparation(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        staffId: _staffA,
        eventId: _eventB,
        assignmentId: _assignB1,
        preparationId: _prepB1,
        addQueuedClaim: false,
      );

      // Pre-populate durable terminal marker for _eventA in SecureValueStore.
      final preExisting = V2CaptureFenceState(_staffA)
        ..confirmedTerminalEvents.add(_eventA)
        ..uncertainEvents.add(_eventA);
      secrets.values[V2CaptureFenceState.storageKeyFor(_staffA)] = preExisting
          .toJson();

      // 1. Open gateway while marker read fails -> unrecoveredDurableState!
      secrets.failMarkerRead = true;
      final gw1 = _buildGateway(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        currentStaffId: () => _staffA,
        v2Rpc: (op, params, _) async {
          if (op == V2Rpc.status && params['p_preparation_id'] == _prepB1) {
            return _statusPayload(_prepB1, state: 'OPEN');
          }
          throw UnimplementedError();
        },
      );
      await gw1.openForAccount(_staffA);
      expect(gw1.isCurrentAccountCaptureUncertain, isTrue);

      // Unrelated OPEN discovery while read is still failing MUST NOT erase
      // _eventA's persisted terminal marker!
      final ok = await gw1.observeV2DiscoveryAsync([
        _assignedEvent(
          eventId: _eventB,
          assignmentId: _assignB1,
          state: 'OPEN',
        ),
      ]);
      expect(ok, isFalse);
      expect(
        secrets.values[V2CaptureFenceState.storageKeyFor(_staffA)],
        contains(_eventA),
      );

      // Now allow marker read to succeed -> unrelated OPEN status on _eventB
      // recovers & merges _eventA's persisted terminal marker and NEVER
      // erases _eventA!
      secrets.failMarkerRead = false;
      final c1 = gw1.openV2Workspace(() => true);
      c1.selectSaved(_prepB1);
      await c1.checkStatus();
      // _eventA was recovered and fenced!
      expect(c1.isEventConfirmedTerminal(_eventA), isTrue);
      gw1.releaseV2Workspace(c1);
      await gw1.close();

      // 2. Recreate gateway -> _eventA terminal protection remains effective!
      final gw2 = _buildGateway(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        currentStaffId: () => _staffA,
        v2Rpc: (_, _, _) async => throw UnimplementedError(),
      );
      addTearDown(gw2.close);
      await gw2.openForAccount(_staffA);
      final c2 = gw2.openV2Workspace(() => true);
      c2.selectSaved(_prepA1);
      expect(c2.canResume, isFalse);
      expect(() => c2.resume(), throwsStateError);
      gw2.releaseV2Workspace(c2);
    });

    test('R6-F06: delayed secure-storage write from old A generation cannot overwrite newer terminal knowledge after A -> B -> A transition', () async {
      final dir = Directory.systemTemp.createTempSync('hnu-r6-f06-');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final dbPath = path.join(dir.path, 'encrypted.db');
      final legacyPath = path.join(dir.path, 'legacy.db');
      final secrets = _ControllableSecureValues();

      await _seedPreparation(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        staffId: _staffA,
        eventId: _eventA,
        assignmentId: _assignA1,
        preparationId: _prepA1,
      );
      await _seedPreparation(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        staffId: _staffB,
        eventId: _eventA,
        assignmentId: _assignB1,
        preparationId: _prepB1,
        addQueuedClaim: false,
      );
      final dbKey = secrets.values[SecureAttendanceStore.encryptionKeyName]!;
      _installSqlCipherFenceFault(dbPath, dbKey);

      String? activeAccount = _staffA;
      final gw = _buildGateway(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        currentStaffId: () => activeAccount,
        v2Rpc: (_, _, _) async => throw UnimplementedError(),
      );
      addTearDown(gw.close);

      // Generation 1 (Account A): start a delayed marker write for _eventB
      // (non-terminal uncertainty) and hold it in flight.
      await gw.openForAccount(_staffA);
      final gen1Gate = Completer<void>();
      final gen1Started = Completer<void>();
      secrets.nextWriteGate = gen1Gate;
      secrets.nextWriteStarted = gen1Started;

      final gen1Future = gw.beginV2Reconciliation([_eventB]);
      await gen1Started.future;

      // Switch A -> B -> A while Gen 1's write is still in flight!
      activeAccount = _staffB;
      await gw.openForAccount(_staffB);
      // Account B is completely unaffected by Account A's delayed write.
      final cB = gw.openV2Workspace(() => true);
      cB.selectSaved(_prepB1);
      expect(cB.canResume, isTrue);
      gw.releaseV2Workspace(cB);

      // Switch back to Account A (Generation 3): openForAccount serializes
      // cleanly behind Gen 1's in-flight write in _markerQueueByOwner[_staffA].
      activeAccount = _staffA;
      final reopenA = gw.openForAccount(_staffA);

      // Release Gen 1's delayed write -> Gen 1 rejects with StateError, and
      // Gen 3 completes opening and persists newer terminal knowledge for _eventA!
      gen1Gate.complete();
      await expectLater(gen1Future, throwsStateError);
      await reopenA;

      final sqlOk = await gw.observeV2DiscoveryAsync([
        _assignedEvent(
          eventId: _eventA,
          assignmentId: _assignA1,
          state: 'SYNCING',
        ),
      ]);
      expect(sqlOk, isFalse);

      // Verify final durable state in SecureValueStore retains Gen 3's
      // confirmed terminal knowledge for _eventA!
      final raw = secrets.values[V2CaptureFenceState.storageKeyFor(_staffA)];
      expect(raw, isNotNull);
      final parsed = V2CaptureFenceState.fromJson(_staffA, raw!);
      expect(parsed.confirmedTerminalEvents, contains(_eventA));

      final cA = gw.openV2Workspace(() => true);
      cA.selectSaved(_prepA1);
      expect(cA.canResume, isFalse);
      expect(() => cA.resume(), throwsStateError);
      gw.releaseV2Workspace(cA);
    });
  });
}
