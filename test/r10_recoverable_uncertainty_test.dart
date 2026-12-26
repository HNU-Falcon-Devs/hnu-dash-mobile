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
import 'package:supabase_flutter/supabase_flutter.dart';

const _staffA = '10000000-0000-4000-8000-000000000001';
const _staffB = '10000000-0000-4000-8000-000000000002';
const _orgId = '20000000-0000-4000-8000-000000000001';
const _eventA = '30000000-0000-4000-8000-000000000001';
const _eventB = '30000000-0000-4000-8000-000000000002';
const _assignA1 = '40000000-0000-4000-8000-000000000001';
const _assignA2 = '40000000-0000-4000-8000-000000000002';
const _assignB1 = '40000000-0000-4000-8000-000000000003';
const _assignStaffB = '40000000-0000-4000-8000-000000000004';
const _prepA1 = '50000000-0000-4000-8000-000000000001';
const _prepA2 = '50000000-0000-4000-8000-000000000002';
const _prepB1 = '50000000-0000-4000-8000-000000000003';
const _prepStaffB = '50000000-0000-4000-8000-000000000004';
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

void _installServerStateWriteFault(String dbPath, String key, String prepId) {
  _execSqlCipher(dbPath, key, '''
    CREATE TRIGGER fail_server_state_write
    BEFORE UPDATE OF server_state ON offline_v2_preparations
    WHEN OLD.preparation_id = '$prepId'
    BEGIN
      SELECT RAISE(ABORT, 'injected_temp_server_state_failure');
    END;
  ''');
}

