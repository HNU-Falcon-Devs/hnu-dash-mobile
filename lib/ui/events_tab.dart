import 'package:flutter/material.dart';

import '../account_identity.dart';
import '../dash_theme.dart';
import '../entry_v2.dart';
import '../organization_reads.dart';
import '../scan_ingestion.dart';
import '../staff_workspace.dart';
import 'dash_components.dart';

/// Unified Events tab displaying direct Policy-2 assigned events, offline-ready
/// local preparations (independent of network discovery), and legacy Policy-1
/// assigned events when present.
class DashEventsTab extends StatelessWidget {
  const DashEventsTab({
    super.key,
    required this.supportsV2,
    required this.v2Events,
    required this.v2Preparations,
    required this.v2Loading,
    required this.v2LoadedOnce,
    required this.v2Error,
    required this.legacyEvents,
    required this.legacyBusy,
    required this.legacyLoadedOnce,
    required this.legacyError,
    required this.organizationNames,
    required this.selectedOrganizationId,
    required this.onSelectOrganization,
    required this.lastUpdated,
    required this.hasBlockingOnlinePending,
    required this.scanStoreReady,
    required this.scanStoreError,
    required this.scanBusy,
    required this.scanMessage,
    required this.onRefresh,
    required this.onGoToSync,
    required this.onOpenV2Event,
    required this.onOpenV2Preparation,
    required this.onOpenLegacyEvent,
    this.unassignedSummaries = const [],
    this.onOpenUnassignedSummary,
  });

  final bool supportsV2;
  final List<V2AssignedEvent> v2Events;
  final List<V2PreparationSummary> v2Preparations;
  final bool v2Loading;
  final bool v2LoadedOnce;
  final String? v2Error;

  final List<StaffEvent> legacyEvents;
  final bool legacyBusy;
  final bool legacyLoadedOnce;
  final String? legacyError;

  final Map<String, String> organizationNames;
  final String? selectedOrganizationId;
  final ValueChanged<String?> onSelectOrganization;
  final DateTime? lastUpdated;

  final bool hasBlockingOnlinePending;
  final bool scanStoreReady;
  final String? scanStoreError;
  final bool scanBusy;
  final String? scanMessage;

  final Future<void> Function() onRefresh;
  final VoidCallback onGoToSync;
  final void Function(V2AssignedEvent event) onOpenV2Event;
  final void Function(V2PreparationSummary prep, {bool autoResume})
  onOpenV2Preparation;
  final void Function(StaffEvent event) onOpenLegacyEvent;
  final List<OrganizationEventSummary> unassignedSummaries;
  final ValueChanged<OrganizationEventSummary>? onOpenUnassignedSummary;

  V2PreparationSummary? _findPrep(V2AssignedEvent event) {
    for (final p in v2Preparations) {
      if (p.saved.scope.eventId == event.eventId &&
          p.saved.scope.assignmentId == event.assignmentId) {
        return p;
      }
    }
    return null;
  }

  Widget _v2StatePill(String state) {
    return switch (state) {
      'OPEN' => const DashStatusPill(
        status: DashStatus.success,
        icon: Icons.radio_button_checked_rounded,
        label: 'Open',
      ),
      'SYNCING' => const DashStatusPill(
        status: DashStatus.info,
        icon: Icons.cloud_upload_outlined,
        label: 'Ready to upload',
      ),
      'FINALIZED' => const DashStatusPill(
        status: DashStatus.neutral,
        icon: Icons.verified_outlined,
        label: 'Finalized',
      ),
      _ => const DashStatusPill(
        status: DashStatus.neutral,
        icon: Icons.edit_calendar_outlined,
        label: 'Draft',
      ),
    };
  }

  Widget _legacyStatePill(String state) {
    return switch (state) {
      'OPEN' => const DashStatusPill(
        status: DashStatus.success,
        icon: Icons.radio_button_checked_rounded,
        label: 'Open',
      ),
      'CLOSED' => const DashStatusPill(
        status: DashStatus.neutral,
        icon: Icons.lock_outline_rounded,
        label: 'Closed',
      ),
      _ => DashStatusPill(
        status: DashStatus.neutral,
        icon: Icons.event_outlined,
        label: state,
      ),
    };
  }

