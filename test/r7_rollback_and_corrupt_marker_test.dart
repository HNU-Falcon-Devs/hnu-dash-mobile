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

const _staffA = '10000000-0000-4000-8000-000000000001';
const _staffB = '10000000-0000-4000-8000-000000000002';
const _orgId = '20000000-0000-4000-8000-000000000001';
const _eventA = '30000000-0000-4000-8000-000000000001';
const _eventB = '30000000-0000-4000-8000-000000000002';
const _assignA = '40000000-0000-4000-8000-000000000001';
const _assignB = '40000000-0000-4000-8000-000000000002';
const _assignStaffB = '40000000-0000-4000-8000-000000000003';
const _prepA = '50000000-0000-4000-8000-000000000001';
const _prepB = '50000000-0000-4000-8000-000000000002';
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
  'opened_at': '2026-12-25T22:00:00Z',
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

class _MemoryFaultableSecrets implements SecureValueStore {
  final Map<String, String> values = <String, String>{};
  bool failMarkerRead = false;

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
  required _MemoryFaultableSecrets secrets,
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
  group(
    'WP-R1-06-R7: Rollback ownership (B01) & corrupt marker validation (B02)',
    () {
      test('R7-B01: rolling back operation A preserves protection for overlapping operation B on same event across controller replacement and fresh gateway/SQLCipher restart until authoritative reconciliation completes', () async {
        final dir = Directory.systemTemp.createTempSync('hnu-r7-b01-same-');
        addTearDown(() {
          if (dir.existsSync()) dir.deleteSync(recursive: true);
        });
        final dbPath = path.join(dir.path, 'encrypted.db');
        final legacyPath = path.join(dir.path, 'legacy.db');
        final secrets = _MemoryFaultableSecrets();

        await _seedPreparation(
          dbPath: dbPath,
          legacyPath: legacyPath,
          secrets: secrets,
          staffId: _staffA,
          eventId: _eventA,
          assignmentId: _assignA,
          preparationId: _prepA,
        );

        Future<dynamic> rpc(
          V2Rpc op,
          Map<String, dynamic> params,
          String token,
        ) async {
          if (op == V2Rpc.status) {
            return _statusPayload(
              params['p_preparation_id'] as String,
              state: 'OPEN',
            );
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

        // 1. Acquire protection through operation A and operation B on _eventA.
        final leaseA = await gw1.beginV2Reconciliation([_eventA]);
        final leaseB = await gw1.beginV2Reconciliation([_eventA]);
        expect(leaseA.token, isNot(equals(leaseB.token)));

        // 2. Roll back operation A (twice to verify idempotency) -> operation B
        // MUST remain protected and durable marker MUST remain present!
        await gw1.rollbackV2Reconciliation(leaseA);
        await gw1.rollbackV2Reconciliation(leaseA);

        expect(gw1.uncertainV2EventsForCurrentAccount(), contains(_eventA));
        final markerKey = V2CaptureFenceState.storageKeyFor(_staffA);
        expect(secrets.values[markerKey], isNotNull);
        expect(secrets.values[markerKey], contains(_eventA));

        // Controller replacement inherits shared protection.
        final c1 = gw1.openV2Workspace(() => true);
        c1.selectSaved(_prepA);
        expect(c1.canResume, isFalse);
        expect(() => c1.resume(), throwsStateError);
        gw1.releaseV2Workspace(c1);

        final c2 = gw1.openV2Workspace(() => true);
        c2.selectSaved(_prepA);
        expect(c2.canResume, isFalse);
        gw1.releaseV2Workspace(c2);

        // 3. Reopen using fresh gateway and SQLCipher store -> unresolved
        // protection remains effective after restart!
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

        expect(gw2.uncertainV2EventsForCurrentAccount(), contains(_eventA));
        final cRestarted = gw2.openV2Workspace(() => true);
        cRestarted.selectSaved(_prepA);
        expect(cRestarted.canResume, isFalse);
        expect(() => cRestarted.resume(), throwsStateError);
        expect(cRestarted.counts!.queued, 1);

        // 4. Complete operation B through successful authoritative OPEN
        // reconciliation -> protection cleared safely and capture permitted!
        await cRestarted.checkStatus();
        expect(gw2.uncertainV2EventsForCurrentAccount(), isEmpty);
        expect(secrets.values[markerKey], isNull);
        expect(cRestarted.canResume, isTrue);
        expect(cRestarted.counts!.queued, 1);
        gw2.releaseV2Workspace(cRestarted);
      });

      test('R7-B01: overlapping operations across different events release only unshared events on rollback and preserve account isolation', () async {
        final dir = Directory.systemTemp.createTempSync('hnu-r7-b01-diff-');
        addTearDown(() {
          if (dir.existsSync()) dir.deleteSync(recursive: true);
        });
        final dbPath = path.join(dir.path, 'encrypted.db');
        final legacyPath = path.join(dir.path, 'legacy.db');
        final secrets = _MemoryFaultableSecrets();

        await _seedPreparation(
          dbPath: dbPath,
          legacyPath: legacyPath,
          secrets: secrets,
          staffId: _staffA,
          eventId: _eventA,
          assignmentId: _assignA,
          preparationId: _prepA,
        );
        await _seedPreparation(
          dbPath: dbPath,
          legacyPath: legacyPath,
          secrets: secrets,
          staffId: _staffA,
          eventId: _eventB,
          assignmentId: _assignB,
          preparationId: _prepB,
          addQueuedClaim: false,
        );
        await _seedPreparation(
          dbPath: dbPath,
          legacyPath: legacyPath,
          secrets: secrets,
          staffId: _staffB,
          eventId: _eventB,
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

        // Op A acquires {_eventA, _eventB}; Op B acquires {_eventB}.
        final leaseA = await gw.beginV2Reconciliation([_eventA, _eventB]);
        final leaseB = await gw.beginV2Reconciliation([_eventB]);

        // Roll back Op A -> _eventA released, _eventB remains protected!
        await gw.rollbackV2Reconciliation(leaseA);
        expect(
          gw.uncertainV2EventsForCurrentAccount(),
          isNot(contains(_eventA)),
        );
        expect(gw.uncertainV2EventsForCurrentAccount(), contains(_eventB));

        final cA = gw.openV2Workspace(() => true);
        cA.selectSaved(_prepA);
        expect(cA.canResume, isTrue);
        cA.selectSaved(_prepB);
        expect(cA.canResume, isFalse);
        gw.releaseV2Workspace(cA);

        // Account B is completely isolated from Account A's active lease.
        activeAccount = _staffB;
        await gw.openForAccount(_staffB);
        expect(gw.uncertainV2EventsForCurrentAccount(), isEmpty);
        final cB = gw.openV2Workspace(() => true);
        cB.selectSaved(_prepStaffB);
        expect(cB.canResume, isTrue);
        gw.releaseV2Workspace(cB);

        // Return to Account A -> durable _eventB protection still active until
        // authoritative reconciliation completes.
        activeAccount = _staffA;
        await gw.openForAccount(_staffA);
        expect(gw.uncertainV2EventsForCurrentAccount(), contains(_eventB));
        final cleared = await gw.observeV2DiscoveryAsync([
          _assignedEvent(
            eventId: _eventB,
            assignmentId: _assignB,
            state: 'OPEN',
          ),
        ], lease: leaseB);
        expect(cleared, isTrue);
        expect(gw.uncertainV2EventsForCurrentAccount(), isEmpty);
        expect(
          secrets.values[V2CaptureFenceState.storageKeyFor(_staffA)],
          isNull,
        );
      });

      test('R7-B02: strict non-null marker validation matrix (null, empty string, malformed JSON, incomplete JSON, valid uncertainty, valid terminal) across initial binding, recovery, fresh reopen, unrelated OPEN, and upload recovery', () async {
        final dir = Directory.systemTemp.createTempSync('hnu-r7-b02-matrix-');
        addTearDown(() {
          if (dir.existsSync()) dir.deleteSync(recursive: true);
        });
        final dbPath = path.join(dir.path, 'encrypted.db');
        final legacyPath = path.join(dir.path, 'legacy.db');
        final secrets = _MemoryFaultableSecrets();
        final uploaded = <String>[];

        await _seedPreparation(
          dbPath: dbPath,
          legacyPath: legacyPath,
          secrets: secrets,
          staffId: _staffA,
          eventId: _eventA,
          assignmentId: _assignA,
          preparationId: _prepA,
        );
        await _seedPreparation(
          dbPath: dbPath,
          legacyPath: legacyPath,
          secrets: secrets,
          staffId: _staffA,
          eventId: _eventB,
          assignmentId: _assignB,
          preparationId: _prepB,
          addQueuedClaim: false,
        );

        Future<dynamic> rpc(
          V2Rpc op,
          Map<String, dynamic> params,
          String token,
        ) async {
          if (op == V2Rpc.status) {
            final pid = params['p_preparation_id'] as String;
            if (pid == _prepB) {
              return _statusPayload(_prepB, state: 'OPEN');
            }
            return _statusPayload(
              _prepA,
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

        // 1. null -> Valid absence.
        secrets.values.remove(key);
        final gwNull = _buildGateway(
          dbPath: dbPath,
          legacyPath: legacyPath,
          secrets: secrets,
          currentStaffId: () => _staffA,
          v2Rpc: rpc,
        );
        await gwNull.openForAccount(_staffA);
        expect(gwNull.isCurrentAccountCaptureUncertain, isFalse);
        final cNull = gwNull.openV2Workspace(() => true);
        cNull.selectSaved(_prepA);
        expect(cNull.canResume, isTrue);
        gwNull.releaseV2Workspace(cNull);
        await gwNull.close();

        // 2. Corrupt payloads: empty string, malformed JSON, incomplete JSON.
        final corruptPayloads = <String, String>{
          'empty string': '',
          'malformed JSON': '{not-valid-json',
          'incomplete JSON': '{"v":1,"owner":"$_staffA"}',
        };
        for (final entry in corruptPayloads.entries) {
          final label = entry.key;
          final payload = entry.value;

          // (a) Initial account binding treats payload as unrecovered state.
          secrets.values[key] = payload;
          final gwCorrupt = _buildGateway(
            dbPath: dbPath,
            legacyPath: legacyPath,
            secrets: secrets,
            currentStaffId: () => _staffA,
            v2Rpc: rpc,
          );
          await gwCorrupt.openForAccount(_staffA);
          expect(
            gwCorrupt.isCurrentAccountCaptureUncertain,
            isTrue,
            reason: '$label must fail closed on initial bind',
          );
          final cCorrupt = gwCorrupt.openV2Workspace(() => true);
          cCorrupt.selectSaved(_prepA);
          expect(
            cCorrupt.canResume,
            isFalse,
            reason: '$label must block capture',
          );
          expect(() => cCorrupt.resume(), throwsStateError);

          // Unrelated authoritative OPEN discovery CANNOT erase corrupt marker!
          final ok = await gwCorrupt.observeV2DiscoveryAsync([
            _assignedEvent(
              eventId: _eventB,
              assignmentId: _assignB,
              state: 'OPEN',
            ),
          ]);
          expect(ok, isFalse, reason: '$label cannot clear on unrelated OPEN');
          expect(
            secrets.values[key],
            equals(payload),
            reason: '$label payload must not be silently overwritten/deleted',
          );
          expect(cCorrupt.canResume, isFalse);
          gwCorrupt.releaseV2Workspace(cCorrupt);
          await gwCorrupt.close();

          // (b) Subsequent durable-state recovery (after initial read failure)
          // also treats payload as unrecovered and blocks capture!
          secrets.failMarkerRead = true;
          final gwRecover = _buildGateway(
            dbPath: dbPath,
            legacyPath: legacyPath,
            secrets: secrets,
            currentStaffId: () => _staffA,
            v2Rpc: rpc,
          );
          await gwRecover.openForAccount(_staffA);
          secrets.failMarkerRead = false;

          final cRecover = gwRecover.openV2Workspace(() => true);
          cRecover.selectSaved(_prepB);
          await expectLater(
            cRecover.checkStatus(),
            throwsStateError,
            reason: '$label must remain unrecovered during recovery attempt',
          );
          expect(secrets.values[key], equals(payload));
          expect(cRecover.canResume, isFalse);
          gwRecover.releaseV2Workspace(cRecover);
          await gwRecover.close();
        }

        // Verify upload recovery remains available even when marker is empty
        // string (corrupt) and capture is blocked!
        secrets.values[key] = '';
        final gwUpload = _buildGateway(
          dbPath: dbPath,
          legacyPath: legacyPath,
          secrets: secrets,
          currentStaffId: () => _staffA,
          v2Rpc: rpc,
        );
        await gwUpload.openForAccount(_staffA);
        final cUpload = gwUpload.openV2Workspace(() => true);
        cUpload.selectSaved(_prepA);
        expect(cUpload.canResume, isFalse);
        await cUpload.sync(recoveryOnly: false);
        expect(uploaded, hasLength(1));
        expect(cUpload.counts!.queued, 0);
        expect(cUpload.counts!.submitted, 1);
        expect(secrets.values[key], equals(''));
        gwUpload.releaseV2Workspace(cUpload);
        await gwUpload.close();

        // 3. Valid uncertainty marker -> Protection restored across reopen.
        final uncertainState = V2CaptureFenceState(_staffA)
          ..uncertainEvents.add(_eventB);
        secrets.values[key] = uncertainState.toJson();
        final gwUncertain = _buildGateway(
          dbPath: dbPath,
          legacyPath: legacyPath,
          secrets: secrets,
          currentStaffId: () => _staffA,
          v2Rpc: rpc,
        );
        await gwUncertain.openForAccount(_staffA);
        expect(
          gwUncertain.uncertainV2EventsForCurrentAccount(),
          contains(_eventB),
        );
        expect(gwUncertain.fencedV2EventsForCurrentAccount(), isEmpty);
        final cUnc = gwUncertain.openV2Workspace(() => true);
        cUnc.selectSaved(_prepB);
        expect(cUnc.canResume, isFalse);
        await cUnc.checkStatus(); // Authoritative OPEN clears uncertainty!
        expect(cUnc.canResume, isTrue);
        gwUncertain.releaseV2Workspace(cUnc);
        await gwUncertain.close();

        // 4. Valid terminal marker -> Capture remains closed across reopen.
        final terminalState = V2CaptureFenceState(_staffA)
          ..confirmedTerminalEvents.add(_eventB)
          ..uncertainEvents.add(_eventB);
        secrets.values[key] = terminalState.toJson();
        final gwTerm = _buildGateway(
          dbPath: dbPath,
          legacyPath: legacyPath,
          secrets: secrets,
          currentStaffId: () => _staffA,
          v2Rpc: rpc,
        );
        addTearDown(gwTerm.close);
        await gwTerm.openForAccount(_staffA);
        final cTerm = gwTerm.openV2Workspace(() => true);
        cTerm.selectSaved(_prepB);
        expect(cTerm.canResume, isFalse);
        expect(() => cTerm.resume(), throwsStateError);
        gwTerm.releaseV2Workspace(cTerm);
      });
    },
  );
}
