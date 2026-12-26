import org.jetbrains.kotlin.gradle.dsl.JvmTarget

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
}

val mozeRuntimeProfile = providers.gradleProperty("mozeReleaseProfile").orElse("community-byo").get()
require(mozeRuntimeProfile == "community-byo") { "Invalid Moze runtime profile" }
val mozeByoOnly = mozeRuntimeProfile == "community-byo"

android {
    namespace = "com.openmausbot.android"
    // 36: Notification.ProgressStyle / setShortCriticalText (Live Updates) and
    // the API-36 media permissions; platforms/android-36 is installed locally.
    compileSdk = 36
    // Pin NDK r28c so :app:stripReleaseDebugSymbols actually strips libflutter.so / libapp.so.
    ndkVersion = "28.2.13676358"

    defaultConfig {
        applicationId = "app.moze.community.android"
        buildConfigField("int", "LOOPBACK_PORT", "8802")
        buildConfigField("boolean", "BYO_LOCAL_LLM_ONLY", mozeByoOnly.toString())
        buildConfigField("boolean", "TERMINAL_ONLY_OPTIONAL_CLI", mozeByoOnly.toString())
        val mozeCommitFromGit = runCatching {
            val proc = ProcessBuilder("git", "-C", rootDir.parentFile.absolutePath, "rev-parse", "HEAD")
                .redirectErrorStream(true)
                .start()
            val text = proc.inputStream.bufferedReader().readText().trim()
            if (proc.waitFor() == 0 && text.matches(Regex("[0-9a-fA-F]{40}"))) text.lowercase() else ""
        }.getOrDefault("")
        val mozeCommit = System.getenv("MOZE_SOURCE_COMMIT")
            ?.takeIf { it.matches(Regex("[0-9a-fA-F]{7,40}")) }
            ?: mozeCommitFromGit
        buildConfigField("String", "MOZE_GIT_COMMIT", "\"$mozeCommit\"")
        resValue("string", "moze_application_id", applicationId!!)
        minSdk = 26
        targetSdk = 36
        // The local server uses this version to invalidate cached model catalogs across APK upgrades.
        versionCode = 1000
        versionName = "1.0.0"

        // One ABI: every native artifact staged under jniLibs is aarch64.
        ndk {
            abiFilters += listOf("arm64-v8a")
        }
    }

    buildTypes {
        debug {
            isMinifyEnabled = false
            isJniDebuggable = false
        }
        release {
            isMinifyEnabled = false
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
            // Local device testing: sign release builds with the same debug
            // keystore so `assembleRelease` produces an installable APK that
            // upgrades the debug install in place.
            if (!mozeByoOnly) signingConfig = signingConfigs.getByName("debug")
        }
    }

    // PackageManager extracts the .so files into nativeLibraryDir, the only
    // place Android's W^X policy lets this app execve() a binary from.
    packaging {
        jniLibs {
            useLegacyPackaging = true
        }
    }

    // AAPT's default ignore list drops every dotfile and every directory whose
    // name starts with "_" (`<dir>_*`). npm packages rely on both:
    // @swc/helpers/_/... and @anthropic-ai/sdk/_vendor/... are real imports.
    // Keep the hygiene entries (VCS droppings, OS metadata) and drop the two
    // that would break the harnesses.
    androidResources {
        ignoreAssetsPattern = "!.svn:!.git:!CVS:!thumbs.db:!picasa.ini:!*~"
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    buildFeatures {
        buildConfig = true
    }

    // Allow explicitly chosen Macs (comma-separated private IPv4s) in a local
    // release build; never the whole LAN or the public internet.
    providers.gradleProperty("mozeCompanionLanHost").orNull?.let { raw ->
        val hosts = raw.split(",").map { it.trim() }.filter { it.isNotEmpty() }
        require(hosts.isNotEmpty()) { "mozeCompanionLanHost must name at least one private IPv4 address" }
        hosts.forEach { host ->
            val octets = host.split(".").map { it.toIntOrNull() ?: -1 }
            require(octets.size == 4 && octets.all { it in 0..255 } && octets.joinToString(".") == host &&
                (octets[0] == 10 || octets[0] == 172 && octets[1] in 16..31 ||
                    octets[0] == 192 && octets[1] == 168)) {
                "mozeCompanionLanHost must list only private IPv4 addresses"
            }
        }
        val overlay = layout.buildDirectory.dir("generated/mozeCompanionNetwork").get().asFile
        val configPath = "xml/network_security_config.xml"
        val base = file("src/main/res/$configPath").readText()
        val config = overlay.resolve(configPath)
        config.parentFile.mkdirs()
        val domains = hosts.joinToString("") { "        <domain includeSubdomains=\"false\">$it</domain>\n" }
        config.writeText(base.replace(
            "    </domain-config>",
            domains + "    </domain-config>",
        ))
        sourceSets.getByName("release").res.srcDir(overlay)
    }

    lint {
        abortOnError = false
    }
}

kotlin {
    compilerOptions {
        jvmTarget.set(JvmTarget.JVM_17)
    }
}

dependencies {
    implementation("androidx.core:core-ktx:1.13.1")
    implementation("androidx.activity:activity-ktx:1.10.1")
    implementation("androidx.camera:camera-camera2:1.5.3")
    implementation("androidx.camera:camera-lifecycle:1.5.3")
    implementation("androidx.camera:camera-view:1.5.3")
    implementation("com.google.mlkit:barcode-scanning:17.3.0")
    // Moze 0.7.0: bundled on-device Chinese OCR (no network/paid OCR). Falls back to manual entry when unavailable.
    implementation("com.google.mlkit:text-recognition-chinese:16.0.1")
    // Native Material 3 components for the View based shell and chat surfaces.
    implementation("com.google.android.material:material:1.12.0")
    // Flutter module provides the production Material 3 app shell and screens.
    implementation(project(":flutter"))
    // WebViewCompat.addDocumentStartJavaScript: window.ogb must exist before
    // Vite's module scripts execute.
    implementation("androidx.webkit:webkit:1.11.0")
    implementation("androidx.dynamicanimation:dynamicanimation:1.0.0")
    implementation("androidx.exifinterface:exifinterface:1.3.7")
    // ADB client (JitPack) and custom Conscrypt (TLS v1.3 for adbd,
    // 16KB-aligned arm64 .so). The ADB RSA cert is minted with a built-in
    // public-API DER encoder (the old sun-security-android fork is
    // hidden-API surface and was removed in M12).
    implementation("com.github.MuntashirAkon:libadb-android:3.1.1")
    implementation("org.conscrypt:conscrypt-android:2.5.3")
}

// A version bump alone cannot make an old generated runtime safe for Release.
val verifyMozeReleaseRuntime by tasks.registering(Exec::class) {
    workingDir(rootProject.projectDir)
    commandLine("python3", "scripts/release-runtime.py", "android", "--profile", mozeRuntimeProfile)
}
tasks.matching { it.name == "preReleaseBuild" || it.name == "mergeReleaseAssets" }
    .configureEach { dependsOn(verifyMozeReleaseRuntime) }

if (mozeByoOnly) {
    val communityArtifactExclusion by tasks.registering {
        doLast {
            val candidates = layout.buildDirectory.dir("outputs/apk/release").get().asFile
                .listFiles { file -> file.isFile && file.extension == "apk" }.orEmpty()
            check(candidates.size == 1) { "Community artifact audit requires exactly one fresh Release APK" }
            project.exec {
                workingDir(rootProject.projectDir)
                commandLine("python3", "scripts/community-runtime.py", "archive-exclusion",
                    candidates.single().absolutePath)
            }.assertNormalExitValue()
        }
    }
    tasks.matching { it.name == "assembleRelease" }.configureEach {
        finalizedBy(communityArtifactExclusion)
    }
}
