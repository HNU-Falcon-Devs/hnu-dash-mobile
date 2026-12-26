import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'development_scan_policy.dart';

const _months = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

DateTime _toManila(DateTime time) => time.toUtc().add(const Duration(hours: 8));

String _pad2(int value) => value.toString().padLeft(2, '0');

String manilaTime(DateTime time) {
  final date = _toManila(time);
  return '${date.year}-${_pad2(date.month)}-${_pad2(date.day)} '
      '${_pad2(date.hour)}:${_pad2(date.minute)} PHT';
}

/// Concise human-readable schedule window in Asia/Manila time (PHT).
String manilaWindow(DateTime start, DateTime end) {
  final s = _toManila(start);
  final e = _toManila(end);
  final startClock = '${_pad2(s.hour)}:${_pad2(s.minute)}';
  final endClock = '${_pad2(e.hour)}:${_pad2(e.minute)}';
  final sameDay = s.year == e.year && s.month == e.month && s.day == e.day;
  if (sameDay) {
    return '${_months[s.month - 1]} ${s.day}, ${s.year} · '
        '$startClock – $endClock PHT';
  }
  return '${_months[s.month - 1]} ${s.day}, $startClock – '
      '${_months[e.month - 1]} ${e.day}, $endClock PHT';
}

String manilaShortClock(DateTime time) {
  final d = _toManila(time);
  return '${_pad2(d.hour)}:${_pad2(d.minute)} PHT';
}

/// Shared 4/8dp layout spacing tokens.
abstract final class DashSpace {
  static const double xs = 4;
  static const double sm = 8;
  static const double md = 12;
  static const double lg = 16;
  static const double xl = 20;
  static const double xxl = 24;
  static const double xxxl = 32;
}

/// Shared corner radii aligned across cards, controls, badges and sheets.
abstract final class DashRadius {
  static const double sm = 8;
  static const double md = 12;
  static const double lg = 16;
  static const double xl = 24;
  static const double pill = 999;
}

// Exact DASH Web brand & surface palette (hnu-dash-web/src/app/globals.css).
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
  outline: Color(0xFF787587),
  outlineVariant: Color(0xFFE4E2EE),
  surfaceContainer: Color(0xFFF3F2F8),
  surfaceContainerHigh: Color(0xFFEFEDF5),
  surfaceContainerHighest: Color(0xFFE9E7F2),
  surfaceContainerLow: Color(0xFFFAFAFC),
  surfaceContainerLowest: Color(0xFFFFFFFF),
  primaryContainer: Color(0xFFEDE9FE),
  onPrimaryContainer: Color(0xFF5B21B6),
  secondaryContainer: Color(0xFFF3F2F8),
  onSecondaryContainer: Color(0xFF423F50),
  tertiaryContainer: Color(0xFFEDE9FE),
  onTertiaryContainer: Color(0xFF5B21B6),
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
  outline: Color(0xFF807C92),
  outlineVariant: Color(0xFF2E2C3B),
  surfaceContainer: Color(0xFF252330),
  surfaceContainerHigh: Color(0xFF2B2938),
  surfaceContainerHighest: Color(0xFF333142),
  surfaceContainerLow: Color(0xFF121216),
  surfaceContainerLowest: Color(0xFF121216),
  primaryContainer: Color(0xFF2D2246),
  onPrimaryContainer: Color(0xFFDDD6FE),
  secondaryContainer: Color(0xFF252330),
  onSecondaryContainer: Color(0xFFE7E5F0),
  tertiaryContainer: Color(0xFF2D2246),
  onTertiaryContainer: Color(0xFFDDD6FE),
  inverseSurface: Color(0xFFF4F3F8),
  onInverseSurface: Color(0xFF1B1A22),
  inversePrimary: Color(0xFF6D28D9),
  surfaceTint: Colors.transparent,
);

enum DashStatus { success, info, warning, error, neutral }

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

