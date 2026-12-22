package dev.hnudash.hnu_dash_mobile

import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.os.Build
import android.os.SystemClock
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.EventChannel

class MainActivity : FlutterActivity() {
    private var connectivityCallback: ConnectivityManager.NetworkCallback? = null
    private var connectivityGeneration = 0

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val manager = getSystemService(ConnectivityManager::class.java)
        EventChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "dev.hnudash.mobile/roster_connectivity"
        ).setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                if (Build.VERSION.SDK_INT < Build.VERSION_CODES.N || manager == null) return
                val generation = ++connectivityGeneration
                var last: Boolean? = null
                fun emit() = runOnUiThread {
                    if (generation != connectivityGeneration) return@runOnUiThread
                    val capabilities = manager.getNetworkCapabilities(manager.activeNetwork)
                    val connected = capabilities?.hasCapability(
                        NetworkCapabilities.NET_CAPABILITY_VALIDATED
                    ) == true
                    if (connected != last) {
                        last = connected
                        events.success(connected)
                    }
                }
                val callback = object : ConnectivityManager.NetworkCallback() {
                    override fun onAvailable(network: Network) = emit()
                    override fun onLost(network: Network) = emit()
                    override fun onCapabilitiesChanged(network: Network, capabilities: NetworkCapabilities) = emit()
                }
                try {
                    manager.registerDefaultNetworkCallback(callback)
                    connectivityCallback = callback
                    emit()
                } catch (_: Exception) {
                    events.success(false)
                }
            }

            override fun onCancel(arguments: Any?) {
                connectivityGeneration++
                connectivityCallback?.let {
                    try { manager?.unregisterNetworkCallback(it) } catch (_: Exception) {}
                }
                connectivityCallback = null
            }
        })
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "dev.hnudash.mobile/clock_evidence"
        ).setMethodCallHandler { call, result ->
            if (call.method != "observe") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            val elapsed = SystemClock.elapsedRealtime()
            val wall = System.currentTimeMillis()
            val boot = try {
                Settings.Global.getInt(contentResolver, Settings.Global.BOOT_COUNT, -1)
                    .takeIf { it >= 0 }?.let { "boot_$it" }
            } catch (_: Exception) {
                null
            }
            result.success(mapOf("elapsed_ms" to elapsed, "wall_ms" to wall, "boot" to boot))
        }
    }
}
