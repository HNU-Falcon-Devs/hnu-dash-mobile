import 'package:supabase_flutter/supabase_flutter.dart';

import 'account_identity.dart';
import 'entry_v2.dart';
import 'offline_capture.dart';
import 'scan_ingestion.dart';

/// Organization Head Staff revocation & A2 event management models, strict
/// parsers, and pinned-bearer RPC helpers matching Backend R4 migrations.
///
/// Platform Admin-exclusive operations (population editing, Head succession,
/// legacy reconciliation) remain Web-only and are intentionally excluded here.

const _manilaOffset = Duration(hours: 8);

/// Formats centavos as Philippine peso string (e.g. `1500` -> `₱15.00`).
String formatCentavos(int centavos) {
  final pesos = centavos ~/ 100;
  final rem = (centavos % 100).abs().toString().padLeft(2, '0');
  return '₱$pesos.$rem';
}

/// Converts a UTC/any [DateTime] into a wall-clock Manila `DateTime` value
/// whose `year/month/day/hour/minute` reflect `Asia/Manila` (`+08:00`).
DateTime toManilaWallClock(DateTime value) {
  final shifted = value.toUtc().add(_manilaOffset);
  return DateTime(
    shifted.year,
    shifted.month,
    shifted.day,
    shifted.hour,
    shifted.minute,
  );
}

/// Converts a Manila wall-clock date/time (`+08:00`) into a UTC [DateTime].
DateTime manilaWallClockToUtc(DateTime wallClock) => DateTime.utc(
  wallClock.year,
  wallClock.month,
  wallClock.day,
  wallClock.hour,
  wallClock.minute,
).subtract(_manilaOffset);

/// Formats a UTC/any [DateTime] as a concise Manila date-time string.
String formatManilaDateTime(DateTime value) {
  final m = toManilaWallClock(value);
  String p(int n) => n.toString().padLeft(2, '0');
  return '${m.year}-${p(m.month)}-${p(m.day)} ${p(m.hour)}:${p(m.minute)} PHT';
}

int _parsePositiveBigInt(Object? raw, {required String field}) {
  if (raw is int && raw > 0) return raw;
  if (raw is String && RegExp(r'^[1-9][0-9]{0,17}$').hasMatch(raw)) {
    final parsed = int.tryParse(raw);
    if (parsed != null && parsed > 0) return parsed;
  }
  throw FormatException('Invalid $field.');
}

int _parseNonNegativeInt(Object? raw, {required String field}) {
  if (raw is int && raw >= 0) return raw;
  if (raw is String && RegExp(r'^(0|[1-9][0-9]{0,17})$').hasMatch(raw)) {
    final parsed = int.tryParse(raw);
    if (parsed != null && parsed >= 0) return parsed;
  }
  throw FormatException('Invalid $field.');
}

/// Collision-resistant short identifier for fallback Staff labels and
/// disambiguating distinct Staff members who share the same full name.
String shortDistinctStaffId(String userId) {
  final trimmed = userId.trim();
  if (trimmed.length <= 16) return trimmed;
  return '${trimmed.substring(0, 8)}…${trimmed.substring(trimmed.length - 8)}';
}

/// Returns the trimmed [fullName] when available, or a collision-resistant
/// fallback label incorporating both prefix and suffix of [userId].
String formatStaffDisplayName(String userId, {String? fullName}) {
  final trimmed = fullName?.trim();
  if (trimmed != null && trimmed.isNotEmpty) return trimmed;
  return 'Staff · ${shortDistinctStaffId(userId)}';
}

/// Resolves display labels for [userIds] so distinct Staff members remain
/// distinguishable even when names are missing or duplicated.
Map<String, String> resolveDistinctStaffLabels(
  Iterable<String> userIds,
  Map<String, String> namesByUserId,
) {
  final uniqueIds = userIds.toSet();
  final baseById = <String, String>{};
  final hasNameById = <String, bool>{};
  final baseCounts = <String, int>{};

  for (final id in uniqueIds) {
    final trimmedName = namesByUserId[id]?.trim();
    final hasName = trimmedName != null && trimmedName.isNotEmpty;
    final base = hasName ? trimmedName : formatStaffDisplayName(id);
    baseById[id] = base;
    hasNameById[id] = hasName;
    final key = base.toLowerCase();
    baseCounts[key] = (baseCounts[key] ?? 0) + 1;
  }

  final candidateById = <String, String>{};
  final candidateCounts = <String, int>{};
  for (final id in uniqueIds) {
    final base = baseById[id]!;
    final candidate = (baseCounts[base.toLowerCase()] ?? 0) <= 1
        ? base
        : hasNameById[id]!
        ? '$base (${shortDistinctStaffId(id)})'
        : 'Staff · ${id.trim()}';
    candidateById[id] = candidate;
    final key = candidate.toLowerCase();
    candidateCounts[key] = (candidateCounts[key] ?? 0) + 1;
  }

  return {
    for (final id in uniqueIds)
      id: (candidateCounts[candidateById[id]!.toLowerCase()] ?? 0) <= 1
          ? candidateById[id]!
          : hasNameById[id]!
          ? '${baseById[id]!} (${id.trim()})'
          : 'Staff · ${id.trim()}',
  };
}

/// Active/inactive membership entry read from `public.organization_memberships`
/// and optionally enriched with display name from `list_staff_candidates_v1`.
class ManagedStaffMember {
  const ManagedStaffMember({
    required this.userId,
    required this.role,
    required this.active,
    required this.revision,
    this.fullName,
  });

  final String userId;
  final String? fullName;
  final String role;
  final bool active;
  final int revision;

  bool get isHead => role == 'leader';

  String get displayName => formatStaffDisplayName(userId, fullName: fullName);

  factory ManagedStaffMember.parse(
    Object? raw, {
    String? expectedOrganizationId,
    String? fullName,
  }) {
    if (raw is! Map) {
      throw const FormatException('Invalid organization membership row.');
    }
    if (expectedOrganizationId != null &&
        raw['organization_id'] != expectedOrganizationId) {
      throw const FormatException('Unexpected organization in membership row.');
    }
    final userId = offlineUuid(raw['user_id']);
    final role = raw['role'];
    final active = raw['active'];
    if ((role != 'leader' && role != 'staff') || active is! bool) {
      throw const FormatException('Invalid organization membership row.');
    }
    final revision = _parsePositiveBigInt(
      raw['revision'],
      field: 'membership revision',
    );
    final trimmed = fullName?.trim();
    return ManagedStaffMember(
      userId: userId,
      role: role as String,
      active: active,
      revision: revision,
      fullName: (trimmed == null || trimmed.isEmpty) ? null : trimmed,
    );
  }
}

