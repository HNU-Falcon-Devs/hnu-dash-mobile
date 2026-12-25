import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hnu_dash_mobile/account_identity.dart';
import 'package:hnu_dash_mobile/dash_theme.dart';
import 'package:hnu_dash_mobile/offline_capture.dart';
import 'package:hnu_dash_mobile/offline_v2.dart';
import 'package:hnu_dash_mobile/organization_reads.dart';
import 'package:hnu_dash_mobile/scan_ingestion.dart';
import 'package:hnu_dash_mobile/secure_attendance_store.dart';
import 'package:hnu_dash_mobile/secure_value_store.dart';
import 'package:hnu_dash_mobile/staff_invitations.dart';
import 'package:hnu_dash_mobile/staff_workspace.dart';
import 'package:hnu_dash_mobile/student_qr_scanner.dart';
import 'package:hnu_dash_mobile/ui/dash_drawer.dart';
import 'package:hnu_dash_mobile/ui/home_view.dart';
import 'package:hnu_dash_mobile/ui/organization_workspace.dart';
import 'package:hnu_dash_mobile/ui/settings_view.dart';
import 'package:hnu_dash_mobile/ui/sync_tab.dart';
import 'package:path/path.dart' as path;

const _staffA = '10000000-0000-4000-8000-000000000011';
const _staffB = '10000000-0000-4000-8000-000000000022';
const _orgId = '20000000-0000-4000-8000-000000000011';
const _eventId = '30000000-0000-4000-8000-000000000011';
const _assignId = '40000000-0000-4000-8000-000000000011';
const _prepId = '50000000-0000-4000-8000-000000000011';
const _reqId = '60000000-0000-4000-8000-000000000011';
const _cpId = '70000000-0000-4000-8000-000000000011';

class _MemorySecrets implements SecureValueStore {
  final _map = <String, String>{};
  @override
  Future<String?> read(String key) async => _map[key];
  @override
  Future<void> write(String key, String value) async => _map[key] = value;
  @override
  Future<void> delete(String key) async => _map.remove(key);
}

class _RetryableInvitationGateway implements StaffGateway, InvitationGateway {
  int inviteChecks = 0;
  bool shouldSucceed = false;

  @override
  String? get account => _staffA;
  @override
  Stream<String?> get authChanges => const Stream.empty();
  @override
  Future<void> signIn() async {}
  @override
  Future<void> signOut() async {}
  @override
  Future<List<StaffEvent>> events() async => const [];
  @override
  Future<List<Checkpoint>> checkpoints(String eventId) async => const [];

  @override
  Future<InvitationCheck> activateInvitations(
    String owner,
    bool Function() current,
  ) async {
    inviteChecks++;
    return shouldSucceed
        ? InvitationCheck.complete
        : InvitationCheck.retryLater;
  }
}

V2PreparationSummary _samplePrep() {
  final cp = OfflineCheckpoint(
    _cpId,
    'Morning Entry',
    'IN',
    DateTime.utc(2026, 12, 26, 0, 0),
    DateTime.utc(2026, 12, 26, 2, 0),
  );
  final scope = V2Scope(
    eventId: _eventId,
    assignmentId: _assignId,
    organizationId: _orgId,
    checkpoints: [cp],
  );
  final receipt = <String, dynamic>{
    'policy_version': 2,
    'preparation_id': _prepId,
    'request_id': _reqId,
    'event_id': _eventId,
    'organization_id': _orgId,
    'assignment_id': _assignId,
    'staff_user_id': _staffA,
    'event_title': 'CCS General Assembly 2026',
    'prepared_event_state': 'OPEN',
    'event_starts_at': '2026-12-26T00:00:00Z',
    'event_ends_at': '2026-12-26T09:00:00Z',
    'issued_at': '2026-12-25T23:00:00Z',
    'assignment_assigned_at': '2026-12-25T20:00:00Z',
    'roster_frozen_at': '2026-12-25T21:00:00Z',
    'replayed': false,
    'checkpoints': [cp.toJson()],
  };
  final prep = V2Preparation.parse(receipt, scope, _staffA, _reqId);
  final obs = V2Observation(
    elapsedMs: 1000,
    boot: 'boot-1',
    wallAt: '2026-12-25T23:00:00Z',
  );
  final saved = V2SavedPreparation(
    preparation: prep,
    scope: scope,
    anchor: V2Anchor(obs, obs, 'original'),
    captureClosed: false,
    disposition: null,
    intent: null,
    completionReceipt: null,
  );
  return V2PreparationSummary(saved: saved, counts: const V2Counts(3, 1, 8, 0));
}

