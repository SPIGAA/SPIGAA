package com.example.student_portal

import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.Context
import android.content.Intent
import android.graphics.Color
import android.app.PendingIntent
import android.view.View
import android.widget.RemoteViews
import es.antonborri.home_widget.HomeWidgetPlugin
import org.json.JSONObject
import java.util.Calendar

/**
 * "Aulas de hoje" launcher widget.
 *
 * Reads the JSON snapshot Flutter saved via
 * `HomeWidget.saveWidgetData('today_widget_json', ...)` and renders it with
 * RemoteViews. The layout has 4 fixed rows; unused rows are hidden.
 *
 * Keys (must match lib/features/launcher/today_widget.dart): title, day,
 * updated, message, classes[] = {start, end, name, location}.
 */
class TodayWidgetProvider : AppWidgetProvider() {
    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
    ) {
        val data = HomeWidgetPlugin.getData(context)
        val snapshot = data.getString("today_widget_json", null)

        appWidgetIds.forEach { id ->
            appWidgetManager.updateAppWidget(id, buildViews(context, snapshot))
        }
    }

    private fun buildViews(context: Context, snapshot: String?): RemoteViews {
        val views = RemoteViews(context.packageName, R.layout.today_widget)

        val obj = runCatching { snapshot?.let { JSONObject(it) } }.getOrNull()
        val classes = obj?.optJSONArray("classes")
        val classCount = classes?.length() ?: 0
        val message = obj?.optString("message").orEmpty()

        views.setTextViewText(
            R.id.title,
            obj?.optString("title")?.takeIf { it.isNotBlank() } ?: "Today's classes",
        )
        views.setTextViewText(R.id.day, obj?.optString("day").orEmpty())
        views.setTextViewText(
            R.id.updated,
            obj?.optString("updated")?.takeIf { it.isNotBlank() }?.let {
                "${obj.optString("updatedPrefix", "Updated")} $it"
            }
                ?: "",
        )

        for (row in 1..MAX_ROWS) {
            val visible = row <= classCount && message.isEmpty()
            views.setViewVisibility(idOf(context, "row$row"), if (visible) View.VISIBLE else View.GONE)
            if (visible) {
                val cls = classes!!.getJSONObject(row - 1)
                val timeId = idOf(context, "time$row")
                val nameId = idOf(context, "name$row")
                val rowId = idOf(context, "row$row")
                val accentId = idOf(context, "accent$row")
                val start = cls.optString("start")
                val end = cls.optString("end")
                val isCurrent = isCurrentClass(start, end)

                views.setInt(
                    accentId,
                    "setBackgroundResource",
                    if (isCurrent) R.drawable.today_widget_class_accent_current
                    else R.drawable.today_widget_class_accent,
                )

                views.setInt(
                    rowId,
                    "setBackgroundResource",
                    if (isCurrent) R.drawable.today_widget_current_row_bg
                    else android.R.color.transparent,
                )
                views.setTextViewText(
                    timeId,
                    "$start\n$end",
                )
                views.setTextViewText(nameId, cls.optString("name"))
                if (isCurrent) {
                    views.setTextColor(timeId, CURRENT_CLASS_COLOR)
                    views.setTextColor(nameId, CURRENT_CLASS_COLOR)
                }
                views.setTextViewText(
                    idOf(context, "local$row"),
                    cls.optString("location").orEmpty(),
                )
            }
        }

        val emptyText = when {
            message.isNotEmpty() -> message
            classCount == 0 -> obj?.optString("emptyText")?.takeIf { it.isNotBlank() }
                ?: "No classes today."
            else -> null
        }
        if (emptyText == null) {
            views.setViewVisibility(R.id.empty, View.GONE)
        } else {
            views.setViewVisibility(R.id.empty, View.VISIBLE)
            views.setTextViewText(R.id.empty, emptyText)
        }

        // Tap anywhere -> open the app.
        val intent = Intent(context, MainActivity::class.java).apply {
            action = "es.antonborri.home_widget.action.LAUNCH"
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val pending = PendingIntent.getActivity(
            context,
            0,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        views.setOnClickPendingIntent(R.id.root, pending)

        return views
    }

    /** Layout ids are generated per row (time1, name1, ...), so look them up by name. */
    private fun idOf(context: Context, name: String): Int =
        context.resources.getIdentifier(name, "id", context.packageName)

    /** Mirrors ScheduleSlot.isRunningAt: start inclusive, end exclusive. */
    private fun isCurrentClass(start: String, end: String): Boolean {
        val startMinutes = minutesSinceMidnight(start) ?: return false
        val endMinutes = minutesSinceMidnight(end) ?: return false
        val now = Calendar.getInstance()
        val nowMinutes = now.get(Calendar.HOUR_OF_DAY) * 60 + now.get(Calendar.MINUTE)
        return startMinutes <= nowMinutes && nowMinutes < endMinutes
    }

    private fun minutesSinceMidnight(value: String): Int? {
        val parts = value.split(':')
        if (parts.size < 2) return null
        val hour = parts[0].toIntOrNull() ?: return null
        val minute = parts[1].toIntOrNull() ?: return null
        if (hour !in 0..23 || minute !in 0..59) return null
        return hour * 60 + minute
    }

    companion object {
        private const val MAX_ROWS = 4
        private const val CURRENT_CLASS_COLOR = 0xFF385F91.toInt()
    }
}
