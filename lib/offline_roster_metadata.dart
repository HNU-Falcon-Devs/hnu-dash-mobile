import 'dart:convert';
import 'dart:math' as math;

import 'package:supabase_flutter/supabase_flutter.dart';

import 'offline_capture.dart';
import 'offline_v2.dart';
import 'scan_ingestion.dart';
import 'secure_attendance_store.dart';

const _policy2MaxDisplayWindowMs = 24 * 60 * 60 * 1000;
const _defaultPageLimit = 100;
const _downloadBudget = Duration(seconds: 15);

/// Pinned-bearer RPC invoker for preparation-scoped offline roster metadata.
typedef RosterMetadataRpc = Future<dynamic> Function(
  String rpcName,
  Map<String, dynamic> parameters,
  String bearer,
);

Future<dynamic> pinnedRosterMetadataRpc(
  SupabaseClient client,
  String rpcName,
  Map<String, dynamic> parameters,
  String bearer,
) => client
    .rpc(rpcName, params: parameters)
    .setHeader('Authorization', 'Bearer $bearer');

/// Exact UTF-8 unsigned byte comparison matching PostgreSQL `COLLATE "C"`.
int compareBinaryC(String a, String b) {
  final left = utf8.encode(a);
  final right = utf8.encode(b);
  final len = math.min(left.length, right.length);
  for (var i = 0; i < len; i++) {
    final diff = left[i] - right[i];
    if (diff != 0) return diff;
  }
  return left.length - right.length;
}

enum RosterDownloadOutcome {
  saved,
  revokedOrUnavailable,
  uncertainClock,
  invalidResponse,
  transportOrInterrupted,
}

class _ParsedRosterPage {
  const _ParsedRosterPage({
    required this.rosterFrozenAtRaw,
    required this.rosterFrozenAt,
    required this.serverNow,
    required this.displayExpiresAt,
    required this.totalCount,
    required this.nextCursor,
    required this.students,
  });

  final String rosterFrozenAtRaw;
  final DateTime rosterFrozenAt;
  final DateTime serverNow;
  final DateTime displayExpiresAt;
  final int totalCount;
  final String? nextCursor;
  final List<OfflineRosterStudent> students;
}

_ParsedRosterPage _parseRosterPage(
  Object? raw, {
  required int expectedPolicyVersion,
  required String expectedPreparationId,
  required String expectedEventId,
  required String expectedAssignmentId,
  required String expectedStaffUserId,
  required int pageLimit,
}) {
  const expectedKeys = {
    'policy_version',
    'preparation_id',
    'event_id',
    'assignment_id',
    'staff_user_id',
    'roster_frozen_at',
    'server_now',
    'display_expires_at',
    'total_count',
    'next_cursor',
    'students',
  };
  if (raw is! Map ||
      raw.length != expectedKeys.length ||
      !expectedKeys.every(raw.containsKey)) {
    throw const FormatException('Invalid roster metadata page shape.');
  }

  final policy = raw['policy_version'];
  if (policy is! int || policy != expectedPolicyVersion) {
    throw const FormatException('Roster metadata policy mismatch.');
  }
  if (offlineUuid(raw['preparation_id']) != expectedPreparationId ||
      offlineUuid(raw['event_id']) != expectedEventId ||
      offlineUuid(raw['assignment_id']) != expectedAssignmentId ||
      offlineUuid(raw['staff_user_id']) != expectedStaffUserId) {
    throw const FormatException('Roster metadata scope mismatch.');
  }

  final frozenRaw = raw['roster_frozen_at'];
  if (frozenRaw is! String) {
    throw const FormatException('Invalid roster snapshot timestamp.');
  }
  final rosterFrozenAt = offlineInstant(frozenRaw);
  final serverNow = offlineInstant(raw['server_now']);
  final displayExpiresAt = offlineInstant(raw['display_expires_at']);

  final totalCount = raw['total_count'];
  if (totalCount is! int ||
      totalCount < 1 ||
      totalCount > rosterMaxPerPreparation) {
    throw const FormatException('Invalid roster metadata total_count.');
  }

  final nextCursor = raw['next_cursor'];
  if (nextCursor != null && (nextCursor is! String || nextCursor.isEmpty)) {
    throw const FormatException('Invalid roster metadata next_cursor.');
  }

  final rawStudents = raw['students'];
  if (rawStudents is! List || rawStudents.length > pageLimit) {
    throw const FormatException('Invalid roster metadata students array.');
  }

  final students = <OfflineRosterStudent>[];
  for (final item in rawStudents) {
    const itemKeys = {'student_id', 'full_name', 'year_level'};
    if (item is! Map ||
        item.length != itemKeys.length ||
        !itemKeys.every(item.containsKey)) {
      throw const FormatException('Invalid roster student entry shape.');
    }
    final studentId = item['student_id'];
    final fullName = item['full_name'];
    final yearLevel = item['year_level'];
    if (studentId is! String ||
        studentId.isEmpty ||
        fullName is! String ||
        fullName.trim().isEmpty ||
        yearLevel is! int ||
        yearLevel < 1) {
      throw const FormatException('Invalid roster student entry values.');
    }
    students.add(
      OfflineRosterStudent(
        studentId: studentId,
        fullName: fullName,
        yearLevel: yearLevel,
      ),
    );
  }

  if (nextCursor != null) {
    if (students.isEmpty || students.last.studentId != nextCursor) {
      throw const FormatException(
        'Roster next_cursor does not match page tail.',
      );
    }
  }

  return _ParsedRosterPage(
    rosterFrozenAtRaw: frozenRaw,
    rosterFrozenAt: rosterFrozenAt,
    serverNow: serverNow,
    displayExpiresAt: displayExpiresAt,
    totalCount: totalCount,
    nextCursor: nextCursor as String?,
    students: students,
  );
}

