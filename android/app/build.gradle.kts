import java.net.URI

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("org.jetbrains.kotlin.plugin.compose")
    id("org.jetbrains.kotlin.plugin.serialization")
}

// Server addresses are not committed (the fork is public): CI passes repository
// variables. Empty primary = the login screen asks for an address.
val serverUrl: String = (System.getenv("MUSIK_SERVER_URL") ?: "").trim().trimEnd('/')
val fallbackUrl: String = (System.getenv("MUSIK_FALLBACK_URL") ?: "").trim().trimEnd('/')
val linkHost = sequenceOf(System.getenv("MUSIK_PUBLIC_BASE_URL"), serverUrl, fallbackUrl)
    .filterNotNull().mapNotNull { runCatching { URI(it) }.getOrNull() }
    .firstOrNull { it.scheme == "https" && it.host != null }?.host?.lowercase() ?: "musik.invalid"

// Every CI build gets a higher version code, so a new APK installs over the old one.
val runNumber: Int = System.getenv("GITHUB_RUN_NUMBER")?.toIntOrNull() ?: 1

// One permanent release key (GitHub Secrets → keystore file written by the workflow).
val keystorePath: String? = System.getenv("MUSIK_KEYSTORE")?.takeIf { it.isNotBlank() && file(it).exists() }

android {
    namespace = "app.musik.android"
    compileSdk = 35

    defaultConfig {
        applicationId = "app.musik.android"
        minSdk = 26
        targetSdk = 35
        versionCode = runNumber
        versionName = "0.1.$runNumber"
        manifestPlaceholders["musikLinkHost"] = linkHost
        buildConfigField("String", "LINK_HOST", "\"" + linkHost + "\"")
        buildConfigField("String", "SERVER_URL", "\"" + serverUrl.replace("\\", "\\\\").replace("\"", "\\\"") + "\"")
        buildConfigField("String", "FALLBACK_URL", "\"" + fallbackUrl.replace("\\", "\\\\").replace("\"", "\\\"") + "\"")
    }

    signingConfigs {
        if (keystorePath != null) {
            create("release") {
                storeFile = file(keystorePath)
                storePassword = System.getenv("MUSIK_KEYSTORE_PASSWORD")
                keyAlias = System.getenv("MUSIK_KEY_ALIAS")
                keyPassword = System.getenv("MUSIK_KEY_PASSWORD")?.takeIf { it.isNotEmpty() }
                    ?: System.getenv("MUSIK_KEYSTORE_PASSWORD")
            }
        }
    }

    buildTypes {
        release {
            isMinifyEnabled = false
            signingConfig = if (keystorePath != null) signingConfigs.getByName("release")
            else signingConfigs.getByName("debug")
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions {
        jvmTarget = "17"
    }
    buildFeatures {
        compose = true
        buildConfig = true
    }
    testOptions {
        unitTests.isIncludeAndroidResources = true
    }
    packaging {
        resources.excludes += "/META-INF/{AL2.0,LGPL2.1}"
    }
    lint {
        checkReleaseBuilds = false
        abortOnError = false
    }
}

dependencies {
    val composeBom = platform("androidx.compose:compose-bom:2024.12.01")
    implementation(composeBom)
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.ui:ui-graphics")
    implementation("androidx.compose.foundation:foundation")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.material:material-icons-extended")
    implementation("androidx.activity:activity-compose:1.9.3")
    implementation("androidx.core:core-ktx:1.15.0")
    implementation("androidx.lifecycle:lifecycle-runtime-compose:2.8.7")
    implementation("androidx.lifecycle:lifecycle-process:2.8.7")
    implementation("androidx.navigation:navigation-compose:2.8.5")

    val media3 = "1.5.1"
    implementation("androidx.media3:media3-exoplayer:$media3")
    implementation("androidx.media3:media3-session:$media3")
    implementation("androidx.media3:media3-datasource-okhttp:$media3")
    implementation("com.google.guava:guava:33.3.1-android")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-guava:1.9.0")

    implementation("com.squareup.okhttp3:okhttp:4.12.0")
    implementation("org.jetbrains.kotlinx:kotlinx-serialization-json:1.7.3")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.9.0")
    implementation("io.coil-kt:coil-compose:2.7.0")
    // Bundled person model works without an additional model download or Play Services.
    implementation("com.google.mlkit:segmentation-selfie:16.0.0-beta6")

    testImplementation("junit:junit:4.13.2")
    testImplementation("androidx.test:core:1.6.1")
    testImplementation("org.robolectric:robolectric:4.14.1")
    testImplementation("com.squareup.okhttp3:mockwebserver:4.12.0")
}

