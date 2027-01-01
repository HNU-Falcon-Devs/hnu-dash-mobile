import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';

import '../dash_theme.dart';
import '../head_management.dart';
import 'dash_components.dart';

const _uuid = Uuid();

Future<DateTime?> _pickManilaDateTime(
  BuildContext context,
  DateTime initialUtc,
) async {
  final initial = toManilaWallClock(initialUtc);
  final pickedDate = await showDatePicker(
    context: context,
    initialDate: DateTime(initial.year, initial.month, initial.day),
    firstDate: DateTime(2020),
    lastDate: DateTime(2100),
  );
  if (pickedDate == null || !context.mounted) return null;
  final pickedTime = await showTimePicker(
    context: context,
    initialTime: TimeOfDay(hour: initial.hour, minute: initial.minute),
  );
  if (pickedTime == null) return null;
  return manilaWallClockToUtc(
    DateTime(
      pickedDate.year,
      pickedDate.month,
      pickedDate.day,
      pickedTime.hour,
      pickedTime.minute,
    ),
  );
}

class _AudienceEditor extends StatelessWidget {
  const _AudienceEditor({
    required this.population,
    required this.regularEnabled,
    required this.regularPairs,
    required this.officerMode,
    required this.officerPairs,
    required this.enabled,
    required this.onRegularEnabledChanged,
    required this.onToggleRegularPair,
    required this.onOfficerModeChanged,
    required this.onToggleOfficerPair,
  });

  final List<OrgPopulationPair> population;
  final bool regularEnabled;
  final Set<OrgPopulationPair> regularPairs;
  final String officerMode; // 'disabled' | 'all_eligible' | 'selected'
  final Set<OrgPopulationPair> officerPairs;
  final bool enabled;
  final ValueChanged<bool> onRegularEnabledChanged;
  final ValueChanged<OrgPopulationPair> onToggleRegularPair;
  final ValueChanged<String> onOfficerModeChanged;
  final ValueChanged<OrgPopulationPair> onToggleOfficerPair;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Regular students', style: theme.textTheme.labelLarge),
        const SizedBox(height: DashSpace.xs),
        Wrap(
          spacing: DashSpace.sm,
          runSpacing: DashSpace.xs,
          children: [
            ChoiceChip(
              key: const Key('audience-regular-disabled'),
              label: const Text('None'),
              selected: !regularEnabled,
              onSelected: enabled
                  ? (_) => onRegularEnabledChanged(false)
                  : null,
            ),
            ChoiceChip(
              key: const Key('audience-regular-selected'),
              label: const Text('Selected groups'),
              selected: regularEnabled,
              onSelected: enabled ? (_) => onRegularEnabledChanged(true) : null,
            ),
          ],
        ),
        if (regularEnabled) ...[
          const SizedBox(height: DashSpace.xs),
          Wrap(
            spacing: DashSpace.xs + 2,
            runSpacing: DashSpace.xs,
            children: [
              for (final pair in population)
                FilterChip(
                  key: Key('audience-regular-pair-${pair.key}'),
                  label: Text(pair.label),
                  selected: regularPairs.contains(pair),
                  onSelected: enabled ? (_) => onToggleRegularPair(pair) : null,
                ),
            ],
          ),
        ],
        const SizedBox(height: DashSpace.md),
        Text('Student officers', style: theme.textTheme.labelLarge),
        const SizedBox(height: DashSpace.xs),
        Wrap(
          spacing: DashSpace.sm,
          runSpacing: DashSpace.xs,
          children: [
            ChoiceChip(
              key: const Key('audience-officer-disabled'),
              label: const Text('None'),
              selected: officerMode == 'disabled',
              onSelected: enabled
                  ? (_) => onOfficerModeChanged('disabled')
                  : null,
            ),
            ChoiceChip(
              key: const Key('audience-officer-all'),
              label: const Text('All eligible'),
              selected: officerMode == 'all_eligible',
              onSelected: enabled
                  ? (_) => onOfficerModeChanged('all_eligible')
                  : null,
            ),
            ChoiceChip(
              key: const Key('audience-officer-selected'),
              label: const Text('Selected groups'),
              selected: officerMode == 'selected',
              onSelected: enabled
                  ? (_) => onOfficerModeChanged('selected')
                  : null,
            ),
          ],
        ),
        if (officerMode == 'selected') ...[
          const SizedBox(height: DashSpace.xs),
          Wrap(
            spacing: DashSpace.xs + 2,
            runSpacing: DashSpace.xs,
            children: [
              for (final pair in population)
                FilterChip(
                  key: Key('audience-officer-pair-${pair.key}'),
                  label: Text(pair.label),
                  selected: officerPairs.contains(pair),
                  onSelected: enabled ? (_) => onToggleOfficerPair(pair) : null,
                ),
            ],
          ),
        ],
        if (population.isEmpty) ...[
          const SizedBox(height: DashSpace.xs),
          Text(
            'No academic population groups are configured for this '
            'organization yet. Ask a Platform Admin to set them on DASH Web.',
            style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
          ),
        ],
      ],
    );
  }
}

EventAudience? _buildValidatedAudience({
  required List<OrgPopulationPair> population,
  required bool regularEnabled,
  required Set<OrgPopulationPair> regularPairs,
  required String officerMode,
  required Set<OrgPopulationPair> officerPairs,
  required ValueChanged<String> onError,
}) {
  if (population.isEmpty) {
    onError(
      'Academic population is not configured for this organization. Ask a '
      'Platform Admin to configure it on DASH Web.',
    );
    return null;
  }
  final validSet = population.toSet();
  if (regularEnabled) {
    if (regularPairs.isEmpty) {
      onError('Select at least one regular student group or choose None.');
      return null;
    }
    if (!regularPairs.every(validSet.contains)) {
      onError(
        'Selected regular student groups must belong to this organization\'s '
        'population.',
      );
      return null;
    }
  }
  if (officerMode == 'selected') {
    if (officerPairs.isEmpty) {
      onError('Select at least one officer group or choose another option.');
      return null;
    }
    if (!officerPairs.every(validSet.contains)) {
      onError(
        'Selected officer groups must belong to this organization\'s '
        'population.',
      );
      return null;
    }
  }
  final regular = regularEnabled
      ? EventAudienceCategory.selected(regularPairs.toList())
      : const EventAudienceCategory.disabled();
  final officer = switch (officerMode) {
    'all_eligible' => const EventAudienceCategory.allEligible(),
    'selected' => EventAudienceCategory.selected(officerPairs.toList()),
    _ => const EventAudienceCategory.disabled(),
  };
  final audience = EventAudience(regular: regular, officer: officer);
  if (!audience.hasAnyCategory) {
    onError('Include regular students or student officers in the event.');
    return null;
  }
  return audience;
}

