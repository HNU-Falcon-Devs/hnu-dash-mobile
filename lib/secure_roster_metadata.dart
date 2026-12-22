part of 'secure_attendance_store.dart';

const rosterMaxPerPreparation = 1000;
const rosterMaxCachedPreparations = 3;
const rosterMaxCachedRows = 3000;

void _createRosterMetadataSchema(Database database) {
  database.execute('''
    CREATE TABLE IF NOT EXISTS offline_roster_metadata (
      policy_version INTEGER NOT NULL CHECK (policy_version IN (1, 2)),
      preparation_id TEXT NOT NULL,
      staff_user_id TEXT NOT NULL,
      event_id TEXT NOT NULL,
      assignment_id TEXT NOT NULL,
      roster_frozen_at TEXT NOT NULL,
      anchor_boot TEXT NOT NULL,
      anchor_elapsed_ms INTEGER NOT NULL,
      deadline_elapsed_ms INTEGER NOT NULL,
      total_count INTEGER NOT NULL CHECK (total_count BETWEEN 1 AND 1000),
      updated_order INTEGER NOT NULL,
      PRIMARY KEY (policy_version, preparation_id),
      CHECK (deadline_elapsed_ms > anchor_elapsed_ms)
    );
  ''');
  database.execute('''
    CREATE INDEX IF NOT EXISTS offline_roster_metadata_owner
    ON offline_roster_metadata(staff_user_id, policy_version, preparation_id);
  ''');
  database.execute('''
    CREATE TABLE IF NOT EXISTS offline_roster_entries (
      policy_version INTEGER NOT NULL CHECK (policy_version IN (1, 2)),
      preparation_id TEXT NOT NULL,
      staff_user_id TEXT NOT NULL,
      student_id TEXT NOT NULL COLLATE BINARY,
      full_name TEXT NOT NULL,
      year_level INTEGER NOT NULL,
      PRIMARY KEY (policy_version, preparation_id, student_id),
      FOREIGN KEY (policy_version, preparation_id)
        REFERENCES offline_roster_metadata(policy_version, preparation_id)
        ON DELETE CASCADE
    );
  ''');
}

/// A presentation deadline anchored before the platform clock observation.
class RosterDisplayLease {
  RosterDisplayLease(this._sinceObservation, this._duration, this.validity);

  final Stopwatch _sinceObservation;
  final Duration _duration;
  final ValueListenable<bool> validity;

  Duration get remaining =>
      validity.value ? _duration - _sinceObservation.elapsed : Duration.zero;
}

/// Display-only frozen student identity for offline confirmation.
/// Never eligibility authority; never persisted into evidence, logs, or history.
class OfflineRosterStudent {
  const OfflineRosterStudent({
    required this.studentId,
    required this.fullName,
    required this.yearLevel,
    this.displayLease,
  });

  final String studentId;
  final String fullName;
  final int yearLevel;
  final RosterDisplayLease? displayLease;

  String get yearLevelLabel => switch (yearLevel) {
    1 => '1st Year',
    2 => '2nd Year',
    3 => '3rd Year',
    4 => '4th Year',
    5 => '5th Year',
    _ => 'Year $yearLevel',
  };
}

/// Bounded encrypted storage for preparation-scoped display-only frozen roster
/// metadata (DASH-MOBILE-UX2-ROSTER-INTEGRATION-001).
///
/// Separate from evidence and accounting tables; clearing metadata never
/// removes, mutates, or reattributes unresolved claims or recovery receipts.
extension OfflineRosterMetadataStore on SecureAttendanceStore {
  void _invalidateRosterVisibility() {
    for (final signal in _rosterVisibility.values) {
      signal.value = false;
    }
    _rosterVisibility.clear();
  }

  void _deleteRosterMetadataInTx(int policyVersion, String preparationId) {
    _rosterVisibility.remove((policyVersion, preparationId))?.value = false;
    _database.execute(
      'DELETE FROM offline_roster_metadata '
      'WHERE policy_version = ? AND preparation_id = ?;',
      [policyVersion, preparationId],
    );
  }