/// Downloads, validates, and atomically commits preparation-scoped display-only
/// frozen roster metadata into the owner-bound SQLCipher store.
///
/// - Never commits partial or malformed pages.
/// - Anchors conservative expiry to monotonic elapsed time + boot ID at first
///   request dispatch; later pages can only tighten, never extend, the deadline.
/// - On 42501/55000 (revoked/unavailable/terminal/oversized), clears cached
///   metadata for this preparation only while preserving all evidence/recovery.
/// - On transport/interruption failures, leaves existing valid metadata intact
///   and never treats the failure as revocation or a completed download.
Future<RosterDownloadOutcome> downloadAndSaveRosterMetadata({
  required SecureAttendanceStore store,
  required int policyVersion,
  required String preparationId,
  required String eventId,
  required String assignmentId,
  required String staffUserId,
  DateTime? expectedRosterFrozenAt,
  DateTime? expectedLeaseExpiry,
  required CurrentStaffSession session,
  required bool Function() shouldContinue,
  required RosterMetadataRpc rpc,
  required V2Clock clock,
  int pageLimit = _defaultPageLimit,
}) async {
  if (policyVersion != 1 && policyVersion != 2) {
    return RosterDownloadOutcome.invalidResponse;
  }
  if (pageLimit < 1 || pageLimit > _defaultPageLimit) {
    throw RangeError.range(pageLimit, 1, _defaultPageLimit, 'pageLimit');
  }
  if (!shouldContinue() || store.staffUserId != staffUserId) {
    return RosterDownloadOutcome.transportOrInterrupted;
  }

  // Bound the optional display download independently of attendance evidence.
  // A timed-out read cannot commit when its underlying response arrives later.
  final budget = Stopwatch()..start();
  Duration remainingBudget() {
    final remaining = _downloadBudget - budget.elapsed;
    return remaining > Duration.zero ? remaining : Duration.zero;
  }

  // Anchor strictly to monotonic elapsed time + boot ID BEFORE first dispatch.
  final V2Observation dispatchClock;
  try {
    dispatchClock = await clock().timeout(remainingBudget());
  } catch (_) {
    return RosterDownloadOutcome.uncertainClock;
  }
  if (!shouldContinue() || store.staffUserId != staffUserId) {
    return RosterDownloadOutcome.transportOrInterrupted;
  }
  final anchorBoot = dispatchClock.boot;
  final anchorElapsedMs = dispatchClock.elapsedMs;
  if (anchorBoot == null || anchorElapsedMs == null) {
    return RosterDownloadOutcome.uncertainClock;
  }

  final rpcName = policyVersion == 1
      ? 'list_offline_preparation_roster'
      : 'list_offline_preparation_roster_v2';

  final collected = <OfflineRosterStudent>[];
  String? cursor;
  String? lastStudentId;
  DateTime? firstSnapshot;
  String? firstSnapshotRaw;
  int? expectedTotal;
  int? minRemainingMs;

  while (true) {
    if (!shouldContinue() ||
        store.staffUserId != staffUserId ||
        remainingBudget() == Duration.zero) {
      return RosterDownloadOutcome.transportOrInterrupted;
    }

    final StaffScanSession? auth;
    try {
      auth = await session().timeout(remainingBudget());
    } catch (_) {
      return RosterDownloadOutcome.transportOrInterrupted;
    }
    if (!shouldContinue() ||
        store.staffUserId != staffUserId ||
        auth == null ||
        auth.staffUserId != staffUserId ||
        auth.accessToken.isEmpty) {
      return RosterDownloadOutcome.transportOrInterrupted;
    }

    final dynamic raw;
    try {
      raw = await rpc(rpcName, <String, dynamic>{
        'p_preparation_id': preparationId,
        'p_after_student_id': cursor,
        'p_limit': pageLimit,
      }, auth.accessToken).timeout(remainingBudget());
    } on PostgrestException catch (error) {
      if (!shouldContinue() || store.staffUserId != staffUserId) {
        return RosterDownloadOutcome.transportOrInterrupted;
      }
      if (error.code == '42501' || error.code == '55000') {
        try {
          store.clearRosterMetadata(
            policyVersion: policyVersion,
            preparationId: preparationId,
          );
        } catch (_) {
          // Store may already be closed during account teardown.
        }
        return RosterDownloadOutcome.revokedOrUnavailable;
      }
      if (error.code == '22023') {
        return RosterDownloadOutcome.invalidResponse;
      }
      return RosterDownloadOutcome.transportOrInterrupted;
    } catch (_) {
      return RosterDownloadOutcome.transportOrInterrupted;
    }

    if (!shouldContinue() || store.staffUserId != staffUserId) {
      return RosterDownloadOutcome.transportOrInterrupted;
    }

    final _ParsedRosterPage page;
    try {
      page = _parseRosterPage(
        raw,
        expectedPolicyVersion: policyVersion,
        expectedPreparationId: preparationId,
        expectedEventId: eventId,
        expectedAssignmentId: assignmentId,
        expectedStaffUserId: staffUserId,
        pageLimit: pageLimit,
      );
    } on FormatException {
      return RosterDownloadOutcome.invalidResponse;
    }

    // Verify frozen snapshot consistency against preparation and page 1.
    if (expectedRosterFrozenAt != null &&
        !page.rosterFrozenAt.isAtSameMomentAs(expectedRosterFrozenAt)) {
      return RosterDownloadOutcome.invalidResponse;
    }
    if (firstSnapshot == null) {
      firstSnapshot = page.rosterFrozenAt;
      firstSnapshotRaw = page.rosterFrozenAtRaw;
    } else if (!page.rosterFrozenAt.isAtSameMomentAs(firstSnapshot)) {
      return RosterDownloadOutcome.invalidResponse;
    }

    // Verify total_count stability across pages.
    if (expectedTotal == null) {
      expectedTotal = page.totalCount;
    } else if (page.totalCount != expectedTotal) {
      return RosterDownloadOutcome.invalidResponse;
    }

    // Conservative display deadline anchored to first dispatch; later pages
    // may only tighten, never extend, the deadline.
    if (policyVersion == 1 &&
        expectedLeaseExpiry != null &&
        page.displayExpiresAt.isAfter(expectedLeaseExpiry)) {
      return RosterDownloadOutcome.invalidResponse;
    }
    final remainingMs = page.displayExpiresAt
        .difference(page.serverNow)
        .inMilliseconds;
    if (remainingMs <= 0) {
      try {
        store.clearRosterMetadata(
          policyVersion: policyVersion,
          preparationId: preparationId,
        );
      } catch (_) {}
      return RosterDownloadOutcome.revokedOrUnavailable;
    }
    final boundedRemainingMs = policyVersion == 2
        ? math.min(remainingMs, _policy2MaxDisplayWindowMs)
        : remainingMs;
    minRemainingMs = minRemainingMs == null
        ? boundedRemainingMs
        : math.min(minRemainingMs, boundedRemainingMs);

    // Enforce strict binary C-collation ascending order & zero duplicates.
    for (final student in page.students) {
      if (lastStudentId != null &&
          compareBinaryC(lastStudentId, student.studentId) >= 0) {
        return RosterDownloadOutcome.invalidResponse;
      }
      lastStudentId = student.studentId;
      collected.add(student);
      if (collected.length > expectedTotal) {
        return RosterDownloadOutcome.invalidResponse;
      }
    }

    if (page.nextCursor == null) {
      break;
    }
    cursor = page.nextCursor;
  }

  // Exact-count completeness check: never commit partial data.
  if (firstSnapshotRaw == null || collected.length != expectedTotal) {
    return RosterDownloadOutcome.invalidResponse;
  }

  if (!shouldContinue() || store.staffUserId != staffUserId) {
    return RosterDownloadOutcome.transportOrInterrupted;
  }

  final deadlineElapsedMs = anchorElapsedMs + minRemainingMs;
  final V2Observation commitClock;
  try {
    commitClock = await clock().timeout(remainingBudget());
  } catch (_) {
    return RosterDownloadOutcome.uncertainClock;
  }
  if (!shouldContinue() || store.staffUserId != staffUserId) {
    return RosterDownloadOutcome.transportOrInterrupted;
  }
  final commitElapsed = commitClock.elapsedMs;
  if (commitClock.boot != anchorBoot ||
      commitElapsed == null ||
      commitElapsed < anchorElapsedMs) {
    return RosterDownloadOutcome.uncertainClock;
  }
  if (commitElapsed >= deadlineElapsedMs) {
    return RosterDownloadOutcome.revokedOrUnavailable;
  }
  try {
    store.saveRosterMetadata(
      policyVersion: policyVersion,
      preparationId: preparationId,
      eventId: eventId,
      assignmentId: assignmentId,
      rosterFrozenAt: firstSnapshotRaw,
      anchorBoot: anchorBoot,
      anchorElapsedMs: anchorElapsedMs,
      deadlineElapsedMs: deadlineElapsedMs,
      entries: collected,
    );
    return RosterDownloadOutcome.saved;
  } catch (_) {
    return RosterDownloadOutcome.transportOrInterrupted;
  }
}
