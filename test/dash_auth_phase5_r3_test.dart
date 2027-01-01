import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hnu_dash_mobile/account_identity.dart';
import 'package:hnu_dash_mobile/dash_theme.dart';
import 'package:hnu_dash_mobile/head_management.dart';
import 'package:hnu_dash_mobile/scan_ingestion.dart';
import 'package:hnu_dash_mobile/ui/event_management_sheet.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const _orgA = '20000000-0000-4000-8000-000000000010';
const _eventA = '30000000-0000-4000-8000-000000000010';
const _owner = '10000000-0000-4000-8000-000000000001';
const _s1 = '10000000-0000-4000-8000-000000000101';
const _s2 = '10000000-0000-4000-8000-000000000102';
const _s3 = '10000000-0000-4000-8000-000000000103';
const _s4 = '10000000-0000-4000-8000-000000000104';
const _s5 = '10000000-0000-4000-8000-000000000105';
const _a1 = '10000000-0000-4000-8000-000000000201';
const _a2 = '10000000-0000-4000-8000-000000000202';
const _a3 = '10000000-0000-4000-8000-000000000203';
const _a4 = '10000000-0000-4000-8000-000000000204';
const _a5 = '10000000-0000-4000-8000-000000000205';
const _departed = '10000000-0000-4000-8000-000000000999';
const _assign1 = '50000000-0000-4000-8000-000000000001';
const _assign2 = '50000000-0000-4000-8000-000000000002';
const _assign3 = '50000000-0000-4000-8000-000000000003';

StaffAppointmentCandidate _apptCandidate(
  String userId,
  String studentId,
  String fullName,
) => StaffAppointmentCandidate(
  userId: userId,
  studentId: studentId,
  fullName: fullName,
  programCode: 'BSIT',
  yearLevel: 2,
  verifiedEmail: '$studentId@hnu.edu.ph',
  inactiveStaffRevision: 2,
);

ManagedEventDetail _detail() => ManagedEventDetail.parse({
  'event_id': _eventA,
  'organization_id': _orgA,
  'policy_version': 2,
  'obligation_version': 2,
  'title': 'General Assembly',
  'starts_at': '2026-12-31T01:00:00Z',
  'ends_at': '2026-12-31T09:00:00Z',
  'state': 'OPEN',
  'audience': {
    'regular': {
      'mode': 'selected',
      'pairs': [
        {'program_code': 'BSIT', 'year_level': 2},
      ],
    },
    'officer': {'mode': 'all_eligible', 'pairs': const []},
  },
  'roster_frozen_at': '2026-12-31T00:00:00Z',
  'opened_at': '2026-12-31T01:00:00Z',
  'closed_at': null,
  'sync_deadline': null,
  'actor_id': _owner,
  'role': 'head',
  'checkpoints': const [],
  'roster_count': 20,
  'active_assignment_count': 2,
  'prepared_assignment_count': 1,
  'capabilities': {
    'can_edit': false,
    'can_freeze': false,
    'can_assign': true,
    'can_open': false,
  },
});

Widget _wrapEventScreen({
  required List<EventStaffAssignment> assignments,
  Map<String, String> staffNames = const {},
  Future<Map<String, String>> Function(Set<String> targetUserIds)?
  loadStaffNames,
}) => MaterialApp(
  theme: dashTheme(Brightness.light),
  home: DashEventManagementScreen(
    eventId: _eventA,
    organizationId: _orgA,
    organizationName: 'SYCOMP',
    population: const [OrgPopulationPair(programCode: 'BSIT', yearLevel: 2)],
    staffNames: staffNames,
    loadStaffNames: loadStaffNames,
    loadEvent: () async => _detail(),
    onUpdateDetails: ({
      required title,
      required startsAt,
      required endsAt,
      required audience,
    }) async {},
    onSaveCheckpoint: ({
      required checkpointId,
      required mode,
      required label,
      required direction,
      required opensAt,
      required closesAt,
      required sortOrder,
      required regularRequired,
      required regularRateCentavos,
      required officerRequired,
      required officerRateCentavos,
    }) async => throw UnimplementedError(),
    onDeleteCheckpoint: (_) async {},
    onPreviewObligations: () async => throw UnimplementedError(),
    onFreezeObligations: (_) async => throw UnimplementedError(),
    onOpenEvent: (_) async => throw UnimplementedError(),
    loadAssignments: () async => assignments,
    loadCandidates: () async => const [],
    onAssignStaff: (_) async => (assignmentId: _assign1),
    onRevokeAssignment: (_) async {},
  ),
);