/// Program + year-level pair in `get_organization_population_v2()` and A2 audiences.
class OrgPopulationPair {
  const OrgPopulationPair({required this.programCode, required this.yearLevel});

  final String programCode;
  final int yearLevel;

  String get label => '$programCode Year $yearLevel';

  String get key => '$programCode:$yearLevel';

  Map<String, Object> toJson() => {
    'program_code': programCode,
    'year_level': yearLevel,
  };

  factory OrgPopulationPair.parse(Object? raw) {
    if (raw is! Map ||
        raw.length != 2 ||
        !raw.containsKey('program_code') ||
        !raw.containsKey('year_level')) {
      throw const FormatException('Invalid population pair.');
    }
    final code = raw['program_code'];
    final year = raw['year_level'];
    if (code is! String ||
        code.trim().isEmpty ||
        year is! int ||
        year < 1 ||
        year > 10) {
      throw const FormatException('Invalid population pair.');
    }
    return OrgPopulationPair(programCode: code.trim(), yearLevel: year);
  }

  @override
  bool operator ==(Object other) =>
      other is OrgPopulationPair &&
      other.programCode == programCode &&
      other.yearLevel == yearLevel;

  @override
  int get hashCode => Object.hash(programCode, yearLevel);
}

/// Audience configuration for one category (`regular` or `officer`).
class EventAudienceCategory {
  const EventAudienceCategory({required this.mode, required this.pairs});

  final String mode; // 'disabled' | 'selected' | 'all_eligible'
  final List<OrgPopulationPair> pairs;

  const EventAudienceCategory.disabled() : mode = 'disabled', pairs = const [];

  const EventAudienceCategory.allEligible()
    : mode = 'all_eligible',
      pairs = const [];

  factory EventAudienceCategory.selected(List<OrgPopulationPair> pairs) {
    if (pairs.isEmpty) {
      throw const FormatException(
        'Selected audience mode requires at least one population pair.',
      );
    }
    return EventAudienceCategory(
      mode: 'selected',
      pairs: List.unmodifiable(pairs),
    );
  }

  Map<String, Object> toJson() => {
    'mode': mode,
    'pairs': pairs.map((p) => p.toJson()).toList(),
  };

  String describe() {
    switch (mode) {
      case 'disabled':
        return 'None';
      case 'all_eligible':
        return 'All eligible';
      case 'selected':
        return pairs.map((p) => p.label).join(', ');
      default:
        return mode;
    }
  }

  factory EventAudienceCategory.parse(
    Object? raw, {
    required bool allowAllEligible,
  }) {
    if (raw is! Map ||
        raw.length != 2 ||
        !raw.containsKey('mode') ||
        !raw.containsKey('pairs')) {
      throw const FormatException('Invalid audience category.');
    }
    final mode = raw['mode'];
    final rawPairs = raw['pairs'];
    if (mode is! String || rawPairs is! List) {
      throw const FormatException('Invalid audience category.');
    }
    if (mode != 'disabled' && mode != 'selected' && mode != 'all_eligible') {
      throw const FormatException('Invalid audience mode.');
    }
    if (!allowAllEligible && mode == 'all_eligible') {
      throw const FormatException('Invalid regular audience mode.');
    }
    final pairs = rawPairs.map(OrgPopulationPair.parse).toList();
    if ((mode == 'selected') != pairs.isNotEmpty) {
      throw const FormatException('Inconsistent audience pairs.');
    }
    return EventAudienceCategory(mode: mode, pairs: List.unmodifiable(pairs));
  }
}

/// Event obligation audience (`regular` + `officer`).
class EventAudience {
  const EventAudience({required this.regular, required this.officer});

  final EventAudienceCategory regular;
  final EventAudienceCategory officer;

  Map<String, Object> toJson() => {
    'regular': regular.toJson(),
    'officer': officer.toJson(),
  };

  String describe() =>
      'Regular: ${regular.describe()} · Officers: ${officer.describe()}';

  bool get hasAnyCategory =>
      regular.mode != 'disabled' || officer.mode != 'disabled';

  factory EventAudience.parse(Object? raw) {
    if (raw is! Map ||
        raw.length != 2 ||
        !raw.containsKey('regular') ||
        !raw.containsKey('officer')) {
      throw const FormatException('Invalid event audience.');
    }
    final regular = EventAudienceCategory.parse(
      raw['regular'],
      allowAllEligible: false,
    );
    final officer = EventAudienceCategory.parse(
      raw['officer'],
      allowAllEligible: true,
    );
    if (regular.mode == 'disabled' && officer.mode == 'disabled') {
      throw const FormatException(
        'At least one audience category must be enabled.',
      );
    }
    return EventAudience(regular: regular, officer: officer);
  }
}

/// Event item returned inside `list_managed_events_obligations_v2().items`.
class ManagedEventItem {
  const ManagedEventItem({
    required this.eventId,
    required this.organizationId,
    required this.policyVersion,
    required this.obligationVersion,
    required this.title,
    required this.startsAt,
    required this.endsAt,
    required this.state,
    required this.audience,
    this.rosterFrozenAt,
    this.openedAt,
    this.closedAt,
    this.syncDeadline,
  });

  final String eventId;
  final String organizationId;
  final int policyVersion;
  final int obligationVersion;
  final String title;
  final DateTime startsAt;
  final DateTime endsAt;
  final String state;
  final DateTime? rosterFrozenAt;
  final DateTime? openedAt;
  final DateTime? closedAt;
  final DateTime? syncDeadline;
  final EventAudience audience;

  static const _allowedStates = {
    'DRAFT',
    'OPEN',
    'SYNCING',
    'FINALIZED',
    'LOCKED',
    'CLOSED',
  };

