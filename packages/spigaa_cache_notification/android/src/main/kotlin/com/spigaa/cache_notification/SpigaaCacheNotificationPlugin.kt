package com.spigaa.cache_notification

import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Engine-independent bridge for dynamic foreground-notification updates.
 *
 * FlutterEngine auto-registers this plugin in both the main engine and the
 * WorkManager background engine, so progress updates work even though the
 * background engine has no MainActivity MethodChannel handlers.
 */
class SpigaaCacheNotificationPlugin : FlutterPlugin {
    private var channel: MethodChannel? = null
    private var controller: CacheNotificationController? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        val applicationContext = binding.applicationContext
        val controller = CacheNotificationController(applicationContext, sharedTokens)
        this.controller = controller
        channel =
            MethodChannel(binding.binaryMessenger, CHANNEL).also { channel ->
                channel.setMethodCallHandler { call, result ->
                    handleCall(controller, call, result)
                }
            }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel?.setMethodCallHandler(null)
        channel = null
        controller = null
    }

    private fun handleCall(
        controller: CacheNotificationController,
        call: MethodCall,
        result: MethodChannel.Result,
    ) {
        try {
            when (call.method) {
                "begin" -> result.success(controller.begin())
                "update" -> {
                    val title = call.argument<String>("title") ?: ""
                    val text = call.argument<String>("text") ?: ""
                    result.success(
                        controller.update(
                            token = call.argument<String>("token"),
                            title = title,
                            text = text,
                            completed = call.argument<Int>("completed"),
                            total = call.argument<Int>("total"),
                            channelName = call.argument<String>("channelName"),
                        ),
                    )
                }
                "end" -> result.success(controller.end(call.argument<String>("token")))
                "clearIfIdle" -> result.success(controller.clearIfIdle())
                else -> result.notImplemented()
            }
        } catch (error: Exception) {
            result.error("cache_notification_error", error.message, null)
        }
    }

    companion object {
        private const val CHANNEL = "spigaa/cache_notification"

        // Shared by every engine in this process: the main app's clearIfIdle
        // must observe the worker engine's active token.
        private val sharedTokens = NotificationTokenStore()
    }
}
