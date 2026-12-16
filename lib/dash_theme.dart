import 'package:flutter/material.dart';

import 'development_scan_policy.dart';

String manilaTime(DateTime time) {
  final date = time.toUtc().add(const Duration(hours: 8));
  String pad(int value) => value.toString().padLeft(2, '0');
  return '${date.year}-${pad(date.month)}-${pad(date.day)} '
      '${pad(date.hour)}:${pad(date.minute)} PHT';
}

// SYComP-inspired application tokens, not official university brand colors.
const _lightScheme = ColorScheme(
  brightness: Brightness.light,
  primary: Color(0xFF6D28D9),
  onPrimary: Color(0xFFFFFFFF),
  secondary: Color(0xFF5B586B),
  onSecondary: Color(0xFFFFFFFF),
  tertiary: Color(0xFF8B5CF6),
  onTertiary: Color(0xFF000000),
  error: Color(0xFFA52A31),
  onError: Color(0xFFFFFFFF),
  errorContainer: Color(0xFFFDEBEC),
  onErrorContainer: Color(0xFFA52A31),
  surface: Color(0xFFFFFFFF),
  onSurface: Color(0xFF16151D),
  onSurfaceVariant: Color(0xFF5B586B),
  outline: Color(0xFF827D90),
  outlineVariant: Color(0xFFDCD9E5),
  surfaceContainer: Color(0xFFEFEDF5),
  surfaceContainerHigh: Color(0xFFEFEDF5),
  surfaceContainerHighest: Color(0xFFEFEDF5),
  surfaceContainerLow: Color(0xFFFAFAFC),
  surfaceContainerLowest: Color(0xFFFFFFFF),
  primaryContainer: Color(0xFFEFEDF5),
  onPrimaryContainer: Color(0xFF6D28D9),
  secondaryContainer: Color(0xFFEFEDF5),
  onSecondaryContainer: Color(0xFF5B586B),
  tertiaryContainer: Color(0xFFEFEDF5),
  onTertiaryContainer: Color(0xFF6D28D9),
  inverseSurface: Color(0xFF16151D),
  onInverseSurface: Color(0xFFFFFFFF),
  inversePrimary: Color(0xFFA78BFA),
  surfaceTint: Colors.transparent,
);

const _darkScheme = ColorScheme(
  brightness: Brightness.dark,
  primary: Color(0xFFA78BFA),
  onPrimary: Color(0xFF16151D),
  secondary: Color(0xFFA29FB3),
  onSecondary: Color(0xFF16151D),
  tertiary: Color(0xFFA78BFA),
  onTertiary: Color(0xFF16151D),
  error: Color(0xFFFFB4B8),
  onError: Color(0xFF1B1A22),
  errorContainer: Color(0xFF48252A),
  onErrorContainer: Color(0xFFFFB4B8),
  surface: Color(0xFF1B1A22),
  onSurface: Color(0xFFF4F3F8),
  onSurfaceVariant: Color(0xFFA29FB3),
  outline: Color(0xFF827D90),
  outlineVariant: Color(0xFF454352),
  surfaceContainer: Color(0xFF25242E),
  surfaceContainerHigh: Color(0xFF25242E),
  surfaceContainerHighest: Color(0xFF25242E),
  surfaceContainerLow: Color(0xFF121216),
  surfaceContainerLowest: Color(0xFF121216),
  primaryContainer: Color(0xFF25242E),
  onPrimaryContainer: Color(0xFFA78BFA),
  secondaryContainer: Color(0xFF302E3C),
  onSecondaryContainer: Color(0xFFF4F3F8),
  tertiaryContainer: Color(0xFFA78BFA),
  onTertiaryContainer: Color(0xFF16151D),
  inverseSurface: Color(0xFFF4F3F8),
  onInverseSurface: Color(0xFF1B1A22),
  inversePrimary: Color(0xFF6D28D9),
  surfaceTint: Colors.transparent,
);

enum DashStatus { success, info, warning, error }

class DashStatusColors {
  const DashStatusColors(this.background, this.foreground);

  final Color background;
  final Color foreground;
}

const evaluationTitle = closedAlpha ? 'Closed alpha' : 'DEVELOPMENT ONLY';

const developmentOnlyMessage = closedAlpha
    ? 'Simulated attendance for consenting participants only.'
    : 'Synthetic Student IDs only. '
          'Real attendance collection is not authorized.';

