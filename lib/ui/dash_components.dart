import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../dash_theme.dart';

/// Official 4-color Google "G" sign-in mark rendered cleanly at any scale.
class GoogleGMark extends StatelessWidget {
  const GoogleGMark({super.key, this.size = 20});

  final double size;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size + 8,
      height: size + 8,
      decoration: const BoxDecoration(
        color: Colors.white,
        shape: BoxShape.circle,
      ),
      alignment: Alignment.center,
      child: CustomPaint(
        size: Size.square(size * 0.78),
        painter: const _GoogleGPainter(),
      ),
    );
  }
}

class _GoogleGPainter extends CustomPainter {
  const _GoogleGPainter();

  static const _blue = Color(0xFF4285F4);
  static const _red = Color(0xFFEA4335);
  static const _yellow = Color(0xFFFBBC05);
  static const _green = Color(0xFF34A853);

  @override
  void paint(Canvas canvas, Size size) {
    final s = math.min(size.width, size.height);
    final stroke = s * 0.21;
    final radius = (s - stroke) / 2;
    final center = Offset(size.width / 2, size.height / 2);
    final rect = Rect.fromCircle(center: center, radius: radius);

    Paint arcPaint(Color color) => Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.butt;

    // Red top-left to top-right arc.
    canvas.drawArc(rect, -2.55, 1.85, false, arcPaint(_red));
    // Yellow left arc.
    canvas.drawArc(rect, 2.55, 1.18, false, arcPaint(_yellow));
    // Green bottom arc.
    canvas.drawArc(rect, 0.72, 1.86, false, arcPaint(_green));
    // Blue lower-right arc.
    canvas.drawArc(rect, -0.05, 0.80, false, arcPaint(_blue));

    // Horizontal crossbar of the "G".
    final barPaint = Paint()
      ..color = _blue
      ..style = PaintingStyle.fill;
    final barHeight = stroke;
    canvas.drawRect(
      Rect.fromLTWH(
        center.dx - stroke * 0.05,
        center.dy - barHeight / 2,
        radius + stroke / 2 + stroke * 0.05,
        barHeight,
      ),
      barPaint,
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

/// Semantic pill with mandatory icon + text (never color alone).
class DashStatusPill extends StatelessWidget {
  const DashStatusPill({
    super.key,
    required this.status,
    required this.icon,
    required this.label,
    this.useBrand = false,
  });

  final DashStatus status;
  final IconData icon;
  final String label;
  final bool useBrand;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final colors = useBrand
        ? DashStatusColors(scheme.primaryContainer, scheme.onPrimaryContainer)
        : dashStatusColors(scheme, status);

    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.background,
        borderRadius: BorderRadius.circular(DashRadius.pill),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: DashSpace.md - 2,
          vertical: DashSpace.xs + 1,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 14, color: colors.foreground),
            const SizedBox(width: 5),
            Flexible(
              child: Text(
                label,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: colors.foreground,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Direction tag for checkpoints (IN / OUT).
class DashDirectionBadge extends StatelessWidget {
  const DashDirectionBadge({super.key, required this.direction});

  final String direction;

  @override
  Widget build(BuildContext context) {
    final isIn = direction.toUpperCase() == 'IN';
    final theme = Theme.of(context);
    final colors = dashStatusColors(
      theme.colorScheme,
      isIn ? DashStatus.info : DashStatus.neutral,
    );
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.background,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
        child: Text(
          direction.toUpperCase(),
          style: theme.textTheme.labelSmall?.copyWith(
            color: colors.foreground,
            letterSpacing: 0.4,
          ),
        ),
      ),
    );
  }
}

/// Compact persistent closed-alpha / development disclosure strip.
/// Grows freely with accessibility text scaling and provides a >= 48dp tap area.
class DashAlphaStrip extends StatelessWidget {
  const DashAlphaStrip({super.key, this.detailText});

  final String? detailText;

  void _showDetails(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      builder: (sheetContext) {
        final theme = Theme.of(sheetContext);
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
              DashSpace.xl,
              0,
              DashSpace.xl,
              DashSpace.xxl,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                DashNotice(
                  status: DashStatus.warning,
                  icon: Icons.science_outlined,
                  title: evaluationTitle,
                  message: developmentOnlyMessage,
                ),
                const SizedBox(height: DashSpace.md),
                Text(
                  'Local scans save encrypted on this device and are not '
                  'finalized attendance. Official attendance is determined by '
                  'the Backend after sync and organizer finalization.',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: DashSpace.lg),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    onPressed: () => Navigator.of(sheetContext).pop(),
                    child: const Text('Got it'),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = dashStatusColors(theme.colorScheme, DashStatus.warning);
    return Material(
      color: colors.background,
      child: InkWell(
        onTap: () => _showDetails(context),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Container(
            width: double.infinity,
            decoration: BoxDecoration(
              border: Border(
                bottom: BorderSide(
                  color: colors.foreground.withValues(alpha: 0.16),
                ),
              ),
            ),
            padding: const EdgeInsets.symmetric(
              horizontal: DashSpace.lg,
              vertical: DashSpace.sm,
            ),
            child: Row(
              children: [
                Icon(
                  Icons.science_outlined,
                  size: 16,
                  color: colors.foreground,
                ),
                const SizedBox(width: DashSpace.sm),
                Expanded(
                  child: Text(
                    detailText ?? compactDisclosureText,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: colors.foreground,
                    ),
                  ),
                ),
                const SizedBox(width: DashSpace.sm),
                Icon(
                  Icons.info_outline_rounded,
                  size: 18,
                  color: colors.foreground,
                  semanticLabel: 'About $evaluationTitle',
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Clean section header with optional right-aligned metadata or action.
class DashSectionHeader extends StatelessWidget {
  const DashSectionHeader({super.key, required this.title, this.trailing});

  final String title;
  final String? trailing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: DashSpace.sm,
      runSpacing: DashSpace.xs,
      children: [
        Text(
          title,
          style: theme.textTheme.titleSmall?.copyWith(
            color: scheme.onSurfaceVariant,
            fontWeight: FontWeight.w700,
          ),
        ),
        if (trailing != null)
          Text(
            trailing!,
            style: theme.textTheme.bodySmall?.copyWith(
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
      ],
    );
  }
}

/// Structured event card supporting long names, clear hierarchy and actions.
class DashEventCard extends StatelessWidget {
  const DashEventCard({
    super.key,
    required this.title,
    required this.organization,
    required this.schedule,
    required this.primaryPill,
    this.secondaryPill,
    this.highlighted = false,
    this.onTap,
    this.primaryAction,
    this.secondaryAction,
    this.footerNote,
  });

  final String title;
  final String organization;
  final String schedule;
  final Widget primaryPill;
  final Widget? secondaryPill;
  final bool highlighted;
  final VoidCallback? onTap;
  final Widget? primaryAction;
  final Widget? secondaryAction;
  final String? footerNote;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final borderColor = highlighted
        ? scheme.primary.withValues(alpha: 0.45)
        : scheme.outlineVariant;

    final content = Padding(
      padding: const EdgeInsets.all(DashSpace.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: DashSpace.sm,
            runSpacing: DashSpace.xs,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [primaryPill, ?secondaryPill],
          ),
          const SizedBox(height: DashSpace.md - 2),
          Text(
            title,
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w700,
            ),
            softWrap: true,
          ),
          const SizedBox(height: DashSpace.sm),
          _MetaRow(icon: Icons.apartment_rounded, text: organization),
          const SizedBox(height: DashSpace.xs),
          _MetaRow(icon: Icons.schedule_rounded, text: schedule, tabular: true),
          if (footerNote != null) ...[
            const SizedBox(height: DashSpace.sm),
            Text(footerNote!, style: theme.textTheme.bodySmall),
          ],
          if (primaryAction != null || secondaryAction != null) ...[
            const SizedBox(height: DashSpace.md),
            LayoutBuilder(
              builder: (context, constraints) {
                final textScale = MediaQuery.textScalerOf(context).scale(14);
                final stackActions =
                    constraints.maxWidth < 300 || textScale >= 20;
                if (primaryAction != null && secondaryAction != null) {
                  if (stackActions) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        primaryAction!,
                        const SizedBox(height: DashSpace.sm),
                        secondaryAction!,
                      ],
                    );
                  }
                  return Row(
                    children: [
                      Expanded(child: primaryAction!),
                      const SizedBox(width: DashSpace.sm),
                      secondaryAction!,
                    ],
                  );
                }
                return SizedBox(
                  width: double.infinity,
                  child: primaryAction ?? secondaryAction!,
                );
              },
            ),
          ],
        ],
      ),
    );

    return Card(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(DashRadius.lg),
        side: BorderSide(color: borderColor, width: highlighted ? 1.5 : 1),
      ),
      clipBehavior: Clip.antiAlias,
      child: onTap == null ? content : InkWell(onTap: onTap, child: content),
    );
  }
}

class _MetaRow extends StatelessWidget {
  const _MetaRow({
    required this.icon,
    required this.text,
    this.tabular = false,
  });

  final IconData icon;
  final String text;
  final bool tabular;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Icon(icon, size: 15, color: scheme.onSurfaceVariant),
        ),
        const SizedBox(width: DashSpace.sm - 1),
        Expanded(
          child: Text(
            text,
            style: theme.textTheme.bodySmall?.copyWith(
              fontFeatures: tabular
                  ? const [FontFeature.tabularFigures()]
                  : null,
            ),
            softWrap: true,
          ),
        ),
      ],
    );
  }
}

