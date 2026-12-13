import java.io.FileInputStream
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Permanent release signing: key.properties (storeFile, storePassword, keyAlias, keyPassword) is read from
// $CHAMELEON_KEY_PROPERTIES or android/key.properties. Neither the keystore nor its properties are ever
// committed; without them (CI, other dev machines) release builds fall back to debug signing.
val keyProperties = Properties().apply {
    val path = System.getenv("CHAMELEON_KEY_PROPERTIES")
    val f = if (!path.isNullOrBlank()) file(path) else rootProject.file("key.properties")
    if (f.exists()) FileInputStream(f).use { load(it) }
}
val hasReleaseKey = keyProperties.getProperty("storeFile")?.let { file(it).exists() } == true

android {
    namespace = "com.chameleon.chameleon_studio"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = "28.2.13676358" // installed on DANIEL256; avoids an NDK download

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        // Distinct from the Capacitor app (app.chameleon.caption) and from earlier native releases
        // (com.chameleon.chameleon_studio) so this build installs side by side. The Kotlin/JNI
        // namespace stays com.chameleon.chameleon_studio.
        applicationId = "com.chameleon.chameleon_studio.native"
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
        ndk { abiFilters += listOf("arm64-v8a") }
        externalNativeBuild { cmake { abiFilters("arm64-v8a") } }
    }

    // The C++20 core (repo root CMakeLists.txt) is compiled by the NDK into libchameleon_core.so
    // together with the JNI texture glue in src/main/cpp. All editing runs on the phone.
    externalNativeBuild {
        cmake {
            path = file("src/main/cpp/CMakeLists.txt")
            version = "3.22.1"
        }
    }

    packaging { jniLibs { excludes += listOf("lib/armeabi-v7a/**", "lib/x86_64/**", "lib/x86/**") } }

    signingConfigs {
        if (hasReleaseKey) {
            create("release") {
                storeFile = file(keyProperties.getProperty("storeFile"))
                storePassword = keyProperties.getProperty("storePassword")
                keyAlias = keyProperties.getProperty("keyAlias")
                keyPassword = keyProperties.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        release {
            signingConfig = if (hasReleaseKey) signingConfigs.getByName("release") else signingConfigs.getByName("debug")
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}
