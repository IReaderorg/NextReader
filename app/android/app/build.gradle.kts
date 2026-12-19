plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val readerTarget = providers.gradleProperty("target").orNull?.replace('\\', '/').orEmpty()
val renderProbe = Regex("""(?:^|/)performance_test/render_probe\.dart$""").containsMatchIn(readerTarget)

val startupProbe = Regex("""(?:^|/)performance_test/startup_probe\.dart$""").containsMatchIn(readerTarget)

android {
    namespace = "dev.nextreader.app"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {

        applicationId = when {
            startupProbe -> "dev.nextreader.app.probe.startup"
            renderProbe -> "dev.nextreader.app.probe"
            else -> "dev.nextreader.app"
        }
        if (startupProbe) {
            val owner = providers.environmentVariable("NEXTREADER_STARTUP_ID").orNull.orEmpty()
            require(owner.matches(Regex("[a-f0-9]{32}"))) { "Missing startup identifier." }
            manifestPlaceholders["startupOwner"] = "startup-v1-$owner"
        }
        manifestPlaceholders["readerLabel"] = if (renderProbe || startupProbe) "NextReader tests" else "NextReader"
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

    // flutter test generates its own listener in build/test. Its path no
    // longer contains the original integration_test directory.
    val integration = readerTarget.contains("integration_test/") ||
        Regex("""(?:^|/)test/listener_\d+\.dart$""").containsMatchIn(readerTarget)
    buildTypes {
        debug {
            // A test runner must never replace the user's library or its grants.
            if (integration && !renderProbe) {
                applicationIdSuffix = ".probe"
                manifestPlaceholders["readerLabel"] = "NextReader tests"
            }
        }
        release {
            // Distribute only after a separate release signing step.
            signingConfig = null
        }
    }
    if (startupProbe) {
        sourceSets.configureEach {
            if (name == "profile") {
                manifest.srcFile("src/startup/AndroidManifest.xml")
                java.srcDir("src/startup/kotlin")
                res.srcDir("src/startup/res")
            }
        }
    }
    if (renderProbe || startupProbe) {
        val probeSigner = signingConfigs.getByName("debug")
        buildTypes.configureEach {
            if (name == "profile") signingConfig = probeSigner
        }
    }
}

if (startupProbe) {
    androidComponents.beforeVariants { if (it.buildType != "profile") it.enable = false }
} else if (renderProbe) {
    androidComponents.beforeVariants(androidComponents.selector().withBuildType("release")) {
        it.enable = false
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

dependencies {
    implementation("androidx.media3:media3-session:1.6.1")
    testImplementation("junit:junit:4.13.2")
}