/// Tabular stat tile strip that adapts cleanly from 4-across to 2x2 on narrow
/// or scaled displays.
class DashMetricItem {
  const DashMetricItem({required this.label, required this.count, this.status});

  final String label;
  final int count;
  final DashStatus? status;
}

class DashMetricStrip extends StatelessWidget {
  const DashMetricStrip({super.key, required this.items});

  final List<DashMetricItem> items;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final scale = MediaQuery.textScalerOf(context).scale(14);
        final columns = (constraints.maxWidth < 310 || scale >= 19)
            ? 2
            : items.length;
        final itemWidth =
            (constraints.maxWidth - (DashSpace.sm * (columns - 1))) / columns;
        return Wrap(
          spacing: DashSpace.sm,
          runSpacing: DashSpace.sm,
          children: [
            for (final item in items)
              SizedBox(
                width: itemWidth,
                child: _MetricTile(item: item),
              ),
          ],
        );
      },
    );
  }
}

class _MetricTile extends StatelessWidget {
  const _MetricTile({required this.item});

  final DashMetricItem item;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final activeColors = item.status != null && item.count > 0
        ? dashStatusColors(scheme, item.status!)
        : null;
    final bg = activeColors?.background ?? scheme.surfaceContainer;
    final valueColor = activeColors?.foreground ?? scheme.onSurface;
    final labelColor = activeColors?.foreground ?? scheme.onSurfaceVariant;

