/*
 * Repositories: Google Maven, Maven Central and the Gradle plugin portal.
 *
 * Google's mirror of Maven Central (maven-central.storage-download.googleapis.com) is listed before
 * mavenCentral() because repo.maven.apache.org rate-limits shared CI/egress IPs (HTTP 429). It serves
 * the same artifacts with the same checksums; disable it with -Pwatchptt.centralMirror=false.
 */
pluginManagement {
    val mirror = providers.gradleProperty("watchptt.centralMirror").orNull != "false"
    repositories {
        google {
            content {
                includeGroupByRegex("com\\.android.*")
                includeGroupByRegex("com\\.google.*")
                includeGroupByRegex("androidx.*")
            }
        }
        if (mirror) {
            maven("https://maven-central.storage-download.googleapis.com/maven2/") { name = "MavenCentralMirror" }
        }
        mavenCentral()
        gradlePluginPortal()
    }
}

val useCentralMirror = providers.gradleProperty("watchptt.centralMirror").orNull != "false"
val centralMirrorUrl = "https://maven-central.storage-download.googleapis.com/maven2/"

dependencyResolutionManagement {
    repositoriesMode.set(RepositoriesMode.FAIL_ON_PROJECT_REPOS)
    repositories {
        google()
        if (useCentralMirror) {
            maven(centralMirrorUrl) { name = "MavenCentralMirror" }
        }
        mavenCentral()
    }
}

rootProject.name = "WatchPTT"

include(":core")
include(":opus")
include(":mobile")
include(":wear")