  factory ManagedEventItem.parse(
    Object? raw, {
    String? expectedOrganizationId,
  }) {
    if (raw is! Map) {
      throw const FormatException('Invalid managed event item.');
    }
    final eventId = offlineUuid(raw['event_id']);
    final organizationId = offlineUuid(raw['organization_id']);
    if (expectedOrganizationId != null &&
        organizationId != expectedOrganizationId) {
      throw const FormatException('Unexpected organization in managed event.');
    }
    final policyVersion = raw['policy_version'];
    final obligationVersion = raw['obligation_version'];
    final title = raw['title'];
    final state = raw['state'];
    if (policyVersion != 2 ||
        obligationVersion != 2 ||
        title is! String ||
        title.trim().isEmpty ||
        state is! String ||
        !_allowedStates.contains(state)) {
      throw const FormatException('Invalid managed event item.');
    }
    return ManagedEventItem(
      eventId: eventId,
      organizationId: organizationId,
      policyVersion: policyVersion as int,
      obligationVersion: obligationVersion as int,
      title: title,
      startsAt: offlineInstant(raw['starts_at']),
      endsAt: offlineInstant(raw['ends_at']),
      state: state,
      rosterFrozenAt: raw['roster_frozen_at'] == null
          ? null
          : offlineInstant(raw['roster_frozen_at']),
      openedAt: raw['opened_at'] == null
          ? null
          : offlineInstant(raw['opened_at']),
      closedAt: raw['closed_at'] == null
          ? null
          : offlineInstant(raw['closed_at']),
      syncDeadline: raw['sync_deadline'] == null
          ? null
          : offlineInstant(raw['sync_deadline']),
      audience: EventAudience.parse(raw['audience']),
    );
  }
}

/// Paginated response from `list_managed_events_obligations_v2`.
class ManagedEventPage {
  const ManagedEventPage({
    required this.organizationId,
    required this.creationEnabled,
    required this.total,
    required this.items,
  });

  final String organizationId;
  final bool creationEnabled;
  final int total;
  final List<ManagedEventItem> items;

  factory ManagedEventPage.parse(
    Object? raw, {
    String? expectedOrganizationId,
  }) {
    if (raw is! Map) {
      throw const FormatException('Invalid managed events page.');
    }
    if (raw['policy_version'] != 2 || raw['obligation_version'] != 2) {
      throw const FormatException('Unsupported managed events version.');
    }
    final organizationId = offlineUuid(raw['organization_id']);
    if (expectedOrganizationId != null &&
        organizationId != expectedOrganizationId) {
      throw const FormatException('Unexpected organization in managed events.');
    }
    final creationEnabled = raw['creation_enabled'];
    final rawItems = raw['items'];
    if (creationEnabled is! bool || rawItems is! List) {
      throw const FormatException('Invalid managed events page.');
    }
    final total = _parseNonNegativeInt(raw['total'], field: 'events total');
    final items = rawItems
        .map(
          (item) => ManagedEventItem.parse(
            item,
            expectedOrganizationId: organizationId,
          ),
        )
        .toList();
    return ManagedEventPage(
      organizationId: organizationId,
      creationEnabled: creationEnabled,
      total: total,
      items: List.unmodifiable(items),
    );
  }
}

/// Checkpoint with A2 obligation rules from `get_managed_event_obligations_v2`.
class ManagedCheckpoint {
  const ManagedCheckpoint({
    required this.checkpointId,
    required this.label,
    required this.direction,
    required this.sortOrder,
    required this.opensAt,
    required this.closesAt,
    required this.regularRequired,
    required this.regularRateCentavos,
    required this.officerRequired,
    required this.officerRateCentavos,
  });

  final String checkpointId;
  final String label;
  final String direction; // 'IN' | 'OUT'
  final int sortOrder;
  final DateTime opensAt;
  final DateTime closesAt;
  final bool regularRequired;
  final int regularRateCentavos;
  final bool officerRequired;
  final int officerRateCentavos;

  factory ManagedCheckpoint.parse(Object? raw) {
    if (raw is! Map) {
      throw const FormatException('Invalid managed checkpoint.');
    }
    final checkpointId = offlineUuid(raw['checkpoint_id']);
    final label = raw['label'];
    final direction = raw['direction'];
    final sortOrder = raw['sort_order'];
    final regularRequired = raw['regular_required'];
    final regularRate = raw['regular_rate_centavos'];
    final officerRequired = raw['officer_required'];
    final officerRate = raw['officer_rate_centavos'];
    if (label is! String ||
        label.trim().isEmpty ||
        (direction != 'IN' && direction != 'OUT') ||
        sortOrder is! int ||
        sortOrder < 0 ||
        regularRequired is! bool ||
        regularRate is! int ||
        regularRate < 0 ||
        regularRate > 1000000 ||
        officerRequired is! bool ||
        officerRate is! int ||
        officerRate < 0 ||
        officerRate > 1000000) {
      throw const FormatException('Invalid managed checkpoint.');
    }
    return ManagedCheckpoint(
      checkpointId: checkpointId,
      label: label,
      direction: direction as String,
      sortOrder: sortOrder,
      opensAt: offlineInstant(raw['opens_at']),
      closesAt: offlineInstant(raw['closes_at']),
      regularRequired: regularRequired,
      regularRateCentavos: regularRate,
      officerRequired: officerRequired,
      officerRateCentavos: officerRate,
    );
  }
}

/// Capabilities object inside `get_managed_event_obligations_v2`.
class EventCapabilities {
  const EventCapabilities({
    required this.canEdit,
    required this.canFreeze,
    required this.canAssign,
    required this.canOpen,
  });

  final bool canEdit;
  final bool canFreeze;
  final bool canAssign;
  final bool canOpen;

  factory EventCapabilities.parse(Object? raw) {
    if (raw is! Map ||
        raw['can_edit'] is! bool ||
        raw['can_freeze'] is! bool ||
        raw['can_assign'] is! bool ||
        raw['can_open'] is! bool) {
      throw const FormatException('Invalid event capabilities.');
    }
    return EventCapabilities(
      canEdit: raw['can_edit'] as bool,
      canFreeze: raw['can_freeze'] as bool,
      canAssign: raw['can_assign'] as bool,
      canOpen: raw['can_open'] as bool,
    );
  }
}

/// Full A2 managed event detail from `get_managed_event_obligations_v2`.
class ManagedEventDetail {
  const ManagedEventDetail({
    required this.item,
    required this.actorId,
    required this.role,
    required this.checkpoints,
    required this.rosterCount,
    required this.activeAssignmentCount,
    required this.preparedAssignmentCount,
    required this.capabilities,
  });

  final ManagedEventItem item;
  final String actorId;
  final String role;
  final List<ManagedCheckpoint> checkpoints;
  final int? rosterCount;
  final int activeAssignmentCount;
  final int preparedAssignmentCount;
  final EventCapabilities capabilities;

