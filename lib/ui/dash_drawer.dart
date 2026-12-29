import 'package:flutter/material.dart';

import '../account_identity.dart';
import '../dash_theme.dart';
import 'dash_components.dart';

/// Top-level navigation destinations accessible from the slide-over drawer.
enum DashDestination { home, events, sync, settings }

/// Classroom-inspired organization summary entry shown in Home and Drawer.
class DashOrgEntry {
  const DashOrgEntry({
    required this.organizationId,
    required this.name,
    this.role,
  });

  final String organizationId;
  final String name;

  /// Existing Backend role (`'leader'` -> Head, `'staff'` -> Staff, or null
  /// when derived only from an assigned event while identity is unavailable).
  final String? role;

  bool get isHead => role == 'leader';

  String? get roleDisplayLabel => switch (role) {
    'leader' => 'Head',
    'staff' => 'Staff',
    _ => null,
  };

  String get monogram => dashInitials(name, fallback: 'O').substring(0, 1);
}

/// Material 3 navigation drawer containing Home, Events, Sync and recovery,
/// Settings, and a quick-jump list of joined organizations.
class DashNavigationDrawer extends StatelessWidget {
  const DashNavigationDrawer({
    super.key,
    required this.currentDestination,
    required this.activeOrganizationId,
    required this.organizations,
    required this.syncBadgeCount,
    required this.offline,
    this.hasOfflineReadyEvents = false,
    required this.canNavigate,
    required this.onSelectDestination,
    required this.onSelectOrganization,
  });

  final DashDestination currentDestination;
  final String? activeOrganizationId;
  final List<DashOrgEntry> organizations;
  final int syncBadgeCount;
  final bool offline;
  final bool hasOfflineReadyEvents;
  final bool canNavigate;
  final ValueChanged<DashDestination> onSelectDestination;
  final ValueChanged<String> onSelectOrganization;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final warning = dashStatusColors(scheme, DashStatus.warning);

