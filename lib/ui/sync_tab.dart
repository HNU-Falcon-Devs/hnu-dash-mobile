import 'package:flutter/material.dart';

import '../account_identity.dart';
import '../dash_theme.dart';
import '../development_scan_policy.dart';
import '../offline_capture.dart';
import '../offline_completion.dart';
import '../scan_ingestion.dart';
import '../secure_attendance_store.dart';
import '../student_qr_scanner.dart';
import 'dash_components.dart';

/// Dedicated Sync & Recovery workspace surfacing all Policy-2 preparations AND
/// all unresolved or recent legacy Policy-1 online/offline evidence clearly.
class DashSyncTab extends StatelessWidget {
  const DashSyncTab({
    super.key,
    required this.scanGatewayAvailable,
    required this.scanStoreReady,
    required this.scanStoreError,
    required this.scanBusy,
    required this.scanMessage,
    required this.supportsV2,
    required this.v2Preparations,
    this.terminalEventIds = const {},
    required this.installationUnresolved,
    required this.organizationNames,
    required this.onOpenV2Preparation,
    required this.onOpenV2Workspace,
    // Legacy Policy-1 offline & online state
    required this.supportsLegacyOffline,
    required this.offlineMode,
    required this.offlinePreparation,
    required this.offlineCheckpoint,
    required this.offlineCounts,
    required this.offlineRecords,
    required this.offlineOffset,
    required this.offlineTotal,
    required this.offlineSyncGroups,
    required this.syncPreparationId,
    required this.preparations,
    required this.preparationOffset,
    required this.statusPreparationId,
    required this.selectedPreparation,
    required this.preparationStatus,
    required this.canCaptureOffline,
    required this.mayComplete,
    required this.hasUnresolvedScans,
    required this.scanRecords,
    required this.busy,
    required this.onEnterOffline,
    required this.onExitOffline,
    required this.onSelectOfflineCheckpoint,
    required this.onStartOfflineCapture,
    required this.onSelectSyncPreparation,
    required this.onSyncOffline,
    required this.onReloadLocalEvidence,
    required this.onSelectStatusPreparation,
    required this.onPagePreparations,
    required this.onCheckPreparationStatus,
    required this.onCompleteSelectedPreparation,
    required this.onPageOfflineRecords,
    required this.onRetryOnlineScan,
  });

  final bool scanGatewayAvailable;
  final bool scanStoreReady;
  final String? scanStoreError;
  final bool scanBusy;
  final String? scanMessage;

  final bool supportsV2;
  final List<V2PreparationSummary> v2Preparations;
  final Set<String> terminalEventIds;
  final int installationUnresolved;
  final Map<String, String> organizationNames;
  final void Function(V2PreparationSummary prep, {bool autoResume})
  onOpenV2Preparation;
  final VoidCallback onOpenV2Workspace;

  final bool supportsLegacyOffline;
  final bool offlineMode;
  final OfflinePreparation? offlinePreparation;
  final OfflineCheckpoint? offlineCheckpoint;
  final OfflineQueueCounts offlineCounts;
  final List<OfflineClaim> offlineRecords;
  final int offlineOffset;
  final int offlineTotal;
  final List<OfflineSyncGroup> offlineSyncGroups;
  final String? syncPreparationId;
  final List<OfflinePreparationSummary> preparations;
  final int preparationOffset;
  final String? statusPreparationId;
  final OfflinePreparationSummary? selectedPreparation;
  final OfflinePreparationStatus? preparationStatus;
  final bool canCaptureOffline;
  final bool mayComplete;
  final bool hasUnresolvedScans;
  final List<ScanRecord> scanRecords;
  final bool busy;

  final VoidCallback onEnterOffline;
  final VoidCallback onExitOffline;
  final ValueChanged<OfflineCheckpoint> onSelectOfflineCheckpoint;
  final VoidCallback onStartOfflineCapture;
  final ValueChanged<String?> onSelectSyncPreparation;
  final VoidCallback onSyncOffline;
  final Future<void> Function() onReloadLocalEvidence;
  final ValueChanged<String?> onSelectStatusPreparation;
  final ValueChanged<int> onPagePreparations;
  final VoidCallback onCheckPreparationStatus;
  final VoidCallback onCompleteSelectedPreparation;
  final ValueChanged<int> onPageOfflineRecords;
  final ValueChanged<ScanRecord> onRetryOnlineScan;

