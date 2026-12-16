pluginManagement {
    repositories {
        google {
            content {
                includeGroupByRegex("com\\.android.*")
                includeGroupByRegex("com\\.google.*")
                includeGroupByRegex("androidx.*")
            }
        }
        mavenCentral()
        gradlePluginPortal()
    }
}

dependencyResolutionManagement {
    repositoriesMode.set(RepositoriesMode.PREFER_SETTINGS)
    val flutterStorageUrl = System.getenv("FLUTTER_STORAGE_BASE_URL") ?: "https://storage.googleapis.com"
    repositories {
        google()
        mavenCentral()
        maven("$flutterStorageUrl/download.flutter.io")
        // Milestone 12 Part 4: libadb-android (optional Wireless Debugging
        // Virtual Display) is published via JitPack.
        maven("https://jitpack.io")
    }
}

rootProject.name = "OpenMausBot"
include(":app")
// Source integration keeps the Dart module editable and builds its AOT ARM64
// library into the same APK as the existing Android runtime.
apply(from = File(settingsDir, "flutter_module/.android/include_flutter.groovy"))
