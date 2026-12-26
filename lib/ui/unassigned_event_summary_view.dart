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
                            dashEventStatePill(summary.state),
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
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Padding(
                              padding: const EdgeInsets.only(top: 2),
                              child: Icon(
                                Icons.apartment_rounded,
                                size: 16,
                                color: scheme.onSurfaceVariant,
                              ),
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
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Padding(
                              padding: const EdgeInsets.only(top: 2),
                              child: Icon(
                                Icons.schedule_rounded,
                                size: 16,
                                color: scheme.onSurfaceVariant,
                              ),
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
                  title: 'View only',
                  message:
                      'You are not assigned as attendance staff for this '
                      'event. Only assigned staff can save it for offline use, '
                      'scan student IDs, or upload attendance.',
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
