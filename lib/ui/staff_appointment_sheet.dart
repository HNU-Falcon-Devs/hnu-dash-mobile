import 'dart:async';

import 'package:flutter/material.dart';

import '../account_identity.dart';
import '../dash_theme.dart';
import 'dash_components.dart';

typedef StaffCandidatesLoader = Future<StaffAppointmentCandidatePage> Function(
  String search,
);
typedef StaffCandidateAction =
    Future<({String status, bool replayed})> Function(
      StaffAppointmentCandidate candidate,
    );

/// Bottom sheet allowing active Organization Heads to search verified active
/// students in their organization's configured population and appoint or
/// reactivate them as Staff (`list_staff_appointment_candidates_v1`).
class DashStaffAppointmentSheet extends StatefulWidget {
  const DashStaffAppointmentSheet({
    super.key,
    required this.organizationName,
    required this.loadCandidates,
    required this.onAppointCandidate,
    required this.onReactivateCandidate,
  });

  final String organizationName;
  final StaffCandidatesLoader loadCandidates;
  final StaffCandidateAction onAppointCandidate;
  final StaffCandidateAction onReactivateCandidate;

  @override
  State<DashStaffAppointmentSheet> createState() =>
      _DashStaffAppointmentSheetState();
}

class _DashStaffAppointmentSheetState extends State<DashStaffAppointmentSheet> {
  final _searchController = TextEditingController();
  Timer? _debounce;
  int _loadEpoch = 0;

  StaffAppointmentCandidatePage? _page;
  bool _loading = true;
  bool _submitting = false;
  String? _error;
  String? _feedback;
  DashStatus _feedbackStatus = DashStatus.success;

  @override
  void initState() {
    super.initState();
    unawaited(_fetch(''));
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  void _onSearchChanged(String value) {
    _debounce?.cancel();
    setState(() {});
    _debounce = Timer(const Duration(milliseconds: 280), () {
      if (mounted) unawaited(_fetch(value.trim()));
    });
  }

  Future<void> _fetch(String query) async {
    final epoch = ++_loadEpoch;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final page = await widget.loadCandidates(query);
      if (!mounted || epoch != _loadEpoch) return;
      setState(() {
        _page = page;
        _loading = false;
      });
    } catch (_) {
      if (!mounted || epoch != _loadEpoch) return;
      setState(() {
        _loading = false;
        _error = 'Could not load eligible students. Check your connection and try again.';
      });
    }
  }

  Future<void> _confirmAndApply(StaffAppointmentCandidate candidate) async {
    if (_submitting) return;
    final isReactivate = candidate.isReactivation;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(isReactivate ? 'Reactivate Staff?' : 'Appoint as Staff?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            DashSummaryBox(
              children: [
                DashKeyValueRow(
                  label: 'Student',
                  value: candidate.fullName,
                  highlight: true,
                ),
                DashKeyValueRow(
                  label: 'Student ID',
                  value: candidate.studentId,
                ),
                DashKeyValueRow(
                  label: 'Program',
                  value:
                      '${candidate.programCode} · Year ${candidate.yearLevel}',
                ),
                DashKeyValueRow(
                  label: 'Organization',
                  value: widget.organizationName,
                ),
              ],
            ),
            const SizedBox(height: DashSpace.md),
            Text(
              isReactivate
                  ? 'This restores Staff status for this student. Event scanning '
                        'access is still assigned separately per event.'
                  : 'This grants Staff membership in ${widget.organizationName}. '
                        'Event scanning access is assigned separately per event.',
              style: Theme.of(dialogContext).textTheme.bodySmall,
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const Key('confirm-appoint-staff-button'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(isReactivate ? 'Reactivate' : 'Appoint Staff'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() {
      _submitting = true;
      _feedback = null;
    });
    try {
      final result = isReactivate
          ? await widget.onReactivateCandidate(candidate)
          : await widget.onAppointCandidate(candidate);
      if (!mounted) return;
      final (status, message) = _describeResult(
        candidate.fullName,
        result.status,
        isReactivate: isReactivate,
      );
      setState(() {
        _submitting = false;
        _feedbackStatus = status;
        _feedback = message;
      });
      await _fetch(_searchController.text.trim());
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _feedbackStatus = DashStatus.error;
        _feedback =
            'Staff update could not be completed. Refresh and try again.';
      });
    }
  }