const compactDisclosureText = closedAlpha
    ? 'Closed alpha · Simulated attendance only'
    : 'Development build · Synthetic IDs only';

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
      return DashStatusColors(scheme.errorContainer, scheme.onErrorContainer);
    case DashStatus.neutral:
      if (dark) {
        return const DashStatusColors(Color(0xFF2A2835), Color(0xFFC4C1D4));
      }
      return const DashStatusColors(Color(0xFFF1EFF6), Color(0xFF4F4C5E));
  }
}

/// Soft brand-tinted button style for secondary filled actions (e.g. Prepare
/// offline, Open sync & status) so primary vs. secondary CTAs remain distinct
/// despite the shared [FilledButtonThemeData] solid brand fill.
ButtonStyle dashTonalButtonStyle(ColorScheme scheme) {
  return FilledButton.styleFrom(
    backgroundColor: scheme.primaryContainer,
    foregroundColor: scheme.onPrimaryContainer,
  );
}

ThemeData dashTheme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final scheme = dark ? _darkScheme : _lightScheme;
  final buttonRadius = BorderRadius.circular(DashRadius.md);
  final buttonShape = RoundedRectangleBorder(borderRadius: buttonRadius);
  final cardShape = RoundedRectangleBorder(
    borderRadius: BorderRadius.circular(DashRadius.lg),
    side: BorderSide(color: scheme.outlineVariant),
  );

  // Exact DASH Web primary action fill (#6D28D9 light, #7C3AED dark).
  final brandFill = dark ? const Color(0xFF7C3AED) : const Color(0xFF6D28D9);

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

  final baseText =
      (dark ? Typography.material2021().white : Typography.material2021().black)
          .apply(bodyColor: scheme.onSurface, displayColor: scheme.onSurface);

  final textTheme = baseText.copyWith(
    headlineMedium: baseText.headlineMedium?.copyWith(
      fontSize: 26,
      fontWeight: FontWeight.w700,
      letterSpacing: -0.4,
      height: 1.2,
    ),
    headlineSmall: baseText.headlineSmall?.copyWith(
      fontSize: 22,
      fontWeight: FontWeight.w700,
      letterSpacing: -0.3,
      height: 1.25,
    ),
    titleLarge: baseText.titleLarge?.copyWith(
      fontSize: 19,
      fontWeight: FontWeight.w700,
      letterSpacing: -0.2,
      height: 1.25,
    ),
    titleMedium: baseText.titleMedium?.copyWith(
      fontSize: 16,
      fontWeight: FontWeight.w600,
      letterSpacing: -0.1,
      height: 1.3,
    ),
    titleSmall: baseText.titleSmall?.copyWith(
      fontSize: 14,
      fontWeight: FontWeight.w600,
      height: 1.35,
    ),
    bodyLarge: baseText.bodyLarge?.copyWith(
      fontSize: 15,
      fontWeight: FontWeight.w400,
      height: 1.45,
    ),
    bodyMedium: baseText.bodyMedium?.copyWith(
      fontSize: 14,
      fontWeight: FontWeight.w400,
      height: 1.4,
    ),
    bodySmall: baseText.bodySmall?.copyWith(
      fontSize: 12.5,
      fontWeight: FontWeight.w400,
      color: scheme.onSurfaceVariant,
      height: 1.35,
    ),
    labelLarge: baseText.labelLarge?.copyWith(
      fontSize: 14,
      fontWeight: FontWeight.w600,
      letterSpacing: 0.1,
    ),
    labelMedium: baseText.labelMedium?.copyWith(
      fontSize: 12,
      fontWeight: FontWeight.w600,
      letterSpacing: 0.2,
    ),
    labelSmall: baseText.labelSmall?.copyWith(
      fontSize: 11,
      fontWeight: FontWeight.w700,
      letterSpacing: 0.3,
    ),
  );

  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    textTheme: textTheme,
    scaffoldBackgroundColor: scheme.surfaceContainerLow,
    focusColor: scheme.primary,
    materialTapTargetSize: MaterialTapTargetSize.padded,
    visualDensity: VisualDensity.standard,
    dividerTheme: DividerThemeData(
      color: scheme.outlineVariant,
      thickness: 1,
      space: 1,
    ),
    appBarTheme: AppBarThemeData(
      backgroundColor: scheme.surface,
      foregroundColor: scheme.onSurface,
      surfaceTintColor: Colors.transparent,
      systemOverlayStyle:
          (dark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark)
              .copyWith(
                statusBarColor: Colors.transparent,
                systemNavigationBarColor: Colors.transparent,
                systemNavigationBarIconBrightness: dark
                    ? Brightness.light
                    : Brightness.dark,
              ),
      elevation: 0,
      scrolledUnderElevation: 0.5,
      titleTextStyle: textTheme.titleLarge,
      shape: Border(bottom: BorderSide(color: scheme.outlineVariant)),
    ),
    cardTheme: CardThemeData(
      color: scheme.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: cardShape,
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: scheme.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      height: 72,
      indicatorColor: scheme.primaryContainer,
      iconTheme: WidgetStateProperty.resolveWith((states) {
        final selected = states.contains(WidgetState.selected);
        return IconThemeData(
          size: 24,
          color: selected ? scheme.onPrimaryContainer : scheme.onSurfaceVariant,
        );
      }),
      labelTextStyle: WidgetStateProperty.resolveWith((states) {
        final selected = states.contains(WidgetState.selected);
        return textTheme.labelMedium?.copyWith(
          fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
          color: selected ? scheme.primary : scheme.onSurfaceVariant,
        );
      }),
    ),
    navigationRailTheme: NavigationRailThemeData(
      backgroundColor: scheme.surface,
      indicatorColor: scheme.primaryContainer,
      selectedIconTheme: IconThemeData(color: scheme.onPrimaryContainer),
      unselectedIconTheme: IconThemeData(color: scheme.onSurfaceVariant),
      selectedLabelTextStyle: textTheme.labelMedium?.copyWith(
        fontWeight: FontWeight.w700,
        color: scheme.primary,
      ),
      unselectedLabelTextStyle: textTheme.labelMedium?.copyWith(
        color: scheme.onSurfaceVariant,
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style:
          FilledButton.styleFrom(
            shape: buttonShape,
            minimumSize: const Size(48, 48),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            backgroundColor: brandFill,
            foregroundColor: Colors.white,
            textStyle: textTheme.labelLarge,
          ).copyWith(
            side: WidgetStateProperty.resolveWith((states) {
              return focusSide(states, filled: true);
            }),
            backgroundBuilder: (context, states, child) {
              final focused = states.contains(WidgetState.focused);
              if (!focused || states.contains(WidgetState.disabled)) {
                return child!;
              }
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
      style:
          OutlinedButton.styleFrom(
            shape: buttonShape,
            minimumSize: const Size(48, 48),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            foregroundColor: scheme.onSurface,
            textStyle: textTheme.labelLarge,
          ).copyWith(
            side: WidgetStateProperty.resolveWith((states) {
              if (states.contains(WidgetState.disabled)) {
                return BorderSide(color: scheme.outlineVariant);
              }
              return focusSide(states) ?? BorderSide(color: scheme.outline);
            }),
          ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        shape: buttonShape,
        minimumSize: const Size(48, 48),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        textStyle: textTheme.labelLarge,
      ).copyWith(side: WidgetStateProperty.resolveWith(focusSide)),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(minimumSize: const Size(48, 48)),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: scheme.surface,
      selectedColor: scheme.primaryContainer,
      secondarySelectedColor: scheme.primaryContainer,
      checkmarkColor: scheme.onPrimaryContainer,
      side: WidgetStateBorderSide.resolveWith((states) {
        if (states.contains(WidgetState.selected)) {
          return BorderSide(color: scheme.primary.withValues(alpha: 0.42));
        }
        return BorderSide(color: scheme.outlineVariant);
      }),
      shape: const StadiumBorder(),
      labelStyle: textTheme.labelMedium?.copyWith(color: scheme.onSurface),
      secondaryLabelStyle: textTheme.labelMedium?.copyWith(
        color: scheme.onPrimaryContainer,
        fontWeight: FontWeight.w700,
      ),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(
      color: scheme.primary,
      linearTrackColor: scheme.surfaceContainerHighest,
      circularTrackColor: scheme.surfaceContainerHighest,
    ),
    badgeTheme: BadgeThemeData(
      backgroundColor: scheme.error,
      textColor: scheme.onError,
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: scheme.surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(DashRadius.md),
        side: BorderSide(color: scheme.outlineVariant),
      ),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: scheme.surface,
      surfaceTintColor: Colors.transparent,
      dragHandleColor: scheme.outlineVariant,
      modalBarrierColor: Colors.black.withValues(alpha: dark ? 0.64 : 0.38),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(DashRadius.xl),
        ),
      ),
      showDragHandle: true,
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: scheme.surface,
      surfaceTintColor: Colors.transparent,
      barrierColor: Colors.black.withValues(alpha: dark ? 0.64 : 0.38),
      titleTextStyle: textTheme.titleLarge,
      contentTextStyle: textTheme.bodyMedium?.copyWith(
        color: scheme.onSurfaceVariant,
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(DashRadius.lg),
        side: BorderSide(color: scheme.outlineVariant),
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: scheme.surfaceContainerHigh,
      contentTextStyle: textTheme.bodyMedium?.copyWith(color: scheme.onSurface),
      actionTextColor: scheme.primary,
      elevation: 3,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(DashRadius.md),
        side: BorderSide(color: scheme.outlineVariant),
      ),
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
    this.messageKey,
    this.action,
  });

  final DashStatus status;
  final IconData icon;
  final String title;
  final String message;
  final Key? messageKey;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = dashStatusColors(theme.colorScheme, status);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.background,
        borderRadius: BorderRadius.circular(DashRadius.md),
        border: Border.all(color: colors.foreground.withValues(alpha: 0.18)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(DashSpace.lg),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, color: colors.foreground, size: 20),
            const SizedBox(width: DashSpace.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: theme.textTheme.titleSmall?.copyWith(
                      color: colors.foreground,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: DashSpace.xs),
                  Text(
                    message,
                    key: messageKey,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: colors.foreground,
                    ),
                  ),
                  if (action != null) ...[
                    const SizedBox(height: DashSpace.sm),
                    action!,
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Theme-aware official DASH logo tile selecting the light or dark asset
/// variant to preserve brand identity and contrast on every app surface.
class DashLogoMark extends StatelessWidget {
  const DashLogoMark({
    super.key,
    this.size = 48,
    this.borderRadius = DashRadius.md,
    this.showBorder = true,
  });

  static const lightAsset = 'assets/dash-logo-light.png';
  static const darkAsset = 'assets/dash-logo.png';

  final double size;
  final double borderRadius;
  final bool showBorder;

  static String assetForBrightness(Brightness brightness) =>
      brightness == Brightness.dark ? darkAsset : lightAsset;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = scheme.brightness == Brightness.dark;
    final asset = assetForBrightness(scheme.brightness);
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(borderRadius),
        border: showBorder
            ? Border.all(
                color: scheme.primary.withValues(alpha: dark ? 0.30 : 0.24),
                width: size >= 56 ? 1.5 : 1,
              )
            : null,
      ),
      clipBehavior: Clip.antiAlias,
      child: Image.asset(
        asset,
        width: size,
        height: size,
        fit: BoxFit.cover,
        excludeFromSemantics: true,
      ),
    );
  }
}

/// Official DASH brand mark paired with concise identity label.
class DashBrand extends StatelessWidget {
  const DashBrand({super.key, required this.subtitle});

  final String subtitle;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        const DashLogoMark(size: 48, borderRadius: DashRadius.md),
        const SizedBox(width: DashSpace.md),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('HNU DASH', style: text.titleLarge),
              Text(
                subtitle,
                style: text.bodyMedium?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
