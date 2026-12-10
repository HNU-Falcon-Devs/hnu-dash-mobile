import 'package:supabase_flutter/supabase_flutter.dart';

import 'account_identity.dart';
import 'offline_capture.dart';
import 'offline_v2.dart';
import 'scan_ingestion.dart';

/// Provenance is the versioned Staff RPC, not a legacy offline flag.
class V2AssignedEvent {
  V2AssignedEvent._(
    this.eventId,
    this.assignmentId,
    this.organizationId,
    this.title,
    this.starts,
    this.ends,
    this.state,
    this.canPrepare,
    this.preparationExists,
    this.checkpoints,
  );

  final String eventId, assignmentId, organizationId, title, state;
  final DateTime starts, ends;
  final bool canPrepare, preparationExists;
  final List<OfflineCheckpoint>? checkpoints;

  bool get terminal => state == 'SYNCING' || state == 'FINALIZED';

  V2Scope get scope => V2Scope(
    eventId: eventId,
    assignmentId: assignmentId,
    organizationId: organizationId,
    checkpoints: checkpoints ?? [],
  );

  factory V2AssignedEvent.parse(
    Object? raw,
    String owner, {
    V2AssignedEvent? expected,
  }) {
    final value = v2Object(raw, {
      'event_id',
      'organization_id',
      'assignment_id',
      'staff_user_id',
      'title',
      'starts_at',
      'ends_at',
      'state',
      'roster_frozen_at',
      'opened_at',
      'can_prepare',
      'preparation_exists',
      if (expected != null) 'checkpoints',
    });
    final event = offlineUuid(value['event_id']);
    final assignment = offlineUuid(value['assignment_id']);
    final organization = offlineUuid(value['organization_id']);
    final starts = offlineInstant(value['starts_at']);
    final ends = offlineInstant(value['ends_at']);
    final frozen = value['roster_frozen_at'] == null
        ? null
        : offlineInstant(value['roster_frozen_at']);
    final opened = value['opened_at'] == null
        ? null
        : offlineInstant(value['opened_at']);
    final state = v2Text(value['state']);
    final canPrepare = v2Bool(value['can_prepare']);
    final exists = v2Bool(value['preparation_exists']);
    final preparableState = state == 'DRAFT' || state == 'OPEN';
    if (offlineUuid(value['staff_user_id']) != owner ||
        !starts.isBefore(ends) ||
        !['DRAFT', 'OPEN', 'SYNCING', 'FINALIZED'].contains(state) ||
        (state == 'DRAFT' && opened != null) ||
        (state != 'DRAFT' && (opened == null || frozen == null)) ||
        (opened != null && frozen != null && opened.isBefore(frozen)) ||
        (exists && frozen == null) ||
        (canPrepare && (exists || frozen == null || !preparableState)) ||
        (expected != null &&
            (event != expected.eventId ||
                assignment != expected.assignmentId ||
                organization != expected.organizationId))) {
      throw const FormatException('Invalid assigned event scope.');
    }

    List<OfflineCheckpoint>? checkpoints;
    if (expected != null) {
      final rawCheckpoints = value['checkpoints'];
      if (rawCheckpoints is! List) {
        throw const FormatException('Invalid assigned checkpoints.');
      }
      final parsed = <OfflineCheckpoint>[];
      for (final raw in rawCheckpoints) {
        final value = v2Object(raw, {
          'id',
          'label',
          'direction',
          'opens_at',
          'closes_at',
        });
        parsed.add(OfflineCheckpoint.parse(value));
      }
      checkpoints = List.unmodifiable(parsed);
      if (checkpoints.map((c) => c.id).toSet().length != checkpoints.length ||
          (frozen != null && checkpoints.isEmpty) ||
          checkpoints.any(
            (c) => c.opens.isBefore(starts) || c.closes.isAfter(ends),
          )) {
        throw const FormatException('Invalid assigned checkpoints.');
      }
    }
    return V2AssignedEvent._(
      event,
      assignment,
      organization,
      v2Text(value['title']),
      starts,
      ends,
      state,
      canPrepare,
      exists,
      checkpoints,
    );
  }
}

class V2AssignedPage {
  const V2AssignedPage(this.items, this.total);

  final List<V2AssignedEvent> items;
  final int total;

