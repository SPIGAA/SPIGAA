package com.SPIGAA.SPIGAA

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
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
        private const val NOTIFICATION_PERMISSION_REQUEST_CODE = 5301
    }
}
