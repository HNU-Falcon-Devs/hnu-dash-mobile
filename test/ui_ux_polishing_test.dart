import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hnu_dash_mobile/dash_theme.dart';
import 'package:hnu_dash_mobile/entry_v2.dart';
import 'package:hnu_dash_mobile/offline_capture.dart';
import 'package:hnu_dash_mobile/offline_completion.dart';
import 'package:hnu_dash_mobile/offline_v2.dart';
import 'package:hnu_dash_mobile/organization_reads.dart';
import 'package:hnu_dash_mobile/scan_ingestion.dart';
import 'package:hnu_dash_mobile/secure_attendance_store.dart';
import 'package:hnu_dash_mobile/student_qr_scanner.dart';
import 'package:hnu_dash_mobile/ui/dash_components.dart';
import 'package:hnu_dash_mobile/ui/dash_drawer.dart';
import 'package:hnu_dash_mobile/ui/events_tab.dart';
import 'package:hnu_dash_mobile/ui/organization_workspace.dart';
import 'package:hnu_dash_mobile/ui/sync_tab.dart';

import 'offline_fixture.dart' show OfflineFixture, requestId;

const _staffId = '10000000-0000-4000-8000-000000000001';
const _orgA = '20000000-0000-4000-8000-000000000001';
const _orgB = '20000000-0000-4000-8000-000000000002';
const _eventA = '30000000-0000-4000-8000-000000000001';
const _eventB = '30000000-0000-4000-8000-000000000002';
const _assignA = '40000000-0000-4000-8000-000000000001';
const _prepB = '50000000-0000-4000-8000-000000000002';
const _cpId = '60000000-0000-4000-8000-000000000001';

V2AssignedEvent _v2Event({
  String eventId = _eventA,
  String orgId = _orgA,
  String state = 'OPEN',
  bool canPrepare = true,
}) => V2AssignedEvent.parse({
  'event_id': eventId,
  'organization_id': orgId,
  'assignment_id': _assignA,
  'staff_user_id': _staffId,
  'title': 'CCS General Assembly',
  'starts_at': '2026-12-26T00:00:00Z',
  'ends_at': '2026-12-26T09:00:00Z',
  'state': state,
  'roster_frozen_at': '2026-12-25T21:00:00Z',
  'opened_at': '2026-12-25T22:00:00Z',
  'can_prepare': canPrepare,
  'preparation_exists': false,
}, _staffId);

V2PreparationSummary _localPrep({
  String eventId = _eventB,
  String orgId = _orgB,
  String title = 'Offline Orientation',
}) {
  final cp = OfflineCheckpoint(
    _cpId,
    'Main Gate',
    'IN',
    DateTime.utc(2026, 12, 26, 0, 0),
    DateTime.utc(2026, 12, 26, 2, 0),
  );
  final scope = V2Scope(
    eventId: eventId,
    assignmentId: _assignA,
    organizationId: orgId,
    checkpoints: [cp],
  );
  final obs = V2Observation(
    elapsedMs: 1000,
    boot: 'boot-1',
    wallAt: '2026-12-26T00:10:00Z',
  );
  final receipt = <String, dynamic>{
    'policy_version': 2,
    'preparation_id': _prepB,
    'request_id': '70000000-0000-4000-8000-000000000001',
    'event_id': eventId,
    'organization_id': orgId,
    'assignment_id': _assignA,
    'staff_user_id': _staffId,
    'event_title': title,
    'prepared_event_state': 'OPEN',
    'event_starts_at': '2026-12-26T00:00:00Z',
    'event_ends_at': '2026-12-26T09:00:00Z',
    'issued_at': '2026-12-25T23:00:00Z',
    'assignment_assigned_at': '2026-12-25T20:00:00Z',
    'roster_frozen_at': '2026-12-25T21:00:00Z',
    'replayed': false,
    'checkpoints': [cp.toJson()],
  };
  final prep = V2Preparation.parse(
    receipt,
    scope,
    _staffId,
    '70000000-0000-4000-8000-000000000001',
  );
  return V2PreparationSummary(
    saved: V2SavedPreparation(
      preparation: prep,
      scope: scope,
      anchor: V2Anchor(obs, obs, 'original'),
      captureClosed: false,
      disposition: null,
      intent: null,
      completionReceipt: null,
    ),
    counts: const V2Counts(1, 0, 0, 0),
  );
}

