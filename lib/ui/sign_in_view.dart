import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../dash_theme.dart';
import 'dash_components.dart';

/// Branded Google-only sign-in screen for verified @hnu.edu.ph Staff accounts.
class DashSignInView extends StatelessWidget {
  const DashSignInView({
    super.key,
    required this.busy,
    required this.onSignIn,
    this.error,
  });

  final bool busy;
  final VoidCallback onSignIn;
  final String? error;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dark = scheme.brightness == Brightness.dark;
    final topTint = dark ? const Color(0xFF1F1833) : const Color(0xFFF3EEFE);
    final overlayStyle =
        (dark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark)
            .copyWith(
              statusBarColor: Colors.transparent,
              systemNavigationBarColor: Colors.transparent,
              systemNavigationBarIconBrightness: dark
                  ? Brightness.light
                  : Brightness.dark,
            );

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: overlayStyle,
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            stops: const [0.0, 0.38, 1.0],
            colors: [
              topTint,
              theme.scaffoldBackgroundColor,
              theme.scaffoldBackgroundColor,
            ],
          ),
        ),
        child: SafeArea(
          child: LayoutBuilder(
            builder: (context, constraints) {
              return SingleChildScrollView(
                padding: const EdgeInsets.symmetric(
                  horizontal: DashSpace.xxl,
                  vertical: DashSpace.xl,
                ),
                child: Center(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: 440,
                      minHeight: constraints.maxHeight - (DashSpace.xl * 2),
                    ),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const SizedBox(height: DashSpace.lg),
                            const DashLogoMark(
                              size: 64,
                              borderRadius: DashRadius.lg,
                            ),
                            const SizedBox(height: DashSpace.lg),
                            Text(
                              'HNU DASH',
                              style: theme.textTheme.labelMedium?.copyWith(
                                color: scheme.primary,
                                fontWeight: FontWeight.w700,
                                letterSpacing: 0.8,
                              ),
                            ),
                            const SizedBox(height: DashSpace.xs),
                            Text(
                              'Staff Attendance',
                              style: theme.textTheme.headlineMedium,
                            ),
                            const SizedBox(height: DashSpace.sm),
                            Text(
                              'Prepare assigned events, scan student IDs offline, '
                              'and sync evidence securely.',
                              style: theme.textTheme.bodyLarge?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            vertical: DashSpace.xxl,
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Card(
                                child: Padding(
                                  padding: const EdgeInsets.all(DashSpace.xl),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      Text(
                                        'Staff sign-in',
                                        style: theme.textTheme.titleMedium
                                            ?.copyWith(
                                              fontWeight: FontWeight.w700,
                                            ),
                                      ),
                                      const SizedBox(height: DashSpace.md),
                                      DecoratedBox(
                                        decoration: BoxDecoration(
                                          color: scheme.surfaceContainer,
                                          borderRadius: BorderRadius.circular(
                                            DashRadius.md,
                                          ),
                                        ),
                                        child: Padding(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: DashSpace.md,
                                            vertical: DashSpace.md - 2,
                                          ),
                                          child: Row(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Padding(
                                                padding: const EdgeInsets.only(
                                                  top: 1,
                                                ),
                                                child: Icon(
                                                  Icons.verified_user_outlined,
                                                  size: 18,
                                                  color: scheme.primary,
                                                ),
                                              ),
                                              const SizedBox(
                                                width: DashSpace.sm,
                                              ),
                                              Expanded(
                                                child: Text(
                                                  'Use your verified '
                                                  '@hnu.edu.ph Google account.',
                                                  style: theme
                                                      .textTheme
                                                      .bodySmall
                                                      ?.copyWith(
                                                        color: scheme.onSurface,
                                                      ),
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                      const SizedBox(height: DashSpace.lg),
                                      FilledButton(
                                        onPressed: busy ? null : onSignIn,
                                        style: FilledButton.styleFrom(
                                          minimumSize: const Size(48, 52),
                                        ),
                                        child: Row(
                                          mainAxisAlignment:
                                              MainAxisAlignment.center,
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            if (busy)
                                              const SizedBox(
                                                width: 20,
                                                height: 20,
                                                child:
                                                    CircularProgressIndicator(
                                                      strokeWidth: 2.2,
                                                      color: Colors.white,
                                                    ),
                                              )
                                            else
                                              const GoogleGMark(size: 18),
                                            const SizedBox(width: DashSpace.md),
                                            const Flexible(
                                              child: Text(
                                                'Continue with Google',
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      if (busy) ...[
                                        const SizedBox(height: DashSpace.md),
                                        Semantics(
                                          liveRegion: true,
                                          child: Text(
                                            'Starting Google sign-in…',
                                            textAlign: TextAlign.center,
                                            style: theme.textTheme.bodySmall,
                                          ),
                                        ),
                                      ],
                                      if (error != null) ...[
                                        const SizedBox(height: DashSpace.md),
                                        Semantics(
                                          liveRegion: true,
                                          child: DashNotice(
                                            status: DashStatus.error,
                                            icon: Icons.error_outline_rounded,
                                            title: 'Sign-in unavailable',
                                            message: error!,
                                            action: SizedBox.shrink(
                                              key: const Key('workspace-error'),
                                            ),
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                              ),
                              const SizedBox(height: DashSpace.lg),
                              const DashNotice(
                                status: DashStatus.warning,
                                icon: Icons.science_outlined,
                                title: evaluationTitle,
                                message: developmentOnlyMessage,
                              ),
                            ],
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.only(bottom: DashSpace.sm),
                          child: Text(
                            'Need event staff access? Ask your organization Head.',
                            textAlign: TextAlign.center,
                            style: theme.textTheme.bodySmall,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}
