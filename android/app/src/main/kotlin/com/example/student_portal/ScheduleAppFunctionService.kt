package com.example.student_portal

import android.content.Context
import androidx.annotation.RequiresApi
import androidx.appfunctions.AppFunctionDeclaration
import androidx.appfunctions.AppFunctionService
import androidx.appfunctions.AppFunctionServiceEntryPoint
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder
import org.json.JSONArray
import org.json.JSONObject
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/** Exposes the signed-in student's weekly class schedule to Android agents. */
@RequiresApi(36)
@AppFunctionServiceEntryPoint(
    serviceName = "ScheduleAppFunctionService",
    appFunctionXmlFileName = "schedule_app_function_service",
)
abstract class BaseScheduleAppFunctionService : AppFunctionService() {

    /**
     * Retrieves the signed-in student's weekly class schedule.
     *
     * Returns each weekday, class name, start and end time, and classroom. Only
     * active classes are included. The user's existing Student Portal session
     * is required; this function does not accept credentials or change data.
     */
    @AppFunctionDeclaration(isDescribedByKDoc = true)
    suspend fun getWeeklyClassSchedule(): String = withContext(Dispatchers.IO) {
        val preferences = applicationContext.getSharedPreferences(
            "FlutterSharedPreferences",
            Context.MODE_PRIVATE,
        )
        val session = preferences.getString("flutter.session_json", null)
            ?: throw IllegalStateException("Sign in to Student Portal to access your class schedule.")
        val sessionParts = session.split('|')
        if (sessionParts.size != 3 || sessionParts[0].isBlank() || sessionParts[1].isBlank()) {
            throw IllegalStateException("Your Student Portal session is unavailable. Open the app and sign in again.")
        }

        var accessToken = sessionParts[0]
        val enrollments = getJson("https://sigaaws.ifsc.edu.br/v1/matriculas", accessToken) {
            refreshCurrentSession(preferences).also { accessToken = it }
        }
            as? JSONArray ?: throw IllegalStateException("Could not read your enrollments.")
        if (enrollments.length() == 0) return@withContext "No enrollment was found for this account."
        val studentId = enrollments.optJSONObject(0)?.optInt("idDiscente", 0) ?: 0
        if (studentId <= 0) throw IllegalStateException("Could not identify your student enrollment.")

        val days = getJson("https://sigaaws.ifsc.edu.br/v1/horarios/$studentId", accessToken) {
            refreshCurrentSession(preferences).also { accessToken = it }
        }
            as? JSONArray ?: throw IllegalStateException("Could not read your class schedule.")

        val lines = mutableListOf<String>()
        for (dayIndex in 0 until days.length()) {
            val day = days.optJSONObject(dayIndex) ?: continue
            val classes = day.optJSONArray("horariosDisciplinas") ?: JSONArray()
            val dayClasses = mutableListOf<String>()
            for (classIndex in 0 until classes.length()) {
                val item = classes.optJSONObject(classIndex) ?: continue
                if (!item.optBoolean("ativo", false)) continue
                val name = item.optString("nomeDisciplina").takeIf { it.isNotBlank() } ?: continue
                val start = item.optString("inicio").takeIf { it.isNotBlank() } ?: "?"
                val end = item.optString("fim").takeIf { it.isNotBlank() } ?: "?"
                val location = item.optString("local").takeIf { it.isNotBlank() }
                dayClasses += buildString {
                    append("$start–$end: $name")
                    if (location != null) append(" ($location)")
                }
            }
            if (dayClasses.isNotEmpty()) {
                val label = day.optString("diaExtenso").takeIf { it.isNotBlank() } ?: "Day ${day.optInt("dia")}"
                lines += "$label:\n${dayClasses.joinToString("\n")}"
            }
        }
        if (lines.isEmpty()) "No active classes were found in your weekly schedule."
        else lines.joinToString("\n\n")
    }

