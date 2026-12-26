package com.SPIGAA.SPIGAA

import android.Manifest
import android.content.ActivityNotFoundException
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.PowerManager
import android.provider.Settings
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.android.FlutterActivity
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var openScheduleRequested = false
    private var navigationChannel: MethodChannel? = null
    private var notificationPermissionRequested = false

    override fun onCreate(savedInstanceState: Bundle?) {
        openScheduleRequested = intent?.action == ACTION_OPEN_SCHEDULE
        super.onCreate(savedInstanceState)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        ApkInstaller.register(flutterEngine, this)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            NOTIFICATION_CHANNEL,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "ensureCacheNotificationPermission" -> {
                    ensureCacheNotificationPermission()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            BACKGROUND_EXECUTION_CHANNEL,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "isIgnoringBatteryOptimizations" -> {
                    result.success(isIgnoringBatteryOptimizations())
                }
                "requestIgnoreBatteryOptimizations" -> {
                    result.success(requestIgnoreBatteryOptimizations())
                }
                else -> result.notImplemented()
            }
        }
        navigationChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            NAVIGATION_CHANNEL,
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "consumeScheduleRequest" -> {
                        val shouldOpenSchedule = openScheduleRequested
                        openScheduleRequested = false
                        result.success(shouldOpenSchedule)
                    }
                    else -> result.notImplemented()
                }
            }
        }
    }

    private fun ensureCacheNotificationPermission() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return
        if (checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) ==
            PackageManager.PERMISSION_GRANTED
        ) {
            return
        }
        if (notificationPermissionRequested) return
        notificationPermissionRequested = true
        requestPermissions(
            arrayOf(Manifest.permission.POST_NOTIFICATIONS),
            NOTIFICATION_PERMISSION_REQUEST_CODE,
        )
    }

    private fun isIgnoringBatteryOptimizations(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return true
        val power = getSystemService(POWER_SERVICE) as PowerManager
        return power.isIgnoringBatteryOptimizations(packageName)
    }

    /// Smartwatch-style "run in the background at all times" request: opens
    /// Android's battery-optimization exemption dialog for this package.
    /// Returns false when no system screen could be opened.
    private fun requestIgnoreBatteryOptimizations(): Boolean {
        if (isIgnoringBatteryOptimizations()) return true
        return try {
            startActivity(
                Intent(
                    Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
                    Uri.parse("package:$packageName"),
                ),
            )
            true
        } catch (error: ActivityNotFoundException) {
            // Some OEM builds drop the direct dialog; the settings list still
            // lets the user mark this app as unrestricted.
            try {
                startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
                true
            } catch (fallback: ActivityNotFoundException) {
                false
            }
        } catch (error: SecurityException) {
            false
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        if (intent.action == ACTION_OPEN_SCHEDULE) {
            openScheduleRequested = true
            navigationChannel?.invokeMethod("openSchedule", null)
        }
    }

    companion object {
        const val ACTION_OPEN_SCHEDULE = "com.SPIGAA.SPIGAA.OPEN_SCHEDULE"
        private const val NAVIGATION_CHANNEL = "spigaa/widget_navigation"
        private const val NOTIFICATION_CHANNEL = "spigaa/notifications"
        private const val BACKGROUND_EXECUTION_CHANNEL = "spigaa/background_execution"
        private const val NOTIFICATION_PERMISSION_REQUEST_CODE = 5301
    }
}