  /// Atomically replaces the cached frozen roster metadata for one authorized
  /// active preparation while enforcing 1..1,000 rows/prep and installation
  /// caps of 3 preparations and 3,000 rows.
  void saveRosterMetadata({
    required int policyVersion,
    required String preparationId,
    required String eventId,
    required String assignmentId,
    required String rosterFrozenAt,
    required String anchorBoot,
    required int anchorElapsedMs,
    required int deadlineElapsedMs,
    required List<OfflineRosterStudent> entries,
  }) {
    if (policyVersion != 1 && policyVersion != 2) {
      throw ArgumentError('Unsupported attendance policy version.');
    }
    offlineUuid(staffUserId);
    offlineUuid(preparationId);
    offlineUuid(eventId);
    offlineUuid(assignmentId);
    offlineInstant(rosterFrozenAt);
    if (anchorBoot.trim().isEmpty || deadlineElapsedMs <= anchorElapsedMs) {
      throw ArgumentError('Conservative elapsed-time deadline is required.');
    }
    if (entries.isEmpty || entries.length > rosterMaxPerPreparation) {
      throw RangeError.range(
        entries.length,
        1,
        rosterMaxPerPreparation,
        'entries.length',
      );
    }

    _ensureOpen();
    _database.execute('BEGIN IMMEDIATE;');
    try {
      // Ensure the preparation exists, belongs to this owner, and is still
      // non-terminal/capturable before caching display metadata.
      if (policyVersion == 1) {
        final prep = _database.select(
          '''
          SELECT p.event_id, r.assignment_id, a.intent_count, a.terminal
          FROM offline_preparations p
          JOIN offline_requests r ON r.request_id = p.request_id
          LEFT JOIN offline_accounting a
            ON a.preparation_id = p.preparation_id
           AND a.staff_user_id = p.staff_user_id
          WHERE p.preparation_id = ? AND p.staff_user_id = ?;
          ''',
          [preparationId, staffUserId],
        );
        if (prep.length != 1 ||
            prep.single['event_id'] != eventId ||
            prep.single['assignment_id'] != assignmentId ||
            prep.single['intent_count'] != null ||
            prep.single['terminal'] != null) {
          throw StateError('Active Policy 1 preparation is unavailable.');
        }
      } else {
        final prep = _database.select(
          '''
          SELECT p.event_id, r.assignment_id, p.capture_closed,
                 p.disposition, p.intent_count
          FROM offline_v2_preparations p
          JOIN offline_v2_requests r ON r.request_id = p.request_id
          WHERE p.preparation_id = ? AND p.staff_user_id = ?;
          ''',
          [preparationId, staffUserId],
        );
        if (prep.length != 1 ||
            prep.single['event_id'] != eventId ||
            prep.single['assignment_id'] != assignmentId ||
            prep.single['capture_closed'] != 0 ||
            prep.single['disposition'] != null ||
            prep.single['intent_count'] != null) {
          throw StateError('Active Policy 2 preparation is unavailable.');
        }
      }

      // Clear any foreign-account metadata and replace any prior metadata for
      // this exact preparation without touching evidence/preparations.
      _database.execute(
        'DELETE FROM offline_roster_metadata WHERE staff_user_id != ?;',
        [staffUserId],
      );
      _deleteRosterMetadataInTx(policyVersion, preparationId);

      // Enforce installation-wide caps (<= 3 preparations, <= 3,000 rows) by
      // evicting the oldest cached display projections if needed.
      while (true) {
        final totals = _database.select('''
          SELECT
            (SELECT count(*) FROM offline_roster_metadata) AS preps,
            (SELECT count(*) FROM offline_roster_entries) AS rows;
          ''').single;
        final currentPreps = totals['preps'] as int;
        final currentRows = totals['rows'] as int;
        if (currentPreps < rosterMaxCachedPreparations &&
            currentRows + entries.length <= rosterMaxCachedRows) {
          break;
        }
        final oldest = _database.select('''
          SELECT policy_version, preparation_id
          FROM offline_roster_metadata
          ORDER BY updated_order ASC
          LIMIT 1;
          ''');
        if (oldest.isEmpty) break;
        _deleteRosterMetadataInTx(
          oldest.single['policy_version'] as int,
          oldest.single['preparation_id'] as String,
        );
      }

      final nextOrder =
          (_database
                  .select(
                    'SELECT COALESCE(MAX(updated_order), 0) AS max_order '
                    'FROM offline_roster_metadata;',
                  )
                  .single['max_order']
              as int) +
          1;

      _database.execute(
        '''
        INSERT INTO offline_roster_metadata (
          policy_version, preparation_id, staff_user_id, event_id,
          assignment_id, roster_frozen_at, anchor_boot, anchor_elapsed_ms,
          deadline_elapsed_ms, total_count, updated_order
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
        ''',
        [
          policyVersion,
          preparationId,
          staffUserId,
          eventId,
          assignmentId,
          rosterFrozenAt,
          anchorBoot,
          anchorElapsedMs,
          deadlineElapsedMs,
          entries.length,
          nextOrder,
        ],
      );

      final stmt = _database.prepare('''
        INSERT INTO offline_roster_entries (
          policy_version, preparation_id, staff_user_id,
          student_id, full_name, year_level
        ) VALUES (?, ?, ?, ?, ?, ?);
      ''');
      try {
        for (final entry in entries) {
          if (entry.studentId.isEmpty || entry.fullName.trim().isEmpty) {
            throw const FormatException('Invalid roster student entry.');
          }
          stmt.execute([
            policyVersion,
            preparationId,
            staffUserId,
            entry.studentId,
            entry.fullName,
            entry.yearLevel,
          ]);
        }
      } finally {
        stmt.close();
      }

      // Defensive post-commit invariant verification.
      final verify = _database.select('''
        SELECT
          (SELECT count(*) FROM offline_roster_metadata) AS preps,
          (SELECT count(*) FROM offline_roster_entries) AS rows;
        ''').single;
      if ((verify['preps'] as int) > rosterMaxCachedPreparations ||
          (verify['rows'] as int) > rosterMaxCachedRows) {
        throw StateError('Installation roster metadata cache cap exceeded.');
      }

      _database.execute('COMMIT;');
    } catch (_) {
      _database.execute('ROLLBACK;');
      rethrow;
    }
  }

