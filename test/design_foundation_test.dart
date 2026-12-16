import 'package:hnu_dash_mobile/development_scan_policy.dart';

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hnu_dash_mobile/dash_theme.dart';
import 'package:hnu_dash_mobile/main.dart';
import 'package:hnu_dash_mobile/staff_workspace.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _SignInGateway implements StaffGateway {
  final changes = StreamController<String?>.broadcast();
  final pending = Completer<void>();
  int calls = 0;

  @override
  String? account;

  void setAccount(String? value) {
    account = value;
    changes.add(value);
  }

  @override
  Stream<String?> get authChanges => changes.stream;

  @override
  Future<void> signIn() {
    calls++;
    return pending.future;
  }

  @override
  Future<void> signOut() async => setAccount(null);

  @override
  Future<List<StaffEvent>> events() async => [];

  @override
  Future<List<Checkpoint>> checkpoints(String eventId) async => [];
}

class _FailingAppearance extends DashAppearancePreferences {
  const _FailingAppearance();

  @override
  Future<ThemeMode> read() async => throw StateError('synthetic read failure');

  @override
  Future<void> write(ThemeMode mode) async =>
      throw StateError('synthetic write failure');
}

double _contrast(Color a, Color b) {
  final first = a.computeLuminance();
  final second = b.computeLuminance();
  return first > second
      ? (first + 0.05) / (second + 0.05)
      : (second + 0.05) / (first + 0.05);
}

