import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hnu_dash_mobile/development_scan_policy.dart';
import 'package:hnu_dash_mobile/offline_capture.dart';
import 'package:hnu_dash_mobile/offline_completion.dart';
import 'package:hnu_dash_mobile/offline_roster_metadata.dart';
import 'package:hnu_dash_mobile/scan_ingestion.dart';
import 'package:hnu_dash_mobile/secure_attendance_store.dart';
import 'package:hnu_dash_mobile/staff_workspace.dart';

import 'offline_fixture.dart';
import 'widget_test.dart' show FakeGateway, FakeScanGateway, buildApp;

class OfflineWidgetGateway extends FakeScanGateway
    implements OfflineScanGateway {
  OfflineWidgetGateway(this.fixture);

  final OfflineFixture fixture;
  @override
  OfflinePreparation? activePreparation;
  int preparationCalls = 0;
  int syncCalls = 0;
  int saved = 0;
  int submitted = 0;
  bool accountingEnabled = false;
  int statusCalls = 0;
  int completionCalls = 0;
  OfflineAccounting? accounting;

  @override
  void invalidateOffline() => activePreparation = null;

  @override
  Future<void> close() async {
    invalidateOffline();
    await super.close();
  }

  @override
  void suspendOffline() {}

  @override
  Future<bool> resumeOffline(
    String preparationId,
    bool Function() shouldContinue,
  ) async => shouldContinue() && activePreparation?.id == preparationId;

  @override
  List<OfflinePreparationSummary> preparations({int offset = 0}) =>
      accountingEnabled && preparationCalls > 0 && offset == 0
      ? [
          OfflinePreparationSummary(
            fixture.parse(requestId),
            offlineCounts(),
            null,
            accounting,
          ),
        ]
      : [];

  @override
  Future<OfflinePreparationStatus> preparationStatus(
    String preparationId,
    bool Function() shouldContinue,
  ) async {
    statusCalls++;
    return OfflinePreparationStatus(
      preparationId: preparationId,
      eventState: 'OPEN',
      uploaded: submitted,
      sealedAt: null,
      accounting: accounting,
      canUpload: accounting == null,
      canComplete: accounting == null,
    );
  }

  @override
  Future<String> completePreparation(
    String preparationId,
    int count,
    bool Function() shouldContinue,
  ) async {
    expect(shouldContinue(), isTrue);
    expect(preparationId, preparationA);
    expect(count, submitted);
    completionCalls++;
    accounting = OfflineAccounting('completed', count, count, fixture.issued);
    invalidateOffline();
    return 'Preparation completed on the server.';
  }

  @override
  bool canCaptureOffline(String preparationId, String checkpointId) =>
      activePreparation?.id == preparationId &&
      checkpointId == fixture.checkpoint.id;

  @override
  Future<String> prepareOffline({
    required String eventId,
    required String assignmentId,
    required String title,
    required DateTime starts,
    required DateTime ends,
    required DateTime cutoff,
    required List<OfflineCheckpoint> checkpoints,
  }) async {
    preparationCalls++;
    activePreparation = fixture.parse(requestId);
    return 'Offline preparation saved.';
  }

  @override
  OfflineClaim captureOffline({
    required String preparationId,
    required String checkpointId,
    required String studentId,
  }) {
    saved++;
    return OfflineClaim(
      id: requestId,
      preparationId: preparationId,
      eventId: eventId,
      checkpointId: checkpointId,
      staffId: staffA,
      studentId: studentId,
      claimedAt: fixture.issued,
      status: OfflineClaimStatus.queued,
    );
  }

  @override
  OfflineQueueCounts offlineCounts() =>
      OfflineQueueCounts(saved - submitted, submitted, 0);

  @override
  List<OfflineSyncGroup> offlineSyncGroups() => saved > submitted
      ? [
          OfflineSyncGroup(
            preparationA,
            'Synthetic Assembly',
            saved - submitted,
          ),
        ]
      : [];

  @override
  List<OfflineClaim> recentOffline({int offset = 0}) => [];

  @override
  Future<String> syncOffline(
    void Function(OfflineQueueCounts) onProgress, {
    required String preparationId,
    required bool Function() shouldContinue,
  }) async {
    expect(preparationId, preparationA);
    syncCalls++;
    submitted = saved;
    onProgress(offlineCounts());
    return 'Submitted claims await review.';
  }
}

