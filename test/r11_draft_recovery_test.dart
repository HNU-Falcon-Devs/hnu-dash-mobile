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
const _eventC = '30000000-0000-4000-8000-000000000003';
const _assignA1 = '40000000-0000-4000-8000-000000000001';
const _assignA2 = '40000000-0000-4000-8000-000000000002';
const _assignB1 = '40000000-0000-4000-8000-000000000003';
const _assignC1 = '40000000-0000-4000-8000-000000000004';
const _assignStaffB = '40000000-0000-4000-8000-000000000005';
const _prepA1 = '50000000-0000-4000-8000-000000000001';
const _prepA2 = '50000000-0000-4000-8000-000000000002';
const _prepB1 = '50000000-0000-4000-8000-000000000003';
const _prepC1 = '50000000-0000-4000-8000-000000000004';
const _prepStaffB = '50000000-0000-4000-8000-000000000005';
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

/// Holds a real SQLCipher write lock (`BEGIN IMMEDIATE`) on [dbPath] so any
/// concurrent `BEGIN IMMEDIATE` transaction fails with SQLITE_BUSY until
/// [release] is called.
class _SqlCipherWriteLock {
  _SqlCipherWriteLock(String dbPath, String key) : _db = sqlite3.open(dbPath) {
    _db.execute("PRAGMA key = \"x'$key'\";");
    _db.execute('BEGIN IMMEDIATE;');
  }

  final Database _db;
  bool _released = false;