void main() {
  test('both palettes preserve status contrast and control boundaries', () {
    for (final brightness in Brightness.values) {
      final theme = dashTheme(brightness);
      final scheme = theme.colorScheme;
      final dark = brightness == Brightness.dark;
      expect(scheme.primary, Color(dark ? 0xFFA78BFA : 0xFF6D28D9));
      expect(scheme.secondary, Color(dark ? 0xFFA29FB3 : 0xFF5B586B));
      expect(scheme.tertiary, Color(dark ? 0xFFA78BFA : 0xFF8B5CF6));
      expect(
        theme.scaffoldBackgroundColor,
        Color(dark ? 0xFF121216 : 0xFFFAFAFC),
      );
      for (final status in DashStatus.values) {
        final colors = dashStatusColors(scheme, status);
        expect(
          _contrast(colors.background, colors.foreground),
          greaterThanOrEqualTo(4.5),
        );
      }
      for (final surface in [
        scheme.surface,
        scheme.surfaceContainer,
        theme.scaffoldBackgroundColor,
      ]) {
        final textContrast = _contrast(surface, scheme.onSurface);
        expect(textContrast, greaterThanOrEqualTo(4.5));
        final mutedContrast = _contrast(surface, scheme.onSurfaceVariant);
        expect(mutedContrast, greaterThanOrEqualTo(4.5));
        expect(_contrast(surface, scheme.outline), greaterThanOrEqualTo(3));
        expect(_contrast(surface, scheme.secondary), greaterThanOrEqualTo(3));
      }
      for (final pair in [
        (scheme.primary, scheme.onPrimary),
        (scheme.secondary, scheme.onSecondary),
        (scheme.tertiary, scheme.onTertiary),
        (scheme.primaryContainer, scheme.onPrimaryContainer),
        (scheme.secondaryContainer, scheme.onSecondaryContainer),
        (scheme.tertiaryContainer, scheme.onTertiaryContainer),
        (scheme.inverseSurface, scheme.onInverseSurface),
        (scheme.inverseSurface, scheme.inversePrimary),
      ]) {
        expect(_contrast(pair.$1, pair.$2), greaterThanOrEqualTo(4.5));
      }
      final filled = theme.filledButtonTheme.style!;
      final focused = filled.side!.resolve({WidgetState.focused})!;
      expect(filled.backgroundBuilder, isNotNull);
      final ringContrast = _contrast(focused.color, const Color(0xFF16151D));
      final fill = filled.backgroundColor!.resolve({})!;
      final fillContrast = _contrast(fill, focused.color);
      expect(
        _contrast(fill, filled.foregroundColor!.resolve({})!),
        greaterThanOrEqualTo(4.5),
      );
      expect(ringContrast, greaterThanOrEqualTo(3));
      expect(fillContrast, greaterThanOrEqualTo(3));
      final outlined = theme.outlinedButtonTheme.style!;
      expect(outlined.side!.resolve({})!.color, scheme.outline);
    }
  });

  testWidgets('device appearance applies only to authenticated workspace', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      DashAppearancePreferences.key: 'dark',
      'unrelated': 'keep',
    });
    final dispatcher = tester.binding.platformDispatcher;
    addTearDown(dispatcher.clearPlatformBrightnessTestValue);
    dispatcher.platformBrightnessTestValue = Brightness.light;
    final gateway = _SignInGateway();
    addTearDown(gateway.changes.close);
    await tester.pumpWidget(HnuDashMobileApp(gateway: gateway));
    await tester.pumpAndSettle();
    ThemeMode mode() =>
        tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode!;
    expect(mode(), ThemeMode.system);
    expect(find.byKey(const Key('open-account-button')), findsNothing);
    gateway.setAccount('synthetic-staff');
    await tester.pumpAndSettle();
    expect(mode(), ThemeMode.dark);
    await tester.tap(find.byKey(const Key('open-drawer-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('drawer-settings')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Light'));
    await tester.pumpAndSettle();
    expect(mode(), ThemeMode.light);
    expect(
      (await SharedPreferences.getInstance()).getString(
        DashAppearancePreferences.key,
      ),
      'light',
    );
    await tester.tap(find.text('System'));
    await tester.pumpAndSettle();
    expect(mode(), ThemeMode.system);
    dispatcher.platformBrightnessTestValue = Brightness.dark;
    await tester.pumpAndSettle();
    expect(
      Theme.of(tester.element(find.text('Appearance').first)).brightness,
      Brightness.dark,
    );
    await tester.tap(find.text('Light'));
    await tester.pumpAndSettle();
    gateway.setAccount(null);
    await tester.pumpAndSettle();
    expect(mode(), ThemeMode.system);
    expect(find.text('Appearance'), findsNothing);
    expect(find.byKey(const Key('open-account-button')), findsNothing);
    expect(
      (await SharedPreferences.getInstance()).getString('unrelated'),
      'keep',
    );
    gateway.setAccount('synthetic-staff-b');
    await tester.pumpAndSettle();
    expect(mode(), ThemeMode.light);
    await tester.tap(find.byKey(const Key('open-drawer-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('drawer-settings')));
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Appearance'), findsNothing);
    expect(find.text('Organizations'), findsOneWidget);
    await tester.tap(find.byKey(const Key('open-account-button')));
    await tester.pumpAndSettle();
    final signOut = find.byKey(const Key('account-sign-out'));
    await tester.scrollUntilVisible(
      signOut,
      150,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.tap(signOut);
    await tester.pumpAndSettle();
    expect(mode(), ThemeMode.system);
    expect(find.byKey(const Key('open-account-button')), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    gateway.setAccount('synthetic-staff');
    await tester.pumpWidget(HnuDashMobileApp(gateway: gateway));
    await tester.pumpAndSettle();
    expect(mode(), ThemeMode.light);
  });

  testWidgets('system brightness selects both themes', (tester) async {
    final dispatcher = tester.binding.platformDispatcher;
    addTearDown(dispatcher.clearPlatformBrightnessTestValue);
    dispatcher.platformBrightnessTestValue = Brightness.light;
    await tester.pumpWidget(const HnuDashMobileApp());
    final app = tester.widget<MaterialApp>(find.byType(MaterialApp));
    expect(app.themeMode, ThemeMode.system);
    expect(app.theme!.useMaterial3, isTrue);
    final notice = find.byType(DashNotice).first;
    expect(
      Theme.of(tester.element(notice)).colorScheme.primary,
      const Color(0xFF6D28D9),
    );
    dispatcher.platformBrightnessTestValue = Brightness.dark;
    await tester.pumpAndSettle();
    expect(
      Theme.of(tester.element(notice)).colorScheme.primary,
      const Color(0xFFA78BFA),
    );
  });

  testWidgets('appearance storage failure does not block Staff access', (
    tester,
  ) async {
    final gateway = _SignInGateway()..account = 'synthetic-staff';
    addTearDown(gateway.changes.close);
    await tester.pumpWidget(
      HnuDashMobileApp(
        gateway: gateway,
        appearance: const _FailingAppearance(),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Organizations'), findsOneWidget);
    await tester.tap(find.byKey(const Key('open-drawer-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('drawer-settings')));
    await tester.pumpAndSettle();
    expect(find.textContaining('Saved appearance unavailable'), findsOneWidget);
    await tester.tap(find.text('Dark'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Appearance could not be saved'),
      findsOneWidget,
    );
    expect(
      tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode,
      ThemeMode.system,
    );
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Organizations'), findsOneWidget);
  });

  testWidgets('pending and failed sign-in remain safe', (tester) async {
    final gateway = _SignInGateway();
    addTearDown(gateway.changes.close);
    await tester.pumpWidget(HnuDashMobileApp(gateway: gateway));
    await tester.pumpAndSettle();
    final action = find.widgetWithText(FilledButton, 'Continue with Google');
    expect(tester.getSize(action).height, greaterThanOrEqualTo(48));
    await tester.tap(action);
    await tester.pump();
    expect(gateway.calls, 1);
    expect(tester.widget<FilledButton>(action).onPressed, isNull);
    expect(find.text('Starting Google sign-in…'), findsOneWidget);
    gateway.pending.completeError(StateError('Synthetic provider failure'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('workspace-error')), findsOneWidget);
    final error = find.textContaining('Google sign-in could not start');
    expect(error, findsOneWidget);
    expect(tester.widget<FilledButton>(action).onPressed, isNotNull);
    expect(find.text('Organizations'), findsNothing);
  });

  testWidgets('scaled Staff Settings offers reachable appearance controls', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final dispatcher = tester.binding.platformDispatcher;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 480);
    dispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(dispatcher.clearTextScaleFactorTestValue);
    final gateway = _SignInGateway()..account = 'synthetic-staff';
    addTearDown(gateway.changes.close);
    await tester.pumpWidget(HnuDashMobileApp(gateway: gateway));
    await tester.pumpAndSettle();
    expect(find.text('HNU DASH'), findsWidgets);
    expect(
      tester.getSize(find.byKey(const Key('open-account-button'))).height,
      greaterThanOrEqualTo(48),
    );
    await tester.tap(find.byKey(const Key('open-drawer-button')));
    await tester.pumpAndSettle();
    final drawerSettings = find.byKey(const Key('drawer-settings'));
    await tester.scrollUntilVisible(
      drawerSettings,
      100,
      scrollable: find.descendant(
        of: find.byType(Drawer),
        matching: find.byType(Scrollable),
      ),
    );
    await tester.ensureVisible(drawerSettings);
    await tester.pumpAndSettle();
    await tester.tap(drawerSettings);
    await tester.pumpAndSettle();
    final action = find.widgetWithText(OutlinedButton, 'Dark');
    await tester.scrollUntilVisible(action, 100);
    await tester.ensureVisible(action);
    await tester.pumpAndSettle();
    expect(action.hitTestable(), findsOneWidget);
    expect(tester.getSize(action).height, greaterThanOrEqualTo(48));
    await tester.tap(action);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('open-account-button')));
    await tester.pumpAndSettle();
    final signOut = find.byKey(const Key('account-sign-out'));
    await tester.scrollUntilVisible(
      signOut,
      100,
      scrollable: find.descendant(
        of: find.byType(Dialog),
        matching: find.byType(Scrollable),
      ),
    );
    await tester.ensureVisible(signOut);
    await tester.pumpAndSettle();
    expect(tester.getSize(signOut).height, greaterThanOrEqualTo(48));
    expect(tester.takeException(), isNull);
  });

  testWidgets('small scaled screens remain scrollable', (tester) async {
    final dispatcher = tester.binding.platformDispatcher;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 480);
    tester.view.padding = const FakeViewPadding(top: 24, bottom: 24);
    dispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetPadding);
    addTearDown(dispatcher.clearTextScaleFactorTestValue);
    final gateway = _SignInGateway();
    addTearDown(gateway.changes.close);
    await tester.pumpWidget(HnuDashMobileApp(gateway: gateway));
    final action = find.widgetWithText(FilledButton, 'Continue with Google');
    await tester.scrollUntilVisible(action, 100);
    await tester.pumpAndSettle();
    expect(action.hitTestable(), findsOneWidget);
    expect(tester.getSize(action).height, greaterThanOrEqualTo(48));
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(
      const HnuDashMobileApp(
        configurationError: 'Secure device storage could not be initialized. Existing local records have not been intentionally removed.',
      ),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Sign-in and scanning unavailable'),
      100,
    );
    expect(find.text('Sign-in and scanning unavailable'), findsOneWidget);
    expect(find.textContaining('Existing local records'), findsOneWidget);
    expect(find.text('Continue with Google'), findsNothing);
    final warning = find.text(
      closedAlpha ? 'Closed alpha' : 'DEVELOPMENT ONLY',
    );
    await tester.scrollUntilVisible(warning, 100);
    await tester.pumpAndSettle();
    expect(warning.hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
