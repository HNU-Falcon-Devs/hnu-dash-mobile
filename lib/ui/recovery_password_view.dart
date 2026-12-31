import 'package:flutter/material.dart';

import '../dash_theme.dart';
import 'dash_components.dart';

/// Password recovery completion gate matching the official DASH theme.
/// Shown whenever Supabase emits a `passwordRecovery` session event so the
/// user must replace their password and fence all other active sessions before
/// entering the officer workspace. Local encrypted SQLCipher records are always
/// preserved across this view.
class DashRecoveryPasswordView extends StatefulWidget {
  const DashRecoveryPasswordView({
    super.key,
    required this.busy,
    this.error,
    this.unresolvedCount = 0,
    required this.onSubmitPassword,
    required this.onSignOut,
  });

  final bool busy;
  final String? error;
  final int unresolvedCount;
  final Future<void> Function(String newPassword) onSubmitPassword;
  final VoidCallback onSignOut;

  @override
  State<DashRecoveryPasswordView> createState() =>
      _DashRecoveryPasswordViewState();
}

class _DashRecoveryPasswordViewState extends State<DashRecoveryPasswordView> {
  final _passwordController = TextEditingController();
  final _confirmController = TextEditingController();
  bool _obscurePassword = true;
  bool _obscureConfirm = true;
  String? _validationError;

  static const _minPasswordLength = 12;

