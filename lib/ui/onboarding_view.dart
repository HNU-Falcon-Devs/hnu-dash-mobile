import 'package:flutter/material.dart';

import '../account_identity.dart';
import '../dash_theme.dart';
import 'dash_components.dart';

/// Mandatory onboarding & eligibility gate matching the official DASH theme.
/// Shown whenever an authenticated account has not completed onboarding
/// (`change_password`, `link_hnu_google`, `inactive_student`, `ineligible`)
/// or is a completed student with no organization officer roles.
/// Local encrypted SQLCipher evidence is always preserved across this view.
class DashOnboardingView extends StatefulWidget {
  const DashOnboardingView({
    super.key,
    required this.account,
    required this.busy,
    this.error,
    this.statusMessage,
    this.unresolvedCount = 0,
    this.emailPromotionPending = false,
    this.onRetryEmailSync,
    required this.onSavePassword,
    required this.onStartGoogleLink,
    required this.onVerifyGoogleLink,
    required this.onRefreshStatus,
    required this.onSignOut,
  });

  final DashAccountState account;
  final bool busy;
  final String? error;
  final String? statusMessage;
  final int unresolvedCount;
  final bool emailPromotionPending;
  final VoidCallback? onRetryEmailSync;
  final Future<void> Function(String newPassword) onSavePassword;
  final VoidCallback onStartGoogleLink;
  final VoidCallback onVerifyGoogleLink;
  final VoidCallback onRefreshStatus;
  final VoidCallback onSignOut;

  @override
  State<DashOnboardingView> createState() => _DashOnboardingViewState();
}

class _DashOnboardingViewState extends State<DashOnboardingView> {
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

  Future<void> _submitPassword() async {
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
    await widget.onSavePassword(password);
  }