  String get eventId => item.eventId;
  String get organizationId => item.organizationId;
  String get title => item.title;
  String get state => item.state;
  DateTime get startsAt => item.startsAt;
  DateTime get endsAt => item.endsAt;
  EventAudience get audience => item.audience;

  factory ManagedEventDetail.parse(Object? raw) {
    if (raw is! Map) {
      throw const FormatException('Invalid managed event detail.');
    }
    final item = ManagedEventItem.parse(raw);
    final actorId = offlineUuid(raw['actor_id']);
    final role = raw['role'];
    final rawCheckpoints = raw['checkpoints'];
    final rawRosterCount = raw['roster_count'];
    if ((role != 'head' && role != 'admin' && role != 'head_admin') ||
        rawCheckpoints is! List) {
      throw const FormatException('Invalid managed event detail.');
    }
    final rosterCount = rawRosterCount == null
        ? null
        : _parseNonNegativeInt(rawRosterCount, field: 'roster_count');
    final activeCount = _parseNonNegativeInt(
      raw['active_assignment_count'],
      field: 'active_assignment_count',
    );
    final preparedCount = _parseNonNegativeInt(
      raw['prepared_assignment_count'],
      field: 'prepared_assignment_count',
    );
    final checkpoints = rawCheckpoints.map(ManagedCheckpoint.parse).toList();
    return ManagedEventDetail(
      item: item,
      actorId: actorId,
      role: role as String,
      checkpoints: List.unmodifiable(checkpoints),
      rosterCount: rosterCount,
      activeAssignmentCount: activeCount,
      preparedAssignmentCount: preparedCount,
      capabilities: EventCapabilities.parse(raw['capabilities']),
    );
  }
}

/// Summary from `preview_event_obligations_v2`.
class ObligationPreview {
  const ObligationPreview({
    required this.eventId,
    required this.previewToken,
    required this.total,
    required this.regularCount,
    required this.officerCount,
    required this.unresolvedOfficerCount,
    required this.canFreeze,
  });

  final String eventId;
  final String previewToken;
  final int total;
  final int regularCount;
  final int officerCount;
  final int unresolvedOfficerCount;
  final bool canFreeze;

  factory ObligationPreview.parse(Object? raw, {String? expectedEventId}) {
    if (raw is! Map) {
      throw const FormatException('Invalid obligation preview.');
    }
    if (raw['policy_version'] != 2 || raw['obligation_version'] != 2) {
      throw const FormatException('Unsupported obligation preview version.');
    }
    final eventId = offlineUuid(raw['event_id']);
    if (expectedEventId != null && eventId != expectedEventId) {
      throw const FormatException('Unexpected event in obligation preview.');
    }
    final token = raw['preview_token'];
    final canFreeze = raw['can_freeze'];
    if (token is! String || token.isEmpty || canFreeze is! bool) {
      throw const FormatException('Invalid obligation preview.');
    }
    return ObligationPreview(
      eventId: eventId,
      previewToken: token,
      total: _parseNonNegativeInt(raw['total'], field: 'total'),
      regularCount: _parseNonNegativeInt(
        raw['regular_count'],
        field: 'regular_count',
      ),
      officerCount: _parseNonNegativeInt(
        raw['officer_count'],
        field: 'officer_count',
      ),
      unresolvedOfficerCount: _parseNonNegativeInt(
        raw['unresolved_officer_count'],
        field: 'unresolved_officer_count',
      ),
      canFreeze: canFreeze,
    );
  }
}

/// Event assignment row from `get_event_offline_preparations_v2`.
class EventStaffAssignment {
  const EventStaffAssignment({
    required this.assignmentId,
    required this.staffUserId,
    required this.assignedAt,
    this.revokedAt,
    this.preparationId,
    this.issuedAt,
    this.uploadedCount,
  });

  final String assignmentId;
  final String staffUserId;
  final DateTime assignedAt;
  final DateTime? revokedAt;
  final String? preparationId;
  final DateTime? issuedAt;
  final int? uploadedCount;

  bool get isActive => revokedAt == null;
  bool get isPrepared => preparationId != null;

  factory EventStaffAssignment.parse(Object? raw) {
    if (raw is! Map) {
      throw const FormatException('Invalid event staff assignment.');
    }
    final assignmentId = offlineUuid(raw['assignment_id']);
    final staffUserId = offlineUuid(raw['staff_user_id']);
    final prepRaw = raw['preparation_id'];
    final uploadedRaw = raw['uploaded_count'];
    return EventStaffAssignment(
      assignmentId: assignmentId,
      staffUserId: staffUserId,
      assignedAt: offlineInstant(raw['assigned_at']),
      revokedAt: raw['revoked_at'] == null
          ? null
          : offlineInstant(raw['revoked_at']),
      preparationId: prepRaw == null ? null : offlineUuid(prepRaw),
      issuedAt: raw['issued_at'] == null
          ? null
          : offlineInstant(raw['issued_at']),
      uploadedCount: uploadedRaw == null
          ? null
          : _parseNonNegativeInt(uploadedRaw, field: 'uploaded_count'),
    );
  }
}

/// Candidate item from `list_staff_candidates_v1`.
class EventStaffCandidate {
  const EventStaffCandidate({required this.userId, this.fullName});

  final String userId;
  final String? fullName;

  String get displayName => formatStaffDisplayName(userId, fullName: fullName);

  factory EventStaffCandidate.parse(Object? raw) {
    if (raw is! Map ||
        !raw.containsKey('user_id') ||
        !raw.containsKey('full_name')) {
      throw const FormatException('Invalid event staff candidate.');
    }
    final userId = offlineUuid(raw['user_id']);
    final rawName = raw['full_name'];
    if (rawName != null && rawName is! String) {
      throw const FormatException('Invalid event staff candidate name.');
    }
    final trimmed = (rawName as String?)?.trim();
    return EventStaffCandidate(
      userId: userId,
      fullName: (trimmed == null || trimmed.isEmpty) ? null : trimmed,
    );
  }
}

/// Gateway contract for Head-only organization Staff revocation & A2 event management.
abstract interface class HeadEventManagementGateway {
  Future<List<ManagedStaffMember>> listManagedStaff(
    String owner,
    String organizationId,
    bool Function() current,
  );

  Future<List<OrgPopulationPair>> getOrganizationPopulation(
    String owner,
    String organizationId,
    bool Function() current,
  );