  void release() {
    if (_released) return;
    _released = true;
    try {
      _db.execute('ROLLBACK;');
    } finally {
      _db.close();
    }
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
  String preparedEventState = 'DRAFT',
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
      'prepared_event_state': preparedEventState,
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
  group('WP-R1-06-R11: Legitimate DRAFT recovery vs established contradiction', () {
    test('Path A (Gateway discovery): legitimate DRAFT preparation with temporary SQLCipher transaction failure retains recoverable uncertainty across cancellation/rollback and fresh reopen, then restores capture upon authoritative OPEN', () async {
      final dir = Directory.systemTemp.createTempSync('hnu-r11-pathA-');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final dbPath = path.join(dir.path, 'encrypted.db');
      final legacyPath = path.join(dir.path, 'legacy.db');
      final secrets = _MemorySecrets();

      // 1. Create a valid preparation issued while the event is DRAFT.
      await _seedPreparation(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        staffId: _staffA,
        eventId: _eventA,
        assignmentId: _assignA1,
        preparationId: _prepA1,
        preparedEventState: 'DRAFT',
      );
      final dbKey = secrets.values[SecureAttendanceStore.encryptionKeyName]!;
      final key = V2CaptureFenceState.storageKeyFor(_staffA);

      final gw1 = _buildGateway(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        currentStaffId: () => _staffA,
        v2Rpc: (_, _, _) async => throw UnimplementedError(),
      );
      await gw1.openForAccount(_staffA);

      // 2. Confirm initial capture eligibility.
      final cInit = gw1.openV2Workspace(() => true);
      cInit.selectSaved(_prepA1);
      expect(cInit.canResume, isTrue);
      expect(cInit.selected!.canCapture, isTrue);
      gw1.releaseV2Workspace(cInit);

      // 3. Acquire reconciliation protection & inject temporary SQLCipher lock.
      final lease = await gw1.beginV2Reconciliation([_eventA]);
      final lock = _SqlCipherWriteLock(dbPath, dbKey);
      try {
        // 4 & 5. Process legitimate authoritative DRAFT during SQLCipher lock.
        final ok = await gw1.observeV2DiscoveryAsync([
          _assignedEvent(
            eventId: _eventA,
            assignmentId: _assignA1,
            state: 'DRAFT',
          ),
        ], lease: lease);
        expect(ok, isFalse);
      } finally {
        // 6 & 7. Cancel & rollback idempotently, then restore storage.
        await gw1.cancelV2Reconciliation(lease);
        await gw1.cancelV2Reconciliation(lease);
        await gw1.rollbackV2Reconciliation(lease);
        lock.release();
      }

      // Capture remains blocked while unresolved; durable marker present;
      // SQLCipher row still capturable; queued evidence intact.
      expect(gw1.uncertainV2EventsForCurrentAccount(), contains(_eventA));
      expect(secrets.values[key], contains(_eventA));
      await gw1.close();

      // 8. Reopen using fresh gateway and SQLCipher instances.
      final gw2 = _buildGateway(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        currentStaffId: () => _staffA,
        v2Rpc: (_, _, _) async => throw UnimplementedError(),
      );
      addTearDown(gw2.close);
      await gw2.openForAccount(_staffA);

      // Unresolved uncertainty survives restart AND original preparation was
      // NOT permanently closed!
      expect(gw2.uncertainV2EventsForCurrentAccount(), contains(_eventA));
      expect(gw2.readV2Preparations().single.saved.canCapture, isTrue);
      final cBefore = gw2.openV2Workspace(() => true);
      cBefore.selectSaved(_prepA1);
      expect(cBefore.canResume, isFalse);
      expect(cBefore.counts!.queued, 1);
      gw2.releaseV2Workspace(cBefore);

      // 9 & 10. Successfully reconcile authoritative OPEN -> restores capture!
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

      final cAfter = gw2.openV2Workspace(() => true);
      cAfter.selectSaved(_prepA1);
      expect(cAfter.selected!.canCapture, isTrue);
      expect(cAfter.canResume, isTrue);
      expect(cAfter.counts!.queued, 1);
      gw2.releaseV2Workspace(cAfter);
    });

    test('Path B (Controller discovery): legitimate DRAFT preparation with temporary SQLCipher transaction failure survives rollback/cancellation and fresh reopen, restores capture on authoritative OPEN, and keeps upload recovery functional', () async {
      final dir = Directory.systemTemp.createTempSync('hnu-r11-pathB-');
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
        preparedEventState: 'DRAFT',
      );
      final dbKey = secrets.values[SecureAttendanceStore.encryptionKeyName]!;
      final key = V2CaptureFenceState.storageKeyFor(_staffA);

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
      expect(c1.canResume, isTrue);

      final lease = await c1.beginDiscoveryReconciliation([_eventA]);
      final lock = _SqlCipherWriteLock(dbPath, dbKey);
      try {
        await expectLater(
          c1.observeAssignmentAsync(
            _assignedEvent(
              eventId: _eventA,
              assignmentId: _assignA1,
              state: 'DRAFT',
            ),
            lease: lease,
          ),
          throwsA(isA<SqliteException>()),
        );
      } finally {
        await c1.rollbackDiscoveryReconciliation(lease);
        await c1.cancelDiscoveryReconciliation(lease);
        lock.release();
      }

      expect(c1.canResume, isFalse);
      expect(c1.selected!.canCapture, isTrue);
      expect(secrets.values[key], contains(_eventA));
      gw1.releaseV2Workspace(c1);
      await gw1.close();

      // Fresh gateway + SQLCipher reopen preserves uncertainty without
      // permanently closing the legitimate DRAFT preparation.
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

      // Authoritative OPEN reconciliation restores capture eligibility!
      await c2.checkStatus();
      expect(c2.selected!.canCapture, isTrue);
      expect(c2.canResume, isTrue);
      expect(secrets.values[key], isNull);

      // Upload recovery remains functional when event later becomes SYNCING.
      serverState = 'SYNCING';
      await c2.sync(recoveryOnly: false);
      expect(uploaded, hasLength(1));
      expect(c2.counts!.queued, 0);
      expect(c2.counts!.submitted, 1);
      gw2.releaseV2Workspace(c2);
    });

    test('Established OPEN-to-DRAFT contradiction (both prepared_event_state=OPEN and previously observed server_state=OPEN) remains permanently fenced across restart, alongside active-lease, 42501/55000, terminal, and A -> B -> A preservation', () async {
      final dir = Directory.systemTemp.createTempSync('hnu-r11-contra-');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final dbPath = path.join(dir.path, 'encrypted.db');
      final legacyPath = path.join(dir.path, 'legacy.db');
      final secrets = _MemorySecrets();

      // _prepA1: issued in DRAFT, then later observes OPEN -> subsequent DRAFT is contradictory!
      await _seedPreparation(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        staffId: _staffA,
        eventId: _eventA,
        assignmentId: _assignA1,
        preparationId: _prepA1,
        preparedEventState: 'DRAFT',
      );
      // _prepA2: valid replacement assignment for _eventA.
      await _seedPreparation(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        staffId: _staffA,
        eventId: _eventA,
        assignmentId: _assignA2,
        preparationId: _prepA2,
        preparedEventState: 'OPEN',
        addQueuedClaim: false,
      );
      // _prepB1: issued in OPEN -> DRAFT during lock is an established contradiction!
      await _seedPreparation(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        staffId: _staffA,
        eventId: _eventB,
        assignmentId: _assignB1,
        preparationId: _prepB1,
        preparedEventState: 'OPEN',
        addQueuedClaim: false,
      );
      // _prepC1: used for active lease + terminal preservation.
      await _seedPreparation(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        staffId: _staffA,
        eventId: _eventC,
        assignmentId: _assignC1,
        preparationId: _prepC1,
        preparedEventState: 'DRAFT',
        addQueuedClaim: false,
      );
      // Staff B on _eventA for A -> B -> A isolation.
      await _seedPreparation(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        staffId: _staffB,
        eventId: _eventA,
        assignmentId: _assignStaffB,
        preparationId: _prepStaffB,
        preparedEventState: 'DRAFT',
        addQueuedClaim: false,
      );
      final dbKey = secrets.values[SecureAttendanceStore.encryptionKeyName]!;
      final keyA = V2CaptureFenceState.storageKeyFor(_staffA);

      String? activeAccount = _staffA;
      final gw1 = _buildGateway(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        currentStaffId: () => activeAccount,
        v2Rpc: (op, params, _) async {
          if (op == V2Rpc.status) {
            final pid = params['p_preparation_id'] as String;
            if (pid == _prepA1) {
              throw const PostgrestException(
                message: 'Access denied',
                code: '42501',
              );
            }
            return _statusPayload(pid, state: 'OPEN');
          }
          throw UnimplementedError();
        },
      );
      await gw1.openForAccount(_staffA);

      // 1. Advance _prepA1 from DRAFT -> OPEN so server_state='OPEN' is recorded.
      expect(
        await gw1.observeV2DiscoveryAsync([
          _assignedEvent(
            eventId: _eventA,
            assignmentId: _assignA1,
            state: 'OPEN',
          ),
        ]),
        isTrue,
      );

      // 2. Now inject SQLCipher lock and deliver contradictory DRAFT for BOTH
      // _prepA1 (progressed to server_state='OPEN') and _prepB1 (issued OPEN).
      final leaseContra = await gw1.beginV2Reconciliation([_eventA, _eventB]);
      final lock = _SqlCipherWriteLock(dbPath, dbKey);
      try {
        expect(
          await gw1.observeV2DiscoveryAsync([
            _assignedEvent(
              eventId: _eventA,
              assignmentId: _assignA1,
              state: 'DRAFT',
            ),
            _assignedEvent(
              eventId: _eventB,
              assignmentId: _assignB1,
              state: 'DRAFT',
            ),
          ], lease: leaseContra),
          isFalse,
        );
      } finally {
        await gw1.cancelV2Reconciliation(leaseContra);
        lock.release();
      }
      await gw1.close();

      // 3. Fresh gateway reopen MUST permanently close both contradictory
      // preparations (_prepA1 and _prepB1) in SQLCipher while leaving
      // _prepA2 (distinct assignment on _eventA) untouched!
      final gw2 = _buildGateway(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        currentStaffId: () => activeAccount,
        v2Rpc: (op, params, _) async {
          if (op == V2Rpc.status) {
            final pid = params['p_preparation_id'] as String;
            if (pid == _prepA1) {
              throw const PostgrestException(message: 'Revoked', code: '55000');
            }
            return _statusPayload(pid, state: 'OPEN');
          }
          throw UnimplementedError();
        },
      );
      addTearDown(gw2.close);
      await gw2.openForAccount(_staffA);

      final c2 = gw2.openV2Workspace(() => true);
      c2.selectSaved(_prepA1);
      expect(c2.selected!.canCapture, isFalse);
      expect(c2.canResume, isFalse);

      c2.selectSaved(_prepB1);
      expect(c2.selected!.canCapture, isFalse);
      expect(c2.canResume, isFalse);

      // _prepA2 (valid replacement assignment) recovers on authoritative OPEN!
      c2.selectSaved(_prepA2);
      await c2.checkStatus();
      expect(c2.canResume, isTrue);

      // 4. Another event's active reconciliation lease (_eventC) is preserved!
      final leaseC = await gw2.beginV2Reconciliation([_eventC]);
      c2.selectSaved(_prepC1);
      await c2.checkStatus(); // OPEN while leaseC is still active
      expect(c2.canResume, isFalse);
      expect(secrets.values[keyA], contains(_eventC));
      await gw2.observeV2DiscoveryAsync([
        _assignedEvent(
          eventId: _eventC,
          assignmentId: _assignC1,
          state: 'OPEN',
        ),
      ], lease: leaseC);
      expect(c2.canResume, isTrue);
      gw2.releaseV2Workspace(c2);

      // 5. A -> B -> A account-generation safety with delayed write.
      final gate = Completer<void>();
      final started = Completer<void>();
      secrets.nextWriteGate = gate;
      secrets.nextWriteStarted = started;
      final delayedA = gw2.beginV2Reconciliation([_eventC]);
      await started.future;

      activeAccount = _staffB;
      await gw2.openForAccount(_staffB);
      expect(gw2.uncertainV2EventsForCurrentAccount(), isEmpty);
      final cB = gw2.openV2Workspace(() => true);
      cB.selectSaved(_prepStaffB);
      expect(cB.canResume, isTrue);
      gw2.releaseV2Workspace(cB);

      activeAccount = _staffA;
      final reopenA = gw2.openForAccount(_staffA);
      gate.complete();
      await expectLater(delayedA, throwsStateError);
      await reopenA;
    });
  });
}