void main() {
  testWidgets(
    'zero claim completion requires explicit status and confirmation',
    (tester) async {
      final fixture = OfflineFixture(DateTime.utc(2026, 11, 24, 6));
      final gateway = FakeGateway(staffA)
        ..assigned = [
          StaffEvent(
            eventId,
            'Synthetic Assembly',
            fixture.starts,
            fixture.ends,
            'OPEN',
            assignmentId: assignmentA,
            offlineEnabled: true,
            uploadCutoff: fixture.cutoff,
          ),
        ]
        ..configured = [
          Checkpoint(
            checkpointId,
            'Entrance',
            'IN',
            fixture.starts,
            fixture.closes,
          ),
        ];
      final scans = OfflineWidgetGateway(fixture)..accountingEnabled = true;
      addTearDown(gateway.close);
      await tester.pumpWidget(buildApp(gateway, scanGateway: scans));
      await tester.pumpAndSettle();
      Future<void> tap(String label) async {
        final target = switch (label) {
          'Select preparation for status' => find.byKey(
            const Key('offline-status-preparation'),
          ),
          'Select preparation to sync' => find.byKey(
            const Key('offline-sync-preparation'),
          ),
          _ => find.text(label),
        };
        await tester.scrollUntilVisible(target, 150);
        await tester.ensureVisible(target);
        if (tester.getCenter(target).dy > 540) {
          await tester.drag(find.byType(ListView).last, const Offset(0, -250));
          await tester.pump(const Duration(milliseconds: 500));
        }
        await tester.tap(target);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
      }

      await tap('Synthetic Assembly');
      await tap('Prepare offline (online)');
      await tap('Open Sync');
      await tap('Select preparation for status');
      await tester.tap(find.text('Synthetic Assembly\n$preparationA').last);
      await tester.pumpAndSettle();
      expect(scans.completionCalls, 0);
      await tap('Check server status (online)');
      expect(scans.statusCalls, 1);
      await tap('Complete preparation (online)');
      expect(find.text('Confirm immutable completion'), findsOneWidget);
      expect(scans.completionCalls, 0);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(scans.completionCalls, 0);
      await tap('Complete preparation (online)');
      await tester.tap(find.text('Declare completion'));
      await tester.pumpAndSettle();
      expect(scans.completionCalls, 1);
      expect(find.textContaining('completed (0 uploaded)'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );

  testWidgets('offline requires explicit preparation, mode, consent and sync', (
    tester,
  ) async {
    final fixture = OfflineFixture(DateTime.utc(2026, 11, 24, 6));
    final gateway = FakeGateway(staffA)
      ..assigned = [
        StaffEvent(
          eventId,
          'Synthetic Assembly',
          fixture.starts,
          fixture.ends,
          'OPEN',
          assignmentId: assignmentA,
          offlineEnabled: true,
          uploadCutoff: fixture.cutoff,
        ),
      ]
      ..configured = [
        Checkpoint(
          checkpointId,
          'Entrance',
          'IN',
          fixture.starts,
          fixture.closes,
        ),
      ];
    final scans = OfflineWidgetGateway(fixture);
    addTearDown(gateway.close);
    await tester.pumpWidget(buildApp(gateway, scanGateway: scans));
    await tester.pumpAndSettle();

    Future<void> tap(String label) async {
      final target = switch (label) {
        'Select preparation for status' => find.byKey(
          const Key('offline-status-preparation'),
        ),
        'Select preparation to sync' => find.byKey(
          const Key('offline-sync-preparation'),
        ),
        _ => find.text(label),
      };
      await tester.scrollUntilVisible(target, 150);
      await tester.ensureVisible(target);
      if (tester.getCenter(target).dy > 540) {
        await tester.drag(find.byType(ListView).last, const Offset(0, -250));
        await tester.pump(const Duration(milliseconds: 500));
      }
      await tester.tap(target);
      // Offline capture keeps an indeterminate progress indicator active
      // behind the scanner and confirmation dialog.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
    }

    await tap('Synthetic Assembly');
    expect(scans.preparationCalls, 0);
    await tap('Prepare offline (online)');
    expect(scans.preparationCalls, 1);
    await tester.scrollUntilVisible(
      find.text('Preparation saved. Open Sync to enter offline mode.'),
      100,
    );
    expect(
      find.text('Preparation saved. Open Sync to enter offline mode.'),
      findsOneWidget,
    );
    expect(scans.saved, 0);
    await tap('Open Sync');
    await tap('Enter offline capture mode');
    await tester.binding.handlePopRoute();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.textContaining('OFFLINE MODE'), findsOneWidget);
    expect(
      find.text('Exit offline capture mode before leaving.'),
      findsOneWidget,
    );
    expect(scans.saved, 0);
    await tap('Entrance');
    await tap(
      closedAlpha ? 'Scan HNU ID offline' : 'Scan synthetic ID offline',
    );
    await tester.tap(find.text('Use synthetic QR'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('Confirm offline capture'), findsOneWidget);
    expect(find.text('••••3456'), findsOneWidget);
    expect(scans.saved, 0);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(scans.saved, 0);
    await tap(
      closedAlpha ? 'Scan HNU ID offline' : 'Scan synthetic ID offline',
    );
    await tester.tap(find.text('Use synthetic QR'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.text('Save offline claim'));
    await tester.pumpAndSettle();
    expect(scans.saved, 1);
    expect(scans.captures, isEmpty);
    expect(scans.syncCalls, 0);
    expect(find.byKey(const Key('offline-queue-counts')), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const Key('offline-queue-counts')),
        matching: find.text('1'),
      ),
      findsOneWidget,
    );
    await tap('Exit offline capture mode');
    await tester.scrollUntilVisible(
      find.text('Sync queued claims (online)'),
      150,
    );
    await tester.ensureVisible(find.text('Sync queued claims (online)'));
    expect(
      tester
          .widget<OutlinedButton>(
            find.widgetWithText(OutlinedButton, 'Sync queued claims (online)'),
          )
          .onPressed,
      isNull,
    );
    await tap('Select preparation to sync');
    await tester.tap(
      find.text('Synthetic Assembly • 1 queued\n$preparationA').last,
    );
    await tester.pumpAndSettle();
    await tap('Sync queued claims (online)');
    expect(scans.syncCalls, 1);
    expect(find.text('Submitted claims await review.'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets('account switch dismisses pending offline confirmation', (
    tester,
  ) async {
    final fixture = OfflineFixture(DateTime.utc(2026, 11, 24, 6));
    final gateway = FakeGateway(staffA)
      ..assigned = [
        StaffEvent(
          eventId,
          'Synthetic Assembly',
          fixture.starts,
          fixture.ends,
          'OPEN',
          assignmentId: assignmentA,
          offlineEnabled: true,
          uploadCutoff: fixture.cutoff,
        ),
      ]
      ..configured = [
        Checkpoint(
          checkpointId,
          'Entrance',
          'IN',
          fixture.starts,
          fixture.closes,
        ),
      ];
    final scans = OfflineWidgetGateway(fixture);
    addTearDown(gateway.close);
    await tester.pumpWidget(buildApp(gateway, scanGateway: scans));
    await tester.pumpAndSettle();

    Future<void> tap(String label) async {
      final target = switch (label) {
        'Select preparation for status' => find.byKey(
          const Key('offline-status-preparation'),
        ),
        'Select preparation to sync' => find.byKey(
          const Key('offline-sync-preparation'),
        ),
        _ => find.text(label),
      };
      await tester.scrollUntilVisible(target, 150);
      await tester.ensureVisible(target);
      if (tester.getCenter(target).dy > 540) {
        await tester.drag(find.byType(ListView).last, const Offset(0, -250));
        await tester.pump(const Duration(milliseconds: 500));
      }
      await tester.tap(target);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
    }

    await tap('Synthetic Assembly');
    await tap('Prepare offline (online)');
    await tap('Open Sync');
    await tap('Enter offline capture mode');
    await tap('Entrance');
    await tap(
      closedAlpha ? 'Scan HNU ID offline' : 'Scan synthetic ID offline',
    );
    await tester.tap(find.text('Use synthetic QR'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('Confirm offline capture'), findsOneWidget);
    expect(scans.saved, 0);
    gateway.assigned = [];
    gateway.setAccount(staffB);
    await tester.pumpAndSettle();
    expect(find.text('Confirm offline capture'), findsNothing);
    expect(find.text('Save offline claim'), findsNothing);
    expect(find.textContaining('OFFLINE MODE'), findsNothing);
    expect(scans.saved, 0);
    gateway.setAccount(staffA);
    await tester.pumpAndSettle();
    expect(scans.saved, 0);
    expect(scans.syncCalls, 0);
    expect(find.text('Enter offline capture mode'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets(
    'transient inactive during online scan preserves selected event and checkpoint',
    (tester) async {
      final fixture = OfflineFixture(DateTime.utc(2026, 11, 24, 6));
      final gateway = FakeGateway(staffA)
        ..assigned = [
          StaffEvent(
            eventId,
            'Synthetic Assembly',
            fixture.starts,
            fixture.ends,
            'OPEN',
            assignmentId: assignmentA,
          ),
        ]
        ..configured = [
          Checkpoint(
            checkpointId,
            'Entrance',
            'IN',
            fixture.starts,
            fixture.closes,
          ),
        ];
      final scans = OfflineWidgetGateway(fixture);
      addTearDown(gateway.close);
      await tester.pumpWidget(buildApp(gateway, scanGateway: scans));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Synthetic Assembly'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Entrance'));
      await tester.pumpAndSettle();
      expect(find.text('Scan Student ID'), findsOneWidget);

      // Android permission dialog emits inactive -> resumed without paused.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();

      // Officer remains on the selected event/checkpoint rather than kicked to Home.
      expect(find.text('Scan Student ID'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'Policy 1 offline confirmation invalidates visible roster identity when lease expires while open',
    (tester) async {
      final fixture = OfflineFixture(DateTime.utc(2026, 11, 24, 6));
      final matchedId = closedAlpha ? '2024-004821' : '00000123456';
      final validity = ValueNotifier<bool>(true);
      addTearDown(validity.dispose);
      final gateway = FakeGateway(staffA)
        ..assigned = [
          StaffEvent(
            eventId,
            'Synthetic Assembly',
            fixture.starts,
            fixture.ends,
            'OPEN',
            assignmentId: assignmentA,
            offlineEnabled: true,
            uploadCutoff: fixture.cutoff,
          ),
        ]
        ..configured = [
          Checkpoint(
            checkpointId,
            'Entrance',
            'IN',
            fixture.starts,
            fixture.closes,
          ),
        ];
      final scans = _P1RosterExpiryGateway(
        fixture,
        studentId: matchedId,
        validity: validity,
      );
      addTearDown(gateway.close);
      await tester.pumpWidget(buildApp(gateway, scanGateway: scans));
      await tester.pumpAndSettle();

      Future<void> tap(String label) async {
        final target = find.text(label);
        await tester.scrollUntilVisible(target, 150);
        await tester.ensureVisible(target);
        if (tester.getCenter(target).dy > 540) {
          await tester.drag(find.byType(ListView).last, const Offset(0, -250));
          await tester.pump(const Duration(milliseconds: 500));
        }
        await tester.tap(target);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
      }

      await tap('Synthetic Assembly');
      await tap('Prepare offline (online)');
      await tap('Open Sync');
      await tap('Enter offline capture mode');
      await tap('Entrance');
      await tap(
        closedAlpha ? 'Scan HNU ID offline' : 'Scan synthetic ID offline',
      );
      await tester.tap(find.text('Use synthetic QR'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.text('Confirm offline capture'), findsOneWidget);
      expect(find.text('Ben LeadingZero'), findsOneWidget);

      // Advance past the 10s lease deadline while dialog stays open.
      await tester.pump(const Duration(seconds: 11));
      expect(find.text('Ben LeadingZero'), findsNothing);
      expect(find.text('Student details unavailable'), findsOneWidget);
      // Saving remains enabled and succeeds with unchanged evidence semantics.
      await tester.tap(find.text('Save offline claim'));
      await tester.pumpAndSettle();
      expect(scans.saved, 1);

      // Open confirmation again and verify AppLifecycleState.inactive hides
      // frozen student PII immediately while keeping offline mode active.
      await tap(
        closedAlpha ? 'Scan HNU ID offline' : 'Scan synthetic ID offline',
      );
      await tester.tap(find.text('Use synthetic QR'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('Ben LeadingZero'), findsOneWidget);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      expect(find.text('Ben LeadingZero'), findsNothing);
      expect(find.text('Confirm offline capture'), findsNothing);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(find.text('Ben LeadingZero'), findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );
}

class _P1RosterExpiryGateway extends OfflineWidgetGateway
    implements OfflineRosterMetadataGateway {
  _P1RosterExpiryGateway(
    super.fixture, {
    required this.studentId,
    required this.validity,
  });

  final String studentId;
  final ValueNotifier<bool> validity;

  @override
  Future<OfflineRosterStudent?> lookupOfflineRosterStudent(
    String preparationId,
    String studentId,
  ) async => studentId == this.studentId
      ? OfflineRosterStudent(
          studentId: studentId,
          fullName: 'Ben LeadingZero',
          yearLevel: 1,
          displayLease: RosterDisplayLease(
            Stopwatch()..start(),
            const Duration(seconds: 10),
            validity,
          ),
        )
      : null;

  @override
  Future<RosterDownloadOutcome> revalidateOfflineRosterMetadata(
    String preparationId,
    bool Function() shouldContinue,
  ) async => RosterDownloadOutcome.transportOrInterrupted;

  @override
  void clearRosterMetadataForAccountChange() {}
}
