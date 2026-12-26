import 'package:flutter/material.dart';

import '../account_identity.dart';
import '../dash_theme.dart';
import '../entry_v2.dart';
import '../organization_reads.dart';
import '../scan_ingestion.dart';
import '../staff_workspace.dart';
import 'dash_components.dart';
import 'dash_drawer.dart';

/// Classroom-inspired organization-first Home view condensing contextual
/// synchronization notices, upcoming assigned events, and neutral generated
/// organization cards into a single scrollable screen.
class DashHomeView extends StatelessWidget {
  const DashHomeView({
    super.key,
    required this.organizations,
    required this.supportsV2,
    required this.v2Events,
    required this.v2Preparations,
    required this.legacyEvents,
    required this.orgEventSummaries,
    required this.organizationNames,
    required this.loading,
    required this.loadedOnce,
    required this.discoveryError,
    required this.lastUpdated,
    required this.syncBadgeCount,
    required this.queuedTotal,
    required this.attemptedTotal,
    required this.unresolvedPrepCount,
    required this.hasBlockingOnlinePending,
    required this.scanStoreReady,
    required this.scanStoreError,
    required this.scanBusy,
    required this.scanMessage,
    required this.offline,
    required this.onRefresh,
    required this.onGoToSync,
    required this.onViewAllEvents,
    required this.onOpenOrganization,
    required this.onOpenV2Event,
    required this.onOpenV2Preparation,
    required this.onOpenLegacyEvent,
  });

  final List<DashOrgEntry> organizations;
  final bool supportsV2;
  final List<V2AssignedEvent> v2Events;
  final List<V2PreparationSummary> v2Preparations;
  final List<StaffEvent> legacyEvents;
  final Map<String, List<OrganizationEventSummary>> orgEventSummaries;
  final Map<String, String> organizationNames;

  final bool loading;
  final bool loadedOnce;
  final String? discoveryError;
  final DateTime? lastUpdated;

  final int syncBadgeCount;
  final int queuedTotal;
  final int attemptedTotal;
  final int unresolvedPrepCount;
  final bool hasBlockingOnlinePending;
  final bool scanStoreReady;
  final String? scanStoreError;
  final bool scanBusy;
  final String? scanMessage;
  final bool offline;

  final Future<void> Function() onRefresh;
  final VoidCallback onGoToSync;
  final VoidCallback onViewAllEvents;
  final ValueChanged<String> onOpenOrganization;
  final void Function(V2AssignedEvent event) onOpenV2Event;
  final void Function(V2PreparationSummary prep, {bool autoResume})
  onOpenV2Preparation;
  final void Function(StaffEvent event) onOpenLegacyEvent;

  V2PreparationSummary? _findPrep(V2AssignedEvent event) {
    for (final p in v2Preparations) {
      if (p.saved.scope.eventId == event.eventId &&
          p.saved.scope.assignmentId == event.assignmentId) {
        return p;
      }
    }
    return null;
  }

  Set<String> get _terminalEventIds => {
    for (final e in v2Events)
      if (e.terminal) e.eventId,
  };

