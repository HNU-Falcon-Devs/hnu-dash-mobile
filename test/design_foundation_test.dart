import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hnu_dash_mobile/dash_theme.dart';
import 'package:hnu_dash_mobile/main.dart';
import 'package:hnu_dash_mobile/staff_workspace.dart';

class _SignInGateway implements StaffGateway {
  final changes = StreamController<String?>.broadcast();
  final pending = Completer<void>();
  int calls = 0;

  @override
  String? get account => null;

  @override
  Stream<String?> get authChanges => changes.stream;

  @override
  Future<void> signIn() {
    calls++;
    return pending.future;
  }

  @override
  Future<void> signOut() async {}

  @override
  Future<List<StaffEvent>> events() async => [];

  @override
  Future<List<Checkpoint>> checkpoints(String eventId) async => [];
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
      expect(scheme.primary, Color(dark ? 0xFF7CD8A1 : 0xFF156438));
      expect(scheme.secondary, Color(dark ? 0xFF78C8F0 : 0xFF0D6490));
      expect(scheme.tertiary, Color(dark ? 0xFFE8CD65 : 0xFFF4D64D));
      expect(
        theme.scaffoldBackgroundColor,
        Color(dark ? 0xFF131A16 : 0xFFF5F7F5),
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
      final primaryContrast = _contrast(scheme.primary, scheme.onPrimary);
      expect(primaryContrast, greaterThanOrEqualTo(4.5));
      final filled = theme.filledButtonTheme.style!;
      final focused = filled.side!.resolve({WidgetState.focused})!;
      expect(filled.backgroundBuilder, isNotNull);
      final ringContrast = _contrast(focused.color, scheme.secondary);
      final fillContrast = _contrast(scheme.primary, focused.color);
      expect(ringContrast, greaterThanOrEqualTo(3));
      expect(fillContrast, greaterThanOrEqualTo(3));
      final outlined = theme.outlinedButtonTheme.style!;
      expect(outlined.side!.resolve({})!.color, scheme.outline);
    }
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
      const Color(0xFF156438),
    );
    dispatcher.platformBrightnessTestValue = Brightness.dark;
    await tester.pumpAndSettle();
    expect(
      Theme.of(tester.element(notice)).colorScheme.primary,
      const Color(0xFF7CD8A1),
    );
  });

  testWidgets('pending and failed sign-in remain safe', (tester) async {
    final gateway = _SignInGateway();
    addTearDown(gateway.changes.close);
    await tester.pumpWidget(HnuDashMobileApp(gateway: gateway));
    expect(find.text('Staff sign-in'), findsOneWidget);
    expect(find.text('DEVELOPMENT ONLY'), findsOneWidget);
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
    expect(find.text('Assigned events'), findsNothing);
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
    final warning = find.text('DEVELOPMENT ONLY');
    await tester.scrollUntilVisible(warning, 100);
    await tester.pumpAndSettle();
    expect(warning.hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
