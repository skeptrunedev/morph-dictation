plugins {
    id("com.android.application") version "8.12.3"
    id("org.jetbrains.kotlin.android") version "2.2.21"
}

android {
    namespace = "com.skeptrune.dictation"
    compileSdk = 36

    defaultConfig {
        applicationId = "com.skeptrune.dictation"
        minSdk = 31
        targetSdk = 36
        versionCode = 1
        versionName = "1.0"
        ndk { abiFilters += "arm64-v8a" }
        testInstrumentationRunner = "com.skeptrune.dictation.DeviceCheck"
    }

    val signingDir = file(System.getProperty("user.home") + "/.config/morph-dictation")
    if (signingDir.resolve("signing.p12").exists()) {
        val personal = signingConfigs.create("personal") {
            storeFile = signingDir.resolve("signing.p12")
            storePassword = signingDir.resolve("password").readText().trim()
            keyAlias = "dictation"
            keyPassword = storePassword
        }
        buildTypes.configureEach { signingConfig = personal }
    }

    testBuildType = providers.gradleProperty("deviceTestBuildType").orElse("debug").get()
    sourceSets.getByName("androidTest").assets.srcDir(layout.buildDirectory.dir("speechFixture"))
    testOptions.unitTests.isIncludeAndroidResources = true

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}
kotlin { jvmToolchain(17) }

dependencies {
    implementation("ai.moonshine:moonshine-voice:0.1.6") {
        exclude(group = "androidx.work")
        exclude(group = "com.google.android.material")
    }
    implementation("com.squareup.okhttp3:okhttp:4.12.0")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.10.2")
    testImplementation("junit:junit:4.13.2")
    testImplementation("org.robolectric:robolectric:4.18.1")
}