    private fun getJson(url: String, initialToken: String, refresh: () -> String): Any {
        var response = request(url, "GET", initialToken)
        if (response.first == HttpURLConnection.HTTP_UNAUTHORIZED) {
            response = request(url, "GET", refresh())
        }
        if (response.first !in 200..299) {
            throw IllegalStateException(
                if (response.first == HttpURLConnection.HTTP_UNAUTHORIZED || response.first == HttpURLConnection.HTTP_FORBIDDEN)
                    "Your Student Portal session expired. Open the app and sign in again."
                else "Student Portal could not load your schedule (HTTP ${response.first}). Try again later."
            )
        }
        return try {
            org.json.JSONTokener(response.second).nextValue()
        } catch (_: Exception) {
            throw IllegalStateException("Student Portal returned an unreadable schedule response.")
        }
    }

    private fun refreshSession(preferences: android.content.SharedPreferences, refreshToken: String): String {
        val fields = "grant_type=refresh_token" +
            "&refresh_token=${encode(refreshToken)}" +
            "&client_id=${encode(CLIENT_ID)}" +
            "&client_secret=${encode(CLIENT_SECRET)}"
        val response = request(
            "https://autenticador.ifsc.edu.br/oauth/token",
            "POST",
            null,
            fields,
            "Basic ${android.util.Base64.encodeToString("$CLIENT_ID:$CLIENT_SECRET".toByteArray(), android.util.Base64.NO_WRAP)}",
        )
        if (response.first !in 200..299) {
            throw IllegalStateException("Your Student Portal session expired. Open the app and sign in again.")
        }
        val body = JSONObject(response.second)
        val accessToken = body.optString("access_token")
        val newRefreshToken = body.optString("refresh_token")
        val expiresIn = body.optLong("expires_in", 0)
        if (accessToken.isBlank() || newRefreshToken.isBlank() || expiresIn <= 0) {
            throw IllegalStateException("Could not renew your Student Portal session. Open the app and sign in again.")
        }
        val expiresAt = System.currentTimeMillis() + expiresIn * 1000
        preferences.edit()
            .putString("flutter.session_json", "$accessToken|$newRefreshToken|$expiresAt")
            .apply()
        return accessToken
    }

    private fun refreshCurrentSession(preferences: android.content.SharedPreferences): String {
        val current = preferences.getString("flutter.session_json", null)
            ?: throw IllegalStateException("Your Student Portal session expired. Open the app and sign in again.")
        val parts = current.split('|')
        if (parts.size != 3 || parts[1].isBlank()) {
            throw IllegalStateException("Your Student Portal session expired. Open the app and sign in again.")
        }
        return refreshSession(preferences, parts[1])
    }

    private fun request(
        url: String,
        method: String,
        token: String?,
        body: String? = null,
        authorization: String? = null,
    ): Pair<Int, String> {
        val connection = URL(url).openConnection() as HttpURLConnection
        try {
            connection.requestMethod = method
            connection.connectTimeout = 15_000
            connection.readTimeout = 20_000
            connection.setRequestProperty("Accept", "application/json")
            if (token != null) connection.setRequestProperty("Authorization", "Bearer $token")
            if (authorization != null) connection.setRequestProperty("Authorization", authorization)
            if (body != null) {
                connection.doOutput = true
                connection.setRequestProperty("Content-Type", "application/x-www-form-urlencoded; charset=utf-8")
                connection.outputStream.use { it.write(body.toByteArray(Charsets.UTF_8)) }
            }
            val status = connection.responseCode
            val stream = if (status in 200..299) connection.inputStream else connection.errorStream
            val response = stream?.bufferedReader()?.use { it.readText() }.orEmpty()
            return status to response
        } finally {
            connection.disconnect()
        }
    }

    private fun encode(value: String): String = URLEncoder.encode(value, Charsets.UTF_8.name())

    private companion object {
        const val CLIENT_ID = "de83467983dc5984bcac790e67900f0d2bc04b3a.dtic.ifsc.edu.br"
        // Provider-approved public mobile client value; app binaries are inspectable.
        const val CLIENT_SECRET = "UsjtQeNjysG4myP6"
    }
}
