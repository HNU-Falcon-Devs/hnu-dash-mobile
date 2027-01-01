import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hnu_dash_mobile/account_identity.dart';
import 'package:hnu_dash_mobile/dash_theme.dart';
import 'package:hnu_dash_mobile/head_management.dart';
import 'package:hnu_dash_mobile/organization_reads.dart';
import 'package:hnu_dash_mobile/scan_ingestion.dart';
import 'package:hnu_dash_mobile/secure_attendance_store.dart';
import 'package:hnu_dash_mobile/staff_workspace.dart';
import 'package:hnu_dash_mobile/ui/dash_drawer.dart';
import 'package:hnu_dash_mobile/ui/event_management_sheet.dart';
import 'package:hnu_dash_mobile/ui/onboarding_view.dart';
import 'package:hnu_dash_mobile/ui/organization_workspace.dart';
import 'package:hnu_dash_mobile/ui/recovery_password_view.dart';

import 'widget_test.dart' show FakeGateway;

const _owner = '10000000-0000-4000-8000-000000000010';
const _staffA = '10000000-0000-4000-8000-000000000021';
const _staffB = '10000000-0000-4000-8000-000000000022';
const _orgA = '20000000-0000-4000-8000-000000000010';
const _eventA = '30000000-0000-4000-8000-000000000010';
const _cpA = '40000000-0000-4000-8000-000000000010';
const _assignA = '50000000-0000-4000-8000-000000000010';
const _prepA = '60000000-0000-4000-8000-000000000010';

class _LoopbackHttpOverrides extends HttpOverrides {}

class _FakeScanGateway implements StaffScanGateway {
  bool open = false;
  int closeCalls = 0;
  int unresolved = 2;
  @override
  Future<void> close() async {
    open = false;
    closeCalls++;
  }

  @override
  Future<void> openForAccount(String staffUserId) async {
    open = true;
  }

  @override
  Future<bool> hasUnresolvedRecords() async => unresolved > 0;
  @override
  Future<List<ScanRecord>> readRecent() async => List.generate(
    unresolved,
    (i) => ScanRecord(
      scanId: '70000000-0000-4000-8000-00000000000${i + 1}',
      eventId: _eventA,
      checkpointId: _cpA,
      studentId: 'SYNTH-000$i',
      staffUserId: _owner,
      status: ScanStatus.pending,
    ),
  );
  @override
  Future<ScanAttemptResult> capture({
    required String eventId,
    required String checkpointId,
    required String studentId,
  }) => throw UnimplementedError();
  @override
  Future<ScanAttemptResult> retry(String scanId) => throw UnimplementedError();
}

Map<String, Object?> _dashAccountJson({
  String userId = _owner,
  bool mustChangePassword = false,
  bool hnuLinked = true,
  String? verifiedHnuEmail = 'head.user@hnu.edu.ph',
  String onboardingStep = 'complete',
  bool onboardingComplete = true,
  List<Map<String, Object?>> organizationRoles = const [
    {'organization_id': _orgA, 'role': 'leader'},
  ],
}) => {
  'user_id': userId,
  'account_kind': 'student',
  'login_identifier': '2024-001001',
  'display_name': 'Head User',
  'must_change_password': mustChangePassword,
  'hnu_google_required': true,
  'hnu_linked': hnuLinked,
  'verified_hnu_email': verifiedHnuEmail,
  'onboarding_step': onboardingStep,
  'onboarding_complete': onboardingComplete,
  'can_unlink_hnu': true,
  'student': {
    'student_id': '2024-001001',
    'full_name': 'Head User',
    'program_code': 'BSCS',
    'year_level': 3,
  },
  'organization_roles': organizationRoles,
  'platform_admin': false,
};

Map<String, Object?> _managedEventItemJson({
  String eventId = _eventA,
  String state = 'DRAFT',
  String title = 'General Assembly',
}) => {
  'event_id': eventId,
  'organization_id': _orgA,
  'policy_version': 2,
  'obligation_version': 2,
  'title': title,
  'starts_at': '2026-12-31T01:00:00Z',
  'ends_at': '2026-12-31T05:00:00Z',
  'state': state,
  'roster_frozen_at': state == 'DRAFT' ? null : '2026-12-31T00:30:00Z',
  'opened_at': null,
  'closed_at': null,
  'sync_deadline': null,
  'audience': {
    'regular': {
      'mode': 'selected',
      'pairs': [
        {'program_code': 'BSIT', 'year_level': 2},
      ],
    },
    'officer': {'mode': 'all_eligible', 'pairs': []},
  },
};