  Widget _v2PrepCard(BuildContext context, V2PreparationSummary item) {
    final theme = Theme.of(context);
    final saved = item.saved;
    final counts = item.counts;
    final title = saved.preparation.receipt['event_title'] as String;
    final orgName = organizationLabel(
      saved.scope.organizationId,
      organizationNames,
    );
    final canTap = scanStoreReady && !scanBusy && !offlineMode;
    final canCapture =
        saved.canCapture && !terminalEventIds.contains(saved.scope.eventId);

    final statusPill = saved.disposition == 'completed'
        ? const DashStatusPill(
            status: DashStatus.success,
            icon: Icons.task_alt_rounded,
            label: 'Completed',
          )
        : counts.blocked > 0
        ? const DashStatusPill(
            status: DashStatus.error,
            icon: Icons.gpp_bad_outlined,
            label: 'Needs help',
          )
        : counts.attempted > 0
        ? const DashStatusPill(
            status: DashStatus.warning,
            icon: Icons.sync_problem_rounded,
            label: 'Upload interrupted',
          )
        : canCapture
        ? const DashStatusPill(
            status: DashStatus.success,
            icon: Icons.offline_pin_outlined,
            label: 'Ready offline',
          )
        : const DashStatusPill(
            status: DashStatus.info,
            icon: Icons.cloud_upload_outlined,
            label: 'Check status',
          );

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(DashSpace.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              spacing: DashSpace.sm,
              runSpacing: DashSpace.xs,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                statusPill,
                if (counts.unresolved > 0)
                  DashStatusPill(
                    status: DashStatus.warning,
                    icon: Icons.pending_outlined,
                    label: '${counts.unresolved} waiting',
                  ),
              ],
            ),
            const SizedBox(height: DashSpace.md - 2),
            Text(
              title,
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
              softWrap: true,
            ),
            const SizedBox(height: DashSpace.xs),
            Text(orgName, style: theme.textTheme.bodySmall, softWrap: true),
            const SizedBox(height: DashSpace.md),
            DashMetricStrip(
              items: [
                DashMetricItem(
                  label: 'Waiting',
                  count: counts.queued,
                  status: DashStatus.warning,
                ),
                DashMetricItem(
                  label: 'Needs retry',
                  count: counts.attempted,
                  status: DashStatus.warning,
                ),
                DashMetricItem(
                  label: 'Uploaded',
                  count: counts.submitted,
                  status: DashStatus.success,
                ),
                DashMetricItem(
                  label: 'Needs help',
                  count: counts.blocked,
                  status: DashStatus.error,
                ),
              ],
            ),
            const SizedBox(height: DashSpace.md),
            LayoutBuilder(
              builder: (context, constraints) {
                final scale = MediaQuery.textScalerOf(context).scale(14);
                final stack = constraints.maxWidth < 310 || scale >= 19;
                final primary = FilledButton.icon(
                  onPressed: canTap ? () => onOpenV2Preparation(item) : null,
                  icon: const Icon(Icons.cloud_upload_outlined, size: 18),
                  label: Text(
                    counts.attempted > 0 ? 'Retry uploads' : 'Check & upload',
                  ),
                );
                final resume = canCapture
                    ? OutlinedButton.icon(
                        onPressed: canTap
                            ? () => onOpenV2Preparation(item, autoResume: true)
                            : null,
                        icon: const Icon(
                          Icons.qr_code_scanner_rounded,
                          size: 18,
                        ),
                        label: const Text('Scan'),
                      )
                    : null;
                if (resume == null) return primary;
                if (stack) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      primary,
                      const SizedBox(height: DashSpace.sm),
                      resume,
                    ],
                  );
                }
                return Row(
                  children: [
                    Expanded(child: primary),
                    const SizedBox(width: DashSpace.sm),
                    resume,
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _onlineScanCard(BuildContext context, ScanRecord record) {
    final theme = Theme.of(context);
    final receipt = record.receivedAt;
    final (status, icon, label) = switch (record.status) {
      ScanStatus.pending => (
        DashStatus.warning,
        Icons.pending_actions_rounded,
        'Waiting to retry',
      ),
      ScanStatus.accepted => (
        DashStatus.success,
        Icons.check_circle_outline_rounded,
        'Uploaded',
      ),
      ScanStatus.rejected => (
        DashStatus.error,
        Icons.cancel_outlined,
        'Not accepted',
      ),
      ScanStatus.duplicate => (
        DashStatus.info,
        Icons.content_copy_rounded,
        'Already scanned',
      ),
      ScanStatus.blocked => (
        DashStatus.error,
        Icons.gpp_bad_outlined,
        'Needs help',
      ),
      ScanStatus.legacy => (
        DashStatus.neutral,
        Icons.archive_outlined,
        'Older saved scan',
      ),
    };

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(DashSpace.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: DashSpace.sm,
              runSpacing: DashSpace.xs,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                DashStatusPill(status: status, icon: icon, label: label),
                Text(
                  maskStudentId(record.studentId),
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
            const SizedBox(height: DashSpace.sm),
            if (record.status == ScanStatus.blocked) ...[
              Text(
                'This scan couldn\'t be uploaded. It\'s kept on this device — '
                'contact your organization Head or support.',
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(height: DashSpace.sm),
              DashTechnicalDisclosure(
                rows: [
                  (label: 'Scan ID', value: record.scanId, copyable: true),
                ],
              ),
            ] else if (record.status == ScanStatus.legacy)
              Text(
                'Older saved scan from before account sign-in. Kept on this '
                'device and cannot be uploaded.',
                style: theme.textTheme.bodySmall,
              )
            else if (receipt == null)
              Text(
                offlineMode
                    ? 'Not uploaded yet. Exit offline scanning and connect to '
                          'the internet to retry.'
                    : 'Not uploaded yet. Tap Retry upload below to try sending '
                          'it again.',
                style: theme.textTheme.bodySmall,
              )
            else
              Text(
                'Uploaded: ${manilaTime(DateTime.parse(receipt))}'
                '${record.status == ScanStatus.accepted ? ' · Waiting for Head to finalize' : ''}'
                '${record.replayed == true ? '\nEarlier upload confirmed' : ''}',
                style: theme.textTheme.bodySmall?.copyWith(
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            if (record.status == ScanStatus.pending) ...[
              const SizedBox(height: DashSpace.md),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: scanBusy || offlineMode
                      ? null
                      : () => onRetryOnlineScan(record),
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: const Text('Retry upload'),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _legacyOfflineRecordCard(BuildContext context, OfflineClaim claim) {
    final theme = Theme.of(context);
    final received = claim.receivedAt;
    final (status, icon, label) = switch (claim.status) {
      OfflineClaimStatus.queued => (
        DashStatus.warning,
        Icons.offline_pin_outlined,
        'Waiting to upload',
      ),
      OfflineClaimStatus.submitted => (
        DashStatus.info,
        Icons.cloud_done_outlined,
        'Uploaded',
      ),
      OfflineClaimStatus.blocked => (
        DashStatus.error,
        Icons.gpp_bad_outlined,
        'Needs help',
      ),
    };
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(DashSpace.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: DashSpace.sm,
              runSpacing: DashSpace.xs,
              alignment: WrapAlignment.spaceBetween,
              children: [
                DashStatusPill(status: status, icon: icon, label: label),
                Text(
                  maskStudentId(claim.studentId),
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
            const SizedBox(height: DashSpace.sm),
            Text(
              'Scanned: ${manilaTime(claim.claimedAt)} (device time)'
              '${received == null ? '' : '\nUploaded: ${manilaTime(received)}'}',
              style: theme.textTheme.bodySmall?.copyWith(
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            if (claim.status == OfflineClaimStatus.blocked) ...[
              const SizedBox(height: DashSpace.sm),
              DashTechnicalDisclosure(
                rows: [
                  (label: 'Capture ID', value: claim.id, copyable: true),
                  (
                    label: 'Preparation ID',
                    value: claim.preparationId,
                    copyable: true,
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final hasLegacyOfflineActivity =
        supportsLegacyOffline &&
        (offlineMode ||
            offlinePreparation != null ||
            offlineTotal > 0 ||
            offlineSyncGroups.isNotEmpty ||
            preparations.isNotEmpty);
    final showLegacyOfflineSection =
        scanStoreReady &&
        supportsLegacyOffline &&
        (hasLegacyOfflineActivity || !supportsV2);

    final isCompletelyEmpty =
        scanGatewayAvailable &&
        scanStoreReady &&
        v2Preparations.isEmpty &&
        !hasLegacyOfflineActivity &&
        scanRecords.isEmpty;

    return RefreshIndicator(
      onRefresh: () async {
        if (!scanBusy) {
          await onReloadLocalEvidence();
        }
      },
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(
          DashSpace.lg,
          DashSpace.md,
          DashSpace.lg,
          DashSpace.xxl + MediaQuery.paddingOf(context).bottom,
        ),
        children: [
          if (!scanGatewayAvailable) ...[
            const DashStateCard(
              icon: Icons.lock_outline_rounded,
              title: 'Uploads unavailable',
              message: 'Offline storage isn\'t available in this app setup.',
            ),
          ] else ...[
            if (scanStoreError != null) ...[
              DashNotice(
                status: DashStatus.error,
                icon: Icons.error_outline_rounded,
                title: 'Device storage unavailable',
                message: scanStoreError!,
                messageKey: const Key('scan-store-error'),
              ),
              const SizedBox(height: DashSpace.md),
            ],
            if (!scanStoreReady && scanStoreError == null) ...[
              Semantics(
                container: true,
                liveRegion: true,
                label: 'Loading your saved scans',
                child: const DashSkeletonCard(),
              ),
              const SizedBox(height: DashSpace.md),
            ],
            if (scanMessage != null) ...[
              Semantics(
                liveRegion: true,
                child: DashNotice(
                  status: DashStatus.info,
                  icon: Icons.info_outline_rounded,
                  title: 'Upload status',
                  message: scanMessage!,
                  messageKey: const Key('scan-result-message'),
                ),
              ),
              const SizedBox(height: DashSpace.md),
            ],

            // Unresolved legacy online pending warning (always surfaced first!).
            if (hasUnresolvedScans) ...[
              DashNotice(
                status: DashStatus.warning,
                icon: Icons.pending_actions_rounded,
                title: 'Pending scan needs attention',
                message: offlineMode
                    ? 'Exit offline scanning and connect to the internet to '
                          'retry your pending scan.'
                    : scanRecords.any((r) => r.status == ScanStatus.pending)
                    ? 'Retry your pending scan below before scanning another '
                          'student.'
                    : 'A saved scan needs attention before scanning another '
                          'student. Refresh saved scans or contact your '
                          'organization Head.',
              ),
              const SizedBox(height: DashSpace.md),
            ],

            // Policy-2 saved preparations (primary sync workflow).
            if (supportsV2 && v2Preparations.isNotEmpty) ...[
              const DashSectionHeader(
                title: 'Saved for offline',
                trailing: 'On this device',
              ),
              const SizedBox(height: DashSpace.sm),
              for (final item in v2Preparations)
                Padding(
                  padding: const EdgeInsets.only(bottom: DashSpace.md),
                  child: _v2PrepCard(context, item),
                ),
            ],

            // Legacy Policy-1 offline queue & accounting (always visible when
            // active or unresolved so no legacy evidence is ever hidden!).
            if (showLegacyOfflineSection) ...[
              if (supportsV2 && v2Preparations.isNotEmpty)
                const SizedBox(height: DashSpace.md),
              const DashSectionHeader(title: 'Older offline scans'),
              const SizedBox(height: DashSpace.sm),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(DashSpace.lg),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Semantics(
                        liveRegion: true,
                        label:
                            'Waiting to upload: ${offlineCounts.queued}, '
                            'Uploaded: ${offlineCounts.submitted}, '
                            'Needs help: ${offlineCounts.blocked}',
                        child: DashMetricStrip(
                          key: const Key('offline-queue-counts'),
                          items: [
                            DashMetricItem(
                              label: 'Waiting',
                              count: offlineCounts.queued,
                              status: DashStatus.warning,
                            ),
                            DashMetricItem(
                              label: 'Uploaded',
                              count: offlineCounts.submitted,
                              status: DashStatus.success,
                            ),
                            DashMetricItem(
                              label: 'Needs help',
                              count: offlineCounts.blocked,
                              status: DashStatus.error,
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: DashSpace.sm),
                      Text(
                        'Waiting scans stay on this device until you upload '
                        'them. Your organization Head will review and finalize '
                        'attendance.',
                        style: theme.textTheme.bodySmall,
                      ),
                      if (offlinePreparation != null && !offlineMode) ...[
                        const SizedBox(height: DashSpace.md),
                        const Divider(),
                        const SizedBox(height: DashSpace.md),
                        Text(
                          'Saved for offline: ${offlinePreparation!.title}',
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: DashSpace.xs),
                        Text(
                          'Connect to the internet to check event status before '
                          'starting offline scanning.',
                          style: theme.textTheme.bodySmall,
                        ),
                        const SizedBox(height: DashSpace.md),
                        FilledButton.tonalIcon(
                          style: dashTonalButtonStyle(theme.colorScheme),
                          onPressed: scanBusy || busy || hasUnresolvedScans
                              ? null
                              : onEnterOffline,
                          icon: const Icon(
                            Icons.offline_pin_outlined,
                            size: 18,
                          ),
                          label: const Text('Start offline scanning'),
                        ),
                      ],
                      if (offlineMode && offlinePreparation != null) ...[
                        const SizedBox(height: DashSpace.md),
                        DashNotice(
                          status: DashStatus.warning,
                          icon: Icons.wifi_off_rounded,
                          title:
                              'Offline scanning — ${offlinePreparation!.title}',
                          message:
                              'Available until '
                              '${manilaTime(offlinePreparation!.expires)}. '
                              'Scans save on this device until you upload them.',
                        ),
                        const SizedBox(height: DashSpace.md),
                        for (final cp in offlinePreparation!.checkpoints)
                          Padding(
                            padding: const EdgeInsets.only(
                              bottom: DashSpace.sm,
                            ),
                            child: DashCheckpointCard(
                              label: cp.label,
                              direction: cp.direction,
                              windowLabel: manilaWindow(cp.opens, cp.closes),
                              selected: offlineCheckpoint?.id == cp.id,
                              onTap: scanBusy
                                  ? null
                                  : () => onSelectOfflineCheckpoint(cp),
                            ),
                          ),
                        if (offlineCheckpoint != null &&
                            !canCaptureOffline) ...[
                          const SizedBox(height: DashSpace.xs),
                          Text(
                            'Scanning isn\'t available for this checkpoint right '
                            'now.',
                            style: theme.textTheme.bodySmall,
                          ),
                        ],
                        const SizedBox(height: DashSpace.md),
                        FilledButton.icon(
                          onPressed: canCaptureOffline
                              ? onStartOfflineCapture
                              : null,
                          icon: const Icon(Icons.qr_code_scanner_rounded),
                          label: const Text(
                            closedAlpha
                                ? 'Scan HNU ID offline'
                                : 'Scan test ID offline',
                          ),
                        ),
                        const SizedBox(height: DashSpace.sm),
                        OutlinedButton(
                          onPressed: onExitOffline,
                          child: const Text('Exit offline scanning'),
                        ),
                      ],
                      if (offlineSyncGroups.isNotEmpty) ...[
                        const SizedBox(height: DashSpace.md),
                        const Divider(),
                        const SizedBox(height: DashSpace.md),
                        Text(
                          'Choose an event to upload its saved scans.',
                          style: theme.textTheme.bodySmall,
                        ),
                        const SizedBox(height: DashSpace.sm),
                        DropdownButton<String>(
                          key: const Key('offline-sync-preparation'),
                          isExpanded: true,
                          dropdownColor: theme.colorScheme.surface,
                          iconEnabledColor: theme.colorScheme.onSurfaceVariant,
                          value: syncPreparationId,
                          hint: const Text('Choose an event to upload'),
                          items: [
                            for (final group in offlineSyncGroups)
                              DropdownMenuItem(
                                value: group.id,
                                child: Text(
                                  '${group.title} · ${group.queued} waiting',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                          ],
                          onChanged: scanBusy ? null : onSelectSyncPreparation,
                        ),
                        const SizedBox(height: DashSpace.sm),
                      ],
                      if (!offlineMode) ...[
                        const SizedBox(height: DashSpace.sm),
                        OutlinedButton.icon(
                          onPressed: scanBusy || syncPreparationId == null
                              ? null
                              : onSyncOffline,
                          icon: const Icon(
                            Icons.cloud_upload_outlined,
                            size: 18,
                          ),
                          label: const Text('Upload saved scans'),
                        ),
                        const SizedBox(height: DashSpace.xs),
                        TextButton.icon(
                          onPressed: scanBusy ? null : onReloadLocalEvidence,
                          icon: const Icon(Icons.refresh_rounded, size: 18),
                          label: const Text('Refresh saved scans'),
                        ),
                      ],
                      if (preparations.isNotEmpty) ...[
                        const SizedBox(height: DashSpace.md),
                        const Divider(),
                        const SizedBox(height: DashSpace.md),
                        Text(
                          'Finish an older offline event',
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: DashSpace.sm),
                        DropdownButton<String>(
                          key: const Key('offline-status-preparation'),
                          isExpanded: true,
                          dropdownColor: theme.colorScheme.surface,
                          iconEnabledColor: theme.colorScheme.onSurfaceVariant,
                          value: statusPreparationId,
                          hint: const Text('Choose an event'),
                          items: [
                            for (final item in preparations)
                              DropdownMenuItem(
                                value: item.preparation.id,
                                child: Text(
                                  item.preparation.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                          ],
                          onChanged: scanBusy
                              ? null
                              : onSelectStatusPreparation,
                        ),
                        Wrap(
                          spacing: DashSpace.sm,
                          children: [
                            Semantics(
                              button: true,
                              label: 'Newer offline events',
                              child: TextButton(
                                onPressed: scanBusy || preparationOffset == 0
                                    ? null
                                    : () => onPagePreparations(
                                        preparationOffset - 10,
                                      ),
                                child: const Text('Previous'),
                              ),
                            ),
                            Semantics(
                              button: true,
                              label: 'Older offline events',
                              child: TextButton(
                                onPressed: scanBusy || preparations.length < 10
                                    ? null
                                    : () => onPagePreparations(
                                        preparationOffset + 10,
                                      ),
                                child: const Text('Next'),
                              ),
                            ),
                          ],
                        ),
                        if (selectedPreparation case final item?) ...[
                          const SizedBox(height: DashSpace.sm),
                          DashSummaryBox(
                            children: [
                              DashKeyValueRow(
                                label: 'Event',
                                value: item.preparation.title,
                              ),
                              DashKeyValueRow(
                                label: 'Saved scans',
                                value:
                                    '${item.counts.queued} waiting, '
                                    '${item.counts.blocked} needs help, '
                                    '${item.counts.submitted} uploaded',
                              ),
                              if (item.intent != null)
                                DashKeyValueRow(
                                  label: 'Submitted count',
                                  value: '${item.intent} uploaded',
                                ),
                              if (item.accounting != null)
                                DashKeyValueRow(
                                  label: 'Recorded status',
                                  value:
                                      '${dashDispositionLabel(item.accounting!.disposition)} '
                                      '(${item.accounting!.uploaded} uploaded)',
                                ),
                              DashKeyValueRow(
                                label: 'Event status',
                                value: preparationStatus == null
                                    ? 'Not checked yet'
                                    : '${dashEventStateLabel(preparationStatus!.eventState)} · '
                                          '${preparationStatus!.uploaded} uploaded'
                                          '${preparationStatus!.sealedAt != null ? " (uploads closed)" : ""}',
                              ),
                            ],
                          ),
                          if (item.intent != null &&
                              item.accounting == null) ...[
                            const SizedBox(height: DashSpace.sm),
                            const Text(
                              'Final count wasn\'t confirmed yet — scanning is closed.',
                            ),
                          ],
                          if (item.accounting != null &&
                              item.accounting!.declared !=
                                  item.counts.submitted) ...[
                            const SizedBox(height: DashSpace.sm),
                            const Text(
                              'Scan counts don\'t match yet. Contact your organization Head or support.',
                            ),
                          ],
                          const SizedBox(height: DashSpace.md),
                          OutlinedButton(
                            onPressed: scanBusy
                                ? null
                                : onCheckPreparationStatus,
                            child: const Text('Check event status'),
                          ),
                          const SizedBox(height: DashSpace.sm),
                          OutlinedButton(
                            onPressed: scanBusy || !mayComplete
                                ? null
                                : onCompleteSelectedPreparation,
                            child: Text(
                              item.intent == null
                                  ? 'Finish & submit count'
                                  : 'Retry final count',
                            ),
                          ),
                          const SizedBox(height: DashSpace.sm),
                          DashTechnicalDisclosure(
                            rows: [
                              (
                                label: 'Preparation ID',
                                value: item.preparation.id,
                                copyable: true,
                              ),
                            ],
                          ),
                        ],
                      ],
                    ],
                  ),
                ),
              ),
              if (offlineRecords.isNotEmpty) ...[
                const SizedBox(height: DashSpace.md),
                DashSectionHeader(
                  title: 'Saved offline scans',
                  trailing:
                      '${offlineOffset + 1}–${offlineOffset + offlineRecords.length} of $offlineTotal',
                ),
                const SizedBox(height: DashSpace.sm),
                for (final claim in offlineRecords)
                  Padding(
                    padding: const EdgeInsets.only(bottom: DashSpace.sm),
                    child: _legacyOfflineRecordCard(context, claim),
                  ),
                Wrap(
                  spacing: DashSpace.sm,
                  children: [
                    TextButton(
                      onPressed: scanBusy || offlineOffset == 0
                          ? null
                          : () => onPageOfflineRecords(offlineOffset - 10),
                      child: const Text('Previous'),
                    ),
                    TextButton(
                      onPressed: scanBusy || offlineOffset + 10 >= offlineTotal
                          ? null
                          : () => onPageOfflineRecords(offlineOffset + 10),
                      child: const Text('Next'),
                    ),
                  ],
                ),
              ],
            ],

            // Legacy online scan attempts (always visible when present).
            if (scanStoreReady && scanRecords.isNotEmpty) ...[
              const SizedBox(height: DashSpace.lg),
              const DashSectionHeader(title: 'Recent online scan attempts'),
              const SizedBox(height: DashSpace.sm),
              for (final record in scanRecords)
                Padding(
                  padding: const EdgeInsets.only(bottom: DashSpace.sm),
                  child: _onlineScanCard(context, record),
                ),
            ],

            // Clean empty state when zero evidence exists across all policies.
            if (isCompletelyEmpty) ...[
              DashStateCard(
                icon: Icons.cloud_done_outlined,
                useBrandIcon: true,
                title: 'All caught up',
                message:
                    'Saved offline events and attendance scans waiting to be '
                    'uploaded will appear here.',
                action: supportsV2
                    ? OutlinedButton.icon(
                        onPressed: scanBusy ? null : onOpenV2Workspace,
                        icon: const Icon(Icons.event_note_rounded, size: 18),
                        label: const Text('View offline events'),
                      )
                    : null,
              ),
            ],

            // Technical support disclosure at bottom of Sync when Policy-2 active.
            if (supportsV2 && scanStoreReady) ...[
              const SizedBox(height: DashSpace.lg),
              DashTechnicalDisclosure(
                rows: [
                  (
                    label: 'Device unresolved claims',
                    value:
                        '$installationUnresolved / 2,400 (development limit)',
                    copyable: false,
                  ),
                  for (final prep in v2Preparations)
                    (
                      label:
                          'Preparation (${prep.saved.preparation.receipt['event_title']})',
                      value: prep.saved.preparation.id,
                      copyable: true,
                    ),
                ],
              ),
            ],
          ],
        ],
      ),
    );
  }
}
