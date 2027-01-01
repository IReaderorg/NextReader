plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val readerTarget = providers.gradleProperty("target").orNull?.replace('\\', '/').orEmpty()
val omniraNano = providers.gradleProperty("omniraNano").orNull == "true"
val flutterRoot = rootProject.projectDir.parentFile
val readerEntrypoint = readerTarget.isEmpty() ||
    flutterRoot.resolve(readerTarget).canonicalFile == flutterRoot.resolve("lib/main.dart").canonicalFile
val renderProbe = Regex("""(?:^|/)performance_test/render_probe\.dart$""").containsMatchIn(readerTarget)

val startupProbe = Regex("""(?:^|/)performance_test/startup_probe\.dart$""").containsMatchIn(readerTarget)

val speechOwner = providers.environmentVariable("OMNIRA_SPEECH_ID").orNull.orEmpty()
val downloadOwner = providers.environmentVariable("OMNIRA_DOWNLOAD_ID").orNull.orEmpty()
val integrationTarget = Regex("""(?:^|/)integration_test/android_probe\.dart$""").containsMatchIn(readerTarget)
val downloadTarget = Regex("""(?:^|/)integration_test/android_download_probe\.dart$""").containsMatchIn(readerTarget)
require(downloadTarget == downloadOwner.isNotEmpty() &&
    (!downloadTarget || downloadOwner.matches(Regex("[a-f0-9]{32}")))
) { "Invalid download probe target." }
if (speechOwner.isNotEmpty()) {
    require(speechOwner.matches(Regex("[a-f0-9]{32}")) && integrationTarget) {
        "Invalid silent speech probe target."
    }
}

android {
    namespace = "dev.omnira.app"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion
    sourceSets.getByName("main").java.srcDir(
        if (omniraNano) "src/nano/kotlin" else "src/basic/kotlin"
    )

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    packaging {
        jniLibs {
            // Compress native libraries in direct-download APKs (~58% smaller downloads).
            useLegacyPackaging = true
        }
    }

    defaultConfig {
        // Plugins may supply native binaries for more ABIs than Flutter and
        // the Rust hook built. Only advertise complete targets in a single APK.
        val targets = providers.gradleProperty("target-platform").orNull
        if (!targets.isNullOrBlank() && !splits.abi.isEnable) {
            val flutterAbis = targets.split(',').map {
                when (it) {
                    "android-arm" -> "armeabi-v7a"
                    "android-arm64" -> "arm64-v8a"
                    "android-x64" -> "x86_64"
                    else -> error("Unsupported Flutter Android target: $it")
                }
            }
            ndk.abiFilters.clear()
            ndk.abiFilters.addAll(flutterAbis)
        }
        applicationId = when {
            startupProbe -> "dev.omnira.app.probe.startup"
            renderProbe -> "dev.omnira.app.probe"
            else -> "dev.omnira.app"
        }
        if (startupProbe) {
            val owner = providers.environmentVariable("OMNIRA_STARTUP_ID").orNull.orEmpty()
            require(owner.matches(Regex("[a-f0-9]{32}"))) { "Missing startup identifier." }
            manifestPlaceholders["startupOwner"] = "startup-v1-$owner"
        }
        manifestPlaceholders["readerLabel"] = if (renderProbe || startupProbe) "Omnira tests" else "Omnira"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = if (omniraNano) maxOf(26, flutter.minSdkVersion) else flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        val pubspecMatch = Regex("""^version:\s*(\d+)\.(\d+)\.(\d+)\+(\d+)\s*$""", RegexOption.MULTILINE)
            .find(flutterRoot.resolve("pubspec.yaml").readText())
        val pubspecName = pubspecMatch?.let { "${it.groupValues[1]}.${it.groupValues[2]}.${it.groupValues[3]}" }
        val pubspecCode = pubspecMatch?.groupValues?.get(4)?.toIntOrNull()
        fun parseTriple(raw: String?): List<Int>? =
            Regex("""^v?(\d+)\.(\d+)\.(\d+)(?:[+-].*)?$""").matchEntire(raw?.trim().orEmpty())
                ?.groupValues?.drop(1)?.take(3)?.map { it.toInt() }
        val flutterTriple = parseTriple(flutter.versionName)
        val pubspecTriple = parseTriple(pubspecName)
        val staleVersionName = pubspecTriple != null && (flutterTriple == null ||
            flutterTriple.zip(pubspecTriple).firstOrNull { (a, b) -> a != b }?.let { (a, b) -> a < b } == true)
        versionCode = if (pubspecCode != null && flutter.versionCode < pubspecCode) pubspecCode else flutter.versionCode
        versionName = if (staleVersionName) pubspecName!! else flutter.versionName
    }

    // flutter test generates its own listener in build/test. Its path no
    // longer contains the original integration_test directory.
    val integration = readerTarget.contains("integration_test/") ||
        Regex("""(?:^|/)test/listener_\d+\.dart$""").containsMatchIn(readerTarget)
    buildTypes {
        debug {
            // A test runner must never replace the user's library or its grants.
            if (integration && !renderProbe) {
                applicationIdSuffix = when {
                    downloadTarget -> ".probe.jobs"
                    speechOwner.isNotEmpty() -> ".probe.voice"
                    else -> ".probe"
                }
                manifestPlaceholders["readerLabel"] = "Omnira tests"
            } else if (!renderProbe && !startupProbe) {
                // Keep debug installs side-by-side with production dev.omnira.app.
                applicationIdSuffix = ".debug"
                manifestPlaceholders["readerLabel"] = "Omnira Debug"
            }
        }
        release {
            // Distribute only after a separate release signing step.
            signingConfig = null
        }
    }
    if (downloadTarget) {
        sourceSets.getByName("debug").res.srcDir("src/startup/res")
        sourceSets.getByName("debug").manifest.srcFile("src/downloadProbe/AndroidManifest.xml")
        buildTypes.getByName("debug").manifestPlaceholders["downloadOwner"] = "download-v1-$downloadOwner"
    } else if (speechOwner.isNotEmpty()) {
        sourceSets.getByName("debug") {
            res.srcDir("src/startup/res")
            manifest.srcFile("src/speechProbe/AndroidManifest.xml")
            java.srcDir("src/speechProbe/kotlin")
        }
        buildTypes.getByName("debug").manifestPlaceholders["speechOwner"] = "speech-v1-$speechOwner"
    } else if (integrationTarget || renderProbe) {
        // Only the two synthetic, shell-launched entry points may present
        // their test window while the keyguard remains in force.
        sourceSets.configureEach {
            if (name == "debug" || (renderProbe && name == "profile")) {
                manifest.srcFile("src/integrationProbe/AndroidManifest.xml")
                res.srcDir("src/startup/res")
            }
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

if (downloadTarget || integrationTarget) {
    androidComponents.beforeVariants { if (it.buildType != "debug") it.enable = false }
} else if (startupProbe) {
    androidComponents.beforeVariants { if (it.buildType != "profile") it.enable = false }
} else if (!readerEntrypoint) {
    // Never ship a listener, development playground or probe under the reader ID.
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
    implementation("com.google.mlkit:translate:17.0.3")
    if (omniraNano) implementation("com.google.mlkit:genai-prompt:1.0.0")
    implementation("androidx.work:work-runtime:2.12.0")
    implementation("androidx.webkit:webkit:1.14.0")
    implementation("androidx.media3:media3-session:1.6.1")
    testImplementation("junit:junit:4.13.2")
}
