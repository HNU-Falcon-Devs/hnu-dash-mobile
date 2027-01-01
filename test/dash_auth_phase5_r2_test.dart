import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hnu_dash_mobile/dash_theme.dart';
import 'package:hnu_dash_mobile/head_management.dart';
import 'package:hnu_dash_mobile/organization_reads.dart';
import 'package:hnu_dash_mobile/ui/dash_drawer.dart';
import 'package:hnu_dash_mobile/ui/event_management_sheet.dart';
import 'package:hnu_dash_mobile/ui/organization_workspace.dart';

const _orgA = '20000000-0000-4000-8000-000000000010';
const _eventA = '30000000-0000-4000-8000-000000000010';
const _owner = '10000000-0000-4000-8000-000000000001';
const _staff1 = '10000000-0000-4000-8000-000000000002';
const _staff2 = '10000000-0000-4000-8000-000000000003';
const _staff3 = '10000000-0000-4000-8000-000000000004';
const _assign1 = '50000000-0000-4000-8000-000000000001';
const _assign2 = '50000000-0000-4000-8000-000000000002';
const _assign3 = '50000000-0000-4000-8000-000000000003';

ManagedEventDetail _detail({bool canAssign = true}) =>
    ManagedEventDetail.parse({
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
        'can_assign': canAssign,
        'can_open': false,
      },
    });

Widget _wrapEventScreen({
  required List<EventStaffAssignment> assignments,
  Map<String, String> staffNames = const {},
  Future<Map<String, String>> Function(Set<String> targetUserIds)?
  loadStaffNames,
  Future<List<EventStaffCandidate>> Function()? loadCandidates,
  Future<void> Function(String assignmentId)? onRevokeAssignment,
  Future<({String assignmentId})> Function(String staffUserId)? onAssignStaff,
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
    loadCandidates: loadCandidates ?? () async => const [],
    onAssignStaff: onAssignStaff ?? (_) async => (assignmentId: _assign3),
    onRevokeAssignment: onRevokeAssignment ?? (_) async {},
  ),
);