  @override
  void dispose() {
    _passwordController.dispose();
    _confirmController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final password = _passwordController.text;
    final confirm = _confirmController.text;
    if (password.length < _minPasswordLength) {
      setState(() {
        _validationError =
            'Use at least $_minPasswordLength characters for your new password.';
      });
      return;
    }
    if (password != confirm) {
      setState(() {
        _validationError = 'Passwords do not match. Re-enter to confirm.';
      });
      return;
    }
    setState(() => _validationError = null);
    await widget.onSubmitPassword(password);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    final currentLen = _passwordController.text.length;
    final meetsLength = currentLen >= _minPasswordLength;
    final successColors = dashStatusColors(scheme, DashStatus.success);

    return Scaffold(
      appBar: AppBar(title: const Text('Password recovery')),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: ListView(
              padding: EdgeInsets.fromLTRB(
                DashSpace.lg,
                DashSpace.xl,
                DashSpace.lg,
                DashSpace.xxl + bottomInset,
              ),
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    const DashLogoMark(size: 48, borderRadius: DashRadius.md),
                    const SizedBox(width: DashSpace.md),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Reset your DASH password',
                            style: theme.textTheme.titleLarge,
                            softWrap: true,
                          ),
                          Text(
                            'Set a new password to finish recovering your account.',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: DashSpace.xl),
                if (widget.error != null) ...[
                  Semantics(
                    liveRegion: true,
                    child: DashNotice(
                      status: DashStatus.error,
                      icon: Icons.error_outline_rounded,
                      title: 'Password could not be updated',
                      message: widget.error!,
                      messageKey: const Key('recovery-error'),
                    ),
                  ),
                  const SizedBox(height: DashSpace.md),
                ],
                Card(
                  key: const Key('recovery-password-card'),
                  child: Padding(
                    padding: const EdgeInsets.all(DashSpace.lg),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Align(
                          alignment: Alignment.centerLeft,
                          child: const DashStatusPill(
                            status: DashStatus.info,
                            useBrand: true,
                            icon: Icons.lock_reset_rounded,
                            label: 'Recovery session active',
                          ),
                        ),
                        const SizedBox(height: DashSpace.md),
                        Text(
                          'Reset your DASH password',
                          style: theme.textTheme.headlineSmall,
                        ),
                        const SizedBox(height: DashSpace.xs),
                        Text(
                          'Choose a strong password with at least '
                          '$_minPasswordLength characters before accessing DASH.',
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: DashSpace.md),
                        const DashNotice(
                          status: DashStatus.warning,
                          icon: Icons.devices_outlined,
                          title: 'Other sessions will be signed out',
                          message:
                              'Updating your password immediately signs out all '
                              'other active DASH sessions on web and mobile.',
                        ),
                        const SizedBox(height: DashSpace.lg),
                        TextField(
                          key: const Key('recovery-new-password-field'),
                          controller: _passwordController,
                          enabled: !widget.busy,
                          obscureText: _obscurePassword,
                          autofillHints: const [AutofillHints.newPassword],
                          textInputAction: TextInputAction.next,
                          onChanged: (_) =>
                              setState(() => _validationError = null),
                          decoration: InputDecoration(
                            labelText: 'New password',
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
                                () => _obscurePassword = !_obscurePassword,
                              ),
                              icon: Icon(
                                _obscurePassword
                                    ? Icons.visibility_outlined
                                    : Icons.visibility_off_outlined,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: DashSpace.xs + 2),
                        Row(
                          children: [
                            Icon(
                              meetsLength
                                  ? Icons.check_circle_rounded
                                  : Icons.radio_button_unchecked_rounded,
                              size: 16,
                              color: meetsLength
                                  ? successColors.foreground
                                  : scheme.onSurfaceVariant,
                            ),
                            const SizedBox(width: DashSpace.xs + 2),
                            Expanded(
                              child: Text(
                                meetsLength
                                    ? '$currentLen characters · Meets minimum length'
                                    : '$currentLen of $_minPasswordLength characters minimum',
                                key: const Key('recovery-length-counter'),
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: meetsLength
                                      ? successColors.foreground
                                      : scheme.onSurfaceVariant,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: DashSpace.md),
                        TextField(
                          key: const Key('recovery-confirm-password-field'),
                          controller: _confirmController,
                          enabled: !widget.busy,
                          obscureText: _obscureConfirm,
                          autofillHints: const [AutofillHints.newPassword],
                          textInputAction: TextInputAction.done,
                          onChanged: (_) =>
                              setState(() => _validationError = null),
                          onSubmitted: (_) {
                            if (!widget.busy) _submit();
                          },
                          decoration: InputDecoration(
                            labelText: 'Confirm new password',
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(
                                DashRadius.md,
                              ),
                            ),
                            suffixIcon: IconButton(
                              tooltip: _obscureConfirm
                                  ? 'Show password'
                                  : 'Hide password',
                              onPressed: () => setState(
                                () => _obscureConfirm = !_obscureConfirm,
                              ),
                              icon: Icon(
                                _obscureConfirm
                                    ? Icons.visibility_outlined
                                    : Icons.visibility_off_outlined,
                              ),
                            ),
                          ),
                        ),
                        if (_validationError != null) ...[
                          const SizedBox(height: DashSpace.md),
                          Semantics(
                            liveRegion: true,
                            child: Text(
                              _validationError!,
                              key: const Key('recovery-validation-error'),
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.error,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                        const SizedBox(height: DashSpace.lg),
                        FilledButton.icon(
                          key: const Key('recovery-update-password-button'),
                          onPressed: widget.busy ? null : _submit,
                          style: FilledButton.styleFrom(
                            minimumSize: const Size(48, 52),
                          ),
                          icon: widget.busy
                              ? const SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                  ),
                                )
                              : const Icon(Icons.check_rounded, size: 20),
                          label: Text(
                            widget.busy
                                ? 'Updating password…'
                                : 'Update password',
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                if (widget.unresolvedCount > 0) ...[
                  const SizedBox(height: DashSpace.md),
                  DashNotice(
                    status: DashStatus.warning,
                    icon: Icons.lock_outline_rounded,
                    title: 'Saved scans stay preserved',
                    message:
                        '${widget.unresolvedCount} saved '
                        '${widget.unresolvedCount == 1 ? 'scan stays' : 'scans stay'} '
                        'encrypted on this device while you reset your password '
                        'or sign out.',
                  ),
                ],
                const SizedBox(height: DashSpace.xl),
                OutlinedButton.icon(
                  key: const Key('recovery-sign-out-button'),
                  onPressed: widget.busy ? null : widget.onSignOut,
                  icon: const Icon(Icons.logout_rounded, size: 18),
                  label: const Text('Sign out'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: scheme.error,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