  Widget _buildHeader(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final account = widget.account;
    final displayName =
        account.displayName ?? account.student?.fullName ?? 'Student Account';
    final studentId = account.loginIdentifier ?? account.student?.studentId;

    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        const DashLogoMark(size: 48, borderRadius: DashRadius.md),
        const SizedBox(width: DashSpace.md),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                displayName,
                style: theme.textTheme.titleLarge,
                softWrap: true,
              ),
              if (studentId != null)
                Text(
                  'Student ID: $studentId',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildPasswordStep(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final currentLen = _passwordController.text.length;
    final meetsLength = currentLen >= _minPasswordLength;
    final successColors = dashStatusColors(scheme, DashStatus.success);

    return Card(
      key: const Key('onboarding-password-card'),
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
                label: 'Step 1 of 2 · Replace password',
              ),
            ),
            const SizedBox(height: DashSpace.md),
            Text(
              'Set a new DASH password',
              style: theme.textTheme.headlineSmall,
            ),
            const SizedBox(height: DashSpace.xs),
            Text(
              'Replace your initial password before accessing DASH. Choose a '
              'password with at least $_minPasswordLength characters.',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: DashSpace.lg),
            TextField(
              key: const Key('onboarding-new-password-field'),
              controller: _passwordController,
              enabled: !widget.busy,
              obscureText: _obscurePassword,
              autofillHints: const [AutofillHints.newPassword],
              textInputAction: TextInputAction.next,
              onChanged: (_) => setState(() => _validationError = null),
              decoration: InputDecoration(
                labelText: 'New password',
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(DashRadius.md),
                ),
                suffixIcon: IconButton(
                  tooltip: _obscurePassword ? 'Show password' : 'Hide password',
                  onPressed: () =>
                      setState(() => _obscurePassword = !_obscurePassword),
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
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: meetsLength
                          ? successColors.foreground
                          : scheme.onSurfaceVariant,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: DashSpace.md),
            TextField(
              key: const Key('onboarding-confirm-password-field'),
              controller: _confirmController,
              enabled: !widget.busy,
              obscureText: _obscureConfirm,
              autofillHints: const [AutofillHints.newPassword],
              textInputAction: TextInputAction.done,
              onChanged: (_) => setState(() => _validationError = null),
              onSubmitted: (_) {
                if (!widget.busy) _submitPassword();
              },
              decoration: InputDecoration(
                labelText: 'Confirm new password',
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(DashRadius.md),
                ),
                suffixIcon: IconButton(
                  tooltip: _obscureConfirm ? 'Show password' : 'Hide password',
                  onPressed: () =>
                      setState(() => _obscureConfirm = !_obscureConfirm),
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
                  key: const Key('onboarding-validation-error'),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.error,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
            const SizedBox(height: DashSpace.lg),
            FilledButton.icon(
              key: const Key('onboarding-save-password-button'),
              onPressed: widget.busy ? null : _submitPassword,
              style: FilledButton.styleFrom(minimumSize: const Size(48, 52)),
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
                widget.busy ? 'Saving password…' : 'Save new password',
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildGoogleLinkStep(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Card(
      key: const Key('onboarding-google-link-card'),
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
                icon: Icons.link_rounded,
                label: 'Step 2 of 2 · Link Google',
              ),
            ),
            const SizedBox(height: DashSpace.md),
            Text(
              'Link your @hnu.edu.ph Google account',
              style: theme.textTheme.headlineSmall,
            ),
            const SizedBox(height: DashSpace.xs),
            Text(
              'Officers must link their verified @hnu.edu.ph Google account '
              'before accessing DASH. This confirms your institutional '
              'identity and enables Google sign-in and password recovery.',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: DashSpace.lg),
            FilledButton(
              key: const Key('onboarding-link-google-button'),
              onPressed: widget.busy ? null : widget.onStartGoogleLink,
              style: FilledButton.styleFrom(minimumSize: const Size(48, 52)),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (widget.busy)
                    const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  else
                    const GoogleGMark(size: 16),
                  const SizedBox(width: DashSpace.md),
                  const Flexible(
                    child: Text('Link @hnu.edu.ph Google account'),
                  ),
                ],
              ),
            ),
            const SizedBox(height: DashSpace.sm),
            OutlinedButton.icon(
              key: const Key('onboarding-verify-google-button'),
              onPressed: widget.busy ? null : widget.onVerifyGoogleLink,
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: const Text('Verify linked account'),
            ),
            const SizedBox(height: DashSpace.md),
            Text(
              'Returning from your browser? Tap Verify linked account if DASH '
              'does not refresh automatically.',
              style: theme.textTheme.bodySmall,
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEmailPromotionCard(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final email = widget.account.verifiedHnuEmail;

    return Card(
      key: const Key('onboarding-email-promotion-card'),
      child: Padding(
        padding: const EdgeInsets.all(DashSpace.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Align(
              alignment: Alignment.centerLeft,
              child: const DashStatusPill(
                status: DashStatus.warning,
                icon: Icons.sync_problem_rounded,
                label: 'Email sync pending',
              ),
            ),
            const SizedBox(height: DashSpace.md),
            Text(
              'Finish syncing your @hnu.edu.ph email',
              style: theme.textTheme.headlineSmall,
            ),
            const SizedBox(height: DashSpace.xs),
            Text(
              email != null
                  ? 'Your Google account ($email) is linked, but DASH could not '
                        'finish updating your sign-in email yet. Retry below '
                        'before continuing.'
                  : 'Your @hnu.edu.ph Google account is linked, but DASH could '
                        'not finish updating your sign-in email yet. Retry '
                        'below before continuing.',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: DashSpace.lg),
            FilledButton.icon(
              key: const Key('onboarding-retry-email-sync-button'),
              onPressed: widget.busy
                  ? null
                  : (widget.onRetryEmailSync ?? widget.onVerifyGoogleLink),
              style: FilledButton.styleFrom(minimumSize: const Size(48, 52)),
              icon: widget.busy
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : const Icon(Icons.sync_rounded, size: 20),
              label: Text(widget.busy ? 'Syncing email…' : 'Retry email sync'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildStatusCard(BuildContext context) {
    final account = widget.account;
    if (account.onboardingStep == 'inactive_student') {
      return DashNotice(
        status: DashStatus.warning,
        icon: Icons.person_off_outlined,
        title: 'Student record inactive',
        message:
            'Your student record is currently inactive. Existing offline '
            'evidence on this device remains preserved.',
        action: OutlinedButton.icon(
          onPressed: widget.busy ? null : widget.onRefreshStatus,
          icon: const Icon(Icons.refresh_rounded, size: 18),
          label: const Text('Check status again'),
        ),
      );
    }
    if (account.onboardingStep == 'complete' && !account.isOfficer) {
      return DashNotice(
        status: DashStatus.info,
        icon: Icons.badge_outlined,
        title: 'Officer access required',
        message:
            'HNU DASH Mobile is restricted to assigned organization officers. '
            'Use DASH Web to view your student attendance.',
        action: OutlinedButton.icon(
          onPressed: widget.busy ? null : widget.onRefreshStatus,
          icon: const Icon(Icons.refresh_rounded, size: 18),
          label: const Text('Refresh role status'),
        ),
      );
    }
    return DashNotice(
      status: DashStatus.error,
      icon: Icons.block_rounded,
      title: 'Account unavailable',
      message:
          'This account is not currently eligible to access HNU DASH Mobile. '
          'Existing offline evidence on this device remains preserved.',
      action: OutlinedButton.icon(
        onPressed: widget.busy ? null : widget.onRefreshStatus,
        icon: const Icon(Icons.refresh_rounded, size: 18),
        label: const Text('Check status again'),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    final step = widget.account.onboardingStep;

    final Widget primarySection;
    if (widget.emailPromotionPending) {
      primarySection = _buildEmailPromotionCard(context);
    } else if (step == 'change_password') {
      primarySection = _buildPasswordStep(context);
    } else if (step == 'link_hnu_google') {
      primarySection = _buildGoogleLinkStep(context);
    } else {
      primarySection = _buildStatusCard(context);
    }

    return Scaffold(
      appBar: AppBar(title: const Text('Account setup')),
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
                _buildHeader(context),
                const SizedBox(height: DashSpace.xl),
                if (widget.statusMessage != null) ...[
                  Semantics(
                    liveRegion: true,
                    child: DashNotice(
                      status: DashStatus.info,
                      icon: Icons.info_outline_rounded,
                      title: 'Setup update',
                      message: widget.statusMessage!,
                    ),
                  ),
                  const SizedBox(height: DashSpace.md),
                ],
                if (widget.error != null) ...[
                  Semantics(
                    liveRegion: true,
                    child: DashNotice(
                      status: DashStatus.error,
                      icon: Icons.error_outline_rounded,
                      title: 'Action could not complete',
                      message: widget.error!,
                      messageKey: const Key('onboarding-error'),
                    ),
                  ),
                  const SizedBox(height: DashSpace.md),
                ],
                primarySection,
                if (widget.unresolvedCount > 0) ...[
                  const SizedBox(height: DashSpace.md),
                  DashNotice(
                    status: DashStatus.warning,
                    icon: Icons.lock_outline_rounded,
                    title: 'Saved scans stay preserved',
                    message:
                        '${widget.unresolvedCount} saved '
                        '${widget.unresolvedCount == 1 ? 'scan stays' : 'scans stay'} '
                        'encrypted on this device while you finish setup or '
                        'sign out.',
                  ),
                ],
                const SizedBox(height: DashSpace.xl),
                OutlinedButton.icon(
                  key: const Key('onboarding-sign-out-button'),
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