/// Modal bottom sheet allowing an organization Head to create an A2 draft event.
/// Retains a single UUIDv4 [requestId] across uncertain retries so duplicate
/// events are never created on reconnect.
class DashCreateEventSheet extends StatefulWidget {
  const DashCreateEventSheet({
    super.key,
    required this.organizationName,
    required this.population,
    required this.onCreate,
    this.initialRequestId,
    this.initialStartUtc,
    this.initialEndUtc,
  });

  final String organizationName;
  final List<OrgPopulationPair> population;
  final Future<({String eventId, bool replayed})> Function({
    required String requestId,
    required String title,
    required DateTime startsAt,
    required DateTime endsAt,
    required EventAudience audience,
  })
  onCreate;
  final String? initialRequestId;
  final DateTime? initialStartUtc;
  final DateTime? initialEndUtc;

  @override
  State<DashCreateEventSheet> createState() => _DashCreateEventSheetState();
}

class _DashCreateEventSheetState extends State<DashCreateEventSheet> {
  final _titleController = TextEditingController();
  late String _requestId;
  late DateTime _startsAt;
  late DateTime _endsAt;
  bool _regularEnabled = true;
  late Set<OrgPopulationPair> _regularPairs;
  String _officerMode = 'all_eligible';
  final Set<OrgPopulationPair> _officerPairs = {};
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _requestId = widget.initialRequestId ?? _uuid.v4();
    final nowUtc = DateTime.now().toUtc();
    _startsAt =
        widget.initialStartUtc ??
        DateTime.utc(nowUtc.year, nowUtc.month, nowUtc.day, nowUtc.hour + 1);
    _endsAt = widget.initialEndUtc ?? _startsAt.add(const Duration(hours: 2));
    _regularPairs = widget.population.toSet();
    if (widget.population.isEmpty) {
      _regularEnabled = false;
    }
  }

  @override
  void dispose() {
    _titleController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final title = _titleController.text.trim();
    if (title.length < 2 || title.length > 160) {
      setState(
        () => _error = 'Enter an event title between 2 and 160 characters.',
      );
      return;
    }
    if (!_startsAt.isBefore(_endsAt)) {
      setState(() => _error = 'End time must be after start time.');
      return;
    }
    String? audienceError;
    final audience = _buildValidatedAudience(
      population: widget.population,
      regularEnabled: _regularEnabled,
      regularPairs: _regularPairs,
      officerMode: _officerMode,
      officerPairs: _officerPairs,
      onError: (msg) => audienceError = msg,
    );
    if (audience == null) {
      setState(() => _error = audienceError);
      return;
    }

    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final result = await widget.onCreate(
        requestId: _requestId,
        title: title,
        startsAt: _startsAt,
        endsAt: _endsAt,
        audience: audience,
      );
      if (!mounted) return;
      Navigator.of(context).pop(result.eventId);
    } catch (error) {
      if (!mounted) return;
      // Keep _requestId unchanged so retrying after an uncertain response is idempotent.
      setState(() {
        _busy = false;
        _error = error is FormatException
            ? error.message
            : 'Could not create this draft event. Retry to reuse the same '
                  'request safely.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;

    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.88,
        minChildSize: 0.5,
        maxChildSize: 0.96,
        builder: (context, scrollController) => ListView(
          controller: scrollController,
          padding: const EdgeInsets.fromLTRB(
            DashSpace.lg,
            DashSpace.sm,
            DashSpace.lg,
            DashSpace.xxl,
          ),
          children: [
            Center(
              child: Container(
                width: 36,
                height: 4,
                margin: const EdgeInsets.only(bottom: DashSpace.md),
                decoration: BoxDecoration(
                  color: scheme.outlineVariant,
                  borderRadius: BorderRadius.circular(DashRadius.pill),
                ),
              ),
            ),
            Text('Create draft event', style: theme.textTheme.headlineSmall),
            const SizedBox(height: DashSpace.xs),
            Text(
              widget.organizationName,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: DashSpace.md),
            Text(
              'Organization academic population (read-only)',
              style: theme.textTheme.labelMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: DashSpace.xs),
            if (widget.population.isEmpty)
              const DashNotice(
                status: DashStatus.warning,
                icon: Icons.warning_amber_rounded,
                title: 'Population not configured',
                message:
                    'Ask a Platform Admin to configure this organization\'s '
                    'academic population on HNU DASH Web.',
              )
            else
              Wrap(
                spacing: DashSpace.xs + 2,
                runSpacing: DashSpace.xs,
                children: [
                  for (final pair in widget.population)
                    Chip(
                      key: Key('create-event-pop-${pair.key}'),
                      label: Text(pair.label),
                      visualDensity: VisualDensity.compact,
                    ),
                ],
              ),
            const SizedBox(height: DashSpace.lg),
            TextField(
              key: const Key('create-event-title-field'),
              controller: _titleController,
              enabled: !_busy,
              maxLength: 160,
              decoration: InputDecoration(
                labelText: 'Event title',
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(DashRadius.md),
                ),
              ),
              onChanged: (_) => setState(() => _error = null),
            ),
            const SizedBox(height: DashSpace.sm),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    key: const Key('create-event-start-button'),
                    onPressed: _busy
                        ? null
                        : () async {
                            final picked = await _pickManilaDateTime(
                              context,
                              _startsAt,
                            );
                            if (picked != null && mounted) {
                              setState(() {
                                _startsAt = picked;
                                if (!_startsAt.isBefore(_endsAt)) {
                                  _endsAt = _startsAt.add(
                                    const Duration(hours: 2),
                                  );
                                }
                                _error = null;
                              });
                            }
                          },
                    icon: const Icon(Icons.schedule_rounded, size: 16),
                    label: Text(
                      'Start\n${formatManilaDateTime(_startsAt)}',
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                ),
                const SizedBox(width: DashSpace.sm),
                Expanded(
                  child: OutlinedButton.icon(
                    key: const Key('create-event-end-button'),
                    onPressed: _busy
                        ? null
                        : () async {
                            final picked = await _pickManilaDateTime(
                              context,
                              _endsAt,
                            );
                            if (picked != null && mounted) {
                              setState(() {
                                _endsAt = picked;
                                _error = null;
                              });
                            }
                          },
                    icon: const Icon(Icons.schedule_outlined, size: 16),
                    label: Text(
                      'End\n${formatManilaDateTime(_endsAt)}',
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: DashSpace.lg),
            _AudienceEditor(
              population: widget.population,
              regularEnabled: _regularEnabled,
              regularPairs: _regularPairs,
              officerMode: _officerMode,
              officerPairs: _officerPairs,
              enabled: !_busy,
              onRegularEnabledChanged: (val) => setState(() {
                _regularEnabled = val;
                _error = null;
              }),
              onToggleRegularPair: (pair) => setState(() {
                if (!_regularPairs.add(pair)) _regularPairs.remove(pair);
                _error = null;
              }),
              onOfficerModeChanged: (mode) => setState(() {
                _officerMode = mode;
                _error = null;
              }),
              onToggleOfficerPair: (pair) => setState(() {
                if (!_officerPairs.add(pair)) _officerPairs.remove(pair);
                _error = null;
              }),
            ),
            if (_error != null) ...[
              const SizedBox(height: DashSpace.md),
              Semantics(
                liveRegion: true,
                child: DashNotice(
                  status: DashStatus.error,
                  icon: Icons.error_outline_rounded,
                  title: 'Check event details',
                  message: _error!,
                  messageKey: const Key('create-event-error'),
                ),
              ),
            ],
            const SizedBox(height: DashSpace.lg),
            FilledButton.icon(
              key: const Key('create-event-submit-button'),
              onPressed: _busy ? null : _submit,
              style: FilledButton.styleFrom(minimumSize: const Size(48, 52)),
              icon: _busy
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : const Icon(Icons.add_rounded, size: 20),
              label: Text(_busy ? 'Creating draft…' : 'Create draft event'),
            ),
          ],
        ),
      ),
    );
  }
}

