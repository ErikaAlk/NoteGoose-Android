plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.plugin.compose")
}

android {
    namespace = "click.erikaalk.notegoose"
    compileSdk { version = release(37) { minorApiLevel = 0 } }
    ndkVersion = "28.2.13676358"
    defaultConfig {
        applicationId = "click.erikaalk.notegoose"
        minSdk = 35
        targetSdk = 37
        versionCode = 1
        versionName = "0.1.0"
        ndk { abiFilters += listOf("arm64-v8a", "x86_64") }
        externalNativeBuild.cmake {
            arguments += "-DANDROID_STL=c++_static"
            providers.gradleProperty("inkArchives").orNull?.let { arguments += "-DINK_ARCHIVES=$it" }
        }
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    buildFeatures {
        compose = true
        aidl = true
    }
    externalNativeBuild.cmake {
        path = file("src/main/cpp/CMakeLists.txt")
        version = "3.31.6"
        buildStagingDirectory = rootProject.file(".cxx")
    }
    sourceSets["main"].assets.directories.add("../../Vendor/Notices")
    sourceSets["androidTest"].assets.directories.add("../../Examples")
}

dependencies {
    implementation("click.erikaalk.coloroskit:kit")
    implementation("androidx.activity:activity-compose:1.13.0")
    implementation("androidx.lifecycle:lifecycle-viewmodel-compose:2.11.0")
    implementation("androidx.recyclerview:recyclerview:1.4.0")
    implementation("androidx.sqlite:sqlite-bundled:2.7.1")
    implementation("com.googlecode.plist:dd-plist:1.32.0")
    implementation("com.tom-roush:pdfbox-android:2.0.27.0")
    implementation("dev.ffmpegkit-maintained:ffmpeg-kit-min:8.1.9")
    implementation("com.google.mlkit:text-recognition-chinese:16.0.1")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-play-services:1.10.2")
    androidTestImplementation("androidx.test.ext:junit:1.3.0")
    androidTestImplementation("androidx.test:runner:1.7.0")
}
