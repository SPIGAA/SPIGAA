package com.spigaa.cache_notification

import android.Manifest
import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import androidx.core.app.NotificationCompat

internal const val CACHE_NOTIFICATION_CHANNEL_ID = "spigaa_classic_cache_sync"
internal const val CACHE_NOTIFICATION_ID = 0x5350
internal const val CACHE_NOTIFICATION_CHANNEL_NAME = "SIGAA cache sync"

/**
 * Updates the existing WorkManager foreground-service notification in place.
 *
 * The notification is only ever updated when the foreground notification is
 * currently posted: a dismissed, denied, or absent notification is never
 * re-posted, and the background work itself is unaffected. Every update is
 * fenced by the operation token from [NotificationTokenStore].
 */
internal class CacheNotificationController(
    private val context: Context,
    private val tokens: NotificationTokenStore,
) {
    fun begin(): String = tokens.begin()

    fun update(
        token: String?,
        title: String,
        text: String,
        completed: Int?,
        total: Int?,
        channelName: String?,
    ): Boolean {
        if (!tokens.isActive(token)) return false
        if (!hasNotificationPermission()) return false
        val manager = context.getSystemService(NotificationManager::class.java) ?: return false
        if (!hasActiveNotification(manager)) return false

        ensureChannel(manager, channelName ?: CACHE_NOTIFICATION_CHANNEL_NAME)
        val builder =
            NotificationCompat
                .Builder(context, CACHE_NOTIFICATION_CHANNEL_ID)
                .setContentTitle(title)
                .setContentText(text)
                .setSmallIcon(resolveNotificationIcon())
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .setSilent(true)
                .setAutoCancel(false)
                .setShowWhen(false)
                .setDefaults(0)
                .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
                .setCategory(NotificationCompat.CATEGORY_PROGRESS)
                .setPriority(NotificationCompat.PRIORITY_LOW)
                .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
        val progress = normalizeProgress(completed, total)
        if (progress == null) {
            builder.setProgress(0, 0, true)
        } else {
            builder.setProgress(progress.second, progress.first, false)
        }
        try {
            manager.notify(CACHE_NOTIFICATION_ID, builder.build())
            return true
        } catch (_: SecurityException) {
            // Permission revoked between the check and notify: never fail sync.
            return false
        }
    }

    fun end(token: String?): Boolean = tokens.end(token)

    /**
     * Removes an orphaned notification only when no operation is active. When
     * a worker owns the live foreground service this is a no-op.
     */
    fun clearIfIdle(): Boolean {
        if (tokens.hasActiveOperation()) return false
        val manager = context.getSystemService(NotificationManager::class.java) ?: return false
        if (!hasActiveNotification(manager)) return false
        manager.cancel(CACHE_NOTIFICATION_ID)
        return true
    }

    private fun hasNotificationPermission(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return true
        return context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) ==
            PackageManager.PERMISSION_GRANTED
    }

    private fun hasActiveNotification(manager: NotificationManager): Boolean {
        val active =
            try {
                manager.activeNotifications
            } catch (_: SecurityException) {
                return false
            }
        return active.any {
            it.id == CACHE_NOTIFICATION_ID && it.packageName == context.packageName
        }
    }

    private fun ensureChannel(manager: NotificationManager, name: String) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        if (manager.getNotificationChannel(CACHE_NOTIFICATION_CHANNEL_ID) != null) return
        val channel =
            NotificationChannel(
                CACHE_NOTIFICATION_CHANNEL_ID,
                name,
                NotificationManager.IMPORTANCE_LOW,
            ).apply {
                setSound(null, null)
                enableVibration(false)
                setShowBadge(false)
            }
        manager.createNotificationChannel(channel)
    }

    private fun resolveNotificationIcon(): Int {
        val applicationIcon = context.applicationInfo.icon
        return if (applicationIcon != 0) applicationIcon else android.R.drawable.ic_dialog_info
    }
}
