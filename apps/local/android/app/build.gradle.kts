plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.asodya.annotations"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_17.toString()
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.asodya.annotations"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    val releaseKeystorePath = System.getenv("ANNOTATIONS_RELEASE_KEYSTORE_PATH")
    val releaseKeystorePassword = System.getenv("ANNOTATIONS_RELEASE_KEYSTORE_PASSWORD")
    val releaseKeyAlias = System.getenv("ANNOTATIONS_RELEASE_KEY_ALIAS")
    val releaseKeyPassword = System.getenv("ANNOTATIONS_RELEASE_KEY_PASSWORD")
    val hasReleaseSigning = !releaseKeystorePath.isNullOrBlank() &&
        !releaseKeystorePassword.isNullOrBlank() &&
        !releaseKeyAlias.isNullOrBlank() &&
        !releaseKeyPassword.isNullOrBlank() &&
        file(releaseKeystorePath!!).isFile

    dependenciesInfo {
        includeInApk = false
        includeInBundle = false
    }

    signingConfigs {
        if (hasReleaseSigning) {
            create("release") {
                storeFile = file(releaseKeystorePath!!)
                storePassword = releaseKeystorePassword
                keyAlias = releaseKeyAlias
                keyPassword = releaseKeyPassword
                enableV1Signing = true
                enableV2Signing = true
                enableV3Signing = true
            }
        }
    }

    buildTypes {
        release {
            if (hasReleaseSigning) {
                signingConfig = signingConfigs.getByName("release")
            } else {
                signingConfig = null
                tasks.matching {
                    it.name.contains("Release", ignoreCase = true) &&
                        (it.name.startsWith("assemble") || it.name.startsWith("bundle"))
                }.configureEach {
                    doFirst {
                        throw GradleException(
                            "Release builds require ANNOTATIONS_RELEASE_KEYSTORE_PATH, " +
                                "ANNOTATIONS_RELEASE_KEYSTORE_PASSWORD, " +
                                "ANNOTATIONS_RELEASE_KEY_ALIAS, and " +
                                "ANNOTATIONS_RELEASE_KEY_PASSWORD. " +
                                "Debug signing for release builds is forbidden."
                        )
                    }
                }
            }
        }
    }
}

flutter {
    source = "../.."
}

val buildKrillaAndroid by tasks.registering {
    val repoRoot = file("../../../..")
    val crateDir = file("../../../../native/pdf_krilla")
    val script = file("../../../../scripts/build_pdf_krilla.sh")
    val jniDir = file("src/main/jniLibs")
    inputs.files(file("$crateDir/Cargo.toml"), file("$crateDir/src/lib.rs"), script)
    outputs.dir(jniDir)
    doLast {
        exec {
            workingDir = repoRoot
            environment("ANDROID_NDK_ROOT", android.ndkDirectory.absolutePath)
            commandLine("bash", script.absolutePath, "android")
        }
    }
}

tasks.named("preBuild") {
    dependsOn(buildKrillaAndroid)
}
