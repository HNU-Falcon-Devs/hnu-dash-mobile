import 'dart:convert';
import 'dart:io';

import 'package:supabase_flutter/supabase_flutter.dart';

import 'offline_capture.dart';
import 'scan_ingestion.dart';

bool isHnuInstitutionalEmail(String raw) {
  final email = raw.trim().toLowerCase();
  if (email.isEmpty ||
      email != raw.trim() ||
      email.contains(RegExp(r'\s')) ||
      !email.endsWith('@hnu.edu.ph')) {
    return false;
  }
  final at = email.indexOf('@');
  return at > 0 && at == email.lastIndexOf('@');
}

/// Validates and builds a DASH Auth API endpoint URI.
/// Enforces HTTPS everywhere except explicit loopback (`localhost` / `127.0.0.1`).
Uri resolveDashAuthApiUri(
  String baseUrl, {
  String path = '/api/auth/student-login',
}) {
  final trimmed = baseUrl.trim();
  if (trimmed.isEmpty) {
    throw StateError(
      path == '/api/auth/student-login'
          ? 'Student ID sign-in is not configured in this build. Use Continue with Google or contact your coordinator.'
          : 'DASH Auth API endpoint is not configured in this build.',
    );
  }
  final parsed = Uri.tryParse(trimmed);
  if (parsed == null || !parsed.hasScheme || parsed.host.isEmpty) {
    throw StateError('DASH Auth API endpoint is misconfigured.');
  }
  final isHttps = parsed.scheme == 'https';
  final isLoopbackHttp =
      parsed.scheme == 'http' &&
      (parsed.host == 'localhost' || parsed.host == '127.0.0.1');
  if (!isHttps && !isLoopbackHttp) {
    throw StateError('DASH Auth API requires a secure HTTPS endpoint.');
  }
  final basePath = parsed.path.endsWith('/')
      ? parsed.path.substring(0, parsed.path.length - 1)
      : parsed.path;
  final suffix = path.startsWith('/') ? path : '/$path';
  return parsed.replace(path: '$basePath$suffix');
}

/// Typed error returned when `POST /api/auth/promote-hnu-email` does not succeed.
class HnuEmailPromotionException implements Exception {
  const HnuEmailPromotionException({
    required this.statusCode,
    required this.message,
    this.status,
    this.code,
  });

  final int statusCode;
  final String message;
  final String? status;
  final String? code;

  @override
  String toString() =>
      'HnuEmailPromotionException($statusCode, ${status ?? code ?? 'error'}): $message';
}

/// Presentation only. The Backend still authorizes every event operation.
class AccountIdentity {
  const AccountIdentity._(
    this.email,
    this.studentName,
    this.affiliations,
    this.organizationNames,
  );

  final String email;
  final String? studentName;
  final List<({String organizationId, String role})> affiliations;
  final Map<String, String> organizationNames;

  factory AccountIdentity.parse(Object? raw, String owner) {
    const fields = {
      'user_id',
      'verified_email',
      'student',
      'organization_roles',
      'platform_admin',
    };
    if (raw is! Map ||
        raw.length != fields.length ||
        !fields.every(raw.containsKey) ||
        raw['user_id'] != owner ||
        raw['platform_admin'] is! bool) {
      throw const FormatException('Invalid account context.');
    }
    offlineUuid(owner);
    final email = raw['verified_email'];
    final roles = raw['organization_roles'];
    if (email is! String ||
        !email.endsWith('@hnu.edu.ph') ||
        email.indexOf('@') != email.lastIndexOf('@') ||
        email.indexOf('@') <= 0 ||
        email != email.trim() ||
        roles is! List) {
      throw const FormatException('Verified account context unavailable.');
    }
    final affiliations = <({String organizationId, String role})>[];
    final seen = <String>{};
    for (final row in roles) {
      if (row is! Map || row.length != 2) {
        throw const FormatException('Invalid affiliation.');
      }
      final organizationId = offlineUuid(row['organization_id']);
      final role = row['role'];
      if ((role != 'staff' && role != 'leader') || !seen.add(organizationId)) {
        throw const FormatException('Invalid affiliation.');
      }
      affiliations.add((organizationId: organizationId, role: role as String));
    }
    final student = raw['student'];
    String? name;
    if (student != null) {
      if (student is! Map ||
          student.length != 4 ||
          student['student_id'] is! String ||
          student['full_name'] is! String ||
          student['program_code'] is! String ||
          student['year_level'] is! int) {
        throw const FormatException('Invalid student context.');
      }
      name = student['full_name'] as String;
      if (name.trim().isEmpty) {
        throw const FormatException('Invalid student context.');
      }
    }
    return AccountIdentity._(
      email,
      name,
      List.unmodifiable(affiliations),
      const {},
    );
  }
}