  Future<ManagedEventPage> listManagedEvents(
    String owner,
    String organizationId, {
    int limit = 100,
    int offset = 0,
    required bool Function() current,
  });

  Future<ManagedEventDetail> getManagedEvent(
    String owner,
    String eventId,
    bool Function() current,
  );

  Future<({String eventId, bool replayed})> createManagedEvent({
    required String owner,
    required String organizationId,
    required String requestId,
    required String title,
    required DateTime startsAt,
    required DateTime endsAt,
    required EventAudience audience,
    required bool Function() current,
  });

  Future<void> updateDraftManagedEvent({
    required String owner,
    required String eventId,
    required String title,
    required DateTime startsAt,
    required DateTime endsAt,
    required EventAudience audience,
    required bool Function() current,
  });

  Future<ManagedCheckpoint> saveManagedCheckpoint({
    required String owner,
    required String eventId,
    required String checkpointId,
    required String mode, // 'create' | 'update'
    required String label,
    required String direction, // 'IN' | 'OUT'
    required DateTime opensAt,
    required DateTime closesAt,
    required int sortOrder,
    required bool regularRequired,
    required int regularRateCentavos,
    required bool officerRequired,
    required int officerRateCentavos,
    required bool Function() current,
  });

  Future<void> deleteManagedCheckpoint({
    required String owner,
    required String eventId,
    required String checkpointId,
    required bool Function() current,
  });

  Future<ObligationPreview> previewEventObligations(
    String owner,
    String eventId,
    bool Function() current,
  );

  Future<({int rosterCount, DateTime frozenAt})> freezeEventObligations({
    required String owner,
    required String eventId,
    required String expectedToken,
    required bool Function() current,
  });

  Future<({String eventState, DateTime openedAt})> openManagedEvent({
    required String owner,
    required String eventId,
    required bool acknowledgeNoPreparedStaff,
    required bool Function() current,
  });

  Future<List<EventStaffAssignment>> listEventStaffAssignments(
    String owner,
    String eventId,
    bool Function() current,
  );

  Future<List<EventStaffCandidate>> listEventStaffCandidates(
    String owner,
    String organizationId,
    String eventId,
    bool Function() current,
  );

  Future<List<EventStaffCandidate>> listSettlementStaffCandidates(
    String owner,
    String organizationId, {
    int limit = 100,
    int offset = 0,
    required bool Function() current,
  });

  Future<({String assignmentId})> assignEventStaff({
    required String owner,
    required String eventId,
    required String staffUserId,
    required bool Function() current,
  });

  Future<void> revokeEventStaff({
    required String owner,
    required String assignmentId,
    required bool Function() current,
  });
}

Future<StaffScanSession> _requirePinnedSession({
  required String owner,
  required CurrentStaffSession session,
  required bool Function() current,
}) async {
  if (!current()) throw StateError('Account context changed.');
  final auth = await session();
  if (!current()) throw StateError('Account context changed.');
  if (auth == null || auth.staffUserId != owner || auth.accessToken.isEmpty) {
    throw StateError('Live account session unavailable.');
  }
  return auth;
}

/// Reads one page of eligible Staff from `list_staff_candidates_v1(p_purpose: 'settlement')`.
Future<List<EventStaffCandidate>> readSettlementStaffCandidatesV1({
  required SupabaseClient client,
  required String owner,
  required String organizationId,
  required CurrentStaffSession session,
  required bool Function() current,
  int limit = 100,
  int offset = 0,
}) async {
  final orgUuid = offlineUuid(organizationId);
  if (limit < 1 || limit > 100 || offset < 0) {
    throw RangeError('Invalid settlement Staff candidate pagination.');
  }
  final auth = await _requirePinnedSession(
    owner: owner,
    session: session,
    current: current,
  );
  final raw = await pinnedV2DiscoveryRpc(client, 'list_staff_candidates_v1', {
    'p_organization_id': orgUuid,
    'p_purpose': 'settlement',
    'p_event_id': null,
    'p_limit': limit,
    'p_offset': offset,
  }, auth.accessToken);
  if (!current()) throw StateError('Account context changed.');
  if (raw is! List) {
    throw const FormatException('Invalid settlement staff candidates.');
  }
  return List.unmodifiable(raw.map(EventStaffCandidate.parse).toList());
}

/// Paginates authorized settlement and appointment candidate lookups until all
/// [targetUserIds] are resolved or available pages are exhausted.
/// Fails closed if [current] becomes false mid-pagination.
Future<Map<String, String>> resolveAuthorizedStaffNames({
  required Set<String> targetUserIds,
  Map<String, String> initialNames = const {},
  Future<List<EventStaffCandidate>> Function(int limit, int offset)?
  loadSettlementPage,
  Future<StaffAppointmentCandidatePage> Function(int limit, int offset)?
  loadAppointmentPage,
  bool Function()? current,
  int pageSize = 100,
}) async {
  if (pageSize < 1 || pageSize > 100) {
    throw RangeError.range(pageSize, 1, 100, 'pageSize');
  }
  void ensureCurrent() {
    if (current != null && !current()) {
      throw StateError('Account context changed.');
    }
  }

  ensureCurrent();
  final resolved = <String, String>{};
  initialNames.forEach((userId, name) {
    final trimmed = name.trim();
    if (trimmed.isNotEmpty) resolved[userId] = trimmed;
  });
  final remaining = targetUserIds
      .where((id) => !resolved.containsKey(id))
      .toSet();
  if (remaining.isEmpty) {
    return Map.unmodifiable(resolved);
  }

  if (loadSettlementPage != null && remaining.isNotEmpty) {
    var offset = 0;
    final seenIds = <String>{};
    while (remaining.isNotEmpty) {
      ensureCurrent();
      List<EventStaffCandidate> page;
      try {
        page = await loadSettlementPage(pageSize, offset);
      } catch (_) {
        ensureCurrent();
        break;
      }
      ensureCurrent();
      if (page.isEmpty) break;
      var progressed = false;
      for (final candidate in page) {
        if (seenIds.add(candidate.userId)) progressed = true;
        final trimmed = candidate.fullName?.trim();
        if (trimmed != null && trimmed.isNotEmpty) {
          resolved[candidate.userId] = trimmed;
          remaining.remove(candidate.userId);
        }
      }
      if (remaining.isEmpty || page.length < pageSize || !progressed) break;
      offset += page.length;
    }
  }

  if (loadAppointmentPage != null && remaining.isNotEmpty) {
    var offset = 0;
    final seenIds = <String>{};
    while (remaining.isNotEmpty) {
      ensureCurrent();
      StaffAppointmentCandidatePage page;
      try {
        page = await loadAppointmentPage(pageSize, offset);
      } catch (_) {
        ensureCurrent();
        break;
      }
      ensureCurrent();
      if (page.items.isEmpty) break;
      var progressed = false;
      for (final candidate in page.items) {
        if (seenIds.add(candidate.userId)) progressed = true;
        final trimmed = candidate.fullName.trim();
        if (trimmed.isNotEmpty) {
          resolved[candidate.userId] = trimmed;
          remaining.remove(candidate.userId);
        }
      }
      offset += page.items.length;
      if (remaining.isEmpty ||
          page.items.length < pageSize ||
          offset >= page.total ||
          !progressed) {
        break;
      }
    }
  }

  return Map.unmodifiable(resolved);
}