Map<String, Object?> _managedEventDetailJson({
  String state = 'DRAFT',
  bool canEdit = true,
  bool canFreeze = true,
  bool canAssign = true,
  bool canOpen = false,
  int preparedAssignmentCount = 0,
  List<Map<String, Object?>> checkpoints = const [],
}) => {
  ..._managedEventItemJson(state: state),
  'actor_id': _owner,
  'role': 'head',
  'checkpoints': checkpoints,
  'roster_count': state == 'DRAFT' && !canOpen ? null : 42,
  'active_assignment_count': 1,
  'prepared_assignment_count': preparedAssignmentCount,
  'capabilities': {
    'can_edit': canEdit,
    'can_freeze': canFreeze,
    'can_assign': canAssign,
    'can_open': canOpen,
  },
};

class _R1Gateway extends FakeGateway
    implements DashAccountGateway, HeadStaffManagementGateway {
  _R1Gateway([super.account]);

  final recoveryController = StreamController<String>.broadcast();
  DashAccountState? accountState;
  String? completedRecoveryPassword;
  int completedRecoveryCalls = 0;
  bool promotionNeeded = false;
  bool promotionShouldFail = false;
  int promoteCalls = 0;
  ({String status, bool onboardingComplete, String? hnuEmail}) syncResult = (
    status: 'linked',
    onboardingComplete: true,
    hnuEmail: 'head.user@hnu.edu.ph',
  );
  ({String status, bool replayed}) updateResult = (
    status: 'updated',
    replayed: false,
  );
  String? lastRevokedUserId;
  int? lastRevokedRevision;

  @override
  Stream<String> get passwordRecoveryAccounts => recoveryController.stream;

  @override
  Future<DashAccountState?> dashAccountState(
    String owner,
    bool Function() current,
  ) async => accountState;

  @override
  Future<void> signInWithStudentId(String studentId, String password) async {}

  @override
  Future<void> requestPasswordRecovery(String hnuEmail) async {}

  @override
  Future<void> completePasswordRecovery(
    String owner,
    String newPassword,
    bool Function() current,
  ) async {
    if (newPassword.length < 12) {
      throw const FormatException('Password too short.');
    }
    completedRecoveryCalls++;
    completedRecoveryPassword = newPassword;
  }

  @override
  Future<({bool requiresHnuGoogleLink})> rotateInitialPassword(
    String owner,
    String newPassword,
    bool Function() current,
  ) async => (requiresHnuGoogleLink: true);

  @override
  Future<void> startHnuGoogleLink() async {}

  @override
  Future<({String status, bool onboardingComplete, String? hnuEmail})>
  syncHnuIdentityLink(String owner, bool Function() current) async =>
      syncResult;

  @override
  bool needsEmailPromotion(DashAccountState account) => promotionNeeded;

  @override
  Future<String> promoteVerifiedHnuEmail(
    String owner,
    bool Function() current,
  ) async {
    promoteCalls++;
    if (promotionShouldFail) {
      throw const HnuEmailPromotionException(
        statusCode: 503,
        code: 'admin_unconfigured',
        message: 'Email promotion unavailable.',
      );
    }
    promotionNeeded = false;
    return accountState?.verifiedHnuEmail ?? 'head.user@hnu.edu.ph';
  }

  @override
  Future<void> fenceRecoverySessions(
    String owner,
    bool Function() current,
  ) async {}

  @override
  Future<StaffAppointmentCandidatePage> listStaffAppointmentCandidates(
    String owner,
    String organizationId, {
    String? search,
    int limit = 50,
    int offset = 0,
    required bool Function() current,
  }) async => StaffAppointmentCandidatePage(
    organizationId: organizationId,
    total: 0,
    items: const [],
  );

  @override
  Future<({String status, bool replayed})> appointHeadStaff(
    String owner,
    String organizationId,
    String verifiedEmail,
    bool Function() current,
  ) async => (status: 'updated', replayed: false);

  @override
  Future<({String status, bool replayed})> updateHeadStaff(
    String owner,
    String organizationId,
    String userId,
    bool active,
    int expectedRevision,
    bool Function() current,
  ) async {
    lastRevokedUserId = userId;
    lastRevokedRevision = expectedRevision;
    return updateResult;
  }

  void dispose() => recoveryController.close();
}