abstract interface class AccountIdentityGateway {
  Future<AccountIdentity> accountIdentity(
    String owner,
    bool Function() current,
  );
}

Future<AccountIdentity> readAccountIdentity({
  required SupabaseClient client,
  required String owner,
  required CurrentStaffSession session,
  required bool Function() current,
}) async {
  void ensureCurrent() {
    if (!current()) throw StateError('Account context changed.');
  }

  ensureCurrent();
  final auth = await session();
  ensureCurrent();
  if (auth == null || auth.staffUserId != owner || auth.accessToken.isEmpty) {
    throw StateError('Live account session unavailable.');
  }
  final raw = await client
      .rpc('my_account_identity')
      .setHeader('Authorization', 'Bearer ${auth.accessToken}');
  ensureCurrent();
  final identity = AccountIdentity.parse(raw, owner);
  final names = await readOrganizationNames(
    client: client,
    ids: identity.affiliations.map((row) => row.organizationId).toSet(),
    bearer: auth.accessToken,
    current: current,
  );
  ensureCurrent();
  return AccountIdentity._(
    identity.email,
    identity.studentName,
    identity.affiliations,
    names,
  );
}

/// Advisory display labels only, from the existing RLS-scoped table read.
/// A missing/denied label never changes an assignment or grants authority.
Future<Map<String, String>> readOrganizationNames({
  required SupabaseClient client,
  required Set<String> ids,
  required String bearer,
  required bool Function() current,
}) async {
  void ensureCurrent() {
    if (!current()) throw StateError('Account context changed.');
  }

  ensureCurrent();
  if (ids.isEmpty) return const {};
  try {
    final result = <String, String>{};
    final ordered = ids.toList();
    for (var offset = 0; offset < ordered.length; offset += 50) {
      final batch = ordered.skip(offset).take(50).toList();
      ensureCurrent();
      final rows = await client
          .from('organizations')
          .select('id,name')
          .inFilter('id', batch)
          .setHeader('Authorization', 'Bearer $bearer');
      ensureCurrent();
      for (final row in rows) {
        final id = row['id'];
        final name = row['name'];
        if (id is! String ||
            !batch.contains(id) ||
            result.containsKey(id) ||
            name is! String ||
            name.trim().isEmpty) {
          throw const FormatException('Invalid organization label.');
        }
        result[id] = name;
      }
    }
    return Map.unmodifiable(result);
  } catch (_) {
    ensureCurrent();
    return const {};
  }
}

String organizationLabel(String? id, Map<String, String> names) {
  if (id == null) return 'Organization unavailable';
  final name = names[id]?.trim();
  if (name != null && name.isNotEmpty) return name;
  return 'Organization name unavailable';
}

/// Typed student projection nested in `my_dash_account_v1()`.
class DashStudentRecord {
  const DashStudentRecord({
    required this.studentId,
    required this.fullName,
    required this.programCode,
    required this.yearLevel,
  });

  final String studentId;
  final String fullName;
  final String programCode;
  final int yearLevel;
}