/// Reads active/inactive memberships from `public.organization_memberships`
/// with a pinned bearer header, enriching active Staff names across all pages
/// of `list_staff_candidates_v1(p_purpose: 'settlement')` until resolved or
/// exhausted.
Future<List<ManagedStaffMember>> readOrganizationManagedStaff({
  required SupabaseClient client,
  required String owner,
  required String organizationId,
  required CurrentStaffSession session,
  required bool Function() current,
  int settlementPageSize = 100,
}) async {
  final orgUuid = offlineUuid(organizationId);
  final auth = await _requirePinnedSession(
    owner: owner,
    session: session,
    current: current,
  );
  final rows = await client
      .from('organization_memberships')
      .select('organization_id,user_id,role,active,revision')
      .eq('organization_id', orgUuid)
      .setHeader('Authorization', 'Bearer ${auth.accessToken}');
  if (!current()) throw StateError('Account context changed.');

  final targetStaffIds = <String>{
    for (final row in rows)
      if (row['role'] == 'staff' &&
          row['active'] == true &&
          row['user_id'] is String &&
          row['user_id'] != owner)
        row['user_id'] as String,
  };
  final namesByUserId = await resolveAuthorizedStaffNames(
    targetUserIds: targetStaffIds,
    loadSettlementPage: (limit, offset) => readSettlementStaffCandidatesV1(
      client: client,
      owner: owner,
      organizationId: orgUuid,
      session: session,
      current: current,
      limit: limit,
      offset: offset,
    ),
    current: current,
    pageSize: settlementPageSize,
  );

  final members = rows
      .map(
        (row) => ManagedStaffMember.parse(
          row,
          expectedOrganizationId: orgUuid,
          fullName: row['user_id'] is String
              ? namesByUserId[row['user_id']]
              : null,
        ),
      )
      .toList();
  members.sort((a, b) => a.displayName.compareTo(b.displayName));
  return List.unmodifiable(members);
}

Future<List<OrgPopulationPair>> readOrganizationPopulationV2({
  required SupabaseClient client,
  required String owner,
  required String organizationId,
  required CurrentStaffSession session,
  required bool Function() current,
}) async {
  final orgUuid = offlineUuid(organizationId);
  final auth = await _requirePinnedSession(
    owner: owner,
    session: session,
    current: current,
  );
  final raw = await pinnedV2DiscoveryRpc(
    client,
    'get_organization_population_v2',
    {'p_organization_id': orgUuid},
    auth.accessToken,
  );
  if (!current()) throw StateError('Account context changed.');
  if (raw is! Map ||
      raw['obligation_version'] != 2 ||
      raw['organization_id'] != orgUuid ||
      raw['pairs'] is! List) {
    throw const FormatException('Invalid organization population.');
  }
  final pairs = (raw['pairs'] as List).map(OrgPopulationPair.parse).toList();
  return List.unmodifiable(pairs);
}

Future<ManagedEventPage> readManagedEventsObligationsV2({
  required SupabaseClient client,
  required String owner,
  required String organizationId,
  required CurrentStaffSession session,
  required bool Function() current,
  int limit = 100,
  int offset = 0,
}) async {
  final orgUuid = offlineUuid(organizationId);
  if (limit < 1 || limit > 100 || offset < 0) {
    throw RangeError('Invalid managed events pagination.');
  }
  final auth = await _requirePinnedSession(
    owner: owner,
    session: session,
    current: current,
  );
  final raw = await pinnedV2DiscoveryRpc(
    client,
    'list_managed_events_obligations_v2',
    {'p_organization_id': orgUuid, 'p_limit': limit, 'p_offset': offset},
    auth.accessToken,
  );
  if (!current()) throw StateError('Account context changed.');
  return ManagedEventPage.parse(raw, expectedOrganizationId: orgUuid);
}

Future<ManagedEventDetail> readManagedEventObligationsV2({
  required SupabaseClient client,
  required String owner,
  required String eventId,
  required CurrentStaffSession session,
  required bool Function() current,
}) async {
  final eventUuid = offlineUuid(eventId);
  final auth = await _requirePinnedSession(
    owner: owner,
    session: session,
    current: current,
  );
  final raw = await pinnedV2DiscoveryRpc(
    client,
    'get_managed_event_obligations_v2',
    {'p_event_id': eventUuid},
    auth.accessToken,
  );
  if (!current()) throw StateError('Account context changed.');
  final detail = ManagedEventDetail.parse(raw);
  if (detail.eventId != eventUuid) {
    throw const FormatException('Unexpected event in managed event detail.');
  }
  return detail;
}