  /// Exact binary-collation lookup for confirmation display only.
  /// Fails closed (returns null) when elapsed time is unknown/uncertain,
  /// across a reboot, or once the conservative display deadline is reached.
  OfflineRosterStudent? lookupRosterMetadata({
    required int policyVersion,
    required String preparationId,
    required String studentId,
    required V2Observation clockNow,
    Stopwatch? sinceObservation,
  }) {
    _ensureOpen();
    if (studentId.isEmpty) return null;
    final boot = clockNow.boot;
    final elapsedMs = clockNow.elapsedMs;
    if (boot == null || elapsedMs == null) {
      return null;
    }

    final metaRows = _database.select(
      '''
      SELECT anchor_boot, anchor_elapsed_ms, deadline_elapsed_ms
      FROM offline_roster_metadata
      WHERE policy_version = ? AND preparation_id = ? AND staff_user_id = ?;
      ''',
      [policyVersion, preparationId, staffUserId],
    );
    if (metaRows.isEmpty) return null;
    final meta = metaRows.single;
    final anchorBoot = meta['anchor_boot'] as String;
    final anchorElapsed = meta['anchor_elapsed_ms'] as int;
    final deadlineElapsed = meta['deadline_elapsed_ms'] as int;

    // Reboot or elapsed deadline reached -> remove stale metadata only, fail closed.
    if (boot != anchorBoot || elapsedMs >= deadlineElapsed) {
      clearRosterMetadata(
        policyVersion: policyVersion,
        preparationId: preparationId,
      );
      return null;
    }
    // Monotonic regression -> uncertain elapsed time; fail closed.
    if (elapsedMs < anchorElapsed) {
      return null;
    }

    final rows = _database.select(
      '''
      SELECT student_id, full_name, year_level
      FROM offline_roster_entries
      WHERE policy_version = ? AND preparation_id = ?
        AND staff_user_id = ? AND student_id = ?
      LIMIT 1;
      ''',
      [policyVersion, preparationId, staffUserId, studentId],
    );
    if (rows.isEmpty) return null;
    final row = rows.single;
    final displayLease = RosterDisplayLease(
      sinceObservation ?? (Stopwatch()..start()),
      Duration(milliseconds: deadlineElapsed - elapsedMs),
      _rosterVisibility.putIfAbsent((
        policyVersion,
        preparationId,
      ), () => ValueNotifier(true)),
    );
    if (sinceObservation != null && displayLease.remaining <= Duration.zero) {
      return null;
    }
    return OfflineRosterStudent(
      displayLease: displayLease,
      studentId: row['student_id'] as String,
      fullName: row['full_name'] as String,
      yearLevel: row['year_level'] as int,
    );
  }

