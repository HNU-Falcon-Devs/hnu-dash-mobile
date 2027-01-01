import 'dart:async';

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'account_identity.dart';
import 'dash_theme.dart';
import 'development_scan_policy.dart';
import 'entry_v2.dart';
import 'entry_v2_workspace.dart';
import 'head_management.dart';
import 'offline_capture.dart';
import 'offline_completion.dart';
import 'offline_v2_gateway.dart';
import 'organization_reads.dart';
import 'roster_connectivity.dart';
import 'scan_ingestion.dart';
import 'secure_attendance_store.dart';
import 'staff_invitations.dart';
import 'student_qr_scanner.dart';
import 'ui/account_sheet.dart';
import 'ui/dash_components.dart';
import 'ui/dash_drawer.dart';
import 'ui/event_management_sheet.dart';
import 'ui/events_tab.dart';
import 'ui/home_view.dart';
import 'ui/onboarding_view.dart';
import 'ui/organization_workspace.dart';
import 'ui/recovery_password_view.dart';
import 'ui/settings_view.dart';
import 'ui/sign_in_view.dart';
import 'ui/staff_appointment_sheet.dart';
import 'ui/sync_tab.dart';
import 'ui/unassigned_event_summary_view.dart';

abstract class StaffGateway {
  String? get account;
  Stream<String?> get authChanges;
  Future<void> signIn();
  Future<void> signOut();
  Future<List<StaffEvent>> events();
  Future<List<Checkpoint>> checkpoints(String eventId);
}

class StaffEvent {
  const StaffEvent(
    this.id,
    this.title,
    this.start,
    this.end,
    this.state, {
    this.assignmentId,
    this.organizationId,
    this.offlineEnabled = false,
    this.uploadCutoff,
  });

  final String id, title, state;
  final DateTime start, end;
  final String? assignmentId, organizationId;
  final bool offlineEnabled;
  final DateTime? uploadCutoff;

  factory StaffEvent.fromJson(
    Map<String, dynamic> json, {
    String? assignmentId,
  }) => StaffEvent(
    json['id'] as String,
    json['title'] as String,
    DateTime.parse(json['starts_at'] as String),
    DateTime.parse(json['ends_at'] as String),
    json['state'] as String,
    assignmentId: assignmentId,
    organizationId: json['organization_id'] as String?,
    offlineEnabled: json['offline_enabled'] == true,
    uploadCutoff: json['offline_upload_cutoff'] == null
        ? null
        : offlineInstant(json['offline_upload_cutoff']),
  );
}

class Checkpoint {
  const Checkpoint(this.id, this.label, this.direction, this.start, this.end);

  final String id, label, direction;
  final DateTime start, end;

  factory Checkpoint.fromJson(Map<String, dynamic> json) => Checkpoint(
    json['id'] as String,
    json['label'] as String,
    json['direction'] as String,
    DateTime.parse(json['opens_at'] as String),
    DateTime.parse(json['closes_at'] as String),
  );
}

class SupabaseStaffGateway
    implements
        StaffGateway,
        AccountIdentityGateway,
        DashAccountGateway,
        HeadStaffManagementGateway,
        HeadEventManagementGateway,
        OrganizationReadsGateway,
        InvitationGateway {
  @override
  Future<InvitationCheck> activateInvitations(
    String owner,
    bool Function() current,
  ) => checkStaffInvitations(client, owner, current);

  SupabaseStaffGateway(this.client);

  final SupabaseClient client;
  static const redirect = 'dev.hnudash.mobile://login-callback';
  static const dashAuthApiUrl = String.fromEnvironment('DASH_AUTH_API_URL');

  @override
  String? get account => client.auth.currentSession?.user.id;

  @override
  Stream<String?> get authChanges =>
      client.auth.onAuthStateChange.map((event) => event.session?.user.id);

  @override
  Stream<String> get passwordRecoveryAccounts {
    try {
      return client.auth.onAuthStateChange
          .where(
            (event) =>
                event.event == AuthChangeEvent.passwordRecovery &&
                event.session?.user.id != null,
          )
          .map((event) => event.session!.user.id);
    } on AuthException {
      // Clients configured with an explicit accessToken do not expose auth streams.
      return const Stream.empty();
    }
  }

  @override
  Future<void> signIn() async {
    final launched = await client.auth.signInWithOAuth(
      OAuthProvider.google,
      redirectTo: redirect,
      authScreenLaunchMode: LaunchMode.externalApplication,
    );
    if (!launched) throw StateError('Could not open Google sign-in.');
  }

  @override
  Future<void> signInWithStudentId(String studentId, String password) async {
    final tokens = await postStudentIdLogin(
      apiBaseUrl: dashAuthApiUrl,
      studentId: studentId,
      password: password,
    );
    final auth = await client.auth.setSession(tokens.refreshToken);
    if (auth.user?.id != tokens.userId) {
      await client.auth.signOut();
      throw const AuthException('Sign-in session could not be verified.');
    }
  }

  @override
  Future<void> requestPasswordRecovery(String hnuEmail) async {
    final email = hnuEmail.trim().toLowerCase();
    if (!isHnuInstitutionalEmail(email)) {
      throw const FormatException('Enter a valid @hnu.edu.ph email address.');
    }
    await client.auth.resetPasswordForEmail(email, redirectTo: redirect);
  }

  @override
  Future<void> completePasswordRecovery(
    String owner,
    String newPassword,
    bool Function() current,
  ) async {
    if (newPassword.length < 12) {
      throw const FormatException(
        'Password must be at least 12 characters long.',
      );
    }
    void ensureCurrent() {
      if (account != owner || !current()) {
        throw StateError('Account context changed.');
      }
    }

    ensureCurrent();
    await client.auth.updateUser(UserAttributes(password: newPassword));
    ensureCurrent();
    final session = await currentStaffSession();
    ensureCurrent();
    if (session == null || session.staffUserId != owner) {
      throw StateError('Live account session unavailable.');
    }
    final result = await client
        .rpc('fence_sessions_after_recovery_v1')
        .setHeader('Authorization', 'Bearer ${session.accessToken}');
    ensureCurrent();
    if (result is! Map || result['fenced'] != true) {
      throw StateError('Recovery session fencing could not be confirmed.');
    }
  }

  @override
  bool needsEmailPromotion(DashAccountState account) {
    final verified = account.verifiedHnuEmail?.toLowerCase();
    if (!account.hnuLinked || verified == null) return false;
    final sessionEmail = client.auth.currentSession?.user.email?.toLowerCase();
    return sessionEmail != verified;
  }

  @override
  Future<String> promoteVerifiedHnuEmail(
    String owner,
    bool Function() current,
  ) async {
    void ensureCurrent() {
      if (account != owner || !current()) {
        throw StateError('Account context changed.');
      }
    }

    ensureCurrent();
    final session = await currentStaffSession();
    ensureCurrent();
    if (session == null || session.staffUserId != owner) {
      throw StateError('Live account session unavailable.');
    }
    final promoted = await postPromoteHnuEmail(
      apiBaseUrl: dashAuthApiUrl,
      accessToken: session.accessToken,
    );
    ensureCurrent();
    await client.auth.refreshSession();
    ensureCurrent();
    return promoted.email;
  }

  @override
  Future<DashAccountState?> dashAccountState(
    String owner,
    bool Function() current,
  ) => readDashAccountState(
    client: client,
    owner: owner,
    session: currentStaffSession,
    current: () => account == owner && current(),
  );

  @override
  Future<({bool requiresHnuGoogleLink})> rotateInitialPassword(
    String owner,
    String newPassword,
    bool Function() current,
  ) async {
    if (newPassword.length < 12) {
      throw const FormatException(
        'Password must be at least 12 characters long.',
      );
    }
    void ensureCurrent() {
      if (account != owner || !current()) {
        throw StateError('Account context changed.');
      }
    }

    ensureCurrent();
    await client.auth.updateUser(UserAttributes(password: newPassword));
    ensureCurrent();
    final session = await currentStaffSession();
    ensureCurrent();
    if (session == null || session.staffUserId != owner) {
      throw StateError('Live account session unavailable.');
    }
    final result = await client
        .rpc('confirm_password_rotated_v1')
        .setHeader('Authorization', 'Bearer ${session.accessToken}');
    ensureCurrent();
    if (result is! Map || result['rotated'] != true) {
      throw StateError('Password rotation could not be confirmed.');
    }
    return (requiresHnuGoogleLink: result['requires_hnu_google_link'] == true);
  }

  @override
  Future<void> startHnuGoogleLink() async {
    final launched = await client.auth.linkIdentity(
      OAuthProvider.google,
      redirectTo: redirect,
      authScreenLaunchMode: LaunchMode.externalApplication,
    );
    if (!launched) {
      throw StateError('Could not open Google account linking.');
    }
  }

  @override
  Future<({String status, bool onboardingComplete, String? hnuEmail})>
  syncHnuIdentityLink(String owner, bool Function() current) async {
    void ensureCurrent() {
      if (account != owner || !current()) {
        throw StateError('Account context changed.');
      }
    }

    ensureCurrent();
    final session = await currentStaffSession();
    ensureCurrent();
    if (session == null || session.staffUserId != owner) {
      throw StateError('Live account session unavailable.');
    }
    final result = await client
        .rpc('sync_hnu_identity_link')
        .setHeader('Authorization', 'Bearer ${session.accessToken}');
    ensureCurrent();
    if (result is! Map || result['status'] is! String) {
      throw const FormatException('Invalid Google link verification response.');
    }
    final status = result['status'] as String;
    final hnuEmail = result['hnu_email'] is String
        ? (result['hnu_email'] as String).toLowerCase()
        : null;
    if (status == 'non_hnu_google' ||
        status == 'unverified_google_email' ||
        status == 'conflict') {
      final badIdentityId = result['google_identity_id'];
      if (badIdentityId is String && badIdentityId.isNotEmpty) {
        try {
          final user = (await client.auth.getUser(session.accessToken)).user;
          final target = user?.identities?.cast<UserIdentity?>().firstWhere(
            (item) => item?.id == badIdentityId,
            orElse: () => null,
          );
          if (target != null && account == owner && current()) {
            await client.auth.unlinkIdentity(target);
          }
        } catch (_) {
          // Best-effort unlink rollback; caller still receives rejection status.
        }
      }
      return (status: status, onboardingComplete: false, hnuEmail: null);
    }
    if (status == 'linked') {
      try {
        await postPromoteHnuEmail(
          apiBaseUrl: dashAuthApiUrl,
          accessToken: session.accessToken,
        );
        ensureCurrent();
        await client.auth.refreshSession();
        ensureCurrent();
      } catch (_) {
        if (!current()) rethrow;
        return (
          status: 'email_promotion_failed',
          onboardingComplete: false,
          hnuEmail: hnuEmail,
        );
      }
    }
    return (
      status: status,
      onboardingComplete: result['onboarding_complete'] == true,
      hnuEmail: hnuEmail,
    );
  }

  @override
  Future<void> fenceRecoverySessions(
    String owner,
    bool Function() current,
  ) async {
    if (account != owner || !current()) {
      throw StateError('Account context changed.');
    }
    final session = await currentStaffSession();
    if (account != owner ||
        !current() ||
        session == null ||
        session.staffUserId != owner) {
      throw StateError('Live account session unavailable.');
    }
    await client
        .rpc('fence_sessions_after_recovery_v1')
        .setHeader('Authorization', 'Bearer ${session.accessToken}');
  }

  @override
  Future<StaffAppointmentCandidatePage> listStaffAppointmentCandidates(
    String owner,
    String organizationId, {
    String? search,
    int limit = 50,
    int offset = 0,
    required bool Function() current,
  }) => readStaffAppointmentCandidates(
    client: client,
    owner: owner,
    organizationId: organizationId,
    search: search,
    limit: limit,
    offset: offset,
    session: currentStaffSession,
    current: () => account == owner && current(),
  );

  @override
  Future<({String status, bool replayed})> appointHeadStaff(
    String owner,
    String organizationId,
    String verifiedEmail,
    bool Function() current,
  ) => executeAppointHeadStaff(
    client: client,
    owner: owner,
    organizationId: organizationId,
    verifiedEmail: verifiedEmail,
    session: currentStaffSession,
    current: () => account == owner && current(),
  );

  @override
  Future<({String status, bool replayed})> updateHeadStaff(
    String owner,
    String organizationId,
    String userId,
    bool active,
    int expectedRevision,
    bool Function() current,
  ) => executeUpdateHeadStaff(
    client: client,
    owner: owner,
    organizationId: organizationId,
    userId: userId,
    active: active,
    expectedRevision: expectedRevision,
    session: currentStaffSession,
    current: () => account == owner && current(),
  );

  @override
  Future<List<ManagedStaffMember>> listManagedStaff(
    String owner,
    String organizationId,
    bool Function() current,
  ) => readOrganizationManagedStaff(
    client: client,
    owner: owner,
    organizationId: organizationId,
    session: currentStaffSession,
    current: () => account == owner && current(),
  );

  @override
  Future<List<OrgPopulationPair>> getOrganizationPopulation(
    String owner,
    String organizationId,
    bool Function() current,
  ) => readOrganizationPopulationV2(
    client: client,
    owner: owner,
    organizationId: organizationId,
    session: currentStaffSession,
    current: () => account == owner && current(),
  );

  @override
  Future<ManagedEventPage> listManagedEvents(
    String owner,
    String organizationId, {
    int limit = 100,
    int offset = 0,
    required bool Function() current,
  }) => readManagedEventsObligationsV2(
    client: client,
    owner: owner,
    organizationId: organizationId,
    limit: limit,
    offset: offset,
    session: currentStaffSession,
    current: () => account == owner && current(),
  );

  @override
  Future<ManagedEventDetail> getManagedEvent(
    String owner,
    String eventId,
    bool Function() current,
  ) => readManagedEventObligationsV2(
    client: client,
    owner: owner,
    eventId: eventId,
    session: currentStaffSession,
    current: () => account == owner && current(),
  );

  @override
  Future<({String eventId, bool replayed})> createManagedEvent({
    required String owner,
    required String organizationId,
    required String requestId,
    required String title,
    required DateTime startsAt,
    required DateTime endsAt,
    required EventAudience audience,
    required bool Function() current,
  }) => executeCreateEventObligationsV2(
    client: client,
    owner: owner,
    organizationId: organizationId,
    requestId: requestId,
    title: title,
    startsAt: startsAt,
    endsAt: endsAt,
    audience: audience,
    session: currentStaffSession,
    current: () => account == owner && current(),
  );

  @override
  Future<void> updateDraftManagedEvent({
    required String owner,
    required String eventId,
    required String title,
    required DateTime startsAt,
    required DateTime endsAt,
    required EventAudience audience,
    required bool Function() current,
  }) => executeUpdateDraftEventObligationsV2(
    client: client,
    owner: owner,
    eventId: eventId,
    title: title,
    startsAt: startsAt,
    endsAt: endsAt,
    audience: audience,
    session: currentStaffSession,
    current: () => account == owner && current(),
  );

  @override
  Future<ManagedCheckpoint> saveManagedCheckpoint({
    required String owner,
    required String eventId,
    required String checkpointId,
    required String mode,
    required String label,
    required String direction,
    required DateTime opensAt,
    required DateTime closesAt,
    required int sortOrder,
    required bool regularRequired,
    required int regularRateCentavos,
    required bool officerRequired,
    required int officerRateCentavos,
    required bool Function() current,
  }) => executeSaveCheckpointObligationsV2(
    client: client,
    owner: owner,
    eventId: eventId,
    checkpointId: checkpointId,
    mode: mode,
    label: label,
    direction: direction,
    opensAt: opensAt,
    closesAt: closesAt,
    sortOrder: sortOrder,
    regularRequired: regularRequired,
    regularRateCentavos: regularRateCentavos,
    officerRequired: officerRequired,
    officerRateCentavos: officerRateCentavos,
    session: currentStaffSession,
    current: () => account == owner && current(),
  );

  @override
  Future<void> deleteManagedCheckpoint({
    required String owner,
    required String eventId,
    required String checkpointId,
    required bool Function() current,
  }) => executeDeleteCheckpointV2(
    client: client,
    owner: owner,
    eventId: eventId,
    checkpointId: checkpointId,
    session: currentStaffSession,
    current: () => account == owner && current(),
  );

  @override
  Future<ObligationPreview> previewEventObligations(
    String owner,
    String eventId,
    bool Function() current,
  ) => readPreviewEventObligationsV2(
    client: client,
    owner: owner,
    eventId: eventId,
    session: currentStaffSession,
    current: () => account == owner && current(),
  );

  @override
  Future<({int rosterCount, DateTime frozenAt})> freezeEventObligations({
    required String owner,
    required String eventId,
    required String expectedToken,
    required bool Function() current,
  }) => executeFreezeEventObligationsV2(
    client: client,
    owner: owner,
    eventId: eventId,
    expectedToken: expectedToken,
    session: currentStaffSession,
    current: () => account == owner && current(),
  );

  @override
  Future<({String eventState, DateTime openedAt})> openManagedEvent({
    required String owner,
    required String eventId,
    required bool acknowledgeNoPreparedStaff,
    required bool Function() current,
  }) => executeOpenEventV2(
    client: client,
    owner: owner,
    eventId: eventId,
    acknowledgeNoPreparedStaff: acknowledgeNoPreparedStaff,
    session: currentStaffSession,
    current: () => account == owner && current(),
  );

  @override
  Future<List<EventStaffAssignment>> listEventStaffAssignments(
    String owner,
    String eventId,
    bool Function() current,
  ) => readEventStaffAssignmentsV2(
    client: client,
    owner: owner,
    eventId: eventId,
    session: currentStaffSession,
    current: () => account == owner && current(),
  );

  @override
  Future<List<EventStaffCandidate>> listEventStaffCandidates(
    String owner,
    String organizationId,
    String eventId,
    bool Function() current,
  ) => readEventStaffCandidatesV1(
    client: client,
    owner: owner,
    organizationId: organizationId,
    eventId: eventId,
    session: currentStaffSession,
    current: () => account == owner && current(),
  );

  @override
  Future<List<EventStaffCandidate>> listSettlementStaffCandidates(
    String owner,
    String organizationId, {
    int limit = 100,
    int offset = 0,
    required bool Function() current,
  }) => readSettlementStaffCandidatesV1(
    client: client,
    owner: owner,
    organizationId: organizationId,
    limit: limit,
    offset: offset,
    session: currentStaffSession,
    current: () => account == owner && current(),
  );

  @override
  Future<({String assignmentId})> assignEventStaff({
    required String owner,
    required String eventId,
    required String staffUserId,
    required bool Function() current,
  }) => executeAssignEventStaffV2(
    client: client,
    owner: owner,
    eventId: eventId,
    staffUserId: staffUserId,
    session: currentStaffSession,
    current: () => account == owner && current(),
  );

  @override
  Future<void> revokeEventStaff({
    required String owner,
    required String assignmentId,
    required bool Function() current,
  }) => executeRevokeEventStaff(
    client: client,
    owner: owner,
    assignmentId: assignmentId,
    session: currentStaffSession,
    current: () => account == owner && current(),
  );

  @override
  Future<void> signOut() => client.auth.signOut();

  Future<StaffScanSession?> currentStaffSession() async {
    final session = await client.auth.getSession();
    if (session == null) return null;
    return StaffScanSession(
      staffUserId: session.user.id,
      accessToken: session.accessToken,
    );
  }

  @override
  Future<AccountIdentity> accountIdentity(
    String owner,
    bool Function() current,
  ) => readAccountIdentity(
    client: client,
    owner: owner,
    current: () => account == owner && current(),
    session: currentStaffSession,
  );

  @override
  Future<List<OrganizationEventSummary>> organizationEventSummaries(
    String owner,
    String organizationId,
    bool Function() current,
  ) => readOrganizationEventSummaries(
    owner: owner,
    organizationId: organizationId,
    session: currentStaffSession,
    current: () => account == owner && current(),
    rpc: (name, params, token) =>
        pinnedV2DiscoveryRpc(client, name, params, token),
  );

  @override
  Future<List<OrganizationPerson>> organizationPeople(
    String owner,
    String organizationId,
    bool Function() current,
  ) => readOrganizationPeople(
    owner: owner,
    organizationId: organizationId,
    session: currentStaffSession,
    current: () => account == owner && current(),
    rpc: (name, params, token) =>
        pinnedV2DiscoveryRpc(client, name, params, token),
  );

  @override
  Future<List<StaffEvent>> events() async {
    final id = account;
    if (id == null) throw StateError('Session expired');
    final assignments = await client
        .from('event_staff')
        .select('id,event_id')
        .eq('staff_user_id', id)
        .isFilter('revoked_at', null);
    if (account != id) throw StateError('Session changed');
    final assignmentIds = {
      for (final row in assignments)
        row['event_id'] as String: row['id'] as String,
    };
    final ids = assignmentIds.keys.toList();
    if (ids.isEmpty) return [];
    final rows = await client
        .from('events')
        .select(
          'id,organization_id,title,starts_at,ends_at,state,offline_enabled,offline_upload_cutoff',
        )
        .inFilter('id', ids)
        .eq('policy_version', 1)
        .order('starts_at');
    if (account != id) throw StateError('Session changed');
    return rows
        .map(
          (row) =>
              StaffEvent.fromJson(row, assignmentId: assignmentIds[row['id']]),
        )
        .toList();
  }

  @override
  Future<List<Checkpoint>> checkpoints(String eventId) async {
    final id = account;
    if (id == null) throw StateError('Session expired');
    final allowed = await client.rpc(
      'can_access_assigned_event',
      params: {'eid': eventId},
    );
    if (allowed != true || account != id) throw StateError('Access revoked');
    final rows = await client
        .from('event_checkpoints')
        .select('id,label,direction,opens_at,closes_at')
        .eq('event_id', eventId)
        .order('sort_order');
    if (account != id) throw StateError('Session changed');
    return rows.map((row) => Checkpoint.fromJson(row)).toList();
  }
}

