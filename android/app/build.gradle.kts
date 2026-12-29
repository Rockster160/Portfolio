import java.util.Properties

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
}

// The version lives beside the project so `bin/tablet release` can raise it
// without editing Gradle code.
val versionProps = Properties().apply {
    rootProject.file("version.properties").inputStream().use { load(it) }
}

// The release key stays outside the repo (see bin/tablet). Without it a
// release build is left unsigned, which no tablet will install.
val keystoreProps = Properties().apply {
    val file = File(System.getProperty("user.home"), ".config/hearth/keystore.properties")
    if (file.exists()) file.inputStream().use { load(it) }
}

android {
    namespace = "com.ardesian.hearth"
    compileSdk = 35

    defaultConfig {
        applicationId = "com.ardesian.hearth"
        minSdk = 29
        targetSdk = 35
        versionCode = versionProps.getProperty("versionCode").toInt()
        versionName = versionProps.getProperty("versionName")
    }

    // Two apps from one shell. Hearth is the home's wall tablets, on the home
    // Wi-Fi with Home Assistant. Agenda is a shared calendar on a wall in
    // somebody else's house, with no Home Assistant: the page it shows keeps
    // itself current over the site's own socket.
    flavorDimensions += "app"
    productFlavors {
        create("hearth") {
            dimension = "app"
            applicationId = "com.ardesian.hearth"
            buildConfigField("String", "DEFAULT_START_URL", "\"https://familiar.ardesian.com/hearth\"")
            buildConfigField("String", "AGENT_NAME", "\"ArcanaHearth\"")
            buildConfigField("String", "UPDATE_PATH", "\"/hearth_app\"")
            buildConfigField("boolean", "ALWAYS_ON", "false")
            manifestPlaceholders["appIcon"] = "@android:drawable/sym_def_app_icon"
        }
        create("agenda") {
            dimension = "app"
            applicationId = "com.ardesian.agenda"
            buildConfigField("String", "DEFAULT_START_URL", "\"https://ardesian.com/calendar\"")
            buildConfigField("String", "AGENT_NAME", "\"ArcanaAgenda\"")
            buildConfigField("String", "UPDATE_PATH", "\"/agenda_app\"")
            buildConfigField("boolean", "ALWAYS_ON", "true")
            manifestPlaceholders["appIcon"] = "@mipmap/ic_launcher"
        }
    }

    signingConfigs {
        if (keystoreProps.getProperty("storeFile") != null) {
            create("release") {
                storeFile = file(keystoreProps.getProperty("storeFile"))
                storePassword = keystoreProps.getProperty("storePassword")
                keyAlias = keystoreProps.getProperty("keyAlias")
                keyPassword = keystoreProps.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        release {
            isMinifyEnabled = false
            signingConfig = signingConfigs.findByName("release")
        }
    }

    buildFeatures {
        buildConfig = true
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = "17"
    }

    testOptions {
        unitTests.isReturnDefaultValues = true
    }
}

dependencies {
    implementation("androidx.core:core-ktx:1.13.1")
    implementation("com.squareup.okhttp3:okhttp:4.12.0")
    implementation("org.eclipse.paho:org.eclipse.paho.client.mqttv3:1.2.5")
    testImplementation("junit:junit:4.13.2")
    testImplementation("org.json:json:20240303")
}