/// Exact 14-key account & onboarding contract returned by `my_dash_account_v1()`.
class DashAccountState {
  const DashAccountState({
    required this.userId,
    required this.accountKind,
    required this.loginIdentifier,
    required this.displayName,
    required this.mustChangePassword,
    required this.hnuGoogleRequired,
    required this.hnuLinked,
    required this.verifiedHnuEmail,
    required this.onboardingStep,
    required this.onboardingComplete,
    required this.canUnlinkHnu,
    required this.student,
    required this.organizationRoles,
    required this.platformAdmin,
  });

  final String userId;
  final String accountKind; // 'student' | 'legacy'
  final String? loginIdentifier;
  final String? displayName;
  final bool mustChangePassword;
  final bool hnuGoogleRequired;
  final bool hnuLinked;
  final String? verifiedHnuEmail;
  final String onboardingStep; // 'change_password' | 'link_hnu_google' | 'complete' | 'inactive_student' | 'ineligible'
  final bool onboardingComplete;
  final bool canUnlinkHnu;
  final DashStudentRecord? student;
  final List<({String organizationId, String role})> organizationRoles;
  final bool platformAdmin;

  bool get isOfficer => organizationRoles.isNotEmpty;

  bool get needsOnboarding =>
      !onboardingComplete || onboardingStep != 'complete';

  bool isHeadOf(String organizationId) => organizationRoles.any(
    (entry) => entry.organizationId == organizationId && entry.role == 'leader',
  );

  static const _fields = {
    'user_id',
    'account_kind',
    'login_identifier',
    'display_name',
    'must_change_password',
    'hnu_google_required',
    'hnu_linked',
    'verified_hnu_email',
    'onboarding_step',
    'onboarding_complete',
    'can_unlink_hnu',
    'student',
    'organization_roles',
    'platform_admin',
  };

  static const _validSteps = {
    'change_password',
    'link_hnu_google',
    'complete',
    'inactive_student',
    'ineligible',
  };