class StaffWorkspace extends StatefulWidget {
  const StaffWorkspace({
    super.key,
    required this.gateway,
    this.scanGateway,
    this.scannerPageBuilder,
    this.scannerSurfaceBuilder,
    this.openCameraSettings,
    this.onSessionChanged,
    this.appearance = ThemeMode.system,
    this.appearanceBusy = false,
    this.appearanceError,
    this.onAppearanceChanged,
    @visibleForTesting this.v2DiscoveryFactory,
  });

  final StaffGateway gateway;
  final StaffScanGateway? scanGateway;
  final Widget Function()? scannerPageBuilder;
  final ScannerSurfaceBuilder? scannerSurfaceBuilder;
  final Future<bool> Function()? openCameraSettings;
  final ValueChanged<bool>? onSessionChanged;
  final ThemeMode appearance;
  final bool appearanceBusy;
  final String? appearanceError;
  final ValueChanged<ThemeMode>? onAppearanceChanged;
  final V2Discovery Function(String owner, bool Function() current)?
  v2DiscoveryFactory;

  @override
  State<StaffWorkspace> createState() => _StaffWorkspaceState();
}

class _StaffWorkspaceState extends State<StaffWorkspace>
    with WidgetsBindingObserver {
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  StreamSubscription<String?>? _auth;
  StreamSubscription<String>? _recoveryAuth;
  String? _account;
  String? _recoveryPendingOwner;
  bool _recoveryBusy = false;
  String? _recoveryError;
  bool _emailPromotionPending = false;
  DashDestination _destination = DashDestination.home;
  String? _activeOrganizationId;
  String? _selectedOrganizationId;
  DateTime? _lastUpdated;

  // Legacy Policy-1 state
  List<StaffEvent> _events = [];
  bool _legacyLoadedOnce = false;
  StaffEvent? _selected;
  List<Checkpoint> _checkpoints = [];
  Checkpoint? _selectedCheckpoint;
  String? _errorTitle;
  String? _error;
  bool _busy = false;
  int _epoch = 0;
  int _accountEpoch = 0;
  Future<void>? _scanBindFuture;
  final _activationByOwner = <String, Future<InvitationCheck>>{};
  int? _activatingGeneration;
  bool _invitationsPending = true;
  bool _showInvitationRetry = false;
  int _identityEpoch = 0;
  int _dashAccountEpoch = 0;
  int _orgReadsEpoch = 0;
  AccountIdentity? _identity;
  DashAccountState? _dashAccount;
  bool _onboardingBusy = false;
  String? _onboardingError;
  String? _onboardingStatusMessage;
  bool _linkingGooglePendingSync = false;
  bool _identityLoading = false;
  bool _identityUnavailable = false;
  bool _refreshFailedOffline = false;

  // Same-account in-memory organization presentation reads (D01, D02, D05).
  // Never persisted to disk; wiped immediately on account change or sign-out.
  Map<String, List<OrganizationEventSummary>> _orgEventSummaries = const {};
  Set<String> _orgEventSummariesLoading = const {};
  Map<String, OrganizationReadException> _orgEventSummariesErrors = const {};
  Map<String, List<OrganizationPerson>> _orgPeople = const {};
  Set<String> _orgPeopleLoading = const {};
  Map<String, OrganizationReadException> _orgPeopleErrors = const {};
  Map<String, List<OrgPopulationPair>> _orgPopulation = const {};
  Map<String, List<ManagedStaffMember>> _orgManagedStaff = const {};
  Set<String> _orgManagedStaffLoading = const {};
  Map<String, ManagedEventPage> _orgManagedEvents = const {};

  // Policy-2 direct Events & Sync snapshot state
  List<V2AssignedEvent> _v2Events = [];
  Map<String, String> _v2OrganizationNames = const {};
  Map<String, String> _persistedOrganizationNames = const {};
  Map<String, String> _pendingOrganizationNames = const {};
  bool _v2Loading = false;
  bool _v2LoadedOnce = false;
  String? _v2Error;
  int _v2DiscoveryEpoch = 0;
  List<V2PreparationSummary> _v2Preparations = [];
  int _installationUnresolved = 0;

  // Legacy Policy-1 offline state
  OfflinePreparation? _offlinePreparation;
  OfflineCheckpoint? _offlineCheckpoint;
  OfflineQueueCounts _offlineCounts = const OfflineQueueCounts(0, 0, 0);
  List<OfflineClaim> _offlineRecords = [];
  List<OfflineSyncGroup> _offlineSyncGroups = [];
  String? _syncPreparationId;
  List<OfflinePreparationSummary> _preparations = [];
  int _preparationOffset = 0;
  String? _statusPreparationId;
  OfflinePreparationStatus? _preparationStatus;
  DialogRoute<bool>? _offlineConfirmationRoute;
  Route<String>? _scannerRoute;
  bool _scannerAwaitingSettings = false;
  bool _offlineMode = false;
  bool _foreground = true;
  bool _backgrounded = false;
  int _syncEpoch = 0;
  int _offlineOffset = 0;
  Timer? _offlineTimer;
  StreamSubscription<bool>? _rosterNetwork;
  final _rosterReconnect = RosterReconnectRevalidator();

  OfflineScanGateway? get _offlineGateway {
    final Object? gateway = widget.scanGateway;
    return gateway is OfflineScanGateway ? gateway : null;
  }

  bool get _supportsV2 =>
      (widget.v2DiscoveryFactory != null ||
          widget.gateway is SupabaseStaffGateway) &&
      widget.scanGateway is SupabaseStaffScanGateway;

  List<ScanRecord> _scanRecords = [];
  bool _scanStoreReady = false;
  bool _scanBusy = false;
  bool _hasUnresolvedScans = false;
  int _scanEpoch = 0;
  String? _scanStoreError;
  String? _scanMessage;

  Map<String, String> get _mergedOrganizationNames => {
    ..._persistedOrganizationNames,
    ..._v2OrganizationNames,
    ...?_identity?.organizationNames,
  };

  void _persistOrganizationNames(
    Map<String, String> names, {
    required String owner,
    required int generation,
  }) {
    if (names.isEmpty || !_validScanAccount(owner, generation)) return;
    _persistedOrganizationNames = {..._persistedOrganizationNames, ...names};
    final gateway = widget.scanGateway;
    if (_scanStoreReady && gateway is OrganizationNameCacheGateway) {
      (gateway as OrganizationNameCacheGateway).saveOrganizationNames(names);
    } else {
      _pendingOrganizationNames = {..._pendingOrganizationNames, ...names};
    }
  }

  int get _syncBadgeCount {
    var total = 0;
    for (final prep in _v2Preparations) {
      total += prep.counts.unresolved;
    }
    total += _offlineCounts.queued + _offlineCounts.blocked;
    final onlineUnresolved = _scanRecords
        .where(
          (r) =>
              r.status == ScanStatus.pending || r.status == ScanStatus.blocked,
        )
        .length;
    total += onlineUnresolved;
    if (onlineUnresolved == 0 && _hasUnresolvedScans) {
      total += 1;
    }
    return total;
  }

  List<DashOrgEntry> get _organizations {
    final extra = <String>{
      for (final e in _v2Events) e.organizationId,
      for (final p in _v2Preparations) p.saved.scope.organizationId,
      for (final e in _events)
        if (e.organizationId != null) e.organizationId!,
    };
    return buildDashOrganizations(
      identity: _identity,
      extraOrganizationIds: extra,
      organizationNames: _mergedOrganizationNames,
    );
  }

  List<OrganizationEventSummary> get _allUnassignedSummaries {
    final items = <OrganizationEventSummary>[];
    final seen = <String>{};
    for (final list in _orgEventSummaries.values) {
      for (final summary in list) {
        if (!summary.assigned && seen.add(summary.eventId)) {
          items.add(summary);
        }
      }
    }
    return items;
  }

  int get _queuedTotal {
    var total = _offlineCounts.queued;
    for (final prep in _v2Preparations) {
      total += prep.counts.queued;
    }
    return total;
  }

  int get _attemptedTotal {
    var total = 0;
    for (final prep in _v2Preparations) {
      total += prep.counts.attempted;
    }
    return total;
  }

  int get _unresolvedPrepCount {
    var count = 0;
    for (final prep in _v2Preparations) {
      if (prep.counts.unresolved > 0) count++;
    }
    if (_offlineCounts.queued > 0 || _offlineCounts.blocked > 0) count++;
    return count;
  }

  bool get _hasSameSessionContent =>
      _organizations.isNotEmpty ||
      _v2Events.isNotEmpty ||
      _v2Preparations.isNotEmpty ||
      _events.isNotEmpty;

  bool get _showOfflineStrip =>
      _offlineMode || (_refreshFailedOffline && _hasSameSessionContent);

  Set<String> get _terminalV2EventIds {
    final ids = <String>{
      for (final e in _v2Events)
        if (e.terminal) e.eventId,
    };
    final gateway = widget.scanGateway;
    if (gateway is SupabaseStaffScanGateway) {
      ids.addAll(gateway.fencedV2EventsForCurrentAccount());
    }
    return ids;
  }

  bool get _hasOfflineReadyEvent {
    if (_offlineMode) return true;
    final closedEvents = _terminalV2EventIds;
    final gateway = widget.scanGateway;
    return _v2Preparations.any((p) {
      if (!p.saved.canCapture || closedEvents.contains(p.saved.scope.eventId)) {
        return false;
      }
      if (gateway is SupabaseStaffScanGateway) {
        return gateway.isV2PreparationCapturePermitted(p.saved);
      }
      return true;
    });
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _account = widget.gateway.account;
    _auth = widget.gateway.authChanges.listen(_onAuth, onError: _onAuthError);
    final Object gateway = widget.gateway;
    if (gateway is DashAccountGateway) {
      _recoveryAuth = gateway.passwordRecoveryAccounts.listen(
        _onPasswordRecovery,
        onError: (Object _) {},
      );
    }
    _rosterNetwork = rosterConnectivity.listen((connected) {
      final preparation = _offlinePreparation;
      final gateway = widget.scanGateway;
      final owner = _account;
      final generation = _accountEpoch;
      final epoch = _syncEpoch;
      if (connected &&
          mounted &&
          _foreground &&
          _offlineMode &&
          owner != null &&
          preparation != null &&
          gateway is OfflineRosterMetadataGateway) {
        unawaited(
          _rosterReconnect.trigger(
            () => (gateway as OfflineRosterMetadataGateway)
                .revalidateOfflineRosterMetadata(
                  preparation.id,
                  () =>
                      _validScanAccount(owner, generation) &&
                      _foreground &&
                      _offlineMode &&
                      _offlinePreparation?.id == preparation.id &&
                      epoch == _syncEpoch,
                ),
          ),
        );
      }
    }, onError: (Object _) {});
    if (_account != null) {
      _scanBindFuture = _bindScanAccount(_account!);
      _refresh();
    }
  }

  void _onAuthError(Object error) {
    if (!mounted) return;
    if (_account == null) {
      final (title, message) = _describeSignInError(error);
      setState(() {
        _busy = false;
        _errorTitle = title;
        _error = message;
      });
      return;
    }
    _onAuth(null);
  }

  (String, String) _describeSignInError(Object error) {
    if (error is FormatException && error.message.isNotEmpty) {
      return ('Check your sign-in details', error.message);
    }
    if (error is AuthException && error.message.isNotEmpty) {
      final msg = error.message.toLowerCase();
      if (msg.contains('invalid student id') ||
          msg.contains('invalid login credentials')) {
        return (
          'Sign-in failed',
          'Invalid Student ID or password. Check your credentials and try again.',
        );
      }
      if (msg.contains('too many')) {
        return ('Too many attempts', error.message);
      }
    }
    if (error is StateError &&
        error.message.toLowerCase().contains('not configured')) {
      return ('Student ID sign-in unavailable', error.message);
    }
    final text = error.toString().toLowerCase();
    if (text.contains('hnu.edu.ph') ||
        text.contains('domain') ||
        text.contains('not authorized') ||
        text.contains('access_denied') ||
        text.contains('unverified') ||
        text.contains('restricted')) {
      return (
        'Use your @hnu.edu.ph account',
        'Sign in with your Student ID and password, or use Google with your '
            'linked and verified @hnu.edu.ph account.',
      );
    }
    if (text.contains('cancel') ||
        text.contains('dismiss') ||
        text.contains('abort')) {
      return (
        'Sign-in did not complete',
        'Sign-in was cancelled or interrupted before verification '
            'finished. Try again to continue.',
      );
    }
    if (text.contains('socketexception') ||
        text.contains('failed host lookup') ||
        text.contains('offline') ||
        text.contains('network') ||
        text.contains('connection')) {
      return (
        'No internet connection',
        'Connect to the internet to sign in and verify your HNU DASH account.',
      );
    }
    return (
      'Sign-in unavailable',
      'Google sign-in could not start. Check your connection and try again.',
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _foreground = true;
      final wasBackgrounded = _backgrounded;
      _backgrounded = false;
      if (widget.gateway.account != _account) {
        _onAuth(widget.gateway.account);
      } else if (_account != null) {
        if (_dashAccount?.onboardingStep == 'link_hnu_google' &&
            _linkingGooglePendingSync &&
            !_onboardingBusy) {
          unawaited(_verifyGoogleLink());
        } else if (wasBackgrounded) {
          if (!_offlineMode && !_scanBusy) _refresh();
          if (!_scanBusy) _refreshScanRecords(_account!);
        } else {
          if (widget.gateway is DashAccountGateway) {
            unawaited(_refreshDashAccount());
          }
          unawaited(_refreshIdentity());
        }
      }
      return;
    }
    _foreground = false;
    _identityEpoch++;
    if (state == AppLifecycleState.inactive) {
      _dismissOfflineConfirmation();
      setState(() {
        _identity = null;
        _identityLoading = false;
        _identityUnavailable = true;
      });
      return;
    }
    _backgrounded = true;
    _v2DiscoveryEpoch++;
    setState(() {
      _identity = null;
      _identityLoading = false;
      _identityUnavailable = true;
      _v2Loading = false;
    });
    if (!_scannerAwaitingSettings) {
      _syncEpoch++;
      _exitOffline();
    }
    setState(() => _preparationStatus = null);
  }

  void _clear() {
    _epoch++;
    _scanEpoch++;
    _accountEpoch++;
    _invitationsPending = true;
    _showInvitationRetry = false;
    _identityEpoch++;
    _dashAccountEpoch++;
    _orgReadsEpoch++;
    _v2DiscoveryEpoch++;
    _syncEpoch++;
    _offlineTimer?.cancel();
    _scannerAwaitingSettings = false;
    _dismissOfflineConfirmation();
    _dismissScannerRoute();
    setState(() {
      _destination = DashDestination.home;
      _activeOrganizationId = null;
      _selectedOrganizationId = null;
      _lastUpdated = null;
      _identity = null;
      _dashAccount = null;
      _recoveryPendingOwner = null;
      _recoveryBusy = false;
      _recoveryError = null;
      _emailPromotionPending = false;
      _onboardingBusy = false;
      _onboardingError = null;
      _onboardingStatusMessage = null;
      _linkingGooglePendingSync = false;
      _identityLoading = false;
      _identityUnavailable = false;
      _refreshFailedOffline = false;
      _orgEventSummaries = const {};
      _orgEventSummariesLoading = const {};
      _orgEventSummariesErrors = const {};
      _orgPeople = const {};
      _orgPeopleLoading = const {};
      _orgPeopleErrors = const {};
      _orgPopulation = const {};
      _orgManagedStaff = const {};
      _orgManagedStaffLoading = const {};
      _orgManagedEvents = const {};
      _events = [];
      _legacyLoadedOnce = false;
      _selected = null;
      _checkpoints = [];
      _selectedCheckpoint = null;
      _errorTitle = null;
      _error = null;
      _busy = false;
      _v2Events = [];
      _v2OrganizationNames = const {};
      _persistedOrganizationNames = const {};
      _pendingOrganizationNames = const {};
      _v2Loading = false;
      _v2LoadedOnce = false;
      _v2Error = null;
      _v2Preparations = [];
      _installationUnresolved = 0;
      _scanRecords = [];
      _scanStoreReady = false;
      _scanBusy = false;
      _hasUnresolvedScans = false;
      _scanStoreError = null;
      _scanMessage = null;
      _offlineMode = false;
      _offlinePreparation = null;
      _offlineCheckpoint = null;
      _offlineCounts = const OfflineQueueCounts(0, 0, 0);
      _offlineRecords = [];
      _offlineSyncGroups = [];
      _syncPreparationId = null;
      _preparations = [];
      _preparationOffset = 0;
      _statusPreparationId = null;
      _preparationStatus = null;
      _offlineOffset = 0;
    });
  }

  void _clearRosterMetadataOnAccountChange() {
    final scan = widget.scanGateway;
    if (scan is OfflineRosterMetadataGateway) {
      (scan as OfflineRosterMetadataGateway)
          .clearRosterMetadataForAccountChange();
    }
  }

  void _onAuth(String? id) {
    if (!mounted) return;
    if (id != _account) {
      _clearRosterMetadataOnAccountChange();
      _account = id;
      _clear();
      widget.onSessionChanged?.call(id != null);
      if (id != null) {
        _scanBindFuture = _bindScanAccount(id);
        _refresh();
      } else {
        _scanBindFuture = null;
        unawaited(widget.scanGateway?.close());
      }
    } else if (id == null) {
      _clearRosterMetadataOnAccountChange();
      _clear();
      _scanBindFuture = null;
      widget.onSessionChanged?.call(false);
      unawaited(widget.scanGateway?.close());
    } else if (!_activationByOwner.containsKey(id)) {
      if (widget.gateway is DashAccountGateway) {
        unawaited(_refreshDashAccount());
      }
      unawaited(_refreshIdentity());
    }
  }

  bool _valid(int version, String id) =>
      mounted &&
      version == _epoch &&
      _account == id &&
      widget.gateway.account == id;

  bool _validScan(int version, String id) =>
      mounted &&
      version == _scanEpoch &&
      _account == id &&
      widget.gateway.account == id;

  bool _validScanAccount(String id, int generation) =>
      mounted &&
      _accountEpoch == generation &&
      _account == id &&
      widget.gateway.account == id;

  Future<void> _bindScanAccount(String id) async {
    final gateway = widget.scanGateway;
    if (gateway == null) return;
    final version = ++_scanEpoch;
    setState(() {
      _scanRecords = [];
      _v2Preparations = [];
      _installationUnresolved = 0;
      _scanStoreReady = false;
      _scanStoreError = null;
      _scanMessage = null;
      _hasUnresolvedScans = false;
    });
    try {
      await gateway.close();
      if (!_validScan(version, id)) return;
      await gateway.openForAccount(id);
      if (!_validScan(version, id)) return;
      final records = await gateway.readRecent();
      final unresolved = await gateway.hasUnresolvedRecords();
      if (!_validScan(version, id)) return;
      // Flush any organization names buffered while opening or reading initial
      // records; no await occurs between this flush and _scanStoreReady = true.
      if (_pendingOrganizationNames.isNotEmpty &&
          gateway is OrganizationNameCacheGateway) {
        final pending = Map<String, String>.from(_pendingOrganizationNames);
        _pendingOrganizationNames = const {};
        (gateway as OrganizationNameCacheGateway).saveOrganizationNames(
          pending,
        );
      }
      final offline = _offlineGateway;
      final counts = offline?.offlineCounts();
      final offlineRecords = offline?.recentOffline();
      final syncGroups = offline?.offlineSyncGroups() ?? [];
      final preparations =
          offline?.preparations(offset: _preparationOffset) ?? [];
      final preparation = offline?.activePreparation;
      if (_v2Events.isNotEmpty && gateway is SupabaseStaffScanGateway) {
        await gateway.observeV2DiscoveryAsync(_v2Events);
        if (!_validScan(version, id)) return;
      }
      final v2Preps = gateway is SupabaseStaffScanGateway
          ? gateway.readV2Preparations()
          : const <V2PreparationSummary>[];
      final installUnresolved = gateway is SupabaseStaffScanGateway
          ? gateway.readInstallationUnresolved()
          : 0;
      final savedOrgNames = gateway is OrganizationNameCacheGateway
          ? (gateway as OrganizationNameCacheGateway).readOrganizationNames()
          : const <String, String>{};
      setState(() {
        _scanRecords = records;
        _hasUnresolvedScans = unresolved;
        _v2Preparations = v2Preps;
        _installationUnresolved = installUnresolved;
        _persistedOrganizationNames = {
          ..._persistedOrganizationNames,
          ...savedOrgNames,
        };
        _scanStoreReady = true;
        _offlineCounts = counts ?? const OfflineQueueCounts(0, 0, 0);
        _offlineRecords = offlineRecords ?? [];
        _offlineSyncGroups = syncGroups;
        _preparations = preparations;
        if (!preparations.any(
          (item) => item.preparation.id == _statusPreparationId,
        )) {
          _statusPreparationId = null;
          _preparationStatus = null;
        }
        if (!syncGroups.any((group) => group.id == _syncPreparationId)) {
          _syncPreparationId = null;
        }
        _offlineOffset = 0;
        _offlinePreparation = preparation;
      });
    } catch (error) {
      if (!_validScan(version, id)) return;
      setState(() {
        _scanStoreReady = false;
        _scanStoreError = error is EncryptedStoreException
            ? error.userMessage
            : 'Secure attendance storage could not be opened. Scanning is '
                  'disabled; existing records have been preserved.';
      });
    }
  }

  Future<void> _refreshScanRecords(String id) async {
    final gateway = widget.scanGateway;
    if (gateway == null || !_scanStoreReady) return;
    final version = ++_scanEpoch;
    try {
      final records = await gateway.readRecent();
      final unresolved = await gateway.hasUnresolvedRecords();
      if (!_validScan(version, id)) return;
      final offline = _offlineGateway;
      final counts = offline?.offlineCounts();
      final offlineRecords = offline?.recentOffline();
      final syncGroups = offline?.offlineSyncGroups() ?? [];
      final preparations =
          offline?.preparations(offset: _preparationOffset) ?? [];
      final preparation = offline?.activePreparation;
      if (_v2Events.isNotEmpty && gateway is SupabaseStaffScanGateway) {
        await gateway.observeV2DiscoveryAsync(_v2Events);
        if (!_validScan(version, id)) return;
      }
      final v2Preps = gateway is SupabaseStaffScanGateway
          ? gateway.readV2Preparations()
          : const <V2PreparationSummary>[];
      final installUnresolved = gateway is SupabaseStaffScanGateway
          ? gateway.readInstallationUnresolved()
          : 0;
      final savedOrgNames = gateway is OrganizationNameCacheGateway
          ? (gateway as OrganizationNameCacheGateway).readOrganizationNames()
          : const <String, String>{};
      setState(() {
        _scanRecords = records;
        _hasUnresolvedScans = unresolved;
        _v2Preparations = v2Preps;
        _installationUnresolved = installUnresolved;
        _persistedOrganizationNames = {
          ..._persistedOrganizationNames,
          ...savedOrgNames,
        };
        _offlineCounts = counts ?? const OfflineQueueCounts(0, 0, 0);
        _offlineRecords = offlineRecords ?? [];
        _offlineSyncGroups = syncGroups;
        _preparations = preparations;
        if (!preparations.any(
          (item) => item.preparation.id == _statusPreparationId,
        )) {
          _statusPreparationId = null;
          _preparationStatus = null;
        }
        if (!syncGroups.any((group) => group.id == _syncPreparationId)) {
          _syncPreparationId = null;
        }
        _offlineOffset = 0;
        _offlinePreparation = preparation;
        if (preparation == null) {
          _offlineMode = false;
          _offlineCheckpoint = null;
          _offlineTimer?.cancel();
        }
      });
    } catch (_) {
      if (!_validScan(version, id)) return;
      setState(() {
        _scanStoreError =
            'Local attendance records could not be read. Scanning is disabled.';
        _scanStoreReady = false;
        _scanRecords = [];
        _v2Preparations = [];
        _installationUnresolved = 0;
        _hasUnresolvedScans = true;
        _offlineMode = false;
        _offlinePreparation = null;
        _offlineCheckpoint = null;
        _offlineRecords = [];
        _offlineSyncGroups = [];
        _syncPreparationId = null;
        _preparations = [];
        _statusPreparationId = null;
        _preparationStatus = null;
        _offlineCounts = const OfflineQueueCounts(0, 0, 0);
        _offlineTimer?.cancel();
      });
    }
  }

  void _onPasswordRecovery(String userId) {
    if (!mounted) return;
    setState(() {
      _recoveryPendingOwner = userId;
      _recoveryBusy = false;
      _recoveryError = null;
    });
  }

  Future<void> _submitRecoveryPassword(String newPassword) async {
    final owner = _account;
    final Object gateway = widget.gateway;
    if (owner == null || gateway is! DashAccountGateway || _recoveryBusy) {
      return;
    }
    final generation = _accountEpoch;
    bool current() => _validScanAccount(owner, generation);
    setState(() {
      _recoveryBusy = true;
      _recoveryError = null;
    });
    try {
      await gateway.completePasswordRecovery(owner, newPassword, current);
      if (!current()) return;
      setState(() {
        _recoveryPendingOwner = null;
        _recoveryBusy = false;
        _recoveryError = null;
      });
      await _refreshDashAccount();
      if (!current()) return;
      if (_dashAccount?.onboardingStep != 'link_hnu_google') {
        unawaited(_refreshIdentity());
        unawaited(_refresh());
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Password updated. Other active sessions were signed out.',
            ),
          ),
        );
      }
    } catch (_) {
      if (!current()) return;
      setState(() {
        _recoveryBusy = false;
        _recoveryError =
            'Could not update your password. Choose a strong password with at '
            'least 12 characters and try again.';
      });
    }
  }

  Future<void> _refreshDashAccount({bool allowAutoPromote = true}) async {
    final owner = _account;
    final Object gateway = widget.gateway;
    if (owner == null || gateway is! DashAccountGateway) return;
    final epoch = ++_dashAccountEpoch;
    final generation = _accountEpoch;
    bool current() =>
        _foreground &&
        epoch == _dashAccountEpoch &&
        _validScanAccount(owner, generation);
    if (!current() || _offlineMode || _scanBusy) return;
    try {
      final state = await gateway.dashAccountState(owner, current);
      if (!current()) return;
      var promotionPending = false;
      String? promotionError;
      if (state != null &&
          state.hnuLinked &&
          state.verifiedHnuEmail != null &&
          gateway.needsEmailPromotion(state)) {
        if (allowAutoPromote) {
          try {
            await gateway.promoteVerifiedHnuEmail(owner, current);
            if (!current()) return;
            final refreshed = await gateway.dashAccountState(owner, current);
            if (!current()) return;
            setState(() {
              _dashAccount = refreshed;
              _emailPromotionPending = false;
              _onboardingError = null;
            });
            return;
          } catch (_) {
            if (!current()) return;
            promotionPending = true;
            promotionError =
                'Could not finish syncing your @hnu.edu.ph email. Tap Retry '
                'email sync to continue.';
          }
        } else {
          promotionPending = true;
        }
      }
      setState(() {
        _dashAccount = state;
        _emailPromotionPending = promotionPending;
        if (promotionError != null) {
          _onboardingError = promotionError;
        }
      });
    } catch (_) {
      // Keep prior state / fail closed to normal error banners without clearing SQLCipher.
    }
  }

  Future<void> _saveOnboardingPassword(String newPassword) async {
    final owner = _account;
    final Object gateway = widget.gateway;
    if (owner == null || gateway is! DashAccountGateway || _onboardingBusy) {
      return;
    }
    final generation = _accountEpoch;
    bool current() => _validScanAccount(owner, generation);
    setState(() {
      _onboardingBusy = true;
      _onboardingError = null;
      _onboardingStatusMessage = null;
    });
    try {
      final result = await gateway.rotateInitialPassword(
        owner,
        newPassword,
        current,
      );
      if (!current()) return;
      await _refreshDashAccount();
      if (!current()) return;
      setState(() {
        _onboardingBusy = false;
        _onboardingStatusMessage = result.requiresHnuGoogleLink
            ? 'Password updated. Next, link your verified @hnu.edu.ph Google account.'
            : 'Password updated.';
      });
      if (!result.requiresHnuGoogleLink) {
        unawaited(_refresh());
      }
    } catch (_) {
      if (!current()) return;
      setState(() {
        _onboardingBusy = false;
        _onboardingError =
            'Could not save your new password. Use at least 12 characters and '
            'choose a password different from your initial password.';
      });
    }
  }

  Future<void> _startGoogleLink() async {
    final owner = _account;
    final Object gateway = widget.gateway;
    if (owner == null || gateway is! DashAccountGateway || _onboardingBusy) {
      return;
    }
    setState(() {
      _onboardingBusy = true;
      _onboardingError = null;
      _onboardingStatusMessage = null;
      _linkingGooglePendingSync = true;
    });
    try {
      await gateway.startHnuGoogleLink();
      if (mounted && _account == owner) {
        setState(() {
          _onboardingBusy = false;
          _onboardingStatusMessage = 'Complete Google sign-in in your browser, then return here to finish linking.';
        });
      }
    } catch (_) {
      if (mounted && _account == owner) {
        setState(() {
          _onboardingBusy = false;
          _linkingGooglePendingSync = false;
          _onboardingError = 'Could not open Google account linking. Check your connection and try again.';
        });
      }
    }
  }

  Future<void> _verifyGoogleLink() async {
    final owner = _account;
    final Object gateway = widget.gateway;
    if (owner == null || gateway is! DashAccountGateway || _onboardingBusy) {
      return;
    }
    final generation = _accountEpoch;
    bool current() => _validScanAccount(owner, generation);
    setState(() {
      _onboardingBusy = true;
      _onboardingError = null;
      _onboardingStatusMessage = null;
    });
    try {
      final result = await gateway.syncHnuIdentityLink(owner, current);
      if (!current()) return;
      _linkingGooglePendingSync = false;
      String? errorMessage;
      String? statusMessage;
      var promotionPending = false;
      switch (result.status) {
        case 'linked':
          statusMessage = result.hnuEmail != null
              ? 'Linked ${result.hnuEmail}. Loading your workspace…'
              : 'Google account linked. Loading your workspace…';
          break;
        case 'email_promotion_failed':
          promotionPending = true;
          errorMessage =
              'Your @hnu.edu.ph Google account is linked, but DASH could not '
              'finish syncing your sign-in email. Tap Retry email sync below.';
          break;
        case 'non_hnu_google':
          errorMessage =
              'Only verified @hnu.edu.ph Google accounts can be linked. The '
              'selected account was unlinked — please try again with your HNU Google account.';
          break;
        case 'unverified_google_email':
          errorMessage =
              'That Google email is not verified. Verify it with HNU Google '
              'Workspace and try linking again.';
          break;
        case 'conflict':
          errorMessage =
              'That @hnu.edu.ph Google account is already linked to another '
              'DASH account. Contact your coordinator if this is unexpected.';
          break;
        case 'not_linked':
          statusMessage = 'No linked Google account was detected yet. Tap Link @hnu.edu.ph Google account to continue.';
          break;
        default:
          statusMessage =
              'Could not confirm the link right now. Please try again.';
      }
      await _refreshDashAccount(allowAutoPromote: !promotionPending);
      if (!current()) return;
      final effectivePending = promotionPending || _emailPromotionPending;
      setState(() {
        _onboardingBusy = false;
        _emailPromotionPending = effectivePending;
        _onboardingError =
            errorMessage ?? (effectivePending ? _onboardingError : null);
        _onboardingStatusMessage = effectivePending ? null : statusMessage;
      });
      if (result.status == 'linked' &&
          result.onboardingComplete &&
          !effectivePending) {
        unawaited(_refresh());
      }
    } catch (_) {
      if (!current()) return;
      setState(() {
        _onboardingBusy = false;
        _onboardingError = 'Could not verify your linked Google account. Check your connection and try again.';
      });
    }
  }

  Future<void> _refreshIdentity() async {
    final owner = _account;
    final Object gateway = widget.gateway;
    if (owner == null || gateway is! AccountIdentityGateway) return;
    final epoch = ++_identityEpoch;
    final generation = _accountEpoch;
    bool current() =>
        _foreground &&
        epoch == _identityEpoch &&
        _validScanAccount(owner, generation);
    final available = current() && !_offlineMode && !_scanBusy;
    setState(() {
      if (!available) _identity = null;
      _identityLoading = available;
      _identityUnavailable = !available;
    });
    if (!available) return;
    try {
      final identity = await gateway.accountIdentity(owner, current);
      if (!current()) return;
      _persistOrganizationNames(
        identity.organizationNames,
        owner: owner,
        generation: generation,
      );
      setState(() {
        _identity = identity;
        _identityLoading = false;
        _identityUnavailable = false;
      });
      if (_activeOrganizationId != null) {
        unawaited(_loadOrganizationReads(_activeOrganizationId!));
      } else if (widget.gateway is OrganizationReadsGateway) {
        for (final affiliation in identity.affiliations) {
          unawaited(_loadOrganizationSummaries(affiliation.organizationId));
        }
      }
    } catch (_) {
      if (!current()) return;
      setState(() {
        _identity = null;
        _identityLoading = false;
        _identityUnavailable = true;
      });
    }
  }

  Future<void> _loadOrganizationSummaries(String organizationId) async {
    final owner = _account;
    final Object gateway = widget.gateway;
    if (owner == null ||
        gateway is! OrganizationReadsGateway ||
        _offlineMode ||
        _scanBusy) {
      return;
    }
    final epoch = _orgReadsEpoch;
    final generation = _accountEpoch;
    bool current() =>
        _foreground &&
        epoch == _orgReadsEpoch &&
        _validScanAccount(owner, generation);

    setState(() {
      _orgEventSummariesLoading = {
        ..._orgEventSummariesLoading,
        organizationId,
      };
      final nextErrors = Map<String, OrganizationReadException>.from(
        _orgEventSummariesErrors,
      )..remove(organizationId);
      _orgEventSummariesErrors = nextErrors;
    });

    try {
      final items = await gateway.organizationEventSummaries(
        owner,
        organizationId,
        current,
      );
      if (!current()) return;
      setState(() {
        _orgEventSummaries = {..._orgEventSummaries, organizationId: items};
        _orgEventSummariesLoading = Set<String>.from(_orgEventSummariesLoading)
          ..remove(organizationId);
        _refreshFailedOffline = false;
      });
    } on OrganizationReadException catch (error) {
      if (!current()) return;
      setState(() {
        _orgEventSummariesLoading = Set<String>.from(_orgEventSummariesLoading)
          ..remove(organizationId);
        if (error.kind == OrganizationReadFailureKind.accessDenied) {
          final next = Map<String, List<OrganizationEventSummary>>.from(
            _orgEventSummaries,
          )..remove(organizationId);
          _orgEventSummaries = next;
        } else if (error.kind == OrganizationReadFailureKind.unavailable &&
            _orgEventSummaries.containsKey(organizationId)) {
          _refreshFailedOffline = true;
        }
        _orgEventSummariesErrors = {
          ..._orgEventSummariesErrors,
          organizationId: error,
        };
      });
    } catch (_) {
      if (!current()) return;
      setState(() {
        _orgEventSummariesLoading = Set<String>.from(_orgEventSummariesLoading)
          ..remove(organizationId);
        _orgEventSummariesErrors = {
          ..._orgEventSummariesErrors,
          organizationId: const OrganizationReadException(
            OrganizationReadFailureKind.unavailable,
            'Could not load organization events. Check your connection and retry.',
          ),
        };
        if (_orgEventSummaries.containsKey(organizationId)) {
          _refreshFailedOffline = true;
        }
      });
    }
  }

  Future<void> _loadOrganizationPeople(String organizationId) async {
    final owner = _account;
    final Object gateway = widget.gateway;
    if (owner == null ||
        gateway is! OrganizationReadsGateway ||
        _offlineMode ||
        _scanBusy) {
      return;
    }
    final epoch = _orgReadsEpoch;
    final generation = _accountEpoch;
    bool current() =>
        _foreground &&
        epoch == _orgReadsEpoch &&
        _validScanAccount(owner, generation);

    setState(() {
      _orgPeopleLoading = {..._orgPeopleLoading, organizationId};
      final nextErrors = Map<String, OrganizationReadException>.from(
        _orgPeopleErrors,
      )..remove(organizationId);
      _orgPeopleErrors = nextErrors;
    });

    try {
      final items = await gateway.organizationPeople(
        owner,
        organizationId,
        current,
      );
      if (!current()) return;
      setState(() {
        _orgPeople = {..._orgPeople, organizationId: items};
        _orgPeopleLoading = Set<String>.from(_orgPeopleLoading)
          ..remove(organizationId);
        _refreshFailedOffline = false;
      });
    } on OrganizationReadException catch (error) {
      if (!current()) return;
      setState(() {
        _orgPeopleLoading = Set<String>.from(_orgPeopleLoading)
          ..remove(organizationId);
        if (error.kind == OrganizationReadFailureKind.accessDenied) {
          final next = Map<String, List<OrganizationPerson>>.from(_orgPeople)
            ..remove(organizationId);
          _orgPeople = next;
        } else if (error.kind == OrganizationReadFailureKind.unavailable &&
            _orgPeople.containsKey(organizationId)) {
          _refreshFailedOffline = true;
        }
        _orgPeopleErrors = {..._orgPeopleErrors, organizationId: error};
      });
    } catch (_) {
      if (!current()) return;
      setState(() {
        _orgPeopleLoading = Set<String>.from(_orgPeopleLoading)
          ..remove(organizationId);
        _orgPeopleErrors = {
          ..._orgPeopleErrors,
          organizationId: const OrganizationReadException(
            OrganizationReadFailureKind.unavailable,
            'Could not load People directory. Check your connection and retry.',
          ),
        };
        if (_orgPeople.containsKey(organizationId)) {
          _refreshFailedOffline = true;
        }
      });
    }
  }

  Future<void> _loadHeadManagementReads(String organizationId) async {
    final owner = _account;
    final Object gateway = widget.gateway;
    if (owner == null ||
        gateway is! HeadEventManagementGateway ||
        _offlineMode ||
        _scanBusy) {
      return;
    }
    final isHead = _organizations.any(
      (org) => org.organizationId == organizationId && org.isHead,
    );
    if (!isHead) return;
    final epoch = _orgReadsEpoch;
    final generation = _accountEpoch;
    bool current() =>
        _foreground &&
        epoch == _orgReadsEpoch &&
        _validScanAccount(owner, generation);

    setState(() {
      _orgManagedStaffLoading = {..._orgManagedStaffLoading, organizationId};
    });

    await Future.wait([
      () async {
        try {
          final pop = await gateway.getOrganizationPopulation(
            owner,
            organizationId,
            current,
          );
          if (!current()) return;
          setState(() {
            _orgPopulation = {..._orgPopulation, organizationId: pop};
          });
        } catch (_) {}
      }(),
      () async {
        try {
          final staff = await gateway.listManagedStaff(
            owner,
            organizationId,
            current,
          );
          if (!current()) return;
          setState(() {
            _orgManagedStaff = {..._orgManagedStaff, organizationId: staff};
          });
        } catch (_) {
        } finally {
          if (current()) {
            setState(() {
              _orgManagedStaffLoading = Set<String>.from(
                _orgManagedStaffLoading,
              )..remove(organizationId);
            });
          }
        }
      }(),
      () async {
        try {
          final events = await gateway.listManagedEvents(
            owner,
            organizationId,
            current: current,
          );
          if (!current()) return;
          setState(() {
            _orgManagedEvents = {..._orgManagedEvents, organizationId: events};
          });
        } catch (_) {}
      }(),
    ]);
  }

  Future<void> _loadOrganizationReads(String organizationId) async {
    await Future.wait([
      _loadOrganizationSummaries(organizationId),
      _loadOrganizationPeople(organizationId),
      _loadHeadManagementReads(organizationId),
    ]);
  }

  void _openOrganization(String organizationId) {
    if (_busy || _scanBusy || _offlineMode) return;
    setState(() {
      _activeOrganizationId = organizationId;
      _selected = null;
    });
    unawaited(_loadOrganizationReads(organizationId));
  }

  void _openUnassignedSummary(OrganizationEventSummary summary) {
    if (_scanBusy) return;
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => UnassignedEventSummaryView(
          summary: summary,
          organizationName: organizationLabel(
            summary.organizationId,
            _mergedOrganizationNames,
          ),
          offline: _showOfflineStrip,
        ),
      ),
    );
  }

  Future<void> _refreshV2Discovery() async {
    final owner = _account;
    final gateway = widget.gateway;
    final discoveryFactory = widget.v2DiscoveryFactory;
    if (owner == null ||
        (discoveryFactory == null && gateway is! SupabaseStaffGateway) ||
        _offlineMode ||
        _scanBusy) {
      return;
    }
    final epoch = ++_v2DiscoveryEpoch;
    final generation = _accountEpoch;
    bool current() =>
        _foreground &&
        epoch == _v2DiscoveryEpoch &&
        _validScanAccount(owner, generation);

    // Retain existing _v2Events during background refresh instead of flashing
    // skeletons over loaded content.
    setState(() {
      _v2Loading = true;
      _v2Error = null;
    });

    var lease = V2ReconciliationLease.empty;
    final scanGateway = widget.scanGateway;
    try {
      // R6-F02: Ensure account SQLCipher binding completes and establishes any
      // required write-ahead uncertainty marker BEFORE dispatching initial
      // discovery RPCs.
      if (scanGateway is SupabaseStaffScanGateway) {
        if (!_scanStoreReady) {
          final pendingBind = _scanBindFuture;
          if (pendingBind != null) {
            await pendingBind;
            if (!current()) return;
          }
        }
        if (!_scanStoreReady) {
          // Storage binding failed or is unavailable; capture is already
          // disabled fail-closed — do not dispatch un-markered discovery.
          return;
        }
        final savedPreps = scanGateway.readV2Preparations();
        final capturableEventIds = <String>{
          for (final prep in savedPreps)
            if (prep.saved.canCapture) prep.saved.scope.eventId,
        };
        if (capturableEventIds.isNotEmpty) {
          lease = await scanGateway.beginV2Reconciliation(capturableEventIds);
          if (!current()) return;
        }
      }
      final discovery =
          discoveryFactory?.call(owner, current) ??
          V2Discovery(
            owner: owner,
            available: current,
            session: (gateway as SupabaseStaffGateway).currentStaffSession,
            organizationClient: gateway.client,
            rpc: (name, parameters, token) =>
                pinnedV2DiscoveryRpc(gateway.client, name, parameters, token),
          );
      final events = await discovery.list(current);
      if (!current()) return;
      List<V2PreparationSummary>? fencedPreps;
      if (_scanStoreReady && scanGateway is SupabaseStaffScanGateway) {
        try {
          await scanGateway.observeV2DiscoveryAsync(events, lease: lease);
          if (!current()) return;
          fencedPreps = scanGateway.readV2Preparations();
        } catch (_) {
          // Non-fatal: shared durable/in-memory fence still enforces closure.
        }
      }
      setState(() {
        _v2Events = events;
        if (fencedPreps != null) {
          _v2Preparations = fencedPreps;
        }
        _v2LoadedOnce = true;
        _refreshFailedOffline = false;
        _lastUpdated = DateTime.now().toUtc();
      });
      final names = await discovery.labels(
        events.map((e) => e.organizationId).toSet(),
        current,
      );
      if (current() && names.isNotEmpty) {
        _persistOrganizationNames(names, owner: owner, generation: generation);
        setState(() {
          _v2OrganizationNames = {..._v2OrganizationNames, ...names};
        });
      }
    } catch (_) {
      if (current() &&
          lease.isNotEmpty &&
          _scanStoreReady &&
          scanGateway is SupabaseStaffScanGateway) {
        await scanGateway.rollbackV2Reconciliation(lease);
        lease = V2ReconciliationLease.empty;
      }
      if (!current()) return;
      setState(() {
        _v2Error = 'Couldn\'t refresh your assigned events. Check your connection and try again.';
        if (_hasSameSessionContent) _refreshFailedOffline = true;
      });
    } finally {
      // R8-F02 / R8-F01: Retire any remaining un-reconciled or cancelled lease
      // ownership without erasing durable uncertainty.
      if (lease.isNotEmpty && scanGateway is SupabaseStaffScanGateway) {
        await scanGateway.cancelV2Reconciliation(lease);
      }
      if (current()) setState(() => _v2Loading = false);
    }
  }

  Future<void> _refresh() async {
    final id = _account;
    if (id == null || _offlineMode || _scanBusy) return;
    final Object gateway = widget.gateway;
    if (gateway is InvitationGateway && _invitationsPending) {
      final generation = _accountEpoch;
      bool current() => _validScanAccount(id, generation);
      if (!current() || !_foreground || _activatingGeneration == generation) {
        return;
      }
      _activatingGeneration = generation;
      ++_epoch;
      setState(() => _busy = true);
      // A returning account must wait for its previous generation to drain.
      final previous = _activationByOwner[id];
      Future<InvitationCheck> activate() async {
        if (previous != null) await previous;
        if (!current() || !_foreground) return InvitationCheck.retryLater;
        try {
          return await gateway.activateInvitations(
            id,
            () => current() && _foreground,
          );
        } catch (_) {
          return InvitationCheck.retryLater;
        }
      }

      final operation = _activationByOwner[id] = activate();
      final result = await operation;
      if (_activationByOwner[id] == operation) _activationByOwner.remove(id);
      if (!current()) return;
      _activatingGeneration = null;
      setState(() {
        _busy = false;
        _invitationsPending = result == InvitationCheck.retryLater;
        _showInvitationRetry = _invitationsPending;
      });
      if (!_foreground || _offlineMode || _scanBusy) return;
    }
    if (gateway is DashAccountGateway) {
      await _refreshDashAccount();
      if (!_validScanAccount(id, _accountEpoch) ||
          !_foreground ||
          _offlineMode ||
          _scanBusy) {
        return;
      }
      final accountState = _dashAccount;
      if (accountState != null &&
          (accountState.needsOnboarding || !accountState.isOfficer)) {
        return;
      }
    }
    unawaited(_refreshIdentity());
    if (_supportsV2) {
      unawaited(_refreshV2Discovery());
    }
    final version = ++_epoch;
    // Retain existing _events while refreshing on the same account.
    setState(() {
      _selected = null;
      _checkpoints = [];
      _selectedCheckpoint = null;
      _busy = true;
      _error = null;
    });
    try {
      final items = await widget.gateway.events();
      if (!_valid(version, id)) return;
      final prepared = _offlinePreparation;
      if (prepared != null &&
          !items.any(
            (event) =>
                event.id == prepared.eventId &&
                event.assignmentId == prepared.assignmentId &&
                event.state == 'OPEN' &&
                event.offlineEnabled &&
                event.uploadCutoff == prepared.cutoff,
          )) {
        _invalidateOffline();
      }
      setState(() {
        _events = items;
        _legacyLoadedOnce = true;
        _refreshFailedOffline = false;
        _lastUpdated = DateTime.now().toUtc();
        _busy = false;
      });
    } catch (_) {
      if (!_valid(version, id)) return;
      setState(() {
        _busy = false;
        _error = 'Couldn\'t load your events. Check your internet connection and try again.';
        if (_hasSameSessionContent) _refreshFailedOffline = true;
      });
    }
  }

  Future<void> _open(StaffEvent event) async {
    final id = _account;
    if (id == null || _offlineMode || _scanBusy) return;
    final version = ++_epoch;
    setState(() {
      _selected = event;
      _checkpoints = [];
      _selectedCheckpoint = null;
      _error = null;
      _busy = true;
    });
    try {
      final items = await widget.gateway.checkpoints(event.id);
      if (!_valid(version, id)) return;
      setState(() {
        _checkpoints = items;
        _busy = false;
      });
    } catch (_) {
      if (!_valid(version, id)) return;
      if (_offlinePreparation?.eventId == event.id) _invalidateOffline();
      setState(() {
        _events = [];
        _selected = null;
        _checkpoints = [];
        _selectedCheckpoint = null;
        _busy = false;
        _error = 'Your access to this event needs to be updated. Refresh your events or contact your organization Head.';
      });
    }
  }

  Future<void> _startScan() async {
    final event = _selected;
    final checkpoint = _selectedCheckpoint;
    final account = _account;
    final scanGateway = widget.scanGateway;
    final generation = _accountEpoch;
    if (event == null ||
        checkpoint == null ||
        account == null ||
        scanGateway == null ||
        event.state != 'OPEN' ||
        _offlineMode ||
        !_scanStoreReady ||
        _scanBusy ||
        _hasUnresolvedScans) {
      return;
    }

    final scannerRoute = MaterialPageRoute<String>(
      builder: (_) =>
          widget.scannerPageBuilder?.call() ??
          StudentQrScannerPage(
            contextTitle: event.title,
            contextSubtitle: '${checkpoint.label} (${checkpoint.direction})',
            onAwaitingSettingsChanged: (awaiting) {
              _scannerAwaitingSettings = awaiting;
            },
          ),
    );
    _scannerRoute = scannerRoute;
    String? rawStudentId;
    try {
      rawStudentId = await Navigator.of(context).push<String>(scannerRoute);
    } finally {
      _scannerAwaitingSettings = false;
      if (identical(_scannerRoute, scannerRoute)) {
        _scannerRoute = null;
      }
    }
    final studentId = rawStudentId;
    if (studentId == null ||
        !mounted ||
        !_validScanAccount(account, generation) ||
        !isApprovedDevelopmentStudentId(studentId)) {
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Confirm attendance scan'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            DashSummaryBox(
              children: [
                DashKeyValueRow(
                  label: 'Student ID',
                  value: maskStudentId(studentId),
                  highlight: true,
                ),
                DashKeyValueRow(label: 'Event', value: event.title),
                DashKeyValueRow(
                  label: 'Checkpoint',
                  value: '${checkpoint.label} (${checkpoint.direction})',
                ),
              ],
            ),
            const SizedBox(height: DashSpace.md),
            Text(
              'Save and submit this scan online. Attendance is not finalized.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Confirm scan'),
          ),
        ],
      ),
    );
    if (confirmed != true ||
        !mounted ||
        !_validScanAccount(account, generation) ||
        canonicalStudentId(studentId) == null) {
      return;
    }

    setState(() {
      _scanBusy = true;
      _scanMessage = null;
    });
    try {
      final result = await scanGateway.capture(
        eventId: event.id,
        checkpointId: checkpoint.id,
        studentId: studentId,
      );
      if (!mounted || !_validScanAccount(account, generation)) return;
      setState(() {
        _scanBusy = false;
        _scanMessage = result.message;
      });
      await _refreshScanRecords(account);
    } catch (_) {
      if (!mounted || !_validScanAccount(account, generation)) return;
      setState(() {
        _scanBusy = false;
        _scanMessage =
            'The attempt could not be saved securely. No Backend receipt is '
            'confirmed; do not scan again until storage is checked.';
      });
      await _refreshScanRecords(account);
    }
  }

  Future<void> _retryScan(ScanRecord record) async {
    final account = _account;
    final scanGateway = widget.scanGateway;
    final generation = _accountEpoch;
    if (account == null ||
        scanGateway == null ||
        record.status != ScanStatus.pending ||
        _offlineMode ||
        _scanBusy ||
        !_scanStoreReady) {
      return;
    }
    setState(() {
      _scanBusy = true;
      _scanMessage = null;
    });
    try {
      final result = await scanGateway.retry(record.scanId);
      if (!mounted || !_validScanAccount(account, generation)) return;
      setState(() {
        _scanBusy = false;
        _scanMessage = result.message;
      });
      await _refreshScanRecords(account);
    } catch (_) {
      if (!mounted || !_validScanAccount(account, generation)) return;
      setState(() {
        _scanBusy = false;
        _scanMessage =
            'The same pending attempt could not be retried. No new scan was '
            'created.';
      });
      await _refreshScanRecords(account);
    }
  }

  void _invalidateOffline() {
    _dismissOfflineConfirmation();
    _dismissScannerRoute();
    _offlineGateway?.invalidateOffline();
    _offlineTimer?.cancel();
    setState(() {
      _offlineMode = false;
      _offlinePreparation = null;
      _offlineCheckpoint = null;
    });
  }

  Future<void> _prepareOffline() async {
    final gateway = _offlineGateway;
    final event = _selected;
    final account = _account;
    final generation = _accountEpoch;
    if (gateway == null ||
        event == null ||
        account == null ||
        !_foreground ||
        event.assignmentId == null ||
        event.uploadCutoff == null ||
        event.state != 'OPEN' ||
        !event.offlineEnabled ||
        _busy ||
        _scanBusy ||
        !_scanStoreReady ||
        _hasUnresolvedScans ||
        _checkpoints.isEmpty) {
      return;
    }
    final checkpoints = _checkpoints
        .map(
          (c) => OfflineCheckpoint(c.id, c.label, c.direction, c.start, c.end),
        )
        .toList();
    setState(() {
      _scanBusy = true;
      _scanMessage = null;
    });
    try {
      final message = await gateway.prepareOffline(
        eventId: event.id,
        assignmentId: event.assignmentId!,
        title: event.title,
        starts: event.start,
        ends: event.end,
        cutoff: event.uploadCutoff!,
        checkpoints: checkpoints,
      );
      if (!_validScanAccount(account, generation)) return;
      setState(() => _scanMessage = message);
      await _refreshScanRecords(account);
    } catch (_) {
      if (!_validScanAccount(account, generation)) return;
      setState(() {
        _scanMessage =
            'Offline preparation could not be verified. Existing evidence is '
            'retained.';
      });
    } finally {
      if (_validScanAccount(account, generation)) {
        setState(() => _scanBusy = false);
      }
    }
  }

  Future<void> _enterOffline() async {
    final gateway = _offlineGateway;
    final account = _account;
    final generation = _accountEpoch;
    final epoch = _syncEpoch;
    if (gateway == null ||
        account == null ||
        !_foreground ||
        !_scanStoreReady ||
        _scanBusy ||
        _busy ||
        _hasUnresolvedScans) {
      return;
    }
    try {
      final preparation = gateway.activePreparation;
      if (preparation == null) {
        setState(() {
          _offlinePreparation = null;
          _scanMessage =
              'No valid offline time anchor. Reconnect and prepare again.';
        });
        return;
      }
      setState(() => _scanBusy = true);
      final resumed = await gateway.resumeOffline(
        preparation.id,
        () =>
            _foreground &&
            epoch == _syncEpoch &&
            _validScanAccount(account, generation),
      );
      if (!_validScanAccount(account, generation)) return;
      if (!resumed || !_foreground || epoch != _syncEpoch) {
        setState(
          () => _scanMessage =
              'Online preparation status could not authorize resuming capture.',
        );
        await _refreshScanRecords(account);
        return;
      }
      setState(() {
        _offlinePreparation = preparation;
        _offlineMode = true;
        _offlineCheckpoint = null;
        _scanMessage = null;
      });
      _offlineTimer?.cancel();
      _offlineTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted || !_offlineMode) return;
        try {
          if (gateway.activePreparation == null) {
            _invalidateOffline();
            setState(() {
              _scanMessage =
                  'Offline capture context expired or became unsafe. Reconnect '
                  'and prepare again. Saved claims are retained.';
            });
          } else {
            setState(() {});
          }
        } catch (_) {
          _invalidateOffline();
        }
      });
    } catch (_) {
      if (!_validScanAccount(account, generation)) return;
      setState(() {
        _scanMessage =
            'Offline capture is unavailable. Check secure storage and sign-in.';
      });
    } finally {
      if (_validScanAccount(account, generation)) {
        setState(() => _scanBusy = false);
      }
    }
  }

  void _dismissScannerRoute() {
    final route = _scannerRoute;
    _scannerRoute = null;
    if (route != null && route.isActive) {
      route.navigator?.removeRoute(route);
    }
  }

  void _dismissOfflineConfirmation() {
    _rosterReconnect.cancelQueued();
    final confirmation = _offlineConfirmationRoute;
    _offlineConfirmationRoute = null;
    if (confirmation != null && confirmation.isActive) {
      confirmation.navigator?.removeRoute(confirmation);
    }
  }

  void _exitOffline() {
    _dismissOfflineConfirmation();
    _dismissScannerRoute();
    _offlineGateway?.suspendOffline();
    _offlineTimer?.cancel();
    setState(() {
      _offlineMode = false;
      _offlineCheckpoint = null;
    });
  }

  bool get _canCaptureOffline {
    final preparation = _offlinePreparation;
    final checkpoint = _offlineCheckpoint;
    final gateway = _offlineGateway;
    if (!_offlineMode ||
        !_foreground ||
        !_scanStoreReady ||
        _scanBusy ||
        _hasUnresolvedScans ||
        preparation == null ||
        checkpoint == null ||
        gateway == null) {
      return false;
    }
    try {
      return gateway.canCaptureOffline(preparation.id, checkpoint.id);
    } catch (_) {
      return false;
    }
  }

  Future<void> _startOfflineCapture() async {
    final preparation = _offlinePreparation;
    final checkpoint = _offlineCheckpoint;
    final account = _account;
    final gateway = _offlineGateway;
    final generation = _accountEpoch;
    final epoch = _syncEpoch;
    if (!_canCaptureOffline ||
        preparation == null ||
        checkpoint == null ||
        account == null ||
        gateway == null) {
      return;
    }
    setState(() {
      _scanBusy = true;
      _scanMessage = null;
    });
    bool valid() =>
        _validScanAccount(account, generation) &&
        _foreground &&
        epoch == _syncEpoch &&
        _offlineMode &&
        _offlinePreparation?.id == preparation.id &&
        _offlineCheckpoint?.id == checkpoint.id;
    try {
      final scannerRoute = MaterialPageRoute<String>(
        builder: (_) =>
            widget.scannerPageBuilder?.call() ??
            StudentQrScannerPage(
              scannerBuilder: widget.scannerSurfaceBuilder,
              openSettings:
                  widget.openCameraSettings ??
                  StudentQrScannerPage.defaultOpenSettings,
              contextTitle: preparation.title,
              contextSubtitle:
                  '${checkpoint.label} (${checkpoint.direction}) · Offline',
              onAwaitingSettingsChanged: (awaiting) {
                _scannerAwaitingSettings = awaiting;
              },
            ),
      );
      _scannerRoute = scannerRoute;
      String? rawStudentId;
      try {
        rawStudentId = await Navigator.of(context).push<String>(scannerRoute);
      } finally {
        _scannerAwaitingSettings = false;
        if (identical(_scannerRoute, scannerRoute)) {
          _scannerRoute = null;
        }
      }
      final studentId = rawStudentId;
      if (studentId == null ||
          !mounted ||
          !valid() ||
          !isApprovedDevelopmentStudentId(studentId)) {
        return;
      }
      final rosterStudent = gateway is OfflineRosterMetadataGateway
          ? await (gateway as OfflineRosterMetadataGateway)
                .lookupOfflineRosterStudent(preparation.id, studentId)
          : null;
      if (!mounted || !valid()) return;
      final confirmation = DialogRoute<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Confirm offline scan'),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              DashSummaryBox(
                children: [
                  RosterIdentityVisibility(
                    lease: rosterStudent?.displayLease,
                    builder: (visible) => Column(
                      children: [
                        if (visible && rosterStudent != null) ...[
                          DashKeyValueRow(
                            label: 'Student',
                            value: rosterStudent.fullName,
                            highlight: true,
                          ),
                          DashKeyValueRow(
                            label: 'Year level',
                            value: rosterStudent.yearLevelLabel,
                          ),
                        ] else
                          const DashKeyValueRow(
                            label: 'Student details',
                            value: 'Student details unavailable',
                          ),
                      ],
                    ),
                  ),
                  DashKeyValueRow(
                    label: 'Student ID',
                    value: maskStudentId(studentId),
                    highlight: rosterStudent == null,
                  ),
                  DashKeyValueRow(label: 'Event', value: preparation.title),
                  DashKeyValueRow(
                    label: 'Checkpoint',
                    value: '${checkpoint.label} (${checkpoint.direction})',
                  ),
                ],
              ),
              const SizedBox(height: DashSpace.md),
              Text(
                'Saved on this device. Your organization Head will finalize '
                'attendance after you upload.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Save scan'),
            ),
          ],
        ),
      );
      _offlineConfirmationRoute = confirmation;
      final confirmed = await Navigator.of(
        context,
        rootNavigator: true,
      ).push(confirmation);
      if (identical(_offlineConfirmationRoute, confirmation)) {
        _offlineConfirmationRoute = null;
      }
      if (confirmed != true || !valid()) return;
      gateway.captureOffline(
        preparationId: preparation.id,
        checkpointId: checkpoint.id,
        studentId: studentId,
      );
      if (!_validScanAccount(account, generation)) return;
      setState(() {
        _scanMessage =
            'Scan saved on this device. Upload when you\'re back online.';
      });
      await _refreshScanRecords(account);
    } on OfflineCaptureException catch (error) {
      if (!_validScanAccount(account, generation)) return;
      setState(() => _scanMessage = error.message);
    } catch (_) {
      if (!_validScanAccount(account, generation)) return;
      setState(() {
        _scanMessage =
            'The offline claim could not be saved securely. Existing evidence '
            'is retained; reload before retrying.';
      });
      await _refreshScanRecords(account);
    } finally {
      if (_validScanAccount(account, generation)) {
        setState(() => _scanBusy = false);
      }
    }
  }

  OfflinePreparationSummary? get _selectedPreparation {
    for (final summary in _preparations) {
      if (summary.preparation.id == _statusPreparationId) return summary;
    }
    return null;
  }

  void _pagePreparations(int offset) {
    try {
      final items = _offlineGateway!.preparations(offset: offset);
      if (items.isEmpty && offset != 0) return;
      setState(() {
        _preparations = items;
        _preparationOffset = offset;
        _statusPreparationId = null;
        _preparationStatus = null;
      });
    } catch (_) {
      setState(() => _scanMessage = 'Could not read local preparations.');
    }
  }

  Future<void> _checkPreparationStatus() async {
    final gateway = _offlineGateway;
    final account = _account;
    final id = _statusPreparationId;
    final generation = _accountEpoch;
    final epoch = _syncEpoch;
    if (gateway == null ||
        account == null ||
        id == null ||
        !_foreground ||
        _scanBusy) {
      return;
    }
    if (_offlinePreparation?.id == id) _exitOffline();
    setState(() {
      _scanBusy = true;
      _preparationStatus = null;
      _scanMessage = null;
    });
    bool valid() =>
        _validScanAccount(account, generation) &&
        _foreground &&
        epoch == _syncEpoch &&
        _statusPreparationId == id;
    try {
      final status = await gateway.preparationStatus(id, valid);
      if (!valid()) return;
      await _refreshScanRecords(account);
      if (!valid()) return;
      setState(() => _preparationStatus = status);
    } catch (_) {
      if (valid()) {
        setState(
          () => _scanMessage =
              'Server status unavailable. Local evidence is retained.',
        );
      }
    } finally {
      if (_validScanAccount(account, generation)) {
        setState(() => _scanBusy = false);
      }
    }
  }

  bool get _mayComplete {
    final item = _selectedPreparation;
    final status = _preparationStatus;
    if (item == null || !item.drained || item.accounting != null) return false;
    if (item.intent != null) return item.intent == item.counts.submitted;
    return status != null &&
        status.preparationId == item.preparation.id &&
        status.canComplete &&
        status.uploaded == item.counts.submitted;
  }

  Future<void> _completeSelectedPreparation() async {
    final gateway = _offlineGateway;
    final item = _selectedPreparation;
    final account = _account;
    final generation = _accountEpoch;
    final epoch = _syncEpoch;
    if (gateway == null ||
        item == null ||
        account == null ||
        !_foreground ||
        _scanBusy ||
        !_mayComplete) {
      return;
    }
    final id = item.preparation.id;
    final count = item.intent ?? item.counts.submitted;
    if (_offlinePreparation?.id == id) _exitOffline();
    setState(() => _scanBusy = true);
    bool valid() =>
        _validScanAccount(account, generation) &&
        _foreground &&
        epoch == _syncEpoch &&
        _statusPreparationId == id;
    try {
      final confirmation = DialogRoute<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Finish uploading for this event?'),
          scrollable: true,
          content: Text(
            '${item.preparation.title}\n\n'
            'Uploaded scans: $count\n'
            'Finishing stops further scanning for this event on your device. '
            'Your organization Head will still review and finalize attendance.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Finish & submit count'),
            ),
          ],
        ),
      );
      _offlineConfirmationRoute = confirmation;
      final confirmed = await Navigator.of(
        context,
        rootNavigator: true,
      ).push(confirmation);
      if (identical(_offlineConfirmationRoute, confirmation)) {
        _offlineConfirmationRoute = null;
      }
      if (confirmed != true || !valid()) return;
      setState(() => _preparationStatus = null);
      final message = await gateway.completePreparation(id, count, valid);
      if (!valid()) return;
      setState(() => _scanMessage = message);
      await _refreshScanRecords(account);
    } catch (_) {
      if (valid()) {
        setState(
          () =>
              _scanMessage = 'Completion not confirmed. Reload local evidence.',
        );
      }
    } finally {
      if (_validScanAccount(account, generation)) {
        setState(() => _scanBusy = false);
      }
    }
  }

  Future<void> _syncOffline() async {
    final gateway = _offlineGateway;
    final account = _account;
    final generation = _accountEpoch;
    final syncEpoch = _syncEpoch;
    final preparationId = _syncPreparationId;
    if (gateway == null ||
        preparationId == null ||
        !_offlineSyncGroups.any((group) => group.id == preparationId) ||
        account == null ||
        !_foreground ||
        !_scanStoreReady ||
        _scanBusy ||
        _offlineCounts.queued == 0) {
      return;
    }
    setState(() {
      _scanBusy = true;
      _scanMessage = null;
    });
    try {
      setState(() => _preparationStatus = null);
      final message = await gateway.syncOffline(
        (counts) {
          if (!_validScanAccount(account, generation)) return;
          setState(() => _offlineCounts = counts);
        },
        preparationId: preparationId,
        shouldContinue: () =>
            _foreground &&
            _syncEpoch == syncEpoch &&
            _validScanAccount(account, generation),
      );
      if (!_validScanAccount(account, generation)) return;
      setState(() => _scanMessage = message);
      await _refreshScanRecords(account);
    } catch (_) {
      if (!_validScanAccount(account, generation)) return;
      setState(() {
        _scanMessage =
            'Sync interrupted. No unconfirmed claim was removed. Reload and '
            'retry explicitly.';
      });
      await _refreshScanRecords(account);
    } finally {
      if (_validScanAccount(account, generation)) {
        setState(() => _scanBusy = false);
      }
    }
  }

  int get _offlineTotal =>
      _offlineCounts.queued + _offlineCounts.submitted + _offlineCounts.blocked;

  void _pageOfflineRecords(int offset) {
    if (_scanBusy || offset < 0 || offset >= _offlineTotal) return;
    try {
      final records = _offlineGateway!.recentOffline(offset: offset);
      setState(() {
        _offlineRecords = records;
        _offlineOffset = offset;
      });
    } catch (_) {
      setState(() {
        _scanMessage = 'Offline evidence could not be reloaded securely.';
      });
    }
  }

  Future<void> _openV2Assignments({
    String? organizationId,
    V2AssignedEvent? initialEvent,
    String? initialPreparationId,
    bool autoResumeCapture = false,
    bool focusedMode = false,
  }) async {
    final account = _account;
    final gateway = widget.gateway;
    final scanGateway = widget.scanGateway;
    final generation = _accountEpoch;
    if (account == null ||
        gateway is! SupabaseStaffGateway ||
        scanGateway is! SupabaseStaffScanGateway ||
        !_scanStoreReady ||
        _scanBusy ||
        _offlineMode ||
        !_foreground ||
        gateway.account != account) {
      return;
    }
    // Fence any pending legacy or discovery continuation before leasing store.
    _epoch++;
    _v2DiscoveryEpoch++;
    setState(() {
      _busy = false;
      _v2Loading = false;
      _scanBusy = true;
      _scanMessage = null;
    });
    var uncertainExit = false;
    try {
      bool foreground() => mounted && _foreground;
      final controller = scanGateway.openV2Workspace(
        foreground,
        initialTerminalEvents: _terminalV2EventIds,
      );
      try {
        final discovery = V2Discovery(
          owner: account,
          available: () => controller.accountAvailable && _foreground,
          session: gateway.currentStaffSession,
          organizationClient: gateway.client,
          rpc: (name, parameters, token) =>
              pinnedV2DiscoveryRpc(gateway.client, name, parameters, token),
        );
        final effectiveAutoResume =
            autoResumeCapture &&
            (initialPreparationId == null ||
                !_v2Preparations.any(
                  (p) =>
                      p.saved.preparation.id == initialPreparationId &&
                      (_terminalV2EventIds.contains(p.saved.scope.eventId) ||
                          !scanGateway.isV2PreparationCapturePermitted(
                            p.saved,
                          )),
                ));
        uncertainExit =
            await Navigator.of(context).push<bool>(
              MaterialPageRoute(
                builder: (_) => EntryV2Workspace(
                  controller: controller,
                  discovery: discovery,
                  accountChanges: gateway.authChanges,
                  organizationId: organizationId,
                  initialEvent: initialEvent,
                  initialPreparationId: initialPreparationId,
                  initialOrganizationNames: _mergedOrganizationNames,
                  autoResumeCapture: effectiveAutoResume,
                  focusedMode: focusedMode,
                ),
              ),
            ) ==
            true;
      } finally {
        scanGateway.releaseV2Workspace(controller);
      }
    } catch (_) {
      if (_validScanAccount(account, generation)) {
        setState(() {
          _scanMessage =
              'Event attendance couldn\'t be opened. Your saved scans are still '
              'safe on this device.';
        });
      }
    } finally {
      if (_validScanAccount(account, generation)) {
        setState(() => _scanBusy = false);
        await _refreshScanRecords(account);
        if (uncertainExit && _validScanAccount(account, generation)) {
          setState(() {
            _scanMessage =
                'Your last upload may still be finishing. Open Uploads to '
                'check status or retry — your saved scans are still safe on '
                'this device.';
          });
        }
      }
    }
  }

  Future<void> _signIn() async {
    setState(() {
      _busy = true;
      _errorTitle = null;
      _error = null;
    });
    try {
      await widget.gateway.signIn();
    } catch (error) {
      if (mounted) {
        final (title, message) = _describeSignInError(error);
        setState(() {
          _errorTitle = title;
          _error = message;
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _signInWithStudentId(String studentId, String password) async {
    final Object gateway = widget.gateway;
    if (gateway is! DashAccountGateway) return;
    setState(() {
      _busy = true;
      _errorTitle = null;
      _error = null;
    });
    try {
      await gateway.signInWithStudentId(studentId, password);
    } catch (error) {
      if (mounted) {
        final (title, message) = _describeSignInError(error);
        setState(() {
          _errorTitle = title;
          _error = message;
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _requestPasswordRecovery(String hnuEmail) async {
    final Object gateway = widget.gateway;
    if (gateway is! DashAccountGateway) {
      throw StateError('Password recovery is not configured in this build.');
    }
    await gateway.requestPasswordRecovery(hnuEmail);
  }

  Future<void> _openAppointStaffSheet(DashOrgEntry organization) async {
    final owner = _account;
    final Object gateway = widget.gateway;
    if (owner == null ||
        gateway is! HeadStaffManagementGateway ||
        _showOfflineStrip) {
      return;
    }
    final generation = _accountEpoch;
    bool current() => _validScanAccount(owner, generation);
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => DashStaffAppointmentSheet(
        organizationName: organization.name,
        loadCandidates: (search) => gateway.listStaffAppointmentCandidates(
          owner,
          organization.organizationId,
          search: search,
          current: current,
        ),
        onAppointCandidate: (candidate) => gateway.appointHeadStaff(
          owner,
          organization.organizationId,
          candidate.verifiedEmail,
          current,
        ),
        onReactivateCandidate: (candidate) => gateway.updateHeadStaff(
          owner,
          organization.organizationId,
          candidate.userId,
          true,
          candidate.inactiveStaffRevision!,
          current,
        ),
      ),
    );
    if (current()) {
      unawaited(_loadOrganizationPeople(organization.organizationId));
      unawaited(_loadHeadManagementReads(organization.organizationId));
    }
  }

  Future<void> _revokeStaffMember(
    DashOrgEntry organization,
    ManagedStaffMember member,
  ) async {
    final owner = _account;
    final Object gateway = widget.gateway;
    if (owner == null ||
        gateway is! HeadStaffManagementGateway ||
        _showOfflineStrip) {
      return;
    }
    final generation = _accountEpoch;
    bool current() => _validScanAccount(owner, generation);
    try {
      final result = await gateway.updateHeadStaff(
        owner,
        organization.organizationId,
        member.userId,
        false,
        member.revision,
        current,
      );
      if (!current() || !mounted) return;
      final message = switch (result.status) {
        'updated' => '${member.displayName} was revoked from Staff.',
        'state_conflict' =>
          'Membership changed before revocation completed. List refreshed.',
        'rate_limited' =>
          'Too many membership updates right now. Please wait and try again.',
        _ => 'Staff revocation status: ${result.status}.',
      };
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
      unawaited(_loadOrganizationPeople(organization.organizationId));
      unawaited(_loadHeadManagementReads(organization.organizationId));
    } catch (_) {
      if (!current() || !mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Could not revoke Staff member. Refresh and try again.',
          ),
        ),
      );
    }
  }

  Future<void> _openCreateEventSheet(DashOrgEntry organization) async {
    final owner = _account;
    final Object gateway = widget.gateway;
    if (owner == null ||
        gateway is! HeadEventManagementGateway ||
        _showOfflineStrip) {
      return;
    }
    final generation = _accountEpoch;
    bool current() => _validScanAccount(owner, generation);
    final population = _orgPopulation[organization.organizationId] ?? const [];
    final createdEventId = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => DashCreateEventSheet(
        organizationName: organization.name,
        population: population,
        onCreate:
            ({
              required requestId,
              required title,
              required startsAt,
              required endsAt,
              required audience,
            }) => gateway.createManagedEvent(
              owner: owner,
              organizationId: organization.organizationId,
              requestId: requestId,
              title: title,
              startsAt: startsAt,
              endsAt: endsAt,
              audience: audience,
              current: current,
            ),
      ),
    );
    if (!current()) return;
    unawaited(_loadOrganizationReads(organization.organizationId));
    if (createdEventId != null) {
      unawaited(_openManageEventScreen(organization, createdEventId));
    }
  }

  Future<void> _openManageEventScreen(
    DashOrgEntry organization,
    String eventId,
  ) async {
    final owner = _account;
    final Object gateway = widget.gateway;
    if (owner == null ||
        gateway is! HeadEventManagementGateway ||
        _showOfflineStrip) {
      return;
    }
    final generation = _accountEpoch;
    bool current() => _validScanAccount(owner, generation);
    final population = _orgPopulation[organization.organizationId] ?? const [];
    final ownerName =
        _dashAccount?.displayName ??
        _dashAccount?.student?.fullName ??
        _identity?.studentName;
    final initialStaffNames = <String, String>{
      if (ownerName != null && ownerName.trim().isNotEmpty)
        owner: ownerName.trim(),
      for (final member
          in _orgManagedStaff[organization.organizationId] ?? const [])
        if (member.fullName != null && member.fullName!.trim().isNotEmpty)
          member.userId: member.fullName!.trim(),
    };
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => DashEventManagementScreen(
          eventId: eventId,
          organizationId: organization.organizationId,
          organizationName: organization.name,
          population: population,
          staffNames: initialStaffNames,
          loadStaffNames: (targetUserIds) {
            final Object appointmentGateway = gateway;
            return resolveAuthorizedStaffNames(
              targetUserIds: targetUserIds,
              initialNames: {
                if (ownerName != null && ownerName.trim().isNotEmpty)
                  owner: ownerName.trim(),
              },
              loadSettlementPage: (limit, offset) =>
                  gateway.listSettlementStaffCandidates(
                    owner,
                    organization.organizationId,
                    limit: limit,
                    offset: offset,
                    current: current,
                  ),
              loadAppointmentPage:
                  appointmentGateway is HeadStaffManagementGateway
                  ? (limit, offset) =>
                        appointmentGateway.listStaffAppointmentCandidates(
                          owner,
                          organization.organizationId,
                          limit: limit,
                          offset: offset,
                          current: current,
                        )
                  : null,
              current: current,
            );
          },
          loadEvent: () => gateway.getManagedEvent(owner, eventId, current),
          onUpdateDetails:
              ({
                required title,
                required startsAt,
                required endsAt,
                required audience,
              }) => gateway.updateDraftManagedEvent(
                owner: owner,
                eventId: eventId,
                title: title,
                startsAt: startsAt,
                endsAt: endsAt,
                audience: audience,
                current: current,
              ),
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
              }) => gateway.saveManagedCheckpoint(
                owner: owner,
                eventId: eventId,
                checkpointId: checkpointId,
                mode: mode,
                label: label,
                direction: direction,
                opensAt: opensAt,
                closesAt: closesAt,
                sortOrder: sortOrder,
                regularRequired: regularRequired,
                regularRateCentavos: regularRateCentavos,
                officerRequired: officerRequired,
                officerRateCentavos: officerRateCentavos,
                current: current,
              ),
          onDeleteCheckpoint: (checkpointId) => gateway.deleteManagedCheckpoint(
            owner: owner,
            eventId: eventId,
            checkpointId: checkpointId,
            current: current,
          ),
          onPreviewObligations: () =>
              gateway.previewEventObligations(owner, eventId, current),
          onFreezeObligations: (expectedToken) =>
              gateway.freezeEventObligations(
                owner: owner,
                eventId: eventId,
                expectedToken: expectedToken,
                current: current,
              ),
          onOpenEvent: (ack) => gateway.openManagedEvent(
            owner: owner,
            eventId: eventId,
            acknowledgeNoPreparedStaff: ack,
            current: current,
          ),
          loadAssignments: () =>
              gateway.listEventStaffAssignments(owner, eventId, current),
          loadCandidates: () => gateway.listEventStaffCandidates(
            owner,
            organization.organizationId,
            eventId,
            current,
          ),
          onAssignStaff: (staffUserId) => gateway.assignEventStaff(
            owner: owner,
            eventId: eventId,
            staffUserId: staffUserId,
            current: current,
          ),
          onRevokeAssignment: (assignmentId) => gateway.revokeEventStaff(
            owner: owner,
            assignmentId: assignmentId,
            current: current,
          ),
        ),
      ),
    );
    if (current()) {
      unawaited(_loadOrganizationReads(organization.organizationId));
    }
  }

  Future<void> _signOut() async {
    _clearRosterMetadataOnAccountChange();
    _account = null;
    _clear();
    widget.onSessionChanged?.call(false);
    try {
      await widget.scanGateway?.close();
    } catch (_) {
      // Keep UI cleared and continue signing out.
    }
    if (mounted) setState(() => _busy = true);
    try {
      await widget.gateway.signOut();
    } catch (_) {
      if (mounted) setState(() => _error = 'Sign-out failed. Please retry.');
    } finally {
      if (mounted) {
        setState(() => _busy = false);
        if (widget.gateway.account != null) _onAuth(widget.gateway.account);
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _epoch++;
    _scanEpoch++;
    _identityEpoch++;
    _dashAccountEpoch++;
    _orgReadsEpoch++;
    _v2DiscoveryEpoch++;
    _auth?.cancel();
    _recoveryAuth?.cancel();
    _rosterReconnect.cancelQueued();
    _rosterNetwork?.cancel();
    _offlineTimer?.cancel();
    unawaited(widget.scanGateway?.close());
    super.dispose();
  }

  Widget _buildLegacyEventDetail(BuildContext context, StaffEvent event) {
    final theme = Theme.of(context);
    final eventIsOpen = event.state == 'OPEN';
    final canScan =
        eventIsOpen &&
        !_offlineMode &&
        _selectedCheckpoint != null &&
        _scanStoreReady &&
        !_scanBusy &&
        !_hasUnresolvedScans &&
        widget.scanGateway != null;

    return ListView(
      padding: EdgeInsets.fromLTRB(
        DashSpace.lg,
        DashSpace.md,
        DashSpace.lg,
        DashSpace.xxl + MediaQuery.paddingOf(context).bottom,
      ),
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: _scanBusy
                ? null
                : () => setState(() {
                    _selected = null;
                    _checkpoints = [];
                    _selectedCheckpoint = null;
                  }),
            icon: const Icon(Icons.arrow_back_rounded, size: 18),
            label: const Text('Back to events'),
          ),
        ),
        const SizedBox(height: DashSpace.sm),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(DashSpace.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: DashSpace.sm,
                  runSpacing: DashSpace.xs,
                  children: [
                    dashEventStatePill(event.state),
                    if (event.offlineEnabled)
                      const DashStatusPill(
                        status: DashStatus.info,
                        icon: Icons.offline_pin_outlined,
                        label: 'Offline capable',
                      ),
                  ],
                ),
                const SizedBox(height: DashSpace.md),
                Text(event.title, style: theme.textTheme.titleLarge),
                const SizedBox(height: DashSpace.xs),
                Text(
                  manilaWindow(event.start, event.end),
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: DashSpace.md),
        if (!eventIsOpen)
          const DashNotice(
            status: DashStatus.warning,
            icon: Icons.lock_outline_rounded,
            title: 'Event is not open',
            message:
                'This event isn\'t open for scanning right now. Refresh your '
                'events to check again.',
          )
        else
          const DashNotice(
            status: DashStatus.info,
            icon: Icons.qr_code_scanner_rounded,
            title: 'Choose a checkpoint',
            message:
                'Select a checkpoint below to start scanning. Your '
                'organization Head will finalize attendance.',
          ),
        if (_scanMessage != null) ...[
          const SizedBox(height: DashSpace.md),
          Semantics(
            liveRegion: true,
            child: DashNotice(
              status: DashStatus.info,
              icon: Icons.info_outline_rounded,
              title: 'Scan update',
              message: _scanMessage!,
              action: SizedBox.shrink(key: const Key('scan-result-message')),
            ),
          ),
        ],
        const SizedBox(height: DashSpace.lg),
        const DashSectionHeader(
          title: 'Checkpoints',
          trailing: 'Asia/Manila (PHT)',
        ),
        const SizedBox(height: DashSpace.sm),
        if (_busy)
          const DashSkeletonCard()
        else if (_checkpoints.isEmpty)
          const DashStateCard(
            icon: Icons.pin_drop_outlined,
            title: 'No checkpoints available',
            message: 'This event does not have configured checkpoints yet.',
          )
        else
          for (final checkpoint in _checkpoints)
            Padding(
              padding: const EdgeInsets.only(bottom: DashSpace.sm),
              child: DashCheckpointCard(
                label: checkpoint.label,
                direction: checkpoint.direction,
                windowLabel: manilaWindow(checkpoint.start, checkpoint.end),
                selected: _selectedCheckpoint?.id == checkpoint.id,
                onTap: _scanBusy
                    ? null
                    : () => setState(() {
                        _selectedCheckpoint = checkpoint;
                        _scanMessage = null;
                      }),
              ),
            ),
        if (_offlinePreparation?.eventId == event.id) ...[
          const SizedBox(height: DashSpace.md),
          DashNotice(
            status: DashStatus.success,
            icon: Icons.offline_pin_outlined,
            title: 'Saved for offline',
            message:
                'This event is saved for offline scanning. Open Uploads to '
                'start offline scanning.',
            action: OutlinedButton.icon(
              onPressed: () => setState(() {
                _selected = null;
                _activeOrganizationId = null;
                _destination = DashDestination.sync;
              }),
              icon: const Icon(Icons.cloud_upload_outlined, size: 18),
              label: const Text('Open Uploads'),
            ),
          ),
        ],
        const SizedBox(height: DashSpace.lg),
        if (canScan) ...[
          FilledButton.icon(
            onPressed: _startScan,
            style: FilledButton.styleFrom(minimumSize: const Size(48, 52)),
            icon: const Icon(Icons.qr_code_scanner_rounded),
            label: const Text('Scan Student ID'),
          ),
          const SizedBox(height: DashSpace.sm),
        ],
        if (_offlineGateway != null &&
            eventIsOpen &&
            event.offlineEnabled &&
            event.assignmentId != null &&
            event.uploadCutoff != null &&
            _checkpoints.isNotEmpty)
          OutlinedButton.icon(
            onPressed: _scanStoreReady && !_scanBusy && !_hasUnresolvedScans
                ? _prepareOffline
                : null,
            icon: const Icon(Icons.download_for_offline_outlined, size: 18),
            label: const Text('Save for offline'),
          ),
      ],
    );
  }

  Future<void> _openAccountDialog() async {
    final canChangeDestination =
        !_busy &&
        !_scanBusy &&
        !_offlineMode &&
        widget.gateway.account == _account;
    await showDialog<void>(
      context: context,
      builder: (_) => DashAccountDialog(
        supportsIdentity:
            widget.gateway is AccountIdentityGateway &&
            widget.gateway.account == _account,
        identity: _identity,
        dashAccount: _dashAccount,
        identityLoading: _identityLoading,
        identityUnavailable: _identityUnavailable,
        organizations: _organizations,
        unresolvedCount: _syncBadgeCount,
        offline: _showOfflineStrip,
        onRefreshIdentity: _busy || _scanBusy || _offlineMode
            ? null
            : () {
                Navigator.of(context).pop();
                unawaited(
                  _showInvitationRetry ? _refresh() : _refreshIdentity(),
                );
              },
        canOpenOrganization: canChangeDestination,
        onSelectOrganization: _openOrganization,
        onOpenSettings: canChangeDestination
            ? () => setState(() {
                _selected = null;
                _activeOrganizationId = null;
                _destination = DashDestination.settings;
              })
            : null,
        canSignOut:
            !_busy &&
            !_scanBusy &&
            !_offlineMode &&
            widget.gateway.account == _account,
        onSignOut: _signOut,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final signedIn = _account != null;
    if (!signedIn) {
      final supportsDashAuth = widget.gateway is DashAccountGateway;
      return Scaffold(
        body: DashSignInView(
          busy: _busy,
          errorTitle: _errorTitle,
          error: _error,
          onSignIn: _signIn,
          onSignInWithStudentId: supportsDashAuth ? _signInWithStudentId : null,
          onRequestPasswordRecovery: supportsDashAuth
              ? _requestPasswordRecovery
              : null,
        ),
      );
    }

    if (_recoveryPendingOwner != null && _recoveryPendingOwner == _account) {
      return DashRecoveryPasswordView(
        busy: _recoveryBusy || _busy,
        error: _recoveryError,
        unresolvedCount: _syncBadgeCount,
        onSubmitPassword: _submitRecoveryPassword,
        onSignOut: _signOut,
      );
    }

    final dashAccount = _dashAccount;
    if (widget.gateway is DashAccountGateway &&
        dashAccount != null &&
        (dashAccount.needsOnboarding ||
            !dashAccount.isOfficer ||
            _emailPromotionPending)) {
      return DashOnboardingView(
        account: dashAccount,
        busy: _onboardingBusy || _busy,
        error: _onboardingError,
        statusMessage: _onboardingStatusMessage,
        unresolvedCount: _syncBadgeCount,
        emailPromotionPending: _emailPromotionPending,
        onRetryEmailSync: _verifyGoogleLink,
        onSavePassword: _saveOnboardingPassword,
        onStartGoogleLink: _startGoogleLink,
        onVerifyGoogleLink: _verifyGoogleLink,
        onRefreshStatus: () => unawaited(_refresh()),
        onSignOut: _signOut,
      );
    }

    final destination = _destination;
    final orgs = _organizations;
    final activeOrg = _activeOrganizationId == null
        ? null
        : orgs.cast<DashOrgEntry?>().firstWhere(
            (o) => o?.organizationId == _activeOrganizationId,
            orElse: () => DashOrgEntry(
              organizationId: _activeOrganizationId!,
              name: organizationLabel(
                _activeOrganizationId!,
                _mergedOrganizationNames,
              ),
            ),
          );
    final canChangeDestination =
        !_busy &&
        !_scanBusy &&
        !_offlineMode &&
        widget.gateway.account == _account;
    final badgeCount = _syncBadgeCount;
    final showTopLinearProgress =
        ((destination == DashDestination.home ||
                destination == DashDestination.events ||
                activeOrg != null) &&
            ((_v2Loading && (_v2Events.isNotEmpty || _v2LoadedOnce)) ||
                (_busy && (_events.isNotEmpty || _legacyLoadedOnce)))) ||
        _scanBusy;

    final avatarInitials = dashInitials(
      _identity?.studentName ?? _identity?.email,
      fallback: 'H',
    );

    final Widget bodyContent;
    if (_selected != null) {
      bodyContent = _buildLegacyEventDetail(context, _selected!);
    } else if (activeOrg != null) {
      final orgId = activeOrg.organizationId;
      bodyContent = DashOrganizationWorkspace(
        key: ValueKey('org-workspace-$orgId'),
        organization: activeOrg,
        v2Events: _v2Events,
        v2Preparations: _v2Preparations,
        legacyEvents: _events,
        eventSummaries: _orgEventSummaries[orgId],
        eventSummariesLoading: _orgEventSummariesLoading.contains(orgId),
        eventSummariesError: _orgEventSummariesErrors[orgId],
        people: _orgPeople[orgId],
        peopleLoading: _orgPeopleLoading.contains(orgId),
        peopleError: _orgPeopleErrors[orgId],
        offline: _showOfflineStrip,
        scanBusy: _scanBusy,
        scanStoreReady: _scanStoreReady,
        onRefresh: () async {
          await _refresh();
          await _loadOrganizationReads(orgId);
        },
        onOpenV2Event: (event) =>
            _openV2Assignments(initialEvent: event, focusedMode: true),
        onOpenV2Preparation: (prep, {bool autoResume = false}) =>
            _openV2Assignments(
              initialPreparationId: prep.saved.preparation.id,
              autoResumeCapture: autoResume,
              focusedMode: true,
            ),
        onOpenLegacyEvent: _open,
        onOpenUnassignedSummary: _openUnassignedSummary,
        onOpenAppointStaff:
            activeOrg.isHead &&
                widget.gateway is HeadStaffManagementGateway &&
                !_showOfflineStrip
            ? () => unawaited(_openAppointStaffSheet(activeOrg))
            : null,
        organizationPopulation: _orgPopulation[orgId],
        managedStaff: _orgManagedStaff[orgId],
        managedStaffLoading: _orgManagedStaffLoading.contains(orgId),
        onRevokeStaff:
            activeOrg.isHead &&
                widget.gateway is HeadStaffManagementGateway &&
                !_showOfflineStrip
            ? (member) => _revokeStaffMember(activeOrg, member)
            : null,
        managedEvents: _orgManagedEvents[orgId]?.items,
        creationEnabled: _orgManagedEvents[orgId]?.creationEnabled ?? false,
        onCreateEvent:
            activeOrg.isHead &&
                widget.gateway is HeadEventManagementGateway &&
                !_showOfflineStrip
            ? () => unawaited(_openCreateEventSheet(activeOrg))
            : null,
        onManageEvent:
            activeOrg.isHead &&
                widget.gateway is HeadEventManagementGateway &&
                !_showOfflineStrip
            ? (eventId) => unawaited(_openManageEventScreen(activeOrg, eventId))
            : null,
      );
    } else {
      bodyContent = switch (destination) {
        DashDestination.home => DashHomeView(
          organizations: orgs,
          supportsV2: _supportsV2,
          v2Events: _v2Events,
          v2Preparations: _v2Preparations,
          legacyEvents: _events,
          orgEventSummaries: _orgEventSummaries,
          organizationNames: _mergedOrganizationNames,
          loading: _v2Loading || _busy || _identityLoading,
          loadedOnce: _v2LoadedOnce || _legacyLoadedOnce || _identity != null,
          discoveryError: _supportsV2 ? _v2Error : _error,
          lastUpdated: _lastUpdated,
          syncBadgeCount: badgeCount,
          queuedTotal: _queuedTotal,
          attemptedTotal: _attemptedTotal,
          unresolvedPrepCount: _unresolvedPrepCount,
          hasBlockingOnlinePending: _hasUnresolvedScans,
          scanStoreReady: _scanStoreReady,
          scanStoreError: _scanStoreError,
          scanBusy: _scanBusy,
          scanMessage: _scanMessage,
          offline: _showOfflineStrip,
          onRefresh: _refresh,
          onGoToSync: () {
            if (canChangeDestination) {
              setState(() {
                _activeOrganizationId = null;
                _destination = DashDestination.sync;
              });
            }
          },
          onViewAllEvents: () {
            if (canChangeDestination) {
              setState(() {
                _activeOrganizationId = null;
                _selectedOrganizationId = null;
                _destination = DashDestination.events;
              });
            }
          },
          onOpenOrganization: _openOrganization,
          onOpenV2Event: (event) =>
              _openV2Assignments(initialEvent: event, focusedMode: true),
          onOpenV2Preparation: (prep, {bool autoResume = false}) =>
              _openV2Assignments(
                initialPreparationId: prep.saved.preparation.id,
                autoResumeCapture: autoResume,
                focusedMode: true,
              ),
          onOpenLegacyEvent: _open,
        ),
        DashDestination.events => DashEventsTab(
          supportsV2: _supportsV2,
          v2Events: _v2Events,
          v2Preparations: _v2Preparations,
          v2Loading: _v2Loading,
          v2LoadedOnce: _v2LoadedOnce,
          v2Error: _v2Error,
          legacyEvents: _events,
          legacyBusy: _busy,
          legacyLoadedOnce: _legacyLoadedOnce,
          legacyError: _error,
          organizationNames: _mergedOrganizationNames,
          selectedOrganizationId: _selectedOrganizationId,
          onSelectOrganization: (id) =>
              setState(() => _selectedOrganizationId = id),
          lastUpdated: _lastUpdated,
          hasBlockingOnlinePending: _hasUnresolvedScans,
          scanStoreReady: _scanStoreReady,
          scanStoreError: _scanStoreError,
          scanBusy: _scanBusy,
          scanMessage: _scanMessage,
          onRefresh: _refresh,
          onGoToSync: () {
            if (canChangeDestination) {
              setState(() => _destination = DashDestination.sync);
            }
          },
          onOpenV2Event: (event) =>
              _openV2Assignments(initialEvent: event, focusedMode: true),
          onOpenV2Preparation: (prep, {bool autoResume = false}) =>
              _openV2Assignments(
                initialPreparationId: prep.saved.preparation.id,
                autoResumeCapture: autoResume,
                focusedMode: true,
              ),
          onOpenLegacyEvent: _open,
          unassignedSummaries: _allUnassignedSummaries,
          onOpenUnassignedSummary: _openUnassignedSummary,
        ),
        DashDestination.sync => DashSyncTab(
          scanGatewayAvailable: widget.scanGateway != null,
          scanStoreReady: _scanStoreReady,
          scanStoreError: _scanStoreError,
          scanBusy: _scanBusy,
          scanMessage: _scanMessage,
          supportsV2: _supportsV2,
          v2Preparations: _v2Preparations,
          terminalEventIds: _terminalV2EventIds,
          installationUnresolved: _installationUnresolved,
          organizationNames: _mergedOrganizationNames,
          onOpenV2Preparation: (prep, {bool autoResume = false}) =>
              _openV2Assignments(
                initialPreparationId: prep.saved.preparation.id,
                autoResumeCapture: autoResume,
                focusedMode: true,
              ),
          onOpenV2Workspace: () => _openV2Assignments(focusedMode: false),
          supportsLegacyOffline: _offlineGateway != null,
          offlineMode: _offlineMode,
          offlinePreparation: _offlinePreparation,
          offlineCheckpoint: _offlineCheckpoint,
          offlineCounts: _offlineCounts,
          offlineRecords: _offlineRecords,
          offlineOffset: _offlineOffset,
          offlineTotal: _offlineTotal,
          offlineSyncGroups: _offlineSyncGroups,
          syncPreparationId: _syncPreparationId,
          preparations: _preparations,
          preparationOffset: _preparationOffset,
          statusPreparationId: _statusPreparationId,
          selectedPreparation: _selectedPreparation,
          preparationStatus: _preparationStatus,
          canCaptureOffline: _canCaptureOffline,
          mayComplete: _mayComplete,
          hasUnresolvedScans: _hasUnresolvedScans,
          scanRecords: _scanRecords,
          busy: _busy,
          onEnterOffline: _enterOffline,
          onExitOffline: _exitOffline,
          onSelectOfflineCheckpoint: (cp) =>
              setState(() => _offlineCheckpoint = cp),
          onStartOfflineCapture: _startOfflineCapture,
          onSelectSyncPreparation: (id) =>
              setState(() => _syncPreparationId = id),
          onSyncOffline: _syncOffline,
          onReloadLocalEvidence: () async {
            final account = _account;
            if (account == null) return;
            await _refreshScanRecords(account);
          },
          onSelectStatusPreparation: (id) => setState(() {
            _statusPreparationId = id;
            _preparationStatus = null;
          }),
          onPagePreparations: _pagePreparations,
          onCheckPreparationStatus: _checkPreparationStatus,
          onCompleteSelectedPreparation: _completeSelectedPreparation,
          onPageOfflineRecords: _pageOfflineRecords,
          onRetryOnlineScan: _retryScan,
        ),
        DashDestination.settings => DashSettingsView(
          appearance: widget.appearance,
          appearanceBusy: widget.appearanceBusy,
          appearanceError: widget.appearanceError,
          onAppearanceChanged: widget.onAppearanceChanged,
        ),
      };
    }

    final isHomeRoot =
        _selected == null &&
        activeOrg == null &&
        destination == DashDestination.home;
    final showBackButton = _selected != null || activeOrg != null;

    return PopScope<Object?>(
      canPop: !_offlineMode && isHomeRoot,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop || !mounted) return;
        if (_offlineMode) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Exit offline scanning before leaving.'),
            ),
          );
        } else if (_selected != null && !_scanBusy) {
          setState(() {
            _selected = null;
            _checkpoints = [];
            _selectedCheckpoint = null;
          });
        } else if (activeOrg != null && canChangeDestination) {
          setState(() => _activeOrganizationId = null);
        } else if (canChangeDestination) {
          setState(() => _destination = DashDestination.home);
        }
      },
      child: Scaffold(
        key: _scaffoldKey,
        drawer: showBackButton
            ? null
            : DashNavigationDrawer(
                currentDestination: destination,
                activeOrganizationId: _activeOrganizationId,
                organizations: orgs,
                syncBadgeCount: badgeCount,
                offline: _showOfflineStrip,
                hasOfflineReadyEvents: _hasOfflineReadyEvent,
                canNavigate: canChangeDestination,
                onSelectDestination: (next) {
                  Navigator.of(context).pop();
                  setState(() {
                    _activeOrganizationId = null;
                    _selected = null;
                    _destination = next;
                  });
                },
                onSelectOrganization: (orgId) {
                  Navigator.of(context).pop();
                  _openOrganization(orgId);
                },
              ),
        appBar: AppBar(
          leading: showBackButton
              ? IconButton(
                  tooltip: 'Back',
                  onPressed: _scanBusy
                      ? null
                      : () => setState(() {
                          if (_selected != null) {
                            _selected = null;
                            _checkpoints = [];
                            _selectedCheckpoint = null;
                          } else {
                            _activeOrganizationId = null;
                          }
                        }),
                  icon: const Icon(Icons.arrow_back_rounded),
                )
              : IconButton(
                  key: const Key('open-drawer-button'),
                  tooltip: 'Open navigation menu',
                  onPressed: _offlineMode
                      ? null
                      : () => _scaffoldKey.currentState?.openDrawer(),
                  icon: const Icon(Icons.menu_rounded),
                ),
          title: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (isHomeRoot) ...[
                const DashLogoMark(size: 28, borderRadius: 7),
                const SizedBox(width: DashSpace.sm + 2),
                const Flexible(
                  child: Text('HNU DASH', overflow: TextOverflow.ellipsis),
                ),
              ] else ...[
                Flexible(
                  child: Text(
                    _selected != null
                        ? 'Event attendance'
                        : activeOrg != null
                        ? activeOrg.name
                        : switch (destination) {
                            DashDestination.home => 'HNU DASH',
                            DashDestination.events => 'Events',
                            DashDestination.sync => 'Uploads',
                            DashDestination.settings => 'Settings',
                          },
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ],
          ),
          actions: [
            if (_selected == null &&
                (activeOrg != null ||
                    destination == DashDestination.home ||
                    destination == DashDestination.events))
              IconButton(
                tooltip: 'Refresh assignments',
                onPressed: _busy || _v2Loading || _scanBusy || _offlineMode
                    ? null
                    : () async {
                        await _refresh();
                        if (activeOrg != null) {
                          await _loadOrganizationReads(
                            activeOrg.organizationId,
                          );
                        }
                      },
                icon: const Icon(Icons.refresh_rounded),
              ),
            if (_selected == null)
              DashAvatarButton(
                key: const Key('open-account-button'),
                initials: avatarInitials,
                onPressed: _openAccountDialog,
              ),
          ],
        ),
        body: Column(
          children: [
            if (_showOfflineStrip)
              DashOfflineStrip(
                message: _hasOfflineReadyEvent
                    ? 'You\'re offline · Offline-ready events can still be scanned'
                    : 'You\'re offline · Showing last loaded info',
              ),
            if (_activatingGeneration != null &&
                !_offlineMode &&
                _selected == null)
              Semantics(
                liveRegion: true,
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(
                    horizontal: DashSpace.lg,
                    vertical: DashSpace.sm,
                  ),
                  color: Theme.of(context).colorScheme.surfaceContainerHigh,
                  child: Text(
                    'Checking for staff invitations…',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
              ),
            if (_showInvitationRetry && !_offlineMode && _selected == null)
              Padding(
                key: const Key('invitation-retry-banner'),
                padding: const EdgeInsets.fromLTRB(
                  DashSpace.lg,
                  DashSpace.md,
                  DashSpace.lg,
                  0,
                ),
                child: DashNotice(
                  status: DashStatus.warning,
                  icon: Icons.mark_email_unread_outlined,
                  title: 'Couldn\'t check for staff invitations',
                  message:
                      'Check your internet connection and try again to load '
                      'newly assigned events.',
                  action: OutlinedButton.icon(
                    onPressed: _busy ? null : () => _refresh(),
                    icon: const Icon(Icons.refresh_rounded, size: 18),
                    label: const Text('Try again'),
                  ),
                ),
              ),
            if (showTopLinearProgress) const LinearProgressIndicator(),
            Expanded(child: bodyContent),
          ],
        ),
      ),
    );
  }
}