  (DashStatus, String) _describeResult(
    String name,
    String code, {
    required bool isReactivate,
  }) {
    return switch (code) {
      'assigned' => (DashStatus.success, '$name has been appointed as Staff.'),
      'updated' => (
        DashStatus.success,
        '$name has been ${isReactivate ? 'reactivated' : 'updated'} as Staff.',
      ),
      'already_member' || 'unchanged' => (
        DashStatus.info,
        '$name is already an active Staff member.',
      ),
      'rate_limited' => (
        DashStatus.warning,
        'Too many changes right now. Wait a moment and try again.',
      ),
      'account_unavailable' => (
        DashStatus.error,
        '$name is no longer eligible in this organization population.',
      ),
      'state_conflict' => (
        DashStatus.warning,
        'Membership changed recently. Refreshed the list — please try again.',
      ),
      _ => (
        DashStatus.warning,
        'Could not finish updating $name. Refresh and try again.',
      ),
    };
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    final page = _page;
    final items = page?.items ?? const <StaffAppointmentCandidate>[];

    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.78,
        minChildSize: 0.5,
        maxChildSize: 0.94,
        builder: (context, scrollController) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  DashSpace.lg,
                  DashSpace.sm,
                  DashSpace.sm,
                  DashSpace.sm,
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Appoint Staff',
                            style: theme.textTheme.titleLarge,
                          ),
                          Text(
                            widget.organizationName,
                            style: theme.textTheme.bodySmall,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: 'Close',
                      onPressed: _submitting
                          ? null
                          : () => Navigator.of(context).pop(),
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: DashSpace.lg),
                child: TextField(
                  key: const Key('staff-candidate-search-field'),
                  controller: _searchController,
                  enabled: !_submitting,
                  textInputAction: TextInputAction.search,
                  onChanged: _onSearchChanged,
                  onSubmitted: (value) => _fetch(value.trim()),
                  decoration: InputDecoration(
                    hintText: 'Search by Student ID or name',
                    prefixIcon: const Icon(Icons.search_rounded),
                    suffixIcon: _searchController.text.isEmpty
                        ? null
                        : IconButton(
                            tooltip: 'Clear search',
                            onPressed: () {
                              _searchController.clear();
                              _onSearchChanged('');
                            },
                            icon: const Icon(Icons.close_rounded, size: 18),
                          ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(DashRadius.md),
                    ),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: DashSpace.md,
                      vertical: DashSpace.md,
                    ),
                  ),
                ),
              ),
              if (_feedback != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    DashSpace.lg,
                    DashSpace.md,
                    DashSpace.lg,
                    0,
                  ),
                  child: Semantics(
                    liveRegion: true,
                    child: DashNotice(
                      status: _feedbackStatus,
                      icon: _feedbackStatus == DashStatus.success
                          ? Icons.check_circle_outline_rounded
                          : _feedbackStatus == DashStatus.error
                          ? Icons.error_outline_rounded
                          : Icons.info_outline_rounded,
                      title: _feedbackStatus == DashStatus.success
                          ? 'Staff updated'
                          : 'Update notice',
                      message: _feedback!,
                    ),
                  ),
                ),
              const SizedBox(height: DashSpace.sm),
              if (!_loading && page != null)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: DashSpace.lg,
                    vertical: DashSpace.xs,
                  ),
                  child: DashSectionHeader(
                    title: 'Eligible students',
                    trailing: '${page.total} available',
                  ),
                ),
              Expanded(
                child: _loading
                    ? ListView(
                        controller: scrollController,
                        padding: const EdgeInsets.all(DashSpace.lg),
                        children: const [DashSkeletonCard()],
                      )
                    : _error != null
                    ? ListView(
                        controller: scrollController,
                        padding: const EdgeInsets.all(DashSpace.lg),
                        children: [
                          DashStateCard(
                            icon: Icons.cloud_off_rounded,
                            status: DashStatus.warning,
                            title: 'Candidates unavailable',
                            message: _error!,
                            action: OutlinedButton.icon(
                              onPressed: () =>
                                  _fetch(_searchController.text.trim()),
                              icon: const Icon(Icons.refresh_rounded, size: 18),
                              label: const Text('Try again'),
                            ),
                          ),
                        ],
                      )
                    : items.isEmpty
                    ? ListView(
                        controller: scrollController,
                        padding: const EdgeInsets.all(DashSpace.lg),
                        children: [
                          DashStateCard(
                            icon: Icons.person_search_outlined,
                            title: _searchController.text.trim().isEmpty
                                ? 'No eligible students found'
                                : 'No matching students',
                            message: _searchController.text.trim().isEmpty
                                ? 'Verified active students in this '
                                      'organization population who are not '
                                      'already officers will appear here.'
                                : 'Try searching with a different Student ID '
                                      'or name.',
                          ),
                        ],
                      )
                    : ListView.separated(
                        controller: scrollController,
                        padding: EdgeInsets.fromLTRB(
                          DashSpace.lg,
                          DashSpace.sm,
                          DashSpace.lg,
                          DashSpace.xxl + MediaQuery.paddingOf(context).bottom,
                        ),
                        itemCount: items.length,
                        separatorBuilder: (_, _) =>
                            const SizedBox(height: DashSpace.sm),
                        itemBuilder: (context, index) {
                          final candidate = items[index];
                          final initials = dashInitials(
                            candidate.fullName,
                            fallback: 'S',
                          );
                          return Card(
                            key: Key('staff-candidate-${candidate.studentId}'),
                            child: Padding(
                              padding: const EdgeInsets.all(DashSpace.md + 2),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.center,
                                children: [
                                  Container(
                                    width: 40,
                                    height: 40,
                                    decoration: BoxDecoration(
                                      color: scheme.surfaceContainer,
                                      shape: BoxShape.circle,
                                      border: Border.all(
                                        color: scheme.outlineVariant,
                                      ),
                                    ),
                                    alignment: Alignment.center,
                                    child: Text(
                                      initials,
                                      style: theme.textTheme.labelMedium
                                          ?.copyWith(
                                            fontWeight: FontWeight.w700,
                                            color: scheme.onSurfaceVariant,
                                          ),
                                    ),
                                  ),
                                  const SizedBox(width: DashSpace.md),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          candidate.fullName,
                                          style: theme.textTheme.titleSmall
                                              ?.copyWith(
                                                fontWeight: FontWeight.w700,
                                              ),
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          candidate.studentId,
                                          style: theme.textTheme.bodySmall
                                              ?.copyWith(
                                                fontFeatures: const [
                                                  FontFeature.tabularFigures(),
                                                ],
                                              ),
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          '${candidate.programCode} · Year ${candidate.yearLevel}',
                                          style: theme.textTheme.bodySmall,
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: DashSpace.sm),
                                  candidate.isReactivation
                                      ? OutlinedButton(
                                          onPressed: _submitting
                                              ? null
                                              : () =>
                                                    _confirmAndApply(candidate),
                                          child: const Text('Reactivate'),
                                        )
                                      : FilledButton.tonal(
                                          style: dashTonalButtonStyle(scheme),
                                          onPressed: _submitting
                                              ? null
                                              : () =>
                                                    _confirmAndApply(candidate),
                                          child: const Text('Appoint'),
                                        ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
              ),
            ],
          );
        },
      ),
    );
  }
}
