import 'package:flutter/material.dart';

import '../dash_theme.dart';
import 'dash_components.dart';

/// Settings screen housing System / Light / Dark appearance preferences,
/// D05 offline & data-handling disclosures, and closed-alpha build details.
class DashSettingsView extends StatelessWidget {
  const DashSettingsView({
    super.key,
    required this.appearance,
    required this.appearanceBusy,
    required this.appearanceError,
    required this.onAppearanceChanged,
  });

  final ThemeMode appearance;
  final bool appearanceBusy;
  final String? appearanceError;
  final ValueChanged<ThemeMode>? onAppearanceChanged;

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
        const DashSectionHeader(title: 'Appearance', trailing: 'Device only'),
        const SizedBox(height: DashSpace.sm),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(DashSpace.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Theme',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: DashSpace.xs),
                Text(
                  'Defaults to your system setting. Saved on this device only.',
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
        const DashSectionHeader(title: 'Offline & data handling'),
        const SizedBox(height: DashSpace.sm),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(DashSpace.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Icon(
                        Icons.lock_outline_rounded,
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
                            'Same-session retention only',
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: DashSpace.xs),
                          Text(
                            'Organizations, event summaries, and People '
                            'directories remain in active session memory for '
                            'the same account. No persistent directory cache '
                            'is stored on disk.',
                            style: theme.textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: DashSpace.md),
                  child: Divider(),
                ),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Icon(
                        Icons.verified_user_outlined,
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
                            'Encrypted attendance evidence',
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: DashSpace.xs),
                          Text(
                            'Prepared events and queued scans use SQLCipher '
                            'storage isolated per verified account.',
                            style: theme.textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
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
