package com.SPIGAA.SPIGAA

import android.content.Intent
import android.os.Bundle
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.android.FlutterActivity
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var openScheduleRequested = false
    private var navigationChannel: MethodChannel? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        openScheduleRequested = intent?.action == ACTION_OPEN_SCHEDULE
        super.onCreate(savedInstanceState)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        ApkInstaller.register(flutterEngine, this)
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
        private const val NAVIGATION_CHANNEL = "student_portal/widget_navigation"
    }
}
