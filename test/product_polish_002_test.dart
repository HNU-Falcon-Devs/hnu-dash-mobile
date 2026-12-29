import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hnu_dash_mobile/dash_theme.dart';
import 'package:hnu_dash_mobile/development_scan_policy.dart';
import 'package:hnu_dash_mobile/main.dart';
import 'package:hnu_dash_mobile/organization_reads.dart';
import 'package:hnu_dash_mobile/staff_workspace.dart';
import 'package:hnu_dash_mobile/student_qr_scanner.dart';
import 'package:hnu_dash_mobile/ui/dash_components.dart';
import 'package:hnu_dash_mobile/ui/settings_view.dart';
import 'package:hnu_dash_mobile/ui/sign_in_view.dart';
import 'package:hnu_dash_mobile/ui/unassigned_event_summary_view.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'widget_test.dart' show FakeGateway, FakeScanGateway, buildApp;

void main() {
  group('DASH-MOBILE-PRODUCT-POLISH-002', () {
    testWidgets(
      'DashSplashMark renders canonical verified brand assets in light and dark themes',
      (tester) async {
        for (final brightness in [Brightness.light, Brightness.dark]) {
          await tester.pumpWidget(
            MaterialApp(
              key: ValueKey(brightness),
              theme: dashTheme(brightness),
              home: const Scaffold(body: Center(child: DashSplashMark())),
            ),
          );
          await tester.pumpAndSettle();

          final image = tester.widget<Image>(
            find.descendant(
              of: find.byType(DashSplashMark),
              matching: find.byType(Image),
            ),
          );
          final expectedAsset = brightness == Brightness.dark
              ? DashLogoMark.darkAsset
              : DashLogoMark.lightAsset;
          expect(image.image, equals(AssetImage(expectedAsset)));
        }
      },
    );

    testWidgets(
      'DashSignInView shows HNU DASH identity and @hnu.edu.ph guidance cleanly on 360dp phone',
      (tester) async {
        tester.view.physicalSize = const Size(360, 640);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: dashTheme(Brightness.light),
            home: DashSignInView(
              busy: false,
              onSignIn: () {},
              animateEntrance: false,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(DashSplashMark), findsOneWidget);
        expect(find.text('HNU DASH'), findsOneWidget);
        expect(find.textContaining('@hnu.edu.ph'), findsOneWidget);
        expect(find.text('Continue with Google'), findsOneWidget);
        expect(find.byType(DashAlphaStrip), findsNothing);
        expect(find.textContaining('DEVELOPMENT'), findsNothing);
        expect(find.textContaining('Synthetic'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Ordinary authenticated workspace omits developer-only strips while preserving offline and event UI',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final gateway = FakeGateway('staff-a')
          ..assigned = [
            StaffEvent(
              'ev-1',
              'BSIT General Assembly',
              DateTime.utc(2026, 12, 30, 1),
              DateTime.utc(2026, 12, 30, 4),
              'OPEN',
            ),
          ];
        final scans = FakeScanGateway();
        addTearDown(gateway.close);

        await tester.pumpWidget(buildApp(gateway, scanGateway: scans));
        await tester.pumpAndSettle();

        expect(find.byType(DashAlphaStrip), findsNothing);
        expect(find.textContaining('Development build'), findsNothing);
        expect(find.textContaining('Synthetic IDs'), findsNothing);
        expect(find.textContaining('DEVELOPMENT ONLY'), findsNothing);
        expect(find.text('BSIT General Assembly'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('Settings omits developer-only Build information card', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: dashTheme(Brightness.light),
          home: Scaffold(
            body: DashSettingsView(
              appearance: ThemeMode.system,
              appearanceBusy: false,
              appearanceError: null,
              onAppearanceChanged: (_) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Appearance'), findsOneWidget);
      expect(find.text('Offline & privacy'), findsOneWidget);
      expect(find.text('Build information'), findsNothing);
      expect(find.text('DEVELOPMENT ONLY'), findsNothing);
      expect(find.textContaining('Synthetic Student IDs'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'UnassignedEventSummaryView and Scanner omit developer-only strips and test labels',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: dashTheme(Brightness.light),
            home: UnassignedEventSummaryView(
              summary: OrganizationEventSummary(
                eventId: 'ev-2',
                organizationId: 'org-1',
                title: 'Leadership Orientation',
                startsAt: DateTime.utc(2026, 12, 30, 1),
                endsAt: DateTime.utc(2026, 12, 30, 3),
                state: 'OPEN',
                policyVersion: 2,
                assigned: false,
              ),
              organizationName: 'Society of Computer Scientists',
              offline: true,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(DashAlphaStrip), findsNothing);
        expect(find.byType(DashOfflineStrip), findsOneWidget);
        expect(find.text('Leadership Orientation'), findsOneWidget);

        await tester.pumpWidget(
          MaterialApp(
            theme: dashTheme(Brightness.light),
            home: StudentQrScannerPage(
              scannerBuilder: (context, onValue, onProblem) => FilledButton(
                onPressed: () => onProblem(ScannerProblem.permissionDenied),
                child: const Text('Trigger permission'),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.text(closedAlpha ? 'Scan HNU ID' : 'QA QR Scanner'),
          findsOneWidget,
        );
        expect(
          find.text(
            closedAlpha
                ? 'Point camera at a student HNU ID QR code · Closed-alpha scanning'
                : 'Point camera at an approved QA QR code · Restricted QA scanning only',
          ),
          findsOneWidget,
        );
        expect(find.textContaining('synthetic'), findsNothing);
        expect(find.textContaining('Development build'), findsNothing);
        expect(find.textContaining('DEVELOPMENT ONLY'), findsNothing);

        await tester.tap(find.text('Trigger permission'));
        await tester.pumpAndSettle();
        expect(find.byType(DashAlphaStrip), findsNothing);
        expect(
          find.text(
            closedAlpha
                ? 'HNU DASH needs camera access to scan student HNU IDs during this closed alpha.'
                : 'HNU DASH needs camera access to scan approved QA QR codes. General student ID scanning is not enabled in this build.',
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets('ConfigurationScreen omits DEVELOPMENT ONLY notice', (
      tester,
    ) async {
      await tester.pumpWidget(const HnuDashMobileApp());
      await tester.pumpAndSettle();

      expect(find.text('Configuration unavailable'), findsOneWidget);
      expect(find.text('Sign-in and scanning unavailable'), findsOneWidget);
      expect(find.text('DEVELOPMENT ONLY'), findsNothing);
      expect(find.textContaining('Synthetic Student IDs'), findsNothing);
    });
  });
}
