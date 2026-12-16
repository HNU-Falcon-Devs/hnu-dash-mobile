import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hnu_dash_mobile/account_identity.dart';
import 'package:hnu_dash_mobile/dash_theme.dart';
import 'package:hnu_dash_mobile/development_scan_policy.dart';
import 'package:hnu_dash_mobile/organization_reads.dart';
import 'package:hnu_dash_mobile/scan_ingestion.dart';
import 'package:hnu_dash_mobile/staff_workspace.dart';
import 'package:hnu_dash_mobile/student_qr_scanner.dart';
import 'package:hnu_dash_mobile/ui/dash_components.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'widget_test.dart' show FakeGateway, FakeScanGateway, buildApp;

const _owner = '10000000-0000-4000-8000-000000000011';
const _orgScs = '20000000-0000-4000-8000-000000000011';
const _orgJrc = '20000000-0000-4000-8000-000000000022';
const _evtAssigned = '30000000-0000-4000-8000-000000000011';
const _evtUnassigned = '30000000-0000-4000-8000-000000000022';

class _Ux2FakeGateway extends FakeGateway
    implements AccountIdentityGateway, OrganizationReadsGateway {
  _Ux2FakeGateway([super.account]);

  Object? signInError;
  AccountIdentity? identityResult;
  final Map<String, List<OrganizationEventSummary>> summariesByOrg = {};
  final Map<String, Object> summaryErrorByOrg = {};
  final Map<String, List<OrganizationPerson>> peopleByOrg = {};
  final Map<String, Object> peopleErrorByOrg = {};

  @override
  Future<void> signIn() async {
    if (signInError != null) throw signInError!;
  }

  @override
  Future<AccountIdentity> accountIdentity(
    String owner,
    bool Function() current,
  ) async {
    return identityResult!;
  }

  @override
  Future<List<OrganizationEventSummary>> organizationEventSummaries(
    String owner,
    String organizationId,
    bool Function() current,
  ) async {
    final err = summaryErrorByOrg[organizationId];
    if (err != null) throw err;
    return summariesByOrg[organizationId] ?? const [];
  }

  @override
  Future<List<OrganizationPerson>> organizationPeople(
    String owner,
    String organizationId,
    bool Function() current,
  ) async {
    final err = peopleErrorByOrg[organizationId];
    if (err != null) throw err;
    return peopleByOrg[organizationId] ?? const [];
  }
}

