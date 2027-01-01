import 'dart:async';
import 'dart:convert';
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
import 'package:hnu_dash_mobile/staff_invitations.dart';
import 'package:hnu_dash_mobile/staff_workspace.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as path;
import 'package:sqlite3/sqlite3.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'offline_fixture.dart';
import 'offline_v2_fixture_workspace.dart';

const organization = '91000000-0000-4000-8000-000000000001';
const eventV2 = '92000000-0000-4000-8000-000000000001';
const assignmentV2 = '93000000-0000-4000-8000-000000000001';
const preparationV2 = '94000000-0000-4000-8000-000000000001';
const checkpointV2 = '95000000-0000-4000-8000-000000000001';
const checkpointV2Out = '95000000-0000-4000-8000-000000000002';
final issued = DateTime.utc(2027, 1, 1);
final scope = V2Scope(
  eventId: eventV2,
  assignmentId: assignmentV2,
  organizationId: organization,
  checkpoints: [
    OfflineCheckpoint(
      checkpointV2,
      'Entrance',
      'IN',
      issued.add(const Duration(hours: 1)),
      issued.add(const Duration(hours: 2)),
    ),
    OfflineCheckpoint(
      checkpointV2Out,
      'Exit',
      'OUT',
      issued.add(const Duration(hours: 2)),
      issued.add(const Duration(hours: 3)),
    ),
  ],
);

V2Observation observation(
  int elapsed, {
  String? boot = 'boot_8',
  int? wallMs,
}) => V2Observation(
  elapsedMs: elapsed,
  boot: boot,
  wallAt: issued
      .add(Duration(milliseconds: wallMs ?? elapsed - 1200))
      .toIso8601String(),
);

Map<String, dynamic> prepResponse(
  String request, {
  bool replayed = false,
  String state = 'DRAFT',
}) => {
  'policy_version': 2,
  'preparation_id': preparationV2,
  'request_id': request,
  'event_id': eventV2,
  'organization_id': organization,
  'assignment_id': assignmentV2,
  'staff_user_id': staffA,
  'issued_at': issued.toIso8601String(),
  'assignment_assigned_at': issued
      .subtract(const Duration(minutes: 1))
      .toIso8601String(),
  'roster_frozen_at': issued
      .subtract(const Duration(minutes: 2))
      .toIso8601String(),
  'event_title': 'Synthetic assembly',
  'event_starts_at': issued.add(const Duration(minutes: 30)).toIso8601String(),
  'event_ends_at': issued.add(const Duration(hours: 4)).toIso8601String(),
  'prepared_event_state': state,
  'checkpoints': scope.checkpoints.map((c) => c.toJson()).toList(),
  'replayed': replayed,
};

Map<String, dynamic> assignedItem({
  String owner = staffA,
  String event = eventV2,
  String assignment = assignmentV2,
  String state = 'DRAFT',
  bool frozen = true,
  bool exists = false,
}) => {
  'event_id': event,
  'organization_id': organization,
  'assignment_id': assignment,
  'staff_user_id': owner,
  'title': 'Synthetic assembly',
  'starts_at': issued.add(const Duration(minutes: 30)).toIso8601String(),
  'ends_at': issued.add(const Duration(hours: 4)).toIso8601String(),
  'state': state,
  'roster_frozen_at': frozen ? issued.toIso8601String() : null,
  'opened_at': state == 'DRAFT' ? null : issued.toIso8601String(),
  'can_prepare': frozen && !exists && ['DRAFT', 'OPEN'].contains(state),
  'preparation_exists': exists,
};

V2AssignedEvent assignedDetail({String state = 'DRAFT', bool exists = false}) {
  final item = assignedItem(state: state, exists: exists);
  return V2AssignedEvent.parse(
    {...item, 'checkpoints': scope.checkpoints.map((c) => c.toJson()).toList()},
    staffA,
    expected: V2AssignedEvent.parse(item, staffA),
  );
}

class EntryStaffGateway extends SupabaseStaffGateway {
  EntryStaffGateway(super.client, this.requests);
  final List<String> requests;

  @override
  Future<InvitationCheck> activateInvitations(
    String owner,
    bool Function() current,
  ) async {
    requests.add('activation');
    return InvitationCheck.complete;
  }

  Completer<List<StaffEvent>>? pendingLegacy;

  @override
  String? get account => staffA;

  @override
  Stream<String?> get authChanges => const Stream<String?>.empty();

  @override
  Future<StaffScanSession?> currentStaffSession() async =>
      const StaffScanSession(staffUserId: staffA, accessToken: 'owner-token');

  @override
  Future<List<StaffEvent>> events() async {
    requests.add('legacy');
    if (pendingLegacy != null) return pendingLegacy!.future;
    return [
      StaffEvent('legacy-event', 'Legacy assembly', issued, issued, 'DRAFT'),
    ];
  }
}

class FakeClock {
  final samples = <V2Observation>[];

  Future<V2Observation> call() async => samples.removeAt(0);

  void pair(int qr, int confirmation, {String? boot = 'boot_8'}) {
    samples.addAll([
      observation(qr, boot: boot),
      observation(confirmation, boot: boot),
    ]);
  }
}

class FakeV2Backend {
  String state = 'DRAFT';
  bool sealed = false;
  int deadlineHours = 28;
  String? disposition;
  String? requestId;
  String? preparedState;
  bool losePrepare = false;
  bool loseSubmit = false;
  bool loseComplete = false;
  bool malformedAck = false;
  String? denySubmit;
  bool denyStatus = false;
  String? statusFailure;
  bool malformedStatus = false;
  Completer<void>? submitStarted;
  Completer<void>? releaseSubmit;
  final calls = <V2Rpc>[];
  final sent = <Map<String, dynamic>>[];
  final claims = <String, String>{};
  final completions = <int>[];
  void Function(Map<String, dynamic>)? beforePrepare;

  Map<String, dynamic> status() => {
    'policy_version': 2,
    'preparation_id': preparationV2,
    'event_state': state,
    'sync_deadline': ['DRAFT', 'OPEN'].contains(state)
        ? null
        : issued.add(Duration(hours: deadlineHours)).toIso8601String(),
    'sealed': sealed,
    'uploaded_count': claims.length,
    'disposition': disposition,
  };

  Future<dynamic> call(
    V2Rpc rpc,
    Map<String, dynamic> params,
    String bearer,
  ) async {
    expect(bearer, 'owner-token');
    calls.add(rpc);
    switch (rpc) {
      case V2Rpc.prepare:
        beforePrepare?.call(params);
        expect(params['p_event_id'], eventV2);
        expect(params['p_assignment_id'], assignmentV2);
        final request = params['p_request_id'] as String;
        final replay = requestId != null;
        if (replay) expect(request, requestId);
        requestId = request;
        preparedState ??= state;
        if (losePrepare) {
          losePrepare = false;
          throw TimeoutException('synthetic lost response');
        }
        return prepResponse(request, replayed: replay, state: preparedState!);
      case V2Rpc.status:
        expect(params, {'p_preparation_id': preparationV2});
        if (denyStatus) {
          throw const PostgrestException(message: 'denied', code: '42501');
        }
        if (statusFailure != null) {
          throw PostgrestException(
            message: 'synthetic private detail',
            code: statusFailure,
          );
        }
        return malformedStatus ? {...status(), 'policy_version': 1} : status();
      case V2Rpc.submit:
        sent.add(Map<String, dynamic>.from(params));
        final id = params['p_capture_id'] as String;
        final payload = jsonEncode(params);
        final previous = claims[id];
        if (denySubmit != null) {
          throw PostgrestException(
            message: 'synthetic denial',
            code: denySubmit,
          );
        }
        if (previous == null) {
          if (state != 'SYNCING' || sealed || disposition != null) {
            throw const PostgrestException(message: 'closed', code: '55000');
          }
          claims[id] = payload;
        } else {
          expect(payload, previous);
        }
        submitStarted?.complete();
        if (releaseSubmit != null) await releaseSubmit!.future;
        if (loseSubmit) {
          loseSubmit = false;
          throw TimeoutException('synthetic lost response');
        }
        return {
          'policy_version': malformedAck ? 1 : 2,
          'preparation_id': preparationV2,
          'capture_id': id,
          'status': 'submitted',
          'received_at': issued.add(const Duration(hours: 5)).toIso8601String(),
          'replayed': previous != null,
        };
      case V2Rpc.complete:
        final count = params['p_acknowledged_count'] as int;
        expect(count, claims.length);
        completions.add(count);
        final replay = disposition == 'completed';
        disposition = 'completed';
        if (loseComplete) {
          loseComplete = false;
          throw TimeoutException('synthetic lost response');
        }
        return {
          'policy_version': 2,
          'preparation_id': preparationV2,
          'disposition': 'completed',
          'uploaded_count': count,
          'declared_count': count,
          'reason': null,
          'accounted_at': issued
              .add(const Duration(hours: 6))
              .toIso8601String(),
          'accounted_by': staffA,
          'replayed': replay,
        };
    }
  }
}

