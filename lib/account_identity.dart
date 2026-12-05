import 'package:supabase_flutter/supabase_flutter.dart';

import 'offline_capture.dart';
import 'scan_ingestion.dart';

/// Presentation only. The Backend still authorizes every event operation.
class AccountIdentity {
  const AccountIdentity._(this.email, this.studentName, this.affiliations);

  final String email;
  final String? studentName;
  final List<({String organizationId, String role})> affiliations;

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
    return AccountIdentity._(email, name, List.unmodifiable(affiliations));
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
  return AccountIdentity.parse(raw, owner);
}