  List<_UpcomingItem> _buildUpcomingItems() {
    final items = <_UpcomingItem>[];
    final discoveredKeys = <String>{};
    final terminalEvents = _terminalEventIds;

    for (final event in v2Events) {
      discoveredKeys.add('${event.eventId}|${event.assignmentId}');
      if (event.state == 'FINALIZED') continue;
      final prep = _findPrep(event);
      final readyLocal =
          !event.terminal && prep != null && prep.saved.canCapture;
      final queued = prep?.counts.queued ?? 0;
      final attempted = prep?.counts.attempted ?? 0;
      final status = readyLocal
          ? DashStatus.success
          : event.state == 'SYNCING'
          ? DashStatus.info
          : DashStatus.warning;
      final subtitle = readyLocal
          ? 'Ready offline${queued > 0 ? ' · $queued saved' : ''}'
          : event.state == 'SYNCING'
          ? 'Ready to upload${queued + attempted > 0 ? ' · ${queued + attempted} waiting' : ''}'
          : 'Save for offline';
      items.add(
        _UpcomingItem(
          title: event.title,
          orgLabel: organizationLabel(event.organizationId, organizationNames),
          subtitle: subtitle,
          schedule: manilaWindow(event.starts, event.ends),
          status: status,
          isLive: event.state == 'OPEN',
          needsPrep: !readyLocal && event.canPrepare,
          onTap: () =>
              prep != null ? onOpenV2Preparation(prep) : onOpenV2Event(event),
        ),
      );
    }

    for (final prep in v2Preparations) {
      final key =
          '${prep.saved.scope.eventId}|${prep.saved.scope.assignmentId}';
      if (discoveredKeys.contains(key)) continue;
      final canCapture =
          prep.saved.canCapture &&
          !terminalEvents.contains(prep.saved.scope.eventId);
      if (!canCapture && prep.counts.unresolved == 0) continue;
      final title = prep.saved.preparation.receipt['event_title'] as String;
      items.add(
        _UpcomingItem(
          title: title,
          orgLabel: organizationLabel(
            prep.saved.scope.organizationId,
            organizationNames,
          ),
          subtitle: canCapture
              ? 'Ready offline${prep.counts.queued > 0 ? ' · ${prep.counts.queued} saved' : ''}'
              : '${prep.counts.unresolved} waiting to upload',
          schedule: 'Saved on this device',
          status: canCapture ? DashStatus.success : DashStatus.warning,
          isLive: canCapture,
          needsPrep: false,
          onTap: () => onOpenV2Preparation(prep),
        ),
      );
    }

    for (final event in legacyEvents) {
      if (event.state == 'CLOSED' || event.state == 'FINALIZED') continue;
      items.add(
        _UpcomingItem(
          title: event.title,
          orgLabel: event.organizationId == null
              ? 'Assigned event'
              : organizationLabel(event.organizationId, organizationNames),
          subtitle: event.state == 'OPEN'
              ? (event.offlineEnabled ? 'Open · Offline capable' : 'Open')
              : event.state,
          schedule: manilaWindow(event.start, event.end),
          status: event.state == 'OPEN'
              ? DashStatus.success
              : DashStatus.neutral,
          isLive: event.state == 'OPEN',
          needsPrep: false,
          onTap: () => onOpenLegacyEvent(event),
        ),
      );
    }

    return items;
  }

