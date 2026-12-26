import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hnu_dash_mobile/main.dart'
    show startupConfigurationErrorMessage;
import 'package:hnu_dash_mobile/offline_capture.dart';
import 'package:hnu_dash_mobile/offline_v2.dart';
import 'package:hnu_dash_mobile/offline_v2_gateway.dart';
import 'package:hnu_dash_mobile/scan_ingestion.dart';
import 'package:hnu_dash_mobile/secure_attendance_store.dart';
import 'package:hnu_dash_mobile/secure_supabase_storage.dart';
import 'package:hnu_dash_mobile/secure_value_store.dart';
import 'package:path/path.dart' as path;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class _ControllableSecureValueStore implements SecureValueStore {
  final values = <String, String>{};
  final readFailureKeys = <String, Object>{};
  final writeFailureKeys = <String, Object>{};
  Object? globalReadError;
  Object? globalWriteError;
  int writeCount = 0;
  int deleteCount = 0;

  @override
  Future<String?> read(String key) async {
    if (globalReadError != null) throw globalReadError!;
    final keyError = readFailureKeys[key];
    if (keyError != null) throw keyError;
    return values[key];
  }

  @override
  Future<void> write(String key, String value) async {
    writeCount++;
    if (globalWriteError != null) throw globalWriteError!;
    final keyError = writeFailureKeys[key];
    if (keyError != null) throw keyError;
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    deleteCount++;
    values.remove(key);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const staffA = '00000000-0000-4000-8000-00000000000a';
  const orgA = '00000000-0000-4000-8000-00000000000f';
  const eventA = '10000000-0000-4000-8000-000000000001';
  const assignmentA = '20000000-0000-4000-8000-000000000001';
  const checkpointA = '30000000-0000-4000-8000-000000000001';
  const prepA = '40000000-0000-4000-8000-000000000001';

  group('A. Non-destructive secure-storage configuration', () {
    const channel = MethodChannel(
      'plugins.it_nomads.com/flutter_secure_storage',
    );
    final recordedCalls = <MethodCall>[];

    setUp(() {
      recordedCalls.clear();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            recordedCalls.add(call);
            if (call.method == 'read') {
              final key = (call.arguments as Map)['key'] as String?;
              if (key == 'throw-keystore-error') {
                throw PlatformException(
                  code: 'Exception encountered',
                  message: 'Simulated Keystore failure',
                );
              }
              return 'mock-value';
            }
            return null;
          });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test('default AndroidOptions disable resetOnError and auto-migration '
        'while preserving existing algorithms and namespace', () {
      final store = FlutterSecureValueStore();
      final options = store.androidOptions.toMap();

      expect(options['resetOnError'], 'false');
      expect(options['migrateOnAlgorithmChange'], 'false');
      expect(options['migrateWithBackup'], 'false');
      expect(
        options['keyCipherAlgorithm'],
        'RSA_ECB_OAEPwithSHA_256andMGF1Padding',
      );
      expect(options['storageCipherAlgorithm'], 'AES_GCM_NoPadding');
      expect(options['storageNamespace'], '');
      expect(options['preferencesKeyPrefix'], '');
      expect(options['enforceBiometrics'], 'false');
      expect(options['requireBiometricsPerOperation'], 'false');
    });

    test('MethodChannel transmits non-destructive AndroidOptions on read, '
        'write, and delete', () async {
      final store = FlutterSecureValueStore();
      expect(await store.read('sample-key'), 'mock-value');
      await store.write('sample-key', 'value-1');
      await store.delete('sample-key');

      expect(recordedCalls.map((c) => c.method), ['read', 'write', 'delete']);
      for (final call in recordedCalls) {
        final args = Map<String, Object?>.from(call.arguments as Map);
        final options = Map<String, Object?>.from(args['options'] as Map);
        expect(options['resetOnError'], 'false');
        expect(options['migrateOnAlgorithmChange'], 'false');
        expect(options['migrateWithBackup'], 'false');
        expect(
          options['keyCipherAlgorithm'],
          'RSA_ECB_OAEPwithSHA_256andMGF1Padding',
        );
        expect(options['storageCipherAlgorithm'], 'AES_GCM_NoPadding');
        expect(options['storageNamespace'], '');
        expect(options['preferencesKeyPrefix'], '');
      }
    });

    test(
      'PlatformException propagates without returning null or deleting',
      () async {
        final store = FlutterSecureValueStore();
        await expectLater(
          store.read('throw-keystore-error'),
          throwsA(isA<PlatformException>()),
        );
        expect(recordedCalls.map((c) => c.method), ['read']);
      },
    );
  });

  group('B. SQLCipher key and evidence preservation', () {
    late Directory directory;
    late String databasePath;
    late String legacyPath;
    late _ControllableSecureValueStore secrets;

    Future<SecureAttendanceStore> openStore({
      String staffId = staffA,
      SecureValueStore? keyStore,
    }) => SecureAttendanceStore.open(
      databasePath: databasePath,
      legacyDatabasePath: legacyPath,
      staffUserId: staffId,
      keyStore: keyStore ?? secrets,
    );

    setUp(() async {
      directory = await Directory.systemTemp.createTemp('hnu-preserve-');
      databasePath = path.join(directory.path, 'encrypted.db');
      legacyPath = path.join(directory.path, 'hnu_dash_scans.db');
      secrets = _ControllableSecureValueStore();
    });

    tearDown(() async {
      if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
    });

    test('PlatformException during key retrieval fails closed as temporary '
        'unavailability and preserves evidence for later recovery', () async {
      final initial = await openStore();
      final pending = await initial.createPending(
        eventId: eventA,
        checkpointId: checkpointA,
        studentId: 'SYNTHETIC-00101',
      );
      await initial.close();

      final originalKey =
          secrets.values[SecureAttendanceStore.encryptionKeyName];
      final originalBytes = await File(databasePath).readAsBytes();
      final writesBefore = secrets.writeCount;
      final deletesBefore = secrets.deleteCount;

      secrets.globalReadError = PlatformException(
        code: 'Exception encountered',
        message: 'AndroidKeyStore temporarily unavailable',
      );

      await expectLater(
        openStore(),
        throwsA(
          isA<EncryptedStoreException>()
              .having(
                (e) => e.kind,
                'kind',
                EncryptedStoreFailureKind.secureStorageUnavailable,
              )
              .having((e) => e.isTemporary, 'isTemporary', isTrue)
              .having(
                (e) => e.userMessage,
                'userMessage',
                allOf(
                  contains('temporarily unavailable'),
                  contains('contact your coordinator'),
                  contains('without clearing app storage'),
                ),
              ),
        ),
      );

      expect(secrets.writeCount, writesBefore);
      expect(secrets.deleteCount, deletesBefore);
      expect(
        secrets.values[SecureAttendanceStore.encryptionKeyName],
        originalKey,
      );
      expect(await File(databasePath).readAsBytes(), originalBytes);

      // Recovery once Keystore becomes available again.
      secrets.globalReadError = null;
      final recovered = await openStore();
      try {
        final rows = await recovered.readPending();
        expect(rows, hasLength(1));
        expect(rows.single.scanId, pending.scanId);
        expect(rows.single.studentId, 'SYNTHETIC-00101');
      } finally {
        await recovered.close();
      }
    });

    test('missing key with existing encrypted database fails closed without '
        'generating a replacement key or deleting the database', () async {
      final initial = await openStore();
      await initial.createPending(
        eventId: eventA,
        checkpointId: checkpointA,
        studentId: 'SYNTHETIC-00102',
      );
      await initial.close();

      final originalBytes = await File(databasePath).readAsBytes();
      final emptySecrets = _ControllableSecureValueStore();

      await expectLater(
        openStore(keyStore: emptySecrets),
        throwsA(
          isA<EncryptedStoreException>()
              .having(
                (e) => e.kind,
                'kind',
                EncryptedStoreFailureKind.existingDatabaseMissingKey,
              )
              .having((e) => e.isTemporary, 'isTemporary', isFalse),
        ),
      );

      expect(emptySecrets.writeCount, 0);
      expect(emptySecrets.deleteCount, 0);
      expect(emptySecrets.values, isEmpty);
      expect(await File(databasePath).readAsBytes(), originalBytes);
    });

    for (final suffix in ['-journal', '-wal', '-shm']) {
      test('encrypted database sidecar ($suffix) without main database fails '
          'closed and preserves sidecar without generating a key', () async {
        final sidecar = File('$databasePath$suffix');
        await sidecar.writeAsBytes([1, 2, 3, 4]);

        await expectLater(
          openStore(),
          throwsA(
            isA<EncryptedStoreException>()
                .having(
                  (e) => e.kind,
                  'kind',
                  EncryptedStoreFailureKind.existingSidecarWithoutDatabase,
                )
                .having((e) => e.isTemporary, 'isTemporary', isFalse),
          ),
        );

        expect(secrets.writeCount, 0);
        expect(secrets.deleteCount, 0);
        expect(await sidecar.exists(), isTrue);
        expect(await sidecar.readAsBytes(), [1, 2, 3, 4]);
        expect(await File(databasePath).exists(), isFalse);
      });
    }

    test('malformed encryption key (including plugin reset banner string) '
        'fails closed without modifying key or database', () async {
      final initial = await openStore();
      await initial.createPending(
        eventId: eventA,
        checkpointId: checkpointA,
        studentId: 'SYNTHETIC-00103',
      );
      await initial.close();

      final originalBytes = await File(databasePath).readAsBytes();
      for (final badKey in ['Data has been reset', 'short', 'Z' * 64]) {
        final badSecrets = _ControllableSecureValueStore()
          ..values[SecureAttendanceStore.encryptionKeyName] = badKey;
        await expectLater(
          openStore(keyStore: badSecrets),
          throwsA(
            isA<EncryptedStoreException>().having(
              (e) => e.kind,
              'kind',
              EncryptedStoreFailureKind.malformedKey,
            ),
          ),
        );
        expect(badSecrets.writeCount, 0);
        expect(badSecrets.deleteCount, 0);
        expect(
          badSecrets.values[SecureAttendanceStore.encryptionKeyName],
          badKey,
        );
        expect(await File(databasePath).readAsBytes(), originalBytes);
      }
    });

    test('wrong 64-hex key throws databaseAuthenticationFailed without '
        'altering key or database file', () async {
      final initial = await openStore();
      await initial.createPending(
        eventId: eventA,
        checkpointId: checkpointA,
        studentId: 'SYNTHETIC-00104',
      );
      await initial.close();

      final originalBytes = await File(databasePath).readAsBytes();
      final wrongKey = 'f' * 64;
      final wrongSecrets = _ControllableSecureValueStore()
        ..values[SecureAttendanceStore.encryptionKeyName] = wrongKey;

      await expectLater(
        openStore(keyStore: wrongSecrets),
        throwsA(
          isA<EncryptedStoreException>().having(
            (e) => e.kind,
            'kind',
            EncryptedStoreFailureKind.databaseAuthenticationFailed,
          ),
        ),
      );

      expect(wrongSecrets.writeCount, 0);
      expect(wrongSecrets.deleteCount, 0);
      expect(
        wrongSecrets.values[SecureAttendanceStore.encryptionKeyName],
        wrongKey,
      );
      expect(await File(databasePath).readAsBytes(), originalBytes);
    });

    test('permanent or unknown secure-storage PlatformException is not '
        'classified as temporary, retains coordinator escalation, and '
        'preserves evidence', () async {
      final initial = await openStore();
      await initial.createPending(
        eventId: eventA,
        checkpointId: checkpointA,
        studentId: 'SYNTHETIC-00105',
      );
      await initial.close();

      final originalKey =
          secrets.values[SecureAttendanceStore.encryptionKeyName];
      final originalBytes = await File(databasePath).readAsBytes();

      for (final error in <Object>[
        PlatformException(
          code: 'Exception encountered',
          message: 'BadPaddingException: Key mismatch detected',
        ),
        PlatformException(
          code: 'Exception encountered',
          message: 'Unsupported algorithm configuration',
        ),
        PlatformException(
          code: 'Exception encountered',
          message: 'Unclassified storage error',
        ),
        StateError('Unexpected secure-storage failure'),
      ]) {
        secrets.globalReadError = error;
        await expectLater(
          openStore(),
          throwsA(
            isA<EncryptedStoreException>()
                .having(
                  (e) => e.kind,
                  'kind',
                  EncryptedStoreFailureKind.secureStorageUnavailable,
                )
                .having((e) => e.isTemporary, 'isTemporary', isFalse)
                .having(
                  (e) => e.userMessage,
                  'userMessage',
                  allOf(
                    isNot(contains('temporarily unavailable')),
                    contains('do not clear app storage'),
                    contains('contact your coordinator'),
                  ),
                ),
          ),
        );
      }

      expect(
        secrets.values[SecureAttendanceStore.encryptionKeyName],
        originalKey,
      );
      expect(await File(databasePath).readAsBytes(), originalBytes);
    });

    test('initial key write failure and mismatched key read-back fail closed '
        'with neutral guidance and coordinator escalation', () async {
      secrets.globalWriteError = PlatformException(
        code: 'Exception encountered',
        message: 'KeyStore write failed with InvalidKeyException',
      );

      await expectLater(
        openStore(),
        throwsA(
          isA<EncryptedStoreException>()
              .having(
                (e) => e.kind,
                'kind',
                EncryptedStoreFailureKind.secureStorageUnavailable,
              )
              .having((e) => e.isTemporary, 'isTemporary', isFalse)
              .having(
                (e) => e.userMessage,
                'userMessage',
                allOf(
                  isNot(contains('temporarily unavailable')),
                  contains('contact your coordinator'),
                ),
              ),
        ),
      );
      expect(await File(databasePath).exists(), isFalse);

      // Mismatched read-back triggers keyVerificationFailed.
      final mismatchStore = _MismatchedReadBackSecureValueStore();
      await expectLater(
        openStore(keyStore: mismatchStore),
        throwsA(
          isA<EncryptedStoreException>()
              .having(
                (e) => e.kind,
                'kind',
                EncryptedStoreFailureKind.keyVerificationFailed,
              )
              .having((e) => e.isTemporary, 'isTemporary', isFalse)
              .having(
                (e) => e.userMessage,
                'userMessage',
                allOf(
                  contains('contact your coordinator'),
                  contains('without clearing app storage'),
                ),
              ),
        ),
      );
      expect(await File(databasePath).exists(), isFalse);
    });
  });

  group('C. Reconciliation marker preservation', () {
    late Directory directory;
    late String databasePath;
    late String legacyPath;
    late _ControllableSecureValueStore dbSecrets;
    late _ControllableSecureValueStore markerSecrets;

    V2SavedPreparation saveOpenPreparation(SecureAttendanceStore store) {
      final cp = OfflineCheckpoint(
        checkpointA,
        'Gate A',
        'IN',
        DateTime.utc(2026, 12, 26, 0, 0),
        DateTime.utc(2026, 12, 26, 2, 0),
      );
      final scope = V2Scope(
        eventId: eventA,
        assignmentId: assignmentA,
        organizationId: orgA,
        checkpoints: [cp],
      );
      final obs = V2Observation(
        elapsedMs: 1000,
        boot: 'boot-1',
        wallAt: '2026-12-26T05:00:00Z',
      );
      final req = store.reserveV2Request(scope, obs);
      final receipt = <String, dynamic>{
        'policy_version': 2,
        'preparation_id': prepA,
        'request_id': req.id,
        'event_id': eventA,
        'organization_id': orgA,
        'assignment_id': assignmentA,
        'staff_user_id': staffA,
        'event_title': 'Synthetic Event',
        'prepared_event_state': 'OPEN',
        'event_starts_at': '2026-12-26T00:00:00Z',
        'event_ends_at': '2026-12-26T09:00:00Z',
        'issued_at': '2026-12-25T23:00:00Z',
        'assignment_assigned_at': '2026-12-25T20:00:00Z',
        'roster_frozen_at': '2026-12-25T21:00:00Z',
        'replayed': false,
        'checkpoints': [cp.toJson()],
      };
      final prep = V2Preparation.parse(receipt, scope, staffA, req.id);
      store.saveV2Preparation(
        req,
        prep,
        V2Anchor(obs, obs, 'original'),
        observedOpen: true,
      );
      return store.readV2Preparation(prepA);
    }

    SupabaseStaffScanGateway makeGateway() => SupabaseStaffScanGateway.test(
      currentStaffId: () => staffA,
      currentSession: () async =>
          const StaffScanSession(staffUserId: staffA, accessToken: 'token-a'),
      ingest: (_, _) async => throw UnimplementedError(),
      openStore: (userId) => SecureAttendanceStore.open(
        databasePath: databasePath,
        legacyDatabasePath: legacyPath,
        staffUserId: userId,
        keyStore: dbSecrets,
      ),
      secureValues: markerSecrets,
    );

    setUp(() async {
      directory = await Directory.systemTemp.createTemp('hnu-marker-');
      databasePath = path.join(directory.path, 'encrypted.db');
      legacyPath = path.join(directory.path, 'hnu_dash_scans.db');
      dbSecrets = _ControllableSecureValueStore();
      markerSecrets = _ControllableSecureValueStore();
    });

    tearDown(() async {
      if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
    });

    test('PlatformException on marker read retains account uncertainty, '
        'blocks capture, and never deletes or overwrites the marker', () async {
      final seedStore = await SecureAttendanceStore.open(
        databasePath: databasePath,
        legacyDatabasePath: legacyPath,
        staffUserId: staffA,
        keyStore: dbSecrets,
      );
      final saved = saveOpenPreparation(seedStore);
      await seedStore.close();

      final markerKey = V2CaptureFenceState.storageKeyFor(staffA);
      final persisted = (V2CaptureFenceState(
        staffA,
      )..confirmedTerminalEvents.add(eventA)).toJson();
      markerSecrets.values[markerKey] = persisted;
      markerSecrets.readFailureKeys[markerKey] = PlatformException(
        code: 'Exception encountered',
        message: 'Keystore read failed',
      );

      final gw1 = makeGateway();
      await gw1.openForAccount(staffA);
      expect(gw1.isCurrentAccountCaptureUncertain, isTrue);
      expect(gw1.isV2PreparationCapturePermitted(saved), isFalse);
      expect(markerSecrets.deleteCount, 0);
      expect(markerSecrets.writeCount, 0);
      expect(markerSecrets.values[markerKey], persisted);
      await gw1.close();

      // Reopen while still unavailable: still fail-closed.
      final gw2 = makeGateway();
      await gw2.openForAccount(staffA);
      expect(gw2.isCurrentAccountCaptureUncertain, isTrue);
      expect(gw2.isV2PreparationCapturePermitted(saved), isFalse);
      await gw2.close();

      // Once secure storage recovers, persisted terminal state is reconciled.
      markerSecrets.readFailureKeys.remove(markerKey);
      final gw3 = makeGateway();
      await gw3.openForAccount(staffA);
      final reloaded = gw3.readV2Preparations();
      expect(reloaded.single.saved.canCapture, isFalse);
      expect(
        gw3.isV2PreparationCapturePermitted(reloaded.single.saved),
        isFalse,
      );
      await gw3.close();
    });

    test(
      'corrupt or empty marker contents keep durable uncertainty fail-closed '
      'without deleting the stored value',
      () async {
        final seedStore = await SecureAttendanceStore.open(
          databasePath: databasePath,
          legacyDatabasePath: legacyPath,
          staffUserId: staffA,
          keyStore: dbSecrets,
        );
        final saved = saveOpenPreparation(seedStore);
        await seedStore.close();

        final markerKey = V2CaptureFenceState.storageKeyFor(staffA);
        for (final corrupt in ['', '{corrupt-json', 'Data has been reset']) {
          markerSecrets.values[markerKey] = corrupt;
          final writesBefore = markerSecrets.writeCount;
          final deletesBefore = markerSecrets.deleteCount;

          final gw = makeGateway();
          await gw.openForAccount(staffA);
          expect(gw.isCurrentAccountCaptureUncertain, isTrue);
          expect(gw.isV2PreparationCapturePermitted(saved), isFalse);
          expect(markerSecrets.writeCount, writesBefore);
          expect(markerSecrets.deleteCount, deletesBefore);
          expect(markerSecrets.values[markerKey], corrupt);
          await gw.close();
        }
      },
    );
  });

  group('D. Authentication and PKCE failure isolation', () {
    const url = 'https://hnu-test-project.supabase.co';
    const sessionJson = '{"currentSession":{"access_token":"synthetic-token"}}';

    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    test(
      'session read PlatformException never deletes SQLCipher key, '
      'reconciliation markers, or legacy session and recovers cleanly',
      () async {
        final sessionKey = projectSessionStorageKey(url);
        final legacy = SharedPreferencesLocalStorage(
          persistSessionKey: sessionKey,
        );
        await legacy.initialize();
        await legacy.persistSession(sessionJson);

        final markerKey = V2CaptureFenceState.storageKeyFor(staffA);
        final dbKey = 'a' * 64;
        final secure = _ControllableSecureValueStore()
          ..values[SecureAttendanceStore.encryptionKeyName] = dbKey
          ..values[markerKey] = '{"v":1}'
          ..readFailureKeys[sessionKey] = PlatformException(
            code: 'Exception encountered',
            message: 'Session entry unreadable',
          );

        final storage = SecureSessionStorage(values: secure, supabaseUrl: url);
        await expectLater(
          storage.initialize(),
          throwsA(isA<PlatformException>()),
        );

        // Unrelated attendance secrets and legacy session are completely untouched.
        expect(secure.deleteCount, 0);
        expect(secure.writeCount, 0);
        expect(secure.values[SecureAttendanceStore.encryptionKeyName], dbKey);
        expect(secure.values[markerKey], '{"v":1}');
        expect(await legacy.hasAccessToken(), isTrue);

        // Subsequent non-destructive recovery succeeds once storage recovers.
        secure.readFailureKeys.remove(sessionKey);
        await storage.initialize();
        expect(await storage.accessToken(), sessionJson);
        expect(secure.values[SecureAttendanceStore.encryptionKeyName], dbKey);
        expect(secure.values[markerKey], '{"v":1}');
      },
    );

    test('PKCE read PlatformException never deletes SQLCipher key, '
        'reconciliation markers, or legacy verifier and recovers cleanly', () async {
      final legacy = SharedPreferencesGotrueAsyncStorage();
      await legacy.setItem(
        key: SecurePkceStorage.legacyVerifierKey,
        value: 'synthetic-pkce-verifier',
      );

      final markerKey = V2CaptureFenceState.storageKeyFor(staffA);
      final pkceSecureKey =
          'hnu_dash_pkce_v1_${SecurePkceStorage.legacyVerifierKey}';
      final dbKey = 'b' * 64;
      final secure = _ControllableSecureValueStore()
        ..values[SecureAttendanceStore.encryptionKeyName] = dbKey
        ..values[markerKey] = '{"v":1}'
        ..readFailureKeys[pkceSecureKey] = PlatformException(
          code: 'Exception encountered',
          message: 'PKCE entry unreadable',
        );

      final storage = SecurePkceStorage(values: secure);
      await expectLater(
        storage.migrateLegacyVerifier(),
        throwsA(isA<PlatformException>()),
      );

      expect(secure.deleteCount, 0);
      expect(secure.writeCount, 0);
      expect(secure.values[SecureAttendanceStore.encryptionKeyName], dbKey);
      expect(secure.values[markerKey], '{"v":1}');
      expect(
        await legacy.getItem(key: SecurePkceStorage.legacyVerifierKey),
        'synthetic-pkce-verifier',
      );

      // Subsequent non-destructive recovery succeeds without disturbing DB key.
      secure.readFailureKeys.remove(pkceSecureKey);
      await storage.migrateLegacyVerifier();
      expect(
        await storage.getItem(key: SecurePkceStorage.legacyVerifierKey),
        'synthetic-pkce-verifier',
      );
      expect(secure.values[SecureAttendanceStore.encryptionKeyName], dbKey);
      expect(secure.values[markerKey], '{"v":1}');
    });

    test('startup guidance uses neutral wording with coordinator escalation '
        'for unclassified Supabase initialization failures and temporary '
        'wording only for recognized temporary storage errors', () {
      for (final error in <Object>[
        StateError('Supabase initialization failed'),
        PlatformException(
          code: 'Exception encountered',
          message: 'BadPaddingException: Key mismatch',
        ),
        PlatformException(
          code: 'Exception encountered',
          message: 'Unknown platform error',
        ),
      ]) {
        final message = startupConfigurationErrorMessage(error);
        expect(message.toLowerCase(), isNot(contains('temporarily')));
        expect(message.toLowerCase(), contains('do not clear app storage'));
        expect(message.toLowerCase(), contains('contact your coordinator'));
        expect(message.toLowerCase(), contains('preserved'));
      }

      final tempMessage = startupConfigurationErrorMessage(
        PlatformException(
          code: 'Exception encountered',
          message: 'AndroidKeyStore temporarily unavailable',
        ),
      );
      expect(tempMessage, contains('temporarily unavailable'));
      expect(tempMessage.toLowerCase(), contains('do not clear app storage'));
      expect(tempMessage.toLowerCase(), contains('contact your coordinator'));
    });
  });
}

class _MismatchedReadBackSecureValueStore implements SecureValueStore {
  String? _stored;

  @override
  Future<String?> read(String key) async => _stored == null ? null : '0' * 64;

  @override
  Future<void> write(String key, String value) async {
    _stored = value;
  }

  @override
  Future<void> delete(String key) async {
    _stored = null;
  }
}
