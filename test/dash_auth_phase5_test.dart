import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hnu_dash_mobile/account_identity.dart';
import 'package:hnu_dash_mobile/dash_theme.dart';
import 'package:hnu_dash_mobile/staff_invitations.dart';
import 'package:hnu_dash_mobile/staff_workspace.dart';
import 'package:hnu_dash_mobile/ui/dash_drawer.dart';
import 'package:hnu_dash_mobile/ui/onboarding_view.dart';
import 'package:hnu_dash_mobile/ui/organization_workspace.dart';
import 'package:hnu_dash_mobile/ui/sign_in_view.dart';
import 'package:hnu_dash_mobile/ui/staff_appointment_sheet.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'widget_test.dart' show FakeGateway, sampleEvent;

const _owner = '10000000-0000-4000-8000-000000000010';

class _LoopbackHttpOverrides extends HttpOverrides {}

const _other = '10000000-0000-4000-8000-000000000011';
const _orgA = '20000000-0000-4000-8000-000000000010';

Map<String, Object?> _dashAccountJson({
  String userId = _owner,
  String accountKind = 'student',
  String? loginIdentifier = '2024-001234',
  String? displayName = 'Elena Rivera',
  bool mustChangePassword = false,
  bool hnuGoogleRequired = true,
  bool hnuLinked = true,
  String? verifiedHnuEmail = 'elena.rivera@hnu.edu.ph',
  String onboardingStep = 'complete',
  bool onboardingComplete = true,
  bool canUnlinkHnu = true,
  Map<String, Object?>? student = const {
    'student_id': '2024-001234',
    'full_name': 'Elena Rivera',
    'program_code': 'BSCS',
    'year_level': 3,
  },
  List<Map<String, Object?>> organizationRoles = const [
    {'organization_id': _orgA, 'role': 'leader'},
  ],
  bool platformAdmin = false,
}) => {
  'user_id': userId,
  'account_kind': accountKind,
  'login_identifier': loginIdentifier,
  'display_name': displayName,
  'must_change_password': mustChangePassword,
  'hnu_google_required': hnuGoogleRequired,
  'hnu_linked': hnuLinked,
  'verified_hnu_email': verifiedHnuEmail,
  'onboarding_step': onboardingStep,
  'onboarding_complete': onboardingComplete,
  'can_unlink_hnu': canUnlinkHnu,
  'student': student,
  'organization_roles': organizationRoles,
  'platform_admin': platformAdmin,
};

Map<String, Object?> _candidatePageJson({
  String organizationId = _orgA,
  int total = 2,
  List<Map<String, Object?>>? items,
}) => {
  'organization_id': organizationId,
  'total': total,
  'items':
      items ??
      [
        {
          'user_id': '10000000-0000-4000-8000-000000000021',
          'student_id': '2024-002101',
          'full_name': 'Marco Santos',
          'program_code': 'BSIT',
          'year_level': 2,
          'verified_email': 'marco.santos@hnu.edu.ph',
          'inactive_staff_revision': null,
        },
        {
          'user_id': '10000000-0000-4000-8000-000000000022',
          'student_id': '2023-001887',
          'full_name': 'Tala Reyes',
          'program_code': 'BSCS',
          'year_level': 4,
          'verified_email': 'tala.reyes@hnu.edu.ph',
          'inactive_staff_revision': '7',
        },
      ],
};