void _removeServerStateWriteFault(String dbPath, String key) {
  _execSqlCipher(
    dbPath,
    key,
    'DROP TRIGGER IF EXISTS fail_server_state_write;',
  );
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
  Completer<void>? nextWriteGate;
  Completer<void>? nextWriteStarted;

  bool _isMarkerKey(String key) =>
      key.startsWith(V2CaptureFenceState.keyPrefix);

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async {
    if (_isMarkerKey(key)) {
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
    }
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
  group('WP-R1-06-R10: Recoverable OPEN uncertainty vs permanent restriction', () {
    test('Path A (R10-01/03/04/09): temporary gateway OPEN server_state write failure creates recoverable uncertainty that survives restart and restores capture after authoritative OPEN recovery without permanently closing the preparation', () async {
      final dir = Directory.systemTemp.createTempSync('hnu-r10-pathA-');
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
        eventId: _eventA,
        assignmentId: _assignA1,
        preparationId: _prepA1,
      );
      final dbKey = secrets.values[SecureAttendanceStore.encryptionKeyName]!;
      _installServerStateWriteFault(dbPath, dbKey, _prepA1);

      final key = V2CaptureFenceState.storageKeyFor(_staffA);
      final gw1 = _buildGateway(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        currentStaffId: () => _staffA,
        v2Rpc: (_, _, _) async => throw UnimplementedError(),
      );
      await gw1.openForAccount(_staffA);

      // Acquire reconciliation protection & hit temporary server_state write failure on OPEN.
      final lease = await gw1.beginV2Reconciliation([_eventA]);
      final ok = await gw1.observeV2DiscoveryAsync([
        _assignedEvent(
          eventId: _eventA,
          assignmentId: _assignA1,
          state: 'OPEN',
        ),
      ], lease: lease);
      expect(ok, isFalse);
      await gw1.cancelV2Reconciliation(lease);

      // Capture remains blocked while unresolved; durable marker present;
      // SQLCipher row is NOT closed; queued evidence intact.
      expect(gw1.uncertainV2EventsForCurrentAccount(), contains(_eventA));
      expect(secrets.values[key], isNotNull);
      expect(secrets.values[key], contains(_eventA));
      final c1 = gw1.openV2Workspace(() => true);
      c1.selectSaved(_prepA1);
      expect(c1.canResume, isFalse);
      expect(() => c1.resume(), throwsStateError);
      expect(c1.selected!.canCapture, isTrue);
      expect(c1.counts!.queued, 1);
      gw1.releaseV2Workspace(c1);
      await gw1.close();

      // Remove temporary SQLCipher fault and reopen with fresh gateway & store.
      _removeServerStateWriteFault(dbPath, dbKey);
      final gw2 = _buildGateway(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        currentStaffId: () => _staffA,
        v2Rpc: (_, _, _) async => throw UnimplementedError(),
      );
      addTearDown(gw2.close);
      await gw2.openForAccount(_staffA);

      // Unresolved uncertainty survives restart AND preparation was NOT
      // permanently closed in SQLCipher during open-time reconciliation!
      expect(gw2.uncertainV2EventsForCurrentAccount(), contains(_eventA));
      expect(gw2.readV2Preparations().single.saved.canCapture, isTrue);
      final c2 = gw2.openV2Workspace(() => true);
      c2.selectSaved(_prepA1);
      expect(c2.canResume, isFalse);
      expect(c2.counts!.queued, 1);
      gw2.releaseV2Workspace(c2);

      // Successful authoritative OPEN reconciliation restores eligibility!
      final lease2 = await gw2.beginV2Reconciliation([_eventA]);
      final recovered = await gw2.observeV2DiscoveryAsync([
        _assignedEvent(
          eventId: _eventA,
          assignmentId: _assignA1,
          state: 'OPEN',
        ),
      ], lease: lease2);
      expect(recovered, isTrue);
      expect(gw2.uncertainV2EventsForCurrentAccount(), isEmpty);
      expect(secrets.values[key], isNull);

      final c3 = gw2.openV2Workspace(() => true);
      c3.selectSaved(_prepA1);
      expect(c3.selected!.canCapture, isTrue);
      expect(c3.canResume, isTrue);
      expect(c3.counts!.queued, 1);
      gw2.releaseV2Workspace(c3);
    });

    test('Path B (R10-02/03/04/09/10): temporary controller OPEN server_state write failure survives cancellation & restart, restores capture on authoritative OPEN, and keeps upload recovery functional', () async {
      final dir = Directory.systemTemp.createTempSync('hnu-r10-pathB-');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final dbPath = path.join(dir.path, 'encrypted.db');
      final legacyPath = path.join(dir.path, 'legacy.db');
      final secrets = _MemorySecrets();
      final uploaded = <String>[];
      var serverState = 'OPEN';

      await _seedPreparation(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        staffId: _staffA,
        eventId: _eventA,
        assignmentId: _assignA1,
        preparationId: _prepA1,
      );
      final dbKey = secrets.values[SecureAttendanceStore.encryptionKeyName]!;
      _installServerStateWriteFault(dbPath, dbKey, _prepA1);

      Future<dynamic> rpc(
        V2Rpc op,
        Map<String, dynamic> params,
        String token,
      ) async {
        if (op == V2Rpc.status) {
          return _statusPayload(
            params['p_preparation_id'] as String,
            state: serverState,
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
      c1.selectSaved(_prepA1);
      final lease = await c1.beginDiscoveryReconciliation([_eventA]);
      await expectLater(
        c1.observeAssignmentAsync(
          _assignedEvent(
            eventId: _eventA,
            assignmentId: _assignA1,
            state: 'OPEN',
          ),
          lease: lease,
        ),
        throwsA(isA<SqliteException>()),
      );
      // Repeated cancellation is idempotent and does not clear uncertainty.
      await c1.cancelDiscoveryReconciliation(lease);
      await c1.cancelDiscoveryReconciliation(lease);

      expect(c1.canResume, isFalse);
      expect(c1.selected!.canCapture, isTrue);
      expect(secrets.values[key], contains(_eventA));
      gw1.releaseV2Workspace(c1);
      await gw1.close();

      // Remove temporary fault & reopen fresh gateway + SQLCipher store.
      _removeServerStateWriteFault(dbPath, dbKey);
      final gw2 = _buildGateway(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        currentStaffId: () => _staffA,
        v2Rpc: rpc,
      );
      addTearDown(gw2.close);
      await gw2.openForAccount(_staffA);

      final c2 = gw2.openV2Workspace(() => true);
      c2.selectSaved(_prepA1);
      expect(c2.canResume, isFalse);
      expect(c2.selected!.canCapture, isTrue);
      expect(c2.counts!.queued, 1);

      // Authoritative OPEN reconciliation through controller restores capture!
      await c2.checkStatus();
      expect(c2.selected!.canCapture, isTrue);
      expect(c2.canResume, isTrue);
      expect(secrets.values[key], isNull);
      expect(c2.counts!.queued, 1);

      // Upload recovery remains functional when event later transitions to SYNCING.
      serverState = 'SYNCING';
      await c2.sync(recoveryOnly: false);
      expect(uploaded, hasLength(1));
      expect(c2.counts!.queued, 0);
      expect(c2.counts!.submitted, 1);
      gw2.releaseV2Workspace(c2);
    });

    test('R10-05/06/07/08: OPEN recovery respects another active owner, never overrides confirmed terminal event, preserves 42501 preparation isolation, and isolates A -> B -> A account transitions', () async {
      final dir = Directory.systemTemp.createTempSync('hnu-r10-guard-');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final dbPath = path.join(dir.path, 'encrypted.db');
      final legacyPath = path.join(dir.path, 'legacy.db');
      final secrets = _MemorySecrets();

      // Seed Staff A: _eventA (_prepA1 + replacement _prepA2) & _eventB (_prepB1),
      // plus Staff B on _eventA.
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
        eventId: _eventA,
        assignmentId: _assignA2,
        preparationId: _prepA2,
        addQueuedClaim: false,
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
      await _seedPreparation(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        staffId: _staffB,
        eventId: _eventA,
        assignmentId: _assignStaffB,
        preparationId: _prepStaffB,
        addQueuedClaim: false,
      );

      String? activeAccount = _staffA;
      final gw = _buildGateway(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        currentStaffId: () => activeAccount,
        v2Rpc: (op, params, _) async {
          if (op == V2Rpc.status) {
            final pid = params['p_preparation_id'] as String;
            if (pid == _prepA1) {
              throw const PostgrestException(
                message: 'Revoked assignment',
                code: '42501',
              );
            }
            return _statusPayload(pid, state: 'OPEN');
          }
          throw UnimplementedError();
        },
      );
      addTearDown(gw.close);
      await gw.openForAccount(_staffA);

      final keyA = V2CaptureFenceState.storageKeyFor(_staffA);

      // R10-05: OPEN recovery while another active owner holds a lease ->
      // other owner's protection remains!
      final otherOwnerLease = await gw.beginV2Reconciliation([_eventA]);
      final c = gw.openV2Workspace(() => true);
      c.selectSaved(_prepA2);
      await c.checkStatus(); // Authoritative OPEN
      expect(c.canResume, isFalse);
      expect(secrets.values[keyA], contains(_eventA));
      await gw.observeV2DiscoveryAsync([
        _assignedEvent(
          eventId: _eventA,
          assignmentId: _assignA2,
          state: 'OPEN',
        ),
      ], lease: otherOwnerLease);
      expect(c.canResume, isTrue);

      // R10-06: OPEN response for confirmed terminal event _eventB ->
      // permanent closure remains!
      await gw.observeV2DiscoveryAsync([
        _assignedEvent(
          eventId: _eventB,
          assignmentId: _assignB1,
          state: 'SYNCING',
        ),
      ]);
      await gw.observeV2DiscoveryAsync([
        _assignedEvent(
          eventId: _eventB,
          assignmentId: _assignB1,
          state: 'OPEN',
        ),
      ]);
      c.selectSaved(_prepB1);
      expect(c.canResume, isFalse);
      expect(c.selected!.canCapture, isFalse);

      // R10-07: Preparation-specific 42501 on _prepA1 blocks ONLY _prepA1;
      // valid replacement _prepA2 for the same _eventA remains permitted!
      c.selectSaved(_prepA1);
      await expectLater(
        c.checkStatus(),
        throwsA(
          isA<PostgrestException>().having((e) => e.code, 'code', '42501'),
        ),
      );
      expect(c.canResume, isFalse);
      c.selectSaved(_prepA2);
      expect(c.canResume, isTrue);
      gw.releaseV2Workspace(c);

      // R10-08: A -> B -> A account transition with delayed write ->
      // no stale state or cross-account leakage!
      final gate = Completer<void>();
      final started = Completer<void>();
      secrets.nextWriteGate = gate;
      secrets.nextWriteStarted = started;

      final delayedA = gw.beginV2Reconciliation([_eventA]);
      await started.future;

      activeAccount = _staffB;
      await gw.openForAccount(_staffB);
      expect(gw.uncertainV2EventsForCurrentAccount(), isEmpty);
      final cB = gw.openV2Workspace(() => true);
      cB.selectSaved(_prepStaffB);
      expect(cB.canResume, isTrue);
      gw.releaseV2Workspace(cB);

      activeAccount = _staffA;
      final reopenA = gw.openForAccount(_staffA);
      gate.complete();
      await expectLater(delayedA, throwsStateError);
      await reopenA;

      // Staff A's _prepA1 stays closed, _prepB1 stays closed, _prepA2 stays recoverable.
      final cA2 = gw.openV2Workspace(() => true);
      cA2.selectSaved(_prepA1);
      expect(cA2.canResume, isFalse);
      cA2.selectSaved(_prepB1);
      expect(cA2.canResume, isFalse);
      cA2.selectSaved(_prepA2);
      await cA2.checkStatus();
      expect(cA2.canResume, isTrue);
      gw.releaseV2Workspace(cA2);
    });
  });
}