void main() {
  group('Backend PR #57 organization read contracts (D01, D02, D03)', () {
    test('event summaries paginate, pin bearer, validate strict schema and reject foreign orgs', () async {
      final calls = <Map<String, dynamic>>[];
      final items = await readOrganizationEventSummaries(
        owner: _owner,
        organizationId: _orgScs,
        session: () async => const StaffScanSession(
          staffUserId: _owner,
          accessToken: 'pinned-token',
        ),
        current: () => true,
        pageSize: 1,
        rpc: (name, params, bearer) async {
          expect(name, 'list_organization_event_summaries_v1');
          expect(bearer, 'pinned-token');
          calls.add(params);
          if (params['p_offset'] == 0) {
            return [
              {
                'event_id': _evtAssigned,
                'organization_id': _orgScs,
                'policy_version': 2,
                'title': 'SCS General Assembly',
                'starts_at': '2026-12-16T00:00:00Z',
                'ends_at': '2026-12-16T09:00:00Z',
                'state': 'OPEN',
                'assigned': true,
              },
            ];
          }
          return [];
        },
      );
      expect(calls.length, 2);
      expect(items, hasLength(1));
      expect(items.single.eventId, _evtAssigned);
      expect(items.single.assigned, isTrue);

      // Foreign organization_id in response is rejected.
      expect(
        () => OrganizationEventSummary.parse({
          'event_id': _evtAssigned,
          'organization_id': _orgJrc,
          'policy_version': 2,
          'title': 'Spoofed Org Event',
          'starts_at': '2026-12-16T00:00:00Z',
          'ends_at': '2026-12-16T09:00:00Z',
          'state': 'OPEN',
          'assigned': false,
        }, expectedOrganizationId: _orgScs),
        throwsFormatException,
      );
    });

    test('people directory enforces leader/staff roles, handles null names safely, and fences late responses', () async {
      final people = await readOrganizationPeople(
        owner: _owner,
        organizationId: _orgScs,
        session: () async => const StaffScanSession(
          staffUserId: _owner,
          accessToken: 'pinned-token',
        ),
        current: () => true,
        rpc: (name, params, bearer) async {
          expect(name, 'list_organization_people_v1');
          expect(bearer, 'pinned-token');
          return [
            {'role': 'leader', 'full_name': 'Camille D. Villanueva'},
            {'role': 'staff', 'full_name': null},
            {'role': 'staff', 'full_name': '   '},
          ];
        },
      );
      expect(people, hasLength(3));
      expect(people[0].isHead, isTrue);
      expect(people[0].roleDisplayLabel, 'Head');
      expect(people[0].displayName, 'Camille D. Villanueva');
      expect(people[1].isHead, isFalse);
      expect(people[1].roleDisplayLabel, 'Staff');
      expect(people[1].displayName, 'Name unavailable');
      expect(people[2].displayName, 'Name unavailable');

      // Reject unsupported role or extra PII keys.
      expect(
        () => OrganizationPerson.parse({
          'role': 'admin',
          'full_name': 'Invalid Role',
        }),
        throwsFormatException,
      );
      expect(
        () => OrganizationPerson.parse({
          'role': 'staff',
          'full_name': 'Althea Navarro',
          'email': 'leak@hnu.edu.ph',
        }),
        throwsFormatException,
      );

      // Unreleased RPC classifies distinctly as contractNotReleased.
      await expectLater(
        readOrganizationPeople(
          owner: _owner,
          organizationId: _orgScs,
          session: () async => const StaffScanSession(
            staffUserId: _owner,
            accessToken: 'pinned-token',
          ),
          current: () => true,
          rpc: (_, _, _) async => throw const PostgrestException(
            message: 'missing',
            code: 'PGRST202',
          ),
        ),
        throwsA(
          isA<OrganizationReadException>().having(
            (e) => e.kind,
            'kind',
            OrganizationReadFailureKind.contractNotReleased,
          ),
        ),
      );

      // Late response after account switch throws StateError.
      var active = true;
      final gate = Completer<void>();
      final future = readOrganizationPeople(
        owner: _owner,
        organizationId: _orgScs,
        session: () async => const StaffScanSession(
          staffUserId: _owner,
          accessToken: 'pinned-token',
        ),
        current: () => active,
        rpc: (_, _, _) async {
          await gate.future;
          return [
            {'role': 'leader', 'full_name': 'Stale Person'},
          ];
        },
      );
      active = false;
      gate.complete();
      await expectLater(future, throwsStateError);
    });
  });

  group('UX2 Sign-in, Organization Workspace & People Directory', () {
    testWidgets(
      'Sign-in maps non-HNU domain and cancelled auth errors meaningfully',
      (tester) async {
        final gateway = _Ux2FakeGateway()
          ..signInError = StateError('Account domain not authorized: gmail');
        addTearDown(gateway.close);

        await tester.pumpWidget(buildApp(gateway));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('google-sign-in-button')));
        await tester.pumpAndSettle();
        expect(find.text('Use your @hnu.edu.ph account'), findsOneWidget);
        expect(find.textContaining('@hnu.edu.ph'), findsWidgets);

        gateway.signInError = StateError('OAuth flow cancelled by user');
        await tester.tap(find.byKey(const Key('google-sign-in-button')));
        await tester.pumpAndSettle();
        expect(find.text('Sign-in did not complete'), findsOneWidget);
      },
    );

    testWidgets(
      'Home -> Organization Workspace distinguishes assigned vs unassigned events and shows read-only People directory',
      (tester) async {
        final identity = AccountIdentity.parse({
          'user_id': _owner,
          'verified_email': 'villanueva.camille@hnu.edu.ph',
          'student': {
            'student_id': 'SIM-2026-0001',
            'full_name': 'Camille D. Villanueva',
            'program_code': 'BSCS',
            'year_level': 3,
          },
          'organization_roles': [
            {'organization_id': _orgScs, 'role': 'leader'},
            {'organization_id': _orgJrc, 'role': 'staff'},
          ],
          'platform_admin': false,
        }, _owner);

        final gateway = _Ux2FakeGateway(_owner)
          ..identityResult = identity
          ..assigned = [
            StaffEvent(
              _evtAssigned,
              'SCS General Assembly',
              DateTime.utc(2026, 12, 16, 0),
              DateTime.utc(2026, 12, 16, 9),
              'OPEN',
              organizationId: _orgScs,
            ),
          ]
          ..summariesByOrg[_orgScs] = [
            OrganizationEventSummary(
              eventId: _evtAssigned,
              organizationId: _orgScs,
              policyVersion: 1,
              title: 'SCS General Assembly',
              startsAt: DateTime.utc(2026, 12, 16, 0),
              endsAt: DateTime.utc(2026, 12, 16, 9),
              state: 'OPEN',
              assigned: true,
            ),
            OrganizationEventSummary(
              eventId: _evtUnassigned,
              organizationId: _orgScs,
              policyVersion: 2,
              title: 'Freshman Peer Mentoring Briefing',
              startsAt: DateTime.utc(2026, 12, 18, 5, 30),
              endsAt: DateTime.utc(2026, 12, 18, 7, 30),
              state: 'OPEN',
              assigned: false,
            ),
          ]
          ..summariesByOrg[_orgJrc] = const []
          ..peopleByOrg[_orgScs] = const [
            OrganizationPerson(
              role: 'leader',
              fullName: 'Camille D. Villanueva',
            ),
            OrganizationPerson(role: 'staff', fullName: 'Althea P. Navarro'),
            OrganizationPerson(role: 'staff', fullName: null),
          ]
          ..peopleErrorByOrg[_orgJrc] = const OrganizationReadException(
            OrganizationReadFailureKind.contractNotReleased,
            'Pending Backend release.',
          );
        addTearDown(gateway.close);

        await tester.pumpWidget(
          buildApp(gateway, scanGateway: FakeScanGateway()),
        );
        await tester.pumpAndSettle();

        // Compact closed-alpha disclosure strip is restored on Home.
        expect(find.byType(DashAlphaStrip), findsOneWidget);
        expect(find.text('Upcoming assigned'), findsOneWidget);
        expect(find.byType(DashOrgBanner), findsNWidgets(2));

        // Open first Organization Workspace.
        await tester.tap(find.byType(DashOrgBanner).first);
        await tester.pumpAndSettle();

        // Two-tab bottom navigation: Events & People only.
        expect(find.byKey(const Key('org-tab-events')), findsOneWidget);
        expect(find.byKey(const Key('org-tab-people')), findsOneWidget);
        expect(find.text('Assigned to you'), findsOneWidget);
        expect(find.text('SCS General Assembly'), findsOneWidget);

        // Tap unassigned event -> read-only Event summary with zero attendance controls.
        final unassignedTitle = find.text('Freshman Peer Mentoring Briefing');
        await tester.scrollUntilVisible(
          unassignedTitle,
          120,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.ensureVisible(unassignedTitle);
        await tester.pumpAndSettle();
        expect(find.text('Not assigned · View only'), findsOneWidget);
        await tester.tap(unassignedTitle);
        await tester.pumpAndSettle();
        expect(find.text('Event summary'), findsOneWidget);
        expect(find.text('Attendance controls unavailable'), findsOneWidget);
        expect(find.text('Scan Student ID'), findsNothing);
        expect(find.text('Prepare offline'), findsNothing);

        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();

        // Switch to People tab (D02, D03): Head and Staff groups, no sensitive PII.
        await tester.tap(find.byKey(const Key('org-tab-people')));
        await tester.pumpAndSettle();
        expect(find.text('HEAD'), findsOneWidget);
        expect(find.text('STAFF'), findsOneWidget);
        expect(find.text('Camille D. Villanueva'), findsOneWidget);
        expect(find.text('Althea P. Navarro'), findsOneWidget);
        expect(find.text('Name unavailable'), findsOneWidget);
        expect(find.textContaining('@hnu.edu.ph'), findsNothing);
        expect(find.text('Read-only organization directory'), findsOneWidget);

        // Return to Home and open empty organization (JRC).
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(find.byType(DashOrgBanner).last, 120);
        await tester.tap(find.byType(DashOrgBanner).last);
        await tester.pumpAndSettle();
        expect(find.text('No events in this organization yet'), findsOneWidget);

        // Pending PR #57 People RPC shows truthful notice (never fake empty list).
        await tester.tap(find.byKey(const Key('org-tab-people')));
        await tester.pumpAndSettle();
        expect(
          find.text('People directory pending Backend release'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'Scanner confirmation displays prominent full name & year level AND unavailable-metadata fallback',
      (tester) async {
        late ValueChanged<String?> emitQr;
        var scanIndex = 0;
        final qr1 = closedAlpha ? '2024-004821' : '00000123456';
        final qr2 = closedAlpha ? '2024-002408' : 'SYNTHETIC-9988';

        await tester.pumpWidget(
          MaterialApp(
            theme: dashTheme(Brightness.dark),
            home: StudentQrScannerPage(
              scannerBuilder: (_, onValue, _) {
                emitQr = onValue;
                return const ColoredBox(color: Colors.black);
              },
              session: ScannerSessionConfig(
                eventTitle: 'SCS General Assembly',
                organizationLabel: 'Society of Computing Scholars',
                checkpoints: const [
                  ScannerCheckpointOption(
                    id: 'cp-1',
                    label: 'Morning Entry',
                    direction: 'IN',
                    windowLabel: 'Dec 16, 2026 · 07:30 – 09:30 PHT',
                  ),
                ],
                initialCheckpointId: 'cp-1',
                initialSavedCount: 14,
                isLocalOnly: true,
                confirmTitle: 'Confirm local scan',
                confirmActionLabel: 'Save locally',
                confirmNotice:
                    'Saved encrypted on this device only. Official attendance '
                    'is determined by the Backend after sync and Head finalization.',
                onObserve: (id) async {
                  scanIndex++;
                  if (scanIndex == 1) {
                    return ScannerObservation(
                      studentId: id,
                      maskedStudentId: maskStudentId(id),
                      studentFullName: 'Mikaela S. Alonzo',
                      studentYearLevel: '3rd Year',
                      checkpointLabel: 'Morning Entry',
                      checkpointDirection: 'IN',
                    );
                  }
                  return ScannerObservation(
                    studentId: id,
                    maskedStudentId: maskStudentId(id),
                    checkpointLabel: 'Morning Entry',
                    checkpointDirection: 'IN',
                  );
                },
                onConfirm: () async => const ScannerCommitResult(
                  feedbackMessage: 'Saved locally',
                  savedCount: 15,
                ),
                onCancel: () {},
              ),
            ),
          ),
        );

        // 1. Resolved fictional student identity displayed prominently.
        emitQr(qr1);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('scanner-student-identity-resolved')),
          findsOneWidget,
        );
        expect(find.text('Mikaela S. Alonzo'), findsOneWidget);
        expect(find.text('3rd Year'), findsOneWidget);
        expect(find.text(maskStudentId(qr1)), findsOneWidget);
        expect(
          find.textContaining('Saved encrypted on this device'),
          findsOneWidget,
        );

        await tester.tap(find.text('Save locally'));
        await tester.pumpAndSettle();
        expect(find.text('Local · 15 queued'), findsOneWidget);

        // 2. Unavailable student metadata renders honest fallback without blocking save.
        emitQr(qr2);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('scanner-student-identity-unavailable')),
          findsOneWidget,
        );
        expect(find.text('Student details unavailable'), findsOneWidget);
        expect(
          find.textContaining('Verify the physical ID before saving'),
          findsOneWidget,
        );
        expect(find.text(maskStudentId(qr2)), findsOneWidget);
      },
    );
  });
}