  @override
  Widget build(BuildContext context) {
    final orgIds = <String>{
      for (final e in v2Events) e.organizationId,
      for (final p in v2Preparations) p.saved.scope.organizationId,
      for (final e in legacyEvents)
        if (e.organizationId != null) e.organizationId!,
      for (final s in unassignedSummaries) s.organizationId,
    }.toList();

    final filteredV2 = selectedOrganizationId == null
        ? v2Events
        : v2Events
              .where((e) => e.organizationId == selectedOrganizationId)
              .toList();

    final filteredLegacy = selectedOrganizationId == null
        ? legacyEvents
        : legacyEvents
              .where((e) => e.organizationId == selectedOrganizationId)
              .toList();

    final assignedEventIds = {
      for (final e in v2Events) e.eventId,
      for (final e in legacyEvents) e.id,
      for (final p in v2Preparations) p.saved.scope.eventId,
    };
    final filteredUnassigned = unassignedSummaries.where((s) {
      if (s.assigned || assignedEventIds.contains(s.eventId)) return false;
      if (selectedOrganizationId != null &&
          s.organizationId != selectedOrganizationId) {
        return false;
      }
      return true;
    }).toList();

    // Event-wide terminal state closes capture for every saved preparation of
    // that event, including preparations retained from previous assignments.
    final terminalEventIds = {
      for (final e in v2Events)
        if (e.terminal) e.eventId,
    };

    // Local preparations not matched in currently visible discovered events
    // (critical when offline or when discovery fails/lags).
    final discoveredKeys = {
      for (final e in filteredV2) '${e.eventId}|${e.assignmentId}',
    };
    final standaloneLocalPreps = v2Preparations.where((p) {
      final key = '${p.saved.scope.eventId}|${p.saved.scope.assignmentId}';
      if (discoveredKeys.contains(key)) return false;
      if (selectedOrganizationId != null &&
          p.saved.scope.organizationId != selectedOrganizationId) {
        return false;
      }
      final canCapture =
          p.saved.canCapture &&
          !terminalEventIds.contains(p.saved.scope.eventId);
      return canCapture || p.counts.unresolved > 0;
    }).toList();

    final showInitialV2Skeleton =
        supportsV2 && v2Loading && !v2LoadedOnce && v2Events.isEmpty;
    final showInitialLegacySkeleton =
        !supportsV2 && legacyBusy && !legacyLoadedOnce && legacyEvents.isEmpty;

    final trailingMeta = lastUpdated != null
        ? 'Updated ${manilaShortClock(lastUpdated!)}'
        : 'Asia/Manila (PHT)';

    final canInteractV2 = scanStoreReady && !scanBusy;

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
              action: SizedBox.shrink(key: const Key('scan-store-error')),
            ),
            const SizedBox(height: DashSpace.md),
          ],
          if (hasBlockingOnlinePending) ...[
            DashNotice(
              status: DashStatus.warning,
              icon: Icons.pending_actions_rounded,
              title: 'Pending scan needs retry',
              message:
                  'Retry your pending scan in Uploads before scanning another '
                  'student.',
              action: OutlinedButton.icon(
                onPressed: onGoToSync,
                icon: const Icon(Icons.cloud_upload_outlined, size: 18),
                label: const Text('Go to Uploads'),
              ),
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
                action: SizedBox.shrink(key: const Key('scan-result-message')),
              ),
            ),
            const SizedBox(height: DashSpace.md),
          ],

          // Organization filter chips when user spans multiple organizations.
          if (orgIds.length > 1) ...[
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  Padding(
                    padding: const EdgeInsets.only(right: DashSpace.sm),
                    child: ChoiceChip(
                      label: Text(
                        'All (${v2Events.length + legacyEvents.length})',
                      ),
                      selected: selectedOrganizationId == null,
                      onSelected: (_) => onSelectOrganization(null),
                    ),
                  ),
                  for (final orgId in orgIds)
                    Padding(
                      padding: const EdgeInsets.only(right: DashSpace.sm),
                      child: ChoiceChip(
                        label: Text(
                          organizationLabel(orgId, organizationNames),
                        ),
                        selected: selectedOrganizationId == orgId,
                        onSelected: (_) => onSelectOrganization(
                          selectedOrganizationId == orgId ? null : orgId,
                        ),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: DashSpace.md),
          ],

          // Offline / discovery error banner when local preparations or
          // previously loaded events remain available on screen.
          if (supportsV2 &&
              v2Error != null &&
              (standaloneLocalPreps.isNotEmpty ||
                  filteredV2.isNotEmpty ||
                  filteredLegacy.isNotEmpty)) ...[
            DashNotice(
              status: DashStatus.warning,
              icon: Icons.wifi_off_rounded,
              title: 'You\'re offline',
              message:
                  standaloneLocalPreps.any(
                        (p) =>
                            p.saved.canCapture &&
                            !terminalEventIds.contains(p.saved.scope.eventId),
                      ) ||
                      filteredV2.any(
                        (e) =>
                            !e.terminal &&
                            _findPrep(e)?.saved.canCapture == true,
                      )
                  ? 'Couldn\'t refresh your events. Events already saved for '
                        'offline scanning are still available.'
                  : 'Couldn\'t refresh your events. Connect to the internet '
                        'and try again.',
              action: OutlinedButton.icon(
                onPressed: v2Loading ? null : () => onRefresh(),
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: const Text('Try again'),
              ),
            ),
            const SizedBox(height: DashSpace.md),
          ],

          // Saved local preparations available independently of discovery.
          if (supportsV2 && standaloneLocalPreps.isNotEmpty) ...[
            DashSectionHeader(
              title:
                  standaloneLocalPreps.any(
                    (p) =>
                        p.saved.canCapture &&
                        !terminalEventIds.contains(p.saved.scope.eventId),
                  )
                  ? 'Ready offline on this device'
                  : 'Saved on this device',
            ),
            const SizedBox(height: DashSpace.sm),
            for (final prep in standaloneLocalPreps)
              Padding(
                padding: const EdgeInsets.only(bottom: DashSpace.md),
                child: _buildLocalPrepCard(
                  context,
                  prep,
                  canInteractV2,
                  terminalClosed: terminalEventIds.contains(
                    prep.saved.scope.eventId,
                  ),
                ),
              ),
          ],

          // Primary Assigned Events header (omitted when offline with only
          // local preparations available so no empty section heading lingers).
          if (!(supportsV2 &&
              v2Error != null &&
              standaloneLocalPreps.isNotEmpty &&
              filteredV2.isEmpty &&
              filteredLegacy.isEmpty &&
              !showInitialV2Skeleton)) ...[
            DashSectionHeader(title: 'Assigned events', trailing: trailingMeta),
            const SizedBox(height: DashSpace.sm),
          ],

          if (showInitialV2Skeleton || showInitialLegacySkeleton) ...[
            const DashSkeletonCard(),
            const SizedBox(height: DashSpace.md),
            const DashSkeletonCard(),
          ] else ...[
            if (supportsV2 &&
                v2Error != null &&
                standaloneLocalPreps.isEmpty &&
                filteredV2.isEmpty &&
                filteredLegacy.isEmpty) ...[
              DashStateCard(
                icon: Icons.cloud_off_rounded,
                status: DashStatus.error,
                title: 'Couldn\'t load events',
                message: v2Error!,
                action: FilledButton.icon(
                  onPressed: v2Loading ? null : () => onRefresh(),
                  icon: const Icon(Icons.refresh_rounded),
                  label: const Text('Try again'),
                ),
              ),
              const SizedBox(height: DashSpace.md),
            ],
            if (!supportsV2 && legacyError != null) ...[
              DashStateCard(
                icon: Icons.cloud_off_rounded,
                status: DashStatus.error,
                title: 'Couldn\'t load events',
                message: legacyError!,
                messageKey: const Key('workspace-error'),
                action: FilledButton.icon(
                  onPressed: legacyBusy ? null : () => onRefresh(),
                  icon: const Icon(Icons.refresh_rounded),
                  label: const Text('Try again'),
                ),
              ),
              const SizedBox(height: DashSpace.md),
            ],

            // Policy-2 assigned events (direct first-class cards).
            for (final event in filteredV2)
              Padding(
                padding: const EdgeInsets.only(bottom: DashSpace.md),
                child: _buildV2EventCard(
                  context,
                  event,
                  _findPrep(event),
                  canInteractV2,
                ),
              ),

            // Policy-1 assigned events (shown directly if Policy-1-only, or
            // cleanly labeled if alongside Policy-2).
            if (filteredLegacy.isNotEmpty) ...[
              if (supportsV2 && filteredV2.isNotEmpty) ...[
                const SizedBox(height: DashSpace.sm),
                const DashSectionHeader(title: 'Legacy assigned events'),
                const SizedBox(height: DashSpace.sm),
              ],
              for (final event in filteredLegacy)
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
                    primaryPill: _legacyStatePill(event.state),
                    secondaryPill: event.offlineEnabled
                        ? const DashStatusPill(
                            status: DashStatus.info,
                            icon: Icons.offline_pin_outlined,
                            label: 'Offline capable',
                          )
                        : null,
                    onTap: scanBusy ? null : () => onOpenLegacyEvent(event),
                    primaryAction: OutlinedButton(
                      onPressed: scanBusy
                          ? null
                          : () => onOpenLegacyEvent(event),
                      child: const Text('Open event'),
                    ),
                  ),
                ),
            ],

            // Read-only unassigned organization summaries (D01).
            if (filteredUnassigned.isNotEmpty) ...[
              const SizedBox(height: DashSpace.sm),
              const DashSectionHeader(
                title: 'Organization events',
                trailing: 'Read-only',
              ),
              const SizedBox(height: DashSpace.sm),
              for (final summary in filteredUnassigned)
                Padding(
                  padding: const EdgeInsets.only(bottom: DashSpace.md),
                  child: DashEventCard(
                    title: summary.title,
                    organization: organizationLabel(
                      summary.organizationId,
                      organizationNames,
                    ),
                    schedule: manilaWindow(summary.startsAt, summary.endsAt),
                    primaryPill: _v2StatePill(summary.state),
                    secondaryPill: const DashStatusPill(
                      status: DashStatus.neutral,
                      icon: Icons.visibility_outlined,
                      label: 'Not assigned · View only',
                    ),
                    onTap: scanBusy || onOpenUnassignedSummary == null
                        ? null
                        : () => onOpenUnassignedSummary!(summary),
                  ),
                ),
            ],

            // Empty states
            if (supportsV2 &&
                v2LoadedOnce &&
                v2Error == null &&
                filteredV2.isEmpty &&
                filteredLegacy.isEmpty &&
                standaloneLocalPreps.isEmpty &&
                filteredUnassigned.isEmpty)
              DashStateCard(
                icon: Icons.event_available_outlined,
                useBrandIcon: true,
                title: 'No assigned events yet',
                message: selectedOrganizationId == null
                    ? 'Ask your organization Head to assign you, then pull to '
                          'refresh.'
                    : 'No events are assigned to you in this organization.',
                action: selectedOrganizationId != null
                    ? OutlinedButton(
                        onPressed: () => onSelectOrganization(null),
                        child: const Text('Show all organizations'),
                      )
                    : OutlinedButton.icon(
                        onPressed: v2Loading ? null : () => onRefresh(),
                        icon: const Icon(Icons.refresh_rounded, size: 18),
                        label: const Text('Refresh'),
                      ),
              ),

            if (!supportsV2 &&
                !legacyBusy &&
                legacyError == null &&
                filteredLegacy.isEmpty)
              DashStateCard(
                icon: Icons.event_available_outlined,
                useBrandIcon: true,
                title: 'No assigned events yet',
                message:
                    'No events are assigned to you. Ask your organizer to '
                    'check your assignment.',
                action: OutlinedButton.icon(
                  onPressed: () => onRefresh(),
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: const Text('Refresh'),
                ),
              ),
          ],
        ],
      ),
    );
  }

  Widget _buildLocalPrepCard(
    BuildContext context,
    V2PreparationSummary prep,
    bool enabled, {
    bool terminalClosed = false,
  }) {
    final title = prep.saved.preparation.receipt['event_title'] as String;
    final orgName = organizationLabel(
      prep.saved.scope.organizationId,
      organizationNames,
    );
    final queued = prep.counts.queued;
    final blocked = prep.counts.blocked;
    final canScan = prep.saved.canCapture && !terminalClosed;

    return DashEventCard(
      title: title,
      organization: orgName,
      schedule: canScan
          ? 'Saved on this device · Ready for offline scanning'
          : 'Scanning closed · Saved scans kept on this device',
      highlighted: canScan,
      primaryPill: canScan
          ? const DashStatusPill(
              status: DashStatus.success,
              icon: Icons.offline_pin_outlined,
              label: 'Ready offline',
            )
          : blocked > 0
          ? const DashStatusPill(
              status: DashStatus.error,
              icon: Icons.gpp_bad_outlined,
              label: 'Needs help',
            )
          : const DashStatusPill(
              status: DashStatus.neutral,
              icon: Icons.lock_outline_rounded,
              label: 'Scanning closed',
            ),
      secondaryPill: queued > 0
          ? DashStatusPill(
              status: DashStatus.info,
              useBrand: true,
              icon: Icons.inventory_2_outlined,
              label: '$queued saved',
            )
          : null,
      onTap: enabled ? () => onOpenV2Preparation(prep) : null,
      primaryAction: canScan
          ? FilledButton.icon(
              onPressed: enabled
                  ? () => onOpenV2Preparation(prep, autoResume: true)
                  : null,
              icon: const Icon(Icons.qr_code_scanner_rounded, size: 18),
              label: const Text('Continue scanning'),
            )
          : OutlinedButton.icon(
              onPressed: enabled ? () => onOpenV2Preparation(prep) : null,
              icon: const Icon(Icons.cloud_upload_outlined, size: 18),
              label: const Text('Check & upload'),
            ),
    );
  }

  Widget _buildV2EventCard(
    BuildContext context,
    V2AssignedEvent event,
    V2PreparationSummary? prep,
    bool enabled,
  ) {
    final orgName = organizationLabel(event.organizationId, organizationNames);
    final schedule = manilaWindow(event.starts, event.ends);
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
      primaryPill = _v2StatePill('FINALIZED');
      if (prep?.saved.disposition == 'completed') {
        secondaryPill = const DashStatusPill(
          status: DashStatus.success,
          icon: Icons.task_alt_rounded,
          label: 'Completed',
        );
      }
      primaryAction = OutlinedButton(
        onPressed: enabled ? () => onOpenV2Event(event) : null,
        child: const Text('View details'),
      );
    } else if (isSyncing) {
      primaryPill = _v2StatePill('SYNCING');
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
                  ? onOpenV2Preparation(prep)
                  : onOpenV2Event(event)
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
      if (queued > 0) {
        secondaryPill = DashStatusPill(
          status: DashStatus.info,
          useBrand: true,
          icon: Icons.inventory_2_outlined,
          label: '$queued saved',
        );
      } else {
        secondaryPill = _v2StatePill(event.state);
      }
      primaryAction = FilledButton.icon(
        onPressed: enabled
            ? () => onOpenV2Preparation(prep, autoResume: true)
            : null,
        icon: const Icon(Icons.qr_code_scanner_rounded, size: 18),
        label: Text(queued > 0 ? 'Continue scanning' : 'Start scanning'),
      );
      secondaryAction = OutlinedButton(
        onPressed: enabled ? () => onOpenV2Preparation(prep) : null,
        child: const Text('Details'),
      );
    } else if (event.canPrepare) {
      primaryPill = const DashStatusPill(
        status: DashStatus.warning,
        icon: Icons.download_for_offline_outlined,
        label: 'Not saved yet',
      );
      secondaryPill = _v2StatePill(event.state);
      primaryAction = FilledButton.tonalIcon(
        style: dashTonalButtonStyle(Theme.of(context).colorScheme),
        onPressed: enabled ? () => onOpenV2Event(event) : null,
        icon: const Icon(Icons.download_for_offline_outlined, size: 18),
        label: const Text('Save for offline'),
      );
      secondaryAction = OutlinedButton(
        onPressed: enabled ? () => onOpenV2Event(event) : null,
        child: const Text('Details'),
      );
    } else {
      primaryPill = _v2StatePill(event.state);
      if (event.preparationExists && prep == null) {
        secondaryPill = const DashStatusPill(
          status: DashStatus.warning,
          icon: Icons.help_outline_rounded,
          label: 'Saved on another device',
        );
      }
      primaryAction = OutlinedButton(
        onPressed: enabled ? () => onOpenV2Event(event) : null,
        child: const Text('View details'),
      );
    }

    return DashEventCard(
      title: event.title,
      organization: orgName,
      schedule: schedule,
      primaryPill: primaryPill,
      secondaryPill: secondaryPill,
      highlighted: isReadyLocal,
      onTap: enabled
          ? () =>
                prep != null ? onOpenV2Preparation(prep) : onOpenV2Event(event)
          : null,
      primaryAction: primaryAction,
      secondaryAction: secondaryAction,
    );
  }
}