Widget _wrap(Widget child, {double textScale = 1.0}) {
  return MaterialApp(
    theme: dashTheme(Brightness.light),
    home: MediaQuery(
      data: MediaQueryData(textScaler: TextScaler.linear(textScale)),
      child: Scaffold(body: child),
    ),
  );
}

void main() {
  test('dashEventStateLabel maps backend enums to human-readable labels', () {
    expect(dashEventStateLabel('OPEN'), 'Open');
    expect(dashEventStateLabel('SYNCING'), 'Ready to upload');
    expect(dashEventStateLabel('FINALIZED'), 'Finalized');
    expect(dashEventStateLabel('LOCKED'), 'Closed');
    expect(dashEventStateLabel('CLOSED'), 'Closed');
    expect(dashEventStateLabel('DRAFT'), 'Draft');
  });

  testWidgets('DashNotice attaches messageKey directly without dead action', (
    tester,
  ) async {
    await tester.pumpWidget(
      _wrap(
        const DashNotice(
          status: DashStatus.info,
          icon: Icons.info_outline_rounded,
          title: 'Status',
          message: 'Saved offline.',
          messageKey: Key('notice-msg'),
        ),
      ),
    );
    expect(find.byKey(const Key('notice-msg')), findsOneWidget);
    expect(find.text('Saved offline.'), findsOneWidget);
  });

  testWidgets(
    'DashKeyValueRow and DashOrgBanner do not overflow at 2.0x scale',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        _wrap(
          ListView(
            children: const [
              DashOrgBanner(
                organizationId: _orgA,
                title: 'College of Computer Studies Student Organization',
                roleLabel: 'Head',
                isHead: true,
                leadingMeta: '12 members',
                trailingMeta: '3 assigned to you',
              ),
              DashSummaryBox(
                children: [
                  DashKeyValueRow(
                    label: 'Student ID',
                    value: '••••4567',
                    highlight: true,
                  ),
                  DashKeyValueRow(
                    label: 'Checkpoint',
                    value: 'Main Auditorium Entrance (IN)',
                  ),
                ],
              ),
            ],
          ),
          textScale: 2.0,
        ),
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'DashEventsTab removes duplicate Details CTA on canPrepare and counts standalone local preps in All chip',
    (tester) async {
      var openedCount = 0;
      await tester.pumpWidget(
        _wrap(
          DashEventsTab(
            supportsV2: true,
            v2Loading: false,
            v2LoadedOnce: true,
            v2Events: [_v2Event(canPrepare: true)],
            v2Preparations: [_localPrep()],
            v2Error: null,
            legacyBusy: false,
            legacyLoadedOnce: true,
            legacyEvents: const [],
            legacyError: null,
            organizationNames: const {_orgA: 'Org Alpha', _orgB: 'Org Beta'},
            selectedOrganizationId: null,
            scanStoreReady: true,
            scanBusy: false,
            scanStoreError: null,
            scanMessage: null,
            hasBlockingOnlinePending: false,
            lastUpdated: null,
            onRefresh: () async {},
            onSelectOrganization: (_) {},
            onOpenV2Event: (_) => openedCount++,
            onOpenV2Preparation: (_, {autoResume = false}) {},
            onOpenLegacyEvent: (_) {},
            onGoToSync: () {},
            onOpenUnassignedSummary: (_) {},
          ),
        ),
      );

      // All count includes 1 v2 event + 1 standalone local prep = 2.
      expect(find.text('All (2)'), findsOneWidget);
      // canPrepare card shows single 'Save for offline' CTA, no duplicate Details.
      expect(find.text('Save for offline'), findsOneWidget);
      expect(find.text('Details'), findsNothing);
      await tester.tap(find.text('Save for offline'));
      expect(openedCount, 1);
    },
  );

  testWidgets(
    'F01: DashEventsTab All count stays independent of selected organization filter across mixed assignments',
    (tester) async {
      final unassignedOrgB = OrganizationEventSummary(
        eventId: '30000000-0000-4000-8000-000000000003',
        organizationId: _orgB,
        policyVersion: 2,
        title: 'Org B Summary Event',
        startsAt: DateTime.utc(2026, 12, 26, 1, 0),
        endsAt: DateTime.utc(2026, 12, 26, 3, 0),
        state: 'OPEN',
        assigned: false,
      );

      Widget buildTab(String? selectedOrgId) => _wrap(
        DashEventsTab(
          supportsV2: true,
          v2Loading: false,
          v2LoadedOnce: true,
          v2Events: [_v2Event(eventId: _eventA, orgId: _orgA)],
          v2Preparations: [_localPrep(eventId: _eventB, orgId: _orgB)],
          v2Error: null,
          legacyBusy: false,
          legacyLoadedOnce: true,
          legacyEvents: const [],
          legacyError: null,
          unassignedSummaries: [unassignedOrgB],
          organizationNames: const {_orgA: 'Org Alpha', _orgB: 'Org Beta'},
          selectedOrganizationId: selectedOrgId,
          scanStoreReady: true,
          scanBusy: false,
          scanStoreError: null,
          scanMessage: null,
          hasBlockingOnlinePending: false,
          lastUpdated: null,
          onRefresh: () async {},
          onSelectOrganization: (_) {},
          onOpenV2Event: (_) {},
          onOpenV2Preparation: (_, {autoResume = false}) {},
          onOpenLegacyEvent: (_) {},
          onGoToSync: () {},
          onOpenUnassignedSummary: (_) {},
        ),
      );

      // Total eligible = 1 Org A v2 + 1 Org B standalone prep + 1 Org B unassigned = 3.
      await tester.pumpWidget(buildTab(null));
      expect(find.text('All (3)'), findsOneWidget);

      // Selecting Org Alpha keeps All (3) unchanged while filtering visible cards.
      await tester.pumpWidget(buildTab(_orgA));
      expect(find.text('All (3)'), findsOneWidget);
      expect(find.text('CCS General Assembly'), findsOneWidget);
      expect(find.text('Offline Orientation'), findsNothing);

      // Selecting Org Beta also keeps All (3) unchanged.
      await tester.pumpWidget(buildTab(_orgB));
      expect(find.text('All (3)'), findsOneWidget);
      expect(find.text('Offline Orientation'), findsOneWidget);
      expect(find.text('CCS General Assembly'), findsNothing);
    },
  );

  testWidgets(
    'DashOrganizationWorkspace resets stuck Org-wide filter when unassigned summaries disappear and exposes Person semantics',
    (tester) async {
      const org = DashOrgEntry(
        organizationId: _orgA,
        name: 'College of Computer Studies',
        role: 'leader',
      );
      final unassigned = OrganizationEventSummary(
        eventId: _eventB,
        organizationId: _orgA,
        policyVersion: 2,
        title: 'Org-Wide Assembly',
        startsAt: DateTime.utc(2026, 12, 26, 1, 0),
        endsAt: DateTime.utc(2026, 12, 26, 3, 0),
        state: 'OPEN',
        assigned: false,
      );

      Widget buildWorkspace(List<OrganizationEventSummary> summaries) => _wrap(
        DashOrganizationWorkspace(
          organization: org,
          v2Events: [_v2Event(orgId: _orgA)],
          v2Preparations: const [],
          legacyEvents: const [],
          eventSummaries: summaries,
          eventSummariesLoading: false,
          eventSummariesError: null,
          people: const [
            OrganizationPerson(role: 'leader', fullName: 'Maria Santos'),
            OrganizationPerson(role: 'staff', fullName: null),
          ],
          peopleLoading: false,
          peopleError: null,
          offline: false,
          scanStoreReady: true,
          scanBusy: false,
          onRefresh: () async {},
          onOpenV2Event: (_) {},
          onOpenV2Preparation: (_, {autoResume = false}) {},
          onOpenLegacyEvent: (_) {},
          onOpenUnassignedSummary: (_) {},
        ),
      );

      await tester.pumpWidget(buildWorkspace([unassigned]));
      expect(find.text('View summary'), findsOneWidget);

      // Select Org-wide filter.
      await tester.tap(find.text('Org-wide (1)'));
      await tester.pumpAndSettle();
      expect(find.text('Org-Wide Assembly'), findsOneWidget);
      expect(find.text('CCS General Assembly'), findsNothing);

      // Refresh clears unassigned summaries: must not strand user on empty view.
      await tester.pumpWidget(buildWorkspace(const []));
      await tester.pumpAndSettle();
      expect(find.text('CCS General Assembly'), findsOneWidget);

      // Switch to People tab and verify combined accessibility semantics.
      final semanticsHandle = tester.ensureSemantics();
      try {
        await tester.tap(find.byKey(const Key('org-tab-people')));
        await tester.pumpAndSettle();
        expect(find.bySemanticsLabel('Maria Santos, Head'), findsOneWidget);
        expect(
          find.bySemanticsLabel('Name unavailable, Staff'),
          findsOneWidget,
        );
      } finally {
        semanticsHandle.dispose();
      }
    },
  );

  testWidgets(
    'F02/F03: DashSyncTab awaits delayed refresh completion and announces loading semantics with skeleton',
    (tester) async {
      final completer = Completer<void>();
      var reloadCalls = 0;

      await tester.pumpWidget(
        _wrap(
          DashSyncTab(
            supportsV2: true,
            supportsLegacyOffline: false,
            scanGatewayAvailable: true,
            scanStoreReady: false,
            scanStoreError: null,
            scanBusy: false,
            busy: false,
            offlineMode: false,
            offlinePreparation: null,
            offlineCheckpoint: null,
            scanMessage: null,
            hasUnresolvedScans: false,
            v2Preparations: const [],
            organizationNames: const {},
            installationUnresolved: 0,
            scanRecords: const [],
            offlineCounts: const OfflineQueueCounts(0, 0, 0),
            offlineSyncGroups: const [],
            syncPreparationId: null,
            preparations: const [],
            statusPreparationId: null,
            selectedPreparation: null,
            preparationStatus: null,
            preparationOffset: 0,
            offlineRecords: const [],
            offlineOffset: 0,
            offlineTotal: 0,
            canCaptureOffline: false,
            mayComplete: false,
            onOpenV2Preparation: (_, {autoResume = false}) {},
            onOpenV2Workspace: () {},
            onEnterOffline: () {},
            onExitOffline: () {},
            onSelectOfflineCheckpoint: (_) {},
            onStartOfflineCapture: () {},
            onRetryOnlineScan: (_) {},
            onSelectSyncPreparation: (_) {},
            onSyncOffline: () {},
            onReloadLocalEvidence: () {
              reloadCalls++;
              return completer.future;
            },
            onSelectStatusPreparation: (_) {},
            onPagePreparations: (_) {},
            onCheckPreparationStatus: () {},
            onCompleteSelectedPreparation: () {},
            onPageOfflineRecords: (_) {},
          ),
        ),
      );

      final semanticsHandle = tester.ensureSemantics();
      try {
        expect(find.byType(RefreshIndicator), findsOneWidget);
        expect(find.byType(DashSkeletonCard), findsOneWidget);
        expect(
          find.bySemanticsLabel('Loading your saved scans'),
          findsOneWidget,
        );
      } finally {
        semanticsHandle.dispose();
      }

      // Pull to refresh and verify indicator stays active until completer resolves.
      await tester.fling(find.byType(ListView), const Offset(0, 300), 1000);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(reloadCalls, 1);
      expect(find.byType(RefreshProgressIndicator), findsOneWidget);

      completer.complete();
      await tester.pumpAndSettle();
      expect(find.byType(RefreshProgressIndicator), findsNothing);
    },
  );

  testWidgets(
    'F04: DashSyncTab pagination semantics distinguish newer vs older offline events',
    (tester) async {
      final pagedOffsets = <int>[];
      final prep = OfflineFixture(DateTime.utc(2026, 12, 26, 0, 0))
          .parse(requestId);
      final summaries = List.generate(
        10,
        (_) => OfflinePreparationSummary(
          prep,
          const OfflineQueueCounts(0, 0, 1),
          null,
          null,
        ),
      );

      await tester.pumpWidget(
        _wrap(
          DashSyncTab(
            supportsV2: false,
            supportsLegacyOffline: true,
            scanGatewayAvailable: true,
            scanStoreReady: true,
            scanStoreError: null,
            scanBusy: false,
            busy: false,
            offlineMode: false,
            offlinePreparation: null,
            offlineCheckpoint: null,
            scanMessage: null,
            hasUnresolvedScans: false,
            v2Preparations: const [],
            organizationNames: const {},
            installationUnresolved: 0,
            scanRecords: const [],
            offlineCounts: const OfflineQueueCounts(0, 0, 1),
            offlineSyncGroups: const [],
            syncPreparationId: null,
            preparations: summaries,
            statusPreparationId: null,
            selectedPreparation: null,
            preparationStatus: null,
            preparationOffset: 10,
            offlineRecords: const [],
            offlineOffset: 0,
            offlineTotal: 0,
            canCaptureOffline: false,
            mayComplete: false,
            onOpenV2Preparation: (_, {autoResume = false}) {},
            onOpenV2Workspace: () {},
            onEnterOffline: () {},
            onExitOffline: () {},
            onSelectOfflineCheckpoint: (_) {},
            onStartOfflineCapture: () {},
            onRetryOnlineScan: (_) {},
            onSelectSyncPreparation: (_) {},
            onSyncOffline: () {},
            onReloadLocalEvidence: () async {},
            onSelectStatusPreparation: (_) {},
            onPagePreparations: pagedOffsets.add,
            onCheckPreparationStatus: () {},
            onCompleteSelectedPreparation: () {},
            onPageOfflineRecords: (_) {},
          ),
        ),
      );

      final semanticsHandle = tester.ensureSemantics();
      try {
        final newerFinder = find.bySemanticsLabel('Newer offline events');
        final olderFinder = find.bySemanticsLabel('Older offline events');
        expect(newerFinder, findsOneWidget);
        expect(olderFinder, findsOneWidget);

        await tester.ensureVisible(newerFinder);
        await tester.tap(newerFinder);
        await tester.tap(olderFinder);
        expect(pagedOffsets, [0, 20]);
      } finally {
        semanticsHandle.dispose();
      }
    },
  );

  testWidgets(
    'StudentQrScannerPage outside-schedule warning sheet enforces lease expiry, revocation, and background identity hiding',
    (tester) async {
      ValueChanged<String?>? triggerScan;
      final validity = ValueNotifier<bool>(true);
      addTearDown(validity.dispose);
      final lease = RosterDisplayLease(
        Stopwatch()..start(),
        const Duration(minutes: 5),
        validity,
      );

      await tester.pumpWidget(
        _wrap(
          StudentQrScannerPage(
            scannerBuilder: (context, onValue, onProblem) {
              triggerScan = onValue;
              return const SizedBox.expand();
            },
            session: ScannerSessionConfig(
              eventTitle: 'CCS General Assembly',
              organizationLabel: 'CCS',
              checkpoints: const [
                ScannerCheckpointOption(
                  id: _cpId,
                  label: 'Main Gate',
                  direction: 'IN',
                  windowLabel: '8:00 AM - 9:00 AM',
                ),
              ],
              initialCheckpointId: _cpId,
              initialSavedCount: 0,
              isLocalOnly: true,
              confirmTitle: 'Save scan',
              confirmActionLabel: 'Save',
              confirmNotice: 'Saved locally.',
              onObserve: (id) async => ScannerObservation(
                studentId: id,
                maskedStudentId: maskStudentId(id),
                checkpointLabel: 'Main Gate',
                checkpointDirection: 'IN',
                studentFullName: 'Juan Dela Cruz',
                studentYearLevel: '3rd Year',
                rosterDisplayLease: lease,
                requiresWarningAck: true,
                warningTitle: 'Outside schedule',
                warningMessage: 'Scanned outside planned window.',
              ),
              onConfirm: () async => const ScannerCommitResult(
                feedbackMessage: 'Saved',
                savedCount: 1,
              ),
              onCancel: () {},
            ),
          ),
        ),
      );

      triggerScan!('00000123456');
      await tester.pumpAndSettle();

      // Visible while lease valid and foregrounded.
      expect(find.text('Continue anyway'), findsOneWidget);
      expect(find.text('Juan Dela Cruz'), findsOneWidget);
      expect(find.text('3rd Year'), findsOneWidget);

      // Backgrounding (inactive) immediately hides frozen student identity.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      expect(find.text('Juan Dela Cruz'), findsNothing);
      expect(find.text('3rd Year'), findsNothing);
      expect(find.text('Continue anyway'), findsNothing);

      // Resume and re-scan with valid lease, then revoke the lease.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      triggerScan!('00000123456');
      await tester.pumpAndSettle();
      expect(find.text('Juan Dela Cruz'), findsOneWidget);

      validity.value = false;
      await tester.pump();
      expect(find.text('Juan Dela Cruz'), findsNothing);
      expect(find.text('3rd Year'), findsNothing);
      expect(find.text('Student details unavailable'), findsOneWidget);
      expect(find.text('Continue anyway'), findsOneWidget);
    },
  );

  testWidgets(
    'StudentQrScannerPage outside-schedule warning sheet hides identity on lease expiry',
    (tester) async {
      ValueChanged<String?>? triggerScan;
      final validity = ValueNotifier<bool>(true);
      addTearDown(validity.dispose);
      // Start the display lease inside onObserve so widget setup / parallel load cannot expire it before scan.

      await tester.pumpWidget(
        _wrap(
          StudentQrScannerPage(
            scannerBuilder: (context, onValue, onProblem) {
              triggerScan = onValue;
              return const SizedBox.expand();
            },
            session: ScannerSessionConfig(
              eventTitle: 'CCS General Assembly',
              organizationLabel: 'CCS',
              checkpoints: const [
                ScannerCheckpointOption(
                  id: _cpId,
                  label: 'Main Gate',
                  direction: 'IN',
                  windowLabel: '8:00 AM - 9:00 AM',
                ),
              ],
              initialCheckpointId: _cpId,
              initialSavedCount: 0,
              isLocalOnly: true,
              confirmTitle: 'Save scan',
              confirmActionLabel: 'Save',
              confirmNotice: 'Saved locally.',
              onObserve: (id) async => ScannerObservation(
                studentId: id,
                maskedStudentId: maskStudentId(id),
                checkpointLabel: 'Main Gate',
                checkpointDirection: 'IN',
                studentFullName: 'Ana Reyes',
                studentYearLevel: '2nd Year',
                rosterDisplayLease: RosterDisplayLease(
                  Stopwatch()..start(),
                  const Duration(milliseconds: 500),
                  validity,
                ),
                requiresWarningAck: true,
                warningTitle: 'Outside schedule',
                warningMessage: 'Scanned outside planned window.',
              ),
              onConfirm: () async => const ScannerCommitResult(
                feedbackMessage: 'Saved',
                savedCount: 1,
              ),
              onCancel: () {},
            ),
          ),
        ),
      );

      triggerScan!('00000123456');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 10));
      expect(find.text('Ana Reyes'), findsOneWidget);

      // Wait past the 500ms lease expiry timer.
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('Ana Reyes'), findsNothing);
      expect(find.text('2nd Year'), findsNothing);
      expect(find.text('Student details unavailable'), findsOneWidget);
    },
  );

  testWidgets(
    'WP04: DashCheckpointCard keeps long checkpoint names distinguishable with >= 48x48dp target at 320x640 and 2.0x scale',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      const longA = 'Main Auditorium North Entrance — Upper Mezzanine Gate A';
      const longB = 'Main Auditorium North Entrance — Upper Mezzanine Gate B';
      var tapped = '';

      await tester.pumpWidget(
        _wrap(
          ListView(
            padding: const EdgeInsets.all(DashSpace.md),
            children: [
              DashCheckpointCard(
                label: longA,
                direction: 'IN',
                windowLabel: '08:00 – 12:00 PHT',
                selected: true,
                onTap: () => tapped = 'A',
              ),
              DashCheckpointCard(
                label: longB,
                direction: 'OUT',
                windowLabel: '12:00 – 14:00 PHT',
                selected: false,
                onTap: () => tapped = 'B',
              ),
            ],
          ),
          textScale: 2.0,
        ),
      );
      expect(tester.takeException(), isNull);
      expect(find.text(longA), findsOneWidget);
      expect(find.text(longB), findsOneWidget);

      final cardASize = tester.getSize(find.byType(DashCheckpointCard).first);
      expect(cardASize.width, greaterThanOrEqualTo(48));
      expect(cardASize.height, greaterThanOrEqualTo(48));

      await tester.tap(find.text(longB));
      expect(tapped, 'B');
    },
  );

  test('WP05: dashDispositionLabel matches only the 5 exact stored values and falls back for uppercase, whitespace-padded, empty, or unknown values', () {
    expect(dashDispositionLabel('completed'), 'Completed');
    expect(dashDispositionLabel('missing'), 'Missing');
    expect(dashDispositionLabel('lost'), 'Lost');
    expect(dashDispositionLabel('revoked'), 'Access revoked');
    expect(dashDispositionLabel('undrained'), 'Uploads incomplete');
    expect(dashDispositionLabel('COMPLETED'), 'Unrecognized accounting status');
    expect(dashDispositionLabel('Undrained'), 'Unrecognized accounting status');
    expect(
      dashDispositionLabel(' completed '),
      'Unrecognized accounting status',
    );
    expect(
      dashDispositionLabel('\trevoked\n'),
      'Unrecognized accounting status',
    );
    expect(dashDispositionLabel(''), 'Unrecognized accounting status');
    expect(dashDispositionLabel('   '), 'Unrecognized accounting status');
    expect(
      dashDispositionLabel('unexpected_backend_enum'),
      'Unrecognized accounting status',
    );
  });

  testWidgets(
    'WP05: DashSyncTab renders plain-language disposition with uploaded count and DashTechnicalDisclosure preserves null wording and copyable IDs',
    (tester) async {
      final prep = OfflineFixture(DateTime.utc(2026, 12, 26, 0, 0))
          .parse(requestId);
      final accounting = OfflineAccounting(
        'undrained',
        3,
        null,
        DateTime.utc(2026, 12, 26, 1, 0),
      );
      final summary = OfflinePreparationSummary(
        prep,
        const OfflineQueueCounts(0, 0, 3),
        null,
        accounting,
      );

      await tester.pumpWidget(
        _wrap(
          DashSyncTab(
            supportsV2: false,
            supportsLegacyOffline: true,
            scanGatewayAvailable: true,
            scanStoreReady: true,
            scanStoreError: null,
            scanBusy: false,
            busy: false,
            offlineMode: false,
            offlinePreparation: null,
            offlineCheckpoint: null,
            scanMessage: null,
            hasUnresolvedScans: false,
            v2Preparations: const [],
            organizationNames: const {},
            installationUnresolved: 0,
            scanRecords: const [],
            offlineCounts: const OfflineQueueCounts(0, 0, 3),
            offlineSyncGroups: const [],
            syncPreparationId: null,
            preparations: [summary],
            statusPreparationId: prep.id,
            selectedPreparation: summary,
            preparationStatus: null,
            preparationOffset: 0,
            offlineRecords: const [],
            offlineOffset: 0,
            offlineTotal: 0,
            canCaptureOffline: false,
            mayComplete: false,
            onOpenV2Preparation: (_, {autoResume = false}) {},
            onOpenV2Workspace: () {},
            onEnterOffline: () {},
            onExitOffline: () {},
            onSelectOfflineCheckpoint: (_) {},
            onStartOfflineCapture: () {},
            onRetryOnlineScan: (_) {},
            onSelectSyncPreparation: (_) {},
            onSyncOffline: () {},
            onReloadLocalEvidence: () async {},
            onSelectStatusPreparation: (_) {},
            onPagePreparations: (_) {},
            onCheckPreparationStatus: () {},
            onCompleteSelectedPreparation: () {},
            onPageOfflineRecords: (_) {},
          ),
        ),
      );

      expect(find.text('Uploads incomplete (3 uploaded)'), findsOneWidget);
      expect(find.textContaining('undrained'), findsNothing);

      // Verify DashTechnicalDisclosure preserves null-state wording and copyable IDs.
      await tester.pumpWidget(
        _wrap(
          DashTechnicalDisclosure(
            initiallyExpanded: true,
            rows: [
              (label: 'Event ID', value: _eventB, copyable: true),
              (label: 'Preparation ID', value: _prepB, copyable: true),
              (
                label: 'Retained accounting',
                value: 'Not declared',
                copyable: false,
              ),
            ],
          ),
        ),
      );
      expect(find.text('Not declared'), findsOneWidget);
      expect(find.text(_eventB), findsOneWidget);
      expect(find.text(_prepB), findsOneWidget);
      expect(find.byIcon(Icons.copy_rounded), findsNWidgets(2));
    },
  );
}
