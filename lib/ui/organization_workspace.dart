import 'package:flutter/material.dart';

import '../dash_theme.dart';
import '../entry_v2.dart';
import '../head_management.dart';
import '../organization_reads.dart';
import '../scan_ingestion.dart';
import '../staff_workspace.dart';
import 'dash_components.dart';
import 'dash_drawer.dart';

enum _OrgEventFilter { all, assigned, orgWide }

/// Organization workspace with neutral generated banner and two-tab bottom
/// navigation: Events (assigned operational cards clearly separated from
/// D01 read-only organization summaries) and People (D02/D03 read-only
/// Head/Staff directory).
class DashOrganizationWorkspace extends StatefulWidget {
  const DashOrganizationWorkspace({
    super.key,
    required this.organization,
    required this.v2Events,
    required this.v2Preparations,
    required this.legacyEvents,
    required this.eventSummaries,
    required this.eventSummariesLoading,
    required this.eventSummariesError,
    required this.people,
    required this.peopleLoading,
    required this.peopleError,
    required this.offline,
    required this.scanBusy,
    required this.scanStoreReady,
    required this.onRefresh,
    required this.onOpenV2Event,
    required this.onOpenV2Preparation,
    required this.onOpenLegacyEvent,
    required this.onOpenUnassignedSummary,
    this.onOpenAppointStaff,
    this.organizationPopulation,
    this.managedStaff,
    this.managedStaffLoading = false,
    this.onRevokeStaff,
    this.managedEvents,
    this.creationEnabled = false,
    this.onCreateEvent,
    this.onManageEvent,
  });

  final DashOrgEntry organization;
  final List<V2AssignedEvent> v2Events;
  final List<V2PreparationSummary> v2Preparations;
  final List<StaffEvent> legacyEvents;
  final List<OrganizationEventSummary>? eventSummaries;
  final bool eventSummariesLoading;
  final OrganizationReadException? eventSummariesError;
  final List<OrganizationPerson>? people;
  final bool peopleLoading;
  final OrganizationReadException? peopleError;
  final bool offline;
  final bool scanBusy;
  final bool scanStoreReady;
  final Future<void> Function() onRefresh;
  final void Function(V2AssignedEvent event) onOpenV2Event;
  final void Function(V2PreparationSummary prep, {bool autoResume})
  onOpenV2Preparation;
  final void Function(StaffEvent event) onOpenLegacyEvent;
  final void Function(OrganizationEventSummary summary) onOpenUnassignedSummary;
  final VoidCallback? onOpenAppointStaff;
  final List<OrgPopulationPair>? organizationPopulation;
  final List<ManagedStaffMember>? managedStaff;
  final bool managedStaffLoading;
  final Future<void> Function(ManagedStaffMember member)? onRevokeStaff;
  final List<ManagedEventItem>? managedEvents;
  final bool creationEnabled;
  final VoidCallback? onCreateEvent;
  final void Function(String eventId)? onManageEvent;

  @override
  State<DashOrganizationWorkspace> createState() =>
      _DashOrganizationWorkspaceState();
}

class _DashOrganizationWorkspaceState extends State<DashOrganizationWorkspace> {
  int _tabIndex = 0; // 0 = Events, 1 = People
  _OrgEventFilter _filter = _OrgEventFilter.all;

  V2PreparationSummary? _findPrep(V2AssignedEvent event) {
    for (final p in widget.v2Preparations) {
      if (p.saved.scope.eventId == event.eventId &&
          p.saved.scope.assignmentId == event.assignmentId) {
        return p;
      }
    }
    return null;
  }

  Widget _statePill(String state) => dashEventStatePill(state);

