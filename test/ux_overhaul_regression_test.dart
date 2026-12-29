import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hnu_dash_mobile/dash_theme.dart';
import 'package:hnu_dash_mobile/development_scan_policy.dart';
import 'package:hnu_dash_mobile/entry_v2.dart';
import 'package:hnu_dash_mobile/entry_v2_workspace.dart';
import 'package:hnu_dash_mobile/offline_capture.dart';
import 'package:hnu_dash_mobile/offline_v2.dart';
import 'package:hnu_dash_mobile/offline_v2_gateway.dart';
import 'package:hnu_dash_mobile/scan_ingestion.dart';
import 'package:hnu_dash_mobile/secure_attendance_store.dart';
import 'package:hnu_dash_mobile/secure_value_store.dart';
import 'package:hnu_dash_mobile/staff_workspace.dart';
import 'package:hnu_dash_mobile/student_qr_scanner.dart';
import 'package:hnu_dash_mobile/ui/dash_components.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'widget_test.dart' show FakeGateway, FakeScanGateway, buildApp;

class _MemoryKeyStore implements SecureValueStore {
  String? _value;
  @override
  Future<String?> read(String key) async => _value;
  @override
  Future<void> write(String key, String value) async => _value = value;
  @override
  Future<void> delete(String key) async => _value = null;
}

