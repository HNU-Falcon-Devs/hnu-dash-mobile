import 'package:flutter/material.dart';

// HNU-inspired application tokens, not official university brand specifications.
const _lightScheme = ColorScheme(
  brightness: Brightness.light,
  primary: Color(0xFF156438),
  onPrimary: Color(0xFFFFFFFF),
  secondary: Color(0xFF0D6490),
  onSecondary: Color(0xFFFFFFFF),
  tertiary: Color(0xFFF4D64D),
  onTertiary: Color(0xFF332900),
  error: Color(0xFFA52A31),
  onError: Color(0xFFFFFFFF),
  errorContainer: Color(0xFFFDEBEC),
  onErrorContainer: Color(0xFFA52A31),
  surface: Color(0xFFFFFFFF),
  onSurface: Color(0xFF19241E),
  onSurfaceVariant: Color(0xFF52635A),
  outline: Color(0xFF78877E),
  outlineVariant: Color(0xFFD5DED7),
  surfaceContainer: Color(0xFFEAF0EB),
  surfaceContainerHigh: Color(0xFFEAF0EB),
  surfaceContainerHighest: Color(0xFFEAF0EB),
  surfaceContainerLow: Color(0xFFF5F7F5),
  surfaceContainerLowest: Color(0xFFFFFFFF),
  primaryContainer: Color(0xFFEAF0EB),
  onPrimaryContainer: Color(0xFF156438),
  secondaryContainer: Color(0xFFE6F4FB),
  onSecondaryContainer: Color(0xFF075B86),
  tertiaryContainer: Color(0xFFF4D64D),
  onTertiaryContainer: Color(0xFF332900),
  inverseSurface: Color(0xFF19241E),
  onInverseSurface: Color(0xFFFFFFFF),
  inversePrimary: Color(0xFF7CD8A1),
  surfaceTint: Colors.transparent,
);

const _darkScheme = ColorScheme(
  brightness: Brightness.dark,
  primary: Color(0xFF7CD8A1),
  onPrimary: Color(0xFF10291C),
  secondary: Color(0xFF78C8F0),
  onSecondary: Color(0xFF10222D),
  tertiary: Color(0xFFE8CD65),
  onTertiary: Color(0xFF332900),
  error: Color(0xFFFFB4B8),
  onError: Color(0xFF1B241E),
  errorContainer: Color(0xFF48252A),
  onErrorContainer: Color(0xFFFFB4B8),
  surface: Color(0xFF1B241E),
  onSurface: Color(0xFFE7EEE9),
  onSurfaceVariant: Color(0xFFAABAB0),
  outline: Color(0xFF75877B),
  outlineVariant: Color(0xFF35453A),
  surfaceContainer: Color(0xFF253129),
  surfaceContainerHigh: Color(0xFF253129),
  surfaceContainerHighest: Color(0xFF253129),
  surfaceContainerLow: Color(0xFF131A16),
  surfaceContainerLowest: Color(0xFF131A16),
  primaryContainer: Color(0xFF253129),
  onPrimaryContainer: Color(0xFF7CD8A1),
  secondaryContainer: Color(0xFF193647),
  onSecondaryContainer: Color(0xFF98D8F7),
  tertiaryContainer: Color(0xFFE8CD65),
  onTertiaryContainer: Color(0xFF332900),
  inverseSurface: Color(0xFFE7EEE9),
  onInverseSurface: Color(0xFF1B241E),
  inversePrimary: Color(0xFF156438),
  surfaceTint: Colors.transparent,
);

enum DashStatus { success, info, warning, error }

class DashStatusColors {
  const DashStatusColors(this.background, this.foreground);

  final Color background;
  final Color foreground;
}

const developmentOnlyMessage =
    'Synthetic Student IDs only. '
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
      final bg = scheme.secondaryContainer;
      return DashStatusColors(bg, scheme.onSecondaryContainer);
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

  // Blue is the focus role on neutral surfaces. On filled controls use a
  // contrasting inner edge as well: blue alone cannot distinguish green focus.
  BorderSide? focusSide(Set<WidgetState> states, {bool filled = false}) {
    if (states.contains(WidgetState.disabled)) return null;
    if (states.contains(WidgetState.focused)) {
      return BorderSide(
        color: filled ? scheme.onPrimary : scheme.secondary,
        width: 2,
      );
    }
    return null;
  }

  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: scheme.surfaceContainerLow,
    focusColor: scheme.secondary,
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
      style: FilledButton.styleFrom(shape: shape).copyWith(
        side: WidgetStateProperty.resolveWith((states) {
          return focusSide(states, filled: true);
        }),
        backgroundBuilder: (context, states, child) {
          final focused = states.contains(WidgetState.focused);
          if (!focused || states.contains(WidgetState.disabled)) {
            return child!;
          }
          // The neutral Material side separates the blue inner ring from
          // the green fill. The overlay does not change layout or hit area.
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
                        border: Border.all(color: scheme.secondary, width: 2),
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
      style: TextButton.styleFrom(shape: shape).copyWith(
        side: WidgetStateProperty.resolveWith(focusSide),
      ),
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