void main() {
  test('Entry-B list envelope and exact detail establish policy scope', () {
    final item = assignedItem();
    final envelope = {
      'policy_version': 2,
      'items': [item],
      'total': 1,
    };
    final page = V2AssignedPage.parse(envelope, staffA, 0);
    final detail = V2AssignedEvent.parse(
      {
        ...item,
        'checkpoints': scope.checkpoints.map((c) => c.toJson()).toList(),
      },
      staffA,
      expected: page.items.single,
    );
    expect(detail.scope.toJson(), scope.toJson());
    expect(detail.canPrepare, isTrue);
    for (final invalid in [
      {...envelope, 'policy_version': 1},
      {...envelope, 'total': 2},
      {
        ...envelope,
        'items': [assignedItem(owner: staffB)],
      },
      {
        ...envelope,
        'items': [
          {...item, 'state': 'LOCKED'},
        ],
      },
      {
        ...envelope,
        'items': [
          {...item, 'starts_at': '2027-01-01T00:00:00'},
        ],
      },
      {
        ...envelope,
        'items': [
          {...item, 'preparation_exists': true},
        ],
      },
    ]) {
      expect(
        () => V2AssignedPage.parse(invalid, staffA, 0),
        throwsFormatException,
      );
    }
    for (final invalid in [
      {...item, 'checkpoints': [], 'policy_version': 2},
      {...item, 'checkpoints': []},
      {...item, 'assignment_id': assignmentB, 'checkpoints': []},
      {
        ...item,
        'checkpoints': [
          scope.checkpoints.first.toJson(),
          scope.checkpoints.first.toJson(),
        ],
      },
      {
        ...item,
        'checkpoints': [
          {...scope.checkpoints.first.toJson(), 'direction': 'OTHER'},
        ],
      },
    ]) {
      expect(
        () =>
            V2AssignedEvent.parse(invalid, staffA, expected: page.items.single),
        throwsFormatException,
      );
    }
    final unfrozen = assignedItem(frozen: false);
    final draft = V2AssignedEvent.parse(
      {...unfrozen, 'checkpoints': []},
      staffA,
      expected: V2AssignedEvent.parse(unfrozen, staffA),
    );
    expect(draft.canPrepare, isFalse);
    expect(draft.checkpoints, isEmpty);
    expect(() => draft.scope, throwsFormatException);
  });

  test('Entry discovery paginates with pinned owner', () async {
    String suffix(int i) => i.toString().padLeft(12, '0');
    final rows = [
      for (var i = 0; i < 101; i++)
        assignedItem(
          event: '92000000-0000-4000-8000-${suffix(i)}',
          assignment: '93000000-0000-4000-8000-${suffix(i)}',
        ),
    ];
    final paths = <String>[];
    final client = SupabaseClient(
      'https://project.example',
      'sb_publishable_synthetic_test',
      httpClient: MockClient((request) async {
        paths.add(request.url.path);
        expect(request.headers['authorization'], 'Bearer owner-token');
        final parameters = jsonDecode(request.body) as Map;
        final Object response;
        if (request.url.path.endsWith('list_assigned_events_v2')) {
          expect(parameters['p_limit'], 100);
          final offset = parameters['p_offset'] as int;
          expect(offset, paths.length == 1 ? 0 : 100);
          response = {
            'policy_version': 2,
            'total': rows.length,
            'items': rows.skip(offset).take(100).toList(),
          };
        } else {
          expect(parameters, {
            'p_event_id': rows.first['event_id'],
            'p_assignment_id': rows.first['assignment_id'],
          });
          response = {
            ...rows.first,
            'checkpoints': scope.checkpoints.map((c) => c.toJson()).toList(),
          };
        }
        return http.Response(
          jsonEncode(response),
          200,
          headers: {'content-type': 'application/json'},
          request: request,
        );
      }),
      accessToken: () async => 'other-token',
    );
    addTearDown(client.dispose);
    final discovery = V2Discovery(
      owner: staffA,
      available: () => true,
      session: () async => const StaffScanSession(
        staffUserId: staffA,
        accessToken: 'owner-token',
      ),
      rpc: (name, parameters, token) =>
          pinnedV2DiscoveryRpc(client, name, parameters, token),
    );
    final events = await discovery.list(() => true);
    expect(events.length, 101);
    final detail = await discovery.detail(events.first, () => true);
    expect(detail.eventId, events.first.eventId);
    expect(paths, [
      '/rest/v1/rpc/list_assigned_events_v2',
      '/rest/v1/rpc/list_assigned_events_v2',
      '/rest/v1/rpc/get_assigned_event_v2',
    ]);
  });

  test('exact detail cannot regress a current OPEN list item', () async {
    final discovery = V2Discovery(
      owner: staffA,
      available: () => true,
      session: () async => const StaffScanSession(
        staffUserId: staffA,
        accessToken: 'owner-token',
      ),
      rpc: (_, _, _) async => {
        ...assignedItem(exists: true),
        'checkpoints': scope.checkpoints.map((c) => c.toJson()).toList(),
      },
    );
    final open = V2AssignedEvent.parse(
      assignedItem(state: 'OPEN', exists: true),
      staffA,
    );
    await expectLater(
      discovery.detail(open, () => true),
      throwsFormatException,
    );
  });

  test('late discovery after A to B to A cannot expose old result', () async {
    var epoch = 0;
    var owner = staffA;
    final sent = Completer<void>();
    final result = Completer<dynamic>();
    final discovery = V2Discovery(
      owner: staffA,
      available: () => owner == staffA && epoch == 0,
      session: () async =>
          StaffScanSession(staffUserId: owner, accessToken: 'owner-token'),
      rpc: (_, _, token) {
        expect(token, 'owner-token');
        sent.complete();
        return result.future;
      },
    );
    final pending = discovery.list(() => true);
    final rejected = expectLater(pending, throwsStateError);
    await sent.future;
    owner = staffB;
    epoch++;
    owner = staffA;
    epoch++;
    result.complete({'policy_version': 2, 'items': [], 'total': 0});
    await rejected;
  });

  test('B1 response validates policy, exact scope, and DRAFT/OPEN context', () {
    for (final state in ['DRAFT', 'OPEN']) {
      final raw = prepResponse(requestId, state: state);
      expect(
        V2Preparation.parse(raw, scope, staffA, requestId).id,
        preparationV2,
      );
      for (final invalid in [
        {...raw, 'policy_version': 1},
        {...raw, 'staff_user_id': staffB},
        {...raw, 'assignment_id': assignmentB},
        {...raw, 'checkpoints': []},
        {...raw, 'prepared_event_state': 'SYNCING'},
        {...raw, 'issued_at': '2027-01-01T00:00:00'},
        {...raw, 'unexpected': true},
      ]) {
        expect(
          () => V2Preparation.parse(invalid, scope, staffA, requestId),
          throwsFormatException,
        );
      }
    }
  });

  test('ten-key evidence preserves observations and uncertainty', () {
    final anchor = V2Anchor(observation(1000), observation(1200), 'original');
    final good = anchor.evidence(issued, observation(3200), observation(3400));
    validateV2Clock(good);
    expect(good, {
      'anchor_request_elapsed_ms': 1000,
      'anchor_response_elapsed_ms': 1200,
      'qr_elapsed_ms': 3200,
      'confirmation_elapsed_ms': 3400,
      'qr_wall_at': '2027-01-01T00:00:02.000Z',
      'confirmation_wall_at': '2027-01-01T00:00:02.200Z',
      'anchor_boot_marker': 'boot_8',
      'capture_boot_marker': 'boot_8',
      'anchor_provenance': 'original',
      'anomaly': 'none',
    });
    expect(
      anchor.evidence(
        issued,
        observation(3200, boot: 'boot_9'),
        observation(3400, boot: 'boot_9'),
      )['anomaly'],
      'reboot',
    );
    expect(
      anchor.evidence(
        issued,
        observation(3200, boot: null),
        observation(3400),
      )['anomaly'],
      'missing',
    );
    expect(
      anchor.evidence(
        issued,
        observation(3200, wallMs: 100000),
        observation(3400),
      )['anomaly'],
      'clock_jump',
    );
    expect(
      anchor.evidence(issued, observation(3200), observation(40000))['anomaly'],
      'inconsistent',
    );
    final replay = V2Anchor(
      observation(1000),
      null,
      'replayed',
    ).evidence(issued, observation(3200), observation(3400));
    expect(replay['anchor_response_elapsed_ms'], isNull);
    expect(replay['anchor_provenance'], 'replayed');
    expect(replay['anomaly'], 'missing');
    expect(
      () => validateV2Clock({...good, 'qr_elapsed_ms': 9007199254740992}),
      throwsFormatException,
    );
    expect(() => validateV2Clock({...good, 'extra': 0}), throwsFormatException);
  });

  test(
    'warnings are half-open, consecutive, checkpoint and segment scoped',
    () {
      final warning = V2Warnings();
      final cp = scope.checkpoints.first;
      final early = observation(3200);
      final onTime = observation(3601200);
      final late = observation(7201200);
      expect(warning.observe(cp, early), V2Warning.early);
      warning.acknowledge();
      expect(warning.observe(cp, early), isNull);
      expect(warning.observe(cp, onTime), isNull);
      expect(warning.observe(cp, early), V2Warning.early);
      warning.acknowledge();
      expect(warning.observe(cp, late), V2Warning.late);
      warning.acknowledge();
      expect(warning.observe(scope.checkpoints.last, early), V2Warning.early);
      warning.acknowledge();
      warning.reset();
      expect(warning.observe(scope.checkpoints.last, early), V2Warning.early);
      expect(warning.observe(cp, V2Observation()), V2Warning.unknown);
    },
  );

  test(
    'four successor RPCs use exact endpoint names and pinned bearer',
    () async {
      final observed = <String>[];
      final client = SupabaseClient(
        'https://project.example',
        'sb_publishable_synthetic_test',
        httpClient: MockClient((request) async {
          observed.add(request.url.path);
          expect(request.headers['authorization'], 'Bearer owner-token');
          return http.Response(
            '{}',
            200,
            headers: {'content-type': 'application/json'},
            request: request,
          );
        }),
        accessToken: () async => 'other-token',
      );
      addTearDown(client.dispose);
      for (final rpc in V2Rpc.values) {
        await pinnedV2Rpc(client, rpc, {'synthetic': true}, 'owner-token');
      }
      expect(observed, [
        '/rest/v1/rpc/prepare_offline_capture_v2',
        '/rest/v1/rpc/get_offline_preparation_status_v2',
        '/rest/v1/rpc/submit_offline_capture_v2',
        '/rest/v1/rpc/complete_offline_preparation_v2',
      ]);
    },
  );

  group('SQLCipher and fixture controller', () {
    late Directory directory;
    late String databasePath;
    late MemorySecureValues keys;
    late SecureAttendanceStore store;
    late FakeClock clock;
    late FakeV2Backend backend;
    late OfflineV2Controller controller;
    late String owner;
    late int epoch;
    late bool foreground;
    late int liveLookups;

    Future<SecureAttendanceStore> open({
      String staff = staffA,
      MemorySecureValues? keyStore,
    }) => SecureAttendanceStore.open(
      databasePath: databasePath,
      legacyDatabasePath: path.join(directory.path, 'legacy.db'),
      staffUserId: staff,
      keyStore: keyStore ?? keys,
    );

    OfflineV2Controller bind() => OfflineV2Controller(
      store: store,
      currentStaffId: () => owner,
      accountEpoch: () => epoch,
      liveSession: () async {
        liveLookups++;
        return StaffScanSession(staffUserId: owner, accessToken: 'owner-token');
      },
      foreground: () => foreground,
      rpc: backend.call,
      clock: clock.call,
    );

    Future<void> prepare() async {
      controller.selectFixture(scope);
      clock.pair(1000, 1200);
      await controller.prepare();
    }

    Future<V2Claim> capture({
      String id = '00000123456',
      int qr = 3603200,
      String? boot = 'boot_8',
    }) async {
      clock.pair(qr, qr + 200, boot: boot);
      final pending = await controller.observeQr(id);
      if (pending.warning != null) controller.continueAfterWarning(pending);
      return controller.confirm(pending);
    }

    void start() {
      controller.resume();
      controller.selectCheckpoint(checkpointV2);
    }

    setUp(() async {
      directory = await Directory.systemTemp.createTemp('hnu-v2-');
      databasePath = path.join(directory.path, 'encrypted.db');
      keys = MemorySecureValues();
      store = await open();
      clock = FakeClock();
      backend = FakeV2Backend();
      owner = staffA;
      epoch = 0;
      foreground = true;
      liveLookups = 0;
      controller = bind();
    });

    tearDown(() async {
      await store.close();
      await directory.delete(recursive: true);
    });

    test('existing preparation cannot be replaced', () async {
      controller.selectRegistered(assignedDetail(exists: true));
      expect(controller.canPrepare, isFalse);
      expect(controller.selected, isNull);
      await expectLater(controller.prepare(), throwsStateError);
      expect(backend.calls, isEmpty);
      expect(store.savedV2Preparations(), isEmpty);
    });

    test('original request replay fences closure', () async {
      backend.losePrepare = true;
      controller.selectRegistered(assignedDetail());
      clock.samples.add(observation(1000));
      await expectLater(controller.prepare(), throwsA(isA<TimeoutException>()));
      final original = backend.requestId;
      await store.close();
      store = await open();
      controller = bind();
      backend.state = 'SYNCING';
      controller.selectRegistered(
        assignedDetail(state: 'SYNCING', exists: true),
      );
      expect(controller.canPrepare, isTrue);
      clock.pair(9000, 9200);
      await controller.prepare();
      expect(backend.requestId, original);
      expect(controller.selected!.anchor.request.elapsedMs, 1000);
      expect(controller.selected!.anchor.response, isNull);
      expect(controller.selected!.anchor.provenance, 'replayed');
      expect(controller.selected!.canCapture, isFalse);
      expect(controller.resume, throwsStateError);
      await store.close();
      store = await open();
      controller = bind();
      controller.selectSaved(preparationV2);
      expect(controller.selected!.canCapture, isFalse);
    });

    test('saved recovery is owner scoped', () async {
      controller.selectRegistered(assignedDetail());
      clock.pair(1000, 1200);
      await controller.prepare();
      final original = controller.selected!.anchor.toJson();
      await store.close();
      store = await open(staff: staffB);
      owner = staffB;
      epoch++;
      controller = bind();
      expect(controller.savedPreparations, isEmpty);
      expect(() => controller.selectSaved(preparationV2), throwsStateError);
      await store.close();
      store = await open();
      owner = staffA;
      epoch++;
      controller = bind();
      final saved = controller.savedPreparations.single;
      expect(saved.scope.toJson(), scope.toJson());
      controller.selectSaved(preparationV2);
      expect(controller.selected!.anchor.toJson(), original);
      expect(controller.collecting, isFalse);
      controller.resume();
      expect(controller.collecting, isTrue);
      expect(backend.calls, [V2Rpc.prepare]);
      controller.stop();
      final terminal = assignedDetail(state: 'SYNCING', exists: true);
      controller.observeAssignment(terminal);
      expect(controller.canResume, isFalse);
      expect(controller.resume, throwsStateError);
    });

    for (final source in ['receipt', 'status', 'discovery']) {
      for (final detail in [false, true]) {
        test('OPEN from $source fences DRAFT (detail=$detail)', () async {
          backend.state = source == 'receipt' ? 'OPEN' : 'DRAFT';
          if (source == 'receipt') {
            // Isolate issuance evidence: the fixture does not persist a
            // separate registered OPEN observation.
            await prepare();
          } else {
            controller.selectRegistered(assignedDetail());
            clock.pair(1000, 1200);
            await controller.prepare();
          }
          final original = controller.selected!;
          start();
          final claim = await capture();
          controller.stop();

          if (source == 'status') {
            backend.state = 'OPEN';
            await controller.checkStatus();
          } else if (source == 'discovery') {
            controller.observeAssignment(
              assignedDetail(state: 'OPEN', exists: true),
            );
          }
          expect(controller.canResume, isTrue);

          // Reopen before observing the contradiction: OPEN knowledge itself
          // must be durable, not just the eventual capture fence.
          await store.close();
          store = await open();
          controller = bind();
          controller.selectSaved(preparationV2);
          final draft = assignedDetail(exists: true);
          if (detail) {
            controller.selectRegistered(draft);
          } else {
            controller.observeAssignment(draft);
          }
          expect(controller.canResume, isFalse);
          expect(controller.resume, throwsStateError);

          await store.close();
          store = await open();
          controller = bind();
          controller.selectSaved(preparationV2);
          expect(controller.selected!.captureClosed, isTrue);
          expect(
            controller.selected!.anchor.toJson(),
            original.anchor.toJson(),
          );
          expect(
            controller.selected!.preparation.receipt,
            original.preparation.receipt,
          );
          expect(
            store.unresolvedV2Claims(preparationV2).single.payload,
            claim.payload,
          );
          expect(controller.resume, throwsStateError);
          backend.state = 'OPEN';
          await controller.checkStatus();
          expect(controller.resume, throwsStateError);
          expect(backend.sent, isEmpty);
        });
      }
    }

    test('status DRAFT cannot regress an OPEN issuance receipt', () async {
      backend.state = 'OPEN';
      await prepare();
      backend.state = 'DRAFT';
      await expectLater(
        controller.checkStatus(),
        throwsA(isA<V2StatusContradiction>()),
      );
      expect(controller.selected!.captureClosed, isTrue);
      expect(controller.resume, throwsStateError);
    });

    test('frozen DRAFT and forward OPEN remain locally recoverable', () async {
      controller.selectRegistered(assignedDetail());
      clock.pair(1000, 1200);
      await controller.prepare();
      final anchor = controller.selected!.anchor.toJson();
      controller.observeAssignment(assignedDetail(exists: true));
      expect(controller.canResume, isTrue);
      controller.selectRegistered(assignedDetail(state: 'OPEN', exists: true));
      expect(controller.canResume, isTrue);
      await store.close();
      store = await open();
      controller = bind();
      controller.selectSaved(preparationV2);
      expect(controller.selected!.anchor.toJson(), anchor);
      controller.resume();
      expect(controller.collecting, isTrue);
      expect(backend.calls, [V2Rpc.prepare]);
    });

    test(
      'historical DRAFT replay after observed OPEN is not a regression',
      () async {
        backend.losePrepare = true;
        controller.selectRegistered(assignedDetail());
        clock.samples.add(observation(1000));
        await expectLater(
          controller.prepare(),
          throwsA(isA<TimeoutException>()),
        );
        backend.state = 'OPEN';
        controller.selectRegistered(
          assignedDetail(state: 'OPEN', exists: true),
        );
        clock.pair(9000, 9200);
        await controller.prepare();
        expect(controller.selected!.anchor.provenance, 'replayed');
        expect(controller.selected!.anchor.response, isNull);
        expect(controller.canResume, isTrue);
        controller.observeAssignment(assignedDetail(exists: true));
        expect(controller.canResume, isFalse);
      },
    );

    test('fresh DRAFT receipt after registered OPEN is fenced', () async {
      controller.selectRegistered(assignedDetail(state: 'OPEN'));
      clock.pair(1000, 1200);
      await controller.prepare();
      expect(controller.selected!.captureClosed, isTrue);
      expect(controller.resume, throwsStateError);
    });

    test('foreign assignment cannot regress original OPEN scope', () async {
      backend.state = 'OPEN';
      await prepare();
      final foreign = assignedItem(assignment: assignmentB, exists: true);
      controller.observeAssignment(V2AssignedEvent.parse(foreign, staffA));
      expect(controller.canResume, isTrue);
      expect(
        () => V2AssignedEvent.parse(assignedItem(owner: staffB), staffA),
        throwsFormatException,
      );
      expect(controller.canResume, isTrue);
    });

    test('route lease fences legacy and stale handles', () async {
      await store.close();
      var opens = 0;
      final gateway = SupabaseStaffScanGateway.test(
        currentStaffId: () => owner,
        currentSession: () async =>
            StaffScanSession(staffUserId: owner, accessToken: 'owner-token'),
        ingest: (_, _) async => throw StateError('unexpected legacy RPC'),
        v2Rpc: backend.call,
        openStore: (staff) {
          opens++;
          return open(staff: staff);
        },
      );
      addTearDown(gateway.close);
      await gateway.openForAccount(staffA);
      final first = gateway.openV2Workspace(() => foreground);
      expect(first.accountAvailable, isTrue);
      expect(() => gateway.openV2Workspace(() => true), throwsStateError);
      await expectLater(
        gateway.capture(
          eventId: eventId,
          checkpointId: checkpointId,
          studentId: 'SYNTHETIC-LEASE',
        ),
        throwsStateError,
      );
      gateway.releaseV2Workspace(first);
      expect(first.accountAvailable, isFalse);
      expect(await gateway.readRecent(), isEmpty);
      expect(opens, 1);
      final old = gateway.openV2Workspace(() => foreground);
      owner = staffB;
      await gateway.openForAccount(staffB);
      owner = staffA;
      await gateway.openForAccount(staffA);
      expect(old.accountAvailable, isFalse);
      final current = gateway.openV2Workspace(() => foreground);
      gateway.releaseV2Workspace(old);
      expect(current.accountAvailable, isTrue);
      gateway.releaseV2Workspace(current);
      expect(await gateway.readRecent(), isEmpty);
      expect(opens, 3);
    });

    test(
      'detached held upload retains attempt and permits exact reentry',
      () async {
        await prepare();
        start();
        final claim = await capture();
        controller.stop();
        await store.close();
        final gateway = SupabaseStaffScanGateway.test(
          currentStaffId: () => owner,
          currentSession: () async =>
              StaffScanSession(staffUserId: owner, accessToken: 'owner-token'),
          ingest: (_, _) async => throw StateError('unexpected legacy RPC'),
          v2Rpc: backend.call,
          openStore: (staff) => open(staff: staff),
        );
        addTearDown(gateway.close);
        await gateway.openForAccount(staffA);
        final first = gateway.openV2Workspace(() => foreground);
        first.selectSaved(preparationV2);
        backend.state = 'SYNCING';
        backend.submitStarted = Completer<void>();
        backend.releaseSubmit = Completer<void>();
        final pending = first.sync();
        final pendingFailure = expectLater(pending, throwsStateError);
        await backend.submitStarted!.future;
        expect(first.counts!.attempted, 1);
        await expectLater(
          gateway.capture(
            eventId: eventId,
            checkpointId: checkpointId,
            studentId: 'SYNTHETIC-LEASE',
          ),
          throwsStateError,
        );
        gateway.releaseV2Workspace(first);
        expect(first.accountAvailable, isFalse);
        final recovery = gateway.openV2Workspace(() => foreground);
        recovery.selectSaved(preparationV2);
        expect(recovery.counts!.attempted, 1);
        gateway.releaseV2Workspace(first); // Stale release cannot clear it.
        backend.releaseSubmit!.complete();
        await pendingFailure;
        expect(recovery.counts!.attempted, 1);
        backend.submitStarted = null;
        await recovery.sync();
        expect(recovery.counts!.submitted, 1);
        expect(backend.sent, [claim.parameters, claim.parameters]);
        gateway.releaseV2Workspace(recovery);
      },
    );

    test('account switch fences a late policy 2 upload response', () async {
      await prepare();
      start();
      final claim = await capture();
      controller.stop();
      await store.close();
      final gateway = SupabaseStaffScanGateway.test(
        currentStaffId: () => owner,
        currentSession: () async =>
            StaffScanSession(staffUserId: owner, accessToken: 'owner-token'),
        ingest: (_, _) async => throw StateError('unexpected legacy RPC'),
        v2Rpc: backend.call,
        openStore: (staff) => open(staff: staff),
      );
      addTearDown(gateway.close);
      await gateway.openForAccount(staffA);
      final first = gateway.openV2Workspace(() => foreground);
      first.selectSaved(preparationV2);
      backend.state = 'SYNCING';
      backend.submitStarted = Completer<void>();
      backend.releaseSubmit = Completer<void>();
      final pendingFailure = expectLater(first.sync(), throwsStateError);
      await backend.submitStarted!.future;
      owner = staffB;
      await gateway.openForAccount(staffB);
      expect(first.accountAvailable, isFalse);
      final other = gateway.openV2Workspace(() => foreground);
      expect(other.savedPreparations, isEmpty);
      gateway.releaseV2Workspace(other);
      backend.releaseSubmit!.complete();
      await pendingFailure;
      owner = staffA;
      await gateway.openForAccount(staffA);
      final recovered = gateway.openV2Workspace(() => foreground);
      recovered.selectSaved(preparationV2);
      expect(recovered.counts!.attempted, 1);
      backend.submitStarted = null;
      await recovered.sync();
      expect(recovered.counts!.submitted, 1);
      expect(backend.sent, [claim.parameters, claim.parameters]);
      gateway.releaseV2Workspace(recovered);
    });

    test('original request is durable before dispatch; capture is local even online', () async {
      backend.beforePrepare = (params) {
        final request = store.reserveV2Request(scope, observation(9000));
        expect(request.created, isFalse);
        expect(request.id, params['p_request_id']);
        expect(request.observation.elapsedMs, 1000);
      };
      await prepare();
      start();
      final before = liveLookups;
      final claim = await capture();
      expect(claim.parameters['p_student_id'], '00000123456');
      expect(
        claim.id,
        matches(
          RegExp(
            r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
          ),
        ),
      );
      expect(claim.parameters['p_clock']['anomaly'], 'none');
      expect(liveLookups, before);
      expect(backend.calls, [V2Rpc.prepare]);
      expect(controller.counts!.queued, 1);
      expect(controller.installationUnresolved, 1);
      expect(
        () => store.offlineRequest(eventId, assignmentA),
        throwsStateError,
      );
      await expectLater(
        store.createPending(
          eventId: eventId,
          checkpointId: checkpointId,
          studentId: 'SYNTHETIC-LEGACY',
        ),
        throwsStateError,
      );
      await expectLater(
        controller.observeQr(closedAlpha ? 'bad ID' : 'REAL-123'),
        throwsStateError,
      );
      expect(
        store.unresolvedV2Claims(preparationV2).single.payload,
        claim.payload,
      );
    });

    test(
      'same boot restart recovers; reboot and long overrun remain evidence',
      () async {
        await prepare();
        start();
        final original = await capture();
        await store.close();
        store = await open();
        controller = bind();
        controller.selectFixture(scope);
        expect(controller.collecting, isFalse);
        expect(controller.selected!.anchor.response!.elapsedMs, 1200);
        start();
        final sameBoot = await capture(qr: 3604200);
        expect(sameBoot.parameters['p_clock']['anomaly'], 'none');
        final reboot = await capture(qr: 100, boot: 'boot_9');
        expect(reboot.parameters['p_clock']['anomaly'], 'reboot');
        final late = await capture(qr: 12 * 3600000 + 1200);
        expect(
          late.parameters['p_clock']['qr_elapsed_ms'],
          12 * 3600000 + 1200,
        );
        expect(
          store.unresolvedV2Claims(preparationV2).first.payload,
          original.payload,
        );
        expect(backend.calls, [V2Rpc.prepare]);
      },
    );

    test('same-device duplicate prevention suppresses redundant queued, attempted, and submitted claims across restarts without network', () async {
      backend.state = 'OPEN';
      await prepare();
      start();
      // qr=3605200 => qrWall=01:00:04Z, lo>=01:00:01.6Z >= opens(01:00:00Z).
      final original = await capture(id: '00000123456', qr: 3605200);
      expect(original.parameters['p_clock']['anomaly'], 'none');

      // Queued duplicate is suppressed at observeQr and atomically in createV2Claim.
      await expectLater(
        controller.observeQr('00000123456'),
        throwsA(
          isA<V2DuplicateCaptureException>().having(
            (e) => e.existingStatus,
            'existingStatus',
            V2ClaimState.queued,
          ),
        ),
      );
      expect(
        () => store.createV2Claim(
          preparationId: preparationV2,
          checkpointId: checkpointV2,
          studentId: '00000123456',
          qr: observation(3610000),
          confirmation: observation(3610200),
        ),
        throwsA(isA<V2DuplicateCaptureException>()),
      );
      expect(store.unresolvedV2Claims(preparationV2), hasLength(1));

      // Persists across SQLCipher restart.
      await store.close();
      store = await open();
      controller = bind();
      controller.selectFixture(scope);
      start();
      await expectLater(
        controller.observeQr('00000123456'),
        throwsA(isA<V2DuplicateCaptureException>()),
      );

      // Attempted claim also suppresses redundant capture.
      store.markV2Attempted(original);
      await expectLater(
        controller.observeQr('00000123456'),
        throwsA(
          isA<V2DuplicateCaptureException>().having(
            (e) => e.existingStatus,
            'existingStatus',
            V2ClaimState.attempted,
          ),
        ),
      );

      // Submitted claim with valid acknowledgement suppresses redundant capture.
      store.acknowledgeV2(original, {
        'policy_version': 2,
        'capture_id': original.id,
        'preparation_id': preparationV2,
        'received_at': '2027-01-01T01:05:00Z',
        'status': 'submitted',
        'replayed': false,
      });
      await expectLater(
        controller.observeQr('00000123456'),
        throwsA(
          isA<V2DuplicateCaptureException>().having(
            (e) => e.existingStatus,
            'existingStatus',
            V2ClaimState.submitted,
          ),
        ),
      );

      // Cross-checkpoint isolation: same student on OUT checkpoint is permitted.
      controller.selectCheckpoint(checkpointV2Out);
      final outClaim = await capture(id: '00000123456', qr: 7205200);
      expect(outClaim.parameters['p_checkpoint_id'], checkpointV2Out);

      // Zero backend calls during local duplicate checks or captures.
      expect(backend.calls, [V2Rpc.prepare]);
    });

    test('same-device duplicate prevention permits legitimate recapture when preparation was issued in DRAFT (unknown opened_at boundary)', () async {
      // Default backend.state is 'DRAFT': ev.opened_at is not guaranteed
      // <= p.issued_at, so Backend lower_bound may exceed lo.
      await prepare();
      start();
      final first = await capture(id: '00000123456', qr: 3605200);
      expect(first.parameters['p_clock']['anomaly'], 'none');
      expect(
        store.findRedundantV2Claim(
          preparationId: preparationV2,
          checkpointId: checkpointV2,
          studentId: '00000123456',
        ),
        isNull,
      );
      final recapture = await capture(id: '00000123456', qr: 3610200);
      expect(recapture.id, isNot(first.id));
      expect(store.unresolvedV2Claims(preparationV2), hasLength(2));
      expect(backend.calls, [V2Rpc.prepare]);
    });

    test('same-device duplicate prevention permits legitimate recapture for boundary overlap, uncertain clock, received_at rejection, blocked precedence, cross-event, cross-account, and replaced preparations', () async {
      backend.state = 'OPEN';
      await prepare();
      start();

      // 1. Boundary epsilon overlap near opens (qrWall=01:00:00Z, lo<01:00:00Z)
      // permits clean recapture once lo >= checkpoint.opens.
      final openBoundary = await capture(
        id: 'SYNTHETIC-OPEN-BOUNDARY',
        qr: 3601200,
      );
      expect(openBoundary.parameters['p_clock']['anomaly'], 'none');
      final openClean = await capture(
        id: 'SYNTHETIC-OPEN-BOUNDARY',
        qr: 3606200,
      );
      expect(openClean.parameters['p_clock']['anomaly'], 'none');
      await expectLater(
        controller.observeQr('SYNTHETIC-OPEN-BOUNDARY'),
        throwsA(isA<V2DuplicateCaptureException>()),
      );

      // 2. Boundary epsilon overlap near closes (qrWall<02:00:00Z, hi>=02:00:00Z)
      // is not treated as demonstrably redundant.
      final closeBoundary = await capture(
        id: 'SYNTHETIC-CLOSE-BOUNDARY',
        qr: 7200200,
      );
      expect(closeBoundary.parameters['p_clock']['anomaly'], 'none');
      expect(
        store.findRedundantV2Claim(
          preparationId: preparationV2,
          checkpointId: checkpointV2,
          studentId: 'SYNTHETIC-CLOSE-BOUNDARY',
        ),
        isNull,
      );

      // 3. Uncertain clock (inconsistent >30s scan-to-confirm delay) permits recapture.
      final inconsistent = store.createV2Claim(
        preparationId: preparationV2,
        checkpointId: checkpointV2,
        studentId: 'SYNTHETIC-UNCERTAIN',
        qr: observation(3606200),
        confirmation: observation(3645000),
      );
      expect(inconsistent.parameters['p_clock']['anomaly'], 'inconsistent');
      final cleanRecapture = await capture(
        id: 'SYNTHETIC-UNCERTAIN',
        qr: 3650000,
      );
      expect(cleanRecapture.parameters['p_clock']['anomaly'], 'none');
      await expectLater(
        controller.observeQr('SYNTHETIC-UNCERTAIN'),
        throwsA(isA<V2DuplicateCaptureException>()),
      );

      // 4. Out-of-window (early) capture permits recapture inside window.
      final early = await capture(id: 'SYNTHETIC-EARLY-RECAP', qr: 3200);
      expect(early.parameters['p_clock']['anomaly'], 'none');
      final inWindow = await capture(id: 'SYNTHETIC-EARLY-RECAP', qr: 3606000);
      expect(inWindow.parameters['p_clock']['anomaly'], 'none');
      await expectLater(
        controller.observeQr('SYNTHETIC-EARLY-RECAP'),
        throwsA(isA<V2DuplicateCaptureException>()),
      );

      // 5. Submitted claim with lo > received_at (terminally rejected on Backend)
      // permits legitimate recapture.
      final rejectedByReceipt = await capture(
        id: 'SYNTHETIC-RECEIPT-REJECT',
        qr: 3610000,
      );
      store.markV2Attempted(rejectedByReceipt);
      store.acknowledgeV2(rejectedByReceipt, {
        'policy_version': 2,
        'capture_id': rejectedByReceipt.id,
        'preparation_id': preparationV2,
        'received_at': '2027-01-01T00:59:00Z',
        'status': 'submitted',
        'replayed': false,
      });
      expect(
        store.findRedundantV2Claim(
          preparationId: preparationV2,
          checkpointId: checkpointV2,
          studentId: 'SYNTHETIC-RECEIPT-REJECT',
        ),
        isNull,
      );

      // 6. Blocked evidence always takes precedence over duplicate suppression
      // in both observeQr and createV2Claim, even when a clean row coexists.
      final toBlock = await capture(id: 'SYNTHETIC-BLOCKED', qr: 3606500);
      store.markV2Attempted(toBlock);
      store.blockV2(toBlock);
      expect(
        store.findRedundantV2Claim(
          preparationId: preparationV2,
          checkpointId: checkpointV2,
          studentId: 'SYNTHETIC-BLOCKED',
        ),
        isNull,
      );
      expect(
        () => store.createV2Claim(
          preparationId: preparationV2,
          checkpointId: checkpointV2,
          studentId: 'SYNTHETIC-BLOCKED',
          qr: observation(3608000),
          confirmation: observation(3608200),
        ),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            'Resolve or escalate the original evidence first.',
          ),
        ),
      );

      // 7. Cross-event isolation: same staff and student on a different event
      // is not suppressed.
      const secondEventId = '92000000-0000-4000-8000-000000000099';
      const secondPrepId = '94000000-0000-4000-8000-000000000099';
      final secondEventScope = V2Scope(
        eventId: secondEventId,
        assignmentId: assignmentV2,
        organizationId: organization,
        checkpoints: scope.checkpoints,
      );
      final secondEventReq = store.reserveV2Request(
        secondEventScope,
        observation(1000),
      );
      store.saveV2Preparation(
        secondEventReq,
        V2Preparation.parse(
          {
            ...prepResponse(secondEventReq.id, state: 'OPEN'),
            'preparation_id': secondPrepId,
            'event_id': secondEventId,
          },
          secondEventScope,
          staffA,
          secondEventReq.id,
        ),
        V2Anchor(observation(1000), observation(1200), 'original'),
      );
      final secondEventClaim = store.createV2Claim(
        preparationId: secondPrepId,
        checkpointId: checkpointV2,
        studentId: 'SYNTHETIC-UNCERTAIN',
        qr: observation(3606200),
        confirmation: observation(3606400),
      );
      expect(secondEventClaim.preparationId, secondPrepId);

      // 8. Mid-window preparation issuance (issued_at > checkpoint.opens):
      // scan 1s after issued_at has lo < issued_at and permits clean recapture.
      const midWindowEventId = '92000000-0000-4000-8000-000000000088';
      const midWindowPrepId = '94000000-0000-4000-8000-000000000088';
      final midIssued = issued.add(const Duration(hours: 1, minutes: 30));
      final midScope = V2Scope(
        eventId: midWindowEventId,
        assignmentId: assignmentV2,
        organizationId: organization,
        checkpoints: scope.checkpoints,
      );
      final midReq = store.reserveV2Request(midScope, observation(1000));
      store.saveV2Preparation(
        midReq,
        V2Preparation.parse(
          {
            ...prepResponse(midReq.id, state: 'OPEN'),
            'preparation_id': midWindowPrepId,
            'event_id': midWindowEventId,
            'issued_at': midIssued.toIso8601String(),
          },
          midScope,
          staffA,
          midReq.id,
        ),
        V2Anchor(observation(1000), observation(1200), 'original'),
      );
      final midTooClose = store.createV2Claim(
        preparationId: midWindowPrepId,
        checkpointId: checkpointV2,
        studentId: 'SYNTHETIC-MID-WINDOW',
        qr: V2Observation(
          elapsedMs: 2200,
          boot: 'boot_8',
          wallAt: midIssued.add(const Duration(seconds: 1)).toIso8601String(),
        ),
        confirmation: V2Observation(
          elapsedMs: 2400,
          boot: 'boot_8',
          wallAt: midIssued
              .add(const Duration(milliseconds: 1200))
              .toIso8601String(),
        ),
      );
      expect(midTooClose.parameters['p_clock']['anomaly'], 'none');
      expect(
        store.findRedundantV2Claim(
          preparationId: midWindowPrepId,
          checkpointId: checkpointV2,
          studentId: 'SYNTHETIC-MID-WINDOW',
        ),
        isNull,
      );
      final midClean = store.createV2Claim(
        preparationId: midWindowPrepId,
        checkpointId: checkpointV2,
        studentId: 'SYNTHETIC-MID-WINDOW',
        qr: V2Observation(
          elapsedMs: 6200,
          boot: 'boot_8',
          wallAt: midIssued.add(const Duration(seconds: 5)).toIso8601String(),
        ),
        confirmation: V2Observation(
          elapsedMs: 6400,
          boot: 'boot_8',
          wallAt: midIssued
              .add(const Duration(milliseconds: 5200))
              .toIso8601String(),
        ),
      );
      expect(midClean.parameters['p_clock']['anomaly'], 'none');
      expect(
        store.findRedundantV2Claim(
          preparationId: midWindowPrepId,
          checkpointId: checkpointV2,
          studentId: 'SYNTHETIC-MID-WINDOW',
        ),
        isA<V2DuplicateCaptureException>(),
      );

      // 9. Cross-account isolation: Staff B is not suppressed by Staff A.
      final staffBStore = await open(staff: staffB);
      try {
        const staffBPrepId = '33333333-3333-4333-8333-333333333333';
        final staffBScope = V2Scope(
          eventId: eventV2,
          assignmentId: assignmentB,
          organizationId: organization,
          checkpoints: scope.checkpoints,
        );
        final staffBReq = staffBStore.reserveV2Request(
          staffBScope,
          observation(1000),
        );
        staffBStore.saveV2Preparation(
          staffBReq,
          V2Preparation.parse(
            {
              ...prepResponse(staffBReq.id, state: 'OPEN'),
              'preparation_id': staffBPrepId,
              'assignment_id': assignmentB,
              'staff_user_id': staffB,
            },
            staffBScope,
            staffB,
            staffBReq.id,
          ),
          V2Anchor(observation(1000), observation(1200), 'original'),
        );
        final staffBClaim = staffBStore.createV2Claim(
          preparationId: staffBPrepId,
          checkpointId: checkpointV2,
          studentId: 'SYNTHETIC-UNCERTAIN',
          qr: observation(3606200),
          confirmation: observation(3606400),
        );
        expect(staffBClaim.state, V2ClaimState.queued);
      } finally {
        await staffBStore.close();
      }

      // 10. Realistic preparation replacement:
      // Un-uploaded (queued) claim in a fenced prior preparation permits
      // recapture in a replacement preparation, while a valid submitted claim
      // in a non-invalidated prior preparation suppresses redundant recapture.
      final priorSubmitted = await capture(
        id: 'SYNTHETIC-PRIOR-SUBMITTED',
        qr: 3607200,
      );
      store.markV2Attempted(priorSubmitted);
      store.acknowledgeV2(priorSubmitted, {
        'policy_version': 2,
        'capture_id': priorSubmitted.id,
        'preparation_id': preparationV2,
        'received_at': '2027-01-01T01:05:00Z',
        'status': 'submitted',
        'replayed': false,
      });
      store.stopV2Capture(preparationV2);
      const replacementPrepId = '44444444-4444-4444-8444-444444444444';
      final replacementScope = V2Scope(
        eventId: eventV2,
        assignmentId: assignmentB,
        organizationId: organization,
        checkpoints: scope.checkpoints,
      );
      final replacementReq = store.reserveV2Request(
        replacementScope,
        observation(1000),
      );
      store.saveV2Preparation(
        replacementReq,
        V2Preparation.parse(
          {
            ...prepResponse(replacementReq.id, state: 'OPEN'),
            'preparation_id': replacementPrepId,
            'assignment_id': assignmentB,
            'staff_user_id': staffA,
          },
          replacementScope,
          staffA,
          replacementReq.id,
        ),
        V2Anchor(observation(1000), observation(1200), 'original'),
      );
      // Queued-only claim from fenced prior prep permits recapture.
      final afterReplacement = store.createV2Claim(
        preparationId: replacementPrepId,
        checkpointId: checkpointV2,
        studentId: 'SYNTHETIC-UNCERTAIN',
        qr: observation(3606200),
        confirmation: observation(3606400),
      );
      expect(afterReplacement.preparationId, replacementPrepId);
      // Submitted clean claim from non-invalidated prior prep suppresses.
      expect(
        () => store.createV2Claim(
          preparationId: replacementPrepId,
          checkpointId: checkpointV2,
          studentId: 'SYNTHETIC-PRIOR-SUBMITTED',
          qr: observation(3608200),
          confirmation: observation(3608400),
        ),
        throwsA(
          isA<V2DuplicateCaptureException>().having(
            (e) => e.existingStatus,
            'existingStatus',
            V2ClaimState.submitted,
          ),
        ),
      );
    });

    test(
      'lost preparation receipt replays request without fresh anchor',
      () async {
        backend.losePrepare = true;
        controller.selectFixture(scope);
        clock.samples.add(observation(1000));
        await expectLater(
          controller.prepare(),
          throwsA(isA<TimeoutException>()),
        );
        final original = backend.requestId;
        await store.close();
        store = await open();
        controller = bind();
        controller.selectFixture(scope);
        clock.pair(9000, 9200);
        await controller.prepare();
        expect(backend.requestId, original);
        expect(controller.selected!.anchor.request.elapsedMs, 1000);
        expect(controller.selected!.anchor.response, isNull);
        start();
        final claim = await capture();
        expect(claim.parameters['p_clock']['anchor_provenance'], 'replayed');
        expect(
          claim.parameters['p_clock']['anchor_response_elapsed_ms'],
          isNull,
        );
      },
    );

    test(
      'warnings require continuation and reset on stop/checkpoint change',
      () async {
        await prepare();
        start();
        clock.samples.add(observation(3200));
        final early = await controller.observeQr('SYNTHETIC-EARLY');
        expect(early.warning, V2Warning.early);
        await expectLater(controller.confirm(early), throwsStateError);
        controller.continueAfterWarning(early);
        clock.samples.add(observation(3400));
        await controller.confirm(early);
        clock.samples.add(observation(4200));
        final suppressed = await controller.observeQr('SYNTHETIC-NEXT');
        expect(suppressed.warning, isNull);
        controller.cancelQr();
        controller.selectCheckpoint(checkpointV2Out);
        clock.samples.add(observation(5200));
        expect(
          (await controller.observeQr('SYNTHETIC-EXIT')).warning,
          V2Warning.early,
        );
        controller.stop();
        start();
        clock.samples.add(observation(6200));
        expect(
          (await controller.observeQr('SYNTHETIC-RESTART')).warning,
          V2Warning.early,
        );
        expect(backend.calls, [V2Rpc.prepare]);
      },
    );

    test(
      'recovery-only replays attempted claim without admitting queued claim',
      () async {
        await prepare();
        start();
        final attempted = await capture();
        final queued = await capture(
          id: closedAlpha ? '00Ab-C' : 'SYNTHETIC-SECOND',
          qr: 3604200,
        );
        controller.stop();
        backend.state = 'SYNCING';
        backend.loseSubmit = true;
        await expectLater(controller.sync(), throwsA(isA<TimeoutException>()));
        expect(controller.counts!.attempted, 1);
        expect(controller.counts!.queued, 1);

        await controller.sync(recoveryOnly: true);
        expect(backend.sent, [attempted.parameters, attempted.parameters]);
        expect(controller.counts!.submitted, 1);
        expect(controller.counts!.queued, 1);
        expect(
          store.unresolvedV2Claims(preparationV2).single.payload,
          queued.payload,
        );

        await controller.sync();
        expect(backend.sent.last, queued.parameters);
        expect(controller.counts!.submitted, 2);
      },
    );

    test(
      'lost acknowledgement retries exact payload after seal, not unsent claim',
      () async {
        await prepare();
        start();
        final first = await capture();
        final second = await capture(
          id: closedAlpha ? '00Ab-C' : 'SYNTHETIC-SECOND',
          qr: 3604200,
        );
        controller.stop();
        await expectLater(controller.sync(), throwsStateError);
        expect(backend.sent, isEmpty);
        backend.state = 'SYNCING';
        backend.loseSubmit = true;
        await expectLater(controller.sync(), throwsA(isA<TimeoutException>()));
        expect(controller.counts!.attempted, 1);
        expect(controller.counts!.queued, 1);
        backend.sealed = true;
        await controller.sync();
        expect(backend.sent, [first.parameters, first.parameters]);
        expect(controller.counts!.submitted, 1);
        expect(
          store.unresolvedV2Claims(preparationV2).single.payload,
          second.payload,
        );
        expect(() => controller.resume(), throwsStateError);
        backend.sealed =
            false; // Contradictory server response must fail closed.
        await expectLater(controller.sync(), throwsStateError);
        expect(backend.sent, [first.parameters, first.parameters]);
        backend.sealed = true;
        await expectLater(controller.complete(1), throwsStateError);
        expect(backend.completions, isEmpty);
      },
    );

    test('OPEN to DRAFT contradiction stays closed', () async {
      await prepare();
      start();
      final claim = await capture();
      controller.stop();
      backend.state = 'OPEN';
      expect((await controller.checkStatus()).state, 'OPEN');
      expect(controller.selected!.canCapture, isTrue);

      backend.state = 'DRAFT';
      await expectLater(
        controller.checkStatus(),
        throwsA(isA<V2StatusContradiction>()),
      );
      expect(controller.selected!.canCapture, isFalse);
      expect(() => controller.resume(), throwsStateError);
      expect(
        store.unresolvedV2Claims(preparationV2).single.payload,
        claim.payload,
      );

      await store.close();
      store = await open();
      controller = bind();
      controller.selectFixture(scope);
      expect(controller.selected!.canCapture, isFalse);
      expect(() => controller.resume(), throwsStateError);
      expect(
        store.unresolvedV2Claims(preparationV2).single.payload,
        claim.payload,
      );
      // The rejected status must not replace the retained OPEN state.
      await expectLater(
        controller.checkStatus(),
        throwsA(isA<V2StatusContradiction>()),
      );
      backend.state = 'OPEN';
      expect((await controller.checkStatus()).state, 'OPEN');
      expect(() => controller.resume(), throwsStateError);
      expect(backend.sent, isEmpty);
    });

    test(
      'definitive deadline denial is queued; extension allows exact retry',
      () async {
        await prepare();
        start();
        final claim = await capture();
        controller.stop();
        backend.state = 'SYNCING';
        backend.denySubmit = '55000';
        await expectLater(
          controller.sync(),
          throwsA(isA<PostgrestException>()),
        );
        expect(controller.counts!.queued, 1);
        expect(controller.counts!.attempted, 0);
        backend.denySubmit = null;
        backend.deadlineHours = 30;
        await controller.sync();
        expect(backend.sent, [claim.parameters, claim.parameters]);
        expect(controller.counts!.submitted, 1);
      },
    );

    test(
      'malformed ack retains attempt; loss and conflict never skip',
      () async {
        await prepare();
        start();
        final first = await capture();
        await capture(id: 'SYNTHETIC-NEXT', qr: 3604200);
        controller.stop();
        backend.state = 'SYNCING';
        backend.malformedAck = true;
        await expectLater(controller.sync(), throwsFormatException);
        expect(controller.counts!.attempted, 1);
        backend.malformedAck = false;
        backend.denySubmit = '23505';
        await expectLater(
          controller.sync(),
          throwsA(isA<PostgrestException>()),
        );
        expect(controller.counts!.blocked, 1);
        expect(controller.counts!.queued, 1);
        backend.denySubmit = null;
        backend.sealed = true;
        backend.disposition = 'undrained';
        await expectLater(controller.sync(), throwsStateError);
        expect(backend.sent, [first.parameters, first.parameters]);
        expect(() => controller.resume(), throwsStateError);
        await expectLater(controller.complete(0), throwsStateError);
      },
    );

    test('blocked claim never starves later queued claims and keeps completion blocked', () async {
      await prepare();
      start();
      final blocked = await capture();
      final second = await capture(id: 'SYNTHETIC-SECOND', qr: 3604200);
      final third = await capture(id: 'SYNTHETIC-THIRD', qr: 3605200);
      controller.stop();
      backend.state = 'SYNCING';

      // Live 23505 stops the current pass with PostgrestException and retains
      // the blocked claim plus subsequent queued claims untouched.
      backend.denySubmit = '23505';
      await expectLater(
        controller.sync(),
        throwsA(
          isA<PostgrestException>().having((e) => e.code, 'code', '23505'),
        ),
      );
      expect(controller.counts!.blocked, 1);
      expect(controller.counts!.queued, 2);
      expect(controller.counts!.submitted, 0);
      expect(backend.sent, [blocked.parameters]);

      // On retry while uploads remain open, blocked evidence is retained and
      // never retried, while later queued claims upload in order.
      backend.denySubmit = null;
      await controller.sync();
      expect(backend.sent, [
        blocked.parameters,
        second.parameters,
        third.parameters,
      ]);
      expect(controller.counts!.blocked, 1);
      expect(controller.counts!.queued, 0);
      expect(controller.counts!.attempted, 0);
      expect(controller.counts!.submitted, 2);
      expect(
        store.unresolvedV2Claims(preparationV2).single.payload,
        blocked.payload,
      );
      expect(
        store.unresolvedV2Claims(preparationV2).single.state,
        V2ClaimState.blocked,
      );

      // Completion accounting must still refuse while a blocked claim exists.
      await expectLater(
        controller.complete(2),
        throwsA(
          isA<V2RecoveryRestriction>().having(
            (e) => e.reason,
            'reason',
            V2RecoveryReason.countMismatch,
          ),
        ),
      );
      expect(backend.completions, isEmpty);

      // Calling sync() again with only blocked claims remaining is a no-op.
      await controller.sync();
      expect(backend.sent, [
        blocked.parameters,
        second.parameters,
        third.parameters,
      ]);
      expect(controller.counts!.blocked, 1);
    });

    test('blocked claim before attempted and queued replays attempted first then uploads queued', () async {
      await prepare();
      start();
      final blocked = await capture();
      final attempted = await capture(id: 'SYNTHETIC-SECOND', qr: 3604200);
      final queued = await capture(id: 'SYNTHETIC-THIRD', qr: 3605200);
      controller.stop();
      // Put claim 1 in blocked state and claim 2 in attempted state so
      // unresolvedV2Claims(id) returns [blocked, attempted, queued].
      store.markV2Attempted(blocked);
      store.blockV2(blocked);
      store.markV2Attempted(attempted);

      backend.state = 'SYNCING';
      await controller.sync();
      expect(backend.sent, [attempted.parameters, queued.parameters]);
      expect(controller.counts!.blocked, 1);
      expect(controller.counts!.attempted, 0);
      expect(controller.counts!.queued, 0);
      expect(controller.counts!.submitted, 2);
      expect(
        store.unresolvedV2Claims(preparationV2).single.payload,
        blocked.payload,
      );
      await expectLater(
        controller.complete(2),
        throwsA(
          isA<V2RecoveryRestriction>().having(
            (e) => e.reason,
            'reason',
            V2RecoveryReason.countMismatch,
          ),
        ),
      );
    });

    test('blocked claim before attempted and queued respects recoveryOnly and sealed gates', () async {
      await prepare();
      start();
      final blocked = await capture();
      final attempted = await capture(id: 'SYNTHETIC-SECOND', qr: 3604200);
      final queued = await capture(id: 'SYNTHETIC-THIRD', qr: 3605200);
      controller.stop();
      store.markV2Attempted(blocked);
      store.blockV2(blocked);
      store.markV2Attempted(attempted);

      backend.state = 'SYNCING';
      backend.claims[attempted.id] = attempted.payload;
      backend.sealed = true;
      await controller.sync(recoveryOnly: true);
      expect(backend.sent, [attempted.parameters]);
      expect(controller.counts!.blocked, 1);
      expect(controller.counts!.attempted, 0);
      expect(controller.counts!.submitted, 1);
      expect(controller.counts!.queued, 1);

      // With only blocked and queued remaining while sealed, sync() still
      // refuses new queued upload and leaves blocked untouched.
      await expectLater(
        controller.sync(),
        throwsA(
          isA<V2RecoveryRestriction>().having(
            (e) => e.reason,
            'reason',
            V2RecoveryReason.uploadPaused,
          ),
        ),
      );
      expect(backend.sent, [attempted.parameters]);
      expect(
        store
            .unresolvedV2Claims(preparationV2)
            .map((c) => (c.id, c.state))
            .toList(),
        [(blocked.id, V2ClaimState.blocked), (queued.id, V2ClaimState.queued)],
      );
    });

    test('blocked claim before queued still respects 42501 revocation fence and cross-preparation isolation', () async {
      await prepare();
      start();
      final blocked = await capture();
      final second = await capture(id: 'SYNTHETIC-SECOND', qr: 3604200);
      final third = await capture(id: 'SYNTHETIC-THIRD', qr: 3605200);
      controller.stop();
      store.markV2Attempted(blocked);
      store.blockV2(blocked);

      // Seed a separate preparation with its own queued claim to verify
      // syncing preparationV2 never touches another preparation.
      const otherEvent = '92000000-0000-4000-8000-000000000099';
      const otherAssignment = '93000000-0000-4000-8000-000000000099';
      const otherPrep = '94000000-0000-4000-8000-000000000099';
      const otherCheckpoint = '95000000-0000-4000-8000-000000000099';
      final otherScope = V2Scope(
        eventId: otherEvent,
        assignmentId: otherAssignment,
        organizationId: organization,
        checkpoints: [
          OfflineCheckpoint(
            otherCheckpoint,
            'Other Gate',
            'IN',
            issued.add(const Duration(hours: 1)),
            issued.add(const Duration(hours: 2)),
          ),
        ],
      );
      final otherRequest = store.reserveV2Request(
        otherScope,
        observation(1000),
      );
      store.saveV2Preparation(
        otherRequest,
        V2Preparation.parse(
          {
            ...prepResponse(otherRequest.id),
            'preparation_id': otherPrep,
            'event_id': otherEvent,
            'assignment_id': otherAssignment,
            'checkpoints': otherScope.checkpoints
                .map((c) => c.toJson())
                .toList(),
          },
          otherScope,
          staffA,
          otherRequest.id,
        ),
        V2Anchor(otherRequest.observation, observation(1400), 'original'),
      );
      final otherClaim = store.createV2Claim(
        preparationId: otherPrep,
        checkpointId: otherCheckpoint,
        studentId: 'SYNTHETIC-OTHER',
        qr: observation(3604200),
        confirmation: observation(3604300),
      );

      // 42501 on second stops immediately, reverts second to queued, fences
      // preparationV2, and never sends blocked or third or otherClaim.
      backend.state = 'SYNCING';
      backend.denySubmit = '42501';
      await expectLater(
        controller.sync(),
        throwsA(
          isA<PostgrestException>().having((e) => e.code, 'code', '42501'),
        ),
      );
      expect(backend.sent, [second.parameters]);
      expect(controller.counts!.blocked, 1);
      expect(controller.counts!.queued, 2);
      expect(controller.selected!.canCapture, isFalse);
      expect(
        store.unresolvedV2Claims(preparationV2).map((c) => (c.id, c.state)),
        [
          (blocked.id, V2ClaimState.blocked),
          (second.id, V2ClaimState.queued),
          (third.id, V2ClaimState.queued),
        ],
      );
      expect(
        store.unresolvedV2Claims(otherPrep).single.payload,
        otherClaim.payload,
      );
      expect(
        store.unresolvedV2Claims(otherPrep).single.state,
        V2ClaimState.queued,
      );
    });

    test(
      'revocation retains the original evidence and stops capture',
      () async {
        await prepare();
        start();
        final claim = await capture();
        controller.stop();
        backend.state = 'SYNCING';
        backend.denyStatus = true;
        await expectLater(
          controller.sync(),
          throwsA(isA<PostgrestException>()),
        );
        expect(backend.sent, isEmpty);
        expect(
          store.unresolvedV2Claims(preparationV2).single.payload,
          claim.payload,
        );
        expect(() => controller.resume(), throwsStateError);
      },
    );

    test(
      'completion lost response survives restart and exact terminal retry',
      () async {
        await prepare();
        start();
        await capture();
        controller.stop();
        backend.state = 'SYNCING';
        await controller.sync();
        await expectLater(controller.complete(0), throwsStateError);
        backend.loseComplete = true;
        await expectLater(
          controller.complete(1),
          throwsA(isA<TimeoutException>()),
        );
        expect(controller.selected!.intent, 1);
        expect(() => controller.resume(), throwsStateError);
        await store.close();
        store = await open();
        controller = bind();
        controller.selectFixture(scope);
        backend.state = 'FINALIZED';
        backend.sealed = true;
        await controller.complete(1);
        expect(backend.completions, [1, 1]);
        expect(controller.selected!.completionReceipt!['replayed'], isTrue);
        expect(controller.selected!.disposition, 'completed');
        expect(() => controller.resume(), throwsStateError);
      },
    );

    test('zero is an explicit completion, not inferred from silence', () async {
      backend.state = 'OPEN';
      await prepare();
      backend.state = 'SYNCING';
      expect(backend.completions, isEmpty);
      await controller.complete(0);
      expect(backend.completions, [0]);
      expect(controller.selected!.intent, 0);
      expect(controller.selected!.disposition, 'completed');
    });

    test(
      'A-B-A switch during upload cannot write a late acknowledgement',
      () async {
        await prepare();
        start();
        final claim = await capture();
        controller.stop();
        backend.state = 'SYNCING';
        backend.submitStarted = Completer<void>();
        backend.releaseSubmit = Completer<void>();
        final syncing = controller.sync();
        final failed = expectLater(syncing, throwsStateError);
        await backend.submitStarted!.future;
        owner = staffB;
        epoch++;
        owner = staffA;
        epoch++;
        backend.releaseSubmit!.complete();
        await failed;
        expect(
          store.unresolvedV2Claims(preparationV2).single.state,
          V2ClaimState.attempted,
        );
        expect(
          store.unresolvedV2Claims(preparationV2).single.payload,
          claim.payload,
        );
        await controller.invalidate();
        store = await open(staff: staffB);
        expect(store.findV2Preparation(scope), isNull);
        expect(() => store.readV2Preparation(preparationV2), throwsStateError);
        await store.close();
        store = await open();
        expect(
          store.unresolvedV2Claims(preparationV2).single.payload,
          claim.payload,
        );
      },
    );

    test(
      'key loss leaves encrypted bytes unchanged; no plaintext evidence',
      () async {
        await prepare();
        start();
        final claim = await capture(id: 'SYNTHETIC-CIPHERTEXT');
        await store.close();
        final bytes = await File(databasePath).readAsBytes();
        expect(latin1.decode(bytes), isNot(contains('SYNTHETIC-CIPHERTEXT')));
        expect(latin1.decode(bytes), isNot(contains(claim.id)));
        await expectLater(
          open(keyStore: MemorySecureValues()),
          throwsStateError,
        );
        expect(await File(databasePath).readAsBytes(), bytes);
        store = await open();
        expect(
          store.unresolvedV2Claims(preparationV2).single.payload,
          claim.payload,
        );
      },
    );

    test(
      'populated v3 upgrade leaves every legacy row and count intact',
      () async {
        final fixture = OfflineFixture(DateTime.utc(2026, 11, 24, 1));
        final request = store.offlineRequest(eventId, assignmentA);
        final prep = fixture.parse(request.id);
        store.saveOfflinePreparation(prep);
        final guard = fixture.guard(prep);
        final queued = store.createOfflineClaim(
          guard: guard,
          checkpointId: checkpointId,
          studentId: 'SYNTHETIC-V1-QUEUED',
        );
        final blocked = store.createOfflineClaim(
          guard: guard,
          checkpointId: checkpointId,
          studentId: 'SYNTHETIC-V1-BLOCKED',
        );
        store.blockOffline(blocked);
        final fixture2 = OfflineFixture(
          fixture.issued,
          assignment: assignmentB,
          preparation: preparationB,
        );
        final request2 = store.offlineRequest(eventId, assignmentB);
        final prep2 = fixture2.parse(request2.id);
        store.saveOfflinePreparation(prep2);
        final submitted = store.createOfflineClaim(
          guard: fixture2.guard(prep2),
          checkpointId: checkpointId,
          studentId: 'SYNTHETIC-V1-SUBMITTED',
        );
        store.acknowledgeOffline(
          submitted,
          OfflineAcknowledgement(fixture.issued, false),
        );
        store.persistCompletionIntent(preparationB, 1);
        final pending = await store.createPending(
          eventId: eventId,
          checkpointId: checkpointId,
          studentId: 'SYNTHETIC-ONLINE-PENDING',
        );
        await store.close();
        final key = keys.values[SecureAttendanceStore.encryptionKeyName]!;
        Database raw() {
          final db = sqlite3.open(databasePath);
          db.execute("PRAGMA key = \"x'$key'\";");
          return db;
        }

        final old = raw();
        for (final table in [
          'offline_v2_claims',
          'offline_v2_preparations',
          'offline_v2_requests',
        ]) {
          old.execute('DROP TABLE $table;');
        }
        old.execute('PRAGMA user_version = 3;');
        const tables = [
          'attendance_scans',
          'offline_requests',
          'offline_preparations',
          'offline_claims',
          'offline_accounting',
        ];
        Map<String, Object> snapshot(Database db) => {
          for (final table in tables)
            table: db
                .select('SELECT * FROM $table ORDER BY rowid;')
                .map((row) => row.values.toList())
                .toList(),
        };
        final before = snapshot(old);
        old.close();
        store = await open();
        expect(
          store.readQueuedOffline(preparationA).single.parameters,
          queued.parameters,
        );
        expect(store.preparationSummary(preparationA).counts.blocked, 1);
        expect(store.preparationSummary(preparationB).intent, 1);
        expect((await store.readPending()).single.scanId, pending.scanId);
        expect(
          () => store.reserveV2Request(scope, observation(1000)),
          throwsStateError,
        );
        await store.close();
        final after = raw();
        expect(after.select('PRAGMA user_version;').single.values.single, 5);
        expect(snapshot(after), before);
        after.close();
        // Another account's v2 claim can coexist, but the guard counts both.
        store = await open(staff: staffB);
        final v2req = store.reserveV2Request(scope, observation(1000));
        final v2prep = V2Preparation.parse(
          {...prepResponse(v2req.id), 'staff_user_id': staffB},
          scope,
          staffB,
          v2req.id,
        );
        store.saveV2Preparation(
          v2req,
          v2prep,
          V2Anchor(observation(1000), observation(1200), 'original'),
        );
        final v2claim = store.createV2Claim(
          preparationId: preparationV2,
          checkpointId: checkpointV2,
          studentId: 'SYNTHETIC-V2-QUEUED',
          qr: observation(3603200),
          confirmation: observation(3603400),
        );
        expect(store.installationUnresolvedCount(), 3);
        expect(store.preparations(), isEmpty);
        await store.close();
        store = await open();
        expect(store.findV2Preparation(scope), isNull);
        expect(store.installationUnresolvedCount(), 3);
        expect(store.readQueuedOffline(preparationA).single.id, queued.id);
        await store.close();
        store = await open(staff: staffB);
        expect(
          store.unresolvedV2Claims(preparationV2).single.payload,
          v2claim.payload,
        );
      },
    );

    testWidgets('Events discovers assignments; Activity retains recovery', (
      tester,
    ) async {
      await prepare();
      start();
      final original = await capture();
      controller.stop();
      final requests = <String>[];
      var denyDiscovery = false;
      final item = {
        ...assignedItem(
          event: '92000000-0000-4000-8000-000000000099',
          assignment: '93000000-0000-4000-8000-000000000099',
        ),
        'organization_id': '91000000-0000-4000-8000-000000000099',
        'title': 'Registered assembly',
      };
      final otherItem = {
        ...assignedItem(
          event: '92000000-0000-4000-8000-000000000098',
          assignment: '93000000-0000-4000-8000-000000000098',
        ),
        'title': 'Other registered assembly',
      };
      final transport = MockClient((request) async {
        final name = request.url.path.split('/').last;
        requests.add(name);
        expect(request.headers['authorization'], 'Bearer owner-token');
        if (name == 'list_assigned_events_v2' && denyDiscovery) {
          return http.Response(
            '{"code":"42501","message":"Denied","details":null,"hint":null}',
            403,
            headers: {'content-type': 'application/json'},
            request: request,
          );
        }
        final Object response = switch (name) {
          'organizations' => [
            {'id': organization, 'name': 'Engineering'},
            {'id': item['organization_id'], 'name': 'Student Council'},
          ],
          'my_account_identity' => {
            'user_id': staffA,
            'verified_email': 'officer@hnu.edu.ph',
            'student': null,
            'organization_roles': [
              {'organization_id': organization, 'role': 'staff'},
              {'organization_id': item['organization_id'], 'role': 'staff'},
            ],
            'platform_admin': false,
          },
          'list_assigned_events_v2' => {
            'policy_version': 2,
            'items': [otherItem, item],
            'total': 2,
          },
          'get_assigned_event_v2' => {
            ...item,
            'checkpoints': scope.checkpoints.map((c) => c.toJson()).toList(),
          },
          _ => throw StateError('Unexpected RPC'),
        };
        return http.Response(
          jsonEncode(response),
          200,
          headers: {'content-type': 'application/json'},
          request: request,
        );
      });
      // The injected bearer/session does not use GoTrue refresh. Keep the
      // SDK's real JSON-isolate lifecycle outside the fake widget clock.
      late final SupabaseClient client;
      await tester.runAsync(() async {
        client = SupabaseClient(
          'https://project.example',
          'sb_publishable_synthetic_test',
          authOptions: const AuthClientOptions(autoRefreshToken: false),
          accessToken: () async => 'other-token',
          httpClient: transport,
        );
      });
      final gateway = EntryStaffGateway(client, requests);
      final scanner = SupabaseStaffScanGateway.test(
        currentStaffId: () => staffA,
        currentSession: gateway.currentStaffSession,
        ingest: (_, _) async => throw StateError('Unexpected legacy RPC'),
        v2Rpc: backend.call,
        openStore: (_) async => store,
      );
      tester.view.physicalSize = const Size(1000, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      try {
        final home = StaffWorkspace(gateway: gateway, scanGateway: scanner);
        await tester.pumpWidget(MaterialApp(home: home));
        await tester.pumpAndSettle();
        expect(requests.first, 'activation');
        expect(requests, contains('legacy'));
        expect(requests, contains('my_account_identity'));
        expect(requests, contains('list_assigned_events_v2'));
        expect(requests, contains('organizations'));
        // Organization-first Home surfaces joined organizations and upcoming
        // assigned events; Events lists all direct Policy-2, legacy, and local
        // preparations cleanly.
        expect(find.text('Engineering'), findsOneWidget);
        expect(find.text('Student Council'), findsOneWidget);
        expect(find.text('Registered assembly'), findsWidgets);

        await tester.tap(find.byKey(const Key('open-drawer-button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('drawer-events')));
        await tester.pumpAndSettle();
        expect(find.text('Registered assembly'), findsOneWidget);
        expect(find.text('Other registered assembly'), findsOneWidget);
        expect(find.text('Legacy assembly'), findsOneWidget);
        // Saved offline preparation is independently available on Events.
        expect(find.text('Synthetic assembly'), findsOneWidget);

        // Profile avatar opens verified Account dialog with organization links.
        await tester.tap(find.byKey(const Key('open-account-button')));
        await tester.pumpAndSettle();
        expect(find.text('officer@hnu.edu.ph'), findsOneWidget);
        expect(find.text('Engineering'), findsWidgets);
        await tester.tap(find.text('Student Council').last);
        await tester.pumpAndSettle();
        // Selecting an organization opens its dedicated workspace cleanly.
        expect(find.text('Registered assembly'), findsOneWidget);
        expect(find.text('Other registered assembly'), findsNothing);
        await tester.tap(find.text('Registered assembly'));
        await tester.pumpAndSettle();
        expect(find.text('Save for offline'), findsOneWidget);
        expect(backend.calls, [V2Rpc.prepare]);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();

        // Sync and recovery retains account-scoped saved recovery even if
        // discovery fails and legacy loading is pending.
        denyDiscovery = true;
        await tester.tap(find.byKey(const Key('open-drawer-button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('drawer-sync')));
        await tester.pumpAndSettle();
        gateway.pendingLegacy = Completer<List<StaffEvent>>();
        final binding = tester.binding;
        binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await tester.pump();
        expect(find.text('Synthetic assembly'), findsOneWidget);
        await tester.tap(find.text('Check & upload'));
        await tester.pumpAndSettle();
        gateway.pendingLegacy!.completeError(StateError('Legacy unavailable'));
        await tester.pumpAndSettle();
        expect(find.text('Synthetic assembly'), findsOneWidget);
        expect(find.text('Waiting'), findsOneWidget);
        expect(backend.calls, [V2Rpc.prepare]);
        expect(
          store.unresolvedV2Claims(preparationV2).single.payload,
          original.payload,
        );
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        final pending = gateway.pendingLegacy;
        if (pending != null && !pending.isCompleted) {
          pending.complete([]);
        }
        await tester.pump();
        await scanner.close();
        await tester.runAsync(client.dispose);
        transport.close();
      }
    });

    testWidgets('collecting requires explicit stop before voluntary Back', (
      tester,
    ) async {
      await prepare();
      start();
      final discovery = V2Discovery(
        owner: staffA,
        available: () => controller.accountAvailable,
        session: () async => const StaffScanSession(
          staffUserId: staffA,
          accessToken: 'owner-token',
        ),
        rpc: (_, _, _) async => {'policy_version': 2, 'items': [], 'total': 0},
      );
      tester.view.physicalSize = const Size(1000, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => Navigator.of(context).push<bool>(
                  MaterialPageRoute(
                    builder: (_) => EntryV2Workspace(
                      controller: controller,
                      discovery: discovery,
                      accountChanges: const Stream<String?>.empty(),
                    ),
                  ),
                ),
                child: const Text('Open policy 2'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open policy 2'));
      await tester.pumpAndSettle();
      expect(find.text('Done scanning'), findsOneWidget);
      final guidance = find.textContaining(
        'Scans save directly on this device',
      );
      expect(guidance, findsOneWidget);
      expect(
        tester.getTopLeft(guidance).dy,
        lessThan(tester.getTopLeft(find.text('Open QR scanner')).dy),
      );
      tester.view.physicalSize = const Size(390, 844);
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(find.text('Open QR scanner'), 120);
      await tester.ensureVisible(find.text('Open QR scanner'));
      await tester.pumpAndSettle();
      expect(find.text('Open QR scanner').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Done scanning'), findsOneWidget);
      expect(
        find.textContaining('Tap Done scanning before leaving'),
        findsOneWidget,
      );
      await tester.scrollUntilVisible(find.text('Done scanning'), 120);
      await tester.ensureVisible(find.text('Done scanning'));
      await tester.tap(find.text('Done scanning'));
      await tester.pumpAndSettle();
      expect(controller.collecting, isFalse);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Open policy 2'), findsOneWidget);
      expect(backend.sent, isEmpty);
    });

    testWidgets('pending operation permits explicit bounded leave', (
      tester,
    ) async {
      await prepare();
      start();
      final claim = await capture();
      controller.stop();
      backend.state = 'SYNCING';
      backend.submitStarted = Completer<void>();
      backend.releaseSubmit = Completer<void>(); // Held transport.
      final discovery = V2Discovery(
        owner: staffA,
        available: () => controller.accountAvailable,
        session: () async => const StaffScanSession(
          staffUserId: staffA,
          accessToken: 'owner-token',
        ),
        rpc: (_, _, _) async => {'policy_version': 2, 'items': [], 'total': 0},
      );
      tester.view.physicalSize = const Size(1000, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => Navigator.of(context).push<bool>(
                  MaterialPageRoute(
                    builder: (_) => EntryV2Workspace(
                      controller: controller,
                      discovery: discovery,
                      accountChanges: const Stream<String?>.empty(),
                    ),
                  ),
                ),
                child: const Text('Open policy 2'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open policy 2'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Synthetic assembly'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Check event status'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('v2-sync-action')));
      await tester.pump();
      expect(backend.submitStarted!.isCompleted, isTrue);
      await tester.binding.handlePopRoute();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('Leave while action is running?'), findsOneWidget);
      await tester.tap(find.text('Leave'));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('Open policy 2'), findsOneWidget);
      expect(controller.accountAvailable, isFalse);
      expect(
        store.unresolvedV2Claims(preparationV2).single.payload,
        claim.payload,
      );
      expect(store.v2Counts(preparationV2).attempted, 1);
      // The response is still held. No timeout or settlement was inferred.
      controller = bind();
      controller.selectSaved(preparationV2);
      expect(controller.counts!.attempted, 1);
      backend.releaseSubmit!.complete();
      await tester.pumpAndSettle();
      expect(controller.counts!.attempted, 1);
      expect(backend.sent, [claim.parameters]);
    });

    testWidgets(
      'ordinary saved recovery does not wait for unavailable discovery',
      (tester) async {
        await prepare();
        final pending = Completer<dynamic>();
        final discovery = V2Discovery(
          owner: staffA,
          available: () => controller.accountAvailable,
          session: () async => const StaffScanSession(
            staffUserId: staffA,
            accessToken: 'owner-token',
          ),
          rpc: (_, _, _) => pending.future,
        );
        tester.view.physicalSize = const Size(1000, 1600);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(
          MaterialApp(
            home: EntryV2Workspace(
              controller: controller,
              discovery: discovery,
              accountChanges: const Stream<String?>.empty(),
            ),
          ),
        );
        await tester.pump();
        await tester.tap(find.text('Synthetic assembly'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Continue scanning'));
        await tester.pumpAndSettle();
        expect(controller.collecting, isTrue);
        expect(controller.selected!.anchor.response!.elapsedMs, 1200);
        pending.complete({
          'policy_version': 2,
          'items': [assignedItem(state: 'SYNCING', exists: true)],
          'total': 1,
        });
        await tester.pumpAndSettle();
        expect(controller.collecting, isTrue);
        expect(backend.calls, [V2Rpc.prepare]);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'current detail denial fences saved OPEN without erasing evidence',
      (tester) async {
        backend.state = 'OPEN';
        await prepare();
        start();
        final claim = await capture();
        controller.stop();
        final discovery = V2Discovery(
          owner: staffA,
          available: () => controller.accountAvailable,
          session: () async => const StaffScanSession(
            staffUserId: staffA,
            accessToken: 'owner-token',
          ),
          rpc: (name, _, _) async {
            if (name == 'list_assigned_events_v2') {
              return {
                'policy_version': 2,
                'items': [assignedItem(state: 'OPEN', exists: true)],
                'total': 1,
              };
            }
            throw const PostgrestException(message: 'denied', code: '42501');
          },
        );
        tester.view.physicalSize = const Size(1000, 1600);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(
          MaterialApp(
            home: EntryV2Workspace(
              controller: controller,
              discovery: discovery,
              accountChanges: const Stream<String?>.empty(),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Synthetic assembly').first);
        await tester.pumpAndSettle();
        expect(store.readV2Preparation(preparationV2).captureClosed, isTrue);
        expect(
          store.unresolvedV2Claims(preparationV2).single.payload,
          claim.payload,
        );
        expect(find.text('Scanning closed'), findsWidgets);
        expect(
          find.textContaining('organization access needs to be updated'),
          findsOneWidget,
        );
        expect(backend.sent, isEmpty);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets('checked preparation status supersedes stale detail label', (
      tester,
    ) async {
      backend.state = 'OPEN';
      await prepare();
      start();
      final claim = await capture();
      controller.stop();
      final item = assignedItem(state: 'OPEN', exists: true);
      final discovery = V2Discovery(
        owner: staffA,
        available: () => controller.accountAvailable,
        session: () async => const StaffScanSession(
          staffUserId: staffA,
          accessToken: 'owner-token',
        ),
        rpc: (name, _, _) async {
          if (name == 'list_assigned_events_v2') {
            return {
              'policy_version': 2,
              'items': [item],
              'total': 1,
            };
          }
          return {
            ...item,
            'checkpoints': scope.checkpoints.map((c) => c.toJson()).toList(),
          };
        },
      );
      tester.view.physicalSize = const Size(1000, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          home: EntryV2Workspace(
            controller: controller,
            discovery: discovery,
            accountChanges: const Stream<String?>.empty(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Synthetic assembly').first);
      await tester.pumpAndSettle();
      expect(find.text('Open'), findsWidgets);
      expect(find.text('Check event status first'), findsOneWidget);
      backend.state = 'SYNCING';
      await tester.tap(find.text('Check event status'));
      await tester.pumpAndSettle();
      expect(find.text('Ready to upload'), findsWidgets);
      expect(find.textContaining('Uploaded so far: 0'), findsOneWidget);
      expect(find.text('Check event status first'), findsNothing);
      final sync = find.byKey(const Key('v2-sync-action'));
      expect(tester.widget<ButtonStyleButton>(sync).onPressed, isNotNull);
      expect(backend.sent, isEmpty);
      expect(
        store.unresolvedV2Claims(preparationV2).single.payload,
        claim.payload,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets(
      'new uploads wait for verified SYNCING and recheck at dispatch',
      (tester) async {
        await prepare();
        start();
        final claim = await capture();
        controller.stop();
        final discovery = V2Discovery(
          owner: staffA,
          available: () => controller.accountAvailable,
          session: () async => const StaffScanSession(
            staffUserId: staffA,
            accessToken: 'owner-token',
          ),
          rpc: (_, _, _) async => {
            'policy_version': 2,
            'items': [],
            'total': 0,
          },
        );
        tester.view.physicalSize = const Size(1000, 1600);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(
          MaterialApp(
            home: EntryV2Workspace(
              controller: controller,
              discovery: discovery,
              accountChanges: const Stream<String?>.empty(),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Synthetic assembly'));
        await tester.pumpAndSettle();
        Finder syncButton() => find.byKey(const Key('v2-sync-action'));
        expect(
          tester.widget<ButtonStyleButton>(syncButton()).onPressed,
          isNull,
        );
        expect(find.textContaining('Check event status first'), findsOneWidget);
        expect(backend.sent, isEmpty);

        Future<void> status() async {
          await tester.tap(find.text('Check event status'));
          await tester.pumpAndSettle();
        }

        await status(); // DRAFT
        expect(
          tester.widget<ButtonStyleButton>(syncButton()).onPressed,
          isNull,
        );
        backend.state = 'OPEN';
        await status();
        expect(
          tester.widget<ButtonStyleButton>(syncButton()).onPressed,
          isNull,
        );
        expect(
          find.textContaining(
            'Wait for your organization Head to open uploads',
          ),
          findsOneWidget,
        );
        expect(find.textContaining('Scanning is still open'), findsOneWidget);
        backend.state = 'SYNCING';
        await status();
        expect(
          tester.widget<ButtonStyleButton>(syncButton()).onPressed,
          isNotNull,
        );
        expect(find.textContaining('Tap Upload below'), findsOneWidget);
        expect(
          find.textContaining(
            'Wait for your organization Head to open uploads',
          ),
          findsNothing,
        );
        expect(backend.sent, isEmpty); // Status refresh never uploads.

        backend.state = 'FINALIZED';
        backend.sealed = true;
        backend.disposition = 'completed';
        await tester.tap(syncButton());
        await tester.pumpAndSettle();
        expect(backend.sent, isEmpty);
        expect(controller.counts!.queued, 1);
        expect(
          store.unresolvedV2Claims(preparationV2).single.payload,
          claim.payload,
        );
        expect(
          tester.widget<ButtonStyleButton>(syncButton()).onPressed,
          isNull,
        );
      },
    );

    testWidgets('recovery feedback distinguishes denied and ambiguous upload', (
      tester,
    ) async {
      await prepare();
      start();
      final claim = await capture();
      controller.stop();
      backend.state = 'SYNCING';
      final discovery = V2Discovery(
        owner: staffA,
        available: () => controller.accountAvailable,
        session: () async => const StaffScanSession(
          staffUserId: staffA,
          accessToken: 'owner-token',
        ),
        rpc: (_, _, _) async => {'policy_version': 2, 'items': [], 'total': 0},
      );
      tester.view.physicalSize = const Size(1000, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          home: EntryV2Workspace(
            controller: controller,
            discovery: discovery,
            accountChanges: const Stream<String?>.empty(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Synthetic assembly'));
      await tester.pumpAndSettle();

      Future<void> sync() async {
        await tester.tap(find.byKey(const Key('v2-sync-action')));
        await tester.pumpAndSettle();
      }

      Future<void> status() async {
        await tester.tap(find.text('Check event status'));
        await tester.pumpAndSettle();
      }

      backend.denyStatus = true;
      await status();
      expect(
        find.textContaining('organization access needs to be updated'),
        findsOneWidget,
      );
      expect(find.textContaining('Check event status first'), findsOneWidget);
      expect(find.textContaining('Tap Upload below'), findsNothing);
      expect(controller.selected!.captureClosed, isTrue);
      expect(backend.sent, isEmpty);
      backend.denyStatus = false;
      backend.denySubmit = '55000';
      await status();
      await sync();
      expect(
        find.textContaining('no longer available for this action'),
        findsOneWidget,
      );
      expect(controller.counts!.queued, 1);
      backend.denySubmit = '42501';
      await status();
      await sync();
      expect(
        find.textContaining('organization access needs to be updated'),
        findsOneWidget,
      );
      expect(controller.counts!.queued, 1);
      backend.denySubmit = null;
      backend.loseSubmit = true;
      await status();
      await sync();
      expect(
        find.textContaining('Attendance couldn\'t be uploaded'),
        findsOneWidget,
      );
      expect(controller.counts!.attempted, 1);
      expect(
        store.unresolvedV2Claims(preparationV2).single.payload,
        claim.payload,
      );
      expect(find.textContaining('synthetic denial'), findsNothing);
      backend.denySubmit = '42501';
      await tester.tap(find.text('Retry interrupted uploads'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('organization access needs to be updated'),
        findsOneWidget,
      );
      expect(controller.counts!.attempted, 1);
      backend.denySubmit = null;
      backend.malformedAck = true;
      await tester.tap(find.text('Retry interrupted uploads'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Couldn\'t confirm the update'),
        findsOneWidget,
      );
      expect(controller.counts!.attempted, 1);
      backend.malformedAck = false;
      await tester.tap(find.text('Retry interrupted uploads'));
      await tester.pumpAndSettle();
      expect(controller.counts!.submitted, 1);
      expect(backend.sent, List.filled(6, claim.parameters));
      expect(
        find.textContaining('Attendance couldn\'t be uploaded'),
        findsNothing,
      );
      expect(controller.canResume, isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('unsafe status and delayed failure do not imply success', (
      tester,
    ) async {
      backend.state = 'OPEN';
      await prepare();
      start();
      final claim = await capture();
      controller.stop();
      final changes = StreamController<String?>.broadcast(sync: true);
      addTearDown(changes.close);
      final discovery = V2Discovery(
        owner: staffA,
        available: () => controller.accountAvailable,
        session: () async => const StaffScanSession(
          staffUserId: staffA,
          accessToken: 'owner-token',
        ),
        rpc: (_, _, _) async => {'policy_version': 2, 'items': [], 'total': 0},
      );
      tester.view.physicalSize = const Size(1000, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          home: EntryV2Workspace(
            controller: controller,
            discovery: discovery,
            accountChanges: changes.stream,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Synthetic assembly'));
      await tester.pumpAndSettle();

      Future<void> status() async {
        await tester.tap(find.text('Check event status'));
        await tester.pumpAndSettle();
      }

      backend.statusFailure = '55000';
      await status();
      expect(
        find.textContaining('no longer available for this action'),
        findsOneWidget,
      );
      expect(find.textContaining('synthetic private detail'), findsNothing);
      backend.statusFailure = null;
      backend.malformedStatus = true;
      await status();
      expect(
        find.textContaining('Couldn\'t confirm the update'),
        findsOneWidget,
      );
      expect(find.textContaining('Uploaded so far:'), findsNothing);
      backend.malformedStatus = false;
      backend.state = 'DRAFT';
      await status();
      expect(
        find.textContaining('event status doesn\'t match your saved scans'),
        findsOneWidget,
      );
      expect(controller.selected!.captureClosed, isTrue);
      backend.state = 'SYNCING';
      await status();
      backend.submitStarted = Completer<void>();
      backend.releaseSubmit = Completer<void>();
      backend.loseSubmit = true;
      await tester.tap(find.byKey(const Key('v2-sync-action')));
      await tester.pump();
      expect(backend.submitStarted!.isCompleted, isTrue);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      backend.releaseSubmit!.complete();
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Attendance couldn\'t be uploaded'),
        findsNothing,
      );
      expect(find.textContaining('not confirmed'), findsNothing);
      expect(controller.counts!.attempted, 1);
      expect(find.text('Needs retry'), findsOneWidget);
      expect(
        store.unresolvedV2Claims(preparationV2).single.payload,
        claim.payload,
      );
      expect(
        find.textContaining('Some uploads were interrupted'),
        findsOneWidget,
      );

      final recovery = find.text('Retry interrupted uploads');
      final warning = find.textContaining('1 scan wasn\'t confirmed yet.');
      expect(warning, findsOneWidget);
      expect(
        find.textContaining('Your saved scans are still on this device'),
        findsOneWidget,
      );
      expect(
        tester.getTopLeft(warning).dy,
        lessThan(tester.getTopLeft(recovery).dy),
      );
      backend.submitStarted = Completer<void>();
      backend.releaseSubmit = Completer<void>();
      backend.loseSubmit = true;
      await tester.tap(recovery);
      await tester.pump();
      expect(backend.submitStarted!.isCompleted, isTrue);
      owner = staffB;
      epoch++;
      changes.add(staffB);
      await tester.pump();
      expect(find.text('You\'ve been signed out'), findsOneWidget);
      expect(find.textContaining('Synthetic assembly'), findsNothing);
      owner = staffA;
      epoch++;
      changes.add(staffA);
      backend.releaseSubmit!.complete();
      await tester.pumpAndSettle();
      expect(find.textContaining('not confirmed'), findsNothing);
      expect(find.text('You\'ve been signed out'), findsOneWidget);
      expect(
        store.unresolvedV2Claims(preparationV2).single.payload,
        claim.payload,
      );
      await tester.pumpWidget(const SizedBox.shrink());

      controller = bind();
      backend.submitStarted = null;
      backend.releaseSubmit = null;
      await tester.pumpWidget(
        MaterialApp(
          home: EntryV2Workspace(
            controller: controller,
            discovery: discovery,
            accountChanges: changes.stream,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Synthetic assembly'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Some uploads were interrupted'),
        findsOneWidget,
      );
      await tester.tap(find.text('Retry interrupted uploads'));
      await tester.pumpAndSettle();
      expect(controller.counts!.submitted, 1);
      expect(backend.sent, List.filled(3, claim.parameters));
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets(
      'completion confirmation interruption retains original intent',
      (tester) async {
        await prepare();
        start();
        await capture();
        controller.stop();
        backend.state = 'SYNCING';
        await controller.sync();
        final discovery = V2Discovery(
          owner: staffA,
          available: () => controller.accountAvailable,
          session: () async => const StaffScanSession(
            staffUserId: staffA,
            accessToken: 'owner-token',
          ),
          rpc: (_, _, _) async => {
            'policy_version': 2,
            'items': [],
            'total': 0,
          },
        );
        tester.view.physicalSize = const Size(1000, 1600);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(
          MaterialApp(
            home: EntryV2Workspace(
              controller: controller,
              discovery: discovery,
              accountChanges: const Stream<String?>.empty(),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Synthetic assembly'));
        await tester.pumpAndSettle();

        final complete = find.byKey(const Key('v2-complete-action'));
        expect(tester.widget<ButtonStyleButton>(complete).onPressed, isNull);
        await tester.tap(find.text('Check event status'));
        await tester.pumpAndSettle();
        expect(tester.widget<ButtonStyleButton>(complete).onPressed, isNotNull);
        await tester.tap(complete);
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('Finish uploading for this event?'), findsOneWidget);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pumpAndSettle();
        expect(find.text('Finish uploading for this event?'), findsNothing);
        expect(backend.completions, isEmpty);
        expect(controller.selected!.intent, isNull);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        expect(tester.widget<ButtonStyleButton>(complete).onPressed, isNull);
        await tester.tap(find.text('Check event status'));
        await tester.pumpAndSettle();
        backend.loseComplete = true;
        await tester.tap(complete);
        await tester.pump(const Duration(milliseconds: 300));
        expect(
          find.textContaining('1 scan has been uploaded.'),
          findsOneWidget,
        );
        expect(
          find.textContaining('stops further scanning for this event'),
          findsOneWidget,
        );
        expect(backend.completions, isEmpty);
        await tester.tap(find.text('Finish (1 scan)'));
        await tester.pumpAndSettle();
        expect(backend.completions, [1]);
        expect(controller.selected!.intent, 1);
        expect(controller.selected!.completionReceipt, isNull);
        expect(
          find.textContaining('Your saved scans are still on this device'),
          findsOneWidget,
        );
        expect(
          find.textContaining('We couldn\'t confirm your final count'),
          findsOneWidget,
        );
        expect(find.textContaining('synthetic lost response'), findsNothing);

        await tester.tap(find.text('Retry final count'));
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.textContaining('Retry finish (1 scan)'), findsOneWidget);
        const retryMessage = 'This retries your earlier final count of 1 scan.';
        expect(find.textContaining(retryMessage), findsOneWidget);
        await tester.tap(find.text('Retry finish (1 scan)'));
        await tester.pumpAndSettle();
        expect(backend.completions, [1, 1]);
        expect(controller.selected!.completionReceipt!['replayed'], isTrue);
        expect(controller.selected!.disposition, 'completed');
        expect(
          find.textContaining('Your scan count has been submitted'),
          findsOneWidget,
        );
        expect(tester.widget<ButtonStyleButton>(complete).onPressed, isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets('zero completion waits for checked closure, even online', (
      tester,
    ) async {
      await prepare();
      controller.stop();
      backend.state = 'OPEN';
      final discovery = V2Discovery(
        owner: staffA,
        available: () => controller.accountAvailable,
        session: () async => const StaffScanSession(
          staffUserId: staffA,
          accessToken: 'owner-token',
        ),
        rpc: (_, _, _) async => {'policy_version': 2, 'items': [], 'total': 0},
      );
      tester.view.physicalSize = const Size(1000, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          home: EntryV2Workspace(
            controller: controller,
            discovery: discovery,
            accountChanges: const Stream<String?>.empty(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Synthetic assembly'));
      await tester.pumpAndSettle();
      final complete = find.byKey(const Key('v2-complete-action'));
      Future<void> status() async {
        await tester.tap(find.text('Check event status'));
        await tester.pumpAndSettle();
      }

      expect(tester.widget<ButtonStyleButton>(complete).onPressed, isNull);
      await status();
      expect(tester.widget<ButtonStyleButton>(complete).onPressed, isNull);
      expect(
        find.textContaining('Wait for your organization Head to open uploads'),
        findsOneWidget,
      );
      backend.state = 'SYNCING';
      backend.sealed = true;
      await status();
      expect(find.textContaining('Uploads are closed'), findsWidgets);
      expect(tester.widget<ButtonStyleButton>(complete).onPressed, isNotNull);
      expect(backend.completions, isEmpty);
      await tester.tap(complete);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Finish uploading for this event?'), findsOneWidget);
      expect(backend.completions, isEmpty);
      expect(
        find.textContaining('0 scans have been uploaded.'),
        findsOneWidget,
      );
      await tester.tap(find.text('Finish (0 scans)'));
      await tester.pumpAndSettle();
      expect(backend.completions, [0]);
      expect(backend.sent, isEmpty);
      expect(controller.selected!.disposition, 'completed');
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('feedback belongs only to its saved preparation', (
      tester,
    ) async {
      await prepare();
      controller.stop();
      backend.statusFailure = '42501';
      const otherEvent = '92000000-0000-4000-8000-000000000002';
      const otherAssignment = '93000000-0000-4000-8000-000000000002';
      const otherPreparation = '94000000-0000-4000-8000-000000000002';
      final otherScope = V2Scope(
        eventId: otherEvent,
        assignmentId: otherAssignment,
        organizationId: organization,
        checkpoints: scope.checkpoints,
      );
      final otherRequest = store.reserveV2Request(
        otherScope,
        observation(1000),
      );
      final otherReceipt = {
        ...prepResponse(otherRequest.id),
        'event_id': otherEvent,
        'assignment_id': otherAssignment,
        'preparation_id': otherPreparation,
        'event_title': 'Other synthetic assembly',
      };
      store.saveV2Preparation(
        otherRequest,
        V2Preparation.parse(otherReceipt, otherScope, staffA, otherRequest.id),
        V2Anchor(observation(1000), observation(1200), 'original'),
      );
      final discovery = V2Discovery(
        owner: staffA,
        available: () => controller.accountAvailable,
        session: () async => const StaffScanSession(
          staffUserId: staffA,
          accessToken: 'owner-token',
        ),
        rpc: (_, _, _) async => {'policy_version': 2, 'items': [], 'total': 0},
      );
      tester.view.physicalSize = const Size(1000, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          home: EntryV2Workspace(
            controller: controller,
            discovery: discovery,
            accountChanges: const Stream<String?>.empty(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Synthetic assembly').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Check event status'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('organization access needs to be updated'),
        findsOneWidget,
      );
      await tester.scrollUntilVisible(
        find.text('Other synthetic assembly').first,
        200,
      );
      await tester.tap(find.text('Other synthetic assembly').first);
      await tester.pumpAndSettle();
      expect(controller.selected!.preparation.id, otherPreparation);
      expect(
        find.textContaining('organization access needs to be updated'),
        findsNothing,
      );
      expect(
        store.readV2Preparation(preparationV2).preparation.id,
        preparationV2,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets(
      'fixture UI warns, confirms, masks and never uploads from capture',
      (tester) async {
        tester.view.physicalSize = const Size(1000, 1600);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        clock.pair(1000, 1200);
        await tester.pumpWidget(
          MaterialApp(
            home: OfflineV2FixtureWorkspace(
              controller: controller,
              fixtures: [scope],
              accountChanges: const Stream<void>.empty(),
              scannerBuilder: (_, onValue, _) => TextButton(
                onPressed: () => onValue('00000123456'),
                child: const Text('Emit synthetic QR'),
              ),
            ),
          ),
        );
        await tester.tap(find.byType(DropdownButton<int>));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Fixture 1').last);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Prepare online'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Resume local collection'));
        await tester.pumpAndSettle();
        await tester.tap(find.byType(DropdownButton<String>));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Entrance (IN)').last);
        await tester.pumpAndSettle();
        clock.pair(3200, 3400);
        await tester.tap(find.text('Scan QR'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Emit synthetic QR'));
        // A busy indicator animates behind the modal until capture finishes.
        // Advance route transitions without waiting for all tickers to stop.
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pump(const Duration(milliseconds: 500));
        expect(find.text('Schedule warning'), findsOneWidget);
        await tester.tap(find.text('Continue'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pump(const Duration(milliseconds: 500));
        expect(find.text('Confirm local capture'), findsOneWidget);
        expect(find.textContaining('••••3456'), findsOneWidget);
        expect(find.textContaining('00000123456'), findsNothing);
        await tester.tap(find.text('Save locally'));
        await tester.pumpAndSettle();
        expect(find.textContaining('Queued: 1'), findsOneWidget);
        expect(backend.calls, [V2Rpc.prepare]);
      },
    );
  });
}
