import org.jetbrains.kotlin.gradle.dsl.JvmTarget

plugins {
    alias(libs.plugins.kotlin.jvm)
    alias(libs.plugins.kotlin.serialization)
}

java {
    sourceCompatibility = JavaVersion.VERSION_17
    targetCompatibility = JavaVersion.VERSION_17
}

kotlin {
    compilerOptions {
        jvmTarget.set(JvmTarget.JVM_17)
    }
}

dependencies {
    api(libs.kotlinx.coroutines.core)
    api(libs.kotlinx.serialization.json)
    api(libs.okhttp)

    testImplementation(libs.junit)
    testImplementation(libs.kotlinx.coroutines.test)
    testImplementation(libs.okhttp.mockwebserver3)
}

// The binding audio test vectors live in docs/ (single source of truth for all implementations).
val testVectors: File = rootProject.file("../docs/test-vectors.json")

// Opt-in end-to-end interoperability test against the real Node.js backend (InteropE2ETest):
//   (cd ../server/backend && npm ci)
//   WATCHPTT_E2E=1 ./gradlew :core:test --tests '*InteropE2ETest'
// WATCHPTT_NODE selects the node binary (default: `node` from PATH). Without WATCHPTT_E2E the test
// is skipped, so normal builds need neither Node.js nor a running server.
val e2eEnabled: String = providers.environmentVariable("WATCHPTT_E2E").orElse("").get()
val e2eNode: String = providers.environmentVariable("WATCHPTT_NODE").orElse("node").get()
val serverDir: File = rootProject.file("../server/backend")

tasks.test {
    useJUnit()
    inputs.file(testVectors).withPropertyName("testVectors").withPathSensitivity(PathSensitivity.NONE)
    systemProperty("watchptt.testVectors", testVectors.absolutePath)
    inputs.property("watchptt.e2e", e2eEnabled)
    systemProperty("watchptt.e2e", e2eEnabled)
    systemProperty("watchptt.node", e2eNode)
    systemProperty("watchptt.serverDir", serverDir.absolutePath)
    // The server is outside Gradle's view: never consider an E2E run up to date.
    if (e2eEnabled.isNotEmpty()) outputs.upToDateWhen { false }
}
