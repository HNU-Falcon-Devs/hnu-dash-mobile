import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hnu_dash_mobile/development_scan_policy.dart';
import 'package:hnu_dash_mobile/entry_v2.dart';
import 'package:hnu_dash_mobile/entry_v2_workspace.dart';
import 'package:hnu_dash_mobile/offline_capture.dart';
import 'package:hnu_dash_mobile/offline_v2.dart';
import 'package:hnu_dash_mobile/offline_v2_gateway.dart';
import 'package:hnu_dash_mobile/scan_ingestion.dart';
import 'package:hnu_dash_mobile/secure_attendance_store.dart';
import 'package:hnu_dash_mobile/secure_value_store.dart';
import 'package:hnu_dash_mobile/dash_theme.dart';
import 'package:path/path.dart' as path;
import 'package:sqlite3/sqlite3.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const _staffA = '10000000-0000-4000-8000-000000000001';
const _staffB = '10000000-0000-4000-8000-000000000002';
const _orgId = '20000000-0000-4000-8000-000000000001';
const _eventId = '30000000-0000-4000-8000-000000000001';
const _assignA = '40000000-0000-4000-8000-000000000001';
const _assignReplacement = '40000000-0000-4000-8000-000000000002';
const _assignStaffB = '40000000-0000-4000-8000-000000000003';
const _prepA = '50000000-0000-4000-8000-000000000001';
const _prepReplacement = '50000000-0000-4000-8000-000000000002';
const _prepStaffB = '50000000-0000-4000-8000-000000000003';
const _cpId = '60000000-0000-4000-8000-000000000001';

V2Observation _obs([int elapsedMs = 2000]) => V2Observation(
  elapsedMs: elapsedMs,
  boot: 'boot-1',
  wallAt: '2026-12-26T00:10:00Z',
);

V2AssignedEvent _assignedEvent({
  required String state,
  String eventId = _eventId,
  String assignmentId = _assignA,
  String staffId = _staffA,
  bool preparationExists = true,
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
  'opened_at': '2026-12-25T22:00:00Z',
  'can_prepare': state == 'OPEN',
  'preparation_exists': preparationExists,
}, staffId);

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

