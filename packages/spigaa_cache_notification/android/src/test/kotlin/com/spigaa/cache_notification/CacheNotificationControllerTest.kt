package com.spigaa.cache_notification

import android.Manifest
import android.app.Application
import android.app.Notification
import android.app.NotificationManager
import android.content.Context
import androidx.test.core.app.ApplicationProvider
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class CacheNotificationControllerTest {
    private lateinit var context: Application
    private lateinit var manager: NotificationManager
    private lateinit var tokens: NotificationTokenStore
    private lateinit var controller: CacheNotificationController

    @Before
    fun setUp() {
        context = ApplicationProvider.getApplicationContext()
        manager = context.getSystemService(NotificationManager::class.java)
        tokens = NotificationTokenStore("test")
        controller = CacheNotificationController(context, tokens)
        shadowOf(context).grantPermissions(Manifest.permission.POST_NOTIFICATIONS)
        controller.begin()
        postInitialNotification()
    }

    private fun postInitialNotification() {
        ensureLowImportanceChannel()
        val initial =
            Notification
                .Builder(context, CACHE_NOTIFICATION_CHANNEL_ID)
                .setSmallIcon(android.R.drawable.ic_dialog_info)
                .setContentTitle("Updating SIGAA cache")
                .setContentText("Syncing")
                .setOngoing(true)
                .build()
        manager.notify(CACHE_NOTIFICATION_ID, initial)
    }

    private fun ensureLowImportanceChannel() {
        val channel =
            android.app.NotificationChannel(
                CACHE_NOTIFICATION_CHANNEL_ID,
                CACHE_NOTIFICATION_CHANNEL_NAME,
                NotificationManager.IMPORTANCE_LOW,
            )
        manager.createNotificationChannel(channel)
    }

    private fun activeNotification(): Notification? =
        shadowOf(manager).getNotification(CACHE_NOTIFICATION_ID)

    @Test
    fun beginReturnsFreshTokensAndFencesSupersededUpdates() {
        val first = controller.begin()
        val second = controller.begin()

        assertFalse(controller.update(first, "t", "old", 1, 2, null))
        assertTrue(controller.update(second, "t", "new", 1, 2, null))
        assertEquals("new", activeNotification()?.extras?.getString(Notification.EXTRA_TEXT))
        assertTrue(controller.end(second))
        assertFalse(tokens.hasActiveOperation())
    }

    @Test
    fun updatePostsDeterminateProgressWithLowImportanceOngoingFlags() {
        val token = tokens.begin()
        assertTrue(controller.update(token, "Updating SIGAA cache", "Loading grades (1/2)", 1, 2, null))

        val posted = activeNotification()
        assertNotNull(posted)
        assertEquals("Updating SIGAA cache", posted?.extras?.getString(Notification.EXTRA_TITLE))
        assertEquals("Loading grades (1/2)", posted?.extras?.getString(Notification.EXTRA_TEXT))
        assertEquals(2, posted?.extras?.getInt(Notification.EXTRA_PROGRESS_MAX))
        assertEquals(1, posted?.extras?.getInt(Notification.EXTRA_PROGRESS))
        assertFalse(posted?.extras?.getBoolean(Notification.EXTRA_PROGRESS_INDETERMINATE) ?: true)
        assertTrue((posted?.flags ?: 0) and Notification.FLAG_ONGOING_EVENT != 0)
        assertTrue((posted?.flags ?: 0) and Notification.FLAG_ONLY_ALERT_ONCE != 0)

        val channel = manager.getNotificationChannel(CACHE_NOTIFICATION_CHANNEL_ID)
        assertEquals(NotificationManager.IMPORTANCE_LOW, channel.importance)
    }

    @Test
    fun updateUsesIndeterminateWhenTotalMissingOrInvalid() {
        val token = tokens.begin()
        val title = "Updating SIGAA cache"
        assertTrue(controller.update(token, title, "Loading news...", null, null, null))
        val indeterminate = activeNotification()
        assertEquals(0, indeterminate?.extras?.getInt(Notification.EXTRA_PROGRESS_MAX))
        assertEquals(0, indeterminate?.extras?.getInt(Notification.EXTRA_PROGRESS))
        assertTrue(
            indeterminate?.extras?.getBoolean(Notification.EXTRA_PROGRESS_INDETERMINATE) ?: false,
        )

        manager.notify(CACHE_NOTIFICATION_ID, indeterminate)
        assertTrue(controller.update(token, title, "Loading grades...", 1, 0, null))
        val zeroTotal = activeNotification()
        assertTrue(zeroTotal?.extras?.getBoolean(Notification.EXTRA_PROGRESS_INDETERMINATE) ?: false)

        manager.notify(CACHE_NOTIFICATION_ID, zeroTotal)
        assertTrue(controller.update(token, title, "Loading grades (7/5)", 7, 5, null))
        val clamped = activeNotification()
        assertEquals(5, clamped?.extras?.getInt(Notification.EXTRA_PROGRESS))
        assertEquals(5, clamped?.extras?.getInt(Notification.EXTRA_PROGRESS_MAX))
        assertFalse(clamped?.extras?.getBoolean(Notification.EXTRA_PROGRESS_INDETERMINATE) ?: true)
    }

    @Test
    fun permissionDenialNeverThrowsOrUpdatesExistingNotification() {
        val token = tokens.begin()
        shadowOf(context).denyPermissions(Manifest.permission.POST_NOTIFICATIONS)

        assertFalse(controller.update(token, "t", "hidden", 1, 2, null))
        assertTrue(tokens.isActive(token))
    }

    @Test
    fun dismissedNotificationIsNeverReposted() {
        val token = tokens.begin()
        manager.cancel(CACHE_NOTIFICATION_ID)

        assertFalse(controller.update(token, "t", "should not reappear", 1, 2, null))
        assertNull(activeNotification())
        assertTrue(tokens.isActive(token))
    }

    @Test
    fun clearIfIdleCancelsOnlyWhenNoOperationIsActive() {
        assertFalse(controller.clearIfIdle())
        assertNotNull(activeNotification())

        val token = tokens.begin()
        assertFalse(controller.clearIfIdle())
        assertNotNull(activeNotification())

        assertTrue(controller.end(token))
        assertTrue(controller.clearIfIdle())
        assertNull(activeNotification())
        assertFalse(controller.clearIfIdle())
    }
}
