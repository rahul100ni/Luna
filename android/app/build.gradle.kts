plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

if (file("google-services.json").exists()) {
    apply(plugin = "com.google.gms.google-services")
}

android {
    namespace = "app.vakya.luna"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = "30.0.16248370"

    compileOptions {
        isCoreLibraryDesugaringEnabled = true
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }


    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "app.vakya.luna"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        // Dart package versions have three components. Keep the Android patch label on local builds too.
        versionName = if (flutter.versionName == "1.2.24") "1.2.24.1" else flutter.versionName
    }

    packaging {
        jniLibs {
            useLegacyPackaging = true
        }
        resources {
            excludes += "/META-INF/{AL2.0,LGPL2.1}"
        }
    }

    signingConfigs {
        create("release") {
            storeFile = System.getenv("LUNA_KEYSTORE_PATH")?.let { file(it) }
            storePassword = System.getenv("LUNA_STORE_PASSWORD")
            keyAlias = System.getenv("LUNA_KEY_ALIAS")
            keyPassword = System.getenv("LUNA_KEY_PASSWORD")
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.getByName("release")
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
        }
    }

}





// Allow debug development without access to release credentials.
gradle.taskGraph.whenReady {
    val needsSigning = allTasks.any {
        it.project == project && it.name.contains("Release") && listOf("assemble", "bundle", "package", "validateSigning").any { prefix -> it.name.startsWith(prefix) }
    }
    if (needsSigning) {
        val config = android.signingConfigs.getByName("release")
        require(config.storeFile?.isFile == true && !config.storePassword.isNullOrBlank()
                && !config.keyAlias.isNullOrBlank() && !config.keyPassword.isNullOrBlank()) {
            "Release signing requires LUNA_KEYSTORE_PATH, LUNA_STORE_PASSWORD, LUNA_KEY_ALIAS and LUNA_KEY_PASSWORD."
        }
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
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
    implementation("androidx.core:core-splashscreen:1.0.1")
}


