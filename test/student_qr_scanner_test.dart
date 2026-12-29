import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hnu_dash_mobile/dash_theme.dart';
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
        closedAlpha ? 'This QR code is not a valid Student ID Number.' : 'This build accepts approved QA QR codes only. General student IDs are not enabled yet.',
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
            ? 'HNU DASH needs camera access to scan student HNU IDs during this closed alpha.'
            : 'HNU DASH needs camera access to scan approved QA QR codes. General student ID scanning is not enabled in this build.',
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
    'WP02: duplicate during observation shows non-blocking warning toast, suppresses consecutive repeats, and allows different student immediately',
    (tester) async {
      void Function(String?)? emitQr;
      var cancelCalls = 0;
      final observedIds = <String>[];
      final detectionStates = <bool>[];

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
              onDetectionActiveChanged: detectionStates.add,
              onObserve: (id) async {
                observedIds.add(id);
                if (id == '00000123456') {
                  throw const ScannerDuplicateException(
                    '••••3456 is already scanned locally for this checkpoint. '
                    'Existing evidence is preserved.',
                  );
                }
                return ScannerObservation(
                  studentId: id,
                  maskedStudentId: maskStudentId(id),
                  checkpointLabel: 'Gate In',
                  checkpointDirection: 'IN',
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

      // First duplicate triggers warning toast (non-blocking) and re-arms detection.
      emitQr!('00000123456');
      await tester.pump();
      await tester.pump();

      expect(find.text('Already scanned'), findsNothing);
      expect(find.text('Try again'), findsNothing);
      expect(
        find.textContaining('••••3456 is already scanned locally'),
        findsOneWidget,
      );
      expect(cancelCalls, 1);
      expect(observedIds, ['00000123456']);
      expect(detectionStates, [false, true]);

      // Consecutive callbacks for the same held QR are suppressed without
      // additional onObserve calls, camera pause/restart, or cancel calls.
      emitQr!('00000123456');
      emitQr!('00000123456');
      await tester.pump();
      expect(observedIds, ['00000123456']);
      expect(cancelCalls, 1);
      expect(detectionStates, [false, true]);

      // Different student immediately proceeds to explicit confirmation.
      emitQr!('SYNTHETIC-002');
      await tester.pump();
      await tester.pump();
      expect(observedIds, ['00000123456', 'SYNTHETIC-002']);
      expect(find.text('Confirm local capture'), findsOneWidget);
      expect(find.text('Save & next'), findsOneWidget);

      // Flush pending toast timer cleanly before teardown.
      await tester.pump(const Duration(seconds: 4));
    },
  );

  testWidgets(
    'WP02: duplicate race during confirmation shows non-blocking warning toast, preserves saved count, and suppresses repeats',
    (tester) async {
      void Function(String?)? emitQr;
      var observeCalls = 0;
      var cancelCalls = 0;
      final detectionStates = <bool>[];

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
              onDetectionActiveChanged: detectionStates.add,
              onObserve: (id) async {
                observeCalls++;
                return ScannerObservation(
                  studentId: id,
                  maskedStudentId: maskStudentId(id),
                  checkpointLabel: 'Gate In',
                  checkpointDirection: 'IN',
                );
              },
              onConfirm: () async {
                throw const ScannerDuplicateException(
                  '••••3456 is already scanned and submitted for this checkpoint. '
                  'Existing evidence is preserved.',
                );
              },
              onCancel: () => cancelCalls++,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      emitQr!('00000123456');
      await tester.pump();
      await tester.pump();
      await tester.tap(find.text('Save & next'));
      await tester.pump();
      await tester.pump();

      expect(find.text('Already scanned'), findsNothing);
      expect(find.text('Couldn\'t save scan'), findsNothing);
      expect(
        find.textContaining('already scanned and submitted'),
        findsOneWidget,
      );
      expect(find.text('Offline · 1 queued'), findsOneWidget);
      expect(cancelCalls, 1);
      expect(detectionStates.last, isTrue);

      // Repeated callback for same QR stays suppressed.
      emitQr!('00000123456');
      await tester.pump();
      expect(observeCalls, 1);

      await tester.pump(const Duration(seconds: 4));
    },
  );

  testWidgets(
    'WP02: checkpoint change, lifecycle inactive/resume, and account event reset suppression; late duplicate cannot restore stale suppression',
    (tester) async {
      void Function(String?)? emitQr;
      var observeCalls = 0;
      var selectedCheckpoint = 'cp-1';
      final accountController = StreamController<String?>.broadcast();
      addTearDown(accountController.close);
      Completer<ScannerObservation>? delayedObserve;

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
                ScannerCheckpointOption(
                  id: 'cp-2',
                  label: 'Gate Out',
                  direction: 'OUT',
                  windowLabel: '12:00 – 14:00 PHT',
                ),
              ],
              initialCheckpointId: 'cp-1',
              initialSavedCount: 0,
              isLocalOnly: true,
              confirmTitle: 'Confirm local capture',
              confirmActionLabel: 'Save & next',
              confirmNotice: 'Encrypted local storage.',
              accountChanges: accountController.stream,
              isSessionValid: () => true,
              onSelectCheckpoint: (id) => selectedCheckpoint = id,
              onObserve: (id) async {
                observeCalls++;
                if (delayedObserve != null) {
                  return delayedObserve.future;
                }
                throw const ScannerDuplicateException(
                  '••••3456 already scanned.',
                );
              },
              onConfirm: () async =>
                  const ScannerCommitResult(feedbackMessage: 'Saved'),
              onCancel: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1. Trigger duplicate and verify suppression.
      emitQr!('00000123456');
      await tester.pump();
      await tester.pump();
      expect(observeCalls, 1);

      emitQr!('00000123456');
      await tester.pump();
      expect(observeCalls, 1);

      // 2. Switch checkpoint -> clears suppression.
      await tester.tap(find.byKey(const Key('scanner-checkpoint-switcher')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Gate Out'));
      await tester.pumpAndSettle();
      expect(selectedCheckpoint, 'cp-2');

      emitQr!('00000123456');
      await tester.pump();
      await tester.pump();
      expect(observeCalls, 2);

      // 3. Inactive -> resumed clears suppression.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();

      emitQr!('00000123456');
      await tester.pump();
      await tester.pump();
      expect(observeCalls, 3);

      // 4. Account change event clears suppression.
      accountController.add('staff-revalidated');
      await tester.pump();

      emitQr!('00000123456');
      await tester.pump();
      await tester.pump();
      expect(observeCalls, 4);

      // 5. Late async duplicate after lifecycle invalidation cannot repopulate suppression.
      accountController.add('staff-revalidated');
      await tester.pump();
      delayedObserve = Completer<ScannerObservation>();
      emitQr!('00000123456');
      await tester.pump();
      expect(observeCalls, 5);

      // Lifecycle goes inactive while onObserve is in flight.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();

      // Late duplicate completes after invalidation.
      delayedObserve.completeError(
        const ScannerDuplicateException('Late duplicate'),
      );
      await tester.pump();
      delayedObserve = null;

      // Resume foreground: same QR must NOT be suppressed by the late error.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      emitQr!('00000123456');
      await tester.pump();
      await tester.pump();
      expect(observeCalls, 6);

      await tester.pump(const Duration(seconds: 4));
    },
  );

  testWidgets(
    'WP02: genuine persistence failure and blocked claim remain blocking with detection paused until explicit Try again',
    (tester) async {
      void Function(String?)? emitQr;
      final detectionStates = <bool>[];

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
              onDetectionActiveChanged: detectionStates.add,
              onObserve: (id) async => ScannerObservation(
                studentId: id,
                maskedStudentId: maskStudentId(id),
                checkpointLabel: 'Gate In',
                checkpointDirection: 'IN',
              ),
              onConfirm: () async {
                throw StateError(
                  'Resolve or escalate the original evidence first.',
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

      expect(find.text('Couldn\'t save scan'), findsOneWidget);
      expect(find.text('Try again'), findsOneWidget);
      expect(detectionStates.last, isFalse);

      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();
      expect(find.text('Couldn\'t save scan'), findsNothing);
      expect(detectionStates.last, isTrue);
    },
  );

  testWidgets(
    'WP04: complete scanner screen at 320x640 and 2.0x text scale keeps long checkpoint names, warning toast, camera viewport, targets, semantics, and confirmation lock accessible',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      void Function(String?)? emitQr;
      const longCpA = 'Main Auditorium North Entrance — Upper Mezzanine Gate A';
      const longCpB = 'Main Auditorium North Entrance — Upper Mezzanine Gate B';
      final cameraKey = GlobalKey();

      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(320, 640),
              padding: EdgeInsets.only(top: 24, bottom: 16),
              textScaler: TextScaler.linear(2.0),
            ),
            child: StudentQrScannerPage(
              scannerBuilder: (_, onValue, _) {
                emitQr = onValue;
                return ColoredBox(key: cameraKey, color: Colors.black);
              },
              session: ScannerSessionConfig(
                eventTitle: 'Annual Campus Orientation Assembly',
                organizationLabel: 'College of Computer Studies',
                checkpoints: const [
                  ScannerCheckpointOption(
                    id: 'cp-a',
                    label: longCpA,
                    direction: 'IN',
                    windowLabel: '08:00 – 12:00 PHT',
                  ),
                  ScannerCheckpointOption(
                    id: 'cp-b',
                    label: longCpB,
                    direction: 'OUT',
                    windowLabel: '12:00 – 14:00 PHT',
                  ),
                ],
                initialCheckpointId: 'cp-a',
                initialSavedCount: 4,
                isLocalOnly: true,
                confirmTitle: 'Confirm local capture',
                confirmActionLabel: 'Save & next',
                confirmNotice: 'Encrypted local storage.',
                onSelectCheckpoint: (_) {},
                onObserve: (id) async {
                  if (id == '00000123456') {
                    throw const ScannerDuplicateException(
                      '••••3456 was already scanned on this device for this checkpoint. '
                      'No duplicate was saved.',
                    );
                  }
                  return ScannerObservation(
                    studentId: id,
                    maskedStudentId: maskStudentId(id),
                    checkpointLabel: longCpA,
                    checkpointDirection: 'IN',
                  );
                },
                onConfirm: () async =>
                    const ScannerCommitResult(feedbackMessage: 'Saved'),
                onCancel: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // Long checkpoint name remains distinguishable (not arbitrarily truncated).
      expect(find.text(longCpA), findsOneWidget);

      // Interactive switcher target meets >= 48x48dp Android guidance.
      final switcherFinder = find.byKey(
        const Key('scanner-checkpoint-switcher'),
      );
      final switcherSize = tester.getSize(switcherFinder);
      expect(switcherSize.width, greaterThanOrEqualTo(48));
      expect(switcherSize.height, greaterThanOrEqualTo(48));

      // Semantics expose full checkpoint identity, direction, and switchability.
      final semanticsHandle = tester.ensureSemantics();
      try {
        expect(
          tester.getSemantics(switcherFinder).label,
          contains('Checkpoint $longCpA, IN. Tap to switch'),
        );

        // Camera surface retains positive usable viewport height.
        final cameraSize = tester.getSize(find.byKey(cameraKey));
        expect(cameraSize.height, greaterThan(100));

        // Warning toast remains visible without overflow.
        emitQr!('00000123456');
        await tester.pump();
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(
          find.textContaining('••••3456 was already scanned on this device'),
          findsOneWidget,
        );

        // Confirmation locks checkpoint switching and announces locked state.
        emitQr!('SYNTHETIC-002');
        await tester.pump();
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.text('Confirm local capture'), findsOneWidget);
        expect(
          tester.getSemantics(switcherFinder).label,
          contains('Locked during confirmation'),
        );

        await tester.pump(const Duration(seconds: 4));
      } finally {
        semanticsHandle.dispose();
      }
    },
  );

  testWidgets(
    'WP02-FE03: interrupted confirmation completing with duplicate after inactive->resumed does not restore stale suppression',
    (tester) async {
      void Function(String?)? emitQr;
      var observeCalls = 0;
      final confirmCompleter = Completer<ScannerCommitResult>();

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
              onObserve: (id) async {
                observeCalls++;
                if (observeCalls == 1) {
                  return ScannerObservation(
                    studentId: id,
                    maskedStudentId: maskStudentId(id),
                    checkpointLabel: 'Gate In',
                    checkpointDirection: 'IN',
                  );
                }
                throw const ScannerDuplicateException(
                  '••••3456 was already scanned on this device for this checkpoint. '
                  'No duplicate was saved.',
                );
              },
              onConfirm: () => confirmCompleter.future,
              onCancel: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1. Scan student and start confirmation.
      emitQr!('00000123456');
      await tester.pumpAndSettle();
      expect(observeCalls, 1);

      // 2. Tap confirm (persisting delayed via Completer).
      await tester.tap(find.text('Save & next'));
      await tester.pump();

      // 3. Transition inactive (hides pending observation).
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();

      // 4. Resume foreground while confirm is still in flight.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();

      // 5. Delayed confirmation fails with ScannerDuplicateException.
      confirmCompleter.completeError(
        const ScannerDuplicateException('Stale duplicate confirmation'),
      );
      await tester.pump();
      await tester.pump();

      // 6-7. Scan the same student again: must reach authoritative duplicate
      // classification rather than being suppressed by the interrupted confirm.
      emitQr!('00000123456');
      await tester.pump();
      await tester.pump();
      expect(observeCalls, 2);
      expect(
        find.textContaining('••••3456 was already scanned on this device'),
        findsOneWidget,
      );

      await tester.pump(const Duration(seconds: 4));
    },
  );

  testWidgets(
    'WP04-FE04: compact 320x640 2.0x warning toast with production DASH theme is reachable/scrollable without overflow or blocking camera interaction',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      void Function(String?)? emitQr;
      var cameraTapped = 0;
      const longCpA = 'Main Auditorium North Entrance — Upper Mezzanine Gate A';
      const longCpB = 'Main Auditorium North Entrance — Upper Mezzanine Gate B';
      const duplicateWarning =
          '••••3456 was already scanned on this device for this checkpoint. '
          'No duplicate was saved.';

      await tester.pumpWidget(
        MaterialApp(
          theme: dashTheme(Brightness.light),
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(320, 640),
              padding: EdgeInsets.only(top: 24, bottom: 16),
              textScaler: TextScaler.linear(2.0),
            ),
            child: StudentQrScannerPage(
              scannerBuilder: (_, onValue, _) {
                emitQr = onValue;
                return GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => cameraTapped++,
                  child: const ColoredBox(color: Colors.black),
                );
              },
              session: ScannerSessionConfig(
                eventTitle: 'Annual Campus Orientation Assembly',
                organizationLabel: 'College of Computer Studies',
                checkpoints: const [
                  ScannerCheckpointOption(
                    id: 'cp-a',
                    label: longCpA,
                    direction: 'IN',
                    windowLabel: '08:00 – 12:00 PHT',
                  ),
                  ScannerCheckpointOption(
                    id: 'cp-b',
                    label: longCpB,
                    direction: 'OUT',
                    windowLabel: '12:00 – 14:00 PHT',
                  ),
                ],
                initialCheckpointId: 'cp-a',
                initialSavedCount: 4,
                isLocalOnly: true,
                confirmTitle: 'Confirm local capture',
                confirmActionLabel: 'Save & next',
                confirmNotice: 'Encrypted local storage.',
                onSelectCheckpoint: (_) {},
                onObserve: (id) async {
                  if (id == '00000123456') {
                    throw const ScannerDuplicateException(duplicateWarning);
                  }
                  return ScannerObservation(
                    studentId: id,
                    maskedStudentId: maskStudentId(id),
                    checkpointLabel: longCpA,
                    checkpointDirection: 'IN',
                  );
                },
                onConfirm: () async =>
                    const ScannerCommitResult(feedbackMessage: 'Saved'),
                onCancel: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      emitQr!('00000123456');
      await tester.pump();
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.text(duplicateWarning), findsOneWidget);

      // The warning scroll container is NOT trapped inside IgnorePointer, so
      // if content overflows vertically the user can scroll to read all of it.
      final toastScrollFinder = find.byKey(const Key('scanner-toast-scroll'));
      expect(toastScrollFinder, findsOneWidget);
      final scrollable = tester.state<ScrollableState>(
        find.descendant(
          of: toastScrollFinder,
          matching: find.byType(Scrollable),
        ),
      );
      if (scrollable.position.maxScrollExtent > 0) {
        await tester.drag(toastScrollFinder, const Offset(0, -120));
        await tester.pump();
        expect(scrollable.position.pixels, greaterThan(0));
      }

      // Camera interaction remains unblocked outside the warning toast and
      // scanning a different student immediately proceeds.
      final toastBottom = tester.getBottomLeft(toastScrollFinder).dy;
      final cameraBottom = tester
          .getBottomLeft(find.byType(GestureDetector).first)
          .dy;
      if (cameraBottom - toastBottom > 12) {
        await tester.tapAt(Offset(160, (toastBottom + cameraBottom) / 2));
        await tester.pump();
        expect(cameraTapped, 1);
      }

      emitQr!('SYNTHETIC-002');
      await tester.pump();
      await tester.pump();
      expect(find.text('Confirm local capture'), findsOneWidget);

      await tester.pump(const Duration(seconds: 4));
    },
  );
}