  factory DashAccountState.parse(Object? raw, String owner) {
    if (raw is! Map ||
        raw.length != _fields.length ||
        !_fields.every(raw.containsKey) ||
        raw['user_id'] != owner) {
      throw const FormatException('Invalid DASH account state.');
    }
    offlineUuid(owner);

    final accountKind = raw['account_kind'];
    final loginIdentifier = raw['login_identifier'];
    final displayName = raw['display_name'];
    final mustChangePassword = raw['must_change_password'];
    final hnuGoogleRequired = raw['hnu_google_required'];
    final hnuLinked = raw['hnu_linked'];
    final verifiedHnuEmail = raw['verified_hnu_email'];
    final onboardingStep = raw['onboarding_step'];
    final onboardingComplete = raw['onboarding_complete'];
    final canUnlinkHnu = raw['can_unlink_hnu'];
    final roles = raw['organization_roles'];
    final platformAdmin = raw['platform_admin'];

    if ((accountKind != 'student' && accountKind != 'legacy') ||
        (loginIdentifier != null && loginIdentifier is! String) ||
        (displayName != null && displayName is! String) ||
        mustChangePassword is! bool ||
        hnuGoogleRequired is! bool ||
        hnuLinked is! bool ||
        (verifiedHnuEmail != null && verifiedHnuEmail is! String) ||
        onboardingStep is! String ||
        !_validSteps.contains(onboardingStep) ||
        onboardingComplete is! bool ||
        canUnlinkHnu is! bool ||
        roles is! List ||
        platformAdmin is! bool) {
      throw const FormatException('Invalid DASH account state.');
    }

    if (verifiedHnuEmail is String &&
        !isHnuInstitutionalEmail(verifiedHnuEmail)) {
      throw const FormatException('Invalid verified HNU email.');
    }
    if (hnuLinked != (verifiedHnuEmail != null)) {
      throw const FormatException('Inconsistent HNU link state.');
    }
    if (onboardingComplete && onboardingStep != 'complete') {
      throw const FormatException('Inconsistent onboarding state.');
    }
    if (!onboardingComplete && onboardingStep == 'complete') {
      throw const FormatException('Inconsistent onboarding state.');
    }

    final parsedRoles = <({String organizationId, String role})>[];
    final seenOrgs = <String>{};
    for (final row in roles) {
      if (row is! Map || row.length != 2) {
        throw const FormatException('Invalid affiliation.');
      }
      final organizationId = offlineUuid(row['organization_id']);
      final role = row['role'];
      if ((role != 'staff' && role != 'leader') ||
          !seenOrgs.add(organizationId)) {
        throw const FormatException('Invalid affiliation.');
      }
      parsedRoles.add((organizationId: organizationId, role: role as String));
    }

    final rawStudent = raw['student'];
    DashStudentRecord? student;
    if (rawStudent != null) {
      if (rawStudent is! Map ||
          rawStudent.length != 4 ||
          rawStudent['student_id'] is! String ||
          rawStudent['full_name'] is! String ||
          rawStudent['program_code'] is! String ||
          rawStudent['year_level'] is! int) {
        throw const FormatException('Invalid student context.');
      }
      final fullName = (rawStudent['full_name'] as String).trim();
      final studentId = (rawStudent['student_id'] as String).trim();
      final programCode = (rawStudent['program_code'] as String).trim();
      final yearLevel = rawStudent['year_level'] as int;
      if (fullName.isEmpty ||
          studentId.isEmpty ||
          programCode.isEmpty ||
          yearLevel <= 0) {
        throw const FormatException('Invalid student context.');
      }
      student = DashStudentRecord(
        studentId: studentId,
        fullName: fullName,
        programCode: programCode,
        yearLevel: yearLevel,
      );
    }

    final cleanLoginId = (loginIdentifier as String?)?.trim();
    final cleanDisplayName = (displayName as String?)?.trim();

    return DashAccountState(
      userId: owner,
      accountKind: accountKind as String,
      loginIdentifier: cleanLoginId == null || cleanLoginId.isEmpty
          ? null
          : cleanLoginId,
      displayName: cleanDisplayName == null || cleanDisplayName.isEmpty
          ? null
          : cleanDisplayName,
      mustChangePassword: mustChangePassword,
      hnuGoogleRequired: hnuGoogleRequired,
      hnuLinked: hnuLinked,
      verifiedHnuEmail: (verifiedHnuEmail as String?)?.toLowerCase(),
      onboardingStep: onboardingStep,
      onboardingComplete: onboardingComplete,
      canUnlinkHnu: canUnlinkHnu,
      student: student,
      organizationRoles: List.unmodifiable(parsedRoles),
      platformAdmin: platformAdmin,
    );
  }
}

/// Candidate item returned by `list_staff_appointment_candidates_v1()`.
class StaffAppointmentCandidate {
  const StaffAppointmentCandidate({
    required this.userId,
    required this.studentId,
    required this.fullName,
    required this.programCode,
    required this.yearLevel,
    required this.verifiedEmail,
    this.inactiveStaffRevision,
  });

  final String userId;
  final String studentId;
  final String fullName;
  final String programCode;
  final int yearLevel;
  final String verifiedEmail;
  final int? inactiveStaffRevision;

  bool get isReactivation => inactiveStaffRevision != null;

  static const _fields = {
    'user_id',
    'student_id',
    'full_name',
    'program_code',
    'year_level',
    'verified_email',
    'inactive_staff_revision',
  };

