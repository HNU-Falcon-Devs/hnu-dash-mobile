import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../account_identity.dart';
import '../dash_theme.dart';
import 'dash_components.dart';

/// Branded two-method sign-in screen supporting:
/// 1. Student ID + DASH password (+ Forgot password? recovery via @hnu.edu.ph)
/// 2. Continue with Google (after the student's @hnu.edu.ph account is linked)
///
/// Optional callbacks keep existing Google-button widget tests backward
/// compatible. Public registration and HNU-email+password login are excluded.
class DashSignInView extends StatefulWidget {
  const DashSignInView({
    super.key,
    required this.busy,
    required this.onSignIn,
    this.onSignInWithStudentId,
    this.onRequestPasswordRecovery,
    this.errorTitle,
    this.error,
    this.animateEntrance = true,
  });

  final bool busy;
  final VoidCallback onSignIn;
  final Future<void> Function(String studentId, String password)?
  onSignInWithStudentId;
  final Future<void> Function(String hnuEmail)? onRequestPasswordRecovery;
  final String? errorTitle;
  final String? error;
  final bool animateEntrance;

  @override
  State<DashSignInView> createState() => _DashSignInViewState();
}

class _DashSignInViewState extends State<DashSignInView>
    with SingleTickerProviderStateMixin {
  final _studentIdController = TextEditingController();
  final _passwordController = TextEditingController();
  bool _obscurePassword = true;
  String? _formError;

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
    _studentIdController.dispose();
    _passwordController.dispose();
    _controller.dispose();
    super.dispose();
  }

  Future<void> _submitStudentLogin() async {
    final studentId = _studentIdController.text.trim();
    final password = _passwordController.text;
    if (studentId.isEmpty || password.isEmpty) {
      setState(() => _formError = 'Enter your Student ID and password.');
      return;
    }
    setState(() => _formError = null);
    final handler = widget.onSignInWithStudentId;
    if (handler != null) {
      await handler(studentId, password);
    }
  }

  Future<void> _openRecoveryDialog() async {
    final emailController = TextEditingController();
    String? dialogError;
    String? dialogSuccess;
    bool sending = false;

    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) {
          final theme = Theme.of(context);
          final scheme = theme.colorScheme;
          return AlertDialog(
            title: const Text('Reset DASH password'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'Enter your verified @hnu.edu.ph institutional email to '
                    'receive a password recovery link.',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: DashSpace.md),
                  TextField(
                    key: const Key('recovery-email-field'),
                    controller: emailController,
                    enabled: !sending && dialogSuccess == null,
                    keyboardType: TextInputType.emailAddress,
                    autofillHints: const [AutofillHints.email],
                    autocorrect: false,
                    decoration: InputDecoration(
                      labelText: 'Institutional email',
                      hintText: 'name@hnu.edu.ph',
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(DashRadius.md),
                      ),
                    ),
                  ),
                  if (dialogError != null) ...[
                    const SizedBox(height: DashSpace.sm),
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        dialogError!,
                        key: const Key('recovery-error'),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.error,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                  if (dialogSuccess != null) ...[
                    const SizedBox(height: DashSpace.md),
                    Semantics(
                      liveRegion: true,
                      child: DashNotice(
                        status: DashStatus.success,
                        icon: Icons.mark_email_read_outlined,
                        title: 'Check your email',
                        message: dialogSuccess!,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: sending
                    ? null
                    : () => Navigator.of(dialogContext).pop(),
                child: Text(dialogSuccess == null ? 'Cancel' : 'Done'),
              ),
              if (dialogSuccess == null)
                FilledButton(
                  key: const Key('recovery-submit-button'),
                  onPressed: sending
                      ? null
                      : () async {
                          final email = emailController.text
                              .trim()
                              .toLowerCase();
                          if (!isHnuInstitutionalEmail(email)) {
                            setDialogState(() {
                              dialogError =
                                  'Enter a valid @hnu.edu.ph email address.';
                            });
                            return;
                          }
                          setDialogState(() {
                            sending = true;
                            dialogError = null;
                          });
                          try {
                            final handler = widget.onRequestPasswordRecovery;
                            if (handler == null) {
                              throw StateError(
                                'Password recovery is not configured in this build.',
                              );
                            }
                            await handler(email);
                            if (context.mounted) {
                              setDialogState(() {
                                sending = false;
                                dialogSuccess =
                                    'If an eligible linked account matches '
                                    'that address, a recovery link has been '
                                    'sent.';
                              });
                            }
                          } catch (_) {
                            if (context.mounted) {
                              setDialogState(() {
                                sending = false;
                                dialogError =
                                    'Could not send recovery email right now. '
                                    'Check your connection and try again.';
                              });
                            }
                          }
                        },
                  child: Text(sending ? 'Sending…' : 'Send link'),
                ),
            ],
          );
        },
      ),
    );
    emailController.dispose();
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

    final studentAuthEnabled = !widget.busy;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: overlayStyle,
      child: Material(
        color: canvas,
        child: SafeArea(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final compactHeight = constraints.maxHeight < 560;
              final panDistance = compactHeight ? 24.0 : 52.0;
              final bottomInset = MediaQuery.viewInsetsOf(context).bottom;

              return SingleChildScrollView(
                padding: EdgeInsets.fromLTRB(
                  DashSpace.xxl,
                  DashSpace.xl,
                  DashSpace.xxl,
                  DashSpace.xl + bottomInset,
                ),
                child: Center(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: 400,
                      minHeight:
                          (constraints.maxHeight -
                                  (DashSpace.xl * 2) -
                                  bottomInset)
                              .clamp(0.0, double.infinity),
                    ),
                    child: AnimatedBuilder(
                      animation: _controller,
                      builder: (context, _) {
                        return Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Center(
                              child: Transform.translate(
                                offset: Offset(
                                  0,
                                  _logoSlide.value * panDistance,
                                ),
                                child: Transform.scale(
                                  scale: _logoScale.value,
                                  child: const DashSplashMark(size: 80),
                                ),
                              ),
                            ),
                            SizedBox(
                              height: compactHeight
                                  ? DashSpace.lg
                                  : DashSpace.xxl,
                            ),
                            Opacity(
                              opacity: _actionFade.value,
                              child: Transform.translate(
                                offset: Offset(0, _actionSlide.value),
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    TextField(
                                      key: const Key('student-id-field'),
                                      controller: _studentIdController,
                                      enabled: studentAuthEnabled,
                                      autocorrect: false,
                                      enableSuggestions: false,
                                      textInputAction: TextInputAction.next,
                                      onChanged: (_) {
                                        if (_formError != null) {
                                          setState(() => _formError = null);
                                        }
                                      },
                                      decoration: InputDecoration(
                                        labelText: 'Student ID',
                                        border: OutlineInputBorder(
                                          borderRadius: BorderRadius.circular(
                                            DashRadius.md,
                                          ),
                                        ),
                                      ),
                                    ),
                                    const SizedBox(height: DashSpace.md),
                                    TextField(
                                      key: const Key('password-field'),
                                      controller: _passwordController,
                                      enabled: studentAuthEnabled,
                                      obscureText: _obscurePassword,
                                      autofillHints: const [
                                        AutofillHints.password,
                                      ],
                                      textInputAction: TextInputAction.done,
                                      onChanged: (_) {
                                        if (_formError != null) {
                                          setState(() => _formError = null);
                                        }
                                      },
                                      onSubmitted: (_) {
                                        if (studentAuthEnabled) {
                                          _submitStudentLogin();
                                        }
                                      },
                                      decoration: InputDecoration(
                                        labelText: 'Password',
                                        border: OutlineInputBorder(
                                          borderRadius: BorderRadius.circular(
                                            DashRadius.md,
                                          ),
                                        ),
                                        suffixIcon: IconButton(
                                          tooltip: _obscurePassword
                                              ? 'Show password'
                                              : 'Hide password',
                                          onPressed: () => setState(
                                            () => _obscurePassword =
                                                !_obscurePassword,
                                          ),
                                          icon: Icon(
                                            _obscurePassword
                                                ? Icons.visibility_outlined
                                                : Icons.visibility_off_outlined,
                                          ),
                                        ),
                                      ),
                                    ),
                                    if (_formError != null) ...[
                                      const SizedBox(height: DashSpace.sm),
                                      Semantics(
                                        liveRegion: true,
                                        child: Text(
                                          _formError!,
                                          key: const Key(
                                            'student-login-form-error',
                                          ),
                                          style: theme.textTheme.bodySmall
                                              ?.copyWith(
                                                color: scheme.error,
                                                fontWeight: FontWeight.w600,
                                              ),
                                        ),
                                      ),
                                    ],
                                    const SizedBox(height: DashSpace.md),
                                    FilledButton(
                                      key: const Key('student-sign-in-button'),
                                      onPressed: studentAuthEnabled
                                          ? _submitStudentLogin
                                          : null,
                                      style: FilledButton.styleFrom(
                                        minimumSize: const Size(48, 52),
                                      ),
                                      child: const Text('Sign in'),
                                    ),
                                    const SizedBox(height: DashSpace.xs),
                                    Align(
                                      alignment: Alignment.centerRight,
                                      child: TextButton(
                                        key: const Key(
                                          'forgot-password-button',
                                        ),
                                        onPressed: studentAuthEnabled
                                            ? _openRecoveryDialog
                                            : null,
                                        child: const Text('Forgot password?'),
                                      ),
                                    ),
                                    const SizedBox(height: DashSpace.sm),
                                    Row(
                                      children: [
                                        const Expanded(child: Divider()),
                                        Padding(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: DashSpace.md,
                                          ),
                                          child: Text(
                                            'or',
                                            style: theme.textTheme.bodySmall,
                                          ),
                                        ),
                                        const Expanded(child: Divider()),
                                      ],
                                    ),
                                    const SizedBox(height: DashSpace.md),
                                    Text(
                                      'Continue with Google after your @hnu.edu.ph account is linked.',
                                      textAlign: TextAlign.center,
                                      style: theme.textTheme.bodySmall
                                          ?.copyWith(
                                            color: scheme.onSurfaceVariant,
                                          ),
                                    ),
                                    const SizedBox(height: DashSpace.md),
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