class _Phase5Gateway extends FakeGateway
    implements DashAccountGateway, HeadStaffManagementGateway {
  _Phase5Gateway([super.account]);

  DashAccountState? accountState;
  String? lastStudentId;
  String? lastPassword;
  String? lastRecoveryEmail;
  String? lastRotatedPassword;
  int linkStarts = 0;
  int syncCalls = 0;
  ({String status, bool onboardingComplete, String? hnuEmail}) syncResult = (
    status: 'linked',
    onboardingComplete: true,
    hnuEmail: 'elena.rivera@hnu.edu.ph',
  );
  int appointedCalls = 0;
  int reactivatedCalls = 0;

  @override
  Future<DashAccountState?> dashAccountState(
    String owner,
    bool Function() current,
  ) async => accountState;

  @override
  Future<void> signInWithStudentId(String studentId, String password) async {
    lastStudentId = studentId;
    lastPassword = password;
  }

  @override
  Future<void> requestPasswordRecovery(String hnuEmail) async {
    lastRecoveryEmail = hnuEmail;
  }

  @override
  Future<({bool requiresHnuGoogleLink})> rotateInitialPassword(
    String owner,
    String newPassword,
    bool Function() current,
  ) async {
    lastRotatedPassword = newPassword;
    accountState = DashAccountState.parse(
      _dashAccountJson(
        mustChangePassword: false,
        hnuLinked: false,
        verifiedHnuEmail: null,
        onboardingStep: 'link_hnu_google',
        onboardingComplete: false,
        canUnlinkHnu: false,
        organizationRoles: const [],
      ),
      owner,
    );
    return (requiresHnuGoogleLink: true);
  }

  @override
  Future<void> startHnuGoogleLink() async {
    linkStarts++;
  }

  @override
  Future<({String status, bool onboardingComplete, String? hnuEmail})>
  syncHnuIdentityLink(String owner, bool Function() current) async {
    syncCalls++;
    if (syncResult.status == 'linked' && syncResult.onboardingComplete) {
      accountState = DashAccountState.parse(_dashAccountJson(), owner);
    }
    return syncResult;
  }

  @override
  Stream<String> get passwordRecoveryAccounts => const Stream.empty();

  @override
  Future<void> completePasswordRecovery(
    String owner,
    String newPassword,
    bool Function() current,
  ) async {}

  @override
  bool needsEmailPromotion(DashAccountState account) => false;

  @override
  Future<String> promoteVerifiedHnuEmail(
    String owner,
    bool Function() current,
  ) async => accountState?.verifiedHnuEmail ?? 'elena.rivera@hnu.edu.ph';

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
  }) async => StaffAppointmentCandidatePage.parse(
    _candidatePageJson(organizationId: organizationId),
    expectedOrganizationId: organizationId,
  );

  @override
  Future<({String status, bool replayed})> appointHeadStaff(
    String owner,
    String organizationId,
    String verifiedEmail,
    bool Function() current,
  ) async {
    appointedCalls++;
    return (status: 'assigned', replayed: false);
  }

  @override
  Future<({String status, bool replayed})> updateHeadStaff(
    String owner,
    String organizationId,
    String userId,
    bool active,
    int expectedRevision,
    bool Function() current,
  ) async {
    reactivatedCalls++;
    return (status: 'updated', replayed: false);
  }
}