  factory StaffAppointmentCandidate.parse(Object? raw) {
    if (raw is! Map ||
        raw.length != _fields.length ||
        !_fields.every(raw.containsKey)) {
      throw const FormatException('Invalid Staff candidate.');
    }
    final userId = offlineUuid(raw['user_id']);
    final studentId = raw['student_id'];
    final fullName = raw['full_name'];
    final programCode = raw['program_code'];
    final yearLevel = raw['year_level'];
    final verifiedEmail = raw['verified_email'];
    final rawRevision = raw['inactive_staff_revision'];

    if (studentId is! String ||
        studentId.trim().isEmpty ||
        fullName is! String ||
        fullName.trim().isEmpty ||
        programCode is! String ||
        programCode.trim().isEmpty ||
        yearLevel is! int ||
        yearLevel <= 0 ||
        verifiedEmail is! String ||
        !isHnuInstitutionalEmail(verifiedEmail)) {
      throw const FormatException('Invalid Staff candidate.');
    }

    int? inactiveRevision;
    if (rawRevision != null) {
      if (rawRevision is String) {
        if (!RegExp(r'^[1-9][0-9]{0,17}$').hasMatch(rawRevision)) {
          throw const FormatException('Invalid Staff candidate revision.');
        }
        inactiveRevision = int.tryParse(rawRevision);
      } else if (rawRevision is int && rawRevision > 0) {
        inactiveRevision = rawRevision;
      } else {
        throw const FormatException('Invalid Staff candidate revision.');
      }
      if (inactiveRevision == null || inactiveRevision <= 0) {
        throw const FormatException('Invalid Staff candidate revision.');
      }
    }

    return StaffAppointmentCandidate(
      userId: userId,
      studentId: studentId.trim(),
      fullName: fullName.trim(),
      programCode: programCode.trim(),
      yearLevel: yearLevel,
      verifiedEmail: verifiedEmail.trim().toLowerCase(),
      inactiveStaffRevision: inactiveRevision,
    );
  }
}

/// Paginated response returned by `list_staff_appointment_candidates_v1()`.
class StaffAppointmentCandidatePage {
  const StaffAppointmentCandidatePage({
    required this.organizationId,
    required this.total,
    required this.items,
  });

  final String organizationId;
  final int total;
  final List<StaffAppointmentCandidate> items;

  factory StaffAppointmentCandidatePage.parse(
    Object? raw, {
    String? expectedOrganizationId,
  }) {
    const fields = {'organization_id', 'total', 'items'};
    if (raw is! Map ||
        raw.length != fields.length ||
        !fields.every(raw.containsKey)) {
      throw const FormatException('Invalid Staff candidate page.');
    }
    final organizationId = offlineUuid(raw['organization_id']);
    if (expectedOrganizationId != null &&
        organizationId != expectedOrganizationId) {
      throw const FormatException('Unexpected organization in candidates.');
    }
    final total = raw['total'];
    final items = raw['items'];
    if (total is! int || total < 0 || items is! List) {
      throw const FormatException('Invalid Staff candidate page.');
    }
    final parsed = <StaffAppointmentCandidate>[];
    final seen = <String>{};
    for (final item in items) {
      final candidate = StaffAppointmentCandidate.parse(item);
      if (!seen.add(candidate.userId)) {
        throw const FormatException('Duplicate Staff candidate.');
      }
      parsed.add(candidate);
    }
    if (parsed.length > total) {
      throw const FormatException('Invalid Staff candidate total.');
    }
    return StaffAppointmentCandidatePage(
      organizationId: organizationId,
      total: total,
      items: List.unmodifiable(parsed),
    );
  }
}

/// Native student authentication & mandatory onboarding contract (R4).
abstract interface class DashAccountGateway {
  Stream<String> get passwordRecoveryAccounts;

  Future<DashAccountState?> dashAccountState(
    String owner,
    bool Function() current,
  );

  Future<void> signInWithStudentId(String studentId, String password);

  Future<void> requestPasswordRecovery(String hnuEmail);

  Future<void> completePasswordRecovery(
    String owner,
    String newPassword,
    bool Function() current,
  );

  Future<({bool requiresHnuGoogleLink})> rotateInitialPassword(
    String owner,
    String newPassword,
    bool Function() current,
  );

