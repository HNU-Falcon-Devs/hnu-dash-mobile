import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hnu_dash_mobile/dash_theme.dart';
import 'package:hnu_dash_mobile/entry_v2.dart';
import 'package:hnu_dash_mobile/offline_capture.dart';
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
    'DashSyncTab uses RefreshIndicator and DashSkeletonCard while loading',
    (tester) async {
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
            onReloadLocalEvidence: () {},
            onSelectStatusPreparation: (_) {},
            onPagePreparations: (_) {},
            onCheckPreparationStatus: () {},
            onCompleteSelectedPreparation: () {},
            onPageOfflineRecords: (_) {},
          ),
        ),
      );

      expect(find.byType(RefreshIndicator), findsOneWidget);
      expect(find.byType(DashSkeletonCard), findsOneWidget);
    },
  );

  testWidgets(
    'StudentQrScannerPage shows student identity inside outside-schedule warning sheet',
    (tester) async {
      ValueChanged<String?>? triggerScan;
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

      expect(find.text('Continue anyway'), findsOneWidget);
      expect(find.text('Juan Dela Cruz'), findsOneWidget);
      expect(find.text('3rd Year'), findsOneWidget);
    },
  );
}
