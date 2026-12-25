import 'dart:async';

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
        closedAlpha
            ? 'HNU DASH needs camera access to scan student HNU IDs.'
            : 'HNU DASH needs camera access to scan approved test QR codes.',
      ),
      findsOneWidget,
    );

    final settings = find.widgetWithText(FilledButton, 'Open settings');
    final retry = find.widgetWithText(OutlinedButton, 'Check camera again');
    expect(settings, findsOneWidget);
    expect(retry, findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.ensureVisible(find.text('Open settings'));
    await tester.tap(find.text('Open settings'));
    await tester.pumpAndSettle();
    expect(openedSettings, isTrue);

    await tester.ensureVisible(find.text('Check camera again'));
    await tester.tap(find.text('Check camera again'));
    await tester.pumpAndSettle();
    expect(find.text('Simulate permission denial'), findsOneWidget);
  });

  testWidgets(
    'transient inactive hides pending confirmation without popping scanner while paused pops route',
    (tester) async {
      final sampleId = closedAlpha ? '2024-004821' : 'SYNTHETIC-0001';
      late ValueChanged<String?> emitQr;
      var cancelCalls = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: FilledButton(
                onPressed: () {
                  Navigator.of(context).push<void>(
                    MaterialPageRoute<void>(
                      builder: (_) => StudentQrScannerPage(
                        session: ScannerSessionConfig(
                          eventTitle: 'Assembly',
                          organizationLabel: 'BSIT Society',
                          checkpoints: const [
                            ScannerCheckpointOption(
                              id: 'cp-1',
                              label: 'Gate A',
                              direction: 'IN',
                              windowLabel: '08:00 - 10:00',
                            ),
                          ],
                          initialCheckpointId: 'cp-1',
                          initialSavedCount: 0,
                          isLocalOnly: true,
                          confirmTitle: 'Confirm local capture',
                          confirmActionLabel: 'Save & next',
                          confirmNotice: 'Local only.',
                          onObserve: (studentId) async => ScannerObservation(
                            studentId: studentId,
                            maskedStudentId: maskStudentId(studentId),
                            studentFullName: 'Mikaela S. Alonzo',
                            studentYearLevel: '3rd Year',
                            checkpointLabel: 'Gate A',
                            checkpointDirection: 'IN',
                          ),
                          onConfirm: () async =>
                              const ScannerCommitResult(feedbackMessage: 'ok'),
                          onCancel: () => cancelCalls++,
                        ),
                        scannerBuilder: (_, onValue, _) {
                          emitQr = onValue;
                          return const ColoredBox(color: Colors.black);
                        },
                      ),
                    ),
                  );
                },
                child: const Text('Launch scanner'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Launch scanner'));
      await tester.pumpAndSettle();
      emitQr(sampleId);
      await tester.pumpAndSettle();
      expect(find.text('Mikaela S. Alonzo'), findsOneWidget);

      // Android permission dialog / transient focus loss emits inactive only.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      expect(find.text('Mikaela S. Alonzo'), findsNothing);
      expect(cancelCalls, 1);
      // Scanner route remains mounted (did not pop back to Launch scanner).
      expect(find.text('Launch scanner'), findsNothing);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(find.text('Launch scanner'), findsNothing);

      // Actual backgrounding pops the scanner route.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(find.text('Launch scanner'), findsOneWidget);
    },
  );

  testWidgets(
    'transient inactive during persisting hides PII without deadlocking commit',
    (tester) async {
      final sampleId = closedAlpha ? '2024-004821' : 'SYNTHETIC-0001';
      late ValueChanged<String?> emitQr;
      final commitGate = Completer<ScannerCommitResult>();
      var detectionActive = true;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: FilledButton(
                onPressed: () {
                  Navigator.of(context).push<void>(
                    MaterialPageRoute<void>(
                      builder: (_) => StudentQrScannerPage(
                        session: ScannerSessionConfig(
                          eventTitle: 'Assembly',
                          organizationLabel: 'BSIT Society',
                          checkpoints: const [
                            ScannerCheckpointOption(
                              id: 'cp-1',
                              label: 'Gate A',
                              direction: 'IN',
                              windowLabel: '08:00 - 10:00',
                            ),
                          ],
                          initialCheckpointId: 'cp-1',
                          initialSavedCount: 0,
                          isLocalOnly: true,
                          confirmTitle: 'Confirm local capture',
                          confirmActionLabel: 'Save & next',
                          confirmNotice: 'Local only.',
                          onDetectionActiveChanged: (active) =>
                              detectionActive = active,
                          onObserve: (studentId) async => ScannerObservation(
                            studentId: studentId,
                            maskedStudentId: maskStudentId(studentId),
                            studentFullName: 'Mikaela S. Alonzo',
                            studentYearLevel: '3rd Year',
                            checkpointLabel: 'Gate A',
                            checkpointDirection: 'IN',
                          ),
                          onConfirm: () => commitGate.future,
                          onCancel: () {},
                        ),
                        scannerBuilder: (_, onValue, _) {
                          emitQr = onValue;
                          return const ColoredBox(color: Colors.black);
                        },
                      ),
                    ),
                  );
                },
                child: const Text('Launch scanner'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Launch scanner'));
      await tester.pumpAndSettle();
      emitQr(sampleId);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save & next'));
      await tester.pump();

      // Transient inactive during commit hides PII immediately.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      expect(find.text('Mikaela S. Alonzo'), findsNothing);
      expect(detectionActive, isFalse);

      // Commit finishes while inactive: must transition cleanly out of persisting
      // without re-arming detection until resumed.
      commitGate.complete(const ScannerCommitResult(feedbackMessage: 'Saved'));
      await tester.pump();
      expect(detectionActive, isFalse);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(detectionActive, isTrue);
      // Scanner is not wedged: next scan still works.
      emitQr(sampleId);
      await tester.pumpAndSettle();
      expect(find.text('Mikaela S. Alonzo'), findsOneWidget);
    },
  );

  testWidgets(
    'permission denial panel survives inactive dialog transition and pops on paused',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: FilledButton(
                onPressed: () {
                  Navigator.of(context).push<void>(
                    MaterialPageRoute<void>(
                      builder: (_) => StudentQrScannerPage(
                        openSettings: () async => true,
                        scannerBuilder: (_, _, onProblem) => FilledButton(
                          onPressed: () =>
                              onProblem(ScannerProblem.permissionDenied),
                          child: const Text('Deny permission'),
                        ),
                      ),
                    ),
                  );
                },
                child: const Text('Open scanner'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open scanner'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Deny permission'));
      await tester.pumpAndSettle();
      expect(find.text('Open settings'), findsOneWidget);

      // Transient inactive -> resumed keeps the denial panel reachable.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(find.text('Check camera again'), findsOneWidget);
      expect(find.text('Open scanner'), findsNothing);

      // Real backgrounding (paused) pops the scanner cleanly.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(find.text('Open scanner'), findsOneWidget);
    },
  );

  testWidgets(
    'duplicate scan during observation shows Already scanned feedback and resumes on dismiss',
    (tester) async {
      void Function(String?)? emitQr;
      var cancelCalls = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: StudentQrScannerPage(
            scannerBuilder: (_, onValue, _) {
              emitQr = onValue;
              return const SizedBox.expand();
            },
            session: ScannerSessionConfig(
              eventTitle: 'QA Event',
              organizationLabel: 'DASH QA Organization',
              checkpoints: const [
                ScannerCheckpointOption(
                  id: 'cp-1',
                  label: 'Gate In',
                  direction: 'IN',
                  windowLabel: '08:00 – 12:00 PHT',
                ),
              ],
              initialCheckpointId: 'cp-1',
              initialSavedCount: 1,
              isLocalOnly: true,
              confirmTitle: 'Confirm local capture',
              confirmActionLabel: 'Save & next',
              confirmNotice: 'Encrypted local storage.',
              onObserve: (_) async {
                throw const ScannerDuplicateException(
                  '••••3456 is already scanned locally for this checkpoint. '
                  'Existing evidence is preserved.',
                );
              },
              onConfirm: () async =>
                  const ScannerCommitResult(feedbackMessage: 'Saved'),
              onCancel: () => cancelCalls++,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      emitQr!('00000123456');
      await tester.pumpAndSettle();

      expect(find.text('Already scanned'), findsOneWidget);
      expect(
        find.textContaining('••••3456 is already scanned locally'),
        findsOneWidget,
      );
      expect(cancelCalls, 1);

      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();
      expect(find.text('Already scanned'), findsNothing);
    },
  );

  testWidgets(
    'duplicate race during confirmation shows Already scanned feedback instead of generic error',
    (tester) async {
      void Function(String?)? emitQr;

      await tester.pumpWidget(
        MaterialApp(
          home: StudentQrScannerPage(
            scannerBuilder: (_, onValue, _) {
              emitQr = onValue;
              return const SizedBox.expand();
            },
            session: ScannerSessionConfig(
              eventTitle: 'QA Event',
              organizationLabel: 'DASH QA Organization',
              checkpoints: const [
                ScannerCheckpointOption(
                  id: 'cp-1',
                  label: 'Gate In',
                  direction: 'IN',
                  windowLabel: '08:00 – 12:00 PHT',
                ),
              ],
              initialCheckpointId: 'cp-1',
              initialSavedCount: 1,
              isLocalOnly: true,
              confirmTitle: 'Confirm local capture',
              confirmActionLabel: 'Save & next',
              confirmNotice: 'Encrypted local storage.',
              onObserve: (id) async => ScannerObservation(
                studentId: id,
                maskedStudentId: maskStudentId(id),
                checkpointLabel: 'Gate In',
                checkpointDirection: 'IN',
              ),
              onConfirm: () async {
                throw const ScannerDuplicateException(
                  '••••3456 is already scanned and submitted for this checkpoint. '
                  'Existing evidence is preserved.',
                );
              },
              onCancel: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      emitQr!('00000123456');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save & next'));
      await tester.pumpAndSettle();

      expect(find.text('Already scanned'), findsOneWidget);
      expect(
        find.textContaining('already scanned and submitted'),
        findsOneWidget,
      );
      expect(find.text('Could not save scan'), findsNothing);
    },
  );
}