  Future<void> startHnuGoogleLink();

  Future<({String status, bool onboardingComplete, String? hnuEmail})>
  syncHnuIdentityLink(String owner, bool Function() current);

  bool needsEmailPromotion(DashAccountState account);

  Future<String> promoteVerifiedHnuEmail(String owner, bool Function() current);

  Future<void> fenceRecoverySessions(String owner, bool Function() current);
}

/// Organization Head Staff appointment & reactivation contract (R4).
abstract interface class HeadStaffManagementGateway {
  Future<StaffAppointmentCandidatePage> listStaffAppointmentCandidates(
    String owner,
    String organizationId, {
    String? search,
    int limit = 50,
    int offset = 0,
    required bool Function() current,
  });

  Future<({String status, bool replayed})> appointHeadStaff(
    String owner,
    String organizationId,
    String verifiedEmail,
    bool Function() current,
  );

  Future<({String status, bool replayed})> updateHeadStaff(
    String owner,
    String organizationId,
    String userId,
    bool active,
    int expectedRevision,
    bool Function() current,
  );
}

/// Posts Student ID + password to the server-side token login endpoint.
/// Never ships or uses a Supabase service-role key on Mobile.
Future<({String accessToken, String refreshToken, String userId})>
postStudentIdLogin({
  required String apiBaseUrl,
  required String studentId,
  required String password,
  HttpClient Function()? httpClientFactory,
}) async {
  final endpoint = resolveDashAuthApiUri(apiBaseUrl);
  final trimmedId = studentId.trim();
  if (trimmedId.isEmpty || password.isEmpty) {
    throw const FormatException('Enter your Student ID and password.');
  }
  final client = (httpClientFactory ?? HttpClient.new)();
  client.connectionTimeout = const Duration(seconds: 10);
  try {
    final request = await client
        .postUrl(endpoint)
        .timeout(const Duration(seconds: 15));
    request.headers.contentType = ContentType.json;
    request.headers.set(HttpHeaders.acceptHeader, 'application/json');
    request.write(
      jsonEncode({
        'student_id': trimmedId,
        'password': password,
        'mode': 'token',
      }),
    );
    final response = await request.close().timeout(const Duration(seconds: 15));
    final body = await response
        .transform(utf8.decoder)
        .join()
        .timeout(const Duration(seconds: 15));
    if (response.statusCode == 401 || response.statusCode == 403) {
      throw const AuthException('Invalid Student ID or password.');
    }
    if (response.statusCode == 429) {
      throw const AuthException(
        'Too many sign-in attempts. Please wait a moment and try again.',
      );
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw const AuthException(
        'Student ID sign-in is temporarily unavailable.',
      );
    }
    final decoded = jsonDecode(body);
    if (decoded is! Map) {
      throw const FormatException('Invalid sign-in response.');
    }
    final accessToken = decoded['access_token'];
    final refreshToken = decoded['refresh_token'];
    final userId = decoded['user_id'];
    if (accessToken is! String ||
        accessToken.isEmpty ||
        refreshToken is! String ||
        refreshToken.isEmpty ||
        userId is! String) {
      throw const FormatException('Invalid sign-in response.');
    }
    offlineUuid(userId);
    return (
      accessToken: accessToken,
      refreshToken: refreshToken,
      userId: userId,
    );
  } finally {
    client.close(force: true);
  }
}

