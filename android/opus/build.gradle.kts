plugins {
    alias(libs.plugins.android.library)
}

// libopus 1.6.1 sources, fetched by scripts/fetch-libopus.sh (not checked in).
val opusSourceDir: File = rootProject.file("../third_party/opus")

android {
    namespace = "com.example.watchptt.opus"
    compileSdk = libs.versions.compileSdk.get().toInt()
    compileSdkMinor = libs.versions.compileSdkMinor.get().toInt()
    ndkVersion = libs.versions.ndk.get()

    defaultConfig {
        minSdk = libs.versions.minSdkMobile.get().toInt()
        consumerProguardFiles("consumer-rules.pro")
        ndk {
            abiFilters += listOf("arm64-v8a", "armeabi-v7a", "x86_64")
        }
        externalNativeBuild {
            cmake {
                arguments += listOf(
                    "-DWATCHPTT_OPUS_DIR=${opusSourceDir.absolutePath}",
                    // 16 KB page size support (Android 15+ devices).
                    "-DANDROID_SUPPORT_FLEXIBLE_PAGE_SIZES=ON",
                )
                // Real-time codec: optimize even in debug builds (libopus warns otherwise).
                cFlags += listOf("-O2")
            }
        }
    }

    buildTypes {
        release {
            externalNativeBuild {
                cmake {
                    arguments += "-DCMAKE_BUILD_TYPE=Release"
                }
            }
        }
    }

    externalNativeBuild {
        cmake {
            path = file("src/main/cpp/CMakeLists.txt")
            version = libs.versions.cmake.get()
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}

dependencies {
    implementation(project(":core"))
}
