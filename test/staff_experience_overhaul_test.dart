import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hnu_dash_mobile/account_identity.dart';
import 'package:hnu_dash_mobile/dash_theme.dart';
import 'package:hnu_dash_mobile/development_scan_policy.dart';
import 'package:hnu_dash_mobile/entry_v2.dart';
import 'package:hnu_dash_mobile/entry_v2_workspace.dart';
import 'package:hnu_dash_mobile/offline_capture.dart';
import 'package:hnu_dash_mobile/offline_completion.dart';
import 'package:hnu_dash_mobile/offline_v2.dart';
import 'package:hnu_dash_mobile/offline_v2_gateway.dart';
import 'package:hnu_dash_mobile/organization_reads.dart';
import 'package:hnu_dash_mobile/scan_ingestion.dart';
import 'package:hnu_dash_mobile/secure_attendance_store.dart';
import 'package:hnu_dash_mobile/secure_value_store.dart';
import 'package:hnu_dash_mobile/staff_invitations.dart';
import 'package:hnu_dash_mobile/staff_workspace.dart';
import 'package:hnu_dash_mobile/student_qr_scanner.dart';
import 'package:hnu_dash_mobile/ui/account_sheet.dart';
import 'package:hnu_dash_mobile/ui/dash_components.dart';
import 'package:hnu_dash_mobile/ui/dash_drawer.dart';
import 'package:hnu_dash_mobile/ui/events_tab.dart';
import 'package:hnu_dash_mobile/ui/home_view.dart';
import 'package:hnu_dash_mobile/ui/organization_workspace.dart';
import 'package:hnu_dash_mobile/ui/settings_view.dart';
import 'package:hnu_dash_mobile/ui/sync_tab.dart';
import 'package:path/path.dart' as path;
import 'package:sqlite3/sqlite3.dart';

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
              onReloadLocalEvidence: () async {},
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

  group('WP-R1-06-R1 Codex blocking finding regressions', () {
    testWidgets(
      'Finding 1: camera settings recovery survives Android paused->resumed and still enforces session fencing',
      (tester) async {
        var settingsOpened = 0;
        var builderMounts = 0;
        var sessionValid = true;
        final authStream = StreamController<String?>.broadcast();
        addTearDown(authStream.close);

        await tester.pumpWidget(
          MaterialApp(
            theme: dashTheme(Brightness.light),
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: FilledButton(
                    onPressed: () {
                      Navigator.of(context).push<void>(
                        MaterialPageRoute(
                          builder: (_) => StudentQrScannerPage(
                            openSettings: () async {
                              settingsOpened++;
                              return true;
                            },
                            session: ScannerSessionConfig(
                              eventTitle: 'CCS General Assembly',
                              organizationLabel: 'CCS',
                              checkpoints: const [
                                ScannerCheckpointOption(
                                  id: _cpId,
                                  label: 'Morning Entry',
                                  direction: 'IN',
                                  windowLabel: '08:00 – 10:00 PHT',
                                ),
                              ],
                              initialCheckpointId: _cpId,
                              initialSavedCount: 0,
                              isLocalOnly: true,
                              confirmTitle: 'Confirm attendance',
                              confirmActionLabel: 'Save & scan next',
                              confirmNotice: 'Saved on this device.',
                              onObserve: (_) => throw UnimplementedError(),
                              onConfirm: () => throw UnimplementedError(),
                              onCancel: () {},
                              isSessionValid: () => sessionValid,
                              accountChanges: authStream.stream,
                            ),
                            scannerBuilder: (_, _, onProblem) {
                              builderMounts++;
                              return Center(
                                child: FilledButton(
                                  onPressed: () => onProblem(
                                    ScannerProblem.permissionDenied,
                                  ),
                                  child: const Text('Deny'),
                                ),
                              );
                            },
                          ),
                        ),
                      );
                    },
                    child: const Text('Open scanner'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Open scanner'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Deny'));
        await tester.pumpAndSettle();
        expect(find.text('Open settings'), findsOneWidget);

        // Tap Open settings, then simulate full Android inactive -> paused -> resumed.
        await tester.tap(find.text('Open settings'));
        await tester.pumpAndSettle();
        expect(settingsOpened, 1);

        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        await tester.pump();
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump();
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();

        // Scanner route stayed open and camera automatically restarted.
        expect(find.text('Open scanner'), findsNothing);
        expect(find.text('Deny'), findsOneWidget);
        expect(builderMounts, 2);

        // Deny again, tap Open settings, invalidate session while paused -> pops on resume.
        await tester.tap(find.text('Deny'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Open settings'));
        await tester.pumpAndSettle();
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump();
        sessionValid = false;
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();
        expect(find.text('Open scanner'), findsOneWidget);
      },
    );

    testWidgets(
      'Finding 2: org names fetched before SQLCipher opens are persisted for the same account and never leak across account switches',
      (tester) async {
        final authChanges = StreamController<String?>.broadcast();
        addTearDown(authChanges.close);
        final openGateA = Completer<void>();
        final openGateB = Completer<void>();
        final savedByAccount = <String, Map<String, String>>{};

        final gateway = _RaceIdentityGateway(
          initialAccount: _staffA,
          authStream: authChanges.stream,
          identities: {
            _staffA: AccountIdentity.parse({
              'user_id': _staffA,
              'verified_email': 'staffa@hnu.edu.ph',
              'student': null,
              'organization_roles': [
                {'organization_id': _orgId, 'role': 'staff'},
              ],
              'platform_admin': false,
            }, _staffA),
            _staffB: AccountIdentity.parse({
              'user_id': _staffB,
              'verified_email': 'staffb@hnu.edu.ph',
              'student': null,
              'organization_roles': const [],
              'platform_admin': false,
            }, _staffB),
          },
          orgNamesByAccount: {
            _staffA: const {_orgId: 'College of Computer Studies'},
            _staffB: const {},
          },
        );
        final scanGateway = _DelayedOrgCacheScanGateway(
          openGates: {_staffA: openGateA, _staffB: openGateB},
          savedByAccount: savedByAccount,
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: dashTheme(Brightness.light),
            home: StaffWorkspace(gateway: gateway, scanGateway: scanGateway),
          ),
        );
        // Identity resolves BEFORE SQLCipher finishes opening.
        await tester.pump();
        await tester.pump();
        expect(savedByAccount[_staffA], isNull);

        // Now SQLCipher opens for Staff A -> pending org names flush to Staff A.
        openGateA.complete();
        await tester.pumpAndSettle();
        expect(savedByAccount[_staffA], {
          _orgId: 'College of Computer Studies',
        });

        // Account switch to Staff B before Staff B store opens: never leaks Staff A's names.
        gateway.currentAccount = _staffB;
        authChanges.add(_staffB);
        await tester.pump();
        openGateB.complete();
        await tester.pumpAndSettle();
        expect(savedByAccount[_staffB], isNull);
      },
    );

    testWidgets(
      'Finding 3 & 4: legacy uploads hide raw UUIDs in Support details, avoid jargon, and never show misleading offline or retry instructions',
      (tester) async {
        final blockedClaim = OfflineClaim(
          id: '88888888-0000-4000-8000-000000000001',
          preparationId: _prepId,
          eventId: _eventId,
          checkpointId: _cpId,
          studentId: '00000123456',
          staffId: _staffA,
          claimedAt: DateTime.utc(2026, 12, 26, 1, 0),
          status: OfflineClaimStatus.blocked,
          receivedAt: null,
          replayed: null,
        );
        final legacyOnlineRecord = const ScanRecord(
          scanId: '99999999-0000-4000-8000-000000000001',
          eventId: _eventId,
          checkpointId: null,
          studentId: '00000123456',
          staffUserId: null,
          status: ScanStatus.legacy,
          legacy: true,
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: dashTheme(Brightness.light),
            home: Scaffold(
              body: DashSyncTab(
                scanGatewayAvailable: true,
                scanStoreReady: true,
                scanStoreError: null,
                scanBusy: false,
                scanMessage: null,
                supportsV2: false,
                v2Preparations: const [],
                installationUnresolved: 0,
                organizationNames: const {},
                onOpenV2Preparation: (_, {autoResume = false}) {},
                onOpenV2Workspace: () {},
                supportsLegacyOffline: true,
                offlineMode: false,
                offlinePreparation: null,
                offlineCheckpoint: null,
                offlineCounts: const OfflineQueueCounts(2, 0, 1),
                offlineRecords: [blockedClaim],
                offlineOffset: 0,
                offlineTotal: 1,
                offlineSyncGroups: const [
                  OfflineSyncGroup(_prepId, 'Legacy Event', 2),
                ],
                syncPreparationId: _prepId,
                preparations: const [],
                preparationOffset: 0,
                statusPreparationId: null,
                selectedPreparation: null,
                preparationStatus: null,
                canCaptureOffline: false,
                mayComplete: false,
                hasUnresolvedScans: false,
                scanRecords: [legacyOnlineRecord],
                busy: false,
                onEnterOffline: () {},
                onExitOffline: () {},
                onSelectOfflineCheckpoint: (_) {},
                onStartOfflineCapture: () {},
                onSelectSyncPreparation: (_) {},
                onSyncOffline: () {},
                onReloadLocalEvidence: () async {},
                onSelectStatusPreparation: (_) {},
                onPagePreparations: (_) {},
                onCheckPreparationStatus: () {},
                onCompleteSelectedPreparation: () {},
                onPageOfflineRecords: (_) {},
                onRetryOnlineScan: (_) {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // No jargon or raw UUIDs in ordinary visible text.
        expect(find.textContaining('Legacy offline evidence'), findsNothing);
        expect(find.textContaining('Sync queued claims'), findsNothing);
        expect(find.textContaining(_prepId), findsNothing);
        expect(
          find.textContaining('88888888-0000-4000-8000-000000000001'),
          findsNothing,
        );
        // Legacy online scan without a Retry button must NOT instruct user to tap Retry upload.
        await tester.scrollUntilVisible(
          find.textContaining('cannot be uploaded'),
          150,
        );
        expect(find.textContaining('Tap Retry upload'), findsNothing);
        expect(find.textContaining('cannot be uploaded'), findsOneWidget);

        // Truthful offline strip & drawer when no offline-ready event exists.
        await tester.pumpWidget(
          MaterialApp(
            theme: dashTheme(Brightness.light),
            home: Scaffold(
              body: Column(
                children: [
                  const DashOfflineStrip(),
                  Expanded(
                    child: DashEventsTab(
                      supportsV2: true,
                      v2Events: const [],
                      v2Preparations: const [],
                      v2Loading: false,
                      v2LoadedOnce: true,
                      v2Error: 'Offline',
                      legacyEvents: [
                        StaffEvent(
                          _eventId,
                          'Online Only Event',
                          DateTime.utc(2026, 12, 26, 0),
                          DateTime.utc(2026, 12, 26, 9),
                          'OPEN',
                          organizationId: _orgId,
                        ),
                      ],
                      legacyBusy: false,
                      legacyLoadedOnce: true,
                      legacyError: null,
                      organizationNames: const {
                        _orgId: 'College of Computer Studies',
                      },
                      selectedOrganizationId: null,
                      onSelectOrganization: (_) {},
                      lastUpdated: null,
                      hasBlockingOnlinePending: false,
                      scanStoreReady: true,
                      scanStoreError: null,
                      scanBusy: false,
                      scanMessage: null,
                      onRefresh: () async {},
                      onGoToSync: () {},
                      onOpenV2Event: (_) {},
                      onOpenV2Preparation: (_, {autoResume = false}) {},
                      onOpenLegacyEvent: (_) {},
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('ready for scanning'), findsNothing);
        expect(find.textContaining('Showing last loaded info'), findsOneWidget);

        // Account dialog with no refresh action must not say "tap Try again".
        await tester.pumpWidget(
          MaterialApp(
            theme: dashTheme(Brightness.light),
            home: DashAccountDialog(
              supportsIdentity: true,
              identity: null,
              identityLoading: false,
              identityUnavailable: true,
              organizations: const [],
              unresolvedCount: 0,
              offline: true,
              onRefreshIdentity: null,
              canOpenOrganization: false,
              onSelectOrganization: (_) {},
              onOpenSettings: null,
              canSignOut: false,
              onSignOut: () {},
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('tap Try again'), findsNothing);
        expect(find.text('Try again'), findsNothing);
      },
    );
  });

  group('WP-R1-06-R2 Codex blocking finding regressions', () {
    testWidgets(
      'R1: org names arriving between openForAccount and readRecent flush when ready and never leak across account switches',
      (tester) async {
        final authChanges = StreamController<String?>.broadcast();
        addTearDown(authChanges.close);
        final identityGateA = Completer<void>();
        final readRecentGateA = Completer<void>();
        final readRecentGateB = Completer<void>();
        final savedByAccount = <String, Map<String, String>>{};

        final gateway = _RaceIdentityGateway(
          initialAccount: _staffA,
          authStream: authChanges.stream,
          identities: {
            _staffA: AccountIdentity.parse({
              'user_id': _staffA,
              'verified_email': 'staffa@hnu.edu.ph',
              'student': null,
              'organization_roles': [
                {'organization_id': _orgId, 'role': 'staff'},
              ],
              'platform_admin': false,
            }, _staffA),
            _staffB: AccountIdentity.parse({
              'user_id': _staffB,
              'verified_email': 'staffb@hnu.edu.ph',
              'student': null,
              'organization_roles': const [],
              'platform_admin': false,
            }, _staffB),
          },
          orgNamesByAccount: {
            _staffA: const {_orgId: 'College of Computer Studies'},
            _staffB: const {},
          },
          identityGates: {_staffA: identityGateA},
        );
        final scanGateway = _DelayedOrgCacheScanGateway(
          openGates: const {},
          readRecentGates: {_staffA: readRecentGateA, _staffB: readRecentGateB},
          savedByAccount: savedByAccount,
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: dashTheme(Brightness.light),
            home: StaffWorkspace(gateway: gateway, scanGateway: scanGateway),
          ),
        );
        // openForAccount completes immediately, but readRecent is still pending.
        await tester.pump();
        await tester.pump();
        expect(savedByAccount[_staffA], isNull);

        // Now identity resolves DURING the openForAccount -> readRecent gap.
        identityGateA.complete();
        await tester.pump();
        await tester.pump();
        expect(savedByAccount[_staffA], isNull);

        // When readRecent finishes, buffered names flush immediately to Staff A.
        readRecentGateA.complete();
        await tester.pumpAndSettle();
        expect(savedByAccount[_staffA], {
          _orgId: 'College of Computer Studies',
        });

        // Switch to Staff B while readRecent is pending: Staff A's names never leak.
        gateway.currentAccount = _staffB;
        authChanges.add(_staffB);
        await tester.pump();
        readRecentGateB.complete();
        await tester.pumpAndSettle();
        expect(savedByAccount[_staffB], isNull);
      },
    );

    testWidgets(
      'R2: offline capture survives Android Settings excursion (paused->resumed) and saves QR, while ordinary paused still exits offline mode',
      (tester) async {
        final qr = closedAlpha ? '2024-00111' : '00000123456';
        final cp = OfflineCheckpoint(
          _cpId,
          'Morning Entry',
          'IN',
          DateTime.utc(2026, 12, 26, 0, 0),
          DateTime.utc(2026, 12, 26, 2, 0),
        );
        final prep = OfflinePreparation.parse(
          {
            'preparation_id': _prepId,
            'request_id': _reqId,
            'event_id': _eventId,
            'assignment_id': _assignId,
            'staff_user_id': _staffA,
            'event_title': 'CCS General Assembly 2026',
            'event_starts_at': '2026-12-26T00:00:00Z',
            'event_ends_at': '2026-12-26T09:00:00Z',
            'issued_at': '2026-12-25T23:00:00Z',
            'expires_at': '2026-12-26T02:00:00Z',
            'upload_cutoff': '2026-12-27T02:00:00Z',
            'replayed': false,
            'checkpoints': [cp.toJson()],
          },
          eventId: _eventId,
          assignmentId: _assignId,
          staffId: _staffA,
          requestId: _reqId,
        );
        final gateway = _SimpleStaffGateway(_staffA);
        final scanGateway = _SettingsRecoveryOfflineGateway(prep);
        late ValueChanged<String?> emitQr;
        late ValueChanged<ScannerProblem> emitProblem;

        await tester.pumpWidget(
          MaterialApp(
            theme: dashTheme(Brightness.light),
            home: StaffWorkspace(
              gateway: gateway,
              scanGateway: scanGateway,
              openCameraSettings: () async => true,
              scannerSurfaceBuilder: (_, onValue, onProblem) {
                emitQr = onValue;
                emitProblem = onProblem;
                return const ColoredBox(color: Colors.black);
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Navigate to Uploads -> Start offline scanning -> select checkpoint -> open scanner.
        await tester.tap(find.byKey(const Key('open-drawer-button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('drawer-sync')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Start offline scanning'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Morning Entry'));
        await tester.pumpAndSettle();
        await tester.tap(
          find.text(
            closedAlpha ? 'Scan HNU ID offline' : 'Scan Student ID offline',
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        // Simulate camera permission denied -> tap Open settings -> Android paused -> resumed.
        emitProblem(ScannerProblem.permissionDenied);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('Open settings'), findsOneWidget);
        await tester.tap(find.text('Open settings'));
        await tester.pump();

        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        await tester.pump();
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump();
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        // Camera restarted and _syncEpoch stayed valid -> QR scan proceeds to confirmation & saves!
        emitQr(qr);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('Confirm offline scan'), findsOneWidget);
        await tester.tap(find.text('Save scan'));
        await tester.pumpAndSettle();
        expect(scanGateway.capturedStudentIds, [qr]);

        // Ordinary backgrounding (paused without tapping Open settings) still exits offline mode.
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump();
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();
        expect(find.text('Start offline scanning'), findsOneWidget);
      },
    );

    testWidgets(
      'R3: finalized event with older local preparation is not advertised as ready for offline scanning, while OPEN event is',
      (tester) async {
        final prep = _samplePrep();

        V2AssignedEvent eventWithState(String state) => V2AssignedEvent.parse({
          'event_id': _eventId,
          'organization_id': _orgId,
          'assignment_id': _assignId,
          'staff_user_id': _staffA,
          'title': 'CCS General Assembly 2026',
          'starts_at': '2026-12-26T00:00:00Z',
          'ends_at': '2026-12-26T09:00:00Z',
          'state': state,
          'roster_frozen_at': '2026-12-25T21:00:00Z',
          'opened_at': '2026-12-25T22:00:00Z',
          'can_prepare': false,
          'preparation_exists': true,
        }, _staffA);

        Future<void> pumpEvents(String state) async {
          await tester.pumpWidget(
            MaterialApp(
              theme: dashTheme(Brightness.light),
              home: Scaffold(
                body: DashEventsTab(
                  supportsV2: true,
                  v2Events: [eventWithState(state)],
                  v2Preparations: [prep],
                  v2Loading: false,
                  v2LoadedOnce: true,
                  v2Error: 'Offline',
                  legacyEvents: const [],
                  legacyBusy: false,
                  legacyLoadedOnce: true,
                  legacyError: null,
                  organizationNames: const {
                    _orgId: 'College of Computer Studies',
                  },
                  selectedOrganizationId: null,
                  onSelectOrganization: (_) {},
                  lastUpdated: null,
                  hasBlockingOnlinePending: false,
                  scanStoreReady: true,
                  scanStoreError: null,
                  scanBusy: false,
                  scanMessage: null,
                  onRefresh: () async {},
                  onGoToSync: () {},
                  onOpenV2Event: (_) {},
                  onOpenV2Preparation: (_, {autoResume = false}) {},
                  onOpenLegacyEvent: (_) {},
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
        }

        // Terminal FINALIZED event must NOT claim offline scanning is available.
        await pumpEvents('FINALIZED');
        expect(
          find.textContaining('Events already saved for offline scanning'),
          findsNothing,
        );
        expect(
          find.textContaining('Connect to the internet and try again'),
          findsOneWidget,
        );

        // Non-terminal OPEN event with saved preparation DOES advertise offline scanning.
        await pumpEvents('OPEN');
        expect(
          find.textContaining('Events already saved for offline scanning'),
          findsOneWidget,
        );
      },
    );
  });

  group('WP-R1-06-R3 Codex R2 blocking finding regressions', () {
    const previousAssignId = '40000000-0000-4000-8000-000000000099';

    V2AssignedEvent eventWithState(
      String state, {
      String assignmentId = _assignId,
    }) => V2AssignedEvent.parse({
      'event_id': _eventId,
      'organization_id': _orgId,
      'assignment_id': assignmentId,
      'staff_user_id': _staffA,
      'title': 'CCS General Assembly 2026',
      'starts_at': '2026-12-26T00:00:00Z',
      'ends_at': '2026-12-26T09:00:00Z',
      'state': state,
      'roster_frozen_at': '2026-12-25T21:00:00Z',
      'opened_at': '2026-12-25T22:00:00Z',
      'can_prepare': false,
      'preparation_exists': true,
    }, _staffA);

    testWidgets(
      'R3-1 (Home): SYNCING and FINALIZED events never show Ready offline even when a retained preparation still has canCapture',
      (tester) async {
        final prep = _samplePrep();

        await tester.pumpWidget(
          MaterialApp(
            theme: dashTheme(Brightness.light),
            home: Scaffold(
              body: DashHomeView(
                organizations: const [
                  DashOrgEntry(
                    organizationId: _orgId,
                    name: 'College of Computer Studies',
                    role: 'staff',
                  ),
                ],
                supportsV2: true,
                v2Events: [eventWithState('SYNCING')],
                v2Preparations: [prep],
                legacyEvents: const [],
                orgEventSummaries: const {},
                organizationNames: const {
                  _orgId: 'College of Computer Studies',
                },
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
                offline: false,
                onRefresh: () async {},
                onGoToSync: () {},
                onViewAllEvents: () {},
                onOpenOrganization: (_) {},
                onOpenV2Event: (_) {},
                onOpenV2Preparation: (_, {autoResume = false}) {},
                onOpenLegacyEvent: (_) {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.textContaining('Ready offline'), findsNothing);
        expect(find.textContaining('Ready to upload'), findsWidgets);

        // Also check FINALIZED event with a retained preparation from a previous assignment.
        await tester.pumpWidget(
          MaterialApp(
            theme: dashTheme(Brightness.light),
            home: Scaffold(
              body: DashHomeView(
                organizations: const [
                  DashOrgEntry(
                    organizationId: _orgId,
                    name: 'College of Computer Studies',
                    role: 'staff',
                  ),
                ],
                supportsV2: true,
                v2Events: [
                  eventWithState('FINALIZED', assignmentId: previousAssignId),
                ],
                v2Preparations: [prep],
                legacyEvents: const [],
                orgEventSummaries: const {},
                organizationNames: const {
                  _orgId: 'College of Computer Studies',
                },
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
                offline: false,
                onRefresh: () async {},
                onGoToSync: () {},
                onViewAllEvents: () {},
                onOpenOrganization: (_) {},
                onOpenV2Event: (_) {},
                onOpenV2Preparation: (_, {autoResume = false}) {},
                onOpenLegacyEvent: (_) {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.textContaining('Ready offline'), findsNothing);
        expect(find.textContaining('waiting to upload'), findsWidgets);
      },
    );

    testWidgets(
      'R3-2 (Events): terminal event closes capture event-wide including preparations retained from previous assignments',
      (tester) async {
        // Saved preparation belongs to _assignId, while discovered FINALIZED event
        // has previousAssignId for the same _eventId.
        final prep = _samplePrep();

        await tester.pumpWidget(
          MaterialApp(
            theme: dashTheme(Brightness.light),
            home: Scaffold(
              body: DashEventsTab(
                supportsV2: true,
                v2Events: [
                  eventWithState('FINALIZED', assignmentId: previousAssignId),
                ],
                v2Preparations: [prep],
                v2Loading: false,
                v2LoadedOnce: true,
                v2Error: 'Offline',
                legacyEvents: const [],
                legacyBusy: false,
                legacyLoadedOnce: true,
                legacyError: null,
                organizationNames: const {
                  _orgId: 'College of Computer Studies',
                },
                selectedOrganizationId: null,
                onSelectOrganization: (_) {},
                lastUpdated: null,
                hasBlockingOnlinePending: false,
                scanStoreReady: true,
                scanStoreError: null,
                scanBusy: false,
                scanMessage: null,
                onRefresh: () async {},
                onGoToSync: () {},
                onOpenV2Event: (_) {},
                onOpenV2Preparation: (_, {autoResume = false}) {},
                onOpenLegacyEvent: (_) {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Ready offline'), findsNothing);
        expect(find.text('Continue scanning'), findsNothing);
        expect(
          find.textContaining('Events already saved for offline scanning'),
          findsNothing,
        );
        expect(find.text('Scanning closed'), findsOneWidget);
        expect(find.text('Check & upload'), findsOneWidget);
      },
    );

    testWidgets(
      'R3-3 (Uploads): stale preparation hides Scan action when terminal status is known while keeping upload recovery functional',
      (tester) async {
        final prep = _samplePrep();
        bool? openedAutoResume;

        await tester.pumpWidget(
          MaterialApp(
            theme: dashTheme(Brightness.light),
            home: Scaffold(
              body: DashSyncTab(
                scanGatewayAvailable: true,
                scanStoreReady: true,
                scanStoreError: null,
                scanBusy: false,
                scanMessage: null,
                supportsV2: true,
                v2Preparations: [prep],
                terminalEventIds: const {_eventId},
                installationUnresolved: 4,
                organizationNames: const {
                  _orgId: 'College of Computer Studies',
                },
                onOpenV2Preparation: (_, {autoResume = false}) {
                  openedAutoResume = autoResume;
                },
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
                onReloadLocalEvidence: () async {},
                onSelectStatusPreparation: (_) {},
                onPagePreparations: (_) {},
                onCheckPreparationStatus: () {},
                onCompleteSelectedPreparation: () {},
                onPageOfflineRecords: (_) {},
                onRetryOnlineScan: (_) {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Ready offline'), findsNothing);
        expect(find.text('Scan'), findsNothing);
        expect(find.text('Retry uploads'), findsOneWidget);

        await tester.tap(find.text('Retry uploads'));
        await tester.pumpAndSettle();
        expect(openedAutoResume, isFalse);
      },
    );

    test('R3-4 (Capture fence): terminal discovery fences preparations across previous assignments, rejects resume, and preserves queued evidence', () async {
      final dir = await Directory.systemTemp.createTemp('hnu-r3-fence-');
      addTearDown(() => dir.delete(recursive: true));
      final store = await SecureAttendanceStore.open(
        databasePath: path.join(dir.path, 'encrypted.db'),
        legacyDatabasePath: path.join(dir.path, 'legacy.db'),
        staffUserId: _staffA,
        keyStore: _MemorySecrets(),
      );
      addTearDown(store.close);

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
      final obs = V2Observation(
        elapsedMs: 1000,
        boot: 'boot-1',
        wallAt: '2026-12-25T23:00:00Z',
      );
      final request = store.reserveV2Request(scope, obs);
      final receipt = <String, dynamic>{
        'policy_version': 2,
        'preparation_id': _prepId,
        'request_id': request.id,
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
      final prep = V2Preparation.parse(receipt, scope, _staffA, request.id);
      store.saveV2Preparation(request, prep, V2Anchor(obs, obs, 'original'));
      store.createV2Claim(
        preparationId: _prepId,
        checkpointId: _cpId,
        studentId: closedAlpha ? '2024-00111' : '00000123456',
        qr: obs,
        confirmation: obs,
      );

      final controller = OfflineV2Controller(
        store: store,
        currentStaffId: () => _staffA,
        accountEpoch: () => 1,
        liveSession: () async =>
            const StaffScanSession(staffUserId: _staffA, accessToken: 'token'),
        foreground: () => true,
        rpc: (_, _, _) async => throw UnimplementedError(),
        clock: () async => obs,
      );
      controller.selectSaved(_prepId);
      expect(controller.canResume, isTrue);

      // Terminal SYNCING arrives on a DIFFERENT assignmentId for the SAME eventId.
      controller.observeAssignment(
        eventWithState('SYNCING', assignmentId: previousAssignId),
      );

      // Capture is permanently fenced, resume is rejected, queued evidence is preserved.
      expect(store.readV2Preparation(_prepId).canCapture, isFalse);
      expect(controller.canResume, isFalse);
      expect(() => controller.resume(), throwsStateError);
      expect(store.v2Counts(_prepId).queued, 1);
    });
  });

  group('WP-R1-06-R3 Remediation: fail-closed terminal fence on SQLCipher write failure', () {
    const otherEventId = '30000000-0000-4000-8000-000000000099';
    const otherAssignId = '40000000-0000-4000-8000-000000000088';
    const otherPrepId = '50000000-0000-4000-8000-000000000099';

    V2AssignedEvent terminalEvent(String state) => V2AssignedEvent.parse({
      'event_id': _eventId,
      'organization_id': _orgId,
      'assignment_id': _assignId,
      'staff_user_id': _staffA,
      'title': 'CCS General Assembly 2026',
      'starts_at': '2026-12-26T00:00:00Z',
      'ends_at': '2026-12-26T09:00:00Z',
      'state': state,
      'roster_frozen_at': '2026-12-25T21:00:00Z',
      'opened_at': '2026-12-25T22:00:00Z',
      'can_prepare': false,
      'preparation_exists': true,
    }, _staffA);

    void execSqlCipher(String dbPath, String key, String sql) {
      final db = sqlite3.open(dbPath);
      try {
        db.execute("PRAGMA key = \"x'$key'\";");
        db.execute(sql);
      } finally {
        db.close();
      }
    }

    Future<void> seedV2Preparation({
      required String dbPath,
      required String legacyPath,
      required _MemorySecrets secrets,
      required String staffId,
      required String eventId,
      required String assignmentId,
      required String preparationId,
      bool addQueuedClaim = true,
    }) async {
      final store = await SecureAttendanceStore.open(
        databasePath: dbPath,
        legacyDatabasePath: legacyPath,
        staffUserId: staffId,
        keyStore: secrets,
      );
      try {
        final cp = OfflineCheckpoint(
          _cpId,
          'Morning Entry',
          'IN',
          DateTime.utc(2026, 12, 26, 0, 0),
          DateTime.utc(2026, 12, 26, 2, 0),
        );
        final scope = V2Scope(
          eventId: eventId,
          assignmentId: assignmentId,
          organizationId: _orgId,
          checkpoints: [cp],
        );
        final obs = V2Observation(
          elapsedMs: 1000,
          boot: 'boot-1',
          wallAt: '2026-12-25T23:00:00Z',
        );
        final request = store.reserveV2Request(scope, obs);
        final receipt = <String, dynamic>{
          'policy_version': 2,
          'preparation_id': preparationId,
          'request_id': request.id,
          'event_id': eventId,
          'organization_id': _orgId,
          'assignment_id': assignmentId,
          'staff_user_id': staffId,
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
        final prep = V2Preparation.parse(receipt, scope, staffId, request.id);
        store.saveV2Preparation(request, prep, V2Anchor(obs, obs, 'original'));
        if (addQueuedClaim) {
          store.createV2Claim(
            preparationId: preparationId,
            checkpointId: _cpId,
            studentId: closedAlpha ? '2024-00111' : '00000123456',
            qr: obs,
            confirmation: obs,
          );
        }
      } finally {
        await store.close();
      }
    }

    test('fault-injected SQLCipher fence write failure blocks manual resume & capture, preserves evidence, allows upload recovery, isolates other preparations/accounts, and reconciles once writes succeed', () async {
      final dir = Directory.systemTemp.createTempSync('hnu-r3-fault-');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final dbPath = path.join(dir.path, 'encrypted.db');
      final legacyPath = path.join(dir.path, 'legacy.db');
      final secrets = _MemorySecrets();
      final uploadedCaptureIds = <String>[];

      // Seed Staff A (event 1 + unrelated event 2) and Staff B (event 1).
      await seedV2Preparation(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        staffId: _staffA,
        eventId: _eventId,
        assignmentId: _assignId,
        preparationId: _prepId,
      );
      await seedV2Preparation(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        staffId: _staffA,
        eventId: otherEventId,
        assignmentId: otherAssignId,
        preparationId: otherPrepId,
        addQueuedClaim: false,
      );
      await seedV2Preparation(
        dbPath: dbPath,
        legacyPath: legacyPath,
        secrets: secrets,
        staffId: _staffB,
        eventId: _eventId,
        assignmentId: otherAssignId,
        preparationId: '50000000-0000-4000-8000-0000000000bb',
        addQueuedClaim: false,
      );

      final dbKey = (await secrets.read(
        SecureAttendanceStore.encryptionKeyName,
      ))!;

      // Inject real SQLCipher write failure whenever capture_closed = 1 is written.
      execSqlCipher(dbPath, dbKey, '''
            CREATE TRIGGER fail_fence_write
            BEFORE UPDATE OF capture_closed ON offline_v2_preparations
            WHEN NEW.capture_closed = 1
            BEGIN
              SELECT RAISE(ABORT, 'injected_fence_write_failure');
            END;
            ''');

      String? activeAccount = _staffA;
      final scanGateway = SupabaseStaffScanGateway.test(
        currentStaffId: () => activeAccount,
        currentSession: () async => activeAccount == null
            ? null
            : StaffScanSession(
                staffUserId: activeAccount,
                accessToken: 'token-$activeAccount',
              ),
        ingest: (_, _) async => throw UnimplementedError(),
        openStore: (staffId) => SecureAttendanceStore.open(
          databasePath: dbPath,
          legacyDatabasePath: legacyPath,
          staffUserId: staffId,
          keyStore: secrets,
        ),
        rosterClock: () async => V2Observation(
          elapsedMs: 2000,
          boot: 'boot-1',
          wallAt: '2026-12-26T00:10:00Z',
        ),
        v2Rpc: (operation, parameters, token) async {
          if (operation == V2Rpc.status) {
            return {
              'policy_version': 2,
              'preparation_id': parameters['p_preparation_id'],
              'event_state': 'SYNCING',
              'sync_deadline': '2026-12-27T02:00:00Z',
              'sealed': false,
              'uploaded_count': uploadedCaptureIds.length,
              'disposition': null,
            };
          }
          if (operation == V2Rpc.submit) {
            final captureId = parameters['p_capture_id'] as String;
            uploadedCaptureIds.add(captureId);
            return {
              'policy_version': 2,
              'capture_id': captureId,
              'preparation_id': parameters['p_preparation_id'],
              'received_at': '2026-12-26T10:00:00Z',
              'status': 'submitted',
              'replayed': false,
            };
          }
          throw UnimplementedError();
        },
      );
      addTearDown(scanGateway.close);

      await scanGateway.openForAccount(_staffA);

      // 1. Terminal discovery occurs while SQLCipher fence write fails.
      final persisted = scanGateway.observeV2Discovery([
        terminalEvent('SYNCING'),
      ]);
      expect(persisted, isFalse);
      expect(scanGateway.fencedV2EventsForCurrentAccount(), contains(_eventId));

      // Persisted SQLCipher row is still capture_closed = 0 (proving fault was hit).
      final prepsBefore = scanGateway.readV2Preparations();
      final prepSummary = prepsBefore.singleWhere(
        (p) => p.saved.preparation.id == _prepId,
      );
      expect(prepSummary.saved.canCapture, isTrue);
      expect(prepSummary.counts.queued, 1);

      // 2. Open workspace controller: manual resume & direct capture MUST reject.
      final controller = scanGateway.openV2Workspace(() => true);
      controller.selectSaved(_prepId);
      expect(controller.collecting, isFalse);
      expect(controller.canResume, isFalse);
      expect(() => controller.resume(), throwsStateError);
      expect(() => controller.selectCheckpoint(_cpId), throwsStateError);
      await expectLater(
        controller.observeQr(closedAlpha ? '2024-00222' : 'SYNTHETIC-9988'),
        throwsStateError,
      );

      // No new queued evidence created; previously queued evidence remains intact.
      expect(controller.counts!.queued, 1);

      // 3. Unrelated non-terminal preparation for Staff A remains unaffected.
      controller.selectSaved(otherPrepId);
      expect(controller.canResume, isTrue);

      // 4. Upload recovery remains functional even while capture_closed write is faulted!
      controller.selectSaved(_prepId);
      await controller.sync(recoveryOnly: false);
      expect(uploadedCaptureIds, hasLength(1));
      expect(controller.counts!.queued, 0);
      expect(controller.counts!.submitted, 1);

      scanGateway.releaseV2Workspace(controller);

      // 5. Account isolation & honest process-restart behavior while fault was active:
      // Closing gateway (account switch / restart) clears in-memory fence; Staff B is isolated.
      activeAccount = _staffB;
      await scanGateway.openForAccount(_staffB);
      expect(scanGateway.fencedV2EventsForCurrentAccount(), isEmpty);
      final controllerB = scanGateway.openV2Workspace(() => true);
      controllerB.selectSaved('50000000-0000-4000-8000-0000000000bb');
      expect(controllerB.canResume, isTrue);
      scanGateway.releaseV2Workspace(controllerB);

      // Simulated process restart for Staff A while durable write had NOT succeeded:
      // Without durable persistence, SQLCipher still has capture_closed = 0.
      activeAccount = _staffA;
      await scanGateway.openForAccount(_staffA);
      expect(
        scanGateway
            .readV2Preparations()
            .singleWhere((p) => p.saved.preparation.id == _prepId)
            .saved
            .canCapture,
        isTrue,
      );

      // 6. Remove fault trigger -> subsequent terminal discovery persists durable fence
      // and survives a full close + reopen (process restart).
      await scanGateway.close();
      execSqlCipher(dbPath, dbKey, 'DROP TRIGGER fail_fence_write;');
      await scanGateway.openForAccount(_staffA);
      final persistedAfterFix = scanGateway.observeV2Discovery([
        terminalEvent('FINALIZED'),
      ]);
      expect(persistedAfterFix, isTrue);
      expect(
        scanGateway
            .readV2Preparations()
            .singleWhere((p) => p.saved.preparation.id == _prepId)
            .saved
            .canCapture,
        isFalse,
      );

      // Full close + reopen (process restart) retains durable capture_closed = 1.
      await scanGateway.close();
      await scanGateway.openForAccount(_staffA);
      expect(
        scanGateway
            .readV2Preparations()
            .singleWhere((p) => p.saved.preparation.id == _prepId)
            .saved
            .canCapture,
        isFalse,
      );
      final restartedController = scanGateway.openV2Workspace(() => true);
      restartedController.selectSaved(_prepId);
      expect(restartedController.canResume, isFalse);
      expect(() => restartedController.resume(), throwsStateError);
      scanGateway.releaseV2Workspace(restartedController);
    });

    testWidgets(
      'EntryV2Workspace rejects automatic resume and hides manual resume when in-memory terminal fence is active after SQLCipher write failure',
      (tester) async {
        final dir = Directory.systemTemp.createTempSync('hnu-r3-ui-fault-');
        addTearDown(() {
          if (dir.existsSync()) dir.deleteSync(recursive: true);
        });
        final dbPath = path.join(dir.path, 'encrypted.db');
        final legacyPath = path.join(dir.path, 'legacy.db');
        final secrets = _MemorySecrets();

        late final String dbKey;
        late final SupabaseStaffScanGateway scanGateway;
        await tester.runAsync(() async {
          await seedV2Preparation(
            dbPath: dbPath,
            legacyPath: legacyPath,
            secrets: secrets,
            staffId: _staffA,
            eventId: _eventId,
            assignmentId: _assignId,
            preparationId: _prepId,
          );
          dbKey = (await secrets.read(
            SecureAttendanceStore.encryptionKeyName,
          ))!;
          execSqlCipher(dbPath, dbKey, '''
              CREATE TRIGGER fail_fence_write_ui
              BEFORE UPDATE OF capture_closed ON offline_v2_preparations
              WHEN NEW.capture_closed = 1
              BEGIN
                SELECT RAISE(ABORT, 'injected_fence_write_failure');
              END;
              ''');
          scanGateway = SupabaseStaffScanGateway.test(
            currentStaffId: () => _staffA,
            currentSession: () async => const StaffScanSession(
              staffUserId: _staffA,
              accessToken: 'token',
            ),
            ingest: (_, _) async => throw UnimplementedError(),
            openStore: (staffId) => SecureAttendanceStore.open(
              databasePath: dbPath,
              legacyDatabasePath: legacyPath,
              staffUserId: staffId,
              keyStore: secrets,
            ),
            rosterClock: () async => V2Observation(
              elapsedMs: 2000,
              boot: 'boot-1',
              wallAt: '2026-12-26T00:10:00Z',
            ),
            v2Rpc: (_, _, _) async => const [],
          );
          await scanGateway.openForAccount(_staffA);
        });

        expect(
          scanGateway.observeV2Discovery([terminalEvent('SYNCING')]),
          isFalse,
        );
        final controller = scanGateway.openV2Workspace(() => true);
        final discovery = V2Discovery(
          owner: _staffA,
          available: () => true,
          session: () async => const StaffScanSession(
            staffUserId: _staffA,
            accessToken: 'token',
          ),
          rpc: (_, _, _) async => const [],
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: dashTheme(Brightness.light),
            home: EntryV2Workspace(
              controller: controller,
              discovery: discovery,
              accountChanges: const Stream.empty(),
              initialPreparationId: _prepId,
              autoResumeCapture: true,
              focusedMode: true,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(controller.collecting, isFalse);
        expect(controller.canResume, isFalse);
        expect(find.text('Continue scanning'), findsNothing);
        expect(find.text('Scanning closed'), findsOneWidget);
        expect(controller.counts!.queued, 1);

        await tester.pumpWidget(const SizedBox.shrink());
        scanGateway.releaseV2Workspace(controller);
        await tester.runAsync(() => scanGateway.close());
      },
    );
  });
}

class _RaceIdentityGateway implements StaffGateway, AccountIdentityGateway {
  _RaceIdentityGateway({
    required String initialAccount,
    required this.authStream,
    required this.identities,
    required this.orgNamesByAccount,
    this.identityGates = const {},
  }) : currentAccount = initialAccount;

  String? currentAccount;
  final Stream<String?> authStream;
  final Map<String, AccountIdentity> identities;
  final Map<String, Map<String, String>> orgNamesByAccount;
  final Map<String, Completer<void>> identityGates;

  @override
  String? get account => currentAccount;
  @override
  Stream<String?> get authChanges => authStream;
  @override
  Future<void> signIn() async {}
  @override
  Future<void> signOut() async {}
  @override
  Future<List<StaffEvent>> events() async => const [];
  @override
  Future<List<Checkpoint>> checkpoints(String eventId) async => const [];

  @override
  Future<AccountIdentity> accountIdentity(
    String owner,
    bool Function() current,
  ) async {
    await identityGates[owner]?.future;
    final base = identities[owner]!;
    return _FakeAccountIdentity(base, orgNamesByAccount[owner] ?? const {});
  }
}

class _FakeAccountIdentity implements AccountIdentity {
  const _FakeAccountIdentity(this._base, this.organizationNames);

  final AccountIdentity _base;
  @override
  final Map<String, String> organizationNames;

  @override
  String get email => _base.email;
  @override
  String? get studentName => _base.studentName;
  @override
  List<({String organizationId, String role})> get affiliations =>
      _base.affiliations;
}

class _DelayedOrgCacheScanGateway
    implements StaffScanGateway, OrganizationNameCacheGateway {
  _DelayedOrgCacheScanGateway({
    required this.openGates,
    required this.savedByAccount,
    this.readRecentGates = const {},
  });

  final Map<String, Completer<void>> openGates;
  final Map<String, Completer<void>> readRecentGates;
  final Map<String, Map<String, String>> savedByAccount;
  String? _openAccount;

  @override
  Future<void> openForAccount(String staffUserId) async {
    await openGates[staffUserId]?.future;
    _openAccount = staffUserId;
  }

  @override
  Future<void> close() async {
    _openAccount = null;
  }

  @override
  Future<List<ScanRecord>> readRecent() async {
    final id = _openAccount;
    if (id != null) {
      await readRecentGates[id]?.future;
    }
    return const [];
  }

  @override
  Future<bool> hasUnresolvedRecords() async => false;

  @override
  Future<ScanAttemptResult> capture({
    required String eventId,
    required String checkpointId,
    required String studentId,
  }) => throw UnimplementedError();

  @override
  Future<ScanAttemptResult> retry(String scanId) => throw UnimplementedError();

  @override
  Map<String, String> readOrganizationNames() {
    final id = _openAccount;
    if (id == null) return const {};
    return Map.unmodifiable(savedByAccount[id] ?? const {});
  }

  @override
  void saveOrganizationNames(Map<String, String> names) {
    final id = _openAccount;
    if (id == null) return;
    savedByAccount[id] = {...?savedByAccount[id], ...names};
  }
}

class _SimpleStaffGateway implements StaffGateway {
  _SimpleStaffGateway(this.account);

  @override
  final String? account;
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
}

class _SettingsRecoveryOfflineGateway
    implements StaffScanGateway, OfflineScanGateway {
  _SettingsRecoveryOfflineGateway(this.preparation);

  final OfflinePreparation preparation;
  final capturedStudentIds = <String>[];
  bool _captureReady = false;

  @override
  Future<void> openForAccount(String staffUserId) async {}
  @override
  Future<void> close() async {}
  @override
  Future<List<ScanRecord>> readRecent() async => const [];
  @override
  Future<bool> hasUnresolvedRecords() async => false;
  @override
  Future<ScanAttemptResult> capture({
    required String eventId,
    required String checkpointId,
    required String studentId,
  }) => throw UnimplementedError();
  @override
  Future<ScanAttemptResult> retry(String scanId) => throw UnimplementedError();

  @override
  OfflinePreparation? get activePreparation => preparation;
  @override
  void invalidateOffline() => _captureReady = false;
  @override
  void suspendOffline() => _captureReady = false;
  @override
  Future<bool> resumeOffline(
    String preparationId,
    bool Function() shouldContinue,
  ) async {
    _captureReady = true;
    return true;
  }

  @override
  bool canCaptureOffline(String preparationId, String checkpointId) =>
      _captureReady && preparationId == preparation.id;

  @override
  OfflineClaim captureOffline({
    required String preparationId,
    required String checkpointId,
    required String studentId,
  }) {
    capturedStudentIds.add(studentId);
    return OfflineClaim(
      id: '88888888-0000-4000-8000-000000000099',
      preparationId: preparationId,
      eventId: preparation.eventId,
      checkpointId: checkpointId,
      studentId: studentId,
      staffId: preparation.staffId,
      claimedAt: DateTime.utc(2026, 12, 26, 1, 0),
      status: OfflineClaimStatus.queued,
      receivedAt: null,
      replayed: null,
    );
  }

  @override
  Future<String> prepareOffline({
    required String eventId,
    required String assignmentId,
    required String title,
    required DateTime starts,
    required DateTime ends,
    required DateTime cutoff,
    required List<OfflineCheckpoint> checkpoints,
  }) async => '';

  @override
  OfflineQueueCounts offlineCounts() =>
      OfflineQueueCounts(capturedStudentIds.length, 0, 0);
  @override
  List<OfflineSyncGroup> offlineSyncGroups() => const [];
  @override
  List<OfflineClaim> recentOffline({int offset = 0}) => const [];
  @override
  List<OfflinePreparationSummary> preparations({int offset = 0}) => const [];
  @override
  Future<OfflinePreparationStatus> preparationStatus(
    String preparationId,
    bool Function() shouldContinue,
  ) => throw UnimplementedError();
  @override
  Future<String> completePreparation(
    String preparationId,
    int count,
    bool Function() shouldContinue,
  ) async => '';
  @override
  Future<String> syncOffline(
    void Function(OfflineQueueCounts) onProgress, {
    required String preparationId,
    required bool Function() shouldContinue,
  }) async => '';
}
