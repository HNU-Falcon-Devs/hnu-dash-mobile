import 'package:supabase_flutter/supabase_flutter.dart';

import 'offline_capture.dart';
import 'scan_ingestion.dart';

/// Consumer for proposed Backend PR #57 (`DASH-MOBILE-UX2-BACKEND-001`)
/// additive read-only organization projections:
/// - `list_organization_event_summaries_v1`
/// - `list_organization_people_v1`
///
/// These contracts remain pending S00 release and are strictly presentation-only:
/// they never grant capture, prepare, upload, or membership authority, and
/// responses are retained only in same-account session memory (never persisted).

enum OrganizationReadFailureKind {
  contractNotReleased,
  accessDenied,
  unavailable,
}

class OrganizationReadException implements Exception {
  const OrganizationReadException(this.kind, this.message);

  final OrganizationReadFailureKind kind;
  final String message;

  @override
  String toString() => 'OrganizationReadException($kind): $message';
}

/// Minimal authorized organization event summary (D01 / Backend PR #57).
///
/// Never route unassigned summaries (`assigned == false`) into operational
/// discovery or attendance capture flows.
class OrganizationEventSummary {
  const OrganizationEventSummary({
    required this.eventId,
    required this.organizationId,
    required this.policyVersion,
    required this.title,
    required this.startsAt,
    required this.endsAt,
    required this.state,
    required this.assigned,
  });

  final String eventId;
  final String organizationId;
  final int policyVersion;
  final String title;
  final DateTime startsAt;
  final DateTime endsAt;
  final String state;
  final bool assigned;

  factory OrganizationEventSummary.parse(
    Object? raw, {
    required String expectedOrganizationId,
  }) {
    const fields = {
      'event_id',
      'organization_id',
      'policy_version',
      'title',
      'starts_at',
      'ends_at',
      'state',
      'assigned',
    };
    const allowedStates = {
      'DRAFT',
      'OPEN',
      'SYNCING',
      'FINALIZED',
      'LOCKED',
      'CLOSED',
    };
    if (raw is! Map ||
        raw.length != fields.length ||
        !fields.every(raw.containsKey)) {
      throw const FormatException('Invalid organization event summary.');
    }
    final eventId = offlineUuid(raw['event_id']);
    final organizationId = offlineUuid(raw['organization_id']);
    if (organizationId != expectedOrganizationId) {
      throw const FormatException('Unexpected organization in event summary.');
    }
    final policyVersion = raw['policy_version'];
    final title = raw['title'];
    final state = raw['state'];
    final assigned = raw['assigned'];
    if ((policyVersion != 1 && policyVersion != 2) ||
        title is! String ||
        title.trim().isEmpty ||
        state is! String ||
        !allowedStates.contains(state) ||
        assigned is! bool) {
      throw const FormatException('Invalid organization event summary.');
    }
    final startsAt = offlineInstant(raw['starts_at']);
    final endsAt = offlineInstant(raw['ends_at']);
    return OrganizationEventSummary(
      eventId: eventId,
      organizationId: organizationId,
      policyVersion: policyVersion as int,
      title: title,
      startsAt: startsAt,
      endsAt: endsAt,
      state: state,
      assigned: assigned,
    );
  }
}

/// Minimal authorized People directory entry (D02, D03 / Backend PR #57).
///
/// Only `role` (`leader` or `staff`) and optional authoritative `fullName` are
/// projected. Never substitute email, student ID, or Auth metadata when null.
class OrganizationPerson {
  const OrganizationPerson({required this.role, this.fullName});

  final String role;
  final String? fullName;

  bool get isHead => role == 'leader';

  String get roleDisplayLabel => isHead ? 'Head' : 'Staff';

  String get displayName {
    final trimmed = fullName?.trim();
    if (trimmed == null || trimmed.isEmpty) return 'Name unavailable';
    return trimmed;
  }

  factory OrganizationPerson.parse(Object? raw) {
    const fields = {'role', 'full_name'};
    if (raw is! Map ||
        raw.length != fields.length ||
        !fields.every(raw.containsKey)) {
      throw const FormatException('Invalid organization person entry.');
    }
    final role = raw['role'];
    final fullName = raw['full_name'];
    if ((role != 'leader' && role != 'staff') ||
        (fullName != null && fullName is! String)) {
      throw const FormatException('Invalid organization person entry.');
    }
    final trimmed = (fullName as String?)?.trim();
    return OrganizationPerson(
      role: role as String,
      fullName: (trimmed == null || trimmed.isEmpty) ? null : trimmed,
    );
  }
}