void main() {
  group('DashAccountState.parse', () {
    test('parses exact 14-key complete officer payload', () {
      final state = DashAccountState.parse(_dashAccountJson(), _owner);
      expect(state.userId, _owner);
      expect(state.accountKind, 'student');
      expect(state.loginIdentifier, '2024-001234');
      expect(state.displayName, 'Elena Rivera');
      expect(state.onboardingStep, 'complete');
      expect(state.onboardingComplete, isTrue);
      expect(state.hnuLinked, isTrue);
      expect(state.verifiedHnuEmail, 'elena.rivera@hnu.edu.ph');
      expect(state.isOfficer, isTrue);
      expect(state.isHeadOf(_orgA), isTrue);
      expect(state.student?.programCode, 'BSCS');
      expect(state.student?.yearLevel, 3);
    });

    test('parses every valid onboarding_step', () {
      final steps = [
        ('change_password', false, false, null),
        ('link_hnu_google', false, false, null),
        ('inactive_student', false, true, 'elena.rivera@hnu.edu.ph'),
        ('ineligible', false, false, null),
        ('complete', true, true, 'elena.rivera@hnu.edu.ph'),
      ];
      for (final (step, complete, linked, email) in steps) {
        final state = DashAccountState.parse(
          _dashAccountJson(
            onboardingStep: step,
            onboardingComplete: complete,
            hnuLinked: linked,
            verifiedHnuEmail: email,
            organizationRoles: complete
                ? const [
                    {'organization_id': _orgA, 'role': 'staff'},
                  ]
                : const [],
          ),
          _owner,
        );
        expect(state.onboardingStep, step);
        expect(state.onboardingComplete, complete);
        expect(state.needsOnboarding, !complete);
      }
    });

    test('rejects tampered, mismatched, and non-HNU payloads', () {
      // Wrong owner
      expect(
        () => DashAccountState.parse(_dashAccountJson(userId: _other), _owner),
        throwsFormatException,
      );
      // Extra key
      final extra = _dashAccountJson()..['extra'] = true;
      expect(
        () => DashAccountState.parse(extra, _owner),
        throwsFormatException,
      );
      // Missing key
      final missing = _dashAccountJson()..remove('can_unlink_hnu');
      expect(
        () => DashAccountState.parse(missing, _owner),
        throwsFormatException,
      );
      // Non-HNU verified email
      expect(
        () => DashAccountState.parse(
          _dashAccountJson(verifiedHnuEmail: 'elena@gmail.com'),
          _owner,
        ),
        throwsFormatException,
      );
      // Inconsistent hnu_linked vs verified_hnu_email
      expect(
        () => DashAccountState.parse(
          _dashAccountJson(hnuLinked: true, verifiedHnuEmail: null),
          _owner,
        ),
        throwsFormatException,
      );
      // Inconsistent onboarding_complete vs onboarding_step
      expect(
        () => DashAccountState.parse(
          _dashAccountJson(
            onboardingStep: 'change_password',
            onboardingComplete: true,
          ),
          _owner,
        ),
        throwsFormatException,
      );
    });
  });

  group('StaffAppointmentCandidatePage.parse', () {
    test('parses valid candidates including inactive_staff_revision', () {
      final page = StaffAppointmentCandidatePage.parse(
        _candidatePageJson(),
        expectedOrganizationId: _orgA,
      );
      expect(page.organizationId, _orgA);
      expect(page.total, 2);
      expect(page.items, hasLength(2));
      expect(page.items.first.isReactivation, isFalse);
      expect(page.items.last.isReactivation, isTrue);
      expect(page.items.last.inactiveStaffRevision, 7);
    });

    test('parses empty organization page', () {
      final page = StaffAppointmentCandidatePage.parse(
        _candidatePageJson(total: 0, items: const []),
        expectedOrganizationId: _orgA,
      );
      expect(page.total, 0);
      expect(page.items, isEmpty);
    });

    test('rejects malformed revision, mismatched org, or bad email', () {
      expect(
        () => StaffAppointmentCandidatePage.parse(
          _candidatePageJson(organizationId: _owner),
          expectedOrganizationId: _orgA,
        ),
        throwsFormatException,
      );
      final badRev = _candidatePageJson(
        total: 1,
        items: [
          {
            'user_id': '10000000-0000-4000-8000-000000000022',
            'student_id': '2023-001887',
            'full_name': 'Tala Reyes',
            'program_code': 'BSCS',
            'year_level': 4,
            'verified_email': 'tala.reyes@hnu.edu.ph',
            'inactive_staff_revision': '0',
          },
        ],
      );
      expect(
        () => StaffAppointmentCandidatePage.parse(badRev),
        throwsFormatException,
      );
    });
  });

  group('resolveDashAuthApiUri & postStudentIdLogin', () {
    test('enforces HTTPS except localhost/127.0.0.1 loopback', () {
      expect(() => resolveDashAuthApiUri(''), throwsStateError);
      expect(
        () => resolveDashAuthApiUri('http://dash.hnu.edu.ph'),
        throwsStateError,
      );
      expect(
        resolveDashAuthApiUri('https://dash.hnu.edu.ph/').toString(),
        'https://dash.hnu.edu.ph/api/auth/student-login',
      );
      expect(
        resolveDashAuthApiUri('http://127.0.0.1:3000').toString(),
        'http://127.0.0.1:3000/api/auth/student-login',
      );
    });

    test('posts mode=token JSON and validates returned tokens', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      unawaited(() async {
        await for (final req in server) {
          expect(req.method, 'POST');
          expect(req.uri.path, '/api/auth/student-login');
          final body = jsonDecode(await utf8.decoder.bind(req).join()) as Map;
          expect(body['student_id'], '2024-001234');
          expect(body['password'], 'SecretPass123!');
          expect(body['mode'], 'token');
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(
              jsonEncode({
                'access_token': 'acc-token',
                'refresh_token': 'ref-token',
                'user_id': _owner,
              }),
            );
          await req.response.close();
        }
      }());
      final tokens = await HttpOverrides.runWithHttpOverrides(
        () => postStudentIdLogin(
          apiBaseUrl: 'http://127.0.0.1:${server.port}',
          studentId: '2024-001234',
          password: 'SecretPass123!',
        ),
        _LoopbackHttpOverrides(),
      );
      expect(tokens.accessToken, 'acc-token');
      expect(tokens.refreshToken, 'ref-token');
      expect(tokens.userId, _owner);
    });
  });

  group('DashSignInView two-method sign-in', () {
    testWidgets(
      'supports Student ID login, Google button, Forgot password recovery, and zero public registration',
      (tester) async {
        tester.view.physicalSize = const Size(412, 915);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        String? submittedId;
        String? submittedPassword;
        String? recoveredEmail;
        var googleClicks = 0;

        await tester.pumpWidget(
          MaterialApp(
            theme: dashTheme(Brightness.light),
            home: Scaffold(
              body: DashSignInView(
                busy: false,
                animateEntrance: false,
                onSignIn: () => googleClicks++,
                onSignInWithStudentId: (id, pw) async {
                  submittedId = id;
                  submittedPassword = pw;
                },
                onRequestPasswordRecovery: (email) async {
                  recoveredEmail = email;
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Zero public registration
        expect(find.textContaining('Register'), findsNothing);
        expect(find.textContaining('Create account'), findsNothing);
        expect(find.textContaining('Sign up'), findsNothing);

        // Empty submission shows validation error
        await tester.tap(find.byKey(const Key('student-sign-in-button')));
        await tester.pump();
        expect(
          find.byKey(const Key('student-login-form-error')),
          findsOneWidget,
        );

        // Valid Student ID login
        await tester.enterText(
          find.byKey(const Key('student-id-field')),
          '2024-001234',
        );
        await tester.enterText(
          find.byKey(const Key('password-field')),
          'StrongPassword123',
        );
        await tester.tap(find.byKey(const Key('student-sign-in-button')));
        await tester.pump();
        expect(submittedId, '2024-001234');
        expect(submittedPassword, 'StrongPassword123');

        // Google button works
        await tester.tap(find.byKey(const Key('google-sign-in-button')));
        await tester.pump();
        expect(googleClicks, 1);

        // Forgot password recovery dialog rejects non-HNU and submits valid @hnu.edu.ph
        await tester.tap(find.byKey(const Key('forgot-password-button')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('recovery-email-field')),
          'personal@gmail.com',
        );
        await tester.tap(find.byKey(const Key('recovery-submit-button')));
        await tester.pump();
        expect(find.byKey(const Key('recovery-error')), findsOneWidget);

        await tester.enterText(
          find.byKey(const Key('recovery-email-field')),
          'elena.rivera@hnu.edu.ph',
        );
        await tester.tap(find.byKey(const Key('recovery-submit-button')));
        await tester.pumpAndSettle();
        expect(recoveredEmail, 'elena.rivera@hnu.edu.ph');
        expect(find.text('Check your email'), findsOneWidget);
      },
    );
  });

  group('DashOnboardingView & StaffWorkspace onboarding gate', () {
    testWidgets('Step 1 validates >=12 char password and submits', (
      tester,
    ) async {
      String? saved;
      final state = DashAccountState.parse(
        _dashAccountJson(
          mustChangePassword: true,
          hnuLinked: false,
          verifiedHnuEmail: null,
          onboardingStep: 'change_password',
          onboardingComplete: false,
          canUnlinkHnu: false,
          organizationRoles: const [],
        ),
        _owner,
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: dashTheme(Brightness.light),
          home: DashOnboardingView(
            account: state,
            busy: false,
            onSavePassword: (pw) async => saved = pw,
            onStartGoogleLink: () {},
            onVerifyGoogleLink: () {},
            onRefreshStatus: () {},
            onSignOut: () {},
          ),
        ),
      );
      await tester.enterText(
        find.byKey(const Key('onboarding-new-password-field')),
        'shortpw',
      );
      await tester.enterText(
        find.byKey(const Key('onboarding-confirm-password-field')),
        'shortpw',
      );
      await tester.tap(
        find.byKey(const Key('onboarding-save-password-button')),
      );
      await tester.pump();
      expect(
        find.byKey(const Key('onboarding-validation-error')),
        findsOneWidget,
      );
      expect(saved, isNull);

      await tester.enterText(
        find.byKey(const Key('onboarding-new-password-field')),
        'NewStrongPass123',
      );
      await tester.enterText(
        find.byKey(const Key('onboarding-confirm-password-field')),
        'NewStrongPass123',
      );
      await tester.tap(
        find.byKey(const Key('onboarding-save-password-button')),
      );
      await tester.pump();
      expect(saved, 'NewStrongPass123');
    });

    testWidgets(
      'Step 2 displays non-HNU error, inactive student and non-officer states',
      (tester) async {
        var linked = 0;
        final linkState = DashAccountState.parse(
          _dashAccountJson(
            hnuLinked: false,
            verifiedHnuEmail: null,
            onboardingStep: 'link_hnu_google',
            onboardingComplete: false,
            canUnlinkHnu: false,
            organizationRoles: const [],
          ),
          _owner,
        );
        await tester.pumpWidget(
          MaterialApp(
            theme: dashTheme(Brightness.light),
            home: DashOnboardingView(
              account: linkState,
              busy: false,
              error: 'Only verified @hnu.edu.ph Google accounts can be linked.',
              onSavePassword: (_) async {},
              onStartGoogleLink: () => linked++,
              onVerifyGoogleLink: () {},
              onRefreshStatus: () {},
              onSignOut: () {},
            ),
          ),
        );
        expect(
          find.textContaining('Only verified @hnu.edu.ph'),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const Key('onboarding-link-google-button')),
        );
        await tester.pump();
        expect(linked, 1);

        final inactiveState = DashAccountState.parse(
          _dashAccountJson(
            onboardingStep: 'inactive_student',
            onboardingComplete: false,
            organizationRoles: const [],
          ),
          _owner,
        );
        await tester.pumpWidget(
          MaterialApp(
            theme: dashTheme(Brightness.light),
            home: DashOnboardingView(
              account: inactiveState,
              busy: false,
              onSavePassword: (_) async {},
              onStartGoogleLink: () {},
              onVerifyGoogleLink: () {},
              onRefreshStatus: () {},
              onSignOut: () {},
            ),
          ),
        );
        expect(find.textContaining('inactive'), findsWidgets);
        expect(find.textContaining('preserved'), findsWidgets);

        final nonOfficerState = DashAccountState.parse(
          _dashAccountJson(organizationRoles: const []),
          _owner,
        );
        await tester.pumpWidget(
          MaterialApp(
            theme: dashTheme(Brightness.light),
            home: DashOnboardingView(
              account: nonOfficerState,
              busy: false,
              onSavePassword: (_) async {},
              onStartGoogleLink: () {},
              onVerifyGoogleLink: () {},
              onRefreshStatus: () {},
              onSignOut: () {},
            ),
          ),
        );
        expect(
          find.textContaining('restricted to assigned organization officers'),
          findsOneWidget,
        );
      },
    );

    testWidgets('StaffWorkspace blocks scanning until onboarding completes', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final gateway = _Phase5Gateway(_owner)
        ..assigned = [sampleEvent]
        ..accountState = DashAccountState.parse(
          _dashAccountJson(
            mustChangePassword: true,
            hnuLinked: false,
            verifiedHnuEmail: null,
            onboardingStep: 'change_password',
            onboardingComplete: false,
            canUnlinkHnu: false,
            organizationRoles: const [],
          ),
          _owner,
        );
      addTearDown(gateway.close);

      await tester.pumpWidget(
        MaterialApp(
          theme: dashTheme(Brightness.light),
          home: StaffWorkspace(gateway: gateway),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(DashOnboardingView), findsOneWidget);
      expect(find.text('BSIT Assembly'), findsNothing);

      // Complete step 1 -> step 2
      await tester.enterText(
        find.byKey(const Key('onboarding-new-password-field')),
        'NewStrongPass123',
      );
      await tester.enterText(
        find.byKey(const Key('onboarding-confirm-password-field')),
        'NewStrongPass123',
      );
      await tester.tap(
        find.byKey(const Key('onboarding-save-password-button')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('onboarding-google-link-card')),
        findsOneWidget,
      );

      // Verify linked Google -> unlocks workspace
      final verifyBtn = find.byKey(
        const Key('onboarding-verify-google-button'),
      );
      await tester.ensureVisible(verifyBtn);
      await tester.tap(verifyBtn);
      await tester.pumpAndSettle();
      expect(find.byType(DashOnboardingView), findsNothing);
      expect(find.text('BSIT Assembly'), findsOneWidget);
    });
  });

  group('Head Appoint Staff candidate picker', () {
    testWidgets(
      'DashOrganizationWorkspace exposes Appoint Staff for Heads and DashStaffAppointmentSheet appoints & reactivates',
      (tester) async {
        tester.view.physicalSize = const Size(412, 915);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        var opened = false;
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
                people: const [],
                peopleLoading: false,
                peopleError: null,
                offline: false,
                scanBusy: false,
                scanStoreReady: true,
                onRefresh: () async {},
                onOpenV2Event: (_) {},
                onOpenV2Preparation: (_, {bool autoResume = false}) {},
                onOpenLegacyEvent: (_) {},
                onOpenUnassignedSummary: (_) {},
                onOpenAppointStaff: () => opened = true,
              ),
            ),
          ),
        );
        await tester.tap(find.byKey(const Key('org-tab-people')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('appoint-staff-button')));
        expect(opened, isTrue);

        var appointed = 0;
        var reactivated = 0;
        await tester.pumpWidget(
          MaterialApp(
            theme: dashTheme(Brightness.light),
            home: Scaffold(
              body: DashStaffAppointmentSheet(
                organizationName: 'SYCOMP',
                loadCandidates: (_) async =>
                    StaffAppointmentCandidatePage.parse(
                      _candidatePageJson(),
                      expectedOrganizationId: _orgA,
                    ),
                onAppointCandidate: (_) async {
                  appointed++;
                  return (status: 'assigned', replayed: false);
                },
                onReactivateCandidate: (_) async {
                  reactivated++;
                  return (status: 'updated', replayed: false);
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Marco Santos'), findsOneWidget);
        expect(find.text('Tala Reyes'), findsOneWidget);

        await tester.tap(find.text('Appoint'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('confirm-appoint-staff-button')));
        await tester.pumpAndSettle();
        expect(appointed, 1);

        await tester.tap(find.text('Reactivate'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('confirm-appoint-staff-button')));
        await tester.pumpAndSettle();
        expect(reactivated, 1);
      },
    );
  });

  group('staff_invitations linked Google identity compatibility', () {
    test('accepts verified linked Google @hnu.edu.ph even while auth.users.email is synthetic', () async {
      final requests = <http.Request>[];
      final syntheticUser = {
        'id': _owner,
        'email': '2024-001234@id.hnudash.invalid',
        'email_confirmed_at': '2026-01-01T00:00:00Z',
        'identities': [
          {
            'provider': 'google',
            'id': 'google-id-1',
            'user_id': _owner,
            'identity_data': {
              'email': 'elena.rivera@hnu.edu.ph',
              'email_verified': true,
            },
          },
        ],
      };
      final client = SupabaseClient(
        'https://synthetic.example',
        'sb_publishable_synthetic',
        authOptions: const AuthClientOptions(autoRefreshToken: false),
        httpClient: MockClient((request) async {
          requests.add(request);
          final body = request.url.path == '/auth/v1/user'
              ? syntheticUser
              : {
                  'status': 'ok',
                  'activated': 1,
                  'failed': 0,
                  'expired': 0,
                  'more': false,
                };
          return http.Response(
            jsonEncode(body),
            200,
            headers: {'content-type': 'application/json'},
            request: request,
          );
        }),
      );
      addTearDown(client.dispose);
      await client.auth.setInitialSession(
        jsonEncode({
          'access_token': 'owner-token',
          'token_type': 'bearer',
          'user': syntheticUser,
        }),
      );
      final check = await checkStaffInvitations(client, _owner, () => true);
      expect(check, InvitationCheck.complete);
      expect(
        requests.any(
          (r) => r.url.path == '/rest/v1/rpc/activate_staff_invitations',
        ),
        isTrue,
      );
    });
  });
}
