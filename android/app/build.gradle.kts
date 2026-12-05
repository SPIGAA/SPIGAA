import java.io.FileInputStream
import java.util.Properties

plugins {
    id("com.android.application")
    id("com.google.devtools.ksp")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Release signing is read from android/key.properties, which CI creates from repository
// secrets. A local build without the file keeps using the debug key so `flutter run
// --release` still works; CI verifies the finished APK's certificate.
val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (keystorePropertiesFile.exists()) {
    FileInputStream(keystorePropertiesFile).use { keystoreProperties.load(it) }
}
val requiredSigningProperties = listOf("keyAlias", "keyPassword", "storeFile", "storePassword")
val hasReleaseSigning =
    keystorePropertiesFile.exists() &&
        requiredSigningProperties.all {
            !keystoreProperties.getProperty(it).isNullOrBlank()
        }
if (keystorePropertiesFile.exists() && !hasReleaseSigning) {
    logger.warn(
        "android/key.properties exists but is incomplete; release builds will use the debug key.",
    )
}

android {
    namespace = "com.SPIGAA.SPIGAA"
    // Current AppFunctions alpha requires Android API 37 at compile time.
    compileSdk = maxOf(flutter.compileSdkVersion, 37)
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    buildFeatures {
        buildConfig = true
        resValues = true
    }

    defaultConfig {
        // Base configuration shared by both flavors. The actual applicationId is set per-flavor.
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    flavorDimensions += "channel"
    productFlavors {
        create("stable") {
            dimension = "channel"
            applicationId = "com.SPIGAA.SPIGAA"
            // Manifest URL is passed via --dart-define at build time.
            // Stable: https://github.com/SPIGAA/SPIGAA/releases/latest/download/update-android.json
            buildConfigField("String", "UPDATE_MANIFEST_URL",
                "\"https://github.com/SPIGAA/SPIGAA/releases/latest/download/update-android.json\"")
            resValue("string", "app_name", "SPIGAA")
        }
        create("experimental") {
            dimension = "channel"
            applicationId = "com.SPIGAA.SPIGAA.dev"
            // Experimental uses a fixed release asset URL (not /latest/).
            buildConfigField("String", "UPDATE_MANIFEST_URL",
                "\"https://github.com/SPIGAA/SPIGAA/releases/download/experimental/update-android.json\"")
            resValue("string", "app_name", "SPIGAA Dev")
            // Distinct launcher icon for Experimental is provided via src/experimental/res/
        }
    }

    signingConfigs {
        if (hasReleaseSigning) {
            create("release") {
                keyAlias = keystoreProperties.getProperty("keyAlias")
                keyPassword = keystoreProperties.getProperty("keyPassword")
                // Resolve relative paths against android/, where key.properties lives.
                storeFile = rootProject.file(keystoreProperties.getProperty("storeFile")!!)
                storePassword = keystoreProperties.getProperty("storePassword")
            }
        }
    }

    buildTypes {
        release {
            signingConfig =
                if (hasReleaseSigning) {
                    signingConfigs.getByName("release")
                } else {
                    // Local-only fallback. CI is expected to provide key.properties and
                    // fails the build if the APK is still signed with this key.
                    signingConfigs.getByName("debug")
                }
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
        // AppFunctions' KSP compiler uses Resolver.getModuleName() as part of
        // generated Kotlin identifiers; AGP 9's default variant name contains ':'.
        moduleName = "student_portal"
    }
}

flutter {
    source = "../.."
}

dependencies {
    implementation("androidx.appfunctions:appfunctions:1.0.0-alpha13")
    ksp("androidx.appfunctions:appfunctions-compiler:1.0.0-alpha13")
}
