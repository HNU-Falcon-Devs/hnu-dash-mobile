import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hnu_dash_mobile/dash_theme.dart';
import 'package:hnu_dash_mobile/development_scan_policy.dart';
import 'package:hnu_dash_mobile/entry_v2.dart';
import 'package:hnu_dash_mobile/entry_v2_workspace.dart';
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
  group('WP-R1-06-R8: Event-scoped release (F01) & lease lifecycle (F02)', () {
    test('R8-F01: partial authoritative reconciliation (gateway & incremental controller) releases only reconciled event X while omitted or failed event Y remains protected across restart', () async {
      final dir = Directory.systemTemp.createTempSync('hnu-r8-f01-');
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
      await _seedPreparation(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        staffId: _staffA,
        eventId: _eventY,
        assignmentId: _assignY,
        preparationId: _prepY,
      );
      final key = V2CaptureFenceState.storageKeyFor(_staffA);

      // 1. Gateway partial discovery: lease covers {X, Y}, response has ONLY X.
      final gw1 = _buildGateway(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        currentStaffId: () => _staffA,
        v2Rpc: (op, params, _) async {
          if (op == V2Rpc.status) {
            return _statusPayload(
              params['p_preparation_id'] as String,
              state: 'OPEN',
            );
          }
          throw UnimplementedError();
        },
      );
      await gw1.openForAccount(_staffA);

      final lease1 = await gw1.beginV2Reconciliation([_eventX, _eventY]);
      await gw1.observeV2DiscoveryAsync([
        _assignedEvent(eventId: _eventX, assignmentId: _assignX, state: 'OPEN'),
      ], lease: lease1);
      await gw1.cancelV2Reconciliation(lease1);

      // X is released; omitted Y remains protected in memory AND durably!
      expect(
        gw1.uncertainV2EventsForCurrentAccount(),
        isNot(contains(_eventX)),
      );
      expect(gw1.uncertainV2EventsForCurrentAccount(), contains(_eventY));
      expect(secrets.values[key], isNotNull);
      expect(secrets.values[key], isNot(contains(_eventX)));
      expect(secrets.values[key], contains(_eventY));

      final c1 = gw1.openV2Workspace(() => true);
      c1.selectSaved(_prepX);
      expect(c1.canResume, isTrue);
      c1.selectSaved(_prepY);
      expect(c1.canResume, isFalse);
      gw1.releaseV2Workspace(c1);

      // Fresh gateway/store recreation preserves unresolved Y protection!
      await gw1.close();
      final gw2 = _buildGateway(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        currentStaffId: () => _staffA,
        v2Rpc: (op, params, _) async {
          if (op == V2Rpc.status) {
            return _statusPayload(
              params['p_preparation_id'] as String,
              state: 'OPEN',
            );
          }
          throw UnimplementedError();
        },
      );
      await gw2.openForAccount(_staffA);
      final c2 = gw2.openV2Workspace(() => true);
      c2.selectSaved(_prepX);
      expect(c2.canResume, isTrue);
      c2.selectSaved(_prepY);
      expect(c2.canResume, isFalse);

      // Reconcile Y cleanly -> both X and Y are now capturable & marker cleared.
      await c2.checkStatus();
      expect(c2.canResume, isTrue);
      expect(secrets.values[key], isNull);

      // 2. Controller incremental processing: lease covers {X, Y}; X succeeds
      // first -> Y MUST remain protected throughout until Y also succeeds!
      final lease2 = await c2.beginDiscoveryReconciliation([_eventX, _eventY]);
      await c2.observeAssignmentAsync(
        _assignedEvent(eventId: _eventX, assignmentId: _assignX, state: 'OPEN'),
        lease: lease2,
      );
      c2.selectSaved(_prepX);
      expect(c2.canResume, isTrue);
      c2.selectSaved(_prepY);
      expect(c2.canResume, isFalse);
      expect(secrets.values[key], contains(_eventY));

      // Now Y also succeeds -> both released & marker cleared!
      await c2.observeAssignmentAsync(
        _assignedEvent(eventId: _eventY, assignmentId: _assignY, state: 'OPEN'),
        lease: lease2,
      );
      expect(c2.canResume, isTrue);
      expect(secrets.values[key], isNull);

      // 3. X succeeds, Y fails SQLCipher write -> X reconciled, Y protected!
      final dbKey = secrets.values[SecureAttendanceStore.encryptionKeyName]!;
      _execSqlCipher(dbPath, dbKey, '''
          CREATE TRIGGER fail_y_capture_close
          BEFORE UPDATE OF capture_closed ON offline_v2_preparations
          WHEN OLD.preparation_id = '$_prepY' AND NEW.capture_closed = 1
          BEGIN
            SELECT RAISE(ABORT, 'injected_y_update_failure');
          END;
        ''');

      final lease3 = await c2.beginDiscoveryReconciliation([_eventX, _eventY]);
      await c2.observeAssignmentAsync(
        _assignedEvent(eventId: _eventX, assignmentId: _assignX, state: 'OPEN'),
        lease: lease3,
      );
      await expectLater(
        c2.observeAssignmentAsync(
          _assignedEvent(
            eventId: _eventY,
            assignmentId: _assignY,
            state: 'SYNCING',
          ),
          lease: lease3,
        ),
        throwsA(isA<SqliteException>()),
      );
      c2.selectSaved(_prepX);
      expect(c2.canResume, isTrue);
      c2.selectSaved(_prepY);
      expect(c2.canResume, isFalse);
      expect(secrets.values[key], contains(_eventY));

      // Rollback after partial success releases only unresolved lease
      // ownership without clearing Y's confirmed terminal protection.
      await c2.rollbackDiscoveryReconciliation(lease3);
      c2.selectSaved(_prepX);
      expect(c2.canResume, isTrue);
      c2.selectSaved(_prepY);
      expect(c2.canResume, isFalse);
      expect(secrets.values[key], contains(_eventY));

      gw2.releaseV2Workspace(c2);
      await gw2.close();
    });

    testWidgets(
      'R8-F02: navigation invalidation during EntryV2Workspace discovery retires lease safely, preserves durable uncertainty across restart, allows replacement controller recovery & upload recovery',
      (tester) async {
        final dir = Directory.systemTemp.createTempSync('hnu-r8-f02-ui-');
        addTearDown(() {
          if (dir.existsSync()) dir.deleteSync(recursive: true);
        });
        final dbPath = path.join(dir.path, 'encrypted.db');
        final legacyPath = path.join(dir.path, 'legacy.db');
        final secrets = _MemorySecrets();
        final uploaded = <String>[];
        var serverState = 'OPEN';

        late final SupabaseStaffScanGateway gw1;
        await tester.runAsync(() async {
          await _seedPreparation(
            dbPath: dbPath,
            legacyPath: legacyPath,
            secrets: secrets,
            staffId: _staffA,
            eventId: _eventX,
            assignmentId: _assignX,
            preparationId: _prepX,
          );
          gw1 = _buildGateway(
            dbPath: dbPath,
            legacyPath: legacyPath,
            secrets: secrets,
            currentStaffId: () => _staffA,
            v2Rpc: (op, params, _) async {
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
                return _submitPayload(
                  params['p_preparation_id'] as String,
                  cid,
                );
              }
              throw UnimplementedError();
            },
          );
          await gw1.openForAccount(_staffA);
        });

        final listGate = Completer<void>();
        final listStarted = Completer<void>();
        final c1 = gw1.openV2Workspace(() => true);
        final discovery = V2Discovery(
          owner: _staffA,
          available: () => true,
          session: () async => const StaffScanSession(
            staffUserId: _staffA,
            accessToken: 'token',
          ),
          rpc: (name, _, _) async {
            if (name == 'list_assigned_events_v2') {
              if (!listStarted.isCompleted) listStarted.complete();
              await listGate.future;
              return {
                'policy_version': 2,
                'total_count': 1,
                'limit': 100,
                'offset': 0,
                'items': [
                  _assignedEventRow(
                    eventId: _eventX,
                    assignmentId: _assignX,
                    state: 'OPEN',
                  ),
                ],
              };
            }
            return const [];
          },
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: dashTheme(Brightness.light),
            home: EntryV2Workspace(
              controller: c1,
              discovery: discovery,
              accountChanges: const Stream.empty(),
            ),
          ),
        );
        await tester.runAsync(() => listStarted.future);
        await tester.pump();

        // Marker was written before RPC; now navigate away (dispose widget &
        // replace controller) BEFORE discovery completes!
        final key = V2CaptureFenceState.storageKeyFor(_staffA);
        expect(secrets.values[key], contains(_eventX));

        await tester.pumpWidget(const SizedBox.shrink());
        gw1.releaseV2Workspace(c1);

        // Complete the old invalidated RPC late -> must NOT overwrite state!
        listGate.complete();
        await tester.runAsync(() async {
          await Future<void>.delayed(Duration.zero);
        });

        // Durable uncertainty remains after cancellation!
        expect(gw1.uncertainV2EventsForCurrentAccount(), contains(_eventX));
        expect(secrets.values[key], contains(_eventX));

        // Upload recovery remains available while capture is blocked!
        final cUpload = gw1.openV2Workspace(() => true);
        cUpload.selectSaved(_prepX);
        expect(cUpload.canResume, isFalse);
        serverState = 'SYNCING';
        await tester.runAsync(() => cUpload.sync(recoveryOnly: false));
        expect(uploaded, hasLength(1));
        expect(cUpload.counts!.queued, 0);
        expect(cUpload.counts!.submitted, 1);
        gw1.releaseV2Workspace(cUpload);
        await tester.runAsync(gw1.close);

        // Also verify replacement controller recovery on an OPEN event after
        // controller replacement & fresh gateway restart!
        await tester.runAsync(() async {
          final dir2 = Directory.systemTemp.createTempSync('hnu-r8-f02-rec-');
          addTearDown(() {
            if (dir2.existsSync()) dir2.deleteSync(recursive: true);
          });
          final db2 = path.join(dir2.path, 'encrypted.db');
          final leg2 = path.join(dir2.path, 'legacy.db');
          final sec2 = _MemorySecrets();
          await _seedPreparation(
            dbPath: db2,
            legacyPath: leg2,
            secrets: sec2,
            staffId: _staffA,
            eventId: _eventX,
            assignmentId: _assignX,
            preparationId: _prepX,
          );
          final gOpen = _buildGateway(
            dbPath: db2,
            legacyPath: leg2,
            secrets: sec2,
            currentStaffId: () => _staffA,
            v2Rpc: (op, params, _) async => _statusPayload(
              params['p_preparation_id'] as String,
              state: 'OPEN',
            ),
          );
          await gOpen.openForAccount(_staffA);
          final cOld = gOpen.openV2Workspace(() => true);
          await cOld.beginDiscoveryReconciliation([_eventX]);
          // Detach/replace controller without settling lease -> retired cleanly!
          gOpen.releaseV2Workspace(cOld);

          // Fresh gateway before reconciliation still sees durable uncertainty.
          await gOpen.close();
          final gFresh = _buildGateway(
            dbPath: db2,
            legacyPath: leg2,
            secrets: sec2,
            currentStaffId: () => _staffA,
            v2Rpc: (op, params, _) async => _statusPayload(
              params['p_preparation_id'] as String,
              state: 'OPEN',
            ),
          );
          await gFresh.openForAccount(_staffA);
          final cNew = gFresh.openV2Workspace(() => true);
          cNew.selectSaved(_prepX);
          expect(cNew.canResume, isFalse);

          // Replacement controller reconciles OPEN -> recovery succeeds!
          await cNew.checkStatus();
          expect(cNew.canResume, isTrue);
          expect(sec2.values[key], isNull);
          gFresh.releaseV2Workspace(cNew);
          await gFresh.close();
        });
      },
    );

    test('R8 Combined (Section 3): concurrent A & B on {X, Y}, partial OPEN for X, B cancelled, restart retains Y, replacement reconciles Y; plus active owner C prevents premature release during cancellation and account switch isolates state', () async {
      final dir = Directory.systemTemp.createTempSync('hnu-r8-combined-');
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
      await _seedPreparation(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        staffId: _staffA,
        eventId: _eventY,
        assignmentId: _assignY,
        preparationId: _prepY,
      );
      await _seedPreparation(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        staffId: _staffB,
        eventId: _eventY,
        assignmentId: _assignStaffB,
        preparationId: _prepStaffB,
        addQueuedClaim: false,
      );
      final keyA = V2CaptureFenceState.storageKeyFor(_staffA);

      Future<dynamic> openRpc(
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

      // --- Part 1: Exact Section 3 combined scenario ---
      final gw1 = _buildGateway(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        currentStaffId: () => _staffA,
        v2Rpc: openRpc,
      );
      await gw1.openForAccount(_staffA);

      // 1. Operations A and B acquire protection for {X, Y}.
      final leaseA = await gw1.beginV2Reconciliation([_eventX, _eventY]);
      final leaseB = await gw1.beginV2Reconciliation([_eventX, _eventY]);

      // 2. A receives authoritative OPEN for X only, then finishes (retires Y).
      await gw1.observeV2DiscoveryAsync([
        _assignedEvent(eventId: _eventX, assignmentId: _assignX, state: 'OPEN'),
      ], lease: leaseA);
      await gw1.cancelV2Reconciliation(leaseA);

      // 3. Y remains protected (and X is still owned by active B!).
      expect(gw1.uncertainV2EventsForCurrentAccount(), contains(_eventY));
      expect(gw1.uncertainV2EventsForCurrentAccount(), contains(_eventX));
      expect(secrets.values[keyA], contains(_eventY));

      // 4 & 5. B is cancelled -> relinquishes its operation ownership.
      await gw1.cancelV2Reconciliation(leaseB);

      // 6. Y's durable uncertainty remains!
      expect(gw1.uncertainV2EventsForCurrentAccount(), contains(_eventY));
      expect(secrets.values[keyA], contains(_eventY));

      // 9. Reopening fresh gateway before reconciliation does NOT restore Y!
      await gw1.close();
      final gw2 = _buildGateway(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        currentStaffId: () => _staffA,
        v2Rpc: openRpc,
      );
      await gw2.openForAccount(_staffA);
      final c2 = gw2.openV2Workspace(() => true);
      c2.selectSaved(_prepY);
      expect(c2.canResume, isFalse);

      // 7 & 8. Replacement controller reconciles Y -> Y becomes capturable!
      await c2.checkStatus();
      expect(c2.canResume, isTrue);
      expect(
        gw2.uncertainV2EventsForCurrentAccount(),
        isNot(contains(_eventY)),
      );
      gw2.releaseV2Workspace(c2);
      await gw2.close();

      // --- Part 2: Another genuinely active operation C still owns Y during
      // B's cancellation -> cancellation MUST NOT cause premature release! ---
      String? activeAccount = _staffA;
      final gw3 = _buildGateway(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        currentStaffId: () => activeAccount,
        v2Rpc: openRpc,
      );
      addTearDown(gw3.close);
      await gw3.openForAccount(_staffA);

      final leaseB2 = await gw3.beginV2Reconciliation([_eventY]);
      final leaseC = await gw3.beginV2Reconciliation([_eventY]);

      // Cancel B2 while C is still genuinely active on Y.
      await gw3.cancelV2Reconciliation(leaseB2);

      // Even if another controller receives OPEN for Y while C is still
      // active, Y MUST remain protected because C still owns Y!
      final c3 = gw3.openV2Workspace(() => true);
      c3.selectSaved(_prepY);
      await c3.checkStatus();
      expect(c3.canResume, isFalse);
      expect(secrets.values[keyA], contains(_eventY));

      // Now C completes authoritatively -> Y is finally cleared & capturable!
      await gw3.observeV2DiscoveryAsync([
        _assignedEvent(eventId: _eventY, assignmentId: _assignY, state: 'OPEN'),
      ], lease: leaseC);
      expect(c3.canResume, isTrue);
      gw3.releaseV2Workspace(c3);

      // --- Part 3: Account switch during active discovery causes zero
      // cross-account leakage! ---
      await gw3.beginV2Reconciliation([_eventY]);
      activeAccount = _staffB;
      await gw3.openForAccount(_staffB);
      expect(gw3.uncertainV2EventsForCurrentAccount(), isEmpty);
      final cB = gw3.openV2Workspace(() => true);
      cB.selectSaved(_prepStaffB);
      expect(cB.canResume, isTrue);
      gw3.releaseV2Workspace(cB);
    });
  });
}
