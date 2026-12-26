import 'package:supabase_flutter/supabase_flutter.dart';

import 'offline_capture.dart';
import 'scan_ingestion.dart';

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