void main() {
  group('P5-01 Recovery password gating & session fencing', () {
    testWidgets(
      'recovery event gates workspace, validates >=12 chars, preserves local scans, and clears on success',
      (tester) async {
        final gateway = _R1Gateway(_owner);
        gateway.accountState = DashAccountState.parse(
          _dashAccountJson(),
          _owner,
        );
        final scan = _FakeScanGateway();
        addTearDown(gateway.dispose);

        await tester.pumpWidget(
          MaterialApp(
            theme: dashTheme(Brightness.light),
            home: StaffWorkspace(gateway: gateway, scanGateway: scan),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(DashRecoveryPasswordView), findsNothing);

        // Emit Supabase passwordRecovery event for signed-in owner.
        final closeCallsBeforeRecovery = scan.closeCalls;
        gateway.recoveryController.add(_owner);
        await tester.pumpAndSettle();

        expect(find.byType(DashRecoveryPasswordView), findsOneWidget);
        expect(
          find.textContaining('2 saved scans stay', skipOffstage: false),
          findsOneWidget,
        );
        expect(
          find.textContaining('Other sessions will be signed out'),
          findsOneWidget,
        );

        // Short password rejected client-side.
        await tester.enterText(
          find.byKey(const Key('recovery-new-password-field')),
          'short123',
        );
        await tester.enterText(
          find.byKey(const Key('recovery-confirm-password-field')),
          'short123',
        );
        final updateBtnFinder = find.byKey(
          const Key('recovery-update-password-button'),
        );
        await tester.ensureVisible(updateBtnFinder);
        await tester.pumpAndSettle();
        await tester.tap(updateBtnFinder);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('recovery-validation-error')),
          findsOneWidget,
        );
        expect(gateway.completedRecoveryCalls, 0);

        // Valid >=12-char password completes recovery, fences sessions, and clears gate.
        await tester.enterText(
          find.byKey(const Key('recovery-new-password-field')),
          'NewStrongPass!2026',
        );
        await tester.enterText(
          find.byKey(const Key('recovery-confirm-password-field')),
          'NewStrongPass!2026',
        );
        await tester.ensureVisible(updateBtnFinder);
        await tester.pumpAndSettle();
        await tester.tap(updateBtnFinder);
        await tester.pumpAndSettle();

        expect(gateway.completedRecoveryCalls, 1);
        expect(gateway.completedRecoveryPassword, 'NewStrongPass!2026');
        expect(find.byType(DashRecoveryPasswordView), findsNothing);
        expect(
          find.text('Password updated. Other active sessions were signed out.'),
          findsOneWidget,
        );
        expect(scan.open, isTrue);
        expect(scan.closeCalls, closeCallsBeforeRecovery);
        expect(scan.unresolved, 2);
      },
    );
  });

  group('P5-02 Institutional email promotion', () {
    test('resolveDashAuthApiUri enforces HTTPS except loopback', () {
      expect(
        resolveDashAuthApiUri(
          'https://dash.hnu.edu.ph/',
          path: '/api/auth/promote-hnu-email',
        ).toString(),
        'https://dash.hnu.edu.ph/api/auth/promote-hnu-email',
      );
      expect(
        resolveDashAuthApiUri(
          'http://127.0.0.1:3000',
          path: '/api/auth/promote-hnu-email',
        ).toString(),
        'http://127.0.0.1:3000/api/auth/promote-hnu-email',
      );
      expect(
        () => resolveDashAuthApiUri(
          'http://example.com',
          path: '/api/auth/promote-hnu-email',
        ),
        throwsStateError,
      );
    });

    test(
      'postPromoteHnuEmail validates 200 success and 502/503 failures',
      () async {
        final previousOverrides = HttpOverrides.current;
        HttpOverrides.global = _LoopbackHttpOverrides();
        addTearDown(() => HttpOverrides.global = previousOverrides);

        var mode = 'ok';
        String? capturedAuth;
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        server.listen((req) async {
          capturedAuth = req.headers.value(HttpHeaders.authorizationHeader);
          if (mode == 'ok') {
            req.response.statusCode = 200;
            req.response.headers.contentType = ContentType.json;
            req.response.write(
              jsonEncode({
                'ok': true,
                'promoted': true,
                'email': 'elena.rivera@hnu.edu.ph',
                'onboarding_complete': true,
              }),
            );
          } else {
            req.response.statusCode = 502;
            req.response.headers.contentType = ContentType.json;
            req.response.write(
              jsonEncode({
                'ok': false,
                'code': 'promotion_failed',
                'error': 'Auth admin API unavailable.',
              }),
            );
          }
          await req.response.close();
        });

        final baseUrl = 'http://127.0.0.1:${server.port}';
        final ok = await postPromoteHnuEmail(
          apiBaseUrl: baseUrl,
          accessToken: 'tok-123',
        );
        expect(capturedAuth, 'Bearer tok-123');
        expect(ok.promoted, isTrue);
        expect(ok.email, 'elena.rivera@hnu.edu.ph');
        expect(ok.onboardingComplete, isTrue);

        mode = 'fail';
        await expectLater(
          () =>
              postPromoteHnuEmail(apiBaseUrl: baseUrl, accessToken: 'tok-123'),
          throwsA(
            isA<HnuEmailPromotionException>()
                .having((e) => e.statusCode, 'statusCode', 502)
                .having((e) => e.code, 'code', 'promotion_failed'),
          ),
        );
      },
    );

    testWidgets(
      'emailPromotionPending holds user on DashOnboardingView and Retry email sync succeeds',
      (tester) async {
        final gateway = _R1Gateway(_owner);
        gateway.accountState = DashAccountState.parse(
          _dashAccountJson(),
          _owner,
        );
        gateway.promotionNeeded = true;
        gateway.promotionShouldFail = true;
        addTearDown(gateway.dispose);

        await tester.pumpWidget(
          MaterialApp(
            theme: dashTheme(Brightness.light),
            home: StaffWorkspace(gateway: gateway),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(DashOnboardingView), findsOneWidget);
        expect(
          find.byKey(const Key('onboarding-email-promotion-card')),
          findsOneWidget,
        );
        expect(
          find.text('Finish syncing your @hnu.edu.ph email'),
          findsOneWidget,
        );
        expect(gateway.promoteCalls, greaterThanOrEqualTo(1));

        // Now allow promotion to succeed and retry.
        gateway.promotionShouldFail = false;
        gateway.syncResult = (
          status: 'linked',
          onboardingComplete: true,
          hnuEmail: 'head.user@hnu.edu.ph',
        );
        await tester.tap(
          find.byKey(const Key('onboarding-retry-email-sync-button')),
        );
        await tester.pumpAndSettle();

        expect(gateway.promotionNeeded, isFalse);
        expect(find.byType(DashOnboardingView), findsNothing);
      },
    );
  });

  group('P5-03 Head management parsers & UI parity', () {
    test('strict parsers match Backend R4 shapes and reject invalid rows', () {
      final page = ManagedEventPage.parse({
        'policy_version': 2,
        'obligation_version': 2,
        'organization_id': _orgA,
        'creation_enabled': true,
        'total': 1,
        'items': [_managedEventItemJson()],
      }, expectedOrganizationId: _orgA);
      expect(page.creationEnabled, isTrue);
      expect(page.items.single.eventId, _eventA);

      final detail = ManagedEventDetail.parse(
        _managedEventDetailJson(
          checkpoints: [
            {
              'checkpoint_id': _cpA,
              'label': 'Morning In',
              'direction': 'IN',
              'sort_order': 0,
              'opens_at': '2026-12-31T01:00:00Z',
              'closes_at': '2026-12-31T02:00:00Z',
              'regular_required': true,
              'regular_rate_centavos': 1500,
              'officer_required': false,
              'officer_rate_centavos': 0,
            },
          ],
        ),
      );
      expect(detail.checkpoints.single.regularRateCentavos, 1500);
      expect(detail.capabilities.canEdit, isTrue);

      final preview = ObligationPreview.parse({
        'policy_version': 2,
        'obligation_version': 2,
        'event_id': _eventA,
        'preview_token': 'abc123',
        'total': 20,
        'items': const [],
        'checkpoints': const [],
        'regular_count': 15,
        'officer_count': 5,
        'unresolved_officer_count': 0,
        'can_freeze': true,
      }, expectedEventId: _eventA);
      expect(preview.regularCount, 15);
      expect(preview.officerCount, 5);

      final assignment = EventStaffAssignment.parse({
        'assignment_id': _assignA,
        'staff_user_id': _staffA,
        'assigned_at': '2026-12-31T00:00:00Z',
        'revoked_at': null,
        'preparation_id': _prepA,
        'issued_at': '2026-12-31T00:10:00Z',
        'uploaded_count': 3,
      });
      expect(assignment.isActive, isTrue);
      expect(assignment.isPrepared, isTrue);
      expect(assignment.uploadedCount, 3);

      expect(
        () => ManagedStaffMember.parse({
          'organization_id': _orgA,
          'user_id': _staffA,
          'role': 'staff',
          'active': true,
          'revision': 0,
        }),
        throwsFormatException,
      );
    });

    testWidgets(
      'People tab shows read-only population and revokes Staff with confirmation; non-Head sees NO management controls',
      (tester) async {
        ManagedStaffMember? revoked;
        await tester.pumpWidget(
          MaterialApp(
            theme: dashTheme(Brightness.light),
            home: Scaffold(
              body: DashOrganizationWorkspace(
                organization: const DashOrgEntry(
                  organizationId: _orgA,
                  name: 'CCIS Council',
                  role: 'leader',
                ),
                v2Events: const [],
                v2Preparations: const [],
                legacyEvents: const [],
                eventSummaries: const [],
                eventSummariesLoading: false,
                eventSummariesError: null,
                people: const [
                  OrganizationPerson(role: 'leader', fullName: 'Head User'),
                  OrganizationPerson(role: 'staff', fullName: 'Staff One'),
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
                onOpenAppointStaff: () {},
                organizationPopulation: const [
                  OrgPopulationPair(programCode: 'BSIT', yearLevel: 2),
                ],
                managedStaff: const [
                  ManagedStaffMember(
                    userId: _staffA,
                    fullName: 'Staff One',
                    role: 'staff',
                    active: true,
                    revision: 4,
                  ),
                ],
                onRevokeStaff: (m) async => revoked = m,
                creationEnabled: true,
                onCreateEvent: () {},
                onManageEvent: (_) {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('create-event-button')), findsOneWidget);

        await tester.tap(find.byKey(const Key('org-tab-people')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('org-population-chips')), findsOneWidget);
        expect(find.text('BSIT Year 2'), findsOneWidget);
        expect(
          find.byKey(const Key('revoke-staff-button-$_staffA')),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const Key('revoke-staff-button-$_staffA')));
        await tester.pumpAndSettle();
        expect(
          find.textContaining('removes their active event scanning'),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('revoke-staff-confirm-button')));
        await tester.pumpAndSettle();
        expect(revoked?.userId, _staffA);
        expect(revoked?.revision, 4);

        // Negative test: ordinary Staff sees NO management controls.
        await tester.pumpWidget(
          MaterialApp(
            theme: dashTheme(Brightness.light),
            home: Scaffold(
              body: DashOrganizationWorkspace(
                organization: const DashOrgEntry(
                  organizationId: _orgA,
                  name: 'CCIS Council',
                  role: 'staff',
                ),
                v2Events: const [],
                v2Preparations: const [],
                legacyEvents: const [],
                eventSummaries: [
                  OrganizationEventSummary(
                    eventId: _eventA,
                    organizationId: _orgA,
                    policyVersion: 2,
                    title: 'General Assembly',
                    startsAt: DateTime.utc(2026, 12, 31, 1),
                    endsAt: DateTime.utc(2026, 12, 31, 5),
                    state: 'OPEN',
                    assigned: false,
                  ),
                ],
                eventSummariesLoading: false,
                eventSummariesError: null,
                people: const [
                  OrganizationPerson(role: 'staff', fullName: 'Staff One'),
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
                onOpenAppointStaff: () {},
                organizationPopulation: const [
                  OrgPopulationPair(programCode: 'BSIT', yearLevel: 2),
                ],
                managedStaff: const [
                  ManagedStaffMember(
                    userId: _staffA,
                    fullName: 'Staff One',
                    role: 'staff',
                    active: true,
                    revision: 4,
                  ),
                ],
                onRevokeStaff: (_) async {},
                creationEnabled: true,
                onCreateEvent: () {},
                onManageEvent: (_) {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('create-event-button')), findsNothing);
        expect(find.byKey(const Key('manage-event-$_eventA')), findsNothing);

        await tester.tap(find.byKey(const Key('org-tab-people')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('appoint-staff-button')), findsNothing);
        expect(find.byKey(const Key('org-population-chips')), findsNothing);
        expect(
          find.byKey(const Key('revoke-staff-button-$_staffA')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'DashCreateEventSheet retains requestId on retry & creates draft',
      (tester) async {
        final seenRequestIds = <String>[];
        var shouldFail = true;
        await tester.pumpWidget(
          MaterialApp(
            theme: dashTheme(Brightness.light),
            home: Scaffold(
              body: DashCreateEventSheet(
                organizationName: 'CCIS Council',
                population: const [
                  OrgPopulationPair(programCode: 'BSIT', yearLevel: 2),
                ],
                onCreate:
                    ({
                      required requestId,
                      required title,
                      required startsAt,
                      required endsAt,
                      required audience,
                    }) async {
                      seenRequestIds.add(requestId);
                      if (shouldFail) throw StateError('timeout');
                      return (eventId: _eventA, replayed: false);
                    },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('create-event-title-field')),
          'Orientation Day',
        );
        await tester.scrollUntilVisible(
          find.byKey(const Key('create-event-submit-button')),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(find.byKey(const Key('create-event-submit-button')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('create-event-error')), findsOneWidget);

        shouldFail = false;
        await tester.scrollUntilVisible(
          find.byKey(const Key('create-event-submit-button')),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(find.byKey(const Key('create-event-submit-button')));
        await tester.pumpAndSettle();

        expect(seenRequestIds, hasLength(2));
        expect(seenRequestIds[0], equals(seenRequestIds[1]));
      },
    );

    testWidgets(
      'DashEventManagementScreen supports checkpoint add, preview/freeze, open(0-prepared ack), staff assign & revoke',
      (tester) async {
        var stage = 'draft';
        var cpAdded = false;
        var assignedCount = 0;
        var acknowledgedOpen = false;
        String? frozenToken;
        String? revokedAssignment;

        await tester.pumpWidget(
          MaterialApp(
            theme: dashTheme(Brightness.light),
            home: DashEventManagementScreen(
              eventId: _eventA,
              organizationId: _orgA,
              organizationName: 'CCIS Council',
              population: const [
                OrgPopulationPair(programCode: 'BSIT', yearLevel: 2),
              ],
              loadEvent: () async => ManagedEventDetail.parse(
                _managedEventDetailJson(
                  state: stage == 'open' ? 'OPEN' : 'DRAFT',
                  canEdit: stage == 'draft',
                  canFreeze: stage == 'draft' && cpAdded,
                  canAssign: true,
                  canOpen: stage == 'frozen',
                  preparedAssignmentCount: 0,
                  checkpoints: cpAdded
                      ? [
                          {
                            'checkpoint_id': _cpA,
                            'label': 'Morning In',
                            'direction': 'IN',
                            'sort_order': 0,
                            'opens_at': '2026-12-31T01:00:00Z',
                            'closes_at': '2026-12-31T02:00:00Z',
                            'regular_required': true,
                            'regular_rate_centavos': 1000,
                            'officer_required': true,
                            'officer_rate_centavos': 500,
                          },
                        ]
                      : const [],
                ),
              ),
              onUpdateDetails: ({
                required title,
                required startsAt,
                required endsAt,
                required audience,
              }) async {},
              onSaveCheckpoint:
                  ({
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
                  }) async {
                    cpAdded = true;
                    return ManagedCheckpoint(
                      checkpointId: _cpA,
                      label: label,
                      direction: direction,
                      sortOrder: sortOrder,
                      opensAt: opensAt,
                      closesAt: closesAt,
                      regularRequired: regularRequired,
                      regularRateCentavos: regularRateCentavos,
                      officerRequired: officerRequired,
                      officerRateCentavos: officerRateCentavos,
                    );
                  },
              onDeleteCheckpoint: (_) async {},
              onPreviewObligations: () async => const ObligationPreview(
                eventId: _eventA,
                previewToken: 'tok-freeze-1',
                total: 25,
                regularCount: 20,
                officerCount: 5,
                unresolvedOfficerCount: 0,
                canFreeze: true,
              ),
              onFreezeObligations: (token) async {
                frozenToken = token;
                stage = 'frozen';
                return (
                  rosterCount: 25,
                  frozenAt: DateTime.utc(2026, 12, 31, 0, 30),
                );
              },
              onOpenEvent: (ack) async {
                acknowledgedOpen = ack;
                stage = 'open';
                return (
                  eventState: 'OPEN',
                  openedAt: DateTime.utc(2026, 12, 31, 1),
                );
              },
              loadAssignments: () async => [
                if (assignedCount > 0)
                  EventStaffAssignment(
                    assignmentId: _assignA,
                    staffUserId: _staffB,
                    assignedAt: DateTime.utc(2026, 12, 31, 0),
                    revokedAt: revokedAssignment == null
                        ? null
                        : DateTime.utc(2026, 12, 31, 0, 5),
                  ),
              ],
              loadCandidates: () async => const [
                EventStaffCandidate(userId: _staffB, fullName: 'Staff Two'),
              ],
              onAssignStaff: (_) async {
                assignedCount++;
                return (assignmentId: _assignA);
              },
              onRevokeAssignment: (id) async {
                revokedAssignment = id;
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Add checkpoint on Checkpoints tab.
        await tester.tap(find.byKey(const Key('manage-tab-checkpoints')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('manage-add-checkpoint-button')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('checkpoint-label-field')),
          'Morning In',
        );
        await tester.tap(find.byKey(const Key('checkpoint-save-button')));
        await tester.pumpAndSettle();
        expect(cpAdded, isTrue);

        // Preview & freeze on Overview tab.
        await tester.tap(find.byKey(const Key('manage-tab-overview')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('manage-preview-freeze-button')));
        await tester.pumpAndSettle();
        expect(find.text('20'), findsOneWidget);
        expect(find.text('5'), findsOneWidget);
        await tester.tap(find.byKey(const Key('freeze-confirm-button')));
        await tester.pumpAndSettle();
        expect(frozenToken, 'tok-freeze-1');

        // Open event with 0 prepared Staff requires explicit ack checkbox.
        await tester.tap(find.byKey(const Key('manage-open-event-button')));
        await tester.pumpAndSettle();
        final openConfirm = tester.widget<FilledButton>(
          find.byKey(const Key('open-event-confirm-button')),
        );
        expect(openConfirm.onPressed, isNull);
        await tester.tap(find.byKey(const Key('open-event-ack-checkbox')));
        await tester.pump();
        await tester.tap(find.byKey(const Key('open-event-confirm-button')));
        await tester.pumpAndSettle();
        expect(acknowledgedOpen, isTrue);

        // Assign & revoke Staff on Staff tab.
        await tester.tap(find.byKey(const Key('manage-tab-staff')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('manage-assign-staff-button')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Assign'));
        await tester.pumpAndSettle();
        expect(assignedCount, 1);

        await tester.tap(find.byKey(const Key('revoke-assignment-$_assignA')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('revoke-event-staff-confirm-button')),
        );
        await tester.pumpAndSettle();
        expect(revokedAssignment, _assignA);
      },
    );
  });
}
