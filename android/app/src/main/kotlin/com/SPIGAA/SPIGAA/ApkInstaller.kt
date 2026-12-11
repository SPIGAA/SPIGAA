package com.SPIGAA.SPIGAA

import android.content.ActivityNotFoundException
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.security.MessageDigest

class ApkInstaller(private val activity: MainActivity) : MethodChannel.MethodCallHandler {
    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "canInstallPackages" -> result.success(canInstallPackages())
            "getInstalledInfo" -> result.success(getInstalledInfo())
            "getSupportedAbis" -> result.success(Build.SUPPORTED_ABIS.toList())
            "openInstallSettings" -> {
                try {
                    openInstallSettings()
                    result.success(null)
                } catch (e: ApkInstallException) {
                    result.error(e.code, e.message, null)
                } catch (e: Exception) {
                    result.error("SETTINGS_UNAVAILABLE", e.message, null)
                }
            }
            "install" -> {
                val path = call.argument<String>("path")
                if (path.isNullOrBlank()) {
                    result.error("BAD_APK", "Missing APK path.", null)
                    return
                }
                try {
                    install(path)
                    result.success(null)
                } catch (e: ApkInstallException) {
                    result.error(e.code, e.message, null)
                } catch (e: Exception) {
                    result.error("IO", e.message, null)
                }
            }
            else -> result.notImplemented()
        }
    }

    private fun canInstallPackages(): Boolean {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            activity.packageManager.canRequestPackageInstalls()
        } else {
            true
        }
    }

    private fun getInstalledInfo(): Map<String, Any?> {
        val pm = activity.packageManager
        val pkg = activity.packageName
        val info = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            pm.getPackageInfo(pkg, PackageManager.PackageInfoFlags.of(0))
        } else {
            @Suppress("DEPRECATION")
            pm.getPackageInfo(pkg, 0)
        }
        val versionCode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            info.longVersionCode.toInt()
        } else {
            @Suppress("DEPRECATION")
            info.versionCode
        }
        return mapOf(
            "packageName" to pkg,
            "versionName" to (info.versionName ?: ""),
            "versionCode" to versionCode,
        )
    }

    private fun openInstallSettings() {
        // Unknown-sources authorization exists from Android 8.0 (API 26).
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        // Use the activity's real package name so Stable and Experimental each
        // open their own per-app authorization page.
        val intent = Intent(
            Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
            Uri.parse("package:${activity.packageName}"),
        )
        try {
            activity.startActivity(intent)
        } catch (e: ActivityNotFoundException) {
            throw ApkInstallException(
                "SETTINGS_UNAVAILABLE",
                "No settings activity handles unknown-app-source permissions.",
            )
        } catch (e: SecurityException) {
            throw ApkInstallException(
                "SETTINGS_UNAVAILABLE",
                "Not allowed to open the unknown-app-source settings.",
            )
        }
    }

    private fun install(path: String) {
        android.util.Log.d("ApkInstaller", "Installing APK: $path")
        val file = File(path)
        if (!file.exists() || !file.isFile) {
            android.util.Log.e("ApkInstaller", "APK file does not exist: $path")
            throw ApkInstallException("BAD_APK", "APK file does not exist.")
        }

        // Attempt installation directly; the system will prompt for permission if needed
        verifyPackageAndSignature(file)

        val uri = FileProvider.getUriForFile(
            activity,
            "${activity.packageName}.fileprovider",
            file,
        )
        android.util.Log.d("ApkInstaller", "FileProvider URI: $uri")
        val intent = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(uri, "application/vnd.android.package-archive")
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        try {
            activity.startActivity(intent)
            android.util.Log.d("ApkInstaller", "startActivity called")
        } catch (e: SecurityException) {
            android.util.Log.e("ApkInstaller", "SecurityException: ${e.message}")
            throw ApkInstallException("PERMISSION", "Install unknown apps permission is required.")
        } catch (e: ActivityNotFoundException) {
            android.util.Log.e("ApkInstaller", "ActivityNotFoundException: ${e.message}")
            throw ApkInstallException("INSTALL_FAILED", "No installer activity found.")
        }
    }

    private fun verifyPackageAndSignature(file: File) {
        val pm = activity.packageManager
        val packageName = activity.packageName

        val archiveFlags = signingFlags()
        val archive = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            pm.getPackageArchiveInfo(
                file.path,
                PackageManager.PackageInfoFlags.of(archiveFlags.toLong()),
            )
        } else {
            @Suppress("DEPRECATION")
            pm.getPackageArchiveInfo(file.path, archiveFlags)
        } ?: throw ApkInstallException("BAD_APK", "Could not read APK package info.")

        if (archive.packageName != packageName) {
            android.util.Log.e(
                "ApkInstaller",
                "Package mismatch: archive=${archive.packageName} installed=$packageName",
            )
            throw ApkInstallException("BAD_APK", "APK package does not match installed app.")
        }

        val installed = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            pm.getPackageInfo(packageName, PackageManager.PackageInfoFlags.of(archiveFlags.toLong()))
        } else {
            @Suppress("DEPRECATION")
            pm.getPackageInfo(packageName, archiveFlags)
        }

        val archiveCerts = signingDigests(archive)
        val installedCerts = signingDigests(installed)
        if (archiveCerts.isEmpty() || installedCerts.isEmpty() || archiveCerts != installedCerts) {
            android.util.Log.e(
                "ApkInstaller",
                "Signature check failed: archive=$archiveCerts installed=$installedCerts",
            )
            throw ApkInstallException("SIGNATURE_MISMATCH", "APK signing certificate does not match.")
        }
    }

    private fun signingFlags(): Int {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            // Ask for the legacy certificate list as well: on Android 10 an
            // archive parsed with GET_SIGNING_CERTIFICATES alone comes back
            // with an empty signingInfo, which made every downloaded update
            // fail verification before the installer could run.
            @Suppress("DEPRECATION")
            PackageManager.GET_SIGNING_CERTIFICATES or PackageManager.GET_SIGNATURES
        } else {
            @Suppress("DEPRECATION")
            PackageManager.GET_SIGNATURES
        }
    }

    private fun signingDigests(info: android.content.pm.PackageInfo): Set<String> {
        val certs = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            // Compare the certificates that actually signed each APK.
            //
            // `signingCertificateHistory` must not be used here: for a package
            // archive (getPackageArchiveInfo) on Android 10 it is empty even
            // when the APK is correctly v2-signed. Rotated keys still match
            // because the archive is always signed with the current
            // certificate, which is what the current signers report.
            val signers = info.signingInfo?.apkContentsSigners
            if (!signers.isNullOrEmpty()) {
                signers
            } else {
                @Suppress("DEPRECATION")
                info.signatures ?: return emptySet()
            }
        } else {
            @Suppress("DEPRECATION")
            info.signatures ?: return emptySet()
        }
        return certs.map { cert ->
            MessageDigest.getInstance("SHA-256").digest(cert.toByteArray())
                .joinToString("") { b -> "%02x".format(b) }
        }.toSet()
    }

    companion object {
        const val CHANNEL = "spigaa/apk_installer"

        fun register(flutterEngine: FlutterEngine, activity: MainActivity) {
            MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
                .setMethodCallHandler(ApkInstaller(activity))
        }
    }

    private class ApkInstallException(val code: String, message: String) : Exception(message)
}