  void clearRosterMetadata({
    required int policyVersion,
    required String preparationId,
  }) {
    _ensureOpen();
    _database.execute('BEGIN IMMEDIATE;');
    try {
      _deleteRosterMetadataInTx(policyVersion, preparationId);
      _database.execute('COMMIT;');
    } catch (_) {
      _database.execute('ROLLBACK;');
      rethrow;
    }
  }

  /// Clears all cached roster metadata for the signed-in owner (used on
  /// sign-out / account switch). Never touches evidence or recovery tables.
  void clearAllRosterMetadataForOwner() {
    _ensureOpen();
    _invalidateRosterVisibility();
    _database.execute('BEGIN IMMEDIATE;');
    try {
      _database.execute(
        'DELETE FROM offline_roster_metadata WHERE staff_user_id = ?;',
        [staffUserId],
      );
      _database.execute('COMMIT;');
    } catch (_) {
      _database.execute('ROLLBACK;');
      rethrow;
    }
  }

  /// Clears any cached roster metadata belonging to another account when
  /// switching accounts on this installation.
  void clearOtherAccountRosterMetadata() {
    _ensureOpen();
    _database.execute('BEGIN IMMEDIATE;');
    try {
      _database.execute(
        'DELETE FROM offline_roster_metadata WHERE staff_user_id != ?;',
        [staffUserId],
      );
      _database.execute('COMMIT;');
    } catch (_) {
      _database.execute('ROLLBACK;');
      rethrow;
    }
  }

  /// Read-only inspection helper for diagnostics and tests.
  ({int preparations, int rows}) rosterMetadataInstallationCounts() {
    _ensureOpen();
    final row = _database.select('''
      SELECT
        (SELECT count(*) FROM offline_roster_metadata) AS preps,
        (SELECT count(*) FROM offline_roster_entries) AS rows;
      ''').single;
    return (preparations: row['preps'] as int, rows: row['rows'] as int);
  }

  /// Read-only inspection helper for tests verifying conservative deadline
  /// anchoring and account isolation.
  ({
    String staffUserId,
    String rosterFrozenAt,
    String anchorBoot,
    int anchorElapsedMs,
    int deadlineElapsedMs,
    int totalCount,
  })?
  readRosterMetadataHeader({
    required int policyVersion,
    required String preparationId,
  }) {
    _ensureOpen();
    final rows = _database.select(
      '''
      SELECT staff_user_id, roster_frozen_at, anchor_boot,
             anchor_elapsed_ms, deadline_elapsed_ms, total_count
      FROM offline_roster_metadata
      WHERE policy_version = ? AND preparation_id = ? AND staff_user_id = ?;
      ''',
      [policyVersion, preparationId, staffUserId],
    );
    if (rows.isEmpty) return null;
    final row = rows.single;
    return (
      staffUserId: row['staff_user_id'] as String,
      rosterFrozenAt: row['roster_frozen_at'] as String,
      anchorBoot: row['anchor_boot'] as String,
      anchorElapsedMs: row['anchor_elapsed_ms'] as int,
      deadlineElapsedMs: row['deadline_elapsed_ms'] as int,
      totalCount: row['total_count'] as int,
    );
  }
}
