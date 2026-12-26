import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hnu_dash_mobile/development_scan_policy.dart';
import 'package:hnu_dash_mobile/entry_v2.dart';
import 'package:hnu_dash_mobile/offline_capture.dart';
import 'package:hnu_dash_mobile/offline_v2.dart';
import 'package:hnu_dash_mobile/offline_v2_gateway.dart';
import 'package:hnu_dash_mobile/scan_ingestion.dart';
import 'package:hnu_dash_mobile/secure_attendance_store.dart';
import 'package:hnu_dash_mobile/secure_value_store.dart';
import 'package:path/path.dart' as path;
import 'package:sqlite3/sqlite3.dart';

const _staffA = '10000000-0000-4000-8000-000000000001';
const _staffB = '10000000-0000-4000-8000-000000000002';
const _orgId = '20000000-0000-4000-8000-000000000001';
const _eventX = '30000000-0000-4000-8000-000000000001';
const _eventY = '30000000-0000-4000-8000-000000000002';
const _assignX = '40000000-0000-4000-8000-000000000001';
const _assignY = '40000000-0000-4000-8000-000000000002';
const _assignStaffB = '40000000-0000-4000-8000-000000000003';
const _prepX = '50000000-0000-4000-8000-000000000001';
const _prepY = '50000000-0000-4000-8000-000000000002';
const _prepStaffB = '50000000-0000-4000-8000-000000000003';
const _cpId = '60000000-0000-4000-8000-000000000001';

V2Observation _obs([int elapsedMs = 2000]) => V2Observation(
  elapsedMs: elapsedMs,
  boot: 'boot-1',
  wallAt: '2026-12-26T00:10:00Z',
);

V2AssignedEvent _assignedEvent({
  required String eventId,
  required String assignmentId,
  required String state,
  String staffId = _staffA,
}) => V2AssignedEvent.parse({
  'event_id': eventId,
  'organization_id': _orgId,
  'assignment_id': assignmentId,
  'staff_user_id': staffId,
  'title': 'CCS General Assembly 2026',
  'starts_at': '2026-12-26T00:00:00Z',
  'ends_at': '2026-12-26T09:00:00Z',
  'state': state,
  'roster_frozen_at': '2026-12-25T21:00:00Z',
  'opened_at': state == 'DRAFT' ? null : '2026-12-25T22:00:00Z',
  'can_prepare': false,
  'preparation_exists': true,
}, staffId);

Map<String, dynamic> _statusPayload(
  String prepId, {
  required String state,
  int uploadedCount = 0,
}) => {
  'policy_version': 2,
  'preparation_id': prepId,
  'event_state': state,
  'sync_deadline': state == 'OPEN' || state == 'DRAFT'
      ? null
      : '2026-12-27T02:00:00Z',
  'sealed': false,
  'uploaded_count': uploadedCount,
  'disposition': null,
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

Future<void> _seedPreparation({
  required String dbPath,
  required String legacyPath,
  required SecureValueStore secrets,
  required String staffId,
  required String eventId,
  required String assignmentId,
  required String preparationId,
  bool addQueuedClaim = true,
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
  } finally {
    await store.close();
  }
}

class _MemorySecrets implements SecureValueStore {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }
}

