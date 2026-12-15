import 'dart:async';

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'account_identity.dart';
import 'dash_theme.dart';
import 'development_scan_policy.dart';
import 'entry_v2.dart';
import 'entry_v2_workspace.dart';
import 'offline_capture.dart';
import 'offline_completion.dart';
import 'scan_ingestion.dart';
import 'secure_attendance_store.dart';
import 'student_qr_scanner.dart';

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

class SupabaseStaffGateway implements StaffGateway, AccountIdentityGateway {
  SupabaseStaffGateway(this.client);

  final SupabaseClient client;
  static const redirect = 'dev.hnudash.mobile://login-callback';

  @override
  String? get account => client.auth.currentSession?.user.id;

  @override
  Stream<String?> get authChanges =>
      client.auth.onAuthStateChange.map((event) => event.session?.user.id);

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
    this.onSessionChanged,
    this.appearance = ThemeMode.system,
    this.appearanceBusy = false,
    this.appearanceError,
    this.onAppearanceChanged,
  });

  final StaffGateway gateway;
  final StaffScanGateway? scanGateway;
  final Widget Function()? scannerPageBuilder;
  final ValueChanged<bool>? onSessionChanged;
  final ThemeMode appearance;
  final bool appearanceBusy;
  final String? appearanceError;
  final ValueChanged<ThemeMode>? onAppearanceChanged;

  @override
  State<StaffWorkspace> createState() => _StaffWorkspaceState();
}

enum StaffRoot { events, activity, settings }

