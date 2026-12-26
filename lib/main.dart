import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'dash_theme.dart';
import 'development_scan_policy.dart';
import 'scan_ingestion.dart';
import 'secure_attendance_store.dart';
import 'secure_supabase_storage.dart';
import 'secure_value_store.dart';
import 'staff_workspace.dart';

@visibleForTesting
String startupConfigurationErrorMessage(Object error) {
  if (isRecognizedTemporarySecureStorageError(error)) {
    return 'Secure sign-in storage is temporarily unavailable. Existing '
        'attendance records were preserved; do not clear app storage or '
        'uninstall. Unlock or restart the device and try again, or contact '
        'your coordinator if this continues.';
  }
  return 'Could not initialize sign-in and secure device storage. Sign-in and '
      'scanning are unavailable, and existing attendance records were '
      'preserved. Do not clear app storage or uninstall; try restarting the '
      'device once, and contact your coordinator if this continues.';
}

const _url = String.fromEnvironment('SUPABASE_URL');
const _key = String.fromEnvironment('SUPABASE_PUBLISHABLE_KEY');
const _missingConfigurationMessage = closedAlpha
    ? 'This build cannot connect to DASH. Contact the alpha coordinator.'
    : 'Development configuration required. Supply SUPABASE_URL and '
          'SUPABASE_PUBLISHABLE_KEY using --dart-define. '
          'Check the authorized build configuration.';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  StaffGateway? staffGateway;
  StaffScanGateway? scanGateway;
  String? configurationError;

  if (_url.isNotEmpty && _key.isNotEmpty) {
    final secureValues = FlutterSecureValueStore();
    final sessionStorage = SecureSessionStorage(
      values: secureValues,
      supabaseUrl: _url,
    );
    final pkceStorage = SecurePkceStorage(values: secureValues);
    try {
      await pkceStorage.migrateLegacyVerifier();
      await Supabase.initialize(
        url: _url,
        publishableKey: _key,
        authOptions: FlutterAuthClientOptions(
          localStorage: sessionStorage,
          pkceAsyncStorage: pkceStorage,
        ),
      );
      final client = Supabase.instance.client;
      staffGateway = SupabaseStaffGateway(client);
      scanGateway = SupabaseStaffScanGateway.forSupabase(
        client,
        secureValues: secureValues,
      );
    } catch (error) {
      configurationError = startupConfigurationErrorMessage(error);
    }
  }

  runApp(
    HnuDashMobileApp(
      gateway: staffGateway,
      scanGateway: scanGateway,
      configurationError: configurationError,
    ),
  );
}

// Only this non-sensitive device preference is stored here. Authentication
// and attendance evidence retain their existing independent storage.
class DashAppearancePreferences {
  const DashAppearancePreferences();

  static const key = 'hnu_dash_appearance_v1';

  Future<ThemeMode> read() async {
    final preferences = await SharedPreferences.getInstance();
    await preferences.reload();
    return switch (preferences.getString(key)) {
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => ThemeMode.system,
    };
  }

  Future<void> write(ThemeMode mode) async {
    final preferences = await SharedPreferences.getInstance();
    if (!await preferences.setString(key, mode.name)) {
      throw StateError('Appearance preference could not be saved.');
    }
  }
}

class HnuDashMobileApp extends StatefulWidget {
  const HnuDashMobileApp({
    super.key,
    this.gateway,
    this.scanGateway,
    this.configurationError,
    this.scannerPageBuilder,
    this.appearance = const DashAppearancePreferences(),
  });

  final StaffGateway? gateway;
  final StaffScanGateway? scanGateway;
  final String? configurationError;
  final Widget Function()? scannerPageBuilder;
  final DashAppearancePreferences appearance;

  @override
  State<HnuDashMobileApp> createState() => _HnuDashMobileAppState();
}

class _HnuDashMobileAppState extends State<HnuDashMobileApp> {
  ThemeMode _preference = ThemeMode.system;
  bool _signedIn = false;
  bool _appearanceBusy = false;
  String? _appearanceError;

  @override
  void initState() {
    super.initState();
    _signedIn = widget.gateway?.account != null;
    if (widget.gateway != null) _loadAppearance();
  }

  Future<void> _loadAppearance() async {
    _appearanceBusy = true;
    try {
      final saved = await widget.appearance.read();
      if (mounted) setState(() => _preference = saved);
    } catch (_) {
      if (mounted) {
        setState(() {
          _appearanceError =
              'Saved appearance unavailable. Using system theme.';
        });
      }
    } finally {
      if (mounted) setState(() => _appearanceBusy = false);
    }
  }

  Future<void> _saveAppearance(ThemeMode mode) async {
    if (!_signedIn || widget.gateway?.account == null || _appearanceBusy) {
      return;
    }
    setState(() {
      _appearanceBusy = true;
      _appearanceError = null;
    });
    try {
      await widget.appearance.write(mode);
      if (mounted) setState(() => _preference = mode);
    } catch (_) {
      if (mounted) {
        setState(() {
          _appearanceError = 'Appearance could not be saved. Try again.';
        });
      }
    } finally {
      if (mounted) setState(() => _appearanceBusy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'HNU DASH Mobile',
      debugShowCheckedModeBanner: false,
      theme: dashTheme(Brightness.light),
      darkTheme: dashTheme(Brightness.dark),
      themeMode: _signedIn && widget.gateway?.account != null
          ? _preference
          : ThemeMode.system,
      home: widget.gateway == null
          ? ConfigurationScreen(error: widget.configurationError)
          : StaffWorkspace(
              gateway: widget.gateway!,
              scanGateway: widget.scanGateway,
              scannerPageBuilder: widget.scannerPageBuilder,
              onSessionChanged: (signedIn) {
                if (mounted && _signedIn != signedIn) {
                  setState(() => _signedIn = signedIn);
                }
              },
              appearance: _preference,
              appearanceBusy: _appearanceBusy,
              appearanceError: _appearanceError,
              onAppearanceChanged: _saveAppearance,
            ),
    );
  }
}

class ConfigurationScreen extends StatelessWidget {
  const ConfigurationScreen({super.key, this.error});

  final String? error;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('HNU DASH')),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: ListView(
              padding: const EdgeInsets.all(DashSpace.xxl),
              children: [
                const DashBrand(subtitle: 'Staff Attendance'),
                const SizedBox(height: DashSpace.xxl),
                Text(
                  'Configuration unavailable',
                  style: theme.textTheme.headlineSmall,
                ),
                const SizedBox(height: DashSpace.lg),
                DashNotice(
                  status: DashStatus.error,
                  icon: Icons.error_outline_rounded,
                  title: 'Sign-in and scanning unavailable',
                  message: error ?? _missingConfigurationMessage,
                ),
                const SizedBox(height: DashSpace.lg),
                const DashNotice(
                  status: DashStatus.warning,
                  icon: Icons.science_outlined,
                  title: evaluationTitle,
                  message: developmentOnlyMessage,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
