import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hnu_dash_mobile/dash_theme.dart';
import 'package:hnu_dash_mobile/development_scan_policy.dart';
import 'package:hnu_dash_mobile/entry_v2.dart';
import 'package:hnu_dash_mobile/entry_v2_workspace.dart';
import 'package:hnu_dash_mobile/offline_capture.dart';
import 'package:hnu_dash_mobile/offline_roster_metadata.dart';
import 'package:hnu_dash_mobile/offline_v2.dart';
import 'package:hnu_dash_mobile/offline_v2_gateway.dart';
import 'package:hnu_dash_mobile/scan_ingestion.dart';
import 'package:hnu_dash_mobile/secure_attendance_store.dart';
import 'package:hnu_dash_mobile/secure_value_store.dart';
import 'package:hnu_dash_mobile/student_qr_scanner.dart';
import 'package:path/path.dart' as path;
import 'package:sqlite3/sqlite3.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class _MemoryKeys implements SecureValueStore {
  final values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async => values[key] = value;

  @override
  Future<void> delete(String key) async => values.remove(key);
}

const _staffA = '10000000-0000-4000-8000-0000000000a1';
const _staffB = '10000000-0000-4000-8000-0000000000b2';
const _orgId = '20000000-0000-4000-8000-000000000010';
const _event1 = '30000000-0000-4000-8000-000000000001';
const _event2 = '30000000-0000-4000-8000-000000000002';
const _event3 = '30000000-0000-4000-8000-000000000003';
const _event4 = '30000000-0000-4000-8000-000000000004';
const _assign1 = '40000000-0000-4000-8000-000000000001';
const _assign2 = '40000000-0000-4000-8000-000000000002';
const _assign3 = '40000000-0000-4000-8000-000000000003';
const _assign4 = '40000000-0000-4000-8000-000000000004';
const _cp1 = '50000000-0000-4000-8000-000000000001';
const _prep1 = '60000000-0000-4000-8000-000000000001';
const _prep2 = '60000000-0000-4000-8000-000000000002';
const _prep3 = '60000000-0000-4000-8000-000000000003';
const _prep4 = '60000000-0000-4000-8000-000000000004';
const _frozenIso = '2026-12-16T00:00:00.000Z';

V2Scope _v2Scope({String eventId = _event1, String assignmentId = _assign1}) =>
    V2Scope(
      eventId: eventId,
      assignmentId: assignmentId,
      organizationId: _orgId,
      checkpoints: [
        OfflineCheckpoint(
          _cp1,
          'Morning Entry',
          'IN',
          DateTime.utc(2026, 12, 16, 1),
          DateTime.utc(2026, 12, 16, 3),
        ),
      ],
    );

V2Preparation _saveV2Prep(
  SecureAttendanceStore store, {
  required String preparationId,
  String eventId = _event1,
  String assignmentId = _assign1,
  String owner = _staffA,
  String boot = 'boot-1',
  int elapsedMs = 1000,
}) {
  final scope = _v2Scope(eventId: eventId, assignmentId: assignmentId);
  final obs = V2Observation(
    elapsedMs: elapsedMs,
    boot: boot,
    wallAt: '2026-12-16T00:05:00.000Z',
  );
  final req = store.reserveV2Request(scope, obs);
  final prep = V2Preparation.parse(
    {
      'policy_version': 2,
      'preparation_id': preparationId,
      'request_id': req.id,
      'event_id': eventId,
      'organization_id': _orgId,
      'assignment_id': assignmentId,
      'staff_user_id': owner,
      'issued_at': '2026-12-16T00:05:00.000Z',
      'assignment_assigned_at': '2026-12-15T00:00:00.000Z',
      'roster_frozen_at': _frozenIso,
      'event_title': 'Synthetic Assembly $eventId',
      'event_starts_at': '2026-12-16T01:00:00.000Z',
      'event_ends_at': '2026-12-16T04:00:00.000Z',
      'prepared_event_state': 'OPEN',
      'checkpoints': [
        {
          'id': _cp1,
          'label': 'Morning Entry',
          'direction': 'IN',
          'opens_at': '2026-12-16T01:00:00.000Z',
          'closes_at': '2026-12-16T03:00:00.000Z',
        },
      ],
      'replayed': false,
    },
    scope,
    owner,
    req.id,
  );
  final anchor = V2Anchor(
    obs,
    V2Observation(
      elapsedMs: elapsedMs + 200,
      boot: boot,
      wallAt: '2026-12-16T00:05:01.000Z',
    ),
    'original',
  );
  store.saveV2Preparation(req, prep, anchor);
  return prep;
}

OfflinePreparation _savePolicy1Prep(
  SecureAttendanceStore store, {
  required String preparationId,
  String eventId = _event1,
  String assignmentId = _assign1,
  String owner = _staffA,
  String expiresIso = '2026-12-16T03:00:00.000Z',
}) {
  final req = store.offlineRequest(eventId, assignmentId);
  final expires = DateTime.parse(expiresIso).toUtc();
  final cutoff = expires.add(const Duration(hours: 24));
  final parsed = OfflinePreparation.parse(
    {
      'preparation_id': preparationId,
      'request_id': req.id,
      'event_id': eventId,
      'assignment_id': assignmentId,
      'staff_user_id': owner,
      'event_title': 'Synthetic Policy 1 Assembly',
      'event_starts_at': '2026-12-16T00:00:00.000Z',
      'event_ends_at': expires.add(const Duration(hours: 1)).toIso8601String(),
      'issued_at': '2026-12-16T00:05:00.000Z',
      'expires_at': expires.toIso8601String(),
      'upload_cutoff': cutoff.toIso8601String(),
      'checkpoints': [
        {
          'id': _cp1,
          'label': 'Morning Entry',
          'direction': 'IN',
          'opens_at': '2026-12-16T00:00:00.000Z',
          'closes_at': expires.toIso8601String(),
        },
      ],
      'replayed': false,
    },
    eventId: eventId,
    assignmentId: assignmentId,
    staffId: owner,
    requestId: req.id,
  );
  store.saveOfflinePreparation(parsed);
  return parsed;
}

Map<String, dynamic> _rosterPage({
  int policyVersion = 2,
  String preparationId = _prep1,
  String eventId = _event1,
  String assignmentId = _assign1,
  String staffUserId = _staffA,
  String rosterFrozenAt = _frozenIso,
  String serverNow = '2026-12-16T00:10:00.000Z',
  String displayExpiresAt = '2026-12-17T00:10:00.000Z',
  required int totalCount,
  String? nextCursor,
  required List<Map<String, dynamic>> students,
}) => {
  'policy_version': policyVersion,
  'preparation_id': preparationId,
  'event_id': eventId,
  'assignment_id': assignmentId,
  'staff_user_id': staffUserId,
  'roster_frozen_at': rosterFrozenAt,
  'server_now': serverNow,
  'display_expires_at': displayExpiresAt,
  'total_count': totalCount,
  'next_cursor': nextCursor,
  'students': students,
};

