package com.example.student_portal

import android.app.AlarmManager
import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Typeface
import android.os.Build
import android.os.Bundle
import android.text.TextUtils
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.widget.RemoteViews
import android.widget.TextView
import androidx.core.content.res.ResourcesCompat
import es.antonborri.home_widget.HomeWidgetPlugin
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Date
import java.util.Locale
import kotlin.math.ceil

/** Separate glanceable "Next class" widget. */
class NextClassWidgetProvider : AppWidgetProvider() {
    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
    ) {
        appWidgetIds.forEach { id -> updateOne(context, appWidgetManager, id) }
    }

    override fun onAppWidgetOptionsChanged(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetId: Int,
        newOptions: Bundle,
    ) {
        super.onAppWidgetOptionsChanged(context, appWidgetManager, appWidgetId, newOptions)
        updateOne(context, appWidgetManager, appWidgetId)
    }

    override fun onDeleted(context: Context, appWidgetIds: IntArray) {
        super.onDeleted(context, appWidgetIds)
        val manager = AppWidgetManager.getInstance(context)
        if (manager.getAppWidgetIds(componentName(context)).isEmpty()) {
            cancelBoundaryAlarm(context)
        }
    }

    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action == ACTION_CLASS_BOUNDARY) {
            val manager = AppWidgetManager.getInstance(context)
            val ids = manager.getAppWidgetIds(componentName(context))
            onUpdate(context, manager, ids)
            return
        }
        super.onReceive(context, intent)
    }

    private fun updateOne(
        context: Context,
        manager: AppWidgetManager,
        widgetId: Int,
    ) {
        val snapshot = runCatching {
            HomeWidgetPlugin.getData(context)
                .getString(NEXT_CLASS_DATA_KEY, null)
                ?.let(::JSONObject)
        }.getOrNull()
        val options = manager.getAppWidgetOptions(widgetId)
        val compact = options.getInt(
            AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH,
            DEFAULT_FULL_WIDTH_DP,
        ) < COMPACT_WIDTH_DP
        val layout = if (compact) R.layout.next_class_widget_compact
        else R.layout.next_class_widget
        val views = RemoteViews(context.packageName, layout)
        val now = Calendar.getInstance()
        val classesByDay = parseClassesByDay(snapshot)
        val content = selectContent(context, snapshot, classesByDay, now)

        val message = if (compact) content.compactMessage else content.message
        val detail = if (compact) content.compactDetail else content.detail
        val showMessage = message != null
        val showClass = content.time.isNotEmpty()
        val showLabel = !compact && content.label.isNotEmpty()
        if (content.label.isNotEmpty()) {
            views.setImageViewBitmap(
                R.id.next_class_label,
                renderStyledTextBitmap(
                    context = context,
                    text = content.label,
                    compact = compact,
                    isLabel = true,
                    options = options,
                ),
            )
            views.setContentDescription(R.id.next_class_label, content.label)
        }
        views.setViewVisibility(
            R.id.next_class_label,
            if (showLabel) View.VISIBLE else View.GONE,
        )
        if (content.time.isNotEmpty()) {
            views.setImageViewBitmap(
                R.id.next_class_time,
                renderTimeBitmap(context, content.time, compact, options),
            )
            views.setContentDescription(R.id.next_class_time, content.time)
        }
        views.setViewVisibility(
            R.id.next_class_time,
            if (showClass) View.VISIBLE else View.GONE,
        )
        if (!detail.isNullOrEmpty()) {
            views.setImageViewBitmap(
                R.id.next_class_detail,
                renderStyledTextBitmap(
                    context = context,
                    text = detail,
                    compact = compact,
                    isLabel = false,
                    options = options,
                ),
            )
            views.setContentDescription(R.id.next_class_detail, detail)
        }
        views.setViewVisibility(
            R.id.next_class_detail,
            if (showClass && !detail.isNullOrEmpty()) View.VISIBLE else View.GONE,
        )
        if (compact) {
            views.setTextViewText(
                R.id.next_class_location,
                content.compactLocation.orEmpty(),
            )
            views.setViewVisibility(
                R.id.next_class_location,
                if (showClass && !content.compactLocation.isNullOrEmpty()) {
                    View.VISIBLE
                } else {
                    View.GONE
                },
            )
        }

        val offlineNote = snapshot?.let { offlineNote(context, it) }
        views.setTextViewText(R.id.next_class_note, offlineNote.orEmpty())
        views.setViewVisibility(
            R.id.next_class_note,
            if (content.message == null && offlineNote != null) View.VISIBLE
            else View.GONE,
        )

        views.setTextViewText(R.id.next_class_message, message.orEmpty())
        views.setViewVisibility(
            R.id.next_class_message,
            if (showMessage) View.VISIBLE else View.GONE,
        )
        views.setViewVisibility(
            R.id.next_class_spacer_top,
            if (showMessage) View.GONE else View.VISIBLE,
        )
        views.setViewVisibility(
            R.id.next_class_spacer_bottom,
            if (showMessage || !showClass) View.GONE else View.VISIBLE,
        )

        val openSchedule = Intent(context, MainActivity::class.java).apply {
            action = MainActivity.ACTION_OPEN_SCHEDULE
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val openSchedulePendingIntent = PendingIntent.getActivity(
            context,
            OPEN_SCHEDULE_REQUEST_CODE,
            openSchedule,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        views.setOnClickPendingIntent(R.id.next_class_root, openSchedulePendingIntent)
        manager.updateAppWidget(widgetId, views)

        if (snapshot?.optBoolean("loggedIn", false) == true) {
            scheduleNextClassBoundary(context, classesByDay, now)
        } else {
            cancelBoundaryAlarm(context)
        }
    }

    private fun selectContent(
        context: Context,
        snapshot: JSONObject?,
        classesByDay: Map<Int, List<WidgetClass>>,
        now: Calendar,
    ): WidgetContent {
        if (snapshot?.optBoolean("loggedIn", false) != true) {
            return WidgetContent(message = context.getString(R.string.next_class_logged_out))
        }

        val weekday = now.get(Calendar.DAY_OF_WEEK)
        val currentMinute = now.get(Calendar.HOUR_OF_DAY) * 60 + now.get(Calendar.MINUTE)
        val today = classesByDay[weekday].orEmpty()
        val current = today.firstOrNull {
            it.startMinute <= currentMinute && currentMinute < it.endMinute
        }
        if (current != null) {
            return WidgetContent(
                label = context.getString(R.string.next_class_today_label),
                time = current.end,
                detail = current.detail,
                compactDetail = current.compactDetail,
                compactLocation = current.compactLocation,
            )
        }

        val next = today.firstOrNull { it.startMinute > currentMinute }
        if (next != null) {
            return WidgetContent(
                label = context.getString(R.string.next_class_today_label),
                time = next.start,
                detail = next.detail,
                compactDetail = next.compactDetail,
                compactLocation = next.compactLocation,
            )
        }

        val tomorrowWeekday = weekday % 7 + 1
        val tomorrow = classesByDay[tomorrowWeekday].orEmpty().firstOrNull()
        if (tomorrow != null) {
            return WidgetContent(
                label = context.getString(R.string.next_class_tomorrow_label),
                time = tomorrow.start,
                detail = tomorrow.detail,
                compactDetail = tomorrow.compactDetail,
                compactLocation = tomorrow.compactLocation,
            )
        }
        return WidgetContent(
            message = context.getString(R.string.next_class_no_classes_today),
        )
    }

    private fun parseClassesByDay(snapshot: JSONObject?): Map<Int, List<WidgetClass>> {
        val result = mutableMapOf<Int, MutableList<WidgetClass>>()
        val days = snapshot?.optJSONArray("days") ?: return result
        for (dayIndex in 0 until days.length()) {
            val day = days.optJSONObject(dayIndex) ?: continue
            val weekday = day.optInt("weekday", 0)
            if (weekday !in Calendar.SUNDAY..Calendar.SATURDAY) continue
            val entries = day.optJSONArray("classes") ?: continue
            val parsed = result.getOrPut(weekday) { mutableListOf() }
            for (index in 0 until entries.length()) {
                val entry = entries.optJSONObject(index) ?: continue
                val start = entry.optString("start").trim()
                val end = entry.optString("end").trim()
                val startMinute = minutesSinceMidnight(start) ?: continue
                val endMinute = minutesSinceMidnight(end) ?: continue
                if (endMinute <= startMinute) continue
                val name = entry.optString("name").trim()
                val location = entry.optString("location").trim()
                if (name.isEmpty() && location.isEmpty()) continue
                parsed.add(
                    WidgetClass(
                        start = formatTime(startMinute),
                        end = formatTime(endMinute),
                        startMinute = startMinute,
                        endMinute = endMinute,
                        name = name,
                        location = location,
                    ),
                )
            }
            parsed.sortBy { it.startMinute }
        }
        return result
    }

    private fun scheduleNextClassBoundary(
        context: Context,
        classesByDay: Map<Int, List<WidgetClass>>,
        now: Calendar,
    ) {
        val alarmManager = context.getSystemService(Context.ALARM_SERVICE) as? AlarmManager
            ?: return
        val nowMillis = now.timeInMillis
        val todayStart = (now.clone() as Calendar).apply {
            set(Calendar.HOUR_OF_DAY, 0)
            set(Calendar.MINUTE, 0)
            set(Calendar.SECOND, 0)
            set(Calendar.MILLISECOND, 0)
        }
        val nextMidnight = (todayStart.clone() as Calendar).apply {
            add(Calendar.DAY_OF_YEAR, 1)
        }
        var nextBoundary = nextMidnight.timeInMillis

        for (offset in 0..7) {
            val date = (todayStart.clone() as Calendar).apply {
                add(Calendar.DAY_OF_YEAR, offset)
            }
            val classes = classesByDay[date.get(Calendar.DAY_OF_WEEK)].orEmpty()
            for (entry in classes) {
                for (minute in listOf(entry.startMinute, entry.endMinute)) {
                    val boundary = (date.clone() as Calendar).apply {
                        set(Calendar.HOUR_OF_DAY, minute / 60)
                        set(Calendar.MINUTE, minute % 60)
                    }.timeInMillis
                    if (boundary > nowMillis && boundary < nextBoundary) {
                        nextBoundary = boundary
                    }
                }
            }
        }

        val alarmIntent = Intent(context, NextClassWidgetProvider::class.java).apply {
            action = ACTION_CLASS_BOUNDARY
        }
        val pendingIntent = PendingIntent.getBroadcast(
            context,
            BOUNDARY_REQUEST_CODE,
            alarmIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            alarmManager.setAndAllowWhileIdle(
                AlarmManager.RTC_WAKEUP,
                nextBoundary,
                pendingIntent,
            )
        } else {
            alarmManager.set(AlarmManager.RTC_WAKEUP, nextBoundary, pendingIntent)
        }
    }

    private fun cancelBoundaryAlarm(context: Context) {
        val alarmManager = context.getSystemService(Context.ALARM_SERVICE) as? AlarmManager
            ?: return
        val intent = Intent(context, NextClassWidgetProvider::class.java).apply {
            action = ACTION_CLASS_BOUNDARY
        }
        val pendingIntent = PendingIntent.getBroadcast(
            context,
            BOUNDARY_REQUEST_CODE,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        alarmManager.cancel(pendingIntent)
    }

    private fun componentName(context: Context) =
        ComponentName(context, NextClassWidgetProvider::class.java)

    private fun offlineNote(context: Context, snapshot: JSONObject): String? {
        if (!snapshot.optBoolean("offline", false)) return null
        val updatedAt = snapshot.optLong("updatedAt", 0L)
        if (updatedAt <= 0L) return null
        val time = SimpleDateFormat("HH:mm", Locale.forLanguageTag("pt-BR"))
            .format(Date(updatedAt))
        return context.getString(R.string.next_class_updated_at, time)
    }

    private fun renderTimeBitmap(
        context: Context,
        text: String,
        compact: Boolean,
        options: Bundle,
    ): Bitmap {
        val density = context.resources.displayMetrics.density
        val scaledDensity = context.resources.displayMetrics.scaledDensity
        val availableWidthDp = options.getInt(
            AppWidgetManager.OPTION_APPWIDGET_MAX_WIDTH,
            options.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH, DEFAULT_FULL_WIDTH_DP),
        ) - if (compact) COMPACT_CONTENT_WIDTH_DP else FULL_CONTENT_WIDTH_DP
        val availableWidthPx = (availableWidthDp.coerceAtLeast(1) * density).toInt()
        val typeface = ResourcesCompat.getFont(context, R.font.archivo_black)
            ?: Typeface.create("sans-serif-black", Typeface.NORMAL)
        val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.rgb(11, 11, 12)
            this.typeface = typeface
            textSize = (if (compact) COMPACT_TIME_SIZE_SP else FULL_TIME_SIZE_SP) * scaledDensity
        }

        val measuredWidth = paint.measureText(text)
        if (measuredWidth > availableWidthPx) {
            paint.textSize *= availableWidthPx / measuredWidth
        }

        val metrics = paint.fontMetrics
        val width = ceil(paint.measureText(text)).toInt().coerceAtLeast(1)
        val height = ceil(metrics.bottom - metrics.top).toInt().coerceAtLeast(1)
        val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
        Canvas(bitmap).drawText(text, 0f, -metrics.top, paint)
        return bitmap
    }

    private fun renderStyledTextBitmap(
        context: Context,
        text: String,
        compact: Boolean,
        isLabel: Boolean,
        options: Bundle,
    ): Bitmap {
        val density = context.resources.displayMetrics.density
        val availableWidthDp = options.getInt(
            AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH,
            DEFAULT_FULL_WIDTH_DP,
        ) - if (compact) COMPACT_CONTENT_WIDTH_DP else FULL_CONTENT_WIDTH_DP
        val availableWidthPx = (availableWidthDp.coerceAtLeast(1) * density).toInt()
        val typeface = ResourcesCompat.getFont(context, R.font.archivo_black)
            ?: Typeface.create("sans-serif-black", Typeface.NORMAL)
        val textView = TextView(context).apply {
            setText(text)
            setTextColor(Color.rgb(11, 11, 12))
            setTextSize(
                TypedValue.COMPLEX_UNIT_SP,
                if (compact && !isLabel) COMPACT_DETAIL_SIZE_SP else FULL_TEXT_SIZE_SP,
            )
            this.typeface = typeface
            if (isLabel) setLetterSpacing(LABEL_LETTER_SPACING)
            gravity = if (compact && !isLabel) Gravity.CENTER else Gravity.START
            isSingleLine = true
            ellipsize = TextUtils.TruncateAt.END
            setPadding(0, 0, 0, 0)
        }
        textView.measure(
            View.MeasureSpec.makeMeasureSpec(availableWidthPx, View.MeasureSpec.AT_MOST),
            View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED),
        )
        textView.layout(0, 0, textView.measuredWidth, textView.measuredHeight)
        val bitmap = Bitmap.createBitmap(
            textView.measuredWidth.coerceAtLeast(1),
            textView.measuredHeight.coerceAtLeast(1),
            Bitmap.Config.ARGB_8888,
        )
        textView.draw(Canvas(bitmap))
        return bitmap
    }

    private fun minutesSinceMidnight(value: String): Int? {
        val parts = value.split(':')
        if (parts.size < 2) return null
        val hour = parts[0].toIntOrNull() ?: return null
        val minute = parts[1].toIntOrNull() ?: return null
        if (hour !in 0..23 || minute !in 0..59) return null
        return hour * 60 + minute
    }

    private fun formatTime(minutes: Int): String =
        "${(minutes / 60).toString().padStart(2, '0')}:" +
            (minutes % 60).toString().padStart(2, '0')

    private data class WidgetClass(
        val start: String,
        val end: String,
        val startMinute: Int,
        val endMinute: Int,
        val name: String,
        val location: String,
    ) {
        val detail: String
            get() = when {
                name.isNotEmpty() && location.isNotEmpty() -> "$name · $location"
                name.isNotEmpty() -> name
                else -> location
            }

        val compactDetail: String
            get() = name

        val compactLocation: String
            get() = location
    }

    private data class WidgetContent(
        val label: String = "",
        val time: String = "",
        val detail: String = "",
        val message: String? = null,
        val compactDetail: String? = detail,
        val compactLocation: String? = null,
        val compactMessage: String? = message,
    )

    companion object {
        const val ACTION_CLASS_BOUNDARY =
            "com.example.student_portal.action.NEXT_CLASS_BOUNDARY"
        private const val NEXT_CLASS_DATA_KEY = "next_class_widget_json"
        private const val COMPACT_WIDTH_DP = 180
        private const val DEFAULT_FULL_WIDTH_DP = 250
        private const val COMPACT_CONTENT_WIDTH_DP = 36
        private const val FULL_CONTENT_WIDTH_DP = 52
        private const val COMPACT_TIME_SIZE_SP = 46f
        private const val FULL_TIME_SIZE_SP = 62f
        private const val FULL_TEXT_SIZE_SP = 17f
        private const val COMPACT_DETAIL_SIZE_SP = 18f
        private const val LABEL_LETTER_SPACING = 0.08f
        private const val OPEN_SCHEDULE_REQUEST_CODE = 6200
        private const val BOUNDARY_REQUEST_CODE = 6201
    }
}
