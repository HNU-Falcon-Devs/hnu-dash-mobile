import 'package:flutter/material.dart';

import '../account_identity.dart';
import '../dash_theme.dart';
import 'dash_components.dart';
import 'dash_drawer.dart';

/// Profile-avatar modal Account interface (display name, Student ID, linked
/// @hnu.edu.ph status, organizations list, unresolved local evidence
/// reassurance, Settings shortcut, and Sign out).
class DashAccountDialog extends StatelessWidget {
  const DashAccountDialog({
    super.key,
    required this.supportsIdentity,
    required this.identity,
    this.dashAccount,
    required this.identityLoading,
    required this.identityUnavailable,
    required this.organizations,
    required this.unresolvedCount,
    required this.offline,
    required this.onRefreshIdentity,
    required this.canOpenOrganization,
    required this.onSelectOrganization,
    required this.onOpenSettings,
    required this.canSignOut,
    required this.onSignOut,
  });

  final bool supportsIdentity;
  final AccountIdentity? identity;
  final DashAccountState? dashAccount;
  final bool identityLoading;
  final bool identityUnavailable;
  final List<DashOrgEntry> organizations;
  final int unresolvedCount;
  final bool offline;
  final VoidCallback? onRefreshIdentity;
  final bool canOpenOrganization;
  final ValueChanged<String> onSelectOrganization;
  final VoidCallback? onOpenSettings;
  final bool canSignOut;
  final VoidCallback onSignOut;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final displayName =
        dashAccount?.displayName ??
        dashAccount?.student?.fullName ??
        identity?.studentName;
    final studentId =
        dashAccount?.loginIdentifier ?? dashAccount?.student?.studentId;
    final email = dashAccount?.verifiedHnuEmail ?? identity?.email;
    final initials = dashInitials(displayName ?? email, fallback: 'H');

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(
        horizontal: DashSpace.lg,
        vertical: DashSpace.xxl,
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(DashRadius.xl),
        side: BorderSide(color: scheme.outlineVariant),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  DashSpace.sm,
                  DashSpace.sm,
                  DashSpace.sm,
                  DashSpace.xs,
                ),
                child: Row(
                  children: [
                    IconButton(
                      tooltip: 'Close account',
                      onPressed: () => Navigator.of(context).pop(),
                      icon: const Icon(Icons.close_rounded),
                    ),
                    Expanded(
                      child: Text(
                        'HNU DASH Account',
                        textAlign: TextAlign.center,
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    const SizedBox(width: 48),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  DashSpace.lg,
                  DashSpace.xs,
                  DashSpace.lg,
                  DashSpace.lg,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (supportsIdentity) ...[
                      if (identityLoading && identity == null)
                        DecoratedBox(
                          decoration: BoxDecoration(
                            color: scheme.surfaceContainer,
                            borderRadius: BorderRadius.circular(DashRadius.lg),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.all(DashSpace.lg),
                            child: Row(
                              children: [
                                const SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2.2,
                                  ),
                                ),
                                const SizedBox(width: DashSpace.md),
                                Expanded(
                                  child: Text(
                                    'Checking verified account…',
                                    style: theme.textTheme.bodyMedium,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        )
                      else if (identity != null || dashAccount != null)
                        DecoratedBox(
                          decoration: BoxDecoration(
                            color: scheme.surfaceContainer,
                            borderRadius: BorderRadius.circular(DashRadius.lg),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.all(DashSpace.lg),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Container(
                                      width: 48,
                                      height: 48,
                                      decoration: BoxDecoration(
                                        color: scheme.primaryContainer,
                                        shape: BoxShape.circle,
                                        border: Border.all(
                                          color: scheme.primary.withValues(
                                            alpha: 0.35,
                                          ),
                                          width: 1.5,
                                        ),
                                      ),
                                      alignment: Alignment.center,
                                      child: Text(
                                        initials,
                                        style: theme.textTheme.titleMedium
                                            ?.copyWith(
                                              color: scheme.onPrimaryContainer,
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
                                          if (displayName != null)
                                            Text(
                                              displayName,
                                              style: theme.textTheme.titleMedium
                                                  ?.copyWith(
                                                    fontWeight: FontWeight.w700,
                                                  ),
                                            ),
                                          if (studentId != null)
                                            Text(
                                              'Student ID: $studentId',
                                              style: theme.textTheme.bodySmall
                                                  ?.copyWith(
                                                    fontFeatures: const [
                                                      FontFeature.tabularFigures(),
                                                    ],
                                                  ),
                                            ),
                                          if (email != null)
                                            Text(
                                              email,
                                              style:
                                                  displayName == null &&
                                                      studentId == null
                                                  ? theme.textTheme.titleSmall
                                                  : theme.textTheme.bodySmall,
                                            ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: DashSpace.md),
                                Wrap(
                                  spacing: DashSpace.sm,
                                  runSpacing: DashSpace.xs,
                                  children: [
                                    if (email != null)
                                      const DashStatusPill(
                                        status: DashStatus.success,
                                        icon: Icons.verified_outlined,
                                        label: 'Verified @hnu.edu.ph',
                                      ),
                                    if (dashAccount?.platformAdmin == true)
                                      const DashStatusPill(
                                        status: DashStatus.info,
                                        useBrand: true,
                                        icon:
                                            Icons.admin_panel_settings_outlined,
                                        label: 'Platform Admin',
                                      ),
                                    if (displayName != null ||
                                        studentId != null)
                                      const DashStatusPill(
                                        status: DashStatus.neutral,
                                        icon:
                                            Icons.check_circle_outline_rounded,
                                        label: 'Student ID linked',
                                      )
                                    else
                                      const DashStatusPill(
                                        status: DashStatus.neutral,
                                        icon: Icons.link_off_rounded,
                                        label: 'Student ID not linked',
                                      ),
                                  ],
                                ),
                                if (displayName == null &&
                                    studentId == null) ...[
                                  const SizedBox(height: DashSpace.sm),
                                  Text(
                                    'Your Student ID isn\'t linked yet. Open '
                                    'HNU DASH on the web to check your link. '
                                    'Your assigned staff events still work.',
                                    style: theme.textTheme.bodySmall,
                                  ),
                                ],
                                if (offline) ...[
                                  const SizedBox(height: DashSpace.sm),
                                  Text(
                                    'You\'re offline · Account info will '
                                    'refresh when you\'re back online.',
                                    style: theme.textTheme.bodySmall,
                                  ),
                                ],
                              ],
                            ),
                          ),
                        )
                      else if (identityUnavailable)
                        DashNotice(
                          status: DashStatus.warning,
                          icon: Icons.cloud_off_rounded,
                          title: 'Account details unavailable offline',
                          message: onRefreshIdentity == null
                              ? 'Account details aren\'t available right now. '
                                    'Your saved scans are still safe on this '
                                    'device.'
                              : 'Connect to the internet and tap Try again to '
                                    'refresh your account details. Your saved '
                                    'scans are still safe on this device.',
                          action: onRefreshIdentity == null
                              ? null
                              : OutlinedButton.icon(
                                  onPressed: onRefreshIdentity,
                                  icon: const Icon(
                                    Icons.refresh_rounded,
                                    size: 18,
                                  ),
                                  label: const Text('Try again'),
                                ),
                        ),
                      const SizedBox(height: DashSpace.lg),
                    ],
                    Text(
                      'Organizations (${organizations.length})',
                      style: theme.textTheme.titleSmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: DashSpace.sm),
                    if (organizations.isEmpty)
                      DecoratedBox(
                        decoration: BoxDecoration(
                          border: Border.all(color: scheme.outlineVariant),
                          borderRadius: BorderRadius.circular(DashRadius.md),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.all(DashSpace.md),
                          child: Text(
                            'You aren\'t listed in any organizations yet.',
                            style: theme.textTheme.bodySmall,
                          ),
                        ),
                      )
                    else
                      DecoratedBox(
                        decoration: BoxDecoration(
                          border: Border.all(color: scheme.outlineVariant),
                          borderRadius: BorderRadius.circular(DashRadius.lg),
                        ),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(DashRadius.lg),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              for (
                                var i = 0;
                                i < organizations.length;
                                i++
                              ) ...[
                                InkWell(
                                  onTap: canOpenOrganization
                                      ? () {
                                          Navigator.of(context).pop();
                                          onSelectOrganization(
                                            organizations[i].organizationId,
                                          );
                                        }
                                      : null,
                                  child: ConstrainedBox(
                                    constraints: const BoxConstraints(
                                      minHeight: 48,
                                    ),
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: DashSpace.md + 2,
                                        vertical: DashSpace.sm + 2,
                                      ),
                                      child: Row(
                                        children: [
                                          Expanded(
                                            child: Text(
                                              organizations[i].name,
                                              style: theme.textTheme.bodyMedium
                                                  ?.copyWith(
                                                    fontWeight: FontWeight.w600,
                                                  ),
                                            ),
                                          ),
                                          if (organizations[i]
                                                  .roleDisplayLabel !=
                                              null) ...[
                                            const SizedBox(width: DashSpace.sm),
                                            DashStatusPill(
                                              status: organizations[i].isHead
                                                  ? DashStatus.info
                                                  : DashStatus.neutral,
                                              useBrand: organizations[i].isHead,
                                              icon: organizations[i].isHead
                                                  ? Icons.shield_outlined
                                                  : Icons.badge_outlined,
                                              label: organizations[i]
                                                  .roleDisplayLabel!,
                                            ),
                                          ],
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                                if (i < organizations.length - 1)
                                  const Divider(),
                              ],
                            ],
                          ),
                        ),
                      ),
                    if (unresolvedCount > 0) ...[
                      const SizedBox(height: DashSpace.md),
                      DashNotice(
                        status: DashStatus.warning,
                        icon: Icons.lock_outline_rounded,
                        title: 'Saved scans stay on this device',
                        message:
                            '$unresolvedCount saved '
                            '${unresolvedCount == 1 ? 'scan stays' : 'scans stay'} '
                            'encrypted on this device for your account even if '
                            'you sign out.',
                      ),
                    ],
                    const SizedBox(height: DashSpace.lg),
                    if (onOpenSettings != null) ...[
                      OutlinedButton.icon(
                        onPressed: () {
                          Navigator.of(context).pop();
                          onOpenSettings!();
                        },
                        icon: const Icon(Icons.settings_outlined, size: 18),
                        label: const Text('Appearance & settings'),
                      ),
                      const SizedBox(height: DashSpace.sm),
                    ],
                    OutlinedButton.icon(
                      key: const Key('account-sign-out'),
                      onPressed: canSignOut
                          ? () {
                              Navigator.of(context).pop();
                              onSignOut();
                            }
                          : null,
                      icon: const Icon(Icons.logout_rounded, size: 18),
                      label: const Text('Sign out'),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: scheme.error,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
