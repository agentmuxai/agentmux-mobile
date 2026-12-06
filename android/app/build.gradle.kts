import java.util.Properties
import java.io.FileInputStream

plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Push notifications need a Firebase project's google-services.json in this
// folder. Without it the build still succeeds and the app says notifications
// are not available in this build; the file is not kept in the repository.
if (file("google-services.json").exists()) {
    apply(plugin = "com.google.gms.google-services")
}

// Populated by CI (release-android.yml decodes the keystore + writes this file)
// or by a developer locally for a one-off signed build. Absent by default, so
// plain `flutter run --release` keeps working unsigned-for-release (falls
// back to the debug key below) without anyone needing a real keystore.
val keystorePropertiesFile = rootProject.file("key.properties")
val keystoreProperties = Properties()
val hasReleaseSigning = keystorePropertiesFile.exists()
if (hasReleaseSigning) {
    keystoreProperties.load(FileInputStream(keystorePropertiesFile))
}

android {
    namespace = "com.agentmux.agentmux_mobile"
    compileSdk = 36
    ndkVersion = "28.2.13676358"

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_11
        targetCompatibility = JavaVersion.VERSION_11
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_11.toString()
    }

    defaultConfig {
        // Permanent once uploaded to Google Play. Matches the iOS bundle id (ai.agentmux.mobile); the
        // Kotlin package (namespace above) is a separate name and stays.
        applicationId = "ai.agentmux.mobile"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (hasReleaseSigning) {
            create("release") {
                keyAlias = keystoreProperties["keyAlias"] as String
                keyPassword = keystoreProperties["keyPassword"] as String
                storeFile = file(keystoreProperties["storeFile"] as String)
                storePassword = keystoreProperties["storePassword"] as String
            }
        }
    }

    buildTypes {
        release {
            // Real release signing when key.properties is present (CI, or a
            // developer building a one-off signed release locally);
            // otherwise falls back to the debug key so `flutter run
            // --release` keeps working with zero setup. A debug-signed
            // build cannot be uploaded to Play — see release-android.yml.
            signingConfig = if (hasReleaseSigning) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
        }
    }
}

dependencies {
    // Receives pushes (AmxMessagingService.kt). Needs no Firebase config to compile.
    implementation(platform("com.google.firebase:firebase-bom:33.7.0"))
    implementation("com.google.firebase:firebase-messaging")
}

flutter {
    source = "../.."
}
