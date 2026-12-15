plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
}

android {
    namespace = "com.pomme2t3rr3.odindrop"
    compileSdk = 35

    defaultConfig {
        applicationId = "com.pomme2t3rr3.odindrop"
        minSdk = 26
        targetSdk = 34
        versionCode = 1
        versionName = "0.1.0-beta.1"
    }

    buildFeatures {
        buildConfig = true
    }

    buildTypes {
        release {
            isMinifyEnabled = false
        }
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions {
        jvmTarget = "17"
    }
}

dependencies {
    // aucune dependance externe : l'app n'utilise que le SDK Android
}