Future<({String eventId, bool replayed})> executeCreateEventObligationsV2({
  required SupabaseClient client,
  required String owner,
  required String organizationId,
  required String requestId,
  required String title,
  required DateTime startsAt,
  required DateTime endsAt,
  required EventAudience audience,
  required CurrentStaffSession session,
  required bool Function() current,
}) async {
  final orgUuid = offlineUuid(organizationId);
  final reqUuid = offlineUuid(requestId);
  final trimmedTitle = title.trim();
  if (trimmedTitle.length < 2 || trimmedTitle.length > 160) {
    throw const FormatException('Event title must be 2–160 characters.');
  }
  if (!startsAt.isBefore(endsAt)) {
    throw const FormatException('End time must be after start time.');
  }
  if (!audience.hasAnyCategory) {
    throw const FormatException(
      'Select at least one regular or officer audience.',
    );
  }
  final auth = await _requirePinnedSession(
    owner: owner,
    session: session,
    current: current,
  );
  final raw = await pinnedV2DiscoveryRpc(
    client,
    'create_event_obligations_v2',
    {
      'p_organization_id': orgUuid,
      'p_request_id': reqUuid,
      'p_title': trimmedTitle,
      'p_starts_at': startsAt.toUtc().toIso8601String(),
      'p_ends_at': endsAt.toUtc().toIso8601String(),
      'p_audience': audience.toJson(),
    },
    auth.accessToken,
  );
  if (!current()) throw StateError('Account context changed.');
  if (raw is! Map ||
      raw['policy_version'] != 2 ||
      raw['obligation_version'] != 2 ||
      raw['organization_id'] != orgUuid ||
      raw['request_id'] != reqUuid ||
      raw['state'] != 'DRAFT') {
    throw const FormatException('Invalid event creation result.');
  }
  return (
    eventId: offlineUuid(raw['event_id']),
    replayed: raw['replayed'] == true,
  );
}

Future<void> executeUpdateDraftEventObligationsV2({
  required SupabaseClient client,
  required String owner,
  required String eventId,
  required String title,
  required DateTime startsAt,
  required DateTime endsAt,
  required EventAudience audience,
  required CurrentStaffSession session,
  required bool Function() current,
}) async {
  final eventUuid = offlineUuid(eventId);
  final trimmedTitle = title.trim();
  if (trimmedTitle.length < 2 || trimmedTitle.length > 160) {
    throw const FormatException('Event title must be 2–160 characters.');
  }
  if (!startsAt.isBefore(endsAt)) {
    throw const FormatException('End time must be after start time.');
  }
  if (!audience.hasAnyCategory) {
    throw const FormatException(
      'Select at least one regular or officer audience.',
    );
  }
  final auth = await _requirePinnedSession(
    owner: owner,
    session: session,
    current: current,
  );
  final raw = await pinnedV2DiscoveryRpc(
    client,
    'update_draft_event_obligations_v2',
    {
      'p_event_id': eventUuid,
      'p_title': trimmedTitle,
      'p_starts_at': startsAt.toUtc().toIso8601String(),
      'p_ends_at': endsAt.toUtc().toIso8601String(),
      'p_audience': audience.toJson(),
    },
    auth.accessToken,
  );
  if (!current()) throw StateError('Account context changed.');
  if (raw is! Map ||
      raw['policy_version'] != 2 ||
      raw['obligation_version'] != 2 ||
      raw['event_id'] != eventUuid ||
      raw['state'] != 'DRAFT') {
    throw const FormatException('Invalid event update result.');
  }
}

Future<ManagedCheckpoint> executeSaveCheckpointObligationsV2({
  required SupabaseClient client,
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
  required CurrentStaffSession session,
  required bool Function() current,
}) async {
  final eventUuid = offlineUuid(eventId);
  final cpUuid = offlineUuid(checkpointId);
  final trimmedLabel = label.trim();
  if (mode != 'create' && mode != 'update') {
    throw ArgumentError.value(mode, 'mode');
  }
  if (trimmedLabel.length < 2 || trimmedLabel.length > 80) {
    throw const FormatException('Checkpoint label must be 2–80 characters.');
  }
  if (direction != 'IN' && direction != 'OUT') {
    throw ArgumentError.value(direction, 'direction');
  }
  if (!opensAt.isBefore(closesAt)) {
    throw const FormatException('Close time must be after open time.');
  }
  if (sortOrder < 0) {
    throw RangeError.value(sortOrder, 'sortOrder');
  }
  final effectiveRegularRate = regularRequired ? regularRateCentavos : 0;
  final effectiveOfficerRate = officerRequired ? officerRateCentavos : 0;
  if (effectiveRegularRate < 0 ||
      effectiveRegularRate > 1000000 ||
      effectiveOfficerRate < 0 ||
      effectiveOfficerRate > 1000000) {
    throw const FormatException('Invalid checkpoint rate.');
  }
  final auth = await _requirePinnedSession(
    owner: owner,
    session: session,
    current: current,
  );
  final raw = await pinnedV2DiscoveryRpc(
    client,
    'save_event_checkpoint_obligations_v2',
    {
      'p_event_id': eventUuid,
      'p_checkpoint_id': cpUuid,
      'p_mode': mode,
      'p_label': trimmedLabel,
      'p_direction': direction,
      'p_opens_at': opensAt.toUtc().toIso8601String(),
      'p_closes_at': closesAt.toUtc().toIso8601String(),
      'p_sort_order': sortOrder,
      'p_regular_required': regularRequired,
      'p_regular_rate_centavos': effectiveRegularRate,
      'p_officer_required': officerRequired,
      'p_officer_rate_centavos': effectiveOfficerRate,
    },
    auth.accessToken,
  );
  if (!current()) throw StateError('Account context changed.');
  if (raw is! Map ||
      raw['policy_version'] != 2 ||
      raw['obligation_version'] != 2 ||
      raw['event_id'] != eventUuid) {
    throw const FormatException('Invalid checkpoint save result.');
  }
  return ManagedCheckpoint.parse(raw);
}

Future<void> executeDeleteCheckpointV2({
  required SupabaseClient client,
  required String owner,
  required String eventId,
  required String checkpointId,
  required CurrentStaffSession session,
  required bool Function() current,
}) async {
  final eventUuid = offlineUuid(eventId);
  final cpUuid = offlineUuid(checkpointId);
  final auth = await _requirePinnedSession(
    owner: owner,
    session: session,
    current: current,
  );
  final raw = await pinnedV2DiscoveryRpc(client, 'delete_event_checkpoint_v2', {
    'p_event_id': eventUuid,
    'p_checkpoint_id': cpUuid,
  }, auth.accessToken);
  if (!current()) throw StateError('Account context changed.');
  if (raw is! Map ||
      raw['policy_version'] != 2 ||
      raw['event_id'] != eventUuid ||
      raw['checkpoint_id'] != cpUuid ||
      raw['deleted'] != true) {
    throw const FormatException('Invalid checkpoint delete result.');
  }
}