class _StaffWorkspaceState extends State<StaffWorkspace>
    with WidgetsBindingObserver {
  StreamSubscription<String?>? _auth;
  String? _account;
  StaffRoot _root = StaffRoot.events;
  List<StaffEvent> _events = [];
  StaffEvent? _selected;
  List<Checkpoint> _checkpoints = [];
  Checkpoint? _selectedCheckpoint;
  String? _error;
  bool _busy = false;
  int _epoch = 0;
  int _accountEpoch = 0;
  int _identityEpoch = 0;
  AccountIdentity? _identity;
  bool _identityLoading = false;
  bool _identityUnavailable = false;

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
  bool _offlineMode = false;
  bool _foreground = true;
  int _syncEpoch = 0;
  int _offlineOffset = 0;
  Timer? _offlineTimer;

  OfflineScanGateway? get _offlineGateway {
    final Object? gateway = widget.scanGateway;
    return gateway is OfflineScanGateway ? gateway : null;
  }

  List<ScanRecord> _scanRecords = [];
  bool _scanStoreReady = false;
  bool _scanBusy = false;
  bool _hasUnresolvedScans = false;
  int _scanEpoch = 0;
  String? _scanStoreError;
  String? _scanMessage;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _account = widget.gateway.account;
    _auth = widget.gateway.authChanges.listen(
      _onAuth,
      onError: (Object _) => _onAuth(null),
    );
    if (_account != null) {
      _refresh();
      _bindScanAccount(_account!);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (!_foreground) {
      _identityEpoch++;
      setState(() {
        _identity = null;
        _identityLoading = false;
        _identityUnavailable = true;
      });
      _syncEpoch++;
      // A known foreground interruption requires an explicit status check
      // before capture resumes, without replacing the original time anchor.
      _exitOffline();
      setState(() => _preparationStatus = null);
      return;
    }
    if (widget.gateway.account != _account) {
      _onAuth(widget.gateway.account);
    } else if (_account != null) {
      if (!_offlineMode && !_scanBusy) _refresh();
      if (!_scanBusy) _refreshScanRecords(_account!);
    }
  }

  void _clear() {
    _epoch++;
    _scanEpoch++;
    _accountEpoch++;
    _identityEpoch++;
    _syncEpoch++;
    _offlineTimer?.cancel();
    final confirmation = _offlineConfirmationRoute;
    _offlineConfirmationRoute = null;
    if (confirmation != null && confirmation.isActive) {
      confirmation.navigator?.removeRoute(confirmation);
    }
    setState(() {
      _root = StaffRoot.events;
      _identity = null;
      _identityLoading = false;
      _identityUnavailable = false;
      _events = [];
      _selected = null;
      _checkpoints = [];
      _selectedCheckpoint = null;
      _error = null;
      _busy = false;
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

  void _onAuth(String? id) {
    if (!mounted) return;
    if (id != _account) {
      _account = id;
      _clear();
      widget.onSessionChanged?.call(id != null);
      if (id != null) {
        _refresh();
        _bindScanAccount(id);
      } else {
        unawaited(widget.scanGateway?.close());
      }
    } else if (id == null) {
      _clear();
      widget.onSessionChanged?.call(false);
      unawaited(widget.scanGateway?.close());
    } else {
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

  Future<void> _bindScanAccount(String id) async {
    final gateway = widget.scanGateway;
    if (gateway == null) return;
    final version = ++_scanEpoch;
    setState(() {
      _scanRecords = [];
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
      final offline = _offlineGateway;
      final counts = offline?.offlineCounts();
      final offlineRecords = offline?.recentOffline();
      final syncGroups = offline?.offlineSyncGroups() ?? [];
      final preparations =
          offline?.preparations(offset: _preparationOffset) ?? [];
      final preparation = offline?.activePreparation;
      setState(() {
        _scanRecords = records;
        _hasUnresolvedScans = unresolved;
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
    } catch (_) {
      if (!_validScan(version, id)) return;
      setState(() {
        _scanStoreReady = false;
        _scanStoreError = 'Secure attendance storage could not be opened. Scanning is disabled; existing records have been preserved.';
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
      setState(() {
        _scanRecords = records;
        _hasUnresolvedScans = unresolved;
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
      _identity = null;
      _identityLoading = available;
      _identityUnavailable = !available;
    });
    if (!available) return;
    try {
      final identity = await gateway.accountIdentity(owner, current);
      if (!current()) return;
      setState(() {
        _identity = identity;
        _identityLoading = false;
      });
    } catch (_) {
      if (!current()) return;
      setState(() {
        _identityLoading = false;
        _identityUnavailable = true;
      });
    }
  }

  Future<void> _refresh() async {
    final id = _account;
    if (id == null || _offlineMode || _scanBusy) return;
    unawaited(_refreshIdentity());
    final version = ++_epoch;
    setState(() {
      _events = [];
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
        _busy = false;
      });
    } catch (_) {
      if (!_valid(version, id)) return;
      setState(() {
        _busy = false;
        _error = 'Could not load events. Check your session, permissions, and connection.';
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
        _error = 'Event access could not be verified. Refresh assignments.';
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

    final studentId = await Navigator.of(context).push<String>(
      MaterialPageRoute(
        builder: (_) =>
            widget.scannerPageBuilder?.call() ?? const StudentQrScannerPage(),
      ),
    );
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
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Event: ${event.title}'),
            Text('Checkpoint: ${checkpoint.label} (${checkpoint.direction})'),
            Text('Student ID: ${maskStudentId(studentId)}'),
            const Text(
              'Save and submit this scan online. Attendance is not finalized.',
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
        _scanMessage = 'The attempt could not be saved securely. No Backend receipt is confirmed; do not scan again until storage is checked.';
      });
      await _refreshScanRecords(account);
    }
  }

  bool _validScanAccount(String id, int generation) =>
      mounted &&
      _accountEpoch == generation &&
      _account == id &&
      widget.gateway.account == id;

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
        _scanMessage = 'The same pending attempt could not be retried. No new scan was created.';
      });
      await _refreshScanRecords(account);
    }
  }

  void _invalidateOffline() {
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
        _scanMessage = 'Offline preparation could not be verified. Existing evidence is retained.';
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
              _scanMessage = 'Offline capture context expired or became unsafe. Reconnect and prepare again. Saved claims are retained.';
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

  void _exitOffline() {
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
      final studentId = await Navigator.of(context).push<String>(
        MaterialPageRoute(
          builder: (_) =>
              widget.scannerPageBuilder?.call() ?? const StudentQrScannerPage(),
        ),
      );
      if (studentId == null ||
          !mounted ||
          !valid() ||
          !isApprovedDevelopmentStudentId(studentId)) {
        return;
      }
      final confirmation = DialogRoute<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Confirm offline capture'),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Event: ${preparation.title}'),
              Text('Checkpoint: ${checkpoint.label} (${checkpoint.direction})'),
              Text('Student ID: ${maskStudentId(studentId)}'),
              const Text(
                'Save locally as unverified evidence, not attendance.',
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
              child: const Text('Save offline claim'),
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
        _scanMessage = 'Saved locally — unverified offline claim. No upload or attendance acceptance was performed.';
      });
      await _refreshScanRecords(account);
    } on OfflineCaptureException catch (error) {
      if (!_validScanAccount(account, generation)) return;
      setState(() => _scanMessage = error.message);
    } catch (_) {
      if (!_validScanAccount(account, generation)) return;
      setState(() {
        _scanMessage = 'The offline claim could not be saved securely. Existing evidence is retained; reload before retrying.';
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
          title: const Text('Confirm immutable completion'),
          scrollable: true,
          content: Text(
            '${item.preparation.title}\nPreparation: $id\n'
            'Acknowledged claims: $count\n'
            'This stops new capture for this preparation. This declaration '
            'is not proof of all evidence or accepted attendance.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Declare completion'),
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
        _scanMessage = 'Sync interrupted. No unconfirmed claim was removed. Reload and retry explicitly.';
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

  Widget _offlineRecordCard(OfflineClaim claim) {
    final received = claim.receivedAt;
    final status = switch (claim.status) {
      OfflineClaimStatus.queued => 'LOCALLY QUEUED — unverified',
      OfflineClaimStatus.submitted => 'SUBMITTED — awaiting review',
      OfflineClaimStatus.blocked => 'BLOCKED — contact support',
    };
    return Card(
      child: ListTile(
        title: Text(status),
        subtitle: Text(
          'Student ID: ${maskStudentId(claim.studentId)}\n'
          'Claimed: ${manilaTime(claim.claimedAt)} (untrusted)\n'
          '${received == null ? '' : 'Server received: ${manilaTime(received)}\n'}'
          'Preparation UUID: ${claim.preparationId}\n'
          'Capture UUID: ${claim.id}',
        ),
        isThreeLine: true,
      ),
    );
  }

  Future<void> _openV2Assignments({String? organizationId}) async {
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
    // A pending legacy list/detail read must not delay successor recovery.
    // Fence its presentation continuation before acquiring the route lease.
    _epoch++;
    setState(() {
      _busy = false;
      _scanBusy = true;
      _scanMessage = null;
    });
    var uncertainExit = false;
    try {
      bool foreground() => mounted && _foreground;
      final controller = scanGateway.openV2Workspace(foreground);
      try {
        final discovery = V2Discovery(
          owner: account,
          available: () => controller.accountAvailable && _foreground,
          session: gateway.currentStaffSession,
          organizationClient: gateway.client,
          rpc: (name, parameters, token) =>
              pinnedV2DiscoveryRpc(gateway.client, name, parameters, token),
        );
        uncertainExit =
            await Navigator.of(context).push<bool>(
              MaterialPageRoute(
                builder: (_) => EntryV2Workspace(
                  controller: controller,
                  discovery: discovery,
                  accountChanges: gateway.authChanges,
                  organizationId: organizationId,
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
          _scanMessage = 'Policy-2 workspace unavailable. Evidence retained.';
        });
      }
    } finally {
      if (_validScanAccount(account, generation)) {
        setState(() => _scanBusy = false);
        await _refreshScanRecords(account);
        if (uncertainExit && _validScanAccount(account, generation)) {
          setState(() {
            _scanMessage =
                'Policy 2 operation outcome may be unknown. Original '
                'evidence is retained; reenter Activity to check status or '
                'retry only the original saved request.';
          });
        }
      }
    }
  }

  Future<void> _signIn() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.gateway.signIn();
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = 'Google sign-in could not start. Check OAuth setup.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _signOut() async {
    _account = null;
    _clear();
    widget.onSessionChanged?.call(false);
    try {
      await widget.scanGateway?.close();
    } catch (_) {
      // Keep the UI cleared and continue signing out.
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

  String _statusLabel(ScanStatus status) => switch (status) {
    ScanStatus.pending => 'PENDING — no Backend receipt',
    ScanStatus.accepted => 'ACCEPTED — evidence received',
    ScanStatus.rejected => 'REJECTED — attempt recorded',
    ScanStatus.duplicate => 'DUPLICATE — no new accepted capture',
    ScanStatus.blocked => 'BLOCKED — contact support',
    ScanStatus.legacy => 'LEGACY — unassigned',
  };

  Widget _scanRecordCard(ScanRecord record) {
    final receipt = record.receivedAt;
    final subtitle = record.status == ScanStatus.blocked
        ? 'Student ID: ${maskStudentId(record.studentId)}\n'
              'Terminal conflict — no retry. Contact support with scan UUID '
              '${record.scanId}. Original evidence is preserved.'
        : receipt == null
        ? 'Student ID: ${maskStudentId(record.studentId)}\nNo authoritative receipt is stored.'
        : 'Student ID: ${maskStudentId(record.studentId)}\n'
              'Backend received: ${manilaTime(DateTime.parse(receipt))}'
              '${record.replayed == true ? '\nOriginal receipt recovered' : ''}';
    return Card(
      child: ListTile(
        title: Text(_statusLabel(record.status)),
        subtitle: Text(subtitle),
        isThreeLine: true,
        trailing: record.status == ScanStatus.pending
            ? TextButton(
                onPressed: _scanBusy || _offlineMode
                    ? null
                    : () => _retryScan(record),
                child: const Text('Retry'),
              )
            : null,
      ),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _epoch++;
    _scanEpoch++;
    _identityEpoch++;
    _auth?.cancel();
    _offlineTimer?.cancel();
    unawaited(widget.scanGateway?.close());
    super.dispose();
  }

  List<Widget> _identityChildren(BuildContext context) {
    if (widget.gateway is! AccountIdentityGateway ||
        widget.gateway.account != _account) {
      return [];
    }
    final identity = _identity;
    final supportsV2 =
        widget.gateway is SupabaseStaffGateway &&
        widget.scanGateway is SupabaseStaffScanGateway;
    final canOpenV2 =
        supportsV2 && _scanStoreReady && !_scanBusy && _foreground;
    return [
      Text('Account', style: Theme.of(context).textTheme.headlineSmall),
      if (_identityLoading) const Text('Checking verified account…'),
      if (_identityUnavailable)
        const Text(
          'Online account context unavailable. Refresh when connected. '
          'Original evidence and recovery remain separate.',
        ),
      if (identity != null) ...[
        if (identity.studentName != null) Text(identity.studentName!),
        Text(identity.email),
        if (identity.studentName == null)
          const Text(
            'Student identity not linked. Use HNU DASH Web to recheck '
            'your link. Assigned officer access is separate.',
          ),
        if (identity.affiliations.isEmpty)
          const Text('No active organization affiliations reported.'),
        for (final affiliation in identity.affiliations)
          Card(
            child: ListTile(
              title: Text(
                organizationLabel(
                  affiliation.organizationId,
                  identity.organizationNames,
                ),
              ),
              subtitle: Text(
                '${affiliation.role == 'leader' ? 'Head' : 'Officer'}'
                '${supportsV2 ? ' · View organization assignments' : ''}',
              ),
              trailing: supportsV2 ? const Icon(Icons.chevron_right) : null,
              onTap: canOpenV2
                  ? () => _openV2Assignments(
                      organizationId: affiliation.organizationId,
                    )
                  : null,
            ),
          ),
      ],
    ];
  }

  List<Widget> _settingsChildren(BuildContext context) {
    return [
      Text('Appearance', style: Theme.of(context).textTheme.headlineSmall),
      const Text('Saved on this device only. Sign-in uses system theme.'),
      const SizedBox(height: 16),
      for (final mode in ThemeMode.values)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Semantics(
            selected: widget.appearance == mode,
            child: OutlinedButton.icon(
              onPressed:
                  widget.appearanceBusy || widget.onAppearanceChanged == null
                  ? null
                  : () => widget.onAppearanceChanged?.call(mode),
              icon: Icon(
                widget.appearance == mode
                    ? Icons.check_circle
                    : Icons.circle_outlined,
              ),
              label: Text(switch (mode) {
                ThemeMode.system => 'System',
                ThemeMode.light => 'Light',
                ThemeMode.dark => 'Dark',
              }),
              style: OutlinedButton.styleFrom(minimumSize: const Size(48, 48)),
            ),
          ),
        ),
      if (widget.appearanceBusy) const LinearProgressIndicator(),
      if (widget.onAppearanceChanged == null)
        const Text('Appearance controls are unavailable.'),
      if (widget.appearanceError != null)
        Semantics(liveRegion: true, child: Text(widget.appearanceError!)),
      const SizedBox(height: 24),
      OutlinedButton.icon(
        onPressed:
            _busy ||
                _scanBusy ||
                _offlineMode ||
                widget.gateway.account != _account
            ? null
            : _signOut,
        icon: const Icon(Icons.logout),
        label: const Text('Sign out'),
        style: OutlinedButton.styleFrom(minimumSize: const Size(48, 48)),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final signedIn = _account != null;
    final root = signedIn ? _root : StaffRoot.events;
    final canChangeRoot =
        signedIn &&
        !_busy &&
        !_scanBusy &&
        !_offlineMode &&
        widget.gateway.account == _account;
    final useRail =
        signedIn &&
        MediaQuery.sizeOf(context).width >= 700 &&
        MediaQuery.textScalerOf(context).scale(14) <= 21;
    final extendedRail = useRail && MediaQuery.sizeOf(context).width >= 900;
    final legacyOrganizations = _events.map((e) => e.organizationId).toSet();
    final eventIsOpen = _selected?.state == 'OPEN';
    final canScan =
        signedIn &&
        eventIsOpen &&
        !_offlineMode &&
        _selectedCheckpoint != null &&
        _scanStoreReady &&
        !_scanBusy &&
        !_hasUnresolvedScans &&
        widget.scanGateway != null;

    final bottomPadding = MediaQuery.paddingOf(context).bottom;
    final signInPadding = EdgeInsets.fromLTRB(20, 20, 20, 20 + bottomPadding);
    final errorColor = Theme.of(context).colorScheme.error;
    return PopScope<Object?>(
      canPop:
          !signedIn ||
          (!_offlineMode && (root == StaffRoot.events || !canChangeRoot)),
      onPopInvokedWithResult: (didPop, _) {
        if (didPop || !mounted) return;
        if (_offlineMode) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Exit offline capture mode before leaving.'),
            ),
          );
        } else if (canChangeRoot) {
          setState(() => _root = StaffRoot.events);
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(
            signedIn
                ? switch (root) {
                    StaffRoot.events => 'HNU DASH Staff',
                    StaffRoot.activity => 'Activity',
                    StaffRoot.settings => 'Settings',
                  }
                : 'HNU DASH',
          ),
          actions: [
            if (signedIn && root == StaffRoot.events)
              IconButton(
                tooltip: 'Refresh assignments',
                onPressed: _busy || _scanBusy || _offlineMode ? null : _refresh,
                icon: const Icon(Icons.refresh),
              ),
          ],
        ),
        bottomNavigationBar: signedIn && !useRail
            ? NavigationBar(
                selectedIndex: root.index,
                onDestinationSelected: canChangeRoot
                    ? (index) => setState(() => _root = StaffRoot.values[index])
                    : null,
                destinations: const [
                  NavigationDestination(
                    key: Key('root-events'),
                    icon: Icon(Icons.event_outlined),
                    label: 'Events',
                  ),
                  NavigationDestination(
                    key: Key('root-activity'),
                    icon: Icon(Icons.history_outlined),
                    label: 'Activity',
                  ),
                  NavigationDestination(
                    key: Key('root-settings'),
                    icon: Icon(Icons.settings_outlined),
                    label: 'Settings',
                  ),
                ],
              )
            : null,
        body: Row(
          children: [
            if (useRail)
              NavigationRail(
                selectedIndex: root.index,
                extended: extendedRail,
                onDestinationSelected: canChangeRoot
                    ? (index) => setState(() => _root = StaffRoot.values[index])
                    : null,
                labelType: extendedRail
                    ? NavigationRailLabelType.none
                    : NavigationRailLabelType.all,
                destinations: const [
                  NavigationRailDestination(
                    icon: Icon(Icons.event_outlined),
                    label: Text('Events', key: Key('root-events')),
                  ),
                  NavigationRailDestination(
                    icon: Icon(Icons.history_outlined),
                    label: Text('Activity', key: Key('root-activity')),
                  ),
                  NavigationRailDestination(
                    icon: Icon(Icons.settings_outlined),
                    label: Text('Settings', key: Key('root-settings')),
                  ),
                ],
              ),
            Expanded(
              child: RefreshIndicator(
                onRefresh: signedIn && root == StaffRoot.events
                    ? _refresh
                    : () async {},
                child: ListView(
                  padding: signedIn ? const EdgeInsets.all(20) : signInPadding,
                  children: [
                    if (!signedIn) ...[
                      const DashBrand(subtitle: 'Attendance management'),
                      const SizedBox(height: 16),
                      Text(
                        'Staff sign-in',
                        style: Theme.of(context).textTheme.headlineSmall,
                      ),
                      const SizedBox(height: 8),
                      const Text(
                        'Use your verified HNU Google account. Staff access is assigned by HNU DASH.',
                      ),
                      const SizedBox(height: 24),
                      const DashNotice(
                        status: DashStatus.warning,
                        icon: Icons.science_outlined,
                        title: 'DEVELOPMENT ONLY',
                        message: developmentOnlyMessage,
                      ),
                      const SizedBox(height: 24),
                      FilledButton(
                        onPressed: _busy ? null : _signIn,
                        style: FilledButton.styleFrom(
                          minimumSize: const Size(48, 48),
                        ),
                        child: const Text('Continue with Google'),
                      ),
                      if (_busy)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          child: Semantics(
                            liveRegion: true,
                            child: const Text('Starting Google sign-in…'),
                          ),
                        ),
                    ] else if (root == StaffRoot.events) ...[
                      if (_selected == null && !_offlineMode)
                        const DashNotice(
                          status: DashStatus.warning,
                          icon: Icons.science_outlined,
                          title: 'DEVELOPMENT ONLY',
                          message: developmentOnlyMessage,
                        )
                      else
                        const Card(
                          child: ListTile(
                            leading: Icon(Icons.science_outlined),
                            title: Text('DEVELOPMENT ONLY'),
                            subtitle: Text(developmentOnlyMessage),
                          ),
                        ),
                      if (!_offlineMode) ...[
                        if (widget.gateway is SupabaseStaffGateway &&
                            widget.scanGateway is SupabaseStaffScanGateway)
                          FilledButton(
                            onPressed:
                                _scanStoreReady && !_scanBusy && _foreground
                                ? _openV2Assignments
                                : null,
                            child: const Text('Policy 2 — assigned events'),
                          ),
                        ..._identityChildren(context),
                        if (widget.gateway is SupabaseStaffGateway)
                          const Text(
                            'Use Activity for saved evidence and recovery. '
                            'Organization links above filter assigned events.',
                          ),
                        Text(
                          widget.gateway is SupabaseStaffGateway
                              ? 'Legacy policy 1 — assigned events'
                              : 'Assigned events',
                          style: Theme.of(context).textTheme.headlineSmall,
                        ),
                        const Text('Last loaded assignments • Asia/Manila'),
                      ],
                    ] else if (root == StaffRoot.activity) ...[
                      const DashNotice(
                        status: DashStatus.warning,
                        icon: Icons.science_outlined,
                        title: 'DEVELOPMENT ONLY',
                        message: developmentOnlyMessage,
                      ),
                      const SizedBox(height: 16),
                      Text(
                        'Activity',
                        style: Theme.of(context).textTheme.headlineSmall,
                      ),
                      const Text('Recent attempts and account-scoped recovery'),
                      if (widget.scanGateway == null)
                        const Text(
                          'Secure activity is unavailable in this configuration.',
                        ),
                      if (widget.gateway is SupabaseStaffGateway &&
                          widget.scanGateway is SupabaseStaffScanGateway)
                        OutlinedButton(
                          onPressed:
                              _scanStoreReady && !_scanBusy && _foreground
                              ? _openV2Assignments
                              : null,
                          child: const Text(
                            'Policy 2 — saved evidence and recovery',
                          ),
                        ),
                    ] else if (root == StaffRoot.settings) ...[
                      ..._settingsChildren(context),
                    ],
                    if (_busy && root == StaffRoot.events)
                      const Center(child: CircularProgressIndicator()),
                    if (_error != null && root == StaffRoot.events) ...[
                      if (signedIn)
                        Text(_error!, key: const Key('workspace-error'))
                      else
                        Semantics(
                          liveRegion: true,
                          child: Text(
                            _error!,
                            key: const Key('workspace-error'),
                            style: TextStyle(color: errorColor),
                          ),
                        ),
                      if (signedIn)
                        TextButton(
                          onPressed: _refresh,
                          child: const Text('Retry'),
                        ),
                    ],
                    if (signedIn &&
                        root == StaffRoot.events &&
                        !_busy &&
                        _error == null &&
                        _events.isEmpty)
                      Text(
                        widget.gateway is SupabaseStaffGateway
                            ? 'No legacy assigned events are currently available.'
                            : 'No assigned events are currently available.',
                      ),
                    if (signedIn && root == StaffRoot.events && !_offlineMode)
                      for (final organization in legacyOrganizations) ...[
                        if (organization != null)
                          Text(
                            organizationLabel(
                              organization,
                              _identity?.organizationNames ?? const {},
                            ),
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                        for (final event in _events)
                          if (event.organizationId == organization)
                            Card(
                              child: ListTile(
                                title: Text(event.title),
                                subtitle: Text(
                                  '${manilaTime(event.start)} – ${manilaTime(event.end)}\nLast observed state: ${event.state}',
                                ),
                                isThreeLine: true,
                                selected: _selected?.id == event.id,
                                onTap: _scanBusy ? null : () => _open(event),
                              ),
                            ),
                      ],
                    if (signedIn &&
                        root == StaffRoot.events &&
                        !_offlineMode &&
                        _selected != null &&
                        !_busy) ...[
                      Text(
                        'Checkpoints — ${_selected!.title}',
                        style: const TextStyle(fontSize: 20),
                      ),
                      Text('Last observed event state: ${_selected!.state}'),
                      if (!eventIsOpen)
                        const Text(
                          'Last observed event is not OPEN. Refresh assignments.',
                        ),
                      if (eventIsOpen)
                        const Text(
                          'Choose a checkpoint. The server validates each scan.',
                        ),
                      if (_checkpoints.isEmpty)
                        const Text('No checkpoints available.'),
                      for (final checkpoint in _checkpoints)
                        Card(
                          child: ListTile(
                            title: Text(checkpoint.label),
                            subtitle: Text(
                              '${checkpoint.direction} • ${manilaTime(checkpoint.start)} – ${manilaTime(checkpoint.end)}',
                            ),
                            selected: _selectedCheckpoint?.id == checkpoint.id,
                            trailing: _selectedCheckpoint?.id == checkpoint.id
                                ? const Icon(Icons.check_circle)
                                : const Icon(Icons.circle_outlined),
                            onTap: _scanBusy
                                ? null
                                : () => setState(() {
                                    _selectedCheckpoint = checkpoint;
                                    _scanMessage = null;
                                  }),
                          ),
                        ),
                      if (_offlineGateway != null &&
                          eventIsOpen &&
                          _selected!.offlineEnabled &&
                          _selected!.assignmentId != null &&
                          _selected!.uploadCutoff != null &&
                          _checkpoints.isNotEmpty)
                        OutlinedButton(
                          onPressed:
                              _scanStoreReady &&
                                  !_scanBusy &&
                                  !_hasUnresolvedScans
                              ? _prepareOffline
                              : null,
                          child: const Text('Prepare offline (online)'),
                        ),
                      if (_offlinePreparation?.eventId == _selected!.id)
                        const Text(
                          'Preparation saved. Open Activity to enter offline mode.',
                        ),
                      if (canScan)
                        FilledButton.icon(
                          onPressed: _startScan,
                          icon: const Icon(Icons.qr_code_scanner),
                          label: const Text('Scan Student ID'),
                        ),
                    ],
                    if (signedIn && root != StaffRoot.settings && _scanBusy)
                      const LinearProgressIndicator(),
                    if (signedIn &&
                        root != StaffRoot.settings &&
                        _scanMessage != null)
                      Semantics(
                        liveRegion: true,
                        child: Text(
                          _scanMessage!,
                          key: const Key('scan-result-message'),
                        ),
                      ),
                    if (signedIn &&
                        root == StaffRoot.activity &&
                        _scanStoreReady &&
                        _offlineGateway != null) ...[
                      const SizedBox(height: 16),
                      const Text(
                        'Legacy policy 1 — offline evidence',
                        style: TextStyle(fontSize: 20),
                      ),
                      Semantics(
                        liveRegion: true,
                        child: Text(
                          'Locally queued: ${_offlineCounts.queued} • '
                          'Submitted for review: ${_offlineCounts.submitted} • '
                          'Blocked: ${_offlineCounts.blocked}',
                          key: const Key('offline-queue-counts'),
                        ),
                      ),
                      const Text(
                        'Account-wide counts, not official attendance. '
                        'Queued claims have no saved server acknowledgement.',
                      ),
                      if (_offlinePreparation != null && !_offlineMode) ...[
                        Text('Prepared: ${_offlinePreparation!.title}'),
                        OutlinedButton(
                          onPressed: _scanBusy || _busy || _hasUnresolvedScans
                              ? null
                              : _enterOffline,
                          child: const Text('Enter offline capture mode'),
                        ),
                        const Text('Requires an online status check.'),
                      ],
                      if (_offlineMode && _offlinePreparation != null) ...[
                        Text('OFFLINE MODE — ${_offlinePreparation!.title}'),
                        Text(
                          'Preparation expires: ${manilaTime(_offlinePreparation!.expires)}',
                        ),
                        const Text(
                          'Saved locally only. The server must still review evidence.',
                        ),
                        for (final checkpoint
                            in _offlinePreparation!.checkpoints)
                          ListTile(
                            title: Text(checkpoint.label),
                            subtitle: Text(
                              '${checkpoint.direction} • ${manilaTime(checkpoint.opens)} – ${manilaTime(checkpoint.closes)}',
                            ),
                            selected: _offlineCheckpoint?.id == checkpoint.id,
                            trailing: _offlineCheckpoint?.id == checkpoint.id
                                ? const Icon(Icons.check_circle)
                                : const Icon(Icons.circle_outlined),
                            onTap: _scanBusy
                                ? null
                                : () => setState(
                                    () => _offlineCheckpoint = checkpoint,
                                  ),
                          ),
                        if (_offlineCheckpoint != null && !_canCaptureOffline)
                          const Text(
                            'Capture is unavailable until the checkpoint and lease bounds are safely established.',
                          ),
                        FilledButton.icon(
                          onPressed: _canCaptureOffline
                              ? _startOfflineCapture
                              : null,
                          icon: const Icon(Icons.qr_code_scanner),
                          label: const Text(
                            closedAlpha
                                ? 'Scan HNU ID offline'
                                : 'Scan synthetic ID offline',
                          ),
                        ),
                        TextButton(
                          onPressed: _exitOffline,
                          child: const Text('Exit offline capture mode'),
                        ),
                      ],
                      if (_offlineSyncGroups.isNotEmpty) ...[
                        const Text(
                          'Select one preparation. Sync only uploads its queued claims.',
                        ),
                        DropdownButton<String>(
                          key: const Key('offline-sync-preparation'),
                          isExpanded: true,
                          value: _syncPreparationId,
                          hint: const Text('Select preparation to sync'),
                          items: [
                            for (final group in _offlineSyncGroups)
                              DropdownMenuItem(
                                value: group.id,
                                child: Text(
                                  '${group.title} • ${group.queued} queued\n${group.id}',
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                          ],
                          onChanged: _scanBusy
                              ? null
                              : (id) => setState(() => _syncPreparationId = id),
                        ),
                      ],
                      if (_syncPreparationId != null)
                        Text('Selected sync preparation: $_syncPreparationId'),
                      OutlinedButton(
                        onPressed: _scanBusy || _syncPreparationId == null
                            ? null
                            : _syncOffline,
                        child: const Text('Sync queued claims (online)'),
                      ),
                      TextButton(
                        onPressed: _scanBusy
                            ? null
                            : () => _refreshScanRecords(_account!),
                        child: const Text('Reload local evidence'),
                      ),
                      if (_preparations.isNotEmpty) ...[
                        const Text('Complete or recover a legacy preparation'),
                        DropdownButton<String>(
                          key: const Key('offline-status-preparation'),
                          isExpanded: true,
                          value: _statusPreparationId,
                          hint: const Text('Select preparation for status'),
                          items: [
                            for (final item in _preparations)
                              DropdownMenuItem(
                                value: item.preparation.id,
                                child: Text(
                                  '${item.preparation.title}\n${item.preparation.id}',
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                          ],
                          onChanged: _scanBusy
                              ? null
                              : (id) => setState(() {
                                  _statusPreparationId = id;
                                  _preparationStatus = null;
                                }),
                        ),
                        Wrap(
                          children: [
                            TextButton(
                              onPressed: _scanBusy || _preparationOffset == 0
                                  ? null
                                  : () => _pagePreparations(
                                      _preparationOffset - 10,
                                    ),
                              child: const Text('Previous preparations'),
                            ),
                            TextButton(
                              onPressed: _scanBusy || _preparations.length < 10
                                  ? null
                                  : () => _pagePreparations(
                                      _preparationOffset + 10,
                                    ),
                              child: const Text('Next preparations'),
                            ),
                          ],
                        ),
                        if (_selectedPreparation case final item?) ...[
                          Text(item.preparation.title),
                          Text('Preparation: ${item.preparation.id}'),
                          Text(
                            'Local: ${item.counts.queued} queued, '
                            '${item.counts.blocked} blocked, ${item.counts.submitted} submitted',
                          ),
                          if (item.intent != null)
                            Text(
                              'Saved declaration: ${item.intent} acknowledged claims',
                            ),
                          if (item.intent != null && item.accounting == null)
                            const Text(
                              'Completion unconfirmed — capture stopped.',
                            ),
                          if (item.accounting != null)
                            Text(
                              'Retained server accounting: ${item.accounting!.disposition}; '
                              '${item.accounting!.uploaded} uploaded',
                            ),
                          if (item.accounting != null &&
                              item.accounting!.declared !=
                                  item.counts.submitted)
                            const Text(
                              'Accounting differs from local evidence. Contact support.',
                            ),
                          if (_preparationStatus case final status?)
                            Text(
                              'Last checked server status: ${status.eventState}; '
                              '${status.uploaded} durable claims; '
                              '${status.accounting?.disposition ?? "unaccounted"}'
                              '${status.sealedAt != null ? " — sealed" : ""}',
                            )
                          else
                            const Text(
                              'Server status not checked for this selection.',
                            ),
                          OutlinedButton(
                            onPressed: _scanBusy
                                ? null
                                : _checkPreparationStatus,
                            child: const Text('Check server status (online)'),
                          ),
                          OutlinedButton(
                            onPressed: _scanBusy || !_mayComplete
                                ? null
                                : _completeSelectedPreparation,
                            child: Text(
                              item.intent == null
                                  ? 'Complete preparation (online)'
                                  : 'Retry saved declaration (online)',
                            ),
                          ),
                        ],
                      ],
                      if (_offlineRecords.isNotEmpty) ...[
                        Text(
                          'Offline claims ${_offlineOffset + 1}–'
                          '${_offlineOffset + _offlineRecords.length} of $_offlineTotal '
                          '(blocked first)',
                        ),
                        for (final claim in _offlineRecords)
                          _offlineRecordCard(claim),
                        Wrap(
                          children: [
                            TextButton(
                              onPressed: _scanBusy || _offlineOffset == 0
                                  ? null
                                  : () => _pageOfflineRecords(
                                      _offlineOffset - 10,
                                    ),
                              child: const Text('Previous claims'),
                            ),
                            TextButton(
                              onPressed:
                                  _scanBusy ||
                                      _offlineOffset + 10 >= _offlineTotal
                                  ? null
                                  : () => _pageOfflineRecords(
                                      _offlineOffset + 10,
                                    ),
                              child: const Text('Next claims'),
                            ),
                          ],
                        ),
                      ],
                    ],
                    if (signedIn &&
                        root != StaffRoot.settings &&
                        _scanStoreError != null)
                      Text(
                        _scanStoreError!,
                        key: const Key('scan-store-error'),
                      ),
                    if (signedIn &&
                        root != StaffRoot.settings &&
                        widget.scanGateway != null &&
                        !_scanStoreReady &&
                        _scanStoreError == null)
                      const Text('Opening encrypted attendance storage…'),
                    if (signedIn &&
                        root == StaffRoot.activity &&
                        _hasUnresolvedScans)
                      const Text(
                        'Retry the pending attempt before scanning another ID. Blocked conflicts remain saved for support; only unrelated captures may continue.',
                      ),
                    if (signedIn &&
                        root == StaffRoot.activity &&
                        _scanStoreReady &&
                        _scanRecords.isNotEmpty) ...[
                      const SizedBox(height: 16),
                      const Text(
                        'Recent scan attempts',
                        style: TextStyle(fontSize: 20),
                      ),
                      for (final record in _scanRecords)
                        _scanRecordCard(record),
                    ],
                    if (signedIn &&
                        root == StaffRoot.activity &&
                        _scanStoreReady &&
                        _scanRecords.isEmpty)
                      const Text('No recent scan attempts for this account.'),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