void main() {
  late Directory tempDir;
  late _MemoryKeys keys;
  late String dbPath;
  late String legacyPath;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('dash_roster_test_');
    keys = _MemoryKeys();
    dbPath = path.join(tempDir.path, SecureAttendanceStore.databaseFileName);
    legacyPath = path.join(
      tempDir.path,
      SecureAttendanceStore.legacyDatabaseFileName,
    );
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  Future<SecureAttendanceStore> openStore([String owner = _staffA]) =>
      SecureAttendanceStore.open(
        databasePath: dbPath,
        legacyDatabasePath: legacyPath,
        staffUserId: owner,
        keyStore: keys,
      );

  group('SQLCipher additive migration (v4 -> v5)', () {
    test('migrates encrypted v4 store to v5 preserving v1, v2, online and legacy evidence', () async {
      var store = await openStore(_staffA);
      final v2Prep = _saveV2Prep(store, preparationId: _prep1, owner: _staffA);
      final v2Claim = store.createV2Claim(
        preparationId: v2Prep.id,
        checkpointId: _cp1,
        studentId: '00000123456',
        qr: V2Observation(elapsedMs: 1500, boot: 'boot-1'),
        confirmation: V2Observation(elapsedMs: 1600, boot: 'boot-1'),
      );
      await store.close();
      var storeB = await openStore(_staffB);
      final onlinePending = await storeB.createPending(
        eventId: _event1,
        checkpointId: _cp1,
        studentId: '00000123456',
      );
      await storeB.close();

      // Simulate a pre-UX2-roster v4 encrypted database.
      final raw = sqlite3.open(dbPath);
      final key = keys.values[SecureAttendanceStore.encryptionKeyName]!;
      raw.execute("PRAGMA key = \"x'$key'\";");
      raw.execute('DROP TABLE offline_roster_entries;');
      raw.execute('DROP TABLE offline_roster_metadata;');
      raw.execute('PRAGMA user_version = 4;');
      raw.close();

      // Reopen triggers clean additive upgrade to v5.
      store = await openStore(_staffA);
      expect(store.unresolvedV2Claims(v2Prep.id).single.id, v2Claim.id);
      expect(store.rosterMetadataInstallationCounts(), (
        preparations: 0,
        rows: 0,
      ));
      await store.close();
      storeB = await openStore(_staffB);
      expect((await storeB.readPending()).single.scanId, onlinePending.scanId);
      await storeB.close();

      final after = sqlite3.open(dbPath);
      after.execute("PRAGMA key = \"x'$key'\";");
      expect(after.select('PRAGMA user_version;').single.values.single, 5);
      final tables = after
          .select("SELECT name FROM sqlite_master WHERE type = 'table';")
          .map((r) => r['name'])
          .toSet();
      expect(
        tables,
        containsAll(['offline_roster_metadata', 'offline_roster_entries']),
      );
      after.close();
    });
  });

  group('Atomic paginated download, validation & binary C collation', () {
    test('paginates completely, pins bearer, preserves binary C order and rejects partial/invalid datasets', () async {
      final store = await openStore();
      addTearDown(store.close);
      _saveV2Prep(store, preparationId: _prep1);

      final capturedCalls = <Map<String, dynamic>>[];
      final capturedBearers = <String>[];
      final allStudents = [
        // Binary C order: '00000123456' < '001-A' < '001-a' < '123456'
        {
          'student_id': '00000123456',
          'full_name': 'Mikaela S. Alonzo',
          'year_level': 3,
        },
        {
          'student_id': '001-A',
          'full_name': 'Rafael M. Soriano',
          'year_level': 2,
        },
        {
          'student_id': '001-a',
          'full_name': 'Althea P. Navarro',
          'year_level': 4,
        },
        {
          'student_id': '123456',
          'full_name': 'Paolo G. Mendoza',
          'year_level': 1,
        },
      ];

      var clockMs = 10000;
      final outcome = await downloadAndSaveRosterMetadata(
        store: store,
        policyVersion: 2,
        preparationId: _prep1,
        eventId: _event1,
        assignmentId: _assign1,
        staffUserId: _staffA,
        expectedRosterFrozenAt: DateTime.parse(_frozenIso),
        session: () async => const StaffScanSession(
          staffUserId: _staffA,
          accessToken: 'pinned-token-a',
        ),
        shouldContinue: () => true,
        pageLimit: 2,
        clock: () async => V2Observation(elapsedMs: clockMs, boot: 'boot-1'),
        rpc: (name, params, bearer) async {
          expect(name, 'list_offline_preparation_roster_v2');
          capturedCalls.add(Map<String, dynamic>.from(params));
          capturedBearers.add(bearer);
          if (params['p_after_student_id'] == null) {
            // Simulate network latency before page 2 arrives.
            clockMs += 60000;
            return _rosterPage(
              totalCount: 4,
              serverNow: '2026-12-16T00:10:00.000Z',
              displayExpiresAt: '2026-12-17T00:10:00.000Z',
              nextCursor: '001-A',
              students: allStudents.sublist(0, 2),
            );
          }
          expect(params['p_after_student_id'], '001-A');
          return _rosterPage(
            totalCount: 4,
            // Page 2 arrives 60s later on the server: MUST NOT extend deadline!
            serverNow: '2026-12-16T00:11:00.000Z',
            displayExpiresAt: '2026-12-17T00:11:00.000Z',
            nextCursor: null,
            students: allStudents.sublist(2, 4),
          );
        },
      );

      expect(outcome, RosterDownloadOutcome.saved);
      expect(capturedCalls, hasLength(2));
      expect(capturedBearers, ['pinned-token-a', 'pinned-token-a']);

      // Deadline anchored strictly to FIRST dispatch (10000 + 24h), NOT +60s.
      final header = store.readRosterMetadataHeader(
        policyVersion: 2,
        preparationId: _prep1,
      )!;
      expect(header.anchorElapsedMs, 10000);
      expect(header.deadlineElapsedMs, 10000 + 24 * 60 * 60 * 1000);

      // Exact binary C collation lookup: leading zeroes & case preserved.
      final now = V2Observation(elapsedMs: 12000, boot: 'boot-1');
      expect(
        store
            .lookupRosterMetadata(
              policyVersion: 2,
              preparationId: _prep1,
              studentId: '00000123456',
              clockNow: now,
            )
            ?.fullName,
        'Mikaela S. Alonzo',
      );
      expect(
        store
            .lookupRosterMetadata(
              policyVersion: 2,
              preparationId: _prep1,
              studentId: '123456',
              clockNow: now,
            )
            ?.fullName,
        'Paolo G. Mendoza',
      );
      expect(
        store
            .lookupRosterMetadata(
              policyVersion: 2,
              preparationId: _prep1,
              studentId: '001-A',
              clockNow: now,
            )
            ?.fullName,
        'Rafael M. Soriano',
      );
      expect(
        store
            .lookupRosterMetadata(
              policyVersion: 2,
              preparationId: _prep1,
              studentId: '001-a',
              clockNow: now,
            )
            ?.fullName,
        'Althea P. Navarro',
      );

      // Now test atomicity: partial / out-of-order / duplicate / wrong-cursor
      // downloads on a fresh preparation commit ZERO rows.
      _saveV2Prep(
        store,
        preparationId: _prep2,
        eventId: _event2,
        assignmentId: _assign2,
      );

      Future<RosterDownloadOutcome> attemptInvalid(RosterMetadataRpc rpc) =>
          downloadAndSaveRosterMetadata(
            store: store,
            policyVersion: 2,
            preparationId: _prep2,
            eventId: _event2,
            assignmentId: _assign2,
            staffUserId: _staffA,
            expectedRosterFrozenAt: DateTime.parse(_frozenIso),
            session: () async => const StaffScanSession(
              staffUserId: _staffA,
              accessToken: 'tok',
            ),
            shouldContinue: () => true,
            clock: () async => V2Observation(elapsedMs: 20000, boot: 'boot-1'),
            rpc: rpc,
          );

      // 1. Short/partial page count mismatch.
      expect(
        await attemptInvalid(
          (_, _, _) async => _rosterPage(
            preparationId: _prep2,
            eventId: _event2,
            assignmentId: _assign2,
            totalCount: 3,
            nextCursor: null,
            students: allStudents.sublist(0, 2),
          ),
        ),
        RosterDownloadOutcome.invalidResponse,
      );

      // 2. Duplicate / out-of-order ID across pages.
      expect(
        await attemptInvalid(
          (_, params, _) async => params['p_after_student_id'] == null
              ? _rosterPage(
                  preparationId: _prep2,
                  eventId: _event2,
                  assignmentId: _assign2,
                  totalCount: 2,
                  nextCursor: '001-a',
                  students: [allStudents[2]],
                )
              : _rosterPage(
                  preparationId: _prep2,
                  eventId: _event2,
                  assignmentId: _assign2,
                  totalCount: 2,
                  nextCursor: null,
                  students: [allStudents[1]], // '001-A' < '001-a' out of order!
                ),
        ),
        RosterDownloadOutcome.invalidResponse,
      );

      // 3. Oversized roster (> 1,000) rejected completely.
      expect(
        await attemptInvalid(
          (_, _, _) async => _rosterPage(
            preparationId: _prep2,
            eventId: _event2,
            assignmentId: _assign2,
            totalCount: 1001,
            nextCursor: null,
            students: [allStudents[0]],
          ),
        ),
        RosterDownloadOutcome.invalidResponse,
      );

      // 4. Snapshot mismatch against preparation frozen timestamp.
      expect(
        await attemptInvalid(
          (_, _, _) async => _rosterPage(
            preparationId: _prep2,
            eventId: _event2,
            assignmentId: _assign2,
            rosterFrozenAt: '2026-12-16T00:00:01.000Z',
            totalCount: 1,
            nextCursor: null,
            students: [allStudents[0]],
          ),
        ),
        RosterDownloadOutcome.invalidResponse,
      );

      // Zero partial rows ever committed for _prep2.
      expect(
        store.readRosterMetadataHeader(policyVersion: 2, preparationId: _prep2),
        isNull,
      );
    });

    test('rejects a download that expires or reboots before commit and mismatched assignment', () async {
      final store = await openStore();
      addTearDown(store.close);
      _saveV2Prep(store, preparationId: _prep1);
      for (final (boot, elapsed, expected) in [
        ('boot-2', 2000, RosterDownloadOutcome.uncertainClock),
        ('boot-1', 86401000, RosterDownloadOutcome.revokedOrUnavailable),
      ]) {
        var reads = 0;
        final outcome = await downloadAndSaveRosterMetadata(
          store: store,
          policyVersion: 2,
          preparationId: _prep1,
          eventId: _event1,
          assignmentId: _assign1,
          staffUserId: _staffA,
          session: () async =>
              const StaffScanSession(staffUserId: _staffA, accessToken: 'tok'),
          shouldContinue: () => true,
          clock: () async => reads++ == 0
              ? V2Observation(elapsedMs: 1000, boot: 'boot-1')
              : V2Observation(elapsedMs: elapsed, boot: boot),
          rpc: (_, _, _) async => _rosterPage(
            totalCount: 1,
            students: [
              {
                'student_id': 'SYNTHETIC-001',
                'full_name': 'Synthetic Student',
                'year_level': 3,
              },
            ],
          ),
        );
        expect(outcome, expected);
        expect(store.rosterMetadataInstallationCounts(), (
          preparations: 0,
          rows: 0,
        ));
      }
      expect(
        () => store.saveRosterMetadata(
          policyVersion: 2,
          preparationId: _prep1,
          eventId: _event1,
          assignmentId: _assign2,
          rosterFrozenAt: _frozenIso,
          anchorBoot: 'boot-1',
          anchorElapsedMs: 1000,
          deadlineElapsedMs: 2000,
          entries: const [
            OfflineRosterStudent(
              studentId: 'SYNTHETIC-001',
              fullName: 'Synthetic Student',
              yearLevel: 3,
            ),
          ],
        ),
        throwsStateError,
      );
      expect(store.rosterMetadataInstallationCounts(), (
        preparations: 0,
        rows: 0,
      ));
    });

    test(
      'active roster response is discarded after collection scope changes',
      () async {
        final store = await openStore();
        addTearDown(store.close);
        _saveV2Prep(store, preparationId: _prep1);
        final entered = Completer<void>();
        final reply = Completer<dynamic>();
        final controller = OfflineV2Controller(
          store: store,
          currentStaffId: () => _staffA,
          accountEpoch: () => 1,
          liveSession: () async =>
              const StaffScanSession(staffUserId: _staffA, accessToken: 'tok'),
          foreground: () => true,
          rpc: (_, _, _) async => fail('attendance RPC must not be called'),
          rosterRpc: (_, _, _) {
            entered.complete();
            return reply.future;
          },
          clock: () async => V2Observation(elapsedMs: 2000, boot: 'boot-1'),
        );
        controller.selectSaved(_prep1);
        controller.resume();
        final request = controller.revalidateCollectingRoster();
        await entered.future;
        controller.stop();
        reply.complete(
          _rosterPage(
            totalCount: 1,
            students: [
              {
                'student_id': 'SYNTHETIC-001',
                'full_name': 'Synthetic Student',
                'year_level': 3,
              },
            ],
          ),
        );
        expect(await request, RosterDownloadOutcome.transportOrInterrupted);
        expect(store.rosterMetadataInstallationCounts(), (
          preparations: 0,
          rows: 0,
        ));
      },
    );

    test('enforces installation cap of max 3 cached preparations and 3,000 rows without touching evidence', () async {
      final store = await openStore();
      addTearDown(store.close);

      List<OfflineRosterStudent> makeRoster(String prefix, int count) => [
        for (var i = 0; i < count; i++)
          OfflineRosterStudent(
            studentId: '$prefix-${i.toString().padLeft(4, '0')}',
            fullName: 'Synthetic Student $prefix $i',
            yearLevel: (i % 4) + 1,
          ),
      ];

      final preps = [
        (_prep1, _event1, _assign1, 'P1'),
        (_prep2, _event2, _assign2, 'P2'),
        (_prep3, _event3, _assign3, 'P3'),
        (_prep4, _event4, _assign4, 'P4'),
      ];
      for (final (prepId, eventId, assignId, _) in preps) {
        _saveV2Prep(
          store,
          preparationId: prepId,
          eventId: eventId,
          assignmentId: assignId,
        );
      }
      // Create an unresolved offline claim on _prep1 before it is evicted from cache.
      final claim1 = store.createV2Claim(
        preparationId: _prep1,
        checkpointId: _cp1,
        studentId: '00000123456',
        qr: V2Observation(elapsedMs: 1500, boot: 'boot-1'),
        confirmation: V2Observation(elapsedMs: 1600, boot: 'boot-1'),
      );

      // Fill installation to exact cap: 3 preparations, 3,000 rows.
      for (var i = 0; i < 3; i++) {
        final (prepId, eventId, assignId, prefix) = preps[i];
        store.saveRosterMetadata(
          policyVersion: 2,
          preparationId: prepId,
          eventId: eventId,
          assignmentId: assignId,
          rosterFrozenAt: _frozenIso,
          anchorBoot: 'boot-1',
          anchorElapsedMs: 1000,
          deadlineElapsedMs: 50000,
          entries: makeRoster(prefix, 1000),
        );
      }
      expect(store.rosterMetadataInstallationCounts(), (
        preparations: 3,
        rows: 3000,
      ));

      // 4th preparation evicts oldest display cache (_prep1) while keeping cap <= 3 / <= 3,000.
      store.saveRosterMetadata(
        policyVersion: 2,
        preparationId: _prep4,
        eventId: _event4,
        assignmentId: _assign4,
        rosterFrozenAt: _frozenIso,
        anchorBoot: 'boot-1',
        anchorElapsedMs: 1000,
        deadlineElapsedMs: 50000,
        entries: makeRoster('P4', 1000),
      );
      expect(store.rosterMetadataInstallationCounts(), (
        preparations: 3,
        rows: 3000,
      ));
      expect(
        store.readRosterMetadataHeader(policyVersion: 2, preparationId: _prep1),
        isNull,
      );
      // Unresolved evidence on _prep1 is 100% preserved!
      expect(store.unresolvedV2Claims(_prep1).single.id, claim1.id);
    });
  });

  group('Expiry, uncertain clock, reboot, revocation, account fencing & recovery', () {
    test('fails closed on uncertain elapsed time, reboot and conservative P1/P2 expiry; fresh download replaces metadata deadline only', () async {
      final store = await openStore();
      addTearDown(store.close);
      _saveV2Prep(store, preparationId: _prep1);
      final originalAnchorJson = jsonEncode(
        store.readV2Preparation(_prep1).anchor.toJson(),
      );

      // Uncertain clock at download dispatch fails closed (no rows stored).
      expect(
        await downloadAndSaveRosterMetadata(
          store: store,
          policyVersion: 2,
          preparationId: _prep1,
          eventId: _event1,
          assignmentId: _assign1,
          staffUserId: _staffA,
          expectedRosterFrozenAt: DateTime.parse(_frozenIso),
          session: () async =>
              const StaffScanSession(staffUserId: _staffA, accessToken: 'tok'),
          shouldContinue: () => true,
          clock: () async => V2Observation(wallAt: '2026-12-16T00:10:00Z'),
          rpc: (_, _, _) async => fail('must not dispatch with unknown clock'),
        ),
        RosterDownloadOutcome.uncertainClock,
      );

      // Policy 1 lease expiry test on a separate owner (policy isolation guard
      // prevents mixing unsettled Policy 1 and Policy 2 for the same owner).
      final storeP1 = await openStore(_staffB);
      addTearDown(storeP1.close);
      _savePolicy1Prep(
        storeP1,
        preparationId: _prep2,
        eventId: _event2,
        assignmentId: _assign2,
        owner: _staffB,
        expiresIso: '2026-12-16T01:00:00.000Z',
      );
      expect(
        await downloadAndSaveRosterMetadata(
          store: storeP1,
          policyVersion: 1,
          preparationId: _prep2,
          eventId: _event2,
          assignmentId: _assign2,
          staffUserId: _staffB,
          expectedLeaseExpiry: DateTime.utc(2026, 12, 16, 1),
          session: () async =>
              const StaffScanSession(staffUserId: _staffB, accessToken: 'tok'),
          shouldContinue: () => true,
          clock: () async => V2Observation(elapsedMs: 5000, boot: 'boot-1'),
          rpc: (_, _, _) async => _rosterPage(
            policyVersion: 1,
            preparationId: _prep2,
            eventId: _event2,
            assignmentId: _assign2,
            staffUserId: _staffB,
            serverNow: '2026-12-16T00:59:00.000Z',
            displayExpiresAt: '2026-12-16T01:00:00.000Z',
            totalCount: 1,
            students: [
              {
                'student_id': '00000123456',
                'full_name': 'Mikaela S. Alonzo',
                'year_level': 3,
              },
            ],
          ),
        ),
        RosterDownloadOutcome.saved,
      );

      // Before lease expiry (5000 + 60000 = 65000): resolves.
      expect(
        storeP1
            .lookupRosterMetadata(
              policyVersion: 1,
              preparationId: _prep2,
              studentId: '00000123456',
              clockNow: V2Observation(elapsedMs: 64999, boot: 'boot-1'),
            )
            ?.fullName,
        'Mikaela S. Alonzo',
      );
      // Uncertain elapsed time (null or backwards) fails closed.
      expect(
        storeP1.lookupRosterMetadata(
          policyVersion: 1,
          preparationId: _prep2,
          studentId: '00000123456',
          clockNow: V2Observation(boot: 'boot-1'),
        ),
        isNull,
      );
      expect(
        storeP1.lookupRosterMetadata(
          policyVersion: 1,
          preparationId: _prep2,
          studentId: '00000123456',
          clockNow: V2Observation(elapsedMs: 4000, boot: 'boot-1'),
        ),
        isNull,
      );
      // At/past deadline: fails closed and removes expired metadata.
      expect(
        storeP1.lookupRosterMetadata(
          policyVersion: 1,
          preparationId: _prep2,
          studentId: '00000123456',
          clockNow: V2Observation(elapsedMs: 65000, boot: 'boot-1'),
        ),
        isNull,
      );
      expect(
        storeP1.readRosterMetadataHeader(
          policyVersion: 1,
          preparationId: _prep2,
        ),
        isNull,
      );

      // Policy 2 reboot & fresh deadline replacement without changing capture anchor.
      store.saveRosterMetadata(
        policyVersion: 2,
        preparationId: _prep1,
        eventId: _event1,
        assignmentId: _assign1,
        rosterFrozenAt: _frozenIso,
        anchorBoot: 'boot-1',
        anchorElapsedMs: 1000,
        deadlineElapsedMs: 2000,
        entries: const [
          OfflineRosterStudent(
            studentId: '00000123456',
            fullName: 'Mikaela S. Alonzo',
            yearLevel: 3,
          ),
        ],
      );
      // Reboot ('boot-2') fails closed and removes stale metadata.
      expect(
        store.lookupRosterMetadata(
          policyVersion: 2,
          preparationId: _prep1,
          studentId: '00000123456',
          clockNow: V2Observation(elapsedMs: 1500, boot: 'boot-2'),
        ),
        isNull,
      );
      expect(
        store.readRosterMetadataHeader(policyVersion: 2, preparationId: _prep1),
        isNull,
      );

      // Fresh authorized download replaces metadata deadline ONLY; capture anchor unchanged.
      expect(
        await downloadAndSaveRosterMetadata(
          store: store,
          policyVersion: 2,
          preparationId: _prep1,
          eventId: _event1,
          assignmentId: _assign1,
          staffUserId: _staffA,
          expectedRosterFrozenAt: DateTime.parse(_frozenIso),
          session: () async =>
              const StaffScanSession(staffUserId: _staffA, accessToken: 'tok'),
          shouldContinue: () => true,
          clock: () async => V2Observation(elapsedMs: 3000, boot: 'boot-2'),
          rpc: (_, _, _) async => _rosterPage(
            totalCount: 1,
            students: [
              {
                'student_id': '00000123456',
                'full_name': 'Mikaela S. Alonzo',
                'year_level': 3,
              },
            ],
          ),
        ),
        RosterDownloadOutcome.saved,
      );
      expect(
        store
            .lookupRosterMetadata(
              policyVersion: 2,
              preparationId: _prep1,
              studentId: '00000123456',
              clockNow: V2Observation(elapsedMs: 4000, boot: 'boot-2'),
            )
            ?.fullName,
        'Mikaela S. Alonzo',
      );
      expect(
        jsonEncode(store.readV2Preparation(_prep1).anchor.toJson()),
        originalAnchorJson,
      );
    });

    test('clears metadata on account switch, sign-out, revocation (42501), terminal status and completion intent while preserving evidence', () async {
      var storeA = await openStore(_staffA);
      _saveV2Prep(storeA, preparationId: _prep1, owner: _staffA);
      final claimA = storeA.createV2Claim(
        preparationId: _prep1,
        checkpointId: _cp1,
        studentId: '00000123456',
        qr: V2Observation(elapsedMs: 1500, boot: 'boot-1'),
        confirmation: V2Observation(elapsedMs: 1600, boot: 'boot-1'),
      );
      storeA.saveRosterMetadata(
        policyVersion: 2,
        preparationId: _prep1,
        eventId: _event1,
        assignmentId: _assign1,
        rosterFrozenAt: _frozenIso,
        anchorBoot: 'boot-1',
        anchorElapsedMs: 1000,
        deadlineElapsedMs: 50000,
        entries: const [
          OfflineRosterStudent(
            studentId: '00000123456',
            fullName: 'Mikaela S. Alonzo',
            yearLevel: 3,
          ),
        ],
      );

      // Transport error does NOT clear valid cached metadata.
      expect(
        await downloadAndSaveRosterMetadata(
          store: storeA,
          policyVersion: 2,
          preparationId: _prep1,
          eventId: _event1,
          assignmentId: _assign1,
          staffUserId: _staffA,
          expectedRosterFrozenAt: DateTime.parse(_frozenIso),
          session: () async =>
              const StaffScanSession(staffUserId: _staffA, accessToken: 'tok'),
          shouldContinue: () => true,
          clock: () async => V2Observation(elapsedMs: 2000, boot: 'boot-1'),
          rpc: (_, _, _) async => throw const SocketException('offline'),
        ),
        RosterDownloadOutcome.transportOrInterrupted,
      );
      expect(
        storeA.readRosterMetadataHeader(
          policyVersion: 2,
          preparationId: _prep1,
        ),
        isNotNull,
      );

      // Known revocation (42501) clears metadata ONLY; unresolved claim preserved.
      expect(
        await downloadAndSaveRosterMetadata(
          store: storeA,
          policyVersion: 2,
          preparationId: _prep1,
          eventId: _event1,
          assignmentId: _assign1,
          staffUserId: _staffA,
          expectedRosterFrozenAt: DateTime.parse(_frozenIso),
          session: () async =>
              const StaffScanSession(staffUserId: _staffA, accessToken: 'tok'),
          shouldContinue: () => true,
          clock: () async => V2Observation(elapsedMs: 2000, boot: 'boot-1'),
          rpc: (_, _, _) async => throw const PostgrestException(
            message: 'Roster metadata not permitted',
            code: '42501',
          ),
        ),
        RosterDownloadOutcome.revokedOrUnavailable,
      );
      expect(
        storeA.readRosterMetadataHeader(
          policyVersion: 2,
          preparationId: _prep1,
        ),
        isNull,
      );
      expect(storeA.unresolvedV2Claims(_prep1).single.id, claimA.id);

      // Re-cache, then switch to Account B -> clears Account A's metadata,
      // preserves Account A's evidence when A returns!
      storeA.saveRosterMetadata(
        policyVersion: 2,
        preparationId: _prep1,
        eventId: _event1,
        assignmentId: _assign1,
        rosterFrozenAt: _frozenIso,
        anchorBoot: 'boot-1',
        anchorElapsedMs: 1000,
        deadlineElapsedMs: 50000,
        entries: const [
          OfflineRosterStudent(
            studentId: '00000123456',
            fullName: 'Mikaela S. Alonzo',
            yearLevel: 3,
          ),
        ],
      );
      await storeA.close();

      final storeB = await openStore(_staffB);
      expect(storeB.rosterMetadataInstallationCounts(), (
        preparations: 0,
        rows: 0,
      ));
      await storeB.close();

      storeA = await openStore(_staffA);
      expect(
        storeA.readRosterMetadataHeader(
          policyVersion: 2,
          preparationId: _prep1,
        ),
        isNull,
      );
      expect(storeA.unresolvedV2Claims(_prep1).single.id, claimA.id);

      // Terminal status (SYNCING) and Policy 1 completion intent clear metadata only.
      storeA.saveRosterMetadata(
        policyVersion: 2,
        preparationId: _prep1,
        eventId: _event1,
        assignmentId: _assign1,
        rosterFrozenAt: _frozenIso,
        anchorBoot: 'boot-1',
        anchorElapsedMs: 1000,
        deadlineElapsedMs: 50000,
        entries: const [
          OfflineRosterStudent(
            studentId: '00000123456',
            fullName: 'Mikaela S. Alonzo',
            yearLevel: 3,
          ),
        ],
      );
      storeA.recordV2Status(
        _prep1,
        V2Status.parse({
          'policy_version': 2,
          'preparation_id': _prep1,
          'event_state': 'SYNCING',
          'disposition': null,
          'uploaded_count': 0,
          'sealed': false,
          'sync_deadline': '2026-12-17T00:00:00.000Z',
        }, _prep1),
      );
      expect(
        storeA.readRosterMetadataHeader(
          policyVersion: 2,
          preparationId: _prep1,
        ),
        isNull,
      );
      expect(storeA.unresolvedV2Claims(_prep1).single.id, claimA.id);
      await storeA.close();

      // Policy 1 completion intent clears Policy 1 metadata cleanly.
      final storeP1 = await openStore(_staffB);
      _savePolicy1Prep(
        storeP1,
        preparationId: _prep2,
        eventId: _event2,
        assignmentId: _assign2,
        owner: _staffB,
      );
      storeP1.saveRosterMetadata(
        policyVersion: 1,
        preparationId: _prep2,
        eventId: _event2,
        assignmentId: _assign2,
        rosterFrozenAt: _frozenIso,
        anchorBoot: 'boot-1',
        anchorElapsedMs: 1000,
        deadlineElapsedMs: 50000,
        entries: const [
          OfflineRosterStudent(
            studentId: '00000123456',
            fullName: 'Mikaela S. Alonzo',
            yearLevel: 3,
          ),
        ],
      );
      storeP1.persistCompletionIntent(_prep2, 0);
      expect(
        storeP1.readRosterMetadataHeader(
          policyVersion: 1,
          preparationId: _prep2,
        ),
        isNull,
      );
      expect(storeP1.preparationSummary(_prep2).intent, 0);
      await storeP1.close();
    });
  });

  group('Confirmation display, nonblocking fallback, equivalent evidence & zero leakage', () {
    testWidgets(
      'EntryV2Workspace displays frozen name/year during confirmation, falls back nonblockingly, hides on background, and never leaks PII into claims/UI messages',
      (tester) async {
        tester.view.physicalSize = const Size(412, 892);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final store = (await tester.runAsync(() => openStore()))!;
        addTearDown(() => tester.runAsync(store.close));
        final prep = _saveV2Prep(store, preparationId: _prep1);
        final matchedId = closedAlpha ? '2024-004821' : '00000123456';
        final unmatchedId = closedAlpha ? '2024-009999' : 'SYNTHETIC-0002';
        store.saveRosterMetadata(
          policyVersion: 2,
          preparationId: prep.id,
          eventId: _event1,
          assignmentId: _assign1,
          rosterFrozenAt: _frozenIso,
          anchorBoot: 'boot-1',
          anchorElapsedMs: 1000,
          deadlineElapsedMs: 500000,
          entries: [
            OfflineRosterStudent(
              studentId: matchedId,
              fullName: 'Mikaela S. Alonzo',
              yearLevel: 3,
            ),
          ],
        );

        var currentClockMs = 5000;
        final connectivity = StreamController<bool>.broadcast();
        addTearDown(connectivity.close);
        final rosterResponse = Completer<dynamic>();
        var rosterCalls = 0;
        final controller = OfflineV2Controller(
          store: store,
          currentStaffId: () => _staffA,
          accountEpoch: () => 1,
          liveSession: () async =>
              const StaffScanSession(staffUserId: _staffA, accessToken: 'tok'),
          foreground: () => true,
          rpc: (_, _, _) async => throw UnimplementedError(),
          rosterRpc: (name, params, bearer) {
            expect(name, 'list_offline_preparation_roster_v2');
            expect(params['p_preparation_id'], prep.id);
            expect(bearer, 'tok');
            rosterCalls++;
            return rosterResponse.future;
          },
          clock: () async => V2Observation(
            elapsedMs: currentClockMs,
            boot: 'boot-1',
            wallAt: '2026-12-16T01:30:00.000Z',
          ),
        );
        final discovery = V2Discovery(
          owner: _staffA,
          available: () => true,
          session: () async =>
              const StaffScanSession(staffUserId: _staffA, accessToken: 'tok'),
          rpc: (_, _, _) async => const [],
        );
        final authChanges = StreamController<String?>.broadcast();
        addTearDown(authChanges.close);

        late ValueChanged<String?> emitQr;
        await tester.pumpWidget(
          MaterialApp(
            theme: dashTheme(Brightness.dark),
            home: EntryV2Workspace(
              controller: controller,
              discovery: discovery,
              accountChanges: authChanges.stream,
              connectivityChanges: connectivity.stream,
              initialPreparationId: prep.id,
              initialOrganizationNames: const {
                _orgId: 'Society of Computing Scholars',
              },
              autoResumeCapture: true,
              focusedMode: true,
              scannerBuilder: (_, onValue, _) {
                emitQr = onValue;
                return const ColoredBox(color: Colors.black);
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Open continuous scanner from resumed preparation.
        await tester.scrollUntilVisible(find.text('Open QR scanner'), 120);
        await tester.ensureVisible(find.text('Open QR scanner'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Open QR scanner'));
        await tester.pumpAndSettle();

        // 1. Matched student displays frozen name + year level prominently.
        emitQr(matchedId);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('scanner-student-identity-resolved')),
          findsOneWidget,
        );
        expect(find.text('Mikaela S. Alonzo'), findsOneWidget);
        expect(find.text('3rd Year'), findsOneWidget);
        expect(find.text(maskStudentId(matchedId)), findsOneWidget);
        // Raw full ID must never be disclosed in UI.
        expect(find.text(matchedId), findsNothing);

        // An already-visible name must not survive its display deadline.
        // The pending scan remains confirmable with the honest fallback.
        currentClockMs = 500000;
        await tester.pump(const Duration(milliseconds: 495000));
        await tester.pumpAndSettle();
        expect(find.text('Mikaela S. Alonzo'), findsNothing);
        expect(find.text('Student details unavailable'), findsOneWidget);

        await tester.ensureVisible(find.text('Save & scan next'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Save & scan next'));
        await tester.pumpAndSettle();

        // 2. Unmatched student (not in frozen metadata) is nonblocking!
        emitQr(unmatchedId);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('scanner-student-identity-unavailable')),
          findsOneWidget,
        );
        expect(find.text('Student details unavailable'), findsOneWidget);
        await tester.ensureVisible(find.text('Save & scan next'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Save & scan next'));
        await tester.pumpAndSettle();

        // 3. Backgrounding immediately hides visible identity and dismisses scanner.
        store.saveRosterMetadata(
          policyVersion: 2,
          preparationId: prep.id,
          eventId: _event1,
          assignmentId: _assign1,
          rosterFrozenAt: _frozenIso,
          anchorBoot: 'boot-1',
          anchorElapsedMs: currentClockMs,
          deadlineElapsedMs: currentClockMs + 500000,
          entries: [
            OfflineRosterStudent(
              studentId: matchedId,
              fullName: 'Mikaela S. Alonzo',
              yearLevel: 3,
            ),
          ],
        );
        emitQr(matchedId);
        await tester.pumpAndSettle();
        expect(find.text('Mikaela S. Alonzo'), findsOneWidget);

        connectivity.add(false);
        connectivity.add(true);
        await tester.pump();
        expect(rosterCalls, 1);
        connectivity.add(false);
        connectivity.add(true);
        await tester.pump();
        expect(rosterCalls, 1); // Deduplicate a restoration while in flight.

        // Local confirmation is independent of the outstanding network read.
        await tester.ensureVisible(find.text('Save & scan next'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Save & scan next'));
        await tester.pumpAndSettle();
        expect(store.unresolvedV2Claims(prep.id), hasLength(3));
        expect(rosterResponse.isCompleted, isFalse);

        emitQr(matchedId);
        await tester.pumpAndSettle();
        expect(find.text('Mikaela S. Alonzo'), findsOneWidget);
        rosterResponse.completeError(
          const PostgrestException(message: 'Denied', code: '42501'),
        );
        await tester.pumpAndSettle();
        expect(find.text('Mikaela S. Alonzo'), findsNothing);
        expect(find.text('Student details unavailable'), findsOneWidget);
        expect(store.unresolvedV2Claims(prep.id), hasLength(3));
        expect(controller.collecting, isTrue);
        expect(
          store.readRosterMetadataHeader(
            policyVersion: 2,
            preparationId: prep.id,
          ),
          isNull,
        );
        await tester.ensureVisible(find.text('Cancel'));
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();

        store.saveRosterMetadata(
          policyVersion: 2,
          preparationId: prep.id,
          eventId: _event1,
          assignmentId: _assign1,
          rosterFrozenAt: _frozenIso,
          anchorBoot: 'boot-1',
          anchorElapsedMs: currentClockMs,
          deadlineElapsedMs: currentClockMs + 500000,
          entries: [
            OfflineRosterStudent(
              studentId: matchedId,
              fullName: 'Mikaela S. Alonzo',
              yearLevel: 3,
            ),
          ],
        );
        emitQr(matchedId);
        await tester.pumpAndSettle();
        expect(find.text('Mikaela S. Alonzo'), findsOneWidget);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        await tester.pump();
        expect(find.text('Mikaela S. Alonzo'), findsNothing);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump();
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();
        expect(find.text('Mikaela S. Alonzo'), findsNothing);

        // 4. Verify equivalent evidence payloads & zero PII leakage into claims/messages!
        final claims = store.unresolvedV2Claims(prep.id);
        expect(claims, hasLength(3));
        final withMeta = claims[0];
        final withoutMeta = claims[1];
        expect(
          withMeta.parameters.keys.toSet(),
          equals(withoutMeta.parameters.keys.toSet()),
        );
        expect(
          withMeta.parameters.keys.toSet(),
          equals({
            'p_capture_id',
            'p_preparation_id',
            'p_checkpoint_id',
            'p_student_id',
            'p_clock',
          }),
        );
        expect(withMeta.payload, isNot(contains('Mikaela')));
        expect(withMeta.payload, isNot(contains('Alonzo')));
        expect(withMeta.payload, isNot(contains('3rd Year')));
        expect(withMeta.payload, isNot(contains('year_level')));
      },
    );

    test('gateway sign-out clears roster metadata only while preserving unresolved Policy 1 claims and late responses are fenced', () async {
      final lateGate = Completer<void>();
      final matchedId = closedAlpha ? '2024-004821' : '00000123456';

      final nowUtc = DateTime.now().toUtc();
      final startsUtc = nowUtc.subtract(const Duration(minutes: 10));
      final endsUtc = nowUtc.add(const Duration(hours: 4));
      final expiresUtc = nowUtc.add(const Duration(hours: 2));
      final cutoffUtc = expiresUtc.add(const Duration(hours: 24));
      final gateway = SupabaseStaffScanGateway.test(
        currentStaffId: () => _staffA,
        currentSession: () async => const StaffScanSession(
          staffUserId: _staffA,
          accessToken: 'tok-$_staffA',
        ),
        ingest: (_, _) async => throw UnimplementedError(),
        prepare: (params, _) async => {
          'preparation_id': _prep1,
          'request_id': params['p_request_id'],
          'event_id': _event1,
          'assignment_id': _assign1,
          'staff_user_id': _staffA,
          'event_title': 'Synthetic Policy 1 Assembly',
          'event_starts_at': startsUtc.toIso8601String(),
          'event_ends_at': endsUtc.toIso8601String(),
          'issued_at': nowUtc.toIso8601String(),
          'expires_at': expiresUtc.toIso8601String(),
          'upload_cutoff': cutoffUtc.toIso8601String(),
          'checkpoints': [
            {
              'id': _cp1,
              'label': 'Morning Entry',
              'direction': 'IN',
              'opens_at': startsUtc.toIso8601String(),
              'closes_at': expiresUtc.toIso8601String(),
            },
          ],
          'replayed': false,
        },
        rosterRpc: (name, params, bearer) async {
          expect(name, 'list_offline_preparation_roster');
          expect(bearer, 'tok-$_staffA');
          return _rosterPage(
            policyVersion: 1,
            preparationId: _prep1,
            eventId: _event1,
            assignmentId: _assign1,
            serverNow: nowUtc.toIso8601String(),
            displayExpiresAt: expiresUtc.toIso8601String(),
            totalCount: 1,
            students: [
              {
                'student_id': matchedId,
                'full_name': 'Mikaela S. Alonzo',
                'year_level': 3,
              },
            ],
          );
        },
        rosterClock: () async =>
            V2Observation(elapsedMs: 10000, boot: 'boot-1'),
        openStore: openStore,
      );
      addTearDown(gateway.close);

      await gateway.openForAccount(_staffA);
      final msg = await gateway.prepareOffline(
        eventId: _event1,
        assignmentId: _assign1,
        title: 'Synthetic Policy 1 Assembly',
        starts: startsUtc,
        ends: endsUtc,
        cutoff: cutoffUtc,
        checkpoints: [
          OfflineCheckpoint(_cp1, 'Morning Entry', 'IN', startsUtc, expiresUtc),
        ],
      );
      expect(msg, contains('Event saved for offline scanning'));

      // Roster metadata automatically downloaded & lookup resolves.
      final student = await gateway.lookupOfflineRosterStudent(
        _prep1,
        matchedId,
      );
      expect(student?.fullName, 'Mikaela S. Alonzo');
      expect(student?.yearLevelLabel, '3rd Year');

      // Capture a Policy 1 offline claim — zero PII in claim payload.
      final claim = gateway.captureOffline(
        preparationId: _prep1,
        checkpointId: _cp1,
        studentId: matchedId,
      );
      expect(
        claim.parameters.keys.toSet(),
        equals({
          'p_capture_id',
          'p_preparation_id',
          'p_checkpoint_id',
          'p_student_id',
          'p_claimed_at',
        }),
      );
      expect(jsonEncode(claim.parameters), isNot(contains('Mikaela')));

      // Sign-out clears metadata ONLY; queued claim remains preserved on reopen!
      gateway.clearRosterMetadataForAccountChange();
      await gateway.close();

      await gateway.openForAccount(_staffA);
      expect(gateway.offlineCounts().queued, 1);
      final storeCheck = await openStore(_staffA);
      addTearDown(storeCheck.close);
      expect(
        storeCheck.readRosterMetadataHeader(
          policyVersion: 1,
          preparationId: _prep1,
        ),
        isNull,
      );

      // Late RPC response after account change is fenced and never committed.
      var active = true;
      final future = downloadAndSaveRosterMetadata(
        store: storeCheck,
        policyVersion: 1,
        preparationId: _prep1,
        eventId: _event1,
        assignmentId: _assign1,
        staffUserId: _staffA,
        session: () async =>
            const StaffScanSession(staffUserId: _staffA, accessToken: 'tok'),
        shouldContinue: () => active,
        clock: () async => V2Observation(elapsedMs: 10000, boot: 'boot-1'),
        rpc: (_, _, _) async {
          await lateGate.future;
          return _rosterPage(
            policyVersion: 1,
            preparationId: _prep1,
            eventId: _event1,
            assignmentId: _assign1,
            serverNow: '2026-12-16T00:10:00.000Z',
            displayExpiresAt: '2099-12-16T02:00:00.000Z',
            totalCount: 1,
            students: [
              {
                'student_id': matchedId,
                'full_name': 'Late Response Student',
                'year_level': 2,
              },
            ],
          );
        },
      );
      active = false;
      lateGate.complete();
      expect(await future, RosterDownloadOutcome.transportOrInterrupted);
      expect(
        storeCheck.readRosterMetadataHeader(
          policyVersion: 1,
          preparationId: _prep1,
        ),
        isNull,
      );
    });

    testWidgets(
      'EntryV2Workspace resume-time roster revalidation does not block resuming local collection offline',
      (tester) async {
        tester.view.physicalSize = const Size(412, 892);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final store = (await tester.runAsync(() => openStore()))!;
        addTearDown(() => tester.runAsync(store.close));
        final prep = _saveV2Prep(store, preparationId: _prep1);
        final connectivity = StreamController<bool>.broadcast();
        addTearDown(connectivity.close);
        final stalledIdleRoster = Completer<dynamic>();
        final reconnectRoster = Completer<dynamic>();
        var rosterCalls = 0;
        final controller = OfflineV2Controller(
          store: store,
          currentStaffId: () => _staffA,
          accountEpoch: () => 1,
          liveSession: () async =>
              const StaffScanSession(staffUserId: _staffA, accessToken: 'tok'),
          foreground: () => true,
          rpc: (_, _, _) async => throw UnimplementedError(),
          rosterRpc: (_, _, _) {
            rosterCalls++;
            return rosterCalls == 1
                ? stalledIdleRoster.future
                : reconnectRoster.future;
          },
          clock: () async => V2Observation(
            elapsedMs: 5000,
            boot: 'boot-1',
            wallAt: '2026-12-16T01:30:00.000Z',
          ),
        );
        final discovery = V2Discovery(
          owner: _staffA,
          available: () => true,
          session: () async =>
              const StaffScanSession(staffUserId: _staffA, accessToken: 'tok'),
          rpc: (_, _, _) async => const [],
        );
        final authChanges = StreamController<String?>.broadcast();
        addTearDown(authChanges.close);

        await tester.pumpWidget(
          MaterialApp(
            theme: dashTheme(Brightness.dark),
            home: EntryV2Workspace(
              controller: controller,
              discovery: discovery,
              accountChanges: authChanges.stream,
              connectivityChanges: connectivity.stream,
              initialPreparationId: prep.id,
              initialOrganizationNames: const {
                _orgId: 'Society of Computing Scholars',
              },
              focusedMode: true,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Background and resume while idle: triggers non-exclusive roster refresh.
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump();
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pump();
        expect(rosterCalls, 1);

        // Even while roster revalidation is stalled/offline, Resume local collection succeeds.
        final resumeButton = find.text('Continue scanning');
        await tester.scrollUntilVisible(resumeButton, 120);
        await tester.ensureVisible(resumeButton);
        await tester.tap(resumeButton);
        await tester.pumpAndSettle();
        expect(controller.collecting, isTrue);
        expect(find.textContaining('not confirmed'), findsNothing);

        // Connectivity returning while the fenced idle refresh is still stalled
        // must immediately allow revalidateCollectingRoster() to run.
        connectivity.add(true);
        await tester.pump();
        expect(rosterCalls, 2);

        // Late resolution of the fenced idle refresh cannot write stale metadata.
        stalledIdleRoster.complete(
          _rosterPage(
            policyVersion: 2,
            preparationId: prep.id,
            eventId: _event1,
            assignmentId: _assign1,
            serverNow: '2026-12-16T00:10:00.000Z',
            displayExpiresAt: '2099-12-16T02:00:00.000Z',
            totalCount: 1,
            students: const [
              {
                'student_id': '00000123456',
                'full_name': 'Stale Idle Student',
                'year_level': 2,
              },
            ],
          ),
        );
        reconnectRoster.completeError(
          const PostgrestException(message: 'Denied', code: '42501'),
        );
        await tester.pumpAndSettle();
        expect(
          store.readRosterMetadataHeader(
            policyVersion: 2,
            preparationId: prep.id,
          ),
          isNull,
        );
      },
    );
  });
}