void main() {
  group('Continuous scanner lifecycle safeguards', () {
    final checkpoints = const [
      ScannerCheckpointOption(
        id: 'cp-1',
        label: 'Morning Entry',
        direction: 'IN',
        windowLabel: 'Dec 16, 2026 · 08:00 – 10:00 PHT',
      ),
      ScannerCheckpointOption(
        id: 'cp-2',
        label: 'Afternoon Exit',
        direction: 'OUT',
        windowLabel: 'Dec 16, 2026 · 15:30 – 17:00 PHT',
      ),
    ];

    testWidgets(
      'pauses detection through observe/warning/confirm/persist, blocks duplicates and checkpoint switch, then re-arms only after persist',
      (tester) async {
        final detectionLog = <bool>[];
        var observeCalls = 0;
        var ackCalls = 0;
        var confirmCalls = 0;
        var cancelCalls = 0;
        String activeCp = 'cp-1';
        late Completer<ScannerObservation> observeCompleter;
        late Completer<ScannerCommitResult> confirmCompleter;
        late ValueChanged<String?> emitQr;

        final qr1 = closedAlpha ? '2024-00111' : '00000123456';
        final qr2 = closedAlpha ? '2024-00222' : 'SYNTHETIC-9988';

        await tester.pumpWidget(
          MaterialApp(
            theme: dashTheme(Brightness.light),
            home: StudentQrScannerPage(
              scannerBuilder: (_, onValue, _) {
                emitQr = onValue;
                return const ColoredBox(color: Colors.black);
              },
              session: ScannerSessionConfig(
                eventTitle: 'CCS Tech Summit 2026',
                organizationLabel: 'BSIT Society',
                checkpoints: checkpoints,
                initialCheckpointId: activeCp,
                initialSavedCount: 0,
                isLocalOnly: true,
                confirmTitle: 'Confirm local capture',
                confirmActionLabel: 'Save & next',
                confirmNotice: 'Local only. Not finalized attendance.',
                onDetectionActiveChanged: detectionLog.add,
                onSelectCheckpoint: (id) => activeCp = id,
                onObserve: (id) {
                  observeCalls++;
                  observeCompleter = Completer<ScannerObservation>();
                  return observeCompleter.future;
                },
                onAcknowledgeWarning: () => ackCalls++,
                onConfirm: () {
                  confirmCalls++;
                  confirmCompleter = Completer<ScannerCommitResult>();
                  return confirmCompleter.future;
                },
                onCancel: () => cancelCalls++,
              ),
            ),
          ),
        );

        // 1. Trigger first QR; detection pauses synchronously BEFORE observe resolves.
        emitQr(qr1);
        await tester.pump();
        expect(observeCalls, 1);
        expect(detectionLog, [false]);

        // Duplicate callback during observation is dropped.
        emitQr(qr1);
        emitQr(qr2);
        await tester.pump();
        expect(observeCalls, 1);

        // Complete observation with schedule warning.
        observeCompleter.complete(
          ScannerObservation(
            studentId: qr1,
            maskedStudentId: maskStudentId(qr1),
            checkpointLabel: 'Morning Entry',
            checkpointDirection: 'IN',
            warningTitle: 'Schedule warning',
            warningMessage: 'Before planned window.',
            requiresWarningAck: true,
          ),
        );
        await tester.pumpAndSettle();

        // Warning acknowledgement required before Save & next appears.
        expect(find.text('Schedule warning'), findsOneWidget);
        expect(find.text('Save & next'), findsNothing);
        // Checkpoint switching locked while pending confirmation.
        await tester.tap(
          find.byKey(const Key('scanner-checkpoint-switcher')),
          warnIfMissed: false,
        );
        await tester.pumpAndSettle();
        expect(find.text('Switch checkpoint'), findsNothing);
        expect(activeCp, 'cp-1');

        // Duplicate QR while warning sheet visible is dropped.
        emitQr(qr2);
        await tester.pump();
        expect(observeCalls, 1);

        // Explicitly acknowledge warning.
        await tester.tap(find.text('Continue anyway'));
        await tester.pumpAndSettle();
        expect(ackCalls, 1);
        expect(find.text('Confirm local capture'), findsOneWidget);
        expect(find.text(maskStudentId(qr1)), findsOneWidget);
        expect(find.textContaining(qr1), findsNothing);
        expect(detectionLog, [false]);

        // Confirm capture — stays paused during async persistence.
        await tester.tap(find.text('Save & next'));
        await tester.pump();
        expect(confirmCalls, 1);
        expect(detectionLog, [false]);

        // Concurrent tap & duplicate QR while persisting are dropped.
        emitQr(qr2);
        await tester.pump();
        expect(observeCalls, 1);
        expect(confirmCalls, 1);

        // Complete persistence — detection re-arms now.
        confirmCompleter.complete(
          ScannerCommitResult(
            feedbackMessage: 'Saved locally · ${maskStudentId(qr1)}',
            savedCount: 1,
          ),
        );
        await tester.pumpAndSettle();
        expect(detectionLog, [false, true]);
        expect(find.text('Offline · 1 queued'), findsOneWidget);
        expect(cancelCalls, 0);

        // 2. Switch checkpoint cleanly while idle scanning.
        await tester.tap(find.byKey(const Key('scanner-checkpoint-switcher')));
        await tester.pumpAndSettle();
        expect(find.text('Switch checkpoint'), findsOneWidget);
        expect(detectionLog, [false, true, false]);
        await tester.tap(find.text('Afternoon Exit'));
        await tester.pumpAndSettle();
        expect(activeCp, 'cp-2');
        expect(detectionLog, [false, true, false, true]);

        // 3. Second continuous scan works without reopening scanner.
        emitQr(qr2);
        await tester.pump();
        expect(observeCalls, 2);
        observeCompleter.complete(
          ScannerObservation(
            studentId: qr2,
            maskedStudentId: maskStudentId(qr2),
            checkpointLabel: 'Afternoon Exit',
            checkpointDirection: 'OUT',
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Save & next'));
        await tester.pump();
        confirmCompleter.complete(
          ScannerCommitResult(
            feedbackMessage: 'Saved locally · ${maskStudentId(qr2)}',
            savedCount: 2,
          ),
        );
        await tester.pumpAndSettle();
        expect(confirmCalls, 2);
        expect(find.text('Offline · 2 queued'), findsOneWidget);
      },
    );

    testWidgets(
      'explicit cancel re-arms detection while persistence error stays paused until explicit dismiss',
      (tester) async {
        final detectionLog = <bool>[];
        var cancelCalls = 0;
        var observeCalls = 0;
        late ValueChanged<String?> emitQr;
        final qr = closedAlpha ? '2024-00333' : '00000123456';

        await tester.pumpWidget(
          MaterialApp(
            theme: dashTheme(Brightness.light),
            home: StudentQrScannerPage(
              scannerBuilder: (_, onValue, _) {
                emitQr = onValue;
                return const ColoredBox(color: Colors.black);
              },
              session: ScannerSessionConfig(
                eventTitle: 'CCS Tech Summit 2026',
                organizationLabel: 'BSIT Society',
                checkpoints: checkpoints,
                initialCheckpointId: 'cp-1',
                initialSavedCount: 0,
                isLocalOnly: true,
                confirmTitle: 'Confirm local capture',
                confirmActionLabel: 'Save & next',
                confirmNotice: 'Local only.',
                onDetectionActiveChanged: detectionLog.add,
                onObserve: (id) async {
                  observeCalls++;
                  return ScannerObservation(
                    studentId: id,
                    maskedStudentId: maskStudentId(id),
                    checkpointLabel: 'Morning Entry',
                    checkpointDirection: 'IN',
                  );
                },
                onConfirm: () async =>
                    throw StateError('SQLCipher write error'),
                onCancel: () => cancelCalls++,
              ),
            ),
          ),
        );

        // Cancel flow re-arms detection cleanly.
        emitQr(qr);
        await tester.pumpAndSettle();
        expect(detectionLog, [false]);
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(cancelCalls, 1);
        expect(detectionLog, [false, true]);

        // Persistence error stays paused — NEVER auto-rearms!
        emitQr(qr);
        await tester.pumpAndSettle();
        expect(detectionLog, [false, true, false]);
        await tester.tap(find.text('Save & next'));
        await tester.pumpAndSettle();
        expect(find.text('Couldn\'t save scan'), findsOneWidget);
        expect(detectionLog, [false, true, false]);

        // Emitting another QR while in error state is ignored.
        emitQr(qr);
        await tester.pump();
        expect(observeCalls, 2);

        // Explicit dismissal re-arms detection cleanly.
        await tester.tap(find.text('Try again'));
        await tester.pumpAndSettle();
        expect(detectionLog, [false, true, false, true]);
      },
    );

    testWidgets(
      'F01: ignores QR callbacks while checkpoint picker is open (both value and BarcodeCapture paths), then resumes on selected checkpoint',
      (tester) async {
        final detectionLog = <bool>[];
        final observedWithCheckpoint = <(String, String)>[];
        String activeCp = 'cp-1';
        late ValueChanged<String?> emitQr;

        final qr1 = closedAlpha ? '2024-00501' : '00000123456';
        final qr2 = closedAlpha ? '2024-00502' : 'SYNTHETIC-9988';

        await tester.pumpWidget(
          MaterialApp(
            theme: dashTheme(Brightness.light),
            home: StudentQrScannerPage(
              scannerBuilder: (_, onValue, _) {
                emitQr = onValue;
                return const ColoredBox(color: Colors.black);
              },
              session: ScannerSessionConfig(
                eventTitle: 'CCS Tech Summit 2026',
                organizationLabel: 'BSIT Society',
                checkpoints: checkpoints,
                initialCheckpointId: activeCp,
                initialSavedCount: 0,
                isLocalOnly: true,
                confirmTitle: 'Confirm local capture',
                confirmActionLabel: 'Save & next',
                confirmNotice: 'Local only.',
                onDetectionActiveChanged: detectionLog.add,
                onSelectCheckpoint: (id) => activeCp = id,
                onObserve: (id) async {
                  final cp = checkpoints.singleWhere((c) => c.id == activeCp);
                  observedWithCheckpoint.add((id, cp.id));
                  return ScannerObservation(
                    studentId: id,
                    maskedStudentId: maskStudentId(id),
                    checkpointLabel: cp.label,
                    checkpointDirection: cp.direction,
                  );
                },
                onConfirm: () async => const ScannerCommitResult(
                  feedbackMessage: 'Saved locally',
                  savedCount: 1,
                ),
                onCancel: () {},
              ),
            ),
          ),
        );

        // Open checkpoint picker — detection pauses synchronously.
        await tester.tap(find.byKey(const Key('scanner-checkpoint-switcher')));
        await tester.pumpAndSettle();
        expect(find.text('Switch checkpoint'), findsOneWidget);
        expect(detectionLog, [false]);

        // Valid and invalid QR emissions while picker is open MUST be ignored.
        emitQr(qr1);
        emitQr('NOT A VALID QR!');
        await tester.pump();
        expect(observedWithCheckpoint, isEmpty);
        expect(find.text('Confirm local capture'), findsNothing);
        expect(
          find.text('This QR code is not a valid Student ID Number.'),
          findsNothing,
        );
        expect(find.text('Switch checkpoint'), findsOneWidget);

        // Select Afternoon Exit — picker closes and detection re-arms.
        await tester.tap(find.text('Afternoon Exit'));
        await tester.pumpAndSettle();
        expect(activeCp, 'cp-2');
        expect(detectionLog, [false, true]);
        expect(observedWithCheckpoint, isEmpty);

        // Next QR after picker dismiss is observed against cp-2 (Afternoon Exit).
        emitQr(qr2);
        await tester.pumpAndSettle();
        expect(observedWithCheckpoint, [(qr2, 'cp-2')]);
        expect(find.text('Confirm local capture'), findsOneWidget);
        expect(find.text('Afternoon Exit (OUT)'), findsOneWidget);
        expect(find.text(maskStudentId(qr2)), findsOneWidget);
        expect(detectionLog, [false, true, false]);

        // Cancel & re-verify picker dismiss without changing checkpoint re-arms cleanly.
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(detectionLog, [false, true, false, true]);

        await tester.tap(find.byKey(const Key('scanner-checkpoint-switcher')));
        await tester.pumpAndSettle();
        expect(detectionLog, [false, true, false, true, false]);
        emitQr(qr1);
        await tester.pump();
        expect(observedWithCheckpoint, [(qr2, 'cp-2')]);
        // Dismiss modal bottom sheet without selecting a new checkpoint.
        Navigator.of(tester.element(find.text('Switch checkpoint'))).pop();
        await tester.pumpAndSettle();
        expect(activeCp, 'cp-2');
        expect(detectionLog, [false, true, false, true, false, true]);
      },
    );

    testWidgets(
      'F01: MobileScanner onDetect BarcodeCapture callback is also ignored while checkpoint picker is open',
      (tester) async {
        final detectionLog = <bool>[];
        var observeCalls = 0;
        String activeCp = 'cp-1';
        final qr = closedAlpha ? '2024-00503' : '00000123456';

        await tester.pumpWidget(
          MaterialApp(
            theme: dashTheme(Brightness.light),
            home: StudentQrScannerPage(
              session: ScannerSessionConfig(
                eventTitle: 'CCS Tech Summit 2026',
                organizationLabel: 'BSIT Society',
                checkpoints: checkpoints,
                initialCheckpointId: activeCp,
                initialSavedCount: 0,
                isLocalOnly: true,
                confirmTitle: 'Confirm local capture',
                confirmActionLabel: 'Save & next',
                confirmNotice: 'Local only.',
                onDetectionActiveChanged: detectionLog.add,
                onSelectCheckpoint: (id) => activeCp = id,
                onObserve: (id) async {
                  observeCalls++;
                  final cp = checkpoints.singleWhere((c) => c.id == activeCp);
                  return ScannerObservation(
                    studentId: id,
                    maskedStudentId: maskStudentId(id),
                    checkpointLabel: cp.label,
                    checkpointDirection: cp.direction,
                  );
                },
                onConfirm: () async => const ScannerCommitResult(
                  feedbackMessage: 'Saved locally',
                  savedCount: 1,
                ),
                onCancel: () {},
              ),
            ),
          ),
        );
        await tester.pump();

        final onDetect = tester
            .widget<MobileScanner>(find.byType(MobileScanner))
            .onDetect!;

        // Open checkpoint picker.
        await tester.tap(find.byKey(const Key('scanner-checkpoint-switcher')));
        await tester.pumpAndSettle();
        expect(detectionLog, [false]);

        // Simulate in-flight single & multi-barcode frames from MobileScanner.
        onDetect(BarcodeCapture(barcodes: [Barcode(rawValue: qr)]));
        onDetect(
          BarcodeCapture(
            barcodes: [
              Barcode(rawValue: qr),
              Barcode(rawValue: qr),
            ],
          ),
        );
        await tester.pump();
        expect(observeCalls, 0);
        expect(
          find.text('Show one Student ID QR code at a time.'),
          findsNothing,
        );
        expect(find.text('Confirm local capture'), findsNothing);

        // Select Afternoon Exit, then verify onDetect works on cp-2.
        await tester.tap(find.text('Afternoon Exit'));
        await tester.pumpAndSettle();
        expect(activeCp, 'cp-2');
        expect(detectionLog, [false, true]);

        onDetect(BarcodeCapture(barcodes: [Barcode(rawValue: qr)]));
        await tester.pumpAndSettle();
        expect(observeCalls, 1);
        expect(find.text('Afternoon Exit (OUT)'), findsOneWidget);
      },
    );

    testWidgets(
      'safely terminates and cancels pending capture on backgrounding and account switch',
      (tester) async {
        final accountChanges = StreamController<String?>.broadcast();
        addTearDown(accountChanges.close);
        var sessionValid = true;
        var cancelCalls = 0;
        late ValueChanged<String?> emitQr;
        final qr = closedAlpha ? '2024-00444' : '00000123456';

        Future<void> openScanner() async {
          await tester.tap(find.text('Launch'));
          await tester.pumpAndSettle();
        }

        await tester.pumpWidget(
          MaterialApp(
            theme: dashTheme(Brightness.light),
            home: Builder(
              builder: (context) => Scaffold(
                body: FilledButton(
                  onPressed: () {
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => StudentQrScannerPage(
                          scannerBuilder: (_, onValue, _) {
                            emitQr = onValue;
                            return const ColoredBox(color: Colors.black);
                          },
                          session: ScannerSessionConfig(
                            eventTitle: 'CCS Tech Summit 2026',
                            organizationLabel: 'BSIT Society',
                            checkpoints: checkpoints,
                            initialCheckpointId: 'cp-1',
                            initialSavedCount: 0,
                            isLocalOnly: true,
                            confirmTitle: 'Confirm local capture',
                            confirmActionLabel: 'Save & next',
                            confirmNotice: 'Local only.',
                            accountChanges: accountChanges.stream,
                            isSessionValid: () => sessionValid,
                            onObserve: (id) async => ScannerObservation(
                              studentId: id,
                              maskedStudentId: maskStudentId(id),
                              checkpointLabel: 'Morning Entry',
                              checkpointDirection: 'IN',
                            ),
                            onConfirm: () async => const ScannerCommitResult(
                              feedbackMessage: 'ok',
                            ),
                            onCancel: () => cancelCalls++,
                          ),
                        ),
                      ),
                    );
                  },
                  child: const Text('Launch'),
                ),
              ),
            ),
          ),
        );

        // Backgrounding cancels pending capture and pops scanner.
        await openScanner();
        emitQr(qr);
        await tester.pumpAndSettle();
        expect(find.text('Confirm local capture'), findsOneWidget);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump();
        expect(cancelCalls, greaterThanOrEqualTo(1));
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();
        expect(find.text('Confirm local capture'), findsNothing);
        expect(find.text('Launch'), findsOneWidget);

        // Account switch cancels pending capture and pops scanner.
        cancelCalls = 0;
        sessionValid = true;
        await openScanner();
        emitQr(qr);
        await tester.pumpAndSettle();
        expect(find.text('Confirm local capture'), findsOneWidget);
        sessionValid = false;
        accountChanges.add('other-staff');
        await tester.pumpAndSettle();
        expect(find.text('Launch'), findsOneWidget);
        expect(cancelCalls, greaterThanOrEqualTo(1));
      },
    );

    testWidgets(
      'EntryV2Workspace continuous scanner preserves separate observation/confirmation timestamps and warning ack',
      (tester) async {
        const staffId = '10000000-0000-4000-8000-000000000001';
        const orgId = '20000000-0000-4000-8000-000000000001';
        const eventId = '30000000-0000-4000-8000-000000000001';
        const assignId = '40000000-0000-4000-8000-000000000001';
        const cpId = '50000000-0000-4000-8000-000000000001';
        const prepId = '60000000-0000-4000-8000-000000000001';

        late Directory dir;
        late SecureAttendanceStore store;
        await tester.runAsync(() async {
          dir = await Directory.systemTemp.createTemp('scanner-v2-reg-');
          store = await SecureAttendanceStore.open(
            staffUserId: staffId,
            databasePath: '${dir.path}/scans.db',
            legacyDatabasePath: '${dir.path}/legacy.db',
            keyStore: _MemoryKeyStore(),
          );
        });
        addTearDown(() async {
          await store.close();
          await dir.delete(recursive: true);
        });

        final cp = OfflineCheckpoint(
          cpId,
          'Morning Entry',
          'IN',
          DateTime.utc(2026, 12, 16, 1, 0),
          DateTime.utc(2026, 12, 16, 3, 0),
        );
        final scope = V2Scope(
          eventId: eventId,
          assignmentId: assignId,
          organizationId: orgId,
          checkpoints: [cp],
        );
        final anchorObs = V2Observation(
          elapsedMs: 1000,
          boot: '1',
          wallAt: '2026-12-16T00:05:00Z',
        );
        final req = store.reserveV2Request(scope, anchorObs);
        final prep = V2Preparation.parse(
          {
            'policy_version': 2,
            'preparation_id': prepId,
            'request_id': req.id,
            'event_id': eventId,
            'organization_id': orgId,
            'assignment_id': assignId,
            'staff_user_id': staffId,
            'issued_at': '2026-12-16T00:05:00Z',
            'assignment_assigned_at': '2026-12-15T10:00:00Z',
            'roster_frozen_at': '2026-12-15T12:00:00Z',
            'event_title': 'CCS Tech Summit 2026',
            'event_starts_at': '2026-12-16T00:00:00Z',
            'event_ends_at': '2026-12-16T09:00:00Z',
            'prepared_event_state': 'OPEN',
            'checkpoints': [cp.toJson()],
            'replayed': false,
          },
          scope,
          staffId,
          req.id,
        );
        store.saveV2Preparation(
          req,
          prep,
          V2Anchor(anchorObs, anchorObs, 'original'),
        );

        // Distinct timestamps: QR observed at 2000ms (early -> triggers warning),
        // confirmation observed later at 5500ms.
        final observations = <V2Observation>[
          V2Observation(
            elapsedMs: 2000,
            boot: '1',
            wallAt: '2026-12-16T00:05:01Z',
          ),
          V2Observation(
            elapsedMs: 5500,
            boot: '1',
            wallAt: '2026-12-16T00:05:05Z',
          ),
        ];
        var clockIdx = 0;

        final controller = OfflineV2Controller(
          store: store,
          currentStaffId: () => staffId,
          accountEpoch: () => 1,
          liveSession: () async =>
              const StaffScanSession(staffUserId: staffId, accessToken: 'tok'),
          foreground: () => true,
          rpc: (_, _, _) async => throw StateError('No RPC during capture'),
          clock: () async => observations[clockIdx++],
        );

        final discovery = V2Discovery(
          owner: staffId,
          available: () => true,
          session: () async =>
              const StaffScanSession(staffUserId: staffId, accessToken: 'tok'),
          rpc: (_, _, _) async => {
            'policy_version': 2,
            'items': [],
            'total': 0,
          },
        );

        late ValueChanged<String?> emitQr;
        final qr = closedAlpha ? '2024-00987' : '00000123456';

        await tester.pumpWidget(
          MaterialApp(
            theme: dashTheme(Brightness.light),
            home: EntryV2Workspace(
              controller: controller,
              discovery: discovery,
              accountChanges: const Stream<String?>.empty(),
              initialPreparationId: prepId,
              autoResumeCapture: true,
              focusedMode: true,
              scannerBuilder: (_, onValue, _) {
                emitQr = onValue;
                return const ColoredBox(color: Colors.black);
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.scrollUntilVisible(find.text('Open QR scanner'), 120);
        await tester.ensureVisible(find.text('Open QR scanner'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Open QR scanner'));
        await tester.pumpAndSettle();

        emitQr(qr);
        await tester.pumpAndSettle();
        expect(find.text('Outside scheduled time'), findsOneWidget);
        await tester.tap(find.text('Continue anyway'));
        await tester.pumpAndSettle();
        expect(find.text('Confirm attendance'), findsOneWidget);
        await tester.tap(find.text('Save & scan next'));
        await tester.pumpAndSettle();

        final claims = store.unresolvedV2Claims(prepId);
        expect(claims, hasLength(1));
        final clockPayload = claims.single.parameters['p_clock'] as Map;
        expect(clockPayload['qr_elapsed_ms'], 2000);
        expect(clockPayload['confirmation_elapsed_ms'], 5500);
        expect(find.text('Offline · 1 saved'), findsOneWidget);

        await tester.tap(find.text('Done scanning'));
        await tester.pumpAndSettle();
        expect(find.text('Done scanning'), findsOneWidget);
      },
    );
  });

  group('UX refinements, accessibility & responsive layout', () {
    testWidgets(
      'Sign-In renders minimalist splash mark, official Google mark, and no extraneous copy blocks',
      (tester) async {
        final gateway = FakeGateway();
        addTearDown(gateway.close);
        await tester.pumpWidget(buildApp(gateway));
        await tester.pumpAndSettle();

        expect(find.byType(DashSplashMark), findsOneWidget);
        expect(find.text('Continue with Google'), findsOneWidget);
        expect(find.byType(GoogleGMark), findsOneWidget);
        expect(find.text('Staff Attendance'), findsNothing);
        expect(find.textContaining('system theme'), findsNothing);
      },
    );

    testWidgets(
      'Background refresh retains existing event cards without flashing skeletons',
      (tester) async {
        final event = StaffEvent(
          'ev-1',
          'Annual University Leadership & Governance Congress',
          DateTime.utc(2026, 12, 16, 0),
          DateTime.utc(2026, 12, 16, 9),
          'OPEN',
        );
        final gateway = FakeGateway('staff-a')..assigned = [event];
        addTearDown(gateway.close);
        await tester.pumpWidget(buildApp(gateway));
        await tester.pumpAndSettle();
        expect(find.text(event.title), findsOneWidget);
        expect(find.byType(DashSkeletonCard), findsNothing);

        // Start refresh with held completer — existing event stays visible!
        gateway.pending = Completer<List<StaffEvent>>();
        await tester.tap(find.byTooltip('Refresh assignments'));
        await tester.pump();
        expect(find.text(event.title), findsOneWidget);
        expect(find.byType(DashSkeletonCard), findsNothing);
        expect(find.byType(LinearProgressIndicator), findsOneWidget);

        gateway.pending!.complete([event]);
        await tester.pumpAndSettle();
        expect(find.text(event.title), findsOneWidget);
      },
    );

    testWidgets(
      'Long event names and flexible disclosure strip wrap cleanly at 2.0x scale on 320x480 with >= 48dp targets',
      (tester) async {
        final dispatcher = tester.binding.platformDispatcher;
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(320, 480);
        dispatcher.textScaleFactorTestValue = 2.0;
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(dispatcher.clearTextScaleFactorTestValue);

        final longEvent = StaffEvent(
          'ev-long',
          'Holy Name University College of Computer Studies Annual Regional '
              'Information Technology & Cybersecurity Symposium 2026',
          DateTime.utc(2026, 12, 16, 0),
          DateTime.utc(2026, 12, 16, 9),
          'OPEN',
        );
        final gateway = FakeGateway('staff-a')..assigned = [longEvent];
        final scans = FakeScanGateway();
        addTearDown(gateway.close);
        await tester.pumpWidget(buildApp(gateway, scanGateway: scans));
        await tester.pumpAndSettle();

        expect(find.byType(DashAlphaStrip), findsNothing);
        expect(find.text(longEvent.title), findsOneWidget);
        final openButton = find.widgetWithText(OutlinedButton, 'Open event');
        expect(openButton, findsOneWidget);
        expect(tester.getSize(openButton).height, greaterThanOrEqualTo(48));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Events, Sync and Account satisfy Android tap target and labeled tap target guidelines',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final handle = tester.ensureSemantics();
        final gateway = FakeGateway('staff-a')
          ..assigned = [
            StaffEvent(
              'ev-1',
              'CCS Tech Summit 2026',
              DateTime.utc(2026, 12, 16, 0),
              DateTime.utc(2026, 12, 16, 9),
              'OPEN',
            ),
          ];
        final scans = FakeScanGateway()
          ..recordsByAccount['staff-a'] = [
            ScanRecord(
              scanId: 'pending-1',
              eventId: 'ev-1',
              checkpointId: 'cp-1',
              studentId: 'SYNTHETIC-7821',
              staffUserId: 'staff-a',
              status: ScanStatus.pending,
            ),
          ]
          ..unresolvedByAccount['staff-a'] = true;
        addTearDown(gateway.close);

        try {
          await tester.pumpWidget(buildApp(gateway, scanGateway: scans));
          await tester.pumpAndSettle();
          // Contextual Home sync banner surfaces unresolved legacy pending scan.
          expect(find.byKey(const Key('home-sync-banner')), findsOneWidget);
          await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
          await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));

          await tester.tap(find.byKey(const Key('home-sync-banner')));
          await tester.pumpAndSettle();
          expect(find.text('Waiting to retry'), findsOneWidget);
          await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
          await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));

          await tester.tap(find.byKey(const Key('open-drawer-button')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const Key('drawer-settings')));
          await tester.pumpAndSettle();
          await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
          await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
        } finally {
          handle.dispose();
        }
      },
    );

    testWidgets(
      'Light and dark themes use matching DASH logo variants, SnackBar/Dialog/Sheet surfaces, and scanner chrome',
      (tester) async {
        // 1. Verify theme tokens for SnackBar, Dialog, BottomSheet in both themes.
        for (final brightness in Brightness.values) {
          final theme = dashTheme(brightness);
          final scheme = theme.colorScheme;
          expect(
            theme.snackBarTheme.backgroundColor,
            scheme.surfaceContainerHigh,
          );
          expect(theme.snackBarTheme.contentTextStyle?.color, scheme.onSurface);
          expect(theme.dialogTheme.backgroundColor, scheme.surface);
          expect(theme.bottomSheetTheme.backgroundColor, scheme.surface);
          expect(
            DashLogoMark.assetForBrightness(brightness),
            brightness == Brightness.dark
                ? DashLogoMark.darkAsset
                : DashLogoMark.lightAsset,
          );
        }

        // 2. Verify DASH logo switches live between Light and Dark on Account <-> Events
        // and persists in SharedPreferences.
        SharedPreferences.setMockInitialValues({
          'hnu_dash_appearance_v1': 'light',
        });
        final gateway = FakeGateway('staff-a');
        addTearDown(gateway.close);
        await tester.pumpWidget(buildApp(gateway));
        await tester.pumpAndSettle();

        AssetImage currentLogoImage() {
          final img = tester.widget<Image>(
            find.descendant(
              of: find.byType(DashLogoMark),
              matching: find.byType(Image),
            ),
          );
          return img.image as AssetImage;
        }

        expect(currentLogoImage().assetName, DashLogoMark.lightAsset);

        // Switch to Dark in Settings and verify logo flips to dark variant.
        await tester.tap(find.byKey(const Key('open-drawer-button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('drawer-settings')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Dark'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('open-drawer-button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('drawer-home')));
        await tester.pumpAndSettle();
        expect(currentLogoImage().assetName, DashLogoMark.darkAsset);

        // 3. Verify Scanner chrome surfaces follow active Light and Dark themes.
        for (final brightness in Brightness.values) {
          final theme = dashTheme(brightness);
          await tester.pumpWidget(
            MaterialApp(
              theme: theme,
              home: StudentQrScannerPage(
                scannerBuilder: (_, _, _) =>
                    const ColoredBox(color: Colors.black),
                session: ScannerSessionConfig(
                  eventTitle: 'CCS Tech Summit 2026',
                  organizationLabel: 'BSIT Society',
                  checkpoints: const [
                    ScannerCheckpointOption(
                      id: 'cp-1',
                      label: 'Morning Entry',
                      direction: 'IN',
                      windowLabel: 'Dec 16, 2026 · 08:00 – 10:00 PHT',
                    ),
                  ],
                  initialCheckpointId: 'cp-1',
                  initialSavedCount: 2,
                  isLocalOnly: true,
                  confirmTitle: 'Confirm local capture',
                  confirmActionLabel: 'Save & next',
                  confirmNotice: 'Local only.',
                  onObserve: (_) async => throw UnimplementedError(),
                  onConfirm: () async => throw UnimplementedError(),
                  onCancel: () {},
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
          expect(scaffold.backgroundColor, theme.scaffoldBackgroundColor);
          final titleText = tester.widget<Text>(
            find.text('CCS Tech Summit 2026'),
          );
          expect(titleText.style?.color, theme.colorScheme.onSurface);
        }
      },
    );
  });
}