abstract interface class OrganizationReadsGateway {
  Future<List<OrganizationEventSummary>> organizationEventSummaries(
    String owner,
    String organizationId,
    bool Function() current,
  );

  Future<List<OrganizationPerson>> organizationPeople(
    String owner,
    String organizationId,
    bool Function() current,
  );
}

typedef OrganizationReadRpc = Future<Object?> Function(
  String functionName,
  Map<String, dynamic> params,
  String bearer,
);

OrganizationReadException _classifyRpcError(Object error) {
  if (error is OrganizationReadException) return error;
  if (error is PostgrestException) {
    final code = error.code ?? '';
    if (code == 'PGRST202' || code == '42883' || code == '404') {
      return const OrganizationReadException(
        OrganizationReadFailureKind.contractNotReleased,
        'This list is not available yet.',
      );
    }
    if (code == '42501') {
      return const OrganizationReadException(
        OrganizationReadFailureKind.accessDenied,
        'Your organization access needs to be updated. Contact your organization Head.',
      );
    }
  }
  return const OrganizationReadException(
    OrganizationReadFailureKind.unavailable,
    'Could not load organization details. Check your internet connection and try again.',
  );
}

Future<List<OrganizationEventSummary>> readOrganizationEventSummaries({
  required String owner,
  required String organizationId,
  required CurrentStaffSession session,
  required bool Function() current,
  required OrganizationReadRpc rpc,
  int pageSize = 100,
}) async {
  void ensureCurrent() {
    if (!current()) throw StateError('Account context changed.');
  }

  ensureCurrent();
  final orgUuid = offlineUuid(organizationId);
  if (pageSize < 1 || pageSize > 100) {
    throw RangeError.range(pageSize, 1, 100, 'pageSize');
  }
  final auth = await session();
  ensureCurrent();
  if (auth == null || auth.staffUserId != owner || auth.accessToken.isEmpty) {
    throw StateError('Live account session unavailable.');
  }

  final items = <OrganizationEventSummary>[];
  final seen = <String>{};
  var offset = 0;
  try {
    while (true) {
      ensureCurrent();
      final raw = await rpc('list_organization_event_summaries_v1', {
        'p_organization_id': orgUuid,
        'p_limit': pageSize,
        'p_offset': offset,
      }, auth.accessToken);
      ensureCurrent();
      if (raw is! List) {
        throw const FormatException('Expected event summary list.');
      }
      for (final row in raw) {
        final summary = OrganizationEventSummary.parse(
          row,
          expectedOrganizationId: orgUuid,
        );
        if (seen.add(summary.eventId)) {
          items.add(summary);
        }
      }
      if (raw.length < pageSize) break;
      offset += raw.length;
    }
    return List.unmodifiable(items);
  } on StateError {
    rethrow;
  } on FormatException {
    rethrow;
  } catch (error) {
    ensureCurrent();
    throw _classifyRpcError(error);
  }
}

Future<List<OrganizationPerson>> readOrganizationPeople({
  required String owner,
  required String organizationId,
  required CurrentStaffSession session,
  required bool Function() current,
  required OrganizationReadRpc rpc,
  int pageSize = 100,
}) async {
  void ensureCurrent() {
    if (!current()) throw StateError('Account context changed.');
  }

  ensureCurrent();
  final orgUuid = offlineUuid(organizationId);
  if (pageSize < 1 || pageSize > 100) {
    throw RangeError.range(pageSize, 1, 100, 'pageSize');
  }
  final auth = await session();
  ensureCurrent();
  if (auth == null || auth.staffUserId != owner || auth.accessToken.isEmpty) {
    throw StateError('Live account session unavailable.');
  }

  final items = <OrganizationPerson>[];
  var offset = 0;
  try {
    while (true) {
      ensureCurrent();
      final raw = await rpc('list_organization_people_v1', {
        'p_organization_id': orgUuid,
        'p_limit': pageSize,
        'p_offset': offset,
      }, auth.accessToken);
      ensureCurrent();
      if (raw is! List) {
        throw const FormatException('Expected organization people list.');
      }
      for (final row in raw) {
        items.add(OrganizationPerson.parse(row));
      }
      if (raw.length < pageSize) break;
      offset += raw.length;
    }
    return List.unmodifiable(items);
  } on StateError {
    rethrow;
  } on FormatException {
    rethrow;
  } catch (error) {
    ensureCurrent();
    throw _classifyRpcError(error);
  }
}