  Widget _buildV2AssignedCard(
    BuildContext context,
    V2AssignedEvent event,
    V2PreparationSummary? prep,
  ) {
    final enabled = widget.scanStoreReady && !widget.scanBusy;
    final isReadyLocal = prep != null && prep.saved.canCapture;
    final isSyncing = event.state == 'SYNCING';
    final isFinalized = event.state == 'FINALIZED';
    final queued = prep?.counts.queued ?? 0;
    final attempted = prep?.counts.attempted ?? 0;

    final Widget primaryPill;
    Widget? secondaryPill;
    Widget? primaryAction;
    Widget? secondaryAction;

    if (isFinalized) {
      primaryPill = _statePill('FINALIZED');
      if (prep?.saved.disposition == 'completed') {
        secondaryPill = const DashStatusPill(
          status: DashStatus.success,
          icon: Icons.task_alt_rounded,
          label: 'Completed',
        );
      }
      primaryAction = OutlinedButton(
        onPressed: enabled ? () => widget.onOpenV2Event(event) : null,
        child: const Text('View details'),
      );
    } else if (isSyncing) {
      primaryPill = _statePill('SYNCING');
      if (queued + attempted > 0) {
        secondaryPill = DashStatusPill(
          status: DashStatus.warning,
          icon: Icons.cloud_upload_outlined,
          label: '${queued + attempted} to upload',
        );
      }
      primaryAction = FilledButton.tonalIcon(
        style: dashTonalButtonStyle(Theme.of(context).colorScheme),
        onPressed: enabled
            ? () => prep != null
                  ? widget.onOpenV2Preparation(prep)
                  : widget.onOpenV2Event(event)
            : null,
        icon: const Icon(Icons.cloud_upload_outlined, size: 18),
        label: const Text('Upload scans'),
      );
    } else if (isReadyLocal) {
      primaryPill = const DashStatusPill(
        status: DashStatus.success,
        icon: Icons.offline_pin_outlined,
        label: 'Ready offline',
      );
      secondaryPill = queued > 0
          ? DashStatusPill(
              status: DashStatus.info,
              useBrand: true,
              icon: Icons.inventory_2_outlined,
              label: '$queued saved',
            )
          : _statePill(event.state);
      primaryAction = FilledButton.icon(
        onPressed: enabled
            ? () => widget.onOpenV2Preparation(prep, autoResume: true)
            : null,
        icon: const Icon(Icons.qr_code_scanner_rounded, size: 18),
        label: Text(queued > 0 ? 'Continue scanning' : 'Start scanning'),
      );
      secondaryAction = OutlinedButton(
        onPressed: enabled ? () => widget.onOpenV2Preparation(prep) : null,
        child: const Text('Details'),
      );
    } else if (event.canPrepare) {
      primaryPill = const DashStatusPill(
        status: DashStatus.warning,
        icon: Icons.download_for_offline_outlined,
        label: 'Not saved yet',
      );
      secondaryPill = _statePill(event.state);
      primaryAction = FilledButton.tonalIcon(
        style: dashTonalButtonStyle(Theme.of(context).colorScheme),
        onPressed: enabled ? () => widget.onOpenV2Event(event) : null,
        icon: const Icon(Icons.download_for_offline_outlined, size: 18),
        label: const Text('Save for offline'),
      );
      secondaryAction = OutlinedButton(
        onPressed: enabled ? () => widget.onOpenV2Event(event) : null,
        child: const Text('Details'),
      );
    } else {
      primaryPill = _statePill(event.state);
      primaryAction = OutlinedButton(
        onPressed: enabled ? () => widget.onOpenV2Event(event) : null,
        child: const Text('View details'),
      );
    }

    final canManageEvent =
        widget.organization.isHead &&
        !widget.offline &&
        widget.onManageEvent != null;

    return DashEventCard(
      title: event.title,
      organization: widget.organization.name,
      schedule: manilaWindow(event.starts, event.ends),
      primaryPill: primaryPill,
      secondaryPill: secondaryPill,
      highlighted: isReadyLocal,
      onTap: enabled
          ? () => prep != null
                ? widget.onOpenV2Preparation(prep)
                : widget.onOpenV2Event(event)
          : null,
      primaryAction: primaryAction,
      secondaryAction:
          secondaryAction ??
          (canManageEvent
              ? OutlinedButton(
                  key: Key('manage-event-${event.eventId}'),
                  onPressed: () => widget.onManageEvent!(event.eventId),
                  child: const Text('Manage'),
                )
              : null),
      footerNote: secondaryAction != null && canManageEvent
          ? 'Head controls available from the event menu.'
          : null,
    );
  }