/// Calls `POST <DASH_AUTH_API_URL>/api/auth/promote-hnu-email` with a pinned
/// authenticated bearer token to promote the linked verified `@hnu.edu.ph`
/// email onto `auth.users.email`. Never ships or uses a service-role key.
Future<({bool promoted, String email, bool onboardingComplete})>
postPromoteHnuEmail({
  required String apiBaseUrl,
  required String accessToken,
  HttpClient? httpClient,
}) async {
  if (accessToken.trim().isEmpty) {
    throw StateError('Live account session unavailable.');
  }
  final endpoint = resolveDashAuthApiUri(
    apiBaseUrl,
    path: '/api/auth/promote-hnu-email',
  );
  final ownsClient = httpClient == null;
  final client = httpClient ?? HttpClient();
  if (ownsClient) {
    client.connectionTimeout = const Duration(seconds: 10);
  }
  try {
    final request = await client
        .postUrl(endpoint)
        .timeout(const Duration(seconds: 15));
    request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $accessToken');
    request.headers.set(HttpHeaders.acceptHeader, 'application/json');
    request.headers.contentType = ContentType.json;
    final response = await request.close().timeout(const Duration(seconds: 15));
    final body = await response
        .transform(utf8.decoder)
        .join()
        .timeout(const Duration(seconds: 15));
    Object? decoded;
    try {
      decoded = body.trim().isEmpty ? null : jsonDecode(body);
    } on FormatException {
      decoded = null;
    }

    if (response.statusCode == 200) {
      if (decoded is! Map || decoded['ok'] != true) {
        throw const FormatException('Invalid email promotion response.');
      }
      final email = decoded['email'];
      final promoted = decoded['promoted'];
      final onboardingComplete = decoded['onboarding_complete'];
      if (email is! String ||
          !isHnuInstitutionalEmail(email) ||
          promoted is! bool ||
          onboardingComplete is! bool) {
        throw const FormatException('Invalid email promotion response.');
      }
      return (
        promoted: promoted,
        email: email.trim().toLowerCase(),
        onboardingComplete: onboardingComplete,
      );
    }

    final map = decoded is Map ? decoded : const <Object?, Object?>{};
    final status = map['status'] is String ? map['status'] as String : null;
    final code = map['code'] is String ? map['code'] as String : null;
    final error = map['error'] is String && (map['error'] as String).isNotEmpty
        ? map['error'] as String
        : 'Could not finish syncing your @hnu.edu.ph email.';
    throw HnuEmailPromotionException(
      statusCode: response.statusCode,
      status: status,
      code: code,
      message: error,
    );
  } finally {
    if (ownsClient) {
      client.close(force: true);
    }
  }
}

Future<DashAccountState?> readDashAccountState({
  required SupabaseClient client,
  required String owner,
  required CurrentStaffSession session,
  required bool Function() current,
}) async {
  void ensureCurrent() {
    if (!current()) throw StateError('Account context changed.');
  }

  ensureCurrent();
  final auth = await session();
  ensureCurrent();
  if (auth == null || auth.staffUserId != owner || auth.accessToken.isEmpty) {
    throw StateError('Live account session unavailable.');
  }
  final raw = await client
      .rpc('my_dash_account_v1')
      .setHeader('Authorization', 'Bearer ${auth.accessToken}');
  ensureCurrent();
  if (raw == null) return null;
  return DashAccountState.parse(raw, owner);
}

Future<StaffAppointmentCandidatePage> readStaffAppointmentCandidates({
  required SupabaseClient client,
  required String owner,
  required String organizationId,
  required CurrentStaffSession session,
  required bool Function() current,
  String? search,
  int limit = 50,
  int offset = 0,
}) async {
  void ensureCurrent() {
    if (!current()) throw StateError('Account context changed.');
  }

  ensureCurrent();
  final orgUuid = offlineUuid(organizationId);
  if (limit < 1 || limit > 100 || offset < 0) {
    throw RangeError('Invalid Staff candidate pagination.');
  }
  final auth = await session();
  ensureCurrent();
  if (auth == null || auth.staffUserId != owner || auth.accessToken.isEmpty) {
    throw StateError('Live account session unavailable.');
  }
  final cleanSearch = search?.trim();
  final raw = await client
      .rpc(
        'list_staff_appointment_candidates_v1',
        params: {
          'p_organization_id': orgUuid,
          'p_search': cleanSearch == null || cleanSearch.isEmpty
              ? null
              : cleanSearch,
          'p_limit': limit,
          'p_offset': offset,
        },
      )
      .setHeader('Authorization', 'Bearer ${auth.accessToken}');
  ensureCurrent();
  return StaffAppointmentCandidatePage.parse(
    raw,
    expectedOrganizationId: orgUuid,
  );
}

