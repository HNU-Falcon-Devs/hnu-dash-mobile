import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

abstract interface class SecureValueStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

class FlutterSecureValueStore implements SecureValueStore {
  /// Non-destructive Android secure-storage configuration.
  ///
  /// Preserves the existing Android Keystore RSA-OAEP alias, AES-GCM storage
  /// cipher, SharedPreferences file, and key prefix while disabling silent
  /// error-driven deletion (`resetOnError: false`) and automatic algorithm
  /// migration (`migrateOnAlgorithmChange: false`).
  static const AndroidOptions defaultAndroidOptions = AndroidOptions(
    resetOnError: false,
    migrateOnAlgorithmChange: false,
    migrateWithBackup: false,
    keyCipherAlgorithm:
        KeyCipherAlgorithm.RSA_ECB_OAEPwithSHA_256andMGF1Padding,
    storageCipherAlgorithm: StorageCipherAlgorithm.AES_GCM_NoPadding,
  );

  FlutterSecureValueStore([FlutterSecureStorage? storage])
    : _storage =
          storage ??
          const FlutterSecureStorage(aOptions: defaultAndroidOptions);

  final FlutterSecureStorage _storage;

  @visibleForTesting
  AndroidOptions get androidOptions => _storage.aOptions;

  @override
  Future<String?> read(String key) => _storage.read(key: key);

  @override
  Future<void> write(String key, String value) =>
      _storage.write(key: key, value: value);

  @override
  Future<void> delete(String key) => _storage.delete(key: key);
}
