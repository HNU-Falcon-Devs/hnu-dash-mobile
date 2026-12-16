import 'package:flutter/material.dart';

import '../dash_theme.dart';
import '../organization_reads.dart';
import 'dash_components.dart';

/// Read-only Event Summary screen for authorized organization events where the
/// signed-in user is NOT assigned as attendance staff (D01).
///
/// Never displays attendance capture, offline preparation, or sync controls.
class UnassignedEventSummaryView extends StatelessWidget {
  const UnassignedEventSummaryView({
    super.key,
    required this.summary,
    required this.organizationName,
    required this.offline,
  });

  final OrganizationEventSummary summary;
  final String organizationName;
  final bool offline;

  Widget _statePill() {
    return switch (summary.state) {
      'OPEN' => const DashStatusPill(
        status: DashStatus.success,
        icon: Icons.radio_button_checked_rounded,
        label: 'Open',
      ),
      'SYNCING' => const DashStatusPill(
        status: DashStatus.info,
        icon: Icons.cloud_upload_outlined,
        label: 'Sync open',
      ),
      'FINALIZED' => const DashStatusPill(
        status: DashStatus.neutral,
        icon: Icons.verified_outlined,
        label: 'Finalized',
      ),
      'LOCKED' || 'CLOSED' => const DashStatusPill(
        status: DashStatus.neutral,
        icon: Icons.lock_outline_rounded,
        label: 'Closed',
      ),
      _ => const DashStatusPill(
        status: DashStatus.neutral,
        icon: Icons.edit_calendar_outlined,
        label: 'Draft',
      ),
    };
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Scaffold(
      appBar: AppBar(title: const Text('Event summary')),
      body: Column(
        children: [
          const DashAlphaStrip(),
          if (offline) const DashOfflineStrip(),
          Expanded(
            child: ListView(
              padding: EdgeInsets.fromLTRB(
                DashSpace.lg,
                DashSpace.lg,
                DashSpace.lg,
                DashSpace.xxl + MediaQuery.paddingOf(context).bottom,
              ),
              children: [
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(DashSpace.lg),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Wrap(
                          spacing: DashSpace.sm,
                          runSpacing: DashSpace.xs,
                          children: [
                            _statePill(),
                            const DashStatusPill(
                              status: DashStatus.neutral,
                              icon: Icons.visibility_outlined,
                              label: 'Not assigned · View only',
                            ),
                          ],
                        ),
                        const SizedBox(height: DashSpace.md),
                        Text(summary.title, style: theme.textTheme.titleLarge),
                        const SizedBox(height: DashSpace.sm),
                        Row(
                          children: [
                            Icon(
                              Icons.apartment_rounded,
                              size: 16,
                              color: scheme.onSurfaceVariant,
                            ),
                            const SizedBox(width: DashSpace.sm),
                            Expanded(
                              child: Text(
                                organizationName,
                                style: theme.textTheme.bodySmall,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: DashSpace.xs),
                        Row(
                          children: [
                            Icon(
                              Icons.schedule_rounded,
                              size: 16,
                              color: scheme.onSurfaceVariant,
                            ),
                            const SizedBox(width: DashSpace.sm),
                            Expanded(
                              child: Text(
                                manilaWindow(summary.startsAt, summary.endsAt),
                                style: theme.textTheme.bodySmall?.copyWith(
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: DashSpace.lg),
                const DashNotice(
                  status: DashStatus.neutral,
                  icon: Icons.lock_outline_rounded,
                  title: 'Attendance controls unavailable',
                  message:
                      'You are viewing an authorized organization summary. '
                      'Offline preparation, QR scanning, and sync controls '
                      'are restricted to staff assigned to this event.',
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