SupabaseStaffScanGateway _buildGateway({
  required String dbPath,
  required String legacyPath,
  required _MemorySecrets secrets,
  required CurrentStaffId currentStaffId,
  required V2RpcCall v2Rpc,
}) => SupabaseStaffScanGateway.test(
  currentStaffId: currentStaffId,
  currentSession: () async {
    final id = currentStaffId();
    return id == null
        ? null
        : StaffScanSession(staffUserId: id, accessToken: 'token-$id');
  },
  ingest: (_, _) async => throw UnimplementedError(),
  openStore: (staffId) => SecureAttendanceStore.open(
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
  group('WP-R1-06-R9: Durable protection across failed reconciliation (B01) & status cancellation (B02)', () {
    test('R9-B01: contradictory DRAFT response for Y with SQLCipher closure-write failure retains durable uncertainty through rollback and fresh gateway/SQLCipher reopen, while X is released and upload recovery works', () async {
      final dir = Directory.systemTemp.createTempSync('hnu-r9-b01-');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final dbPath = path.join(dir.path, 'encrypted.db');
      final legacyPath = path.join(dir.path, 'legacy.db');
      final secrets = _MemorySecrets();
      final uploaded = <String>[];

      await _seedPreparation(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        staffId: _staffA,
        eventId: _eventX,
        assignmentId: _assignX,
        preparationId: _prepX,
      );
      await _seedPreparation(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        staffId: _staffA,
        eventId: _eventY,
        assignmentId: _assignY,
        preparationId: _prepY,
      );
      final dbKey = secrets.values[SecureAttendanceStore.encryptionKeyName]!;
      // Inject SQLCipher failure while persisting Y's capture closure.
      _execSqlCipher(dbPath, dbKey, '''
          CREATE TRIGGER fail_y_closure
          BEFORE UPDATE OF capture_closed ON offline_v2_preparations
          WHEN OLD.preparation_id = '$_prepY' AND NEW.capture_closed = 1
          BEGIN
            SELECT RAISE(ABORT, 'injected_y_closure_failure');
          END;
        ''');

      Future<dynamic> rpc(
        V2Rpc op,
        Map<String, dynamic> params,
        String token,
      ) async {
        if (op == V2Rpc.status) {
          return _statusPayload(
            params['p_preparation_id'] as String,
            state: 'SYNCING',
            uploadedCount: uploaded.length,
          );
        }
        if (op == V2Rpc.submit) {
          final cid = params['p_capture_id'] as String;
          uploaded.add(cid);
          return _submitPayload(params['p_preparation_id'] as String, cid);
        }
        throw UnimplementedError();
      }

      final key = V2CaptureFenceState.storageKeyFor(_staffA);
      final gw1 = _buildGateway(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        currentStaffId: () => _staffA,
        v2Rpc: rpc,
      );
      await gw1.openForAccount(_staffA);

      final c1 = gw1.openV2Workspace(() => true);
      // 1. Acquire reconciliation protection for both X and Y.
      final lease = await c1.beginDiscoveryReconciliation([_eventX, _eventY]);

      // 2. Successfully reconcile X (OPEN).
      await c1.observeAssignmentAsync(
        _assignedEvent(eventId: _eventX, assignmentId: _assignX, state: 'OPEN'),
        lease: lease,
      );

      // 3. Return contradictory non-terminal DRAFT for Y (previously OPEN) ->
      // SQLCipher closure write fails!
      await expectLater(
        c1.observeAssignmentAsync(
          _assignedEvent(
            eventId: _eventY,
            assignmentId: _assignY,
            state: 'DRAFT',
          ),
          lease: lease,
        ),
        throwsA(isA<SqliteException>()),
      );

      // 4. Trigger reconciliation rollback -> MUST NOT remove Y's protection
      // or delete Y's durable marker!
      await c1.rollbackDiscoveryReconciliation(lease);

      c1.selectSaved(_prepX);
      expect(c1.canResume, isTrue);

      c1.selectSaved(_prepY);
      expect(c1.canResume, isFalse);
      expect(() => c1.resume(), throwsStateError);
      expect(secrets.values[key], isNotNull);
      expect(secrets.values[key], contains(_eventY));
      expect(c1.counts!.queued, 1);

      gw1.releaseV2Workspace(c1);
      await gw1.close();

      // 5. Reopen fresh gateway & SQLCipher store -> Y MUST remain blocked!
      final gw2 = _buildGateway(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        currentStaffId: () => _staffA,
        v2Rpc: rpc,
      );
      await gw2.openForAccount(_staffA);
      final c2 = gw2.openV2Workspace(() => true);
      c2.selectSaved(_prepY);
      expect(c2.canResume, isFalse);
      expect(() => c2.resume(), throwsStateError);
      expect(c2.counts!.queued, 1);

      // 6. Upload recovery remains functional while Y is blocked!
      await c2.sync(recoveryOnly: false);
      expect(uploaded, hasLength(1));
      expect(c2.counts!.queued, 0);
      expect(c2.counts!.submitted, 1);
      gw2.releaseV2Workspace(c2);
      await gw2.close();
    });

    test('R9-B02: suspending controller while status RPC is pending preserves durable uncertainty even when delayed SYNCING response arrives, blocks capture across fresh reopen, allows replacement recovery & upload recovery, and preserves active-owner/account isolation', () async {
      final dir = Directory.systemTemp.createTempSync('hnu-r9-b02-');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final dbPath = path.join(dir.path, 'encrypted.db');
      final legacyPath = path.join(dir.path, 'legacy.db');
      final secrets = _MemorySecrets();
      final uploaded = <String>[];

      await _seedPreparation(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        staffId: _staffA,
        eventId: _eventX,
        assignmentId: _assignX,
        preparationId: _prepX,
      );
      await _seedPreparation(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        staffId: _staffB,
        eventId: _eventX,
        assignmentId: _assignStaffB,
        preparationId: _prepStaffB,
        addQueuedClaim: false,
      );

      final statusStarted = Completer<void>();
      final statusGate = Completer<void>();
      var statusState = 'SYNCING';

      Future<dynamic> rpc(
        V2Rpc op,
        Map<String, dynamic> params,
        String token,
      ) async {
        if (op == V2Rpc.status) {
          if (!statusStarted.isCompleted) statusStarted.complete();
          if (!statusGate.isCompleted) await statusGate.future;
          return _statusPayload(
            params['p_preparation_id'] as String,
            state: statusState,
            uploadedCount: uploaded.length,
          );
        }
        if (op == V2Rpc.submit) {
          final cid = params['p_capture_id'] as String;
          uploaded.add(cid);
          return _submitPayload(params['p_preparation_id'] as String, cid);
        }
        throw UnimplementedError();
      }

      final key = V2CaptureFenceState.storageKeyFor(_staffA);
      final gw1 = _buildGateway(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        currentStaffId: () => _staffA,
        v2Rpc: rpc,
      );
      await gw1.openForAccount(_staffA);

      final c1 = gw1.openV2Workspace(() => true);
      c1.selectSaved(_prepX);

      // 1. Start status operation and confirm write-ahead marker is durable.
      final statusFuture = c1.checkStatus();
      await statusStarted.future;
      expect(secrets.values[key], isNotNull);
      expect(secrets.values[key], contains(_eventX));

      // 2. Suspend controller while status RPC is pending.
      c1.suspend();

      // 3. Complete delayed RPC with valid SYNCING response.
      statusGate.complete();
      await expectLater(statusFuture, throwsStateError);

      // 4. Stale RPC did not mutate invalidated state, AND unresolved
      // uncertainty MUST remain protected (no unsafe rollback!).
      expect(gw1.uncertainV2EventsForCurrentAccount(), contains(_eventX));
      expect(secrets.values[key], isNotNull);
      expect(secrets.values[key], contains(_eventX));
      expect(c1.canResume, isFalse);
      expect(() => c1.resume(), throwsStateError);
      expect(c1.counts!.queued, 1);

      gw1.releaseV2Workspace(c1);
      await gw1.close();

      // 5. Reopen fresh gateway & SQLCipher store -> capture MUST remain
      // blocked!
      String? activeAccount = _staffA;
      final gw2 = _buildGateway(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        currentStaffId: () => activeAccount,
        v2Rpc: rpc,
      );
      addTearDown(gw2.close);
      await gw2.openForAccount(_staffA);

      expect(gw2.uncertainV2EventsForCurrentAccount(), contains(_eventX));
      final c2 = gw2.openV2Workspace(() => true);
      c2.selectSaved(_prepX);
      expect(c2.canResume, isFalse);
      expect(() => c2.resume(), throwsStateError);

      // 6. Upload recovery remains functional while capture is blocked!
      await c2.sync(recoveryOnly: false);
      expect(uploaded, hasLength(1));
      expect(c2.counts!.queued, 0);
      expect(c2.counts!.submitted, 1);
      gw2.releaseV2Workspace(c2);

      // 7. Account switch has zero cross-account leakage!
      activeAccount = _staffB;
      await gw2.openForAccount(_staffB);
      expect(gw2.uncertainV2EventsForCurrentAccount(), isEmpty);
      final cB = gw2.openV2Workspace(() => true);
      cB.selectSaved(_prepStaffB);
      expect(cB.canResume, isTrue);
      gw2.releaseV2Workspace(cB);
    });

    test('R9 Combined: cancellation with another active owner vs cancellation with no other active owner, repeated idempotent cancellation, and authoritative recovery on replacement controller', () async {
      final dir = Directory.systemTemp.createTempSync('hnu-r9-combined-');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final dbPath = path.join(dir.path, 'encrypted.db');
      final legacyPath = path.join(dir.path, 'legacy.db');
      final secrets = _MemorySecrets();

      await _seedPreparation(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        staffId: _staffA,
        eventId: _eventX,
        assignmentId: _assignX,
        preparationId: _prepX,
      );

      Future<dynamic> openRpc(
        V2Rpc op,
        Map<String, dynamic> params,
        String token,
      ) async =>
          _statusPayload(params['p_preparation_id'] as String, state: 'OPEN');

      final key = V2CaptureFenceState.storageKeyFor(_staffA);
      final gw = _buildGateway(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        currentStaffId: () => _staffA,
        v2Rpc: openRpc,
      );
      addTearDown(gw.close);
      await gw.openForAccount(_staffA);

      // Case 1: Operation A cancelled while Operation B still actively owns X.
      final leaseA = await gw.beginV2Reconciliation([_eventX]);
      final leaseB = await gw.beginV2Reconciliation([_eventX]);
      await gw.cancelV2Reconciliation(leaseA);
      await gw.cancelV2Reconciliation(leaseA); // Idempotent!

      // Replacement controller reconciles OPEN while B is still active ->
      // B's active lease keeps X protected!
      final c1 = gw.openV2Workspace(() => true);
      c1.selectSaved(_prepX);
      await c1.checkStatus();
      expect(c1.canResume, isFalse);
      expect(secrets.values[key], contains(_eventX));
      gw.releaseV2Workspace(c1);

      // Case 2: Now B is ALSO cancelled (no other active owner remains) ->
      // unresolved durable uncertainty STILL survives!
      await gw.cancelV2Reconciliation(leaseB);
      await gw.cancelV2Reconciliation(leaseB); // Idempotent!
      expect(gw.uncertainV2EventsForCurrentAccount(), contains(_eventX));
      expect(secrets.values[key], contains(_eventX));

      final c2 = gw.openV2Workspace(() => true);
      c2.selectSaved(_prepX);
      expect(c2.canResume, isFalse);

      // Replacement controller now succeeds with authoritative OPEN ->
      // X is safely released and marker cleared!
      await c2.checkStatus();
      expect(c2.canResume, isTrue);
      expect(secrets.values[key], isNull);
      gw.releaseV2Workspace(c2);
    });
  });
}