void _removeSqlCipherFenceFault(String dbPath, String key) {
  _execSqlCipher(dbPath, key, 'DROP TRIGGER IF EXISTS fail_fence_write;');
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

/// Fault-injectable in-memory [SecureValueStore] that can fail marker creation,
/// marker clearing, or delay a specific write for stale-async testing.
class _FaultableSecureValues implements SecureValueStore {
  final Map<String, String> values = <String, String>{};
  bool failMarkerWrite = false;
  bool failMarkerDelete = false;
  bool failMarkerRead = false;
  Completer<void>? writeGate;
  int writeCount = 0;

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
      writeCount++;
      final gate = writeGate;
      if (gate != null) {
        writeGate = null;
        await gate.future;
      }
      if (failMarkerWrite) {
        throw StateError('injected_marker_write_failure');
      }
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

SupabaseStaffScanGateway _buildGateway({
  required String dbPath,
  required String legacyPath,
  required _FaultableSecureValues secrets,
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
  group('WP-R1-06-R5: Durable uncertainty, shared state & prep isolation', () {
    test('R5-01: terminal discovery with durable marker blocks capture across process restart, fresh SQLCipher store & fresh gateway, preserves queued evidence, and reconciles cleanly once SQLCipher writes succeed', () async {
      final dir = Directory.systemTemp.createTempSync('hnu-r5-01-');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final dbPath = path.join(dir.path, 'encrypted.db');
      final legacyPath = path.join(dir.path, 'legacy.db');
      final secrets = _FaultableSecureValues();
      final uploaded = <String>[];

      await _seedPreparation(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        staffId: _staffA,
        eventId: _eventId,
        assignmentId: _assignA,
        preparationId: _prepA,
      );
      final dbKey = secrets.values[SecureAttendanceStore.encryptionKeyName]!;
      _installSqlCipherFenceFault(dbPath, dbKey);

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

      // Process 1: write-ahead marker created, terminal discovery received,
      // SQLCipher fence write fails.
      final gw1 = _buildGateway(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        currentStaffId: () => _staffA,
        v2Rpc: rpc,
      );
      await gw1.openForAccount(_staffA);

      final added = await gw1.beginV2Reconciliation([_eventId]);
      expect(added.eventIds, contains(_eventId));
      expect(
        secrets.values[V2CaptureFenceState.storageKeyFor(_staffA)],
        isNotNull,
      );

      final sqlOk = await gw1.observeV2DiscoveryAsync([
        _assignedEvent(state: 'SYNCING'),
      ]);
      expect(sqlOk, isFalse);
      expect(gw1.fencedV2EventsForCurrentAccount(), contains(_eventId));
      // SQLCipher still has capture_closed = 0, proving fault was hit.
      expect(gw1.readV2Preparations().single.saved.canCapture, isTrue);
      expect(gw1.readV2Preparations().single.counts.queued, 1);

      // Terminate Process 1 completely (close store & drop gateway).
      await gw1.close();

      // Process 2: fresh gateway & fresh SQLCipher store reopen with same
      // SecureValueStore. Capture MUST remain blocked across restart!
      final gw2 = _buildGateway(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        currentStaffId: () => _staffA,
        v2Rpc: rpc,
      );
      addTearDown(gw2.close);
      await gw2.openForAccount(_staffA);

      expect(gw2.fencedV2EventsForCurrentAccount(), contains(_eventId));
      final c2 = gw2.openV2Workspace(() => true);
      c2.selectSaved(_prepA);
      expect(c2.canResume, isFalse);
      expect(() => c2.resume(), throwsStateError);
      expect(c2.counts!.queued, 1);

      // Upload recovery MUST remain functional even while capture is blocked
      // and SQLCipher capture_closed write is still faulted.
      await c2.sync(recoveryOnly: false);
      expect(uploaded, hasLength(1));
      expect(c2.counts!.queued, 0);
      expect(c2.counts!.submitted, 1);
      gw2.releaseV2Workspace(c2);

      // Remove SQLCipher fault -> authoritative reconciliation persists
      // durable capture_closed = 1 and clears the SecureValueStore marker.
      await gw2.close();
      _removeSqlCipherFenceFault(dbPath, dbKey);

      final gw3 = _buildGateway(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        currentStaffId: () => _staffA,
        v2Rpc: rpc,
      );
      addTearDown(gw3.close);
      await gw3.openForAccount(_staffA);
      // Bounded reconciliation on open persisted capture_closed = 1!
      expect(gw3.readV2Preparations().single.saved.canCapture, isFalse);
      expect(
        secrets.values[V2CaptureFenceState.storageKeyFor(_staffA)],
        isNull,
      );
      final c3 = gw3.openV2Workspace(() => true);
      c3.selectSaved(_prepA);
      expect(c3.canResume, isFalse);
      expect(() => c3.resume(), throwsStateError);
      gw3.releaseV2Workspace(c3);
    });

    test('R5-01: fault-injected marker creation failure fails closed; marker clearing failure fails closed; authoritative OPEN reconciliation unlocks non-terminal event', () async {
      final dir = Directory.systemTemp.createTempSync('hnu-r5-marker-');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final dbPath = path.join(dir.path, 'encrypted.db');
      final legacyPath = path.join(dir.path, 'legacy.db');
      final secrets = _FaultableSecureValues();
      var serverState = 'OPEN';

      await _seedPreparation(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        staffId: _staffA,
        eventId: _eventId,
        assignmentId: _assignA,
        preparationId: _prepA,
      );

      final gw = _buildGateway(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        currentStaffId: () => _staffA,
        v2Rpc: (op, params, _) async {
          if (op == V2Rpc.status) {
            return _statusPayload(
              params['p_preparation_id'] as String,
              state: serverState,
            );
          }
          throw UnimplementedError();
        },
      );
      addTearDown(gw.close);
      await gw.openForAccount(_staffA);

      // 1. Inject marker creation failure -> beginV2Reconciliation throws and
      // fails closed for offline capture.
      secrets.failMarkerWrite = true;
      await expectLater(gw.beginV2Reconciliation([_eventId]), throwsStateError);
      expect(gw.isCurrentAccountCaptureUncertain, isTrue);
      expect(gw.fencedV2EventsForCurrentAccount(), isEmpty); // Not terminal!

      final c1 = gw.openV2Workspace(() => true);
      c1.selectSaved(_prepA);
      expect(c1.canResume, isFalse);
      expect(c1.isEventUncertain(_eventId), isTrue);
      expect(c1.isEventConfirmedTerminal(_eventId), isFalse);
      expect(() => c1.resume(), throwsStateError);
      expect(c1.counts!.queued, 1);

      // 2. Allow marker write, but inject marker DELETION (clearing) failure.
      // Authoritative OPEN status tries to clear marker -> delete throws ->
      // remains fail-closed!
      secrets.failMarkerWrite = false;
      secrets.failMarkerDelete = true;
      await c1.checkStatus();
      expect(gw.isCurrentAccountCaptureUncertain, isTrue);
      expect(c1.canResume, isFalse);

      // 3. Clear marker deletion fault -> authoritative OPEN reconciliation
      // succeeds and restores capture (not permanently locked!).
      secrets.failMarkerDelete = false;
      await c1.checkStatus();
      expect(gw.isCurrentAccountCaptureUncertain, isFalse);
      expect(gw.uncertainV2EventsForCurrentAccount(), isEmpty);
      expect(c1.canResume, isTrue);
      expect(c1.counts!.queued, 1);
      gw.releaseV2Workspace(c1);
    });

    test('R5-01: process restart with unresolved write-ahead uncertainty marker keeps capture blocked until authoritative OPEN reconciliation; transient network failure keeps upload recovery available', () async {
      final dir = Directory.systemTemp.createTempSync('hnu-r5-restart-');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final dbPath = path.join(dir.path, 'encrypted.db');
      final legacyPath = path.join(dir.path, 'legacy.db');
      final secrets = _FaultableSecureValues();
      var networkDown = true;
      final uploaded = <String>[];

      await _seedPreparation(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        staffId: _staffA,
        eventId: _eventId,
        assignmentId: _assignA,
        preparationId: _prepA,
      );

      Future<dynamic> rpc(
        V2Rpc op,
        Map<String, dynamic> params,
        String token,
      ) async {
        if (networkDown) throw const SocketException('offline');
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

      // Process 1: write-ahead marker written, then process killed mid-flight
      // before receiving any response.
      final gw1 = _buildGateway(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        currentStaffId: () => _staffA,
        v2Rpc: rpc,
      );
      await gw1.openForAccount(_staffA);
      await gw1.beginV2Reconciliation([_eventId]);
      await gw1.close();

      // Process 2: fresh gateway & store -> unresolved uncertainty preserved!
      final gw2 = _buildGateway(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        currentStaffId: () => _staffA,
        v2Rpc: rpc,
      );
      addTearDown(gw2.close);
      await gw2.openForAccount(_staffA);

      expect(gw2.uncertainV2EventsForCurrentAccount(), contains(_eventId));
      expect(gw2.fencedV2EventsForCurrentAccount(), isEmpty);
      final c2 = gw2.openV2Workspace(() => true);
      c2.selectSaved(_prepA);
      expect(c2.canResume, isFalse);
      expect(c2.isEventUncertain(_eventId), isTrue);
      expect(c2.isEventConfirmedTerminal(_eventId), isFalse);

      // Transient network failure during checkStatus preserves existing
      // unresolved uncertainty and existing queued evidence.
      await expectLater(c2.checkStatus(), throwsA(isA<SocketException>()));
      expect(c2.canResume, isFalse);
      expect(c2.counts!.queued, 1);

      // Network recovers -> upload recovery remains available and uploads
      // queued evidence cleanly!
      networkDown = false;
      await c2.sync(recoveryOnly: false);
      expect(uploaded, hasLength(1));
      expect(c2.counts!.queued, 0);
      expect(c2.counts!.submitted, 1);
      gw2.releaseV2Workspace(c2);
    });

    test('R5-02: replacing an active controller preserves terminal restriction when SQLCipher fence write failed', () async {
      final dir = Directory.systemTemp.createTempSync('hnu-r5-02-');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final dbPath = path.join(dir.path, 'encrypted.db');
      final legacyPath = path.join(dir.path, 'legacy.db');
      final secrets = _FaultableSecureValues();

      await _seedPreparation(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        staffId: _staffA,
        eventId: _eventId,
        assignmentId: _assignA,
        preparationId: _prepA,
      );
      final dbKey = secrets.values[SecureAttendanceStore.encryptionKeyName]!;
      _installSqlCipherFenceFault(dbPath, dbKey);

      final gw = _buildGateway(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        currentStaffId: () => _staffA,
        v2Rpc: (_, _, _) async => throw UnimplementedError(),
      );
      addTearDown(gw.close);
      await gw.openForAccount(_staffA);

      // Controller 1 observes terminal event while SQLCipher fence write fails.
      final c1 = gw.openV2Workspace(() => true);
      c1.selectSaved(_prepA);
      expect(c1.canResume, isTrue);
      await expectLater(
        c1.observeAssignmentAsync(_assignedEvent(state: 'SYNCING')),
        throwsA(isA<SqliteException>()),
      );
      expect(c1.canResume, isFalse);
      gw.releaseV2Workspace(c1);

      // Controller 2 replaces Controller 1 on the same gateway -> MUST
      // inherit shared terminal state and block manual & automatic resume.
      final c2 = gw.openV2Workspace(() => true);
      c2.selectSaved(_prepA);
      expect(c2.canResume, isFalse);
      expect(c2.isEventConfirmedTerminal(_eventId), isTrue);
      expect(() => c2.resume(), throwsStateError);
      expect(c2.counts!.queued, 1);
      gw.releaseV2Workspace(c2);
    });

    test('R5-03: preparation-specific 42501 blocks only the affected preparation (even across SQLCipher fault, controller replacement & restart) while a valid replacement assignment for the same event remains permitted', () async {
      final dir = Directory.systemTemp.createTempSync('hnu-r5-03-');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final dbPath = path.join(dir.path, 'encrypted.db');
      final legacyPath = path.join(dir.path, 'legacy.db');
      final secrets = _FaultableSecureValues();

      // Seed revoked/old preparation AND valid replacement assignment for SAME event.
      await _seedPreparation(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        staffId: _staffA,
        eventId: _eventId,
        assignmentId: _assignA,
        preparationId: _prepA,
      );
      await _seedPreparation(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        staffId: _staffA,
        eventId: _eventId,
        assignmentId: _assignReplacement,
        preparationId: _prepReplacement,
        addQueuedClaim: false,
      );

      final dbKey = secrets.values[SecureAttendanceStore.encryptionKeyName]!;
      _installSqlCipherFenceFault(dbPath, dbKey);

      Future<dynamic> rpc(
        V2Rpc op,
        Map<String, dynamic> params,
        String token,
      ) async {
        if (op == V2Rpc.status && params['p_preparation_id'] == _prepA) {
          throw const PostgrestException(
            message: 'Assignment revoked',
            code: '42501',
          );
        }
        if (op == V2Rpc.status &&
            params['p_preparation_id'] == _prepReplacement) {
          return _statusPayload(_prepReplacement, state: 'OPEN');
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
      c1.selectSaved(_prepA);
      await expectLater(
        c1.checkStatus(),
        throwsA(
          isA<PostgrestException>().having((e) => e.code, 'code', '42501'),
        ),
      );

      // Affected preparation is blocked; event is NOT globally terminal.
      expect(c1.canResume, isFalse);
      expect(c1.isPreparationFenced(_prepA), isTrue);
      expect(c1.isEventConfirmedTerminal(_eventId), isFalse);
      expect(() => c1.resume(), throwsStateError);
      expect(c1.counts!.queued, 1); // Existing queued evidence preserved.

      // Valid replacement assignment for the SAME event remains permitted!
      c1.selectSaved(_prepReplacement);
      expect(c1.canResume, isTrue);
      c1.resume();
      expect(c1.collecting, isTrue);
      c1.stop();
      gw1.releaseV2Workspace(c1);

      // Controller replacement preserves preparation-specific isolation.
      final c2 = gw1.openV2Workspace(() => true);
      c2.selectSaved(_prepA);
      expect(c2.canResume, isFalse);
      c2.selectSaved(_prepReplacement);
      expect(c2.canResume, isTrue);
      gw1.releaseV2Workspace(c2);

      // Process restart preserves preparation-specific isolation via
      // SecureValueStore even though SQLCipher capture_closed write failed.
      await gw1.close();
      final gw2 = _buildGateway(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        currentStaffId: () => _staffA,
        v2Rpc: rpc,
      );
      addTearDown(gw2.close);
      await gw2.openForAccount(_staffA);
      final c3 = gw2.openV2Workspace(() => true);
      c3.selectSaved(_prepA);
      expect(c3.canResume, isFalse);
      expect(() => c3.resume(), throwsStateError);
      c3.selectSaved(_prepReplacement);
      expect(c3.canResume, isTrue);
      gw2.releaseV2Workspace(c3);
    });

    test('R5-02/R5-01: account switch isolates markers with zero leakage and stale async responses cannot overwrite current account state', () async {
      final dir = Directory.systemTemp.createTempSync('hnu-r5-acct-');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final dbPath = path.join(dir.path, 'encrypted.db');
      final legacyPath = path.join(dir.path, 'legacy.db');
      final secrets = _FaultableSecureValues();

      await _seedPreparation(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        staffId: _staffA,
        eventId: _eventId,
        assignmentId: _assignA,
        preparationId: _prepA,
      );
      await _seedPreparation(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        staffId: _staffB,
        eventId: _eventId,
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
        v2Rpc: (_, _, _) async => throw UnimplementedError(),
      );
      addTearDown(gw.close);
      await gw.openForAccount(_staffA);

      // Start a gated write-ahead marker for Account A.
      final gate = Completer<void>();
      secrets.writeGate = gate;
      final staleFuture = gw.beginV2Reconciliation([_eventId]);

      // Switch to Account B BEFORE Account A's async write completes!
      activeAccount = _staffB;
      await gw.openForAccount(_staffB);

      // Complete Account A's stale async write -> must reject cleanly and
      // MUST NOT pollute Account B's state or durable marker!
      gate.complete();
      await expectLater(staleFuture, throwsStateError);

      expect(gw.uncertainV2EventsForCurrentAccount(), isEmpty);
      expect(gw.fencedV2EventsForCurrentAccount(), isEmpty);
      expect(gw.isCurrentAccountCaptureUncertain, isFalse);
      expect(
        secrets.values[V2CaptureFenceState.storageKeyFor(_staffB)],
        isNull,
      );

      final controllerB = gw.openV2Workspace(() => true);
      controllerB.selectSaved(_prepStaffB);
      expect(controllerB.canResume, isTrue);
      gw.releaseV2Workspace(controllerB);

      // Switching back to Account A loads Account A's durable marker.
      activeAccount = _staffA;
      await gw.openForAccount(_staffA);
      expect(gw.uncertainV2EventsForCurrentAccount(), contains(_eventId));
      final controllerA = gw.openV2Workspace(() => true);
      controllerA.selectSaved(_prepA);
      expect(controllerA.canResume, isFalse);
      gw.releaseV2Workspace(controllerA);
    });

    testWidgets(
      'R5-01 UI: EntryV2Workspace distinguishes unresolved uncertainty ("Status check needed") from confirmed terminal status ("Scanning closed")',
      (tester) async {
        final dir = Directory.systemTemp.createTempSync('hnu-r5-ui-');
        addTearDown(() {
          if (dir.existsSync()) dir.deleteSync(recursive: true);
        });
        final dbPath = path.join(dir.path, 'encrypted.db');
        final legacyPath = path.join(dir.path, 'legacy.db');
        final secrets = _FaultableSecureValues();

        late final SupabaseStaffScanGateway gw;
        await tester.runAsync(() async {
          await _seedPreparation(
            dbPath: dbPath,
            legacyPath: legacyPath,
            secrets: secrets,
            staffId: _staffA,
            eventId: _eventId,
            assignmentId: _assignA,
            preparationId: _prepA,
          );
          gw = _buildGateway(
            dbPath: dbPath,
            legacyPath: legacyPath,
            secrets: secrets,
            currentStaffId: () => _staffA,
            v2Rpc: (_, _, _) async => const [],
          );
          await gw.openForAccount(_staffA);
          // Persist unresolved uncertainty marker (NOT confirmed terminal).
          await gw.beginV2Reconciliation([_eventId]);
        });

        final controller = gw.openV2Workspace(() => true);
        final discovery = V2Discovery(
          owner: _staffA,
          available: () => true,
          session: () async => const StaffScanSession(
            staffUserId: _staffA,
            accessToken: 'token',
          ),
          rpc: (_, _, _) async => const [],
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: dashTheme(Brightness.light),
            home: EntryV2Workspace(
              controller: controller,
              discovery: discovery,
              accountChanges: const Stream.empty(),
              initialPreparationId: _prepA,
              autoResumeCapture: true,
              focusedMode: true,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(controller.collecting, isFalse);
        expect(controller.canResume, isFalse);
        expect(find.text('Continue scanning'), findsNothing);
        expect(find.text('Status check needed'), findsOneWidget);
        expect(find.text('Scanning closed'), findsNothing);

        await tester.pumpWidget(const SizedBox.shrink());
        gw.releaseV2Workspace(controller);
        await tester.runAsync(gw.close);
      },
    );
  });
}