void main() {
  group('WP-R1-06 Organization names across cold offline launches', () {
    test('persists organization display names in SQLCipher scoped per account and never leaks raw UUIDs', () async {
      final dir = await Directory.systemTemp.createTemp('hnu-org-names-');
      addTearDown(() => dir.delete(recursive: true));
      final dbPath = path.join(dir.path, 'encrypted.db');
      final legacyPath = path.join(dir.path, 'legacy.db');
      final secrets = _MemorySecrets();

      // Session 1 (online): Staff A saves organization display name.
      final storeA1 = await SecureAttendanceStore.open(
        databasePath: dbPath,
        legacyDatabasePath: legacyPath,
        staffUserId: _staffA,
        keyStore: secrets,
      );
      storeA1.saveOrganizationDisplayNames({
        _orgId: 'College of Computer Studies',
      });
      await storeA1.close();

      // Cold offline reopen for Staff A: organization name is preserved.
      final storeA2 = await SecureAttendanceStore.open(
        databasePath: dbPath,
        legacyDatabasePath: legacyPath,
        staffUserId: _staffA,
        keyStore: secrets,
      );
      expect(storeA2.readOrganizationDisplayNames(), {
        _orgId: 'College of Computer Studies',
      });
      await storeA2.close();

      // Cold reopen for Staff B: strictly isolated, sees no names from Staff A.
      final storeB = await SecureAttendanceStore.open(
        databasePath: dbPath,
        legacyDatabasePath: legacyPath,
        staffUserId: _staffB,
        keyStore: secrets,
      );
      expect(storeB.readOrganizationDisplayNames(), isEmpty);
      await storeB.close();

      // Unknown organization ID never leaks raw UUID in user-facing label.
      final fallback = organizationLabel(_orgId, const {});
      expect(fallback, 'Organization name unavailable');
      expect(fallback, isNot(contains(_orgId)));
    });
  });

  group('WP-R1-06 Camera permission denial & recovery UX', () {
    testWidgets(
      'shows clear numbered recovery steps and auto-retries camera on return from Open settings',
      (tester) async {
        var settingsOpened = 0;
        var builderMounts = 0;
        await tester.pumpWidget(
          MaterialApp(
            theme: dashTheme(Brightness.light),
            home: StudentQrScannerPage(
              openSettings: () async {
                settingsOpened++;
                return true;
              },
              scannerBuilder: (_, _, onProblem) {
                builderMounts++;
                return Center(
                  child: FilledButton(
                    onPressed: () => onProblem(ScannerProblem.permissionDenied),
                    child: const Text('Deny'),
                  ),
                );
              },
            ),
          ),
        );

        await tester.tap(find.text('Deny'));
        await tester.pumpAndSettle();

        expect(find.text('How to turn on camera access'), findsOneWidget);
        expect(find.text('Open settings'), findsOneWidget);
        expect(find.text('Check camera again'), findsOneWidget);

        // User taps Open settings, returns via resumed -> camera retries automatically.
        await tester.tap(find.text('Open settings'));
        await tester.pumpAndSettle();
        expect(settingsOpened, 1);

        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        await tester.pump();
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();

        expect(find.text('Deny'), findsOneWidget);
        expect(builderMounts, 2);
      },
    );
  });

  group('WP-R1-06 Invitation retry feedback', () {
    testWidgets(
      'renders actionable warning banner with Try again button and clears on retry success',
      (tester) async {
        final gateway = _RetryableInvitationGateway();
        await tester.pumpWidget(
          MaterialApp(
            theme: dashTheme(Brightness.light),
            home: StaffWorkspace(gateway: gateway),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('invitation-retry-banner')),
          findsOneWidget,
        );
        expect(
          find.text('Couldn\'t check for staff invitations'),
          findsOneWidget,
        );
        expect(find.text('Try again'), findsOneWidget);

        gateway.shouldSucceed = true;
        await tester.tap(find.text('Try again'));
        await tester.pumpAndSettle();

        expect(gateway.inviteChecks, 2);
        expect(find.byKey(const Key('invitation-retry-banner')), findsNothing);
      },
    );
  });

  group('WP-R1-06 Plain language & responsive Android viewports', () {
    for (final entry in [
      ('compact 360x640', const Size(360, 640), 1.0),
      ('standard 390x844', const Size(390, 844), 1.0),
      ('landscape 844x390', const Size(844, 390), 1.0),
      ('large text 1.5x', const Size(390, 844), 1.5),
    ]) {
      testWidgets(
        'Home, Uploads, Settings and Org Workspace render cleanly without jargon on ${entry.$1}',
        (tester) async {
          tester.view.physicalSize = entry.$2 * 2;
          tester.view.devicePixelRatio = 2.0;
          addTearDown(tester.view.reset);

          final prep = _samplePrep();

          Future<void> pumpAndVerify(Widget screen) async {
            await tester.pumpWidget(
              MaterialApp(
                theme: dashTheme(Brightness.light),
                builder: (context, child) => MediaQuery(
                  data: MediaQuery.of(context)
                      .copyWith(textScaler: TextScaler.linear(entry.$3)),
                  child: child!,
                ),
                home: Scaffold(body: screen),
              ),
            );
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);
            expect(find.textContaining('Backend'), findsNothing);
            expect(find.textContaining('SQLCipher'), findsNothing);
            expect(find.textContaining('PR #57'), findsNothing);
            expect(find.textContaining(_orgId), findsNothing);
          }

          await pumpAndVerify(
            DashHomeView(
              organizations: const [
                DashOrgEntry(
                  organizationId: _orgId,
                  name: 'College of Computer Studies',
                  role: 'staff',
                ),
              ],
              supportsV2: true,
              v2Events: const [],
              v2Preparations: [prep],
              legacyEvents: const [],
              orgEventSummaries: const {},
              organizationNames: const {_orgId: 'College of Computer Studies'},
              loading: false,
              loadedOnce: true,
              discoveryError: null,
              lastUpdated: null,
              syncBadgeCount: 4,
              queuedTotal: 3,
              attemptedTotal: 1,
              unresolvedPrepCount: 1,
              hasBlockingOnlinePending: false,
              scanStoreReady: true,
              scanStoreError: null,
              scanBusy: false,
              scanMessage: null,
              offline: true,
              onRefresh: () async {},
              onGoToSync: () {},
              onViewAllEvents: () {},
              onOpenOrganization: (_) {},
              onOpenV2Event: (_) {},
              onOpenV2Preparation: (_, {autoResume = false}) {},
              onOpenLegacyEvent: (_) {},
            ),
          );

          await pumpAndVerify(
            DashSyncTab(
              scanGatewayAvailable: true,
              scanStoreReady: true,
              scanStoreError: null,
              scanBusy: false,
              scanMessage: null,
              supportsV2: true,
              v2Preparations: [prep],
              installationUnresolved: 4,
              organizationNames: const {_orgId: 'College of Computer Studies'},
              onOpenV2Preparation: (_, {autoResume = false}) {},
              onOpenV2Workspace: () {},
              supportsLegacyOffline: false,
              offlineMode: false,
              offlinePreparation: null,
              offlineCheckpoint: null,
              offlineCounts: const OfflineQueueCounts(0, 0, 0),
              offlineRecords: const [],
              offlineOffset: 0,
              offlineTotal: 0,
              offlineSyncGroups: const [],
              syncPreparationId: null,
              preparations: const [],
              preparationOffset: 0,
              statusPreparationId: null,
              selectedPreparation: null,
              preparationStatus: null,
              canCaptureOffline: false,
              mayComplete: false,
              hasUnresolvedScans: false,
              scanRecords: const [],
              busy: false,
              onEnterOffline: () {},
              onExitOffline: () {},
              onSelectOfflineCheckpoint: (_) {},
              onStartOfflineCapture: () {},
              onSelectSyncPreparation: (_) {},
              onSyncOffline: () {},
              onReloadLocalEvidence: () {},
              onSelectStatusPreparation: (_) {},
              onPagePreparations: (_) {},
              onCheckPreparationStatus: () {},
              onCompleteSelectedPreparation: () {},
              onPageOfflineRecords: (_) {},
              onRetryOnlineScan: (_) {},
            ),
          );

          await pumpAndVerify(
            DashOrganizationWorkspace(
              organization: const DashOrgEntry(
                organizationId: _orgId,
                name: 'College of Computer Studies',
                role: 'staff',
              ),
              v2Events: const [],
              v2Preparations: [prep],
              legacyEvents: const [],
              eventSummaries: null,
              eventSummariesLoading: false,
              eventSummariesError: const OrganizationReadException(
                OrganizationReadFailureKind.contractNotReleased,
                'This list is not available yet.',
              ),
              people: null,
              peopleLoading: false,
              peopleError: const OrganizationReadException(
                OrganizationReadFailureKind.contractNotReleased,
                'This list is not available yet.',
              ),
              offline: false,
              scanBusy: false,
              scanStoreReady: true,
              onRefresh: () async {},
              onOpenV2Event: (_) {},
              onOpenV2Preparation: (_, {autoResume = false}) {},
              onOpenLegacyEvent: (_) {},
              onOpenUnassignedSummary: (_) {},
            ),
          );

          await pumpAndVerify(
            DashSettingsView(
              appearance: ThemeMode.system,
              appearanceBusy: false,
              appearanceError: null,
              onAppearanceChanged: (_) {},
            ),
          );
        },
      );
    }
  });
}