/// Three-tab A2 Event Management Screen (`Overview`, `Checkpoints`, `Staff`)
/// for organization Heads.
class DashEventManagementScreen extends StatefulWidget {
  const DashEventManagementScreen({
    super.key,
    required this.eventId,
    required this.organizationId,
    required this.organizationName,
    required this.population,
    required this.loadEvent,
    required this.onUpdateDetails,
    required this.onSaveCheckpoint,
    required this.onDeleteCheckpoint,
    required this.onPreviewObligations,
    required this.onFreezeObligations,
    required this.onOpenEvent,
    required this.loadAssignments,
    required this.loadCandidates,
    required this.onAssignStaff,
    required this.onRevokeAssignment,
    this.staffNames = const {},
    this.loadStaffNames,
  });

  final String eventId;
  final String organizationId;
  final String organizationName;
  final List<OrgPopulationPair> population;
  final Map<String, String> staffNames;
  final Future<Map<String, String>> Function(Set<String> targetUserIds)?
  loadStaffNames;
  final Future<ManagedEventDetail> Function() loadEvent;
  final Future<void> Function({
    required String title,
    required DateTime startsAt,
    required DateTime endsAt,
    required EventAudience audience,
  })
  onUpdateDetails;
  final Future<ManagedCheckpoint> Function({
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
  })
  onSaveCheckpoint;
  final Future<void> Function(String checkpointId) onDeleteCheckpoint;
  final Future<ObligationPreview> Function() onPreviewObligations;
  final Future<({int rosterCount, DateTime frozenAt})> Function(
    String expectedToken,
  )
  onFreezeObligations;
  final Future<({String eventState, DateTime openedAt})> Function(
    bool acknowledgeNoPreparedStaff,
  )
  onOpenEvent;
  final Future<List<EventStaffAssignment>> Function() loadAssignments;
  final Future<List<EventStaffCandidate>> Function() loadCandidates;
  final Future<({String assignmentId})> Function(String staffUserId)
  onAssignStaff;
  final Future<void> Function(String assignmentId) onRevokeAssignment;

  @override
  State<DashEventManagementScreen> createState() =>
      _DashEventManagementScreenState();
}

class _DashEventManagementScreenState extends State<DashEventManagementScreen> {
  ManagedEventDetail? _detail;
  List<EventStaffAssignment> _assignments = const [];
  final Map<String, String> _staffNames = {};
  bool _loading = true;
  bool _actionBusy = false;
  String? _error;

  void _mergeStaffNames(Map<String, String> incoming) {
    incoming.forEach((userId, name) {
      final trimmed = name.trim();
      if (trimmed.isNotEmpty) _staffNames[userId] = trimmed;
    });
  }

  @override
  void initState() {
    super.initState();
    _mergeStaffNames(widget.staffNames);
    _reload();
  }