  List<_OrgPreviewLine> _previewLinesForOrg(String orgId) {
    final lines = <_OrgPreviewLine>[];
    final seenEventIds = <String>{};

    for (final e in v2Events) {
      if (e.organizationId != orgId || e.state == 'FINALIZED') continue;
      seenEventIds.add(e.eventId);
      final prep = _findPrep(e);
      final ready = !e.terminal && prep != null && prep.saved.canCapture;
      lines.add(
        _OrgPreviewLine(
          title: e.title,
          tag: ready
              ? 'Ready offline'
              : e.state == 'SYNCING'
              ? 'Ready to upload'
              : 'Assigned',
          assigned: true,
        ),
      );
    }

    for (final e in legacyEvents) {
      if (e.organizationId != orgId || e.state == 'CLOSED') continue;
      if (!seenEventIds.add(e.id)) continue;
      lines.add(
        _OrgPreviewLine(title: e.title, tag: 'Assigned', assigned: true),
      );
    }

    final summaries = orgEventSummaries[orgId];
    if (summaries != null) {
      for (final s in summaries) {
        if (s.state == 'FINALIZED' || s.state == 'CLOSED') continue;
        if (!seenEventIds.add(s.eventId)) continue;
        lines.add(
          _OrgPreviewLine(
            title: s.title,
            tag: s.assigned ? 'Assigned' : 'View only',
            assigned: s.assigned,
          ),
        );
      }
    }
    return lines;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final upcoming = _buildUpcomingItems();
    final hasAnyAssigned =
        v2Events.isNotEmpty ||
        v2Preparations.isNotEmpty ||
        legacyEvents.isNotEmpty;
    final showInitialSkeleton =
        loading && !loadedOnce && organizations.isEmpty && !hasAnyAssigned;

    final liveCount = upcoming.where((i) => i.isLive).length;
    final prepCount = upcoming.where((i) => i.needsPrep).length;
    final syncEventsCount = unresolvedPrepCount > 0
        ? unresolvedPrepCount
        : (syncBadgeCount > 0 ? 1 : 0);

    final showSyncNotice = syncBadgeCount > 0 || hasBlockingOnlinePending;
    final syncSummaryText = hasBlockingOnlinePending && queuedTotal == 0
        ? 'Retry the pending scan before scanning another student'
        : '${queuedTotal > 0 ? '$queuedTotal ${queuedTotal == 1 ? 'scan' : 'scans'} saved on this device' : '$syncBadgeCount ${syncBadgeCount == 1 ? 'scan' : 'scans'} waiting'}'
              '${attemptedTotal > 0 ? ' · $attemptedTotal ${attemptedTotal == 1 ? 'needs' : 'need'} retry' : ''}';

    final trailingMeta = lastUpdated != null
        ? 'Updated ${manilaShortClock(lastUpdated!)}'
        : (offline ? 'Offline' : 'Asia/Manila (PHT)');

    return RefreshIndicator(
      onRefresh: onRefresh,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(
          DashSpace.lg,
          DashSpace.md,
          DashSpace.lg,
          DashSpace.xxl + MediaQuery.paddingOf(context).bottom,
        ),
        children: [
          if (scanStoreError != null) ...[
            DashNotice(
              status: DashStatus.error,
              icon: Icons.lock_outline_rounded,
              title: 'Secure storage unavailable',
              message: scanStoreError!,
              action: const SizedBox.shrink(key: Key('scan-store-error')),
            ),
            const SizedBox(height: DashSpace.md),
          ],
          if (scanMessage != null) ...[
            Semantics(
              liveRegion: true,
              child: DashNotice(
                status: DashStatus.info,
                icon: Icons.info_outline_rounded,
                title: 'Status',
                message: scanMessage!,
                action: const SizedBox.shrink(key: Key('scan-result-message')),
              ),
            ),
            const SizedBox(height: DashSpace.md),
          ],

          // Contextual synchronization notice (rendered ONLY when unresolved
          // local evidence or pending retries need attention).
          if (showSyncNotice) ...[
            _ContextualSyncBanner(
              title: hasBlockingOnlinePending && unresolvedPrepCount == 0
                  ? 'Pending scan needs retry'
                  : '$syncEventsCount '
                        '${syncEventsCount == 1 ? 'event has' : 'events have'} '
                        'scans to upload',
              subtitle: syncSummaryText,
              onTap: scanBusy ? null : onGoToSync,
            ),
            const SizedBox(height: DashSpace.md),
          ],

          // Discovery error card when nothing is loaded yet.
          if (discoveryError != null &&
              organizations.isEmpty &&
              !hasAnyAssigned &&
              !showInitialSkeleton) ...[
            DashStateCard(
              icon: Icons.cloud_off_rounded,
              status: DashStatus.error,
              title: 'Couldn\'t load your events',
              message: discoveryError!,
              messageKey: const Key('workspace-error'),
              action: FilledButton.icon(
                onPressed: loading ? null : () => onRefresh(),
                icon: const Icon(Icons.refresh_rounded),
                label: const Text('Try again'),
              ),
            ),
            const SizedBox(height: DashSpace.md),
          ],

          // Upcoming assigned events summary card (Classroom "Due soon" inspired)
          // shown above Organization cards when organizations are present.
          if (organizations.isNotEmpty) ...[
            Card(
              clipBehavior: Clip.antiAlias,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                      DashSpace.lg,
                      DashSpace.md + 2,
                      DashSpace.sm,
                      DashSpace.xs,
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            'Upcoming assigned',
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        TextButton(
                          onPressed: scanBusy ? null : onViewAllEvents,
                          child: const Text('View all'),
                        ),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                      DashSpace.lg,
                      0,
                      DashSpace.lg,
                      DashSpace.md + 2,
                    ),
                    child: Wrap(
                      spacing: DashSpace.md,
                      runSpacing: DashSpace.xs,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        _UpcomingStat(count: liveCount, label: 'Open'),
                        _StatDivider(color: scheme.outlineVariant),
                        _UpcomingStat(count: upcoming.length, label: 'Active'),
                        _StatDivider(color: scheme.outlineVariant),
                        _UpcomingStat(count: prepCount, label: 'Not saved yet'),
                      ],
                    ),
                  ),
                  if (upcoming.isEmpty)
                    Container(
                      decoration: BoxDecoration(
                        border: Border(
                          top: BorderSide(color: scheme.outlineVariant),
                        ),
                      ),
                      padding: const EdgeInsets.symmetric(
                        horizontal: DashSpace.lg,
                        vertical: DashSpace.md,
                      ),
                      child: Text(
                        'No upcoming assigned events right now.',
                        style: theme.textTheme.bodySmall,
                      ),
                    )
                  else
                    for (final item in upcoming.take(2))
                      Container(
                        decoration: BoxDecoration(
                          border: Border(
                            top: BorderSide(color: scheme.outlineVariant),
                          ),
                        ),
                        child: InkWell(
                          onTap: scanBusy ? null : item.onTap,
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(minHeight: 54),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: DashSpace.lg,
                                vertical: DashSpace.sm + 2,
                              ),
                              child: Row(
                                children: [
                                  Container(
                                    width: 8,
                                    height: 8,
                                    decoration: BoxDecoration(
                                      color: dashStatusColors(
                                        scheme,
                                        item.status,
                                      ).foreground,
                                      shape: BoxShape.circle,
                                    ),
                                  ),
                                  const SizedBox(width: DashSpace.md),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          item.title,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: theme.textTheme.titleSmall
                                              ?.copyWith(
                                                fontWeight: FontWeight.w600,
                                              ),
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          '${item.orgLabel} · ${item.subtitle}',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: theme.textTheme.bodySmall,
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: DashSpace.sm),
                                  Icon(
                                    Icons.chevron_right_rounded,
                                    size: 20,
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                ],
              ),
            ),
            const SizedBox(height: DashSpace.lg),
          ],

          // Direct assigned-events fallback list when user has assigned events
          // without organization affiliations (e.g., legacy or unlinked orgs).
          if (organizations.isEmpty && legacyEvents.isNotEmpty) ...[
            DashSectionHeader(title: 'Assigned events', trailing: trailingMeta),
            const SizedBox(height: DashSpace.sm),
            for (final event in legacyEvents)
              Padding(
                padding: const EdgeInsets.only(bottom: DashSpace.md),
                child: DashEventCard(
                  title: event.title,
                  organization: event.organizationId == null
                      ? 'Assigned event'
                      : organizationLabel(
                          event.organizationId,
                          organizationNames,
                        ),
                  schedule: manilaWindow(event.start, event.end),
                  primaryPill: DashStatusPill(
                    status: event.state == 'OPEN'
                        ? DashStatus.success
                        : DashStatus.neutral,
                    icon: event.state == 'OPEN'
                        ? Icons.radio_button_checked_rounded
                        : Icons.lock_outline_rounded,
                    label: event.state == 'OPEN' ? 'Open' : event.state,
                  ),
                  secondaryPill: event.offlineEnabled
                      ? const DashStatusPill(
                          status: DashStatus.info,
                          icon: Icons.offline_pin_outlined,
                          label: 'Offline capable',
                        )
                      : null,
                  onTap: scanBusy ? null : () => onOpenLegacyEvent(event),
                  primaryAction: OutlinedButton(
                    onPressed: scanBusy ? null : () => onOpenLegacyEvent(event),
                    child: const Text('Open event'),
                  ),
                ),
              ),
          ] else ...[
            DashSectionHeader(
              title: 'Organizations',
              trailing: organizations.isNotEmpty
                  ? '${organizations.length} joined'
                  : trailingMeta,
            ),
            const SizedBox(height: DashSpace.sm),
            if (showInitialSkeleton) ...[
              const DashSkeletonCard(),
              const SizedBox(height: DashSpace.md),
              const DashSkeletonCard(),
            ] else if (organizations.isEmpty && discoveryError == null) ...[
              DashStateCard(
                icon: Icons.apartment_rounded,
                useBrandIcon: true,
                title: 'No organizations yet',
                message:
                    'No active organizations or assigned events are available '
                    'for your account yet. Ask your organization Head to check '
                    'your membership or assignment, then refresh.',
                action: OutlinedButton.icon(
                  onPressed: loading ? null : () => onRefresh(),
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: const Text('Refresh'),
                ),
              ),
            ] else ...[
              for (final org in organizations) ...[
                _OrganizationHomeCard(
                  org: org,
                  previews: _previewLinesForOrg(org.organizationId),
                  onTap: scanBusy
                      ? null
                      : () => onOpenOrganization(org.organizationId),
                ),
                const SizedBox(height: DashSpace.md),
              ],
            ],
          ],
        ],
      ),
    );
  }
}

