plugins {
    id("com.android.application")
    kotlin("android")
    kotlin("plugin.serialization")
    kotlin("plugin.compose")
}

// The desktop app's version: they're released together.
val appVersion = Regex("^version = \"(\\d+)\\.(\\d+)\\.(\\d+)\"", RegexOption.MULTILINE)
    .find(rootDir.resolve("../Cargo.toml").readText())!!.groupValues.drop(1).map { it.toInt() }

// The key releases are signed with, from the environment: see README.md. Without it, builds
// are signed with this computer's debug key, for trying out.
val keystore: String? = System.getenv("ANDROID_KEYSTORE")?.takeIf { it.isNotEmpty() }

android {
    namespace = "music.reiners.app"
    compileSdk = 35

    defaultConfig {
        applicationId = "music.reiners.app"
        minSdk = 26
        targetSdk = 35
        versionName = appVersion.joinToString(".")
        versionCode = appVersion.let { (major, minor, patch) -> major * 1_000_000 + minor * 1_000 + patch }
        manifestPlaceholders["googleScheme"] = providers.gradleProperty("reiners.googleScheme").get()
    }

    signingConfigs {
        if (keystore != null) create("release") {
            storeFile = file(keystore)
            storePassword = System.getenv("ANDROID_KEYSTORE_PASSWORD")
            keyAlias = "reiners-music"
            keyPassword = System.getenv("ANDROID_KEYSTORE_PASSWORD")
        }
    }

    buildTypes {
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
            signingConfig = signingConfigs.getByName(if (keystore != null) "release" else "debug")
        }
    }

    buildFeatures { compose = true }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    packaging { resources.excludes += "/META-INF/{AL2.0,LGPL2.1}" }
    // Nothing for Google to read in the app.
    dependenciesInfo {
        includeInApk = false
        includeInBundle = false
    }
}

kotlin { jvmToolchain(17) }

dependencies {
    implementation(project(":link"))
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.9.0")

    implementation(platform("androidx.compose:compose-bom:2024.12.01"))
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.material:material-icons-extended")
    implementation("androidx.activity:activity-compose:1.9.3")
    implementation("androidx.browser:browser:1.8.0")
    implementation("io.coil-kt.coil3:coil-compose:3.0.4")
    implementation("io.coil-kt.coil3:coil-network-okhttp:3.0.4")

    implementation("androidx.media3:media3-exoplayer:1.5.1")
    implementation("androidx.media3:media3-session:1.5.1")

    implementation("com.journeyapps:zxing-android-embedded:4.3.0")

    testImplementation("junit:junit:4.13.2")
    testImplementation("com.squareup.okhttp3:mockwebserver:4.12.0")
}