DashStatusColors dashStatusColors(ColorScheme scheme, DashStatus status) {
  final dark = scheme.brightness == Brightness.dark;
  switch (status) {
    case DashStatus.success:
      if (dark) {
        return const DashStatusColors(Color(0xFF203E2C), Color(0xFF9CE5B3));
      }
      return const DashStatusColors(Color(0xFFE6F3E9), Color(0xFF14633A));
    case DashStatus.info:
      if (dark) {
        return const DashStatusColors(Color(0xFF193647), Color(0xFF98D8F7));
      }
      return const DashStatusColors(Color(0xFFE6F4FB), Color(0xFF075B86));
    case DashStatus.warning:
      if (dark) {
        return const DashStatusColors(Color(0xFF392E17), Color(0xFFF3D37A));
      }
      return const DashStatusColors(Color(0xFFFFF4CE), Color(0xFF825A00));
    case DashStatus.error:
      final bg = scheme.errorContainer;
      return DashStatusColors(bg, scheme.onErrorContainer);
  }
}

ThemeData dashTheme(Brightness brightness) {
  final scheme = brightness == Brightness.dark ? _darkScheme : _lightScheme;
  final radius = BorderRadius.circular(12);
  final shape = RoundedRectangleBorder(borderRadius: radius);

  // The accent is readable on neutral surfaces. Filled controls use a
  // contrasting two-tone focus edge without changing their hit area.
  final brandFill = brightness == Brightness.dark
      ? const Color(0xFF7C3AED)
      : const Color(0xFF6D28D9);
  BorderSide? focusSide(Set<WidgetState> states, {bool filled = false}) {
    if (states.contains(WidgetState.disabled)) return null;
    if (states.contains(WidgetState.focused)) {
      return BorderSide(
        color: filled ? Colors.white : scheme.primary,
        width: 2,
      );
    }
    return null;
  }

  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: scheme.surfaceContainerLow,
    focusColor: scheme.primary,
    materialTapTargetSize: MaterialTapTargetSize.padded,
    visualDensity: VisualDensity.standard,
    appBarTheme: AppBarThemeData(
      backgroundColor: scheme.surface,
      foregroundColor: scheme.onSurface,
      surfaceTintColor: Colors.transparent,
    ),
    cardTheme: CardThemeData(
      color: scheme.surface,
      surfaceTintColor: Colors.transparent,
      shape: shape,
    ),
    filledButtonTheme: FilledButtonThemeData(
      style:
          FilledButton.styleFrom(
            shape: shape,
            backgroundColor: brandFill,
            foregroundColor: Colors.white,
          ).copyWith(
            side: WidgetStateProperty.resolveWith((states) {
              return focusSide(states, filled: true);
            }),
            backgroundBuilder: (context, states, child) {
              final focused = states.contains(WidgetState.focused);
              if (!focused || states.contains(WidgetState.disabled)) {
                return child!;
              }
              // A dark inner edge separates the white focus border from the
              // label area without changing layout or hit area.
              return Stack(
                fit: StackFit.passthrough,
                children: [
                  child!,
                  Positioned.fill(
                    child: IgnorePointer(
                      child: Padding(
                        padding: const EdgeInsets.all(2),
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            border: Border.all(
                              color: const Color(0xFF16151D),
                              width: 2,
                            ),
                            borderRadius: BorderRadius.circular(10),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(shape: shape).copyWith(
        side: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.disabled)) return null;
          return focusSide(states) ?? BorderSide(color: scheme.outline);
        }),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(shape: shape)
          .copyWith(side: WidgetStateProperty.resolveWith(focusSide)),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(minimumSize: const Size(48, 48)),
    ),
  );
}

/// Text and icon are mandatory; status color alone does not convey meaning.
class DashNotice extends StatelessWidget {
  const DashNotice({
    super.key,
    required this.status,
    required this.icon,
    required this.title,
    required this.message,
  });

  final DashStatus status;
  final IconData icon;
  final String title;
  final String message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = dashStatusColors(theme.colorScheme, status);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.background,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, color: colors.foreground),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: theme.textTheme.titleSmall?.copyWith(
                      color: colors.foreground,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    message,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: colors.foreground,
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

/// Neutral local asset; replace this file when approved branding arrives.
class DashBrand extends StatelessWidget {
  const DashBrand({super.key, required this.subtitle});

  final String subtitle;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Image.asset(
          'assets/dash-logo.png',
          width: 48,
          height: 48,
          excludeFromSemantics: true,
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('HNU DASH', style: text.titleLarge),
              Text(subtitle, style: text.bodyMedium),
            ],
          ),
        ),
      ],
    );
  }
}