    Widget navItem({
      required Key key,
      required IconData icon,
      required IconData selectedIcon,
      required String label,
      required bool selected,
      VoidCallback? onTap,
      Widget? trailing,
    }) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: DashSpace.sm + 2),
        child: Material(
          color: selected ? scheme.primaryContainer : Colors.transparent,
          borderRadius: BorderRadius.circular(DashRadius.pill),
          child: InkWell(
            key: key,
            borderRadius: BorderRadius.circular(DashRadius.pill),
            onTap: canNavigate ? onTap : null,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: DashSpace.md + 2,
                  vertical: DashSpace.sm,
                ),
                child: Row(
                  children: [
                    Icon(
                      selected ? selectedIcon : icon,
                      size: 22,
                      color: selected
                          ? scheme.onPrimaryContainer
                          : scheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: DashSpace.md + 2),
                    Expanded(
                      child: Text(
                        label,
                        style: theme.textTheme.labelLarge?.copyWith(
                          color: selected
                              ? scheme.onPrimaryContainer
                              : scheme.onSurface,
                          fontWeight: selected
                              ? FontWeight.w700
                              : FontWeight.w600,
                        ),
                      ),
                    ),
                    ?trailing,
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Drawer(
      backgroundColor: scheme.surface,
      surfaceTintColor: Colors.transparent,
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(
                DashSpace.lg + 2,
                DashSpace.lg,
                DashSpace.lg,
                DashSpace.md,
              ),
              child: Row(
                children: [
                  const DashLogoMark(size: 32, borderRadius: 8),
                  const SizedBox(width: DashSpace.md),
                  Expanded(
                    child: Text('HNU DASH', style: theme.textTheme.titleLarge),
                  ),
                ],
              ),
            ),
            const Divider(),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.symmetric(vertical: DashSpace.sm + 2),
                children: [
                  navItem(
                    key: const Key('drawer-home'),
                    icon: Icons.home_outlined,
                    selectedIcon: Icons.home_rounded,
                    label: 'Home',
                    selected:
                        activeOrganizationId == null &&
                        currentDestination == DashDestination.home,
                    onTap: () => onSelectDestination(DashDestination.home),
                  ),
                  const SizedBox(height: 2),
                  navItem(
                    key: const Key('drawer-events'),
                    icon: Icons.event_outlined,
                    selectedIcon: Icons.event_rounded,
                    label: 'Events',
                    selected:
                        activeOrganizationId == null &&
                        currentDestination == DashDestination.events,
                    onTap: () => onSelectDestination(DashDestination.events),
                  ),
                  const SizedBox(height: 2),
                  navItem(
                    key: const Key('drawer-sync'),
                    icon: Icons.cloud_upload_outlined,
                    selectedIcon: Icons.cloud_upload_rounded,
                    label: 'Uploads',
                    selected:
                        activeOrganizationId == null &&
                        currentDestination == DashDestination.sync,
                    onTap: () => onSelectDestination(DashDestination.sync),
                    trailing: syncBadgeCount > 0
                        ? DecoratedBox(
                            decoration: BoxDecoration(
                              color: warning.background,
                              borderRadius: BorderRadius.circular(
                                DashRadius.pill,
                              ),
                            ),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 2,
                              ),
                              child: Text(
                                '$syncBadgeCount',
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: warning.foreground,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                              ),
                            ),
                          )
                        : null,
                  ),
                  const SizedBox(height: 2),
                  navItem(
                    key: const Key('drawer-settings'),
                    icon: Icons.settings_outlined,
                    selectedIcon: Icons.settings_rounded,
                    label: 'Settings',
                    selected:
                        activeOrganizationId == null &&
                        currentDestination == DashDestination.settings,
                    onTap: () => onSelectDestination(DashDestination.settings),
                  ),
                  if (organizations.isNotEmpty) ...[
                    const Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: DashSpace.lg,
                        vertical: DashSpace.md,
                      ),
                      child: Divider(),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(
                        DashSpace.xl,
                        0,
                        DashSpace.lg,
                        DashSpace.sm,
                      ),
                      child: Text(
                        'Organizations',
                        style: theme.textTheme.titleSmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    for (final org in organizations)
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: DashSpace.sm + 2,
                          vertical: 1,
                        ),
                        child: Material(
                          color: activeOrganizationId == org.organizationId
                              ? scheme.primaryContainer
                              : Colors.transparent,
                          borderRadius: BorderRadius.circular(DashRadius.md),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(DashRadius.md),
                            onTap: canNavigate
                                ? () => onSelectOrganization(org.organizationId)
                                : null,
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(minHeight: 48),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: DashSpace.md,
                                  vertical: DashSpace.sm,
                                ),
                                child: Row(
                                  children: [
                                    Container(
                                      width: 30,
                                      height: 30,
                                      decoration: BoxDecoration(
                                        color:
                                            activeOrganizationId ==
                                                org.organizationId
                                            ? scheme.primary
                                            : scheme.surfaceContainerHighest,
                                        shape: BoxShape.circle,
                                      ),
                                      alignment: Alignment.center,
                                      child: Text(
                                        org.monogram,
                                        style: theme.textTheme.labelMedium
                                            ?.copyWith(
                                              color:
                                                  activeOrganizationId ==
                                                      org.organizationId
                                                  ? scheme.onPrimary
                                                  : scheme.onSurface,
                                              fontWeight: FontWeight.w700,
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
                                            org.name,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: theme.textTheme.bodyMedium
                                                ?.copyWith(
                                                  fontWeight: FontWeight.w600,
                                                  color:
                                                      activeOrganizationId ==
                                                          org.organizationId
                                                      ? scheme
                                                            .onPrimaryContainer
                                                      : scheme.onSurface,
                                                ),
                                          ),
                                          if (org.roleDisplayLabel != null)
                                            Text(
                                              org.roleDisplayLabel!,
                                              style: theme.textTheme.bodySmall,
                                            ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ],
              ),
            ),
            const Divider(),
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: DashSpace.lg,
                vertical: DashSpace.md,
              ),
              child: Text(
                offline
                    ? (hasOfflineReadyEvents
                          ? 'You\'re offline · Offline-ready events available'
                          : 'You\'re offline')
                    : 'Signed in with @hnu.edu.ph',
                style: theme.textTheme.bodySmall,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Helper to build deduplicated organization entries from verified account
/// affiliations plus any organization IDs discovered on assigned events or
/// local offline preparations.
List<DashOrgEntry> buildDashOrganizations({
  required AccountIdentity? identity,
  required Set<String> extraOrganizationIds,
  required Map<String, String> organizationNames,
}) {
  final entries = <DashOrgEntry>[];
  final seen = <String>{};
  if (identity != null) {
    for (final affiliation in identity.affiliations) {
      if (seen.add(affiliation.organizationId)) {
        entries.add(
          DashOrgEntry(
            organizationId: affiliation.organizationId,
            name: organizationLabel(
              affiliation.organizationId,
              organizationNames,
            ),
            role: affiliation.role,
          ),
        );
      }
    }
  }
  for (final orgId in extraOrganizationIds) {
    if (seen.add(orgId)) {
      entries.add(
        DashOrgEntry(
          organizationId: orgId,
          name: organizationLabel(orgId, organizationNames),
        ),
      );
    }
  }
  return entries;
}