  factory V2AssignedPage.parse(Object? raw, String owner, int offset) {
    final value = v2Object(raw, {'policy_version', 'items', 'total'});
    v2Policy(value);
    final total = v2Count(value['total']);
    final rawItems = value['items'];
    if (rawItems is! List ||
        rawItems.length > 100 ||
        rawItems.length != (total - offset).clamp(0, 100)) {
      throw const FormatException('Invalid assigned events page.');
    }
    final items = rawItems.map((raw) => V2AssignedEvent.parse(raw, owner));
    return V2AssignedPage(List.unmodifiable(items), total);
  }
}

typedef V2DiscoveryCall = Future<dynamic> Function(
  String rpc,
  Map<String, dynamic> parameters,
  String bearer,
);

Future<dynamic> pinnedV2DiscoveryRpc(
  SupabaseClient client,
  String rpc,
  Map<String, dynamic> parameters,
  String bearer,
) => client
    .rpc(rpc, params: parameters)
    .setHeader('Authorization', 'Bearer $bearer');

/// One account epoch per workspace. The current token is pinned for each
/// request and results are rejected after account/scope or foreground changes.
class V2Discovery {
  V2Discovery({
    required this.owner,
    required this.available,
    required this.session,
    required this.rpc,
    this.organizationClient,
  });

  final String owner;
  final bool Function() available;
  final CurrentStaffSession session;
  final V2DiscoveryCall rpc;
  final SupabaseClient? organizationClient;

  Future<Map<String, String>> labels(
    Set<String> ids,
    bool Function() current,
  ) async {
    final client = organizationClient;
    if (client == null || ids.isEmpty) return const {};
    bool valid() => available() && current();
    if (!valid()) throw StateError('Assigned event context changed.');
    final auth = await session();
    if (!valid()) throw StateError('Assigned event context changed.');
    if (auth == null || auth.staffUserId != owner || auth.accessToken.isEmpty) {
      return const {};
    }
    return readOrganizationNames(
      client: client,
      ids: ids,
      bearer: auth.accessToken,
      current: valid,
    );
  }

  Future<dynamic> _call(
    String name,
    Map<String, dynamic> parameters,
    bool Function() current,
  ) async {
    void ensure() {
      if (!available() || !current()) {
        throw StateError('Assigned event context changed.');
      }
    }

    ensure();
    final auth = await session();
    ensure();
    if (auth == null || auth.staffUserId != owner || auth.accessToken.isEmpty) {
      throw StateError('Live Staff session unavailable.');
    }
    final raw = await rpc(name, parameters, auth.accessToken);
    ensure();
    return raw;
  }

  Future<List<V2AssignedEvent>> list(bool Function() current) async {
    final items = <V2AssignedEvent>[];
    final ids = <String>{};
    final assignments = <String>{};
    var total = -1;
    do {
      final parameters = {'p_limit': 100, 'p_offset': items.length};
      final raw = await _call('list_assigned_events_v2', parameters, current);
      final page = V2AssignedPage.parse(raw, owner, items.length);
      if (total == -1) total = page.total;
      if (total != page.total) {
        throw StateError('Assignments changed while loading; refresh.');
      }
      for (final event in page.items) {
        if (!ids.add(event.eventId) || !assignments.add(event.assignmentId)) {
          throw StateError('Assignments changed while loading; refresh.');
        }
        if (items.isNotEmpty) {
          final previous = items.last;
          if (event.starts.isAfter(previous.starts) ||
              (event.starts == previous.starts &&
                  event.eventId.compareTo(previous.eventId) <= 0)) {
            throw StateError('Assignments changed while loading; refresh.');
          }
        }
        items.add(event);
      }
    } while (items.length < total);
    return List.unmodifiable(items);
  }

  Future<V2AssignedEvent> detail(
    V2AssignedEvent event,
    bool Function() current,
  ) async {
    final parameters = {
      'p_event_id': event.eventId,
      'p_assignment_id': event.assignmentId,
    };
    final raw = await _call('get_assigned_event_v2', parameters, current);
    final detail = V2AssignedEvent.parse(raw, owner, expected: event);
    // A current list/detail pair cannot regress from OPEN to DRAFT. The
    // workspace's existing malformed-detail path fences any saved scope.
    if (event.state == 'OPEN' && detail.state == 'DRAFT') {
      throw const FormatException('Assigned event lifecycle regressed.');
    }
    return detail;
  }
}