void main() {
  group('P5-R1-01 staff identity label formatting', () {
    test('uses trimmed full name when available', () {
      expect(
        formatStaffDisplayName(_staff1, fullName: '  Marco Reyes  '),
        'Marco Reyes',
      );
    });

    test(
      'distinguishes prefix-colliding UUIDs across helpers and model getters',
      () {
        const m1 = ManagedStaffMember(
          userId: _staff1,
          role: 'staff',
          active: true,
          revision: 1,
        );
        const m2 = ManagedStaffMember(
          userId: _staff2,
          role: 'staff',
          active: true,
          revision: 1,
        );
        const c1 = EventStaffCandidate(userId: _staff1);
        const c2 = EventStaffCandidate(userId: _staff2);

        expect(m1.displayName, 'Staff · 10000000…00000002');
        expect(m2.displayName, 'Staff · 10000000…00000003');
        expect(c1.displayName, m1.displayName);
        expect(c2.displayName, m2.displayName);
        expect(m1.displayName, isNot(equals(m2.displayName)));
      },
    );

    test('resolveDistinctStaffLabels keeps distinct names clean and disambiguates collisions', () {
      final clean = resolveDistinctStaffLabels(
        const [_staff1, _staff2, _staff1],
        const {_staff1: 'Marco Reyes', _staff2: 'Tala Santos'},
      );
      expect(clean[_staff1], 'Marco Reyes');
      expect(clean[_staff2], 'Tala Santos');

      // Same full name for distinct user IDs gets distinct short ID suffix.
      final sameName = resolveDistinctStaffLabels(
        const [_staff1, _staff2],
        const {_staff1: 'Juan Cruz', _staff2: 'juan cruz'},
      );
      expect(sameName[_staff1], 'Juan Cruz (10000000…00000002)');
      expect(sameName[_staff2], 'juan cruz (10000000…00000003)');
      expect(sameName[_staff1], isNot(equals(sameName[_staff2])));

      // Duplicate occurrence of the same user ID does NOT add a suffix.
      final sameUserTwice = resolveDistinctStaffLabels(
        const [_staff1, _staff1],
        const {_staff1: 'Juan Cruz'},
      );
      expect(sameUserTwice[_staff1], 'Juan Cruz');

      // Even if prefix and suffix collide for distinct IDs, falls back to full UUID.
      const collideA = '10000000-aaaa-4000-8000-000000000002';
      const collideB = '10000000-bbbb-4000-8000-000000000002';
      final extreme = resolveDistinctStaffLabels(const [
        collideA,
        collideB,
      ], const {});
      expect(extreme[collideA], 'Staff · $collideA');
      expect(extreme[collideB], 'Staff · $collideB');
      expect(extreme[collideA], isNot(equals(extreme[collideB])));
    });
  });

  group('P5-R1-01 DashEventManagementScreen recognizable Staff names', () {
    testWidgets(
      'renders recognizable names in active/revoked rows and revocation dialog',
      (tester) async {
        String? revokedId;
        await tester.pumpWidget(
          _wrapEventScreen(
            staffNames: const {_staff1: 'Marco Reyes'},
            loadStaffNames: (_) async => const {
              _staff1: 'Marco Reyes',
              _staff2: 'Tala Santos',
            },
            assignments: [
              EventStaffAssignment(
                assignmentId: _assign1,
                staffUserId: _staff1,
                assignedAt: DateTime.utc(2026, 12, 31, 0),
                preparationId: '60000000-0000-4000-8000-000000000001',
                uploadedCount: 4,
              ),
              EventStaffAssignment(
                assignmentId: _assign2,
                staffUserId: _staff2,
                assignedAt: DateTime.utc(2026, 12, 30, 0),
                revokedAt: DateTime.utc(2026, 12, 30, 5),
                uploadedCount: 1,
              ),
            ],
            onRevokeAssignment: (id) async => revokedId = id,
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('manage-tab-staff')));
        await tester.pumpAndSettle();

        expect(find.text('Marco Reyes'), findsOneWidget);
        expect(find.text('Tala Santos'), findsOneWidget);
        expect(find.text('Staff · 10000000'), findsNothing);

        await tester.tap(find.byKey(const Key('revoke-assignment-$_assign1')));
        await tester.pumpAndSettle();

        expect(
          find.textContaining('Revoking Marco Reyes removes their active'),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const Key('revoke-event-staff-confirm-button')),
        );
        await tester.pumpAndSettle();

        expect(revokedId, _assign1);
        expect(
          find.text('Revoked Marco Reyes from this event.'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'keeps prefix-colliding Staff distinguishable when names are missing or loadStaffNames fails',
      (tester) async {
        await tester.pumpWidget(
          _wrapEventScreen(
            loadStaffNames: (_) async => throw Exception('offline'),
            assignments: [
              EventStaffAssignment(
                assignmentId: _assign1,
                staffUserId: _staff1,
                assignedAt: DateTime.utc(2026, 12, 31, 0),
              ),
              EventStaffAssignment(
                assignmentId: _assign2,
                staffUserId: _staff2,
                assignedAt: DateTime.utc(2026, 12, 31, 0, 5),
              ),
            ],
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('manage-tab-staff')));
        await tester.pumpAndSettle();

        expect(find.text('Staff · 10000000'), findsNothing);
        expect(find.text('Staff · 10000000…00000002'), findsOneWidget);
        expect(find.text('Staff · 10000000…00000003'), findsOneWidget);

        await tester.tap(find.byKey(const Key('revoke-assignment-$_assign2')));
        await tester.pumpAndSettle();
        expect(
          find.textContaining(
            'Revoking Staff · 10000000…00000003 removes their active',
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'caches newly assigned candidate name even without loadStaffNames',
      (tester) async {
        var assigned = false;
        await tester.pumpWidget(
          _wrapEventScreen(
            assignments: const [],
            loadCandidates: () async => const [
              EventStaffCandidate(userId: _staff3, fullName: 'Paolo Dizon'),
            ],
            onAssignStaff: (_) async {
              assigned = true;
              return (assignmentId: _assign3);
            },
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('manage-tab-staff')));
        await tester.pumpAndSettle();

        // Assign candidate so _staffNames caches Paolo Dizon, then reopen tab.
        await tester.tap(find.byKey(const Key('manage-assign-staff-button')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Assign'));
        await tester.pumpAndSettle();
        expect(assigned, isTrue);
        expect(
          find.text('Assigned Paolo Dizon to this event.'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'caches candidate name for subsequent assignment row and revocation dialog',
      (tester) async {
        var assigned = false;
        await tester.pumpWidget(
          MaterialApp(
            theme: dashTheme(Brightness.light),
            home: DashEventManagementScreen(
              eventId: _eventA,
              organizationId: _orgA,
              organizationName: 'SYCOMP',
              population: const [
                OrgPopulationPair(programCode: 'BSIT', yearLevel: 2),
              ],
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
              loadAssignments: () async => [
                if (assigned)
                  EventStaffAssignment(
                    assignmentId: _assign3,
                    staffUserId: _staff3,
                    assignedAt: DateTime.utc(2026, 12, 31, 0),
                  ),
              ],
              loadCandidates: () async => const [
                EventStaffCandidate(userId: _staff3, fullName: 'Paolo Dizon'),
              ],
              onAssignStaff: (_) async {
                assigned = true;
                return (assignmentId: _assign3);
              },
              onRevokeAssignment: (_) async {},
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('manage-tab-staff')));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('manage-assign-staff-button')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Assign'));
        await tester.pumpAndSettle();

        expect(find.text('Paolo Dizon'), findsOneWidget);
        expect(find.text('Staff · 10000000'), findsNothing);

        await tester.tap(find.byKey(const Key('revoke-assignment-$_assign3')));
        await tester.pumpAndSettle();
        expect(
          find.textContaining('Revoking Paolo Dizon removes their active'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'disambiguates two distinct Staff members sharing identical full names',
      (tester) async {
        await tester.pumpWidget(
          _wrapEventScreen(
            staffNames: const {_staff1: 'Juan Cruz', _staff2: 'Juan Cruz'},
            assignments: [
              EventStaffAssignment(
                assignmentId: _assign1,
                staffUserId: _staff1,
                assignedAt: DateTime.utc(2026, 12, 31, 0),
              ),
              EventStaffAssignment(
                assignmentId: _assign2,
                staffUserId: _staff2,
                assignedAt: DateTime.utc(2026, 12, 31, 0, 5),
              ),
            ],
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('manage-tab-staff')));
        await tester.pumpAndSettle();

        expect(find.text('Juan Cruz (10000000…00000002)'), findsOneWidget);
        expect(find.text('Juan Cruz (10000000…00000003)'), findsOneWidget);

        await tester.tap(find.byKey(const Key('revoke-assignment-$_assign1')));
        await tester.pumpAndSettle();
        expect(
          find.textContaining(
            'Revoking Juan Cruz (10000000…00000002) removes their active',
          ),
          findsOneWidget,
        );
      },
    );
  });

  group('P5-R1-01 DashOrganizationWorkspace People tab distinctness', () {
    testWidgets(
      'distinguishes same-name active Staff members in rows and revocation dialog',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: dashTheme(Brightness.light),
            home: Scaffold(
              body: DashOrganizationWorkspace(
                organization: const DashOrgEntry(
                  organizationId: _orgA,
                  name: 'SYCOMP',
                  role: 'leader',
                ),
                v2Events: const [],
                v2Preparations: const [],
                legacyEvents: const [],
                eventSummaries: const [],
                eventSummariesLoading: false,
                eventSummariesError: null,
                people: const [
                  OrganizationPerson(role: 'staff', fullName: 'Juan Cruz'),
                  OrganizationPerson(role: 'staff', fullName: 'Juan Cruz'),
                ],
                peopleLoading: false,
                peopleError: null,
                offline: false,
                scanBusy: false,
                scanStoreReady: true,
                onRefresh: () async {},
                onOpenV2Event: (_) {},
                onOpenV2Preparation: (_, {autoResume = false}) {},
                onOpenLegacyEvent: (_) {},
                onOpenUnassignedSummary: (_) {},
                managedStaff: const [
                  ManagedStaffMember(
                    userId: _staff1,
                    fullName: 'Juan Cruz',
                    role: 'staff',
                    active: true,
                    revision: 1,
                  ),
                  ManagedStaffMember(
                    userId: _staff2,
                    fullName: 'Juan Cruz',
                    role: 'staff',
                    active: true,
                    revision: 2,
                  ),
                ],
                onRevokeStaff: (_) async {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('People'));
        await tester.pumpAndSettle();

        expect(find.text('Juan Cruz (10000000…00000002)'), findsOneWidget);
        expect(find.text('Juan Cruz (10000000…00000003)'), findsOneWidget);

        await tester.tap(find.byKey(const Key('revoke-staff-button-$_staff2')));
        await tester.pumpAndSettle();

        expect(
          find.textContaining(
            'Revoking Juan Cruz (10000000…00000003) removes their active',
          ),
          findsOneWidget,
        );
      },
    );
  });
}
