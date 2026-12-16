import 'package:flutter/material.dart';

import '../account_identity.dart';
import '../dash_theme.dart';
import 'dash_components.dart';

/// Account tab consolidating verified identity, organization affiliations,
/// device appearance preference, alpha disclosure, and sign-out.
class DashAccountView extends StatelessWidget {
  const DashAccountView({
    super.key,
    required this.supportsIdentity,
    required this.identity,
    required this.identityLoading,
    required this.identityUnavailable,
    required this.onRefreshIdentity,
    required this.canOpenOrganization,
    required this.onSelectOrganization,
    required this.appearance,
    required this.appearanceBusy,
    required this.appearanceError,
    required this.onAppearanceChanged,
    required this.canSignOut,
    required this.onSignOut,
  });

  final bool supportsIdentity;
  final AccountIdentity? identity;
  final bool identityLoading;
  final bool identityUnavailable;
  final VoidCallback? onRefreshIdentity;
  final bool canOpenOrganization;
  final ValueChanged<String>? onSelectOrganization;
  final ThemeMode appearance;
  final bool appearanceBusy;
  final String? appearanceError;
  final ValueChanged<ThemeMode>? onAppearanceChanged;
  final bool canSignOut;
  final VoidCallback onSignOut;

  String _initials(AccountIdentity identity) {
    final source = (identity.studentName ?? identity.email).trim();
    final parts = source
        .split(RegExp(r'[\s@._-]+'))
        .where((p) => p.isNotEmpty)
        .toList();
    if (parts.isEmpty) return 'H';
    if (parts.length == 1) return parts.first.substring(0, 1).toUpperCase();
    return '${parts.first[0]}${parts[1][0]}'.toUpperCase();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return ListView(
      padding: EdgeInsets.fromLTRB(
        DashSpace.lg,
        DashSpace.lg,
        DashSpace.lg,
        DashSpace.xxl + MediaQuery.paddingOf(context).bottom,
      ),
      children: [
        if (supportsIdentity) ...[
          const DashSectionHeader(title: 'Verified account'),
          const SizedBox(height: DashSpace.sm),
          if (identityLoading && identity == null)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(DashSpace.lg),
                child: Row(
                  children: [
                    const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2.2),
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
          else if (identity != null) ...[
            Card(
              child: Padding(
                padding: const EdgeInsets.all(DashSpace.lg),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Container(
                          width: 48,
                          height: 48,
                          decoration: BoxDecoration(
                            color: scheme.primaryContainer,
                            borderRadius: BorderRadius.circular(DashRadius.md),
                          ),
                          alignment: Alignment.center,
                          child: Text(
                            _initials(identity!),
                            style: theme.textTheme.titleMedium?.copyWith(
                              color: scheme.onPrimaryContainer,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        const SizedBox(width: DashSpace.md),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (identity!.studentName != null)
                                Text(
                                  identity!.studentName!,
                                  style: theme.textTheme.titleMedium?.copyWith(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              Text(
                                identity!.email,
                                style: identity!.studentName == null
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
                        const DashStatusPill(
                          status: DashStatus.success,
                          icon: Icons.verified_outlined,
                          label: 'Verified HNU account',
                        ),
                        if (identity!.studentName == null)
                          const DashStatusPill(
                            status: DashStatus.neutral,
                            icon: Icons.link_off_rounded,
                            label: 'Student ID not linked',
                          ),
                      ],
                    ),
                    if (identity!.studentName == null) ...[
                      const SizedBox(height: DashSpace.md),
                      Text(
                        'Student identity not linked. Use HNU DASH Web to '
                        'recheck your link. Assigned staff access is separate.',
                        style: theme.textTheme.bodySmall,
                      ),
                    ],
                  ],
                ),
              ),
            ),
            const SizedBox(height: DashSpace.xl),
            const DashSectionHeader(title: 'Organizations'),
            const SizedBox(height: DashSpace.sm),
            if (identity!.affiliations.isEmpty)
              const DashStateCard(
                icon: Icons.apartment_rounded,
                title: 'No organization affiliations',
                message: 'No active organization affiliations reported.',
              )
            else
              for (final affiliation in identity!.affiliations)
                Padding(
                  padding: const EdgeInsets.only(bottom: DashSpace.sm),
                  child: Card(
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: canOpenOrganization && onSelectOrganization != null
                          ? () => onSelectOrganization!(
                              affiliation.organizationId,
                            )
                          : null,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: 56),
                        child: Padding(
                          padding: const EdgeInsets.all(DashSpace.lg),
                          child: Row(
                            children: [
                              Container(
                                width: 40,
                                height: 40,
                                decoration: BoxDecoration(
                                  color: scheme.surfaceContainer,
                                  borderRadius: BorderRadius.circular(
                                    DashRadius.sm,
                                  ),
                                ),
                                alignment: Alignment.center,
                                child: Icon(
                                  Icons.apartment_rounded,
                                  size: 20,
                                  color: scheme.primary,
                                ),
                              ),
                              const SizedBox(width: DashSpace.md),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      organizationLabel(
                                        affiliation.organizationId,
                                        identity!.organizationNames,
                                      ),
                                      style: theme.textTheme.titleSmall
                                          ?.copyWith(
                                            fontWeight: FontWeight.w700,
                                          ),
                                      softWrap: true,
                                    ),
                                    const SizedBox(height: DashSpace.xs),
                                    Wrap(
                                      spacing: DashSpace.sm,
                                      runSpacing: DashSpace.xs,
                                      crossAxisAlignment:
                                          WrapCrossAlignment.center,
                                      children: [
                                        DashStatusPill(
                                          status: affiliation.role == 'leader'
                                              ? DashStatus.info
                                              : DashStatus.neutral,
                                          useBrand:
                                              affiliation.role == 'leader',
                                          icon: affiliation.role == 'leader'
                                              ? Icons.shield_outlined
                                              : Icons.badge_outlined,
                                          label: affiliation.role == 'leader'
                                              ? 'Head'
                                              : 'Officer',
                                        ),
                                        if (canOpenOrganization)
                                          Text(
                                            'Filter events',
                                            style: theme.textTheme.bodySmall,
                                          ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                              if (canOpenOrganization) ...[
                                const SizedBox(width: DashSpace.sm),
                                Icon(
                                  Icons.chevron_right_rounded,
                                  color: scheme.onSurfaceVariant,
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
          ] else if (identityUnavailable) ...[
            DashNotice(
              status: DashStatus.warning,
              icon: Icons.cloud_off_rounded,
              title: 'Online account context unavailable',
              message:
                  'Online account context unavailable. Refresh when '
                  'connected. Original evidence and recovery remain separate.',
              action: onRefreshIdentity == null
                  ? null
                  : OutlinedButton.icon(
                      onPressed: onRefreshIdentity,
                      icon: const Icon(Icons.refresh_rounded, size: 18),
                      label: const Text('Retry'),
                    ),
            ),
          ],
          const SizedBox(height: DashSpace.xl),
        ],
        const DashSectionHeader(title: 'Preferences'),
        const SizedBox(height: DashSpace.sm),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(DashSpace.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Appearance',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: DashSpace.xs),
                Text(
                  'Saved on this device only.',
                  style: theme.textTheme.bodySmall,
                ),
                const SizedBox(height: DashSpace.md),
                LayoutBuilder(
                  builder: (context, constraints) {
                    final scale = MediaQuery.textScalerOf(context).scale(14);
                    final stack = constraints.maxWidth < 330 || scale >= 19;
                    final buttons = [
                      for (final mode in ThemeMode.values)
                        _AppearanceOptionButton(
                          mode: mode,
                          selected: appearance == mode,
                          enabled:
                              !appearanceBusy && onAppearanceChanged != null,
                          onTap: () => onAppearanceChanged?.call(mode),
                        ),
                    ];
                    if (stack) {
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (var i = 0; i < buttons.length; i++) ...[
                            buttons[i],
                            if (i < buttons.length - 1)
                              const SizedBox(height: DashSpace.sm),
                          ],
                        ],
                      );
                    }
                    return Row(
                      children: [
                        for (var i = 0; i < buttons.length; i++) ...[
                          Expanded(child: buttons[i]),
                          if (i < buttons.length - 1)
                            const SizedBox(width: DashSpace.sm),
                        ],
                      ],
                    );
                  },
                ),
                if (appearanceBusy) ...[
                  const SizedBox(height: DashSpace.md),
                  const LinearProgressIndicator(),
                ],
                if (onAppearanceChanged == null) ...[
                  const SizedBox(height: DashSpace.sm),
                  Text(
                    'Appearance controls are unavailable.',
                    style: theme.textTheme.bodySmall,
                  ),
                ],
                if (appearanceError != null) ...[
                  const SizedBox(height: DashSpace.md),
                  Semantics(
                    liveRegion: true,
                    child: DashNotice(
                      status: DashStatus.warning,
                      icon: Icons.warning_amber_rounded,
                      title: 'Theme preference',
                      message: appearanceError!,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: DashSpace.xl),
        const DashSectionHeader(title: 'Build information'),
        const SizedBox(height: DashSpace.sm),
        const DashNotice(
          status: DashStatus.warning,
          icon: Icons.science_outlined,
          title: evaluationTitle,
          message: developmentOnlyMessage,
        ),
        const SizedBox(height: DashSpace.xxl),
        OutlinedButton.icon(
          onPressed: canSignOut ? onSignOut : null,
          icon: const Icon(Icons.logout_rounded),
          label: const Text('Sign out'),
          style: OutlinedButton.styleFrom(
            minimumSize: const Size(48, 50),
            foregroundColor: scheme.error,
          ),
        ),
      ],
    );
  }
}

class _AppearanceOptionButton extends StatelessWidget {
  const _AppearanceOptionButton({
    required this.mode,
    required this.selected,
    required this.enabled,
    required this.onTap,
  });

  final ThemeMode mode;
  final bool selected;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final label = switch (mode) {
      ThemeMode.system => 'System',
      ThemeMode.light => 'Light',
      ThemeMode.dark => 'Dark',
    };
    final icon = switch (mode) {
      ThemeMode.system => Icons.brightness_auto_rounded,
      ThemeMode.light => Icons.light_mode_rounded,
      ThemeMode.dark => Icons.dark_mode_rounded,
    };

    return Semantics(
      selected: selected,
      child: OutlinedButton.icon(
        onPressed: enabled ? onTap : null,
        icon: Icon(
          selected ? Icons.check_circle_rounded : icon,
          size: 18,
          color: selected ? scheme.onPrimaryContainer : scheme.onSurfaceVariant,
        ),
        label: Text(label),
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(48, 48),
          backgroundColor: selected ? scheme.primaryContainer : null,
          foregroundColor: selected
              ? scheme.onPrimaryContainer
              : scheme.onSurface,
          side: BorderSide(
            color: selected ? scheme.primary : scheme.outlineVariant,
            width: selected ? 1.5 : 1,
          ),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
        ),
      ),
    );
  }
}