class _UpcomingItem {
  const _UpcomingItem({
    required this.title,
    required this.orgLabel,
    required this.subtitle,
    required this.schedule,
    required this.status,
    required this.isLive,
    required this.needsPrep,
    required this.onTap,
  });

  final String title;
  final String orgLabel;
  final String subtitle;
  final String schedule;
  final DashStatus status;
  final bool isLive;
  final bool needsPrep;
  final VoidCallback onTap;
}

class _OrgPreviewLine {
  const _OrgPreviewLine({
    required this.title,
    required this.tag,
    required this.assigned,
  });

  final String title;
  final String tag;
  final bool assigned;
}

class _UpcomingStat extends StatelessWidget {
  const _UpcomingStat({required this.count, required this.label});

  final int count;
  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: [
        Text(
          '$count',
          style: theme.textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w700,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        const SizedBox(width: 5),
        Text(label, style: theme.textTheme.bodySmall),
      ],
    );
  }
}

class _StatDivider extends StatelessWidget {
  const _StatDivider({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) =>
      Container(width: 1, height: 14, color: color);
}

class _ContextualSyncBanner extends StatelessWidget {
  const _ContextualSyncBanner({
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final String title;
  final String subtitle;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = dashStatusColors(theme.colorScheme, DashStatus.warning);
    return Material(
      color: colors.background,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(DashRadius.lg),
        side: BorderSide(color: colors.foreground.withValues(alpha: 0.24)),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: const Key('home-sync-banner'),
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 60),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: DashSpace.md + 2,
              vertical: DashSpace.md,
            ),
            child: Row(
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: colors.foreground.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  alignment: Alignment.center,
                  child: Icon(
                    Icons.cloud_sync_rounded,
                    size: 20,
                    color: colors.foreground,
                  ),
                ),
                const SizedBox(width: DashSpace.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: theme.textTheme.titleSmall?.copyWith(
                          color: colors.foreground,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.foreground.withValues(alpha: 0.92),
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: DashSpace.sm),
                DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(DashRadius.pill),
                    border: Border.all(
                      color: colors.foreground.withValues(alpha: 0.36),
                    ),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                    child: Text(
                      'Upload',
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: colors.foreground,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _OrganizationHomeCard extends StatelessWidget {
  const _OrganizationHomeCard({
    required this.org,
    required this.previews,
    required this.onTap,
  });

  final DashOrgEntry org;
  final List<_OrgPreviewLine> previews;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final countLabel = previews.isEmpty
        ? 'No active events'
        : '${previews.length} '
              '${previews.length == 1 ? 'active event' : 'active events'}';

    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            DashOrgBanner(
              organizationId: org.organizationId,
              title: org.name,
              roleLabel: org.roleDisplayLabel,
              isHead: org.isHead,
              trailingMeta: countLabel,
            ),
            if (previews.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: DashSpace.lg,
                  vertical: DashSpace.md,
                ),
                child: Text(
                  'No active events scheduled',
                  style: theme.textTheme.bodySmall,
                ),
              )
            else
              for (final line in previews.take(2))
                Container(
                  decoration: BoxDecoration(
                    border: Border(
                      top: BorderSide(color: scheme.outlineVariant),
                    ),
                  ),
                  padding: const EdgeInsets.symmetric(
                    horizontal: DashSpace.lg,
                    vertical: DashSpace.sm + 3,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          line.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                      const SizedBox(width: DashSpace.sm),
                      Text(
                        line.tag,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: line.assigned
                              ? scheme.primary
                              : scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
          ],
        ),
      ),
    );
  }
}
