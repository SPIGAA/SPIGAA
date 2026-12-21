package com.spigaa.cache_notification

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class NotificationTokenStoreTest {
    @Test
    fun newerOperationSupersedesOlderToken() {
        val store = NotificationTokenStore("test")
        val first = store.begin()
        val second = store.begin()

        assertNotEquals(first, second)
        assertFalse(store.isActive(first))
        assertTrue(store.isActive(second))
        assertFalse(store.end(first))
        assertTrue(store.isActive(second))
        assertTrue(store.end(second))
        assertFalse(store.hasActiveOperation())
    }

    @Test
    fun endRequiresExactActiveTokenAndReleasesOnlyOnce() {
        val store = NotificationTokenStore("test")
        val token = store.begin()

        assertFalse(store.end(null))
        assertFalse(store.end("wrong"))
        assertTrue(store.end(token))
        assertFalse(store.end(token))
        assertFalse(store.isActive(token))
    }

    @Test
    fun hasActiveOperationTracksLiveWorker() {
        val store = NotificationTokenStore("test")
        assertFalse(store.hasActiveOperation())
        val token = store.begin()
        assertTrue(store.hasActiveOperation())
        store.end(token)
        assertFalse(store.hasActiveOperation())
    }

    @Test
    fun normalizeProgressRequiresPositiveTotal() {
        assertEquals(3 to 5, normalizeProgress(3, 5))
        assertEquals(5 to 5, normalizeProgress(9, 5))
        assertEquals(0 to 5, normalizeProgress(-2, 5))
        assertNull(normalizeProgress(null, 5))
        assertNull(normalizeProgress(1, null))
        assertNull(normalizeProgress(0, 0))
        assertNull(normalizeProgress(1, -1))
    }
}
