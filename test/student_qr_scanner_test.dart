import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hnu_dash_mobile/development_scan_policy.dart';
import 'package:hnu_dash_mobile/student_qr_scanner.dart';

void main() {
  test('canonical Student IDs preserve leading zeros, case, and hyphens', () {
    expect(canonicalStudentId('00001234'), '00001234');
    expect(canonicalStudentId('AbC-001-x'), 'AbC-001-x');
    expect(canonicalStudentId('A'), 'A');
    expect(canonicalStudentId('A' * 64), 'A' * 64);
  });

  test('malformed QR payloads are rejected without normalization', () {
    for (final value in [
      null,
      '',
      ' 00001234',
      '00001234 ',
      'https://hnu.example/00001234',
      '{"student_id":"00001234"}',
      'A_B',
      'A\n',
      'Ａ',
      'A' * 65,
    ]) {
      expect(canonicalStudentId(value), isNull);
    }
  });

  test('confirmation masking never reveals short or full identifiers', () {
    expect(maskStudentId('00001234'), '••••1234');
    expect(maskStudentId('A-1'), '••••');
  });

  testWidgets('repeated scanner callbacks return one canonical ID', (
    tester,
  ) async {
    String? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => FilledButton(
            onPressed: () async {
              result = await Navigator.of(context).push<String>(
                MaterialPageRoute(
                  builder: (_) => StudentQrScannerPage(
                    scannerBuilder: (context, onValue, onProblem) =>
                        FilledButton(
                          onPressed: () {
                            onValue(closedAlpha ? '00Ab-C' : '00000123456');
                            onValue(closedAlpha ? '00Ab-C' : '00000123456');
                          },
                          child: const Text('Emit QR twice'),
                        ),
                  ),
                ),
              );
            },
            child: const Text('Open scanner'),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open scanner'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Emit QR twice'));
    await tester.pumpAndSettle();

    expect(result, closedAlpha ? '00Ab-C' : '00000123456');
  });

  testWidgets('invalid QR stays in scanner and displays a safe error', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: StudentQrScannerPage(
          scannerBuilder: (context, onValue, onProblem) => FilledButton(
            onPressed: () => onValue('https://example.test/student/123'),
            child: const Text('Emit invalid QR'),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Emit invalid QR'));
    await tester.pumpAndSettle();

    expect(
      find.text('This QR code is not a valid Student ID Number.'),
      findsOneWidget,
    );
    expect(find.textContaining('example.test'), findsNothing);
  });

  testWidgets('unsupported QR cannot leave the scanner', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: StudentQrScannerPage(
          scannerBuilder: (context, onValue, onProblem) => FilledButton(
            onPressed: () =>
                onValue(closedAlpha ? 'invalid ID' : '202611091234'),
            child: const Text('Emit non-synthetic QR'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Emit non-synthetic QR'));
    await tester.pumpAndSettle();
    expect(
      find.text(
        closedAlpha
            ? 'This QR code is not a valid Student ID Number.'
            : 'Development scanning accepts synthetic test IDs only.',
      ),
      findsOneWidget,
    );
    expect(
      find.textContaining(closedAlpha ? 'invalid ID' : '202611091234'),
      findsNothing,
    );
  });

  testWidgets('camera permission denial offers settings and retry', (
    tester,
  ) async {
    var openedSettings = false;
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) {
          final data = MediaQuery.of(context);
          return MediaQuery(
            data: data.copyWith(textScaler: const TextScaler.linear(1.4)),
            child: child!,
          );
        },
        home: StudentQrScannerPage(
          openSettings: () async {
            openedSettings = true;
            return true;
          },
          scannerBuilder: (context, onValue, onProblem) => FilledButton(
            onPressed: () => onProblem(ScannerProblem.permissionDenied),
            child: const Text('Simulate permission denial'),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Simulate permission denial'));
    await tester.pumpAndSettle();
    expect(
      find.text(
        closedAlpha ? 'Camera permission is required to scan an HNU ID.' : 'Camera permission is required to scan an approved synthetic test QR code.',
      ),
      findsOneWidget,
    );

    final settings = find.widgetWithText(FilledButton, 'Open app settings');
    final retry = find.widgetWithText(OutlinedButton, 'Retry camera');
    expect(settings, findsOneWidget);
    expect(retry, findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.ensureVisible(find.text('Open app settings'));
    await tester.tap(find.text('Open app settings'));
    await tester.pumpAndSettle();
    expect(openedSettings, isTrue);

    await tester.ensureVisible(find.text('Retry camera'));
    await tester.tap(find.text('Retry camera'));
    await tester.pumpAndSettle();
    expect(find.text('Simulate permission denial'), findsOneWidget);
  });
}