  Widget _buildEventsTab(BuildContext context) {
    final org = widget.organization;
    final orgV2 = widget.v2Events
        .where((e) => e.organizationId == org.organizationId)
        .toList();
    final orgLegacy = widget.legacyEvents
        .where((e) => e.organizationId == org.organizationId)
        .toList();
    final terminalEventIds = {
      for (final e in widget.v2Events)
        if (e.terminal) e.eventId,
    };
    final discoveredKeys = {
      for (final e in orgV2) '${e.eventId}|${e.assignmentId}',
    };
    final standalonePreps = widget.v2Preparations.where((p) {
      if (p.saved.scope.organizationId != org.organizationId) return false;
      final key = '${p.saved.scope.eventId}|${p.saved.scope.assignmentId}';
      if (discoveredKeys.contains(key)) return false;
      final canCapture =
          p.saved.canCapture &&
          !terminalEventIds.contains(p.saved.scope.eventId);
      return canCapture || p.counts.unresolved > 0;
    }).toList();

    final assignedIds = {
      for (final e in orgV2) e.eventId,
      for (final e in orgLegacy) e.id,
      for (final p in standalonePreps) p.saved.scope.eventId,
    };

    // Unassigned authorized summaries (D01) from PR #57 consumer.
    final unassignedSummaries = (widget.eventSummaries ?? const [])
        .where((s) => !s.assigned && !assignedIds.contains(s.eventId))
        .toList();

    final summaryIds = {for (final s in unassignedSummaries) s.eventId};
    final canHeadManage = org.isHead && !widget.offline;
    final canManageEvent = canHeadManage && widget.onManageEvent != null;
    final canCreateEvent =
        canHeadManage && widget.onCreateEvent != null && widget.creationEnabled;
    final extraManagedEvents = canManageEvent
        ? (widget.managedEvents ?? const <ManagedEventItem>[])
              .where(
                (e) =>
                    !assignedIds.contains(e.eventId) &&
                    !summaryIds.contains(e.eventId),
              )
              .toList()
        : const <ManagedEventItem>[];

    final assignedCount =
        orgV2.length + orgLegacy.length + standalonePreps.length;
    final totalCount =
        assignedCount + unassignedSummaries.length + extraManagedEvents.length;
    final showFilterChips = assignedCount > 0 && unassignedSummaries.isNotEmpty;
    final effectiveFilter = showFilterChips ? _filter : _OrgEventFilter.all;
    final showAssigned =
        effectiveFilter == _OrgEventFilter.all ||
        effectiveFilter == _OrgEventFilter.assigned;
    final showOrgWide =
        effectiveFilter == _OrgEventFilter.all ||
        effectiveFilter == _OrgEventFilter.orgWide;

    final memberMeta = widget.people != null
        ? '${widget.people!.length} '
              '${widget.people!.length == 1 ? 'member' : 'members'}'
        : null;

    return RefreshIndicator(
      onRefresh: widget.onRefresh,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(
          DashSpace.lg,
          DashSpace.md,
          DashSpace.lg,
          DashSpace.xxl + MediaQuery.paddingOf(context).bottom,
        ),
        children: [
          DashOrgBanner(
            organizationId: org.organizationId,
            title: org.name,
            roleLabel: org.roleDisplayLabel,
            isHead: org.isHead,
            leadingMeta: memberMeta,
            trailingMeta: '$assignedCount assigned to you',
            minHeight: 120,
            borderRadius: BorderRadius.circular(DashRadius.lg),
          ),
          if (canCreateEvent) ...[
            const SizedBox(height: DashSpace.md),
            Align(
              alignment: Alignment.centerLeft,
              child: FilledButton.tonalIcon(
                key: const Key('create-event-button'),
                style: dashTonalButtonStyle(Theme.of(context).colorScheme),
                onPressed: widget.onCreateEvent,
                icon: const Icon(Icons.add_rounded, size: 18),
                label: const Text('Create event'),
              ),
            ),
          ],
          const SizedBox(height: DashSpace.md),

          if (showFilterChips) ...[
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  Padding(
                    padding: const EdgeInsets.only(right: DashSpace.sm),
                    child: ChoiceChip(
                      label: Text('All ($totalCount)'),
                      selected: _filter == _OrgEventFilter.all,
                      onSelected: (_) =>
                          setState(() => _filter = _OrgEventFilter.all),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(right: DashSpace.sm),
                    child: ChoiceChip(
                      label: Text('Assigned to me ($assignedCount)'),
                      selected: _filter == _OrgEventFilter.assigned,
                      onSelected: (_) =>
                          setState(() => _filter = _OrgEventFilter.assigned),
                    ),
                  ),
                  ChoiceChip(
                    label: Text('Org-wide (${unassignedSummaries.length})'),
                    selected: _filter == _OrgEventFilter.orgWide,
                    onSelected: (_) =>
                        setState(() => _filter = _OrgEventFilter.orgWide),
                  ),
                ],
              ),
            ),
            const SizedBox(height: DashSpace.md),
          ],

          if (showAssigned && assignedCount > 0) ...[
            DashSectionHeader(
              title: 'Assigned to you',
              trailing:
                  '$assignedCount ${assignedCount == 1 ? 'event' : 'events'}',
            ),
            const SizedBox(height: DashSpace.sm),
            for (final prep in standalonePreps)
              Padding(
                padding: const EdgeInsets.only(bottom: DashSpace.md),
                child: Builder(
                  builder: (context) {
                    final canCapture =
                        prep.saved.canCapture &&
                        !terminalEventIds.contains(prep.saved.scope.eventId);
                    return DashEventCard(
                      title:
                          prep.saved.preparation.receipt['event_title']
                              as String,
                      organization: org.name,
                      schedule: canCapture
                          ? 'Saved on this device · Ready for offline scanning'
                          : 'Scanning closed · Saved scans kept on this device',
                      highlighted: canCapture,
                      primaryPill: canCapture
                          ? const DashStatusPill(
                              status: DashStatus.success,
                              icon: Icons.offline_pin_outlined,
                              label: 'Ready offline',
                            )
                          : const DashStatusPill(
                              status: DashStatus.neutral,
                              icon: Icons.lock_outline_rounded,
                              label: 'Scanning closed',
                            ),
                      onTap: widget.scanStoreReady && !widget.scanBusy
                          ? () => widget.onOpenV2Preparation(prep)
                          : null,
                      primaryAction: canCapture
                          ? FilledButton.icon(
                              onPressed:
                                  widget.scanStoreReady && !widget.scanBusy
                                  ? () => widget.onOpenV2Preparation(
                                      prep,
                                      autoResume: true,
                                    )
                                  : null,
                              icon: const Icon(
                                Icons.qr_code_scanner_rounded,
                                size: 18,
                              ),
                              label: const Text('Continue scanning'),
                            )
                          : OutlinedButton(
                              onPressed:
                                  widget.scanStoreReady && !widget.scanBusy
                                  ? () => widget.onOpenV2Preparation(prep)
                                  : null,
                              child: const Text('Check & upload'),
                            ),
                    );
                  },
                ),
              ),
            for (final event in orgV2)
              Padding(
                padding: const EdgeInsets.only(bottom: DashSpace.md),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _buildV2AssignedCard(context, event, _findPrep(event)),
                    if (canManageEvent && _findPrep(event) != null)
                      Align(
                        alignment: Alignment.centerRight,
                        child: TextButton.icon(
                          key: Key('manage-event-inline-${event.eventId}'),
                          onPressed: () => widget.onManageEvent!(event.eventId),
                          icon: const Icon(Icons.tune_rounded, size: 16),
                          label: const Text('Manage'),
                        ),
                      ),
                  ],
                ),
              ),
            for (final event in orgLegacy)
              Padding(
                padding: const EdgeInsets.only(bottom: DashSpace.md),
                child: DashEventCard(
                  title: event.title,
                  organization: org.name,
                  schedule: manilaWindow(event.start, event.end),
                  primaryPill: _statePill(event.state),
                  secondaryPill: event.offlineEnabled
                      ? const DashStatusPill(
                          status: DashStatus.info,
                          icon: Icons.offline_pin_outlined,
                          label: 'Offline capable',
                        )
                      : null,
                  onTap: widget.scanBusy
                      ? null
                      : () => widget.onOpenLegacyEvent(event),
                  primaryAction: OutlinedButton(
                    onPressed: widget.scanBusy
                        ? null
                        : () => widget.onOpenLegacyEvent(event),
                    child: const Text('Open event'),
                  ),
                ),
              ),
          ],

          if (showOrgWide && unassignedSummaries.isNotEmpty) ...[
            const DashSectionHeader(
              title: 'Organization events',
              trailing: 'Read-only summary',
            ),
            const SizedBox(height: DashSpace.sm),
            for (final summary in unassignedSummaries)
              Padding(
                padding: const EdgeInsets.only(bottom: DashSpace.md),
                child: DashEventCard(
                  title: summary.title,
                  organization: org.name,
                  schedule: manilaWindow(summary.startsAt, summary.endsAt),
                  primaryPill: dashEventStatePill(summary.state),
                  secondaryPill: const DashStatusPill(
                    status: DashStatus.neutral,
                    icon: Icons.visibility_outlined,
                    label: 'Not assigned · View only',
                  ),
                  onTap: widget.scanBusy
                      ? null
                      : () => widget.onOpenUnassignedSummary(summary),
                  primaryAction: OutlinedButton(
                    onPressed: widget.scanBusy
                        ? null
                        : () => widget.onOpenUnassignedSummary(summary),
                    child: const Text('View summary'),
                  ),
                  secondaryAction: canManageEvent && summary.policyVersion == 2
                      ? FilledButton.tonal(
                          key: Key('manage-event-${summary.eventId}'),
                          style: dashTonalButtonStyle(
                            Theme.of(context).colorScheme,
                          ),
                          onPressed: () =>
                              widget.onManageEvent!(summary.eventId),
                          child: const Text('Manage'),
                        )
                      : null,
                ),
              ),
          ],

          if (showOrgWide && extraManagedEvents.isNotEmpty) ...[
            const DashSectionHeader(
              title: 'Managed events',
              trailing: 'Head access',
            ),
            const SizedBox(height: DashSpace.sm),
            for (final managed in extraManagedEvents)
              Padding(
                padding: const EdgeInsets.only(bottom: DashSpace.md),
                child: DashEventCard(
                  title: managed.title,
                  organization: org.name,
                  schedule: manilaWindow(managed.startsAt, managed.endsAt),
                  primaryPill: dashEventStatePill(managed.state),
                  onTap: () => widget.onManageEvent!(managed.eventId),
                  primaryAction: FilledButton.tonal(
                    key: Key('manage-event-${managed.eventId}'),
                    style: dashTonalButtonStyle(Theme.of(context).colorScheme),
                    onPressed: () => widget.onManageEvent!(managed.eventId),
                    child: const Text('Manage'),
                  ),
                ),
              ),
          ],

          if (widget.eventSummariesError != null &&
              widget.eventSummaries != null &&
              widget.eventSummariesError!.kind !=
                  OrganizationReadFailureKind.contractNotReleased) ...[
            DashNotice(
              status: DashStatus.warning,
              icon: Icons.cloud_off_rounded,
              title: 'Showing last loaded organization events',
              message: widget.eventSummariesError!.message,
              action: OutlinedButton.icon(
                onPressed: widget.eventSummariesLoading
                    ? null
                    : () => widget.onRefresh(),
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: const Text('Try again'),
              ),
            ),
            const SizedBox(height: DashSpace.md),
          ],

          // Never misrepresent a failed or pending-release summary read as an
          // empty organization (Backend PR #57 invariant).
          if (widget.eventSummariesLoading &&
              widget.eventSummaries == null &&
              assignedCount == 0) ...[
            const DashSkeletonCard(),
          ] else if (widget.eventSummariesError != null &&
              widget.eventSummaries == null) ...[
            DashNotice(
              status:
                  widget.eventSummariesError!.kind ==
                      OrganizationReadFailureKind.contractNotReleased
                  ? DashStatus.info
                  : DashStatus.warning,
              icon:
                  widget.eventSummariesError!.kind ==
                      OrganizationReadFailureKind.contractNotReleased
                  ? Icons.info_outline_rounded
                  : Icons.cloud_off_rounded,
              title:
                  widget.eventSummariesError!.kind ==
                      OrganizationReadFailureKind.contractNotReleased
                  ? 'Organization event list not available yet'
                  : 'Couldn\'t load organization events',
              message:
                  widget.eventSummariesError!.kind ==
                      OrganizationReadFailureKind.contractNotReleased
                  ? 'Other organization events aren\'t available to view here '
                        'yet. Your assigned events still work normally.'
                  : widget.eventSummariesError!.message,
              action:
                  widget.eventSummariesError!.kind ==
                      OrganizationReadFailureKind.contractNotReleased
                  ? null
                  : OutlinedButton.icon(
                      onPressed: widget.eventSummariesLoading
                          ? null
                          : () => widget.onRefresh(),
                      icon: const Icon(Icons.refresh_rounded, size: 18),
                      label: const Text('Try again'),
                    ),
            ),
          ] else if (totalCount == 0) ...[
            const DashStateCard(
              icon: Icons.event_available_outlined,
              useBrandIcon: true,
              title: 'No events in this organization yet',
              message:
                  'Authorized organization events will appear here. '
                  'Attendance controls unlock only for events assigned to you.',
            ),
          ],
        ],
      ),
    );
  }

  Future<void> _confirmRevokeStaff(
    BuildContext context,
    ManagedStaffMember member,
    String staffLabel,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Revoke Staff access?'),
        content: Text(
          'Revoking $staffLabel removes their active event scanning '
          'assignments in ${widget.organization.name}. Pending offline '
          'evidence already recorded stays preserved.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const Key('revoke-staff-confirm-button'),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Revoke'),
          ),
        ],
      ),
    );
    if (confirmed == true && widget.onRevokeStaff != null) {
      await widget.onRevokeStaff!(member);
    }
  }

  Widget _buildPeopleTab(BuildContext context) {
    final people = widget.people;
    final isHeadOnline = widget.organization.isHead && !widget.offline;
    final population = widget.organizationPopulation;
    final activeManagedStaff = (widget.managedStaff ?? const [])
        .where((m) => m.active && !m.isHead)
        .toList();
    final canRevokeStaff =
        isHeadOnline &&
        widget.onRevokeStaff != null &&
        activeManagedStaff.isNotEmpty;
    final managedStaffLabels = resolveDistinctStaffLabels(
      activeManagedStaff.map((m) => m.userId),
      {
        for (final m in activeManagedStaff)
          if (m.fullName != null) m.userId: m.fullName!,
      },
    );

    if (widget.peopleLoading && people == null) {
      return ListView(
        padding: const EdgeInsets.all(DashSpace.lg),
        children: const [DashSkeletonCard()],
      );
    }

    if (widget.peopleError != null && people == null) {
      final pendingRelease =
          widget.peopleError!.kind ==
          OrganizationReadFailureKind.contractNotReleased;
      return RefreshIndicator(
        onRefresh: widget.onRefresh,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.all(DashSpace.lg),
          children: [
            DashStateCard(
              icon: pendingRelease
                  ? Icons.groups_outlined
                  : Icons.cloud_off_rounded,
              status: pendingRelease ? DashStatus.info : DashStatus.warning,
              title: pendingRelease
                  ? 'Member directory not available yet'
                  : 'Couldn\'t load member directory',
              message: pendingRelease
                  ? 'The organization member directory isn\'t available yet. '
                        'Your assigned events still work normally.'
                  : widget.peopleError!.message,
              action: pendingRelease
                  ? null
                  : OutlinedButton.icon(
                      onPressed: widget.peopleLoading
                          ? null
                          : () => widget.onRefresh(),
                      icon: const Icon(Icons.refresh_rounded, size: 18),
                      label: const Text('Try again'),
                    ),
            ),
          ],
        ),
      );
    }

    final list = people ?? const <OrganizationPerson>[];
    final heads = list.where((p) => p.isHead).toList();
    final staff = list.where((p) => !p.isHead).toList();
    final canAppointStaff =
        widget.organization.isHead &&
        widget.onOpenAppointStaff != null &&
        !widget.offline;

    return RefreshIndicator(
      onRefresh: widget.onRefresh,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(
          DashSpace.lg,
          DashSpace.md,
          DashSpace.lg,
          DashSpace.xxl + MediaQuery.paddingOf(context).bottom,
        ),
        children: [
          DashSectionHeader(
            title:
                'Members · ${list.length} '
                '${list.length == 1 ? 'member' : 'members'}',
            trailing: widget.offline
                ? 'Offline'
                : canAppointStaff
                ? 'Head access'
                : 'View only',
          ),
          if (isHeadOnline && population != null && population.isNotEmpty) ...[
            const SizedBox(height: DashSpace.md),
            Text(
              'Academic population',
              style: Theme.of(context).textTheme.labelMedium?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: DashSpace.xs),
            Wrap(
              key: const Key('org-population-chips'),
              spacing: DashSpace.xs + 2,
              runSpacing: DashSpace.xs,
              children: [
                for (final pair in population)
                  Chip(
                    label: Text(pair.label),
                    visualDensity: VisualDensity.compact,
                  ),
              ],
            ),
          ],
          if (canAppointStaff) ...[
            const SizedBox(height: DashSpace.sm),
            Align(
              alignment: Alignment.centerLeft,
              child: FilledButton.tonalIcon(
                key: const Key('appoint-staff-button'),
                style: dashTonalButtonStyle(Theme.of(context).colorScheme),
                onPressed: widget.onOpenAppointStaff,
                icon: const Icon(Icons.person_add_alt_1_rounded, size: 18),
                label: const Text('Appoint Staff'),
              ),
            ),
          ],
          if (canRevokeStaff) ...[
            const SizedBox(height: DashSpace.md),
            DashSectionHeader(
              title: 'Manage active Staff',
              trailing: '${activeManagedStaff.length}',
            ),
            const SizedBox(height: DashSpace.xs),
            Card(
              child: Column(
                children: [
                  for (final member in activeManagedStaff)
                    Builder(
                      builder: (context) {
                        final staffLabel =
                            managedStaffLabels[member.userId] ??
                            member.displayName;
                        return ListTile(
                          key: Key('managed-staff-row-${member.userId}'),
                          leading: const Icon(Icons.person_outline_rounded),
                          title: Text(staffLabel),
                          subtitle: Text('Revision ${member.revision}'),
                          trailing: TextButton(
                            key: Key('revoke-staff-button-${member.userId}'),
                            onPressed: () => _confirmRevokeStaff(
                              context,
                              member,
                              staffLabel,
                            ),
                            child: const Text('Revoke'),
                          ),
                        );
                      },
                    ),
                ],
              ),
            ),
          ],
          const SizedBox(height: DashSpace.sm),
          if (list.isEmpty)
            const DashStateCard(
              icon: Icons.groups_outlined,
              title: 'No active members listed',
              message: 'No active organization members were returned.',
            )
          else
            Card(
              child: Padding(
                padding: const EdgeInsets.all(DashSpace.lg),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (heads.isNotEmpty) ...[
                      _RoleGroupHeader(
                        icon: Icons.shield_outlined,
                        label: 'Head',
                        count: heads.length,
                        accent: true,
                      ),
                      const SizedBox(height: DashSpace.xs),
                      for (final person in heads)
                        _PersonRow(person: person, isHead: true),
                    ],
                    if (heads.isNotEmpty && staff.isNotEmpty)
                      const SizedBox(height: DashSpace.md),
                    if (staff.isNotEmpty) ...[
                      _RoleGroupHeader(
                        icon: Icons.people_outline_rounded,
                        label: 'Staff',
                        count: staff.length,
                        accent: false,
                      ),
                      const SizedBox(height: DashSpace.xs),
                      for (final person in staff)
                        _PersonRow(person: person, isHead: false),
                    ],
                  ],
                ),
              ),
            ),
          const SizedBox(height: DashSpace.md),
          DashNotice(
            status: DashStatus.neutral,
            icon: Icons.info_outline_rounded,
            title: canAppointStaff
                ? 'Manage Staff members'
                : 'View-only member list',
            message: canAppointStaff
                ? 'Appoint or reactivate Staff from this organization\'s '
                      'student population. Event scanning access is assigned '
                      'separately per event.'
                : 'Shows organization Heads and Staff members. '
                      '${widget.offline ? 'Refresh when you\'re back online to see updates.' : 'Membership changes are managed on HNU DASH Web.'}',
          ),
          if (widget.peopleError != null && people != null) ...[
            const SizedBox(height: DashSpace.md),
            DashNotice(
              status: DashStatus.warning,
              icon: Icons.cloud_off_rounded,
              title: 'Showing last loaded list',
              message: 'Refresh when you\'re back online to see updates.',
              action: OutlinedButton.icon(
                onPressed: widget.peopleLoading
                    ? null
                    : () => widget.onRefresh(),
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: const Text('Try again'),
              ),
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      children: [
        Expanded(
          child: _tabIndex == 0
              ? _buildEventsTab(context)
              : _buildPeopleTab(context),
        ),
        DecoratedBox(
          decoration: BoxDecoration(
            border: Border(top: BorderSide(color: scheme.outlineVariant)),
          ),
          child: NavigationBar(
            selectedIndex: _tabIndex,
            onDestinationSelected: (index) => setState(() => _tabIndex = index),
            destinations: const [
              NavigationDestination(
                key: Key('org-tab-events'),
                icon: Icon(Icons.event_outlined),
                selectedIcon: Icon(Icons.event_rounded),
                label: 'Events',
              ),
              NavigationDestination(
                key: Key('org-tab-people'),
                icon: Icon(Icons.people_outline_rounded),
                selectedIcon: Icon(Icons.people_rounded),
                label: 'People',
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _RoleGroupHeader extends StatelessWidget {
  const _RoleGroupHeader({
    required this.icon,
    required this.label,
    required this.count,
    required this.accent,
  });

  final IconData icon;
  final String label;
  final int count;
  final bool accent;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final fg = accent ? scheme.primary : scheme.onSurfaceVariant;
    return Container(
      padding: const EdgeInsets.only(bottom: DashSpace.sm),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: scheme.outlineVariant)),
      ),
      child: Row(
        children: [
          Icon(icon, size: 16, color: fg),
          const SizedBox(width: DashSpace.sm - 1),
          Expanded(
            child: Text(
              label,
              style: theme.textTheme.labelMedium?.copyWith(
                color: fg,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.6,
              ),
            ),
          ),
          Text(
            '$count',
            style: theme.textTheme.labelMedium?.copyWith(
              color: scheme.onSurfaceVariant,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}

class _PersonRow extends StatelessWidget {
  const _PersonRow({required this.person, required this.isHead});

  final OrganizationPerson person;
  final bool isHead;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final hasName = person.fullName != null;
    final initials = hasName
        ? dashInitials(person.fullName, fallback: 'M')
        : '?';

    return Semantics(
      container: true,
      label: '${person.displayName}, ${person.roleDisplayLabel}',
      excludeSemantics: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: DashSpace.sm),
        child: Row(
          children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: isHead
                    ? scheme.primaryContainer
                    : scheme.surfaceContainer,
                shape: BoxShape.circle,
                border: Border.all(
                  color: isHead
                      ? scheme.primary.withValues(alpha: 0.30)
                      : scheme.outlineVariant,
                ),
              ),
              alignment: Alignment.center,
              child: Text(
                initials,
                style: theme.textTheme.labelMedium?.copyWith(
                  color: isHead
                      ? scheme.onPrimaryContainer
                      : scheme.onSurfaceVariant,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            const SizedBox(width: DashSpace.md),
            Expanded(
              child: Text(
                person.displayName,
                style: theme.textTheme.bodyLarge?.copyWith(
                  fontWeight: hasName ? FontWeight.w500 : FontWeight.w400,
                  color: hasName ? scheme.onSurface : scheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