  Future<void> _reload() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final results = await Future.wait([
        widget.loadEvent(),
        widget.loadAssignments(),
      ]);
      final detail = results[0] as ManagedEventDetail;
      final assignments = results[1] as List<EventStaffAssignment>;
      final nameLoader = widget.loadStaffNames;
      final unresolvedIds = {
        for (final assignment in assignments)
          if (!_staffNames.containsKey(assignment.staffUserId))
            assignment.staffUserId,
      };
      var loadedNames = const <String, String>{};
      if (nameLoader != null && unresolvedIds.isNotEmpty) {
        try {
          loadedNames = await nameLoader(unresolvedIds);
        } catch (_) {
          // Keep existing labels and distinct fallbacks if name lookup fails.
          loadedNames = const <String, String>{};
        }
      }
      if (!mounted) return;
      setState(() {
        _detail = detail;
        _assignments = assignments;
        _mergeStaffNames(loadedNames);
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error =
            'Could not load event management details. Check your connection '
            'and try again.';
      });
    }
  }

  void _showSnack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _editDetails(ManagedEventDetail detail) async {
    final result =
        await showDialog<
          ({
            String title,
            DateTime startsAt,
            DateTime endsAt,
            EventAudience audience,
          })
        >(
          context: context,
          builder: (_) => _EditEventDetailsDialog(
            detail: detail,
            population: widget.population,
          ),
        );
    if (result == null || !mounted) return;
    setState(() => _actionBusy = true);
    try {
      await widget.onUpdateDetails(
        title: result.title,
        startsAt: result.startsAt,
        endsAt: result.endsAt,
        audience: result.audience,
      );
      _showSnack('Event details updated.');
      await _reload();
    } catch (_) {
      _showSnack('Could not update event details.');
    } finally {
      if (mounted) setState(() => _actionBusy = false);
    }
  }

  Future<void> _previewAndFreeze(ManagedEventDetail detail) async {
    setState(() => _actionBusy = true);
    ObligationPreview preview;
    try {
      preview = await widget.onPreviewObligations();
    } catch (_) {
      if (mounted) {
        setState(() => _actionBusy = false);
        _showSnack('Could not load roster preview. Try again.');
      }
      return;
    }
    if (!mounted) return;
    setState(() => _actionBusy = false);

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Preview & freeze roster'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            DashSummaryBox(
              children: [
                DashKeyValueRow(
                  label: 'Total participants',
                  value: '${preview.total}',
                  highlight: true,
                ),
                DashKeyValueRow(
                  label: 'Regular students',
                  value: '${preview.regularCount}',
                ),
                DashKeyValueRow(
                  label: 'Student officers',
                  value: '${preview.officerCount}',
                ),
                DashKeyValueRow(
                  label: 'Unresolved officers',
                  value: '${preview.unresolvedOfficerCount}',
                ),
              ],
            ),
            const SizedBox(height: DashSpace.md),
            if (!preview.canFreeze)
              const DashNotice(
                status: DashStatus.error,
                icon: Icons.block_rounded,
                title: 'Cannot freeze yet',
                message:
                    'Resolve any unverified officers and confirm valid '
                    'checkpoints and a non-empty roster before freezing.',
              )
            else
              const Text(
                'Freezing locks the eligible roster, event details, and '
                'checkpoint rules. This cannot be undone.',
              ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const Key('freeze-confirm-button'),
            onPressed: preview.canFreeze
                ? () => Navigator.pop(dialogContext, true)
                : null,
            child: const Text('Freeze roster'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _actionBusy = true);
    try {
      final result = await widget.onFreezeObligations(preview.previewToken);
      _showSnack('Roster frozen (${result.rosterCount} participants).');
      await _reload();
    } catch (_) {
      _showSnack('Roster could not be frozen. Preview again and retry.');
    } finally {
      if (mounted) setState(() => _actionBusy = false);
    }
  }

  Future<void> _openEvent(ManagedEventDetail detail) async {
    final needsAck = detail.preparedAssignmentCount == 0;
    var acknowledged = false;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('Open event for scanning?'),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              DashSummaryBox(
                children: [
                  DashKeyValueRow(
                    label: 'Active Staff',
                    value: '${detail.activeAssignmentCount}',
                  ),
                  DashKeyValueRow(
                    label: 'Prepared Staff',
                    value: '${detail.preparedAssignmentCount}',
                    highlight: needsAck,
                  ),
                ],
              ),
              if (needsAck) ...[
                const SizedBox(height: DashSpace.md),
                const DashNotice(
                  status: DashStatus.warning,
                  icon: Icons.warning_amber_rounded,
                  title: 'No Staff have prepared yet',
                  message:
                      'Confirm below to open this event even though no Staff '
                      'device has downloaded the offline preparation yet.',
                ),
                CheckboxListTile(
                  key: const Key('open-event-ack-checkbox'),
                  contentPadding: EdgeInsets.zero,
                  value: acknowledged,
                  onChanged: (v) =>
                      setDialogState(() => acknowledged = v == true),
                  title: const Text(
                    'I understand no Staff devices are prepared yet.',
                  ),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              key: const Key('open-event-confirm-button'),
              onPressed: (!needsAck || acknowledged)
                  ? () => Navigator.pop(dialogContext, true)
                  : null,
              child: const Text('Open event'),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _actionBusy = true);
    try {
      await widget.onOpenEvent(needsAck && acknowledged);
      _showSnack('Event is now OPEN for scanning.');
      await _reload();
    } catch (_) {
      _showSnack('Could not open event. Check event readiness and retry.');
    } finally {
      if (mounted) setState(() => _actionBusy = false);
    }
  }

  Future<void> _saveCheckpointDialog(
    ManagedEventDetail detail, {
    ManagedCheckpoint? existing,
  }) async {
    final result =
        await showDialog<
          ({
            String label,
            String direction,
            DateTime opensAt,
            DateTime closesAt,
            bool regularRequired,
            int regularRateCentavos,
            bool officerRequired,
            int officerRateCentavos,
          })
        >(
          context: context,
          builder: (_) => _CheckpointDialog(detail: detail, existing: existing),
        );
    if (result == null || !mounted) return;
    setState(() => _actionBusy = true);
    try {
      await widget.onSaveCheckpoint(
        checkpointId: existing?.checkpointId ?? _uuid.v4(),
        mode: existing == null ? 'create' : 'update',
        label: result.label,
        direction: result.direction,
        opensAt: result.opensAt,
        closesAt: result.closesAt,
        sortOrder: existing?.sortOrder ?? detail.checkpoints.length,
        regularRequired: result.regularRequired,
        regularRateCentavos: result.regularRateCentavos,
        officerRequired: result.officerRequired,
        officerRateCentavos: result.officerRateCentavos,
      );
      _showSnack(
        existing == null ? 'Checkpoint added.' : 'Checkpoint updated.',
      );
      await _reload();
    } catch (_) {
      _showSnack('Could not save checkpoint. Check window and rates.');
    } finally {
      if (mounted) setState(() => _actionBusy = false);
    }
  }

  Future<void> _deleteCheckpoint(ManagedCheckpoint checkpoint) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Delete checkpoint?'),
        content: Text(
          'Remove "${checkpoint.label}" (${checkpoint.direction}) from this '
          'draft event?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const Key('checkpoint-delete-confirm-button'),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _actionBusy = true);
    try {
      await widget.onDeleteCheckpoint(checkpoint.checkpointId);
      _showSnack('Checkpoint deleted.');
      await _reload();
    } catch (_) {
      _showSnack('Could not delete checkpoint.');
    } finally {
      if (mounted) setState(() => _actionBusy = false);
    }
  }

  Future<void> _openAssignStaffSheet() async {
    List<EventStaffCandidate> candidates;
    setState(() => _actionBusy = true);
    try {
      candidates = await widget.loadCandidates();
    } catch (_) {
      if (mounted) {
        setState(() => _actionBusy = false);
        _showSnack('Could not load eligible Staff candidates.');
      }
      return;
    }
    if (!mounted) return;
    _mergeStaffNames({
      for (final candidate in candidates)
        if (candidate.fullName != null) candidate.userId: candidate.fullName!,
    });
    final candidateLabels = resolveDistinctStaffLabels(
      candidates.map((c) => c.userId),
      _staffNames,
    );
    setState(() => _actionBusy = false);

    final selected = await showModalBottomSheet<EventStaffCandidate>(
      context: context,
      useSafeArea: true,
      builder: (sheetContext) => Padding(
        padding: const EdgeInsets.fromLTRB(
          DashSpace.lg,
          DashSpace.md,
          DashSpace.lg,
          DashSpace.xxl,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Assign Staff to event',
              style: Theme.of(sheetContext).textTheme.titleLarge,
            ),
            const SizedBox(height: DashSpace.sm),
            if (candidates.isEmpty)
              const DashNotice(
                status: DashStatus.info,
                icon: Icons.info_outline_rounded,
                title: 'No unassigned eligible Staff',
                message:
                    'All eligible organization Staff are already assigned to '
                    'this event.',
              )
            else
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: candidates.length,
                  itemBuilder: (_, index) {
                    final candidate = candidates[index];
                    final label =
                        candidateLabels[candidate.userId] ??
                        candidate.displayName;
                    return ListTile(
                      key: Key('assign-candidate-${candidate.userId}'),
                      leading: const Icon(Icons.person_outline_rounded),
                      title: Text(label),
                      trailing: FilledButton.tonal(
                        style: dashTonalButtonStyle(
                          Theme.of(sheetContext).colorScheme,
                        ),
                        onPressed: () => Navigator.pop(sheetContext, candidate),
                        child: const Text('Assign'),
                      ),
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
    if (selected == null || !mounted) return;
    final selectedLabel =
        candidateLabels[selected.userId] ?? selected.displayName;
    setState(() => _actionBusy = true);
    try {
      await widget.onAssignStaff(selected.userId);
      _showSnack('Assigned $selectedLabel to this event.');
      await _reload();
    } catch (_) {
      _showSnack('Could not assign Staff member. Refresh and try again.');
    } finally {
      if (mounted) setState(() => _actionBusy = false);
    }
  }

  Future<void> _revokeAssignment(
    EventStaffAssignment assignment,
    String staffLabel,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Revoke event scanning access?'),
        content: Text(
          'Revoking $staffLabel removes their active scanning assignment for '
          'this event. Any already submitted or pending offline evidence stays '
          'preserved.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const Key('revoke-event-staff-confirm-button'),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Revoke'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _actionBusy = true);
    try {
      await widget.onRevokeAssignment(assignment.assignmentId);
      _showSnack('Revoked $staffLabel from this event.');
      await _reload();
    } catch (_) {
      _showSnack('Could not revoke assignment. Refresh and try again.');
    } finally {
      if (mounted) setState(() => _actionBusy = false);
    }
  }

  Widget _buildOverviewTab(ManagedEventDetail detail) {
    final caps = detail.capabilities;
    return ListView(
      padding: const EdgeInsets.all(DashSpace.lg),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(DashSpace.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                dashEventStatePill(detail.state),
                const SizedBox(height: DashSpace.md),
                Text(
                  detail.title,
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const SizedBox(height: DashSpace.xs),
                Text(
                  manilaWindow(detail.startsAt, detail.endsAt),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                const SizedBox(height: DashSpace.md),
                DashSummaryBox(
                  children: [
                    DashKeyValueRow(
                      label: 'Audience',
                      value: detail.audience.describe(),
                    ),
                    DashKeyValueRow(
                      label: 'Roster',
                      value: detail.rosterCount == null
                          ? 'Not frozen'
                          : '${detail.rosterCount} participants',
                    ),
                    DashKeyValueRow(
                      label: 'Active Staff',
                      value: '${detail.activeAssignmentCount}',
                    ),
                    DashKeyValueRow(
                      label: 'Prepared Staff',
                      value: '${detail.preparedAssignmentCount}',
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: DashSpace.md),
        if (caps.canEdit) ...[
          OutlinedButton.icon(
            key: const Key('manage-edit-details-button'),
            onPressed: _actionBusy ? null : () => _editDetails(detail),
            icon: const Icon(Icons.edit_outlined, size: 18),
            label: const Text('Edit details'),
          ),
          const SizedBox(height: DashSpace.sm),
        ],
        if (caps.canFreeze && detail.checkpoints.isNotEmpty) ...[
          FilledButton.tonalIcon(
            key: const Key('manage-preview-freeze-button'),
            style: dashTonalButtonStyle(Theme.of(context).colorScheme),
            onPressed: _actionBusy ? null : () => _previewAndFreeze(detail),
            icon: const Icon(Icons.fact_check_outlined, size: 18),
            label: const Text('Preview & freeze roster'),
          ),
          const SizedBox(height: DashSpace.sm),
        ],
        if (caps.canOpen)
          FilledButton.icon(
            key: const Key('manage-open-event-button'),
            onPressed: _actionBusy ? null : () => _openEvent(detail),
            icon: const Icon(Icons.play_arrow_rounded, size: 20),
            label: const Text('Open event'),
          ),
      ],
    );
  }

  Widget _buildCheckpointsTab(ManagedEventDetail detail) {
    final canEdit = detail.capabilities.canEdit;
    return ListView(
      padding: const EdgeInsets.all(DashSpace.lg),
      children: [
        if (canEdit) ...[
          Align(
            alignment: Alignment.centerLeft,
            child: FilledButton.tonalIcon(
              key: const Key('manage-add-checkpoint-button'),
              style: dashTonalButtonStyle(Theme.of(context).colorScheme),
              onPressed: _actionBusy
                  ? null
                  : () => _saveCheckpointDialog(detail),
              icon: const Icon(Icons.add_rounded, size: 18),
              label: const Text('Add checkpoint'),
            ),
          ),
          const SizedBox(height: DashSpace.md),
        ],
        if (detail.checkpoints.isEmpty)
          const DashStateCard(
            icon: Icons.pin_drop_outlined,
            title: 'No checkpoints yet',
            message:
                'Add at least one IN or OUT checkpoint before freezing the '
                'roster.',
          )
        else
          for (final cp in detail.checkpoints)
            Padding(
              padding: const EdgeInsets.only(bottom: DashSpace.sm),
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(DashSpace.md),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          DashStatusPill(
                            status: cp.direction == 'IN'
                                ? DashStatus.success
                                : DashStatus.info,
                            icon: cp.direction == 'IN'
                                ? Icons.login_rounded
                                : Icons.logout_rounded,
                            label: cp.direction,
                          ),
                          const SizedBox(width: DashSpace.sm),
                          Expanded(
                            child: Text(
                              cp.label,
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: DashSpace.xs),
                      Text(
                        manilaWindow(cp.opensAt, cp.closesAt),
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                      const SizedBox(height: DashSpace.xs),
                      Text(
                        'Regular: ${cp.regularRequired ? formatCentavos(cp.regularRateCentavos) : 'Not required'} · '
                        'Officers: ${cp.officerRequired ? formatCentavos(cp.officerRateCentavos) : 'Not required'}',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                      if (canEdit) ...[
                        const SizedBox(height: DashSpace.sm),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            TextButton.icon(
                              key: Key('checkpoint-edit-${cp.checkpointId}'),
                              onPressed: _actionBusy
                                  ? null
                                  : () => _saveCheckpointDialog(
                                      detail,
                                      existing: cp,
                                    ),
                              icon: const Icon(Icons.edit_outlined, size: 16),
                              label: const Text('Edit'),
                            ),
                            TextButton.icon(
                              key: Key('checkpoint-delete-${cp.checkpointId}'),
                              onPressed: _actionBusy
                                  ? null
                                  : () => _deleteCheckpoint(cp),
                              icon: const Icon(Icons.delete_outline, size: 16),
                              label: const Text('Delete'),
                            ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
      ],
    );
  }

  Widget _buildStaffTab(ManagedEventDetail detail) {
    final canAssign = detail.capabilities.canAssign;
    final active = _assignments.where((a) => a.isActive).toList();
    final revoked = _assignments.where((a) => !a.isActive).toList();
    final staffLabels = resolveDistinctStaffLabels(
      _assignments.map((a) => a.staffUserId),
      _staffNames,
    );
    return ListView(
      padding: const EdgeInsets.all(DashSpace.lg),
      children: [
        if (canAssign) ...[
          Align(
            alignment: Alignment.centerLeft,
            child: FilledButton.tonalIcon(
              key: const Key('manage-assign-staff-button'),
              style: dashTonalButtonStyle(Theme.of(context).colorScheme),
              onPressed: _actionBusy ? null : _openAssignStaffSheet,
              icon: const Icon(Icons.person_add_alt_1_rounded, size: 18),
              label: const Text('Assign Staff'),
            ),
          ),
          const SizedBox(height: DashSpace.md),
        ],
        DashSectionHeader(
          title: 'Active assignments',
          trailing: '${active.length}',
        ),
        const SizedBox(height: DashSpace.xs),
        if (active.isEmpty)
          const DashStateCard(
            icon: Icons.badge_outlined,
            title: 'No active Staff assigned',
            message: 'Assign eligible organization Staff to scan this event.',
          )
        else
          for (final a in active)
            Builder(
              builder: (context) {
                final staffLabel =
                    staffLabels[a.staffUserId] ??
                    formatStaffDisplayName(a.staffUserId);
                return Card(
                  margin: const EdgeInsets.only(bottom: DashSpace.sm),
                  child: ListTile(
                    leading: Icon(
                      a.isPrepared
                          ? Icons.offline_pin_rounded
                          : Icons.person_outline_rounded,
                    ),
                    title: Text(
                      staffLabel,
                      style: Theme.of(context).textTheme.bodyLarge,
                    ),
                    subtitle: Text(
                      a.isPrepared
                          ? 'Prepared · ${a.uploadedCount ?? 0} uploaded'
                          : 'Not prepared yet',
                    ),
                    trailing: TextButton(
                      key: Key('revoke-assignment-${a.assignmentId}'),
                      onPressed: _actionBusy
                          ? null
                          : () => _revokeAssignment(a, staffLabel),
                      child: const Text('Revoke'),
                    ),
                  ),
                );
              },
            ),
        if (revoked.isNotEmpty) ...[
          const SizedBox(height: DashSpace.md),
          DashSectionHeader(
            title: 'Revoked assignments',
            trailing: '${revoked.length}',
          ),
          const SizedBox(height: DashSpace.xs),
          for (final a in revoked)
            Card(
              margin: const EdgeInsets.only(bottom: DashSpace.sm),
              child: ListTile(
                leading: const Icon(Icons.person_off_outlined),
                title: Text(
                  staffLabels[a.staffUserId] ??
                      formatStaffDisplayName(a.staffUserId),
                ),
                subtitle: Text('Revoked · ${a.uploadedCount ?? 0} uploaded'),
              ),
            ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final detail = _detail;
    return DefaultTabController(
      length: 3,
      child: Scaffold(
        appBar: AppBar(
          title: Text(detail?.title ?? 'Manage event'),
          actions: [
            IconButton(
              tooltip: 'Refresh event',
              onPressed: _loading || _actionBusy ? null : _reload,
              icon: const Icon(Icons.refresh_rounded),
            ),
          ],
          bottom: const TabBar(
            tabs: [
              Tab(key: Key('manage-tab-overview'), text: 'Overview'),
              Tab(key: Key('manage-tab-checkpoints'), text: 'Checkpoints'),
              Tab(key: Key('manage-tab-staff'), text: 'Staff'),
            ],
          ),
        ),
        body: Column(
          children: [
            if (_actionBusy) const LinearProgressIndicator(),
            Expanded(
              child: _loading && detail == null
                  ? const Padding(
                      padding: EdgeInsets.all(DashSpace.lg),
                      child: DashSkeletonCard(),
                    )
                  : _error != null && detail == null
                  ? Padding(
                      padding: const EdgeInsets.all(DashSpace.lg),
                      child: DashNotice(
                        status: DashStatus.warning,
                        icon: Icons.cloud_off_rounded,
                        title: 'Event unavailable',
                        message: _error!,
                        action: OutlinedButton.icon(
                          onPressed: _reload,
                          icon: const Icon(Icons.refresh_rounded, size: 18),
                          label: const Text('Try again'),
                        ),
                      ),
                    )
                  : detail == null
                  ? const SizedBox.shrink()
                  : TabBarView(
                      children: [
                        _buildOverviewTab(detail),
                        _buildCheckpointsTab(detail),
                        _buildStaffTab(detail),
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class _EditEventDetailsDialog extends StatefulWidget {
  const _EditEventDetailsDialog({
    required this.detail,
    required this.population,
  });

  final ManagedEventDetail detail;
  final List<OrgPopulationPair> population;

  @override
  State<_EditEventDetailsDialog> createState() =>
      _EditEventDetailsDialogState();
}

class _EditEventDetailsDialogState extends State<_EditEventDetailsDialog> {
  late final TextEditingController _titleController;
  late DateTime _startsAt;
  late DateTime _endsAt;
  late bool _regularEnabled;
  late final Set<OrgPopulationPair> _regularPairs;
  late String _officerMode;
  late final Set<OrgPopulationPair> _officerPairs;
  String? _dialogError;

  @override
  void initState() {
    super.initState();
    _titleController = TextEditingController(text: widget.detail.title);
    _startsAt = widget.detail.startsAt;
    _endsAt = widget.detail.endsAt;
    _regularEnabled = widget.detail.audience.regular.mode == 'selected';
    _regularPairs = widget.detail.audience.regular.pairs.toSet();
    _officerMode = widget.detail.audience.officer.mode;
    _officerPairs = widget.detail.audience.officer.pairs.toSet();
  }

  @override
  void dispose() {
    _titleController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Edit event details'),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            key: const Key('edit-event-title-field'),
            controller: _titleController,
            maxLength: 160,
            decoration: const InputDecoration(labelText: 'Event title'),
          ),
          const SizedBox(height: DashSpace.sm),
          OutlinedButton.icon(
            onPressed: () async {
              final picked = await _pickManilaDateTime(context, _startsAt);
              if (picked != null && mounted) {
                setState(() => _startsAt = picked);
              }
            },
            icon: const Icon(Icons.schedule_rounded, size: 16),
            label: Text('Start: ${formatManilaDateTime(_startsAt)}'),
          ),
          const SizedBox(height: DashSpace.xs),
          OutlinedButton.icon(
            onPressed: () async {
              final picked = await _pickManilaDateTime(context, _endsAt);
              if (picked != null && mounted) {
                setState(() => _endsAt = picked);
              }
            },
            icon: const Icon(Icons.schedule_outlined, size: 16),
            label: Text('End: ${formatManilaDateTime(_endsAt)}'),
          ),
          const SizedBox(height: DashSpace.md),
          _AudienceEditor(
            population: widget.population,
            regularEnabled: _regularEnabled,
            regularPairs: _regularPairs,
            officerMode: _officerMode,
            officerPairs: _officerPairs,
            enabled: true,
            onRegularEnabledChanged: (val) =>
                setState(() => _regularEnabled = val),
            onToggleRegularPair: (pair) => setState(() {
              if (!_regularPairs.add(pair)) _regularPairs.remove(pair);
            }),
            onOfficerModeChanged: (mode) => setState(() => _officerMode = mode),
            onToggleOfficerPair: (pair) => setState(() {
              if (!_officerPairs.add(pair)) _officerPairs.remove(pair);
            }),
          ),
          if (_dialogError != null) ...[
            const SizedBox(height: DashSpace.sm),
            Text(
              _dialogError!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const Key('edit-event-save-button'),
          onPressed: () {
            final title = _titleController.text.trim();
            if (title.length < 2 || title.length > 160) {
              setState(() => _dialogError = 'Title must be 2–160 characters.');
              return;
            }
            if (!_startsAt.isBefore(_endsAt)) {
              setState(
                () => _dialogError = 'End time must be after start time.',
              );
              return;
            }
            String? err;
            final audience = _buildValidatedAudience(
              population: widget.population,
              regularEnabled: _regularEnabled,
              regularPairs: _regularPairs,
              officerMode: _officerMode,
              officerPairs: _officerPairs,
              onError: (m) => err = m,
            );
            if (audience == null) {
              setState(() => _dialogError = err);
              return;
            }
            Navigator.pop(context, (
              title: title,
              startsAt: _startsAt,
              endsAt: _endsAt,
              audience: audience,
            ));
          },
          child: const Text('Save'),
        ),
      ],
    );
  }
}

class _CheckpointDialog extends StatefulWidget {
  const _CheckpointDialog({required this.detail, this.existing});

  final ManagedEventDetail detail;
  final ManagedCheckpoint? existing;

  @override
  State<_CheckpointDialog> createState() => _CheckpointDialogState();
}

class _CheckpointDialogState extends State<_CheckpointDialog> {
  late final TextEditingController _labelController;
  late final TextEditingController _regularRateController;
  late final TextEditingController _officerRateController;
  late String _direction;
  late DateTime _opensAt;
  late DateTime _closesAt;
  late bool _regularRequired;
  late bool _officerRequired;
  String? _dialogError;

  @override
  void initState() {
    super.initState();
    final existing = widget.existing;
    _labelController = TextEditingController(text: existing?.label ?? '');
    _regularRateController = TextEditingController(
      text: ((existing?.regularRateCentavos ?? 0) / 100).toStringAsFixed(2),
    );
    _officerRateController = TextEditingController(
      text: ((existing?.officerRateCentavos ?? 0) / 100).toStringAsFixed(2),
    );
    _direction = existing?.direction ?? 'IN';
    _opensAt = existing?.opensAt ?? widget.detail.startsAt;
    _closesAt = existing?.closesAt ?? widget.detail.endsAt;
    _regularRequired = existing?.regularRequired ?? true;
    _officerRequired = existing?.officerRequired ?? true;
  }

  @override
  void dispose() {
    _labelController.dispose();
    _regularRateController.dispose();
    _officerRateController.dispose();
    super.dispose();
  }

  int? _parsePesosToCentavos(String text) {
    final parsed = double.tryParse(text.trim());
    if (parsed == null || parsed < 0 || parsed > 10000) return null;
    return (parsed * 100).round();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(
        widget.existing == null ? 'Add checkpoint' : 'Edit checkpoint',
      ),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            key: const Key('checkpoint-label-field'),
            controller: _labelController,
            maxLength: 80,
            decoration: const InputDecoration(labelText: 'Checkpoint label'),
          ),
          const SizedBox(height: DashSpace.sm),
          SegmentedButton<String>(
            segments: const [
              ButtonSegment(value: 'IN', label: Text('IN')),
              ButtonSegment(value: 'OUT', label: Text('OUT')),
            ],
            selected: {_direction},
            onSelectionChanged: (s) => setState(() => _direction = s.first),
          ),
          const SizedBox(height: DashSpace.sm),
          OutlinedButton.icon(
            onPressed: () async {
              final picked = await _pickManilaDateTime(context, _opensAt);
              if (picked != null && mounted) {
                setState(() => _opensAt = picked);
              }
            },
            icon: const Icon(Icons.schedule_rounded, size: 16),
            label: Text('Opens: ${formatManilaDateTime(_opensAt)}'),
          ),
          const SizedBox(height: DashSpace.xs),
          OutlinedButton.icon(
            onPressed: () async {
              final picked = await _pickManilaDateTime(context, _closesAt);
              if (picked != null && mounted) {
                setState(() => _closesAt = picked);
              }
            },
            icon: const Icon(Icons.schedule_outlined, size: 16),
            label: Text('Closes: ${formatManilaDateTime(_closesAt)}'),
          ),
          const SizedBox(height: DashSpace.sm),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Required for regular students'),
            value: _regularRequired,
            onChanged: (v) => setState(() => _regularRequired = v),
          ),
          if (_regularRequired)
            TextField(
              key: const Key('checkpoint-regular-rate-field'),
              controller: _regularRateController,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: const InputDecoration(
                labelText: 'Regular rate (PHP)',
              ),
            ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Required for student officers'),
            value: _officerRequired,
            onChanged: (v) => setState(() => _officerRequired = v),
          ),
          if (_officerRequired)
            TextField(
              key: const Key('checkpoint-officer-rate-field'),
              controller: _officerRateController,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: const InputDecoration(
                labelText: 'Officer rate (PHP)',
              ),
            ),
          if (_dialogError != null) ...[
            const SizedBox(height: DashSpace.sm),
            Text(
              _dialogError!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const Key('checkpoint-save-button'),
          onPressed: () {
            final label = _labelController.text.trim();
            if (label.length < 2 || label.length > 80) {
              setState(() => _dialogError = 'Label must be 2–80 characters.');
              return;
            }
            if (!_opensAt.isBefore(_closesAt) ||
                _opensAt.isBefore(widget.detail.startsAt) ||
                _closesAt.isAfter(widget.detail.endsAt)) {
              setState(
                () => _dialogError =
                    'Window must be valid and inside the event schedule.',
              );
              return;
            }
            final regRate = _regularRequired
                ? _parsePesosToCentavos(_regularRateController.text)
                : 0;
            if (regRate == null) {
              setState(
                () => _dialogError = 'Enter a valid regular rate (0–10000).',
              );
              return;
            }
            final offRate = _officerRequired
                ? _parsePesosToCentavos(_officerRateController.text)
                : 0;
            if (offRate == null) {
              setState(
                () => _dialogError = 'Enter a valid officer rate (0–10000).',
              );
              return;
            }
            Navigator.pop(context, (
              label: label,
              direction: _direction,
              opensAt: _opensAt,
              closesAt: _closesAt,
              regularRequired: _regularRequired,
              regularRateCentavos: regRate,
              officerRequired: _officerRequired,
              officerRateCentavos: offRate,
            ));
          },
          child: const Text('Save'),
        ),
      ],
    );
  }
}
