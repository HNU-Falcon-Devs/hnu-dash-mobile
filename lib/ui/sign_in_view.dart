import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../dash_theme.dart';
import 'dash_components.dart';

/// Animated minimalist Google-only sign-in screen matching the accepted UX2
/// design: the seamless DASH mark pans upward from the splash position while
/// the single Google sign-in button appears in the center, with meaningful
/// authentication error feedback anchored cleanly beneath it.
class DashSignInView extends StatefulWidget {
  const DashSignInView({
    super.key,
    required this.busy,
    required this.onSignIn,
    this.errorTitle,
    this.error,
    this.animateEntrance = true,
  });

  final bool busy;
  final VoidCallback onSignIn;
  final String? errorTitle;
  final String? error;
  final bool animateEntrance;

  @override
  State<DashSignInView> createState() => _DashSignInViewState();
}

class _DashSignInViewState extends State<DashSignInView>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _logoSlide;
  late final Animation<double> _logoScale;
  late final Animation<double> _actionFade;
  late final Animation<double> _actionSlide;
  bool _started = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 680),
    );
    final curve = CurvedAnimation(
      parent: _controller,
      curve: Curves.easeOutCubic,
    );
    _logoSlide = Tween<double>(begin: 1.0, end: 0.0).animate(curve);
    _logoScale = Tween<double>(begin: 1.12, end: 1.0).animate(curve);
    _actionFade = CurvedAnimation(
      parent: _controller,
      curve: const Interval(0.32, 1.0, curve: Curves.easeOut),
    );
    _actionSlide = Tween<double>(begin: 24.0, end: 0.0).animate(
      CurvedAnimation(
        parent: _controller,
        curve: const Interval(0.24, 1.0, curve: Curves.easeOutCubic),
      ),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    final disableAnim =
        !widget.animateEntrance || MediaQuery.disableAnimationsOf(context);
    if (disableAnim) {
      _controller.value = 1.0;
    } else {
      _controller.forward();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dark = scheme.brightness == Brightness.dark;
    final canvas = theme.scaffoldBackgroundColor;
    final overlayStyle =
        (dark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark)
            .copyWith(
              statusBarColor: Colors.transparent,
              systemNavigationBarColor: Colors.transparent,
              systemNavigationBarIconBrightness: dark
                  ? Brightness.light
                  : Brightness.dark,
            );

    final buttonBg = dark ? const Color(0xFF23212D) : Colors.white;
    final buttonBorder = dark
        ? const Color(0xFF3B384C)
        : const Color(0xFFD8D5E6);

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: overlayStyle,
      child: ColoredBox(
        color: canvas,
        child: SafeArea(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final compactHeight = constraints.maxHeight < 560;
              final topSpacer = compactHeight
                  ? DashSpace.lg
                  : (constraints.maxHeight * 0.18).clamp(36.0, 150.0);
              final panDistance = compactHeight ? 28.0 : 64.0;

              return SingleChildScrollView(
                padding: const EdgeInsets.symmetric(
                  horizontal: DashSpace.xxl,
                  vertical: DashSpace.xl,
                ),
                child: Center(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: 400,
                      minHeight: (constraints.maxHeight - (DashSpace.xl * 2))
                          .clamp(0.0, double.infinity),
                    ),
                    child: AnimatedBuilder(
                      animation: _controller,
                      builder: (context, _) {
                        return Column(
                          mainAxisAlignment: MainAxisAlignment.start,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            SizedBox(height: topSpacer),
                            Center(
                              child: Transform.translate(
                                offset: Offset(
                                  0,
                                  _logoSlide.value * panDistance,
                                ),
                                child: Transform.scale(
                                  scale: _logoScale.value,
                                  child: const DashSplashMark(size: 88),
                                ),
                              ),
                            ),
                            const SizedBox(height: DashSpace.lg),
                            Text(
                              'HNU DASH',
                              textAlign: TextAlign.center,
                              style: theme.textTheme.headlineMedium?.copyWith(
                                color: scheme.primary,
                              ),
                            ),
                            const SizedBox(height: DashSpace.xs + 2),
                            Text(
                              'Use your verified @hnu.edu.ph Google Workspace account.',
                              textAlign: TextAlign.center,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                            SizedBox(
                              height: compactHeight
                                  ? DashSpace.xl
                                  : DashSpace.xxxl,
                            ),
                            Opacity(
                              opacity: _actionFade.value,
                              child: Transform.translate(
                                offset: Offset(0, _actionSlide.value),
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    FilledButton(
                                      key: const Key('google-sign-in-button'),
                                      onPressed: widget.busy
                                          ? null
                                          : widget.onSignIn,
                                      style: FilledButton.styleFrom(
                                        minimumSize: const Size(48, 54),
                                        backgroundColor: buttonBg,
                                        foregroundColor: scheme.onSurface,
                                        disabledBackgroundColor: buttonBg
                                            .withValues(alpha: 0.72),
                                        disabledForegroundColor:
                                            scheme.onSurfaceVariant,
                                        side: BorderSide(color: buttonBorder),
                                        elevation: dark ? 0 : 1,
                                        shadowColor: Colors.black.withValues(
                                          alpha: 0.14,
                                        ),
                                      ),
                                      child: Row(
                                        mainAxisAlignment:
                                            MainAxisAlignment.center,
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          if (widget.busy)
                                            SizedBox(
                                              width: 20,
                                              height: 20,
                                              child: CircularProgressIndicator(
                                                strokeWidth: 2.2,
                                                color: scheme.primary,
                                              ),
                                            )
                                          else
                                            const GoogleGMark(size: 18),
                                          const SizedBox(width: DashSpace.md),
                                          const Flexible(
                                            child: Text('Continue with Google'),
                                          ),
                                        ],
                                      ),
                                    ),
                                    if (widget.busy) ...[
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
                                    if (widget.error != null) ...[
                                      const SizedBox(height: DashSpace.lg),
                                      Semantics(
                                        liveRegion: true,
                                        child: DashNotice(
                                          status: DashStatus.error,
                                          icon: Icons.error_outline_rounded,
                                          title:
                                              widget.errorTitle ??
                                              'Sign-in unavailable',
                                          message: widget.error!,
                                          messageKey: const Key(
                                            'workspace-error',
                                          ),
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            ),
                          ],
                        );
                      },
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