Future<ObligationPreview> readPreviewEventObligationsV2({
  required SupabaseClient client,
  required String owner,
  required String eventId,
  required CurrentStaffSession session,
  required bool Function() current,
  int limit = 100,
  int offset = 0,
  String? expectedToken,
}) async {
  final eventUuid = offlineUuid(eventId);
  final auth = await _requirePinnedSession(
    owner: owner,
    session: session,
    current: current,
  );
  final raw = await pinnedV2DiscoveryRpc(
    client,
    'preview_event_obligations_v2',
    {
      'p_event_id': eventUuid,
      'p_limit': limit,
      'p_offset': offset,
      'p_expected_token': expectedToken,
    },
    auth.accessToken,
  );
  if (!current()) throw StateError('Account context changed.');
  return ObligationPreview.parse(raw, expectedEventId: eventUuid);
}

Future<({int rosterCount, DateTime frozenAt})> executeFreezeEventObligationsV2({
  required SupabaseClient client,
  required String owner,
  required String eventId,
  required String expectedToken,
  required CurrentStaffSession session,
  required bool Function() current,
}) async {
  final eventUuid = offlineUuid(eventId);
  if (expectedToken.trim().isEmpty) {
    throw const FormatException('Preview token required.');
  }
  final auth = await _requirePinnedSession(
    owner: owner,
    session: session,
    current: current,
  );
  final raw = await pinnedV2DiscoveryRpc(
    client,
    'freeze_event_obligations_v2',
    {'p_event_id': eventUuid, 'p_expected_token': expectedToken},
    auth.accessToken,
  );
  if (!current()) throw StateError('Account context changed.');
  if (raw is! Map ||
      raw['policy_version'] != 2 ||
      raw['obligation_version'] != 2 ||
      raw['event_id'] != eventUuid) {
    throw const FormatException('Invalid roster freeze result.');
  }
  return (
    rosterCount: _parseNonNegativeInt(
      raw['roster_count'],
      field: 'roster_count',
    ),
    frozenAt: offlineInstant(raw['roster_frozen_at']),
  );
}

Future<({String eventState, DateTime openedAt})> executeOpenEventV2({
  required SupabaseClient client,
  required String owner,
  required String eventId,
  required bool acknowledgeNoPreparedStaff,
  required CurrentStaffSession session,
  required bool Function() current,
}) async {
  final eventUuid = offlineUuid(eventId);
  final auth = await _requirePinnedSession(
    owner: owner,
    session: session,
    current: current,
  );
  final raw = await pinnedV2DiscoveryRpc(client, 'open_event_v2', {
    'p_event_id': eventUuid,
    'p_acknowledge_no_prepared_staff': acknowledgeNoPreparedStaff,
  }, auth.accessToken);
  if (!current()) throw StateError('Account context changed.');
  if (raw is! Map ||
      raw['policy_version'] != 2 ||
      raw['event_id'] != eventUuid ||
      raw['event_state'] != 'OPEN') {
    throw const FormatException('Invalid open event result.');
  }
  return (
    eventState: raw['event_state'] as String,
    openedAt: offlineInstant(raw['opened_at']),
  );
}

Future<List<EventStaffAssignment>> readEventStaffAssignmentsV2({
  required SupabaseClient client,
  required String owner,
  required String eventId,
  required CurrentStaffSession session,
  required bool Function() current,
  int limit = 200,
  int offset = 0,
}) async {
  final eventUuid = offlineUuid(eventId);
  final auth = await _requirePinnedSession(
    owner: owner,
    session: session,
    current: current,
  );
  final raw = await pinnedV2DiscoveryRpc(
    client,
    'get_event_offline_preparations_v2',
    {'p_event_id': eventUuid, 'p_limit': limit, 'p_offset': offset},
    auth.accessToken,
  );
  if (!current()) throw StateError('Account context changed.');
  if (raw is! List) {
    throw const FormatException('Invalid event staff assignments.');
  }
  return List.unmodifiable(raw.map(EventStaffAssignment.parse).toList());
}

Future<List<EventStaffCandidate>> readEventStaffCandidatesV1({
  required SupabaseClient client,
  required String owner,
  required String organizationId,
  required String eventId,
  required CurrentStaffSession session,
  required bool Function() current,
  int limit = 100,
  int offset = 0,
}) async {
  final orgUuid = offlineUuid(organizationId);
  final eventUuid = offlineUuid(eventId);
  final auth = await _requirePinnedSession(
    owner: owner,
    session: session,
    current: current,
  );
  final raw = await pinnedV2DiscoveryRpc(client, 'list_staff_candidates_v1', {
    'p_organization_id': orgUuid,
    'p_purpose': 'event',
    'p_event_id': eventUuid,
    'p_limit': limit,
    'p_offset': offset,
  }, auth.accessToken);
  if (!current()) throw StateError('Account context changed.');
  if (raw is! List) {
    throw const FormatException('Invalid event staff candidates.');
  }
  return List.unmodifiable(raw.map(EventStaffCandidate.parse).toList());
}

Future<({String assignmentId})> executeAssignEventStaffV2({
  required SupabaseClient client,
  required String owner,
  required String eventId,
  required String staffUserId,
  required CurrentStaffSession session,
  required bool Function() current,
}) async {
  final eventUuid = offlineUuid(eventId);
  final staffUuid = offlineUuid(staffUserId);
  final auth = await _requirePinnedSession(
    owner: owner,
    session: session,
    current: current,
  );
  final raw = await pinnedV2DiscoveryRpc(client, 'assign_event_staff_v2', {
    'p_event_id': eventUuid,
    'p_staff_user_id': staffUuid,
  }, auth.accessToken);
  if (!current()) throw StateError('Account context changed.');
  if (raw is! Map ||
      raw['policy_version'] != 2 ||
      raw['event_id'] != eventUuid ||
      raw['staff_user_id'] != staffUuid) {
    throw const FormatException('Invalid event staff assignment result.');
  }
  return (assignmentId: offlineUuid(raw['assignment_id']));
}

Future<void> executeRevokeEventStaff({
  required SupabaseClient client,
  required String owner,
  required String assignmentId,
  required CurrentStaffSession session,
  required bool Function() current,
}) async {
  final assignmentUuid = offlineUuid(assignmentId);
  final auth = await _requirePinnedSession(
    owner: owner,
    session: session,
    current: current,
  );
  final raw = await pinnedV2DiscoveryRpc(client, 'revoke_event_staff', {
    'assignment_id': assignmentUuid,
  }, auth.accessToken);
  if (!current()) throw StateError('Account context changed.');
  if (raw != assignmentUuid) {
    throw const FormatException('Invalid event staff revocation result.');
  }
}