    return DecoratedBox(
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(DashRadius.md),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: DashSpace.sm,
          vertical: DashSpace.md - 2,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '${item.count}',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
                color: valueColor,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            const SizedBox(height: 2),
            Text(
              item.label,
              textAlign: TextAlign.center,
              style: theme.textTheme.labelSmall?.copyWith(
                color: labelColor,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Selectable checkpoint card with >= 48dp target, IN/OUT badge, and clear state.
class DashCheckpointCard extends StatelessWidget {
  const DashCheckpointCard({
    super.key,
    required this.label,
    required this.direction,
    required this.windowLabel,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final String direction;
  final String windowLabel;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Semantics(
      selected: selected,
      button: true,
      child: Card(
        color: selected
            ? scheme.primaryContainer.withValues(alpha: 0.45)
            : scheme.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(DashRadius.md),
          side: BorderSide(
            color: selected ? scheme.primary : scheme.outlineVariant,
            width: selected ? 1.5 : 1,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 56),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: DashSpace.lg,
                vertical: DashSpace.md,
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Wrap(
                          spacing: DashSpace.sm,
                          runSpacing: DashSpace.xs,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                              label,
                              style: theme.textTheme.titleSmall?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            DashDirectionBadge(direction: direction),
                          ],
                        ),
                        const SizedBox(height: DashSpace.xs),
                        Text(
                          windowLabel,
                          style: theme.textTheme.bodySmall?.copyWith(
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: DashSpace.md),
                  Icon(
                    selected
                        ? Icons.check_circle_rounded
                        : Icons.radio_button_unchecked_rounded,
                    color: selected ? scheme.primary : scheme.outline,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Layout-matched skeleton card that respects reduced-motion accessibility.
class DashSkeletonCard extends StatelessWidget {
  const DashSkeletonCard({super.key});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final block = scheme.surfaceContainerHighest;
    final accent = scheme.surfaceContainer;
    return ExcludeSemantics(
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(DashSpace.lg),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  _SkeletonBar(width: 96, height: 22, color: block, radius: 99),
                  _SkeletonBar(width: 68, height: 22, color: block, radius: 99),
                ],
              ),
              const SizedBox(height: DashSpace.md),
              _SkeletonBar(width: 210, height: 18, color: block),
              const SizedBox(height: DashSpace.sm),
              _SkeletonBar(width: 150, height: 13, color: accent),
              const SizedBox(height: 6),
              _SkeletonBar(width: 180, height: 13, color: accent),
              const SizedBox(height: DashSpace.md),
              _SkeletonBar(
                width: double.infinity,
                height: 44,
                color: accent,
                radius: DashRadius.md,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SkeletonBar extends StatelessWidget {
  const _SkeletonBar({
    required this.width,
    required this.height,
    required this.color,
    this.radius = 6,
  });

  final double width;
  final double height;
  final Color color;
  final double radius;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(radius),
      ),
    );
  }
}

/// Concise empty or error state card with clear icon, title, body, and action.
class DashStateCard extends StatelessWidget {
  const DashStateCard({
    super.key,
    required this.icon,
    required this.title,
    required this.message,
    this.status = DashStatus.neutral,
    this.useBrandIcon = false,
    this.action,
    this.messageKey,
  });

  final IconData icon;
  final String title;
  final String message;
  final DashStatus status;
  final bool useBrandIcon;
  final Widget? action;
  final Key? messageKey;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final colors = useBrandIcon
        ? DashStatusColors(scheme.primaryContainer, scheme.onPrimaryContainer)
        : dashStatusColors(scheme, status);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(DashSpace.xxl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(
                color: colors.background,
                borderRadius: BorderRadius.circular(DashRadius.md),
              ),
              alignment: Alignment.center,
              child: Icon(icon, color: colors.foreground, size: 24),
            ),
            const SizedBox(height: DashSpace.md),
            Text(
              title,
              textAlign: TextAlign.center,
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: DashSpace.xs + 2),
            Text(
              message,
              key: messageKey,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            if (action != null) ...[
              const SizedBox(height: DashSpace.lg),
              action!,
            ],
          ],
        ),
      ),
    );
  }
}

/// Collapsible support & technical metadata card (UUIDs, device limits, copy).
class DashTechnicalDisclosure extends StatelessWidget {
  const DashTechnicalDisclosure({
    super.key,
    required this.rows,
    this.title = 'Support & technical details',
    this.initiallyExpanded = false,
  });

  final String title;
  final List<({String label, String value, bool copyable})> rows;
  final bool initiallyExpanded;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Card(
      clipBehavior: Clip.antiAlias,
      child: Theme(
        data: theme.copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          initiallyExpanded: initiallyExpanded,
          tilePadding: const EdgeInsets.symmetric(
            horizontal: DashSpace.lg,
            vertical: DashSpace.xs,
          ),
          childrenPadding: const EdgeInsets.fromLTRB(
            DashSpace.lg,
            0,
            DashSpace.lg,
            DashSpace.lg,
          ),
          leading: Icon(
            Icons.tune_rounded,
            size: 20,
            color: scheme.onSurfaceVariant,
          ),
          title: Text(
            title,
            style: theme.textTheme.titleSmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
          children: [
            const Divider(),
            const SizedBox(height: DashSpace.sm),
            for (final row in rows)
              Padding(
                padding: const EdgeInsets.only(bottom: DashSpace.sm),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(row.label, style: theme.textTheme.bodySmall),
                          const SizedBox(height: 2),
                          SelectableText(
                            row.value,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: scheme.onSurface,
                              fontWeight: FontWeight.w600,
                              fontFamily: row.copyable ? 'monospace' : null,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (row.copyable)
                      IconButton(
                        tooltip: 'Copy ${row.label}',
                        icon: const Icon(Icons.copy_rounded, size: 18),
                        onPressed: () {
                          Clipboard.setData(ClipboardData(text: row.value));
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text('Copied ${row.label}.')),
                          );
                        },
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

/// Clean key-value summary surface used in confirmation sheets & cards.
class DashSummaryBox extends StatelessWidget {
  const DashSummaryBox({super.key, required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: scheme.surfaceContainer,
        borderRadius: BorderRadius.circular(DashRadius.md),
      ),
      child: Padding(
        padding: const EdgeInsets.all(DashSpace.md + 2),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: children,
        ),
      ),
    );
  }
}

class DashKeyValueRow extends StatelessWidget {
  const DashKeyValueRow({
    super.key,
    required this.label,
    required this.value,
    this.highlight = false,
  });

  final String label;
  final String value;
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: theme.textTheme.bodySmall),
          const SizedBox(width: DashSpace.md),
          Expanded(
            child: Align(
              alignment: Alignment.centerRight,
              child: highlight
                  ? DecoratedBox(
                      decoration: BoxDecoration(
                        color: scheme.primaryContainer,
                        borderRadius: BorderRadius.circular(DashRadius.sm),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        child: Text(
                          value,
                          textAlign: TextAlign.right,
                          style: theme.textTheme.titleMedium?.copyWith(
                            color: scheme.onPrimaryContainer,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 1.0,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                    )
                  : Text(
                      value,
                      textAlign: TextAlign.right,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
            ),
          ),
        ],
      ),
    );
  }
}
