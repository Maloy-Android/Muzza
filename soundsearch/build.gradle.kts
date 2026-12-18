plugins {
    kotlin("jvm")
}

kotlin {
    jvmToolchain(21)
}

dependencies {
    implementation(libs.okhttp)
    implementation(libs.coroutines.core)
    testImplementation(libs.junit)
}

tasks.test {
    // The live recognition test talks to Google and needs ffmpeg; it only runs when
    // SOUNDSEARCH_LIVE_AUDIO points at an audio file.
    environment("SOUNDSEARCH_LIVE_AUDIO", System.getenv("SOUNDSEARCH_LIVE_AUDIO") ?: "")
    testLogging { events("passed", "skipped", "failed"); showStandardStreams = true }
}
