import 'dart:async';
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
import 'package:hnu_dash_mobile/ui/account_sheet.dart';
import 'package:hnu_dash_mobile/ui/dash_components.dart';
import 'package:hnu_dash_mobile/ui/dash_drawer.dart';
import 'package:hnu_dash_mobile/ui/events_tab.dart';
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
                onReloadLocalEvidence: () {},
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
}

class _RaceIdentityGateway implements StaffGateway, AccountIdentityGateway {
  _RaceIdentityGateway({
    required String initialAccount,
    required this.authStream,
    required this.identities,
    required this.orgNamesByAccount,
  }) : currentAccount = initialAccount;

  String? currentAccount;
  final Stream<String?> authStream;
  final Map<String, AccountIdentity> identities;
  final Map<String, Map<String, String>> orgNamesByAccount;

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
  });

  final Map<String, Completer<void>> openGates;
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