void main() {
  group('P5-R3 resolveAuthorizedStaffNames pagination', () {
    final settlementItems = const [
      EventStaffCandidate(userId: _s1, fullName: 'Staff One'),
      EventStaffCandidate(userId: _s2, fullName: 'Staff Two'),
      EventStaffCandidate(userId: _s3, fullName: 'Staff Three'),
      EventStaffCandidate(userId: _s4, fullName: 'Staff Four'),
      EventStaffCandidate(userId: _s5, fullName: 'Staff Five'),
    ];
    final appointmentItems = [
      _apptCandidate(_a1, '2026-0001', 'Revoked One'),
      _apptCandidate(_a2, '2026-0002', 'Revoked Two'),
      _apptCandidate(_a3, '2026-0003', 'Revoked Three'),
      _apptCandidate(_a4, '2026-0004', 'Revoked Four'),
      _apptCandidate(_a5, '2026-0005', 'Revoked Five'),
    ];

    List<EventStaffCandidate> sliceSettlement(int limit, int offset) =>
        settlementItems.skip(offset).take(limit).toList();

    StaffAppointmentCandidatePage sliceAppointment(int limit, int offset) =>
        StaffAppointmentCandidatePage(
          organizationId: _orgA,
          total: appointmentItems.length,
          items: appointmentItems.skip(offset).take(limit).toList(),
        );

    test(
      'skips all RPC calls when targets are empty or already in initialNames',
      () async {
        var settlementCalls = 0;
        var appointmentCalls = 0;

        final emptyResult = await resolveAuthorizedStaffNames(
          targetUserIds: const {},
          loadSettlementPage: (_, _) async {
            settlementCalls++;
            return const [];
          },
          loadAppointmentPage: (_, _) async {
            appointmentCalls++;
            return sliceAppointment(2, 0);
          },
        );
        expect(emptyResult, isEmpty);

        final cachedResult = await resolveAuthorizedStaffNames(
          targetUserIds: const {_s1},
          initialNames: const {_s1: '  Staff One  '},
          loadSettlementPage: (_, _) async {
            settlementCalls++;
            return const [];
          },
          loadAppointmentPage: (_, _) async {
            appointmentCalls++;
            return sliceAppointment(2, 0);
          },
        );
        expect(cachedResult, const {_s1: 'Staff One'});
        expect(settlementCalls, 0);
        expect(appointmentCalls, 0);
      },
    );

    test('completes early on settlement page 1 without fetching page 2 or appointments', () async {
      final settlementOffsets = <int>[];
      var appointmentCalls = 0;

      final names = await resolveAuthorizedStaffNames(
        targetUserIds: const {_s2},
        pageSize: 2,
        loadSettlementPage: (limit, offset) async {
          settlementOffsets.add(offset);
          return sliceSettlement(limit, offset);
        },
        loadAppointmentPage: (_, _) async {
          appointmentCalls++;
          return sliceAppointment(2, 0);
        },
      );

      expect(names[_s2], 'Staff Two');
      expect(settlementOffsets, [0]);
      expect(appointmentCalls, 0);
    });

    test(
      'resolves target on settlement page 2 and stops before page 3',
      () async {
        final settlementOffsets = <int>[];
        var appointmentCalls = 0;

        final names = await resolveAuthorizedStaffNames(
          targetUserIds: const {_s4},
          pageSize: 2,
          loadSettlementPage: (limit, offset) async {
            settlementOffsets.add(offset);
            return sliceSettlement(limit, offset);
          },
          loadAppointmentPage: (_, _) async {
            appointmentCalls++;
            return sliceAppointment(2, 0);
          },
        );

        expect(names[_s4], 'Staff Four');
        expect(settlementOffsets, [0, 2]);
        expect(appointmentCalls, 0);
      },
    );

    test('exhausts settlement then resolves revoked Staff on appointment page 2 and stops early', () async {
      final settlementOffsets = <int>[];
      final appointmentOffsets = <int>[];

      final names = await resolveAuthorizedStaffNames(
        targetUserIds: const {_s4, _a3},
        pageSize: 2,
        loadSettlementPage: (limit, offset) async {
          settlementOffsets.add(offset);
          return sliceSettlement(limit, offset);
        },
        loadAppointmentPage: (limit, offset) async {
          appointmentOffsets.add(offset);
          return sliceAppointment(limit, offset);
        },
      );

      expect(names[_s4], 'Staff Four');
      expect(names[_a3], 'Revoked Three');
      // Settlement exhausts (0, 2, 4 -> len 1 < 2).
      expect(settlementOffsets, [0, 2, 4]);
      // Appointment stops after page 2 (offset 2) before offset 4!
      expect(appointmentOffsets, [0, 2]);
    });

    test('stops appointment lookup when offset reaches total on exact page boundary', () async {
      final appointmentOffsets = <int>[];

      final names = await resolveAuthorizedStaffNames(
        targetUserIds: const {_departed},
        pageSize: 2,
        loadAppointmentPage: (limit, offset) async {
          appointmentOffsets.add(offset);
          return StaffAppointmentCandidatePage(
            organizationId: _orgA,
            total: 2,
            items: appointmentItems.take(2).toList(),
          );
        },
      );

      expect(names.containsKey(_departed), isFalse);
      expect(appointmentOffsets, [0]);
    });

    test('exhausts all pages cleanly for departed Staff and retains distinct fallback', () async {
      final settlementOffsets = <int>[];
      final appointmentOffsets = <int>[];

      final names = await resolveAuthorizedStaffNames(
        targetUserIds: const {_s5, _a5, _departed},
        pageSize: 2,
        loadSettlementPage: (limit, offset) async {
          settlementOffsets.add(offset);
          return sliceSettlement(limit, offset);
        },
        loadAppointmentPage: (limit, offset) async {
          appointmentOffsets.add(offset);
          return sliceAppointment(limit, offset);
        },
      );

      expect(settlementOffsets, [0, 2, 4]);
      expect(appointmentOffsets, [0, 2, 4]);
      expect(names[_s5], 'Staff Five');
      expect(names[_a5], 'Revoked Five');
      expect(names.containsKey(_departed), isFalse);

      final labels = resolveDistinctStaffLabels(const [
        _s5,
        _a5,
        _departed,
      ], names);
      expect(labels[_s5], 'Staff Five');
      expect(labels[_a5], 'Revoked Five');
      expect(labels[_departed], 'Staff · 10000000…00000999');
    });

    test('terminates cleanly on repeated non-advancing pages', () async {
      var settlementCalls = 0;
      var appointmentCalls = 0;

      final names = await resolveAuthorizedStaffNames(
        targetUserIds: const {_departed},
        pageSize: 2,
        loadSettlementPage: (_, _) async {
          settlementCalls++;
          return settlementItems.take(2).toList();
        },
        loadAppointmentPage: (_, _) async {
          appointmentCalls++;
          return StaffAppointmentCandidatePage(
            organizationId: _orgA,
            total: 10,
            items: appointmentItems.take(2).toList(),
          );
        },
      );

      expect(settlementCalls, 2);
      expect(appointmentCalls, 2);
      expect(names[_s1], 'Staff One');
      expect(names[_a1], 'Revoked One');
      expect(names.containsKey(_departed), isFalse);
    });

    test('fails closed when account context changes mid-pagination', () async {
      var active = true;

      await expectLater(
        () => resolveAuthorizedStaffNames(
          targetUserIds: const {_s4},
          pageSize: 2,
          current: () => active,
          loadSettlementPage: (limit, offset) async {
            if (offset == 0) {
              active = false;
            }
            return sliceSettlement(limit, offset);
          },
        ),
        throwsStateError,
      );
    });

    test('preserves page-1 settlement names and continues to appointments on error', () async {
      final appointmentOffsets = <int>[];

      final names = await resolveAuthorizedStaffNames(
        targetUserIds: const {_s1, _a3},
        pageSize: 2,
        loadSettlementPage: (limit, offset) async {
          if (offset == 0) return sliceSettlement(limit, offset);
          throw Exception('transient settlement failure');
        },
        loadAppointmentPage: (limit, offset) async {
          appointmentOffsets.add(offset);
          return sliceAppointment(limit, offset);
        },
      );

      expect(names[_s1], 'Staff One');
      expect(names[_a3], 'Revoked Three');
      expect(appointmentOffsets, [0, 2]);
    });
  });

  group('P5-R3 readOrganizationManagedStaff settlement pagination', () {
    test(
      'paginates settlement candidates across pages and stops cleanly',
      () async {
        final settlementOffsets = <int>[];
        final client = SupabaseClient(
          'https://project.example',
          'sb_publishable_synthetic_test',
          httpClient: MockClient((request) async {
            expect(request.headers['authorization'], 'Bearer owner-token');
            if (request.url.path == '/rest/v1/organization_memberships') {
              return http.Response(
                jsonEncode([
                  {
                    'organization_id': _orgA,
                    'user_id': _s1,
                    'role': 'staff',
                    'active': true,
                    'revision': 1,
                  },
                  {
                    'organization_id': _orgA,
                    'user_id': _s4,
                    'role': 'staff',
                    'active': true,
                    'revision': 1,
                  },
                  {
                    'organization_id': _orgA,
                    'user_id': _departed,
                    'role': 'staff',
                    'active': true,
                    'revision': 1,
                  },
                ]),
                200,
                headers: {'content-type': 'application/json'},
                request: request,
              );
            }
            if (request.url.path == '/rest/v1/rpc/list_staff_candidates_v1') {
              final body = jsonDecode(request.body) as Map<String, dynamic>;
              expect(body['p_organization_id'], _orgA);
              expect(body['p_purpose'], 'settlement');
              expect(body['p_limit'], 2);
              final offset = body['p_offset'] as int;
              settlementOffsets.add(offset);
              const all = [
                {'user_id': _s1, 'full_name': 'Staff One'},
                {'user_id': _s2, 'full_name': 'Staff Two'},
                {'user_id': _s3, 'full_name': 'Staff Three'},
                {'user_id': _s4, 'full_name': 'Staff Four'},
                {'user_id': _s5, 'full_name': 'Staff Five'},
              ];
              return http.Response(
                jsonEncode(all.skip(offset).take(2).toList()),
                200,
                headers: {'content-type': 'application/json'},
                request: request,
              );
            }
            return http.Response('unexpected', 404, request: request);
          }),
        );

        final members = await readOrganizationManagedStaff(
          client: client,
          owner: _owner,
          organizationId: _orgA,
          session: () async => const StaffScanSession(
            staffUserId: _owner,
            accessToken: 'owner-token',
          ),
          current: () => true,
          settlementPageSize: 2,
        );
        await client.dispose();

        expect(settlementOffsets, [0, 2, 4]);
        final byId = {for (final m in members) m.userId: m.displayName};
        expect(byId[_s1], 'Staff One');
        expect(byId[_s4], 'Staff Four');
        expect(byId[_departed], 'Staff · 10000000…00000999');
      },
    );

    test(
      'stops settlement pagination early when all active Staff resolve',
      () async {
        final settlementOffsets = <int>[];
        final client = SupabaseClient(
          'https://project.example',
          'sb_publishable_synthetic_test',
          httpClient: MockClient((request) async {
            if (request.url.path == '/rest/v1/organization_memberships') {
              return http.Response(
                jsonEncode([
                  {
                    'organization_id': _orgA,
                    'user_id': _s1,
                    'role': 'staff',
                    'active': true,
                    'revision': 1,
                  },
                  {
                    'organization_id': _orgA,
                    'user_id': _s4,
                    'role': 'staff',
                    'active': true,
                    'revision': 1,
                  },
                ]),
                200,
                headers: {'content-type': 'application/json'},
                request: request,
              );
            }
            if (request.url.path == '/rest/v1/rpc/list_staff_candidates_v1') {
              final body = jsonDecode(request.body) as Map<String, dynamic>;
              final offset = body['p_offset'] as int;
              settlementOffsets.add(offset);
              const all = [
                {'user_id': _s1, 'full_name': 'Staff One'},
                {'user_id': _s2, 'full_name': 'Staff Two'},
                {'user_id': _s3, 'full_name': 'Staff Three'},
                {'user_id': _s4, 'full_name': 'Staff Four'},
                {'user_id': _s5, 'full_name': 'Staff Five'},
              ];
              return http.Response(
                jsonEncode(all.skip(offset).take(2).toList()),
                200,
                headers: {'content-type': 'application/json'},
                request: request,
              );
            }
            return http.Response('unexpected', 404, request: request);
          }),
        );

        final members = await readOrganizationManagedStaff(
          client: client,
          owner: _owner,
          organizationId: _orgA,
          session: () async => const StaffScanSession(
            staffUserId: _owner,
            accessToken: 'owner-token',
          ),
          current: () => true,
          settlementPageSize: 2,
        );
        await client.dispose();

        // Resolved both active Staff on page 2 (offset 2); never fetched offset 4!
        expect(settlementOffsets, [0, 2]);
        expect(members.map((m) => m.displayName), ['Staff Four', 'Staff One']);
      },
    );
  });

  group('P5-R3 DashEventManagementScreen targeted name resolution', () {
    testWidgets(
      'passes only unresolved staffUserIds and skips loader when all cached',
      (tester) async {
        final seenTargets = <Set<String>>[];
        await tester.pumpWidget(
          _wrapEventScreen(
            staffNames: const {_s1: 'Marco Reyes'},
            loadStaffNames: (targets) async {
              seenTargets.add(targets);
              return const {_s4: 'Tala Santos'};
            },
            assignments: [
              EventStaffAssignment(
                assignmentId: _assign1,
                staffUserId: _s1,
                assignedAt: DateTime.utc(2026, 12, 31, 0),
              ),
              EventStaffAssignment(
                assignmentId: _assign2,
                staffUserId: _s4,
                assignedAt: DateTime.utc(2026, 12, 31, 0, 5),
              ),
            ],
          ),
        );
        await tester.pumpAndSettle();

        expect(seenTargets, [
          {_s4},
        ]);

        // Refresh after both names are cached -> loader is skipped entirely.
        await tester.tap(find.byTooltip('Refresh event'));
        await tester.pumpAndSettle();
        expect(seenTargets, hasLength(1));
      },
    );

    testWidgets(
      'resolves subsequent-page names, disambiguates duplicates, names revocation, and keeps departed fallback',
      (tester) async {
        final settlementItems = const [
          EventStaffCandidate(userId: _s1, fullName: 'Other One'),
          EventStaffCandidate(userId: _s2, fullName: 'Other Two'),
          EventStaffCandidate(userId: _s3, fullName: 'Juan Cruz'),
        ];
        final appointmentItems = [
          _apptCandidate(_a1, '2026-0001', 'Appt One'),
          _apptCandidate(_a2, '2026-0002', 'Appt Two'),
          _apptCandidate(_a3, '2026-0003', 'Juan Cruz'),
        ];
        await tester.pumpWidget(
          _wrapEventScreen(
            loadStaffNames: (targets) => resolveAuthorizedStaffNames(
              targetUserIds: targets,
              pageSize: 2,
              loadSettlementPage: (limit, offset) async =>
                  settlementItems.skip(offset).take(limit).toList(),
              loadAppointmentPage: (limit, offset) async =>
                  StaffAppointmentCandidatePage(
                    organizationId: _orgA,
                    total: appointmentItems.length,
                    items: appointmentItems.skip(offset).take(limit).toList(),
                  ),
            ),
            assignments: [
              EventStaffAssignment(
                assignmentId: _assign1,
                staffUserId: _s3,
                assignedAt: DateTime.utc(2026, 12, 31, 0),
              ),
              EventStaffAssignment(
                assignmentId: _assign2,
                staffUserId: _a3,
                assignedAt: DateTime.utc(2026, 12, 30, 0),
                revokedAt: DateTime.utc(2026, 12, 30, 5),
              ),
              EventStaffAssignment(
                assignmentId: _assign3,
                staffUserId: _departed,
                assignedAt: DateTime.utc(2026, 12, 29, 0),
                revokedAt: DateTime.utc(2026, 12, 29, 5),
              ),
            ],
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('manage-tab-staff')));
        await tester.pumpAndSettle();

        expect(find.text('Juan Cruz (10000000…00000103)'), findsOneWidget);
        expect(find.text('Juan Cruz (10000000…00000203)'), findsOneWidget);
        expect(find.text('Staff · 10000000…00000999'), findsOneWidget);

        await tester.tap(find.byKey(const Key('revoke-assignment-$_assign1')));
        await tester.pumpAndSettle();
        expect(
          find.textContaining(
            'Revoking Juan Cruz (10000000…00000103) removes their active',
          ),
          findsOneWidget,
        );
      },
    );
  });
}