Future<({String status, bool replayed})> executeAppointHeadStaff({
  required SupabaseClient client,
  required String owner,
  required String organizationId,
  required String verifiedEmail,
  required CurrentStaffSession session,
  required bool Function() current,
}) async {
  void ensureCurrent() {
    if (!current()) throw StateError('Account context changed.');
  }

  ensureCurrent();
  final orgUuid = offlineUuid(organizationId);
  final email = verifiedEmail.trim().toLowerCase();
  if (!isHnuInstitutionalEmail(email)) {
    throw const FormatException('Verified @hnu.edu.ph email required.');
  }
  final auth = await session();
  ensureCurrent();
  if (auth == null || auth.staffUserId != owner || auth.accessToken.isEmpty) {
    throw StateError('Live account session unavailable.');
  }
  final prepared = await client
      .rpc(
        'prepare_head_staff_assignment',
        params: {'p_organization_id': orgUuid, 'p_email': email},
      )
      .setHeader('Authorization', 'Bearer ${auth.accessToken}');
  ensureCurrent();
  if (prepared is! Map) {
    throw const FormatException('Invalid Staff appointment intent.');
  }
  final prepStatus = prepared['status'];
  if (prepStatus != 'intent_issued') {
    return (
      status: prepStatus is String ? prepStatus : 'unavailable',
      replayed: false,
    );
  }
  final requestId = prepared['request_id'];
  final intentToken = prepared['intent_token'];
  if (requestId is! String || intentToken is! String || intentToken.isEmpty) {
    throw const FormatException('Invalid Staff appointment intent.');
  }
  offlineUuid(requestId);
  final assigned = await client
      .rpc(
        'assign_head_staff',
        params: {
          'p_organization_id': orgUuid,
          'p_email': email,
          'p_request_id': requestId,
          'p_intent_token': intentToken,
        },
      )
      .setHeader('Authorization', 'Bearer ${auth.accessToken}');
  ensureCurrent();
  if (assigned is! Map || assigned['status'] is! String) {
    throw const FormatException('Invalid Staff appointment result.');
  }
  return (
    status: assigned['status'] as String,
    replayed: assigned['replayed'] == true,
  );
}

Future<({String status, bool replayed})> executeUpdateHeadStaff({
  required SupabaseClient client,
  required String owner,
  required String organizationId,
  required String userId,
  required bool active,
  required int expectedRevision,
  required CurrentStaffSession session,
  required bool Function() current,
}) async {
  void ensureCurrent() {
    if (!current()) throw StateError('Account context changed.');
  }

  ensureCurrent();
  final orgUuid = offlineUuid(organizationId);
  final targetUuid = offlineUuid(userId);
  if (expectedRevision <= 0) {
    throw ArgumentError.value(expectedRevision, 'expectedRevision');
  }
  final auth = await session();
  ensureCurrent();
  if (auth == null || auth.staffUserId != owner || auth.accessToken.isEmpty) {
    throw StateError('Live account session unavailable.');
  }
  final result = await client
      .rpc(
        'update_head_staff',
        params: {
          'p_organization_id': orgUuid,
          'p_user_id': targetUuid,
          'p_active': active,
          'p_expected_revision': expectedRevision,
        },
      )
      .setHeader('Authorization', 'Bearer ${auth.accessToken}');
  ensureCurrent();
  if (result is! Map || result['status'] is! String) {
    throw const FormatException('Invalid Staff update result.');
  }
  return (
    status: result['status'] as String,
    replayed: result['replayed'] == true,
  );
}
