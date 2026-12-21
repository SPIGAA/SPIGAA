package com.spigaa.cache_notification

import java.util.UUID

/**
 * Fences foreground-notification updates by operation token.
 *
 * Each background worker calls [begin] before reporting progress. A newer
 * operation replaces the active token, so any late update from a superseded
 * or finished worker is rejected. [end] only clears the token that is still
 * active, so an older worker finishing late cannot clear its replacement.
 */
internal class NotificationTokenStore(
    private val nonce: String = UUID.randomUUID().toString(),
) {
    private var generation = 0L
    private var activeToken: String? = null

    @Synchronized
    fun begin(): String {
        generation += 1
        val token = "op-$nonce-$generation"
        activeToken = token
        return token
    }

    @Synchronized
    fun isActive(token: String?): Boolean = token != null && token == activeToken

    @Synchronized
    fun hasActiveOperation(): Boolean = activeToken != null

    @Synchronized
    fun end(token: String?): Boolean {
        if (!isActive(token)) return false
        activeToken = null
        return true
    }
}

/**
 * Normalizes a requested determinate progress pair to `completed to total`,
 * or returns null when progress must be indeterminate.
 */
internal fun normalizeProgress(completed: Int?, total: Int?): Pair<Int, Int>? {
    if (completed == null || total == null || total <= 0) return null
    return completed.coerceIn(0, total) to total
}
