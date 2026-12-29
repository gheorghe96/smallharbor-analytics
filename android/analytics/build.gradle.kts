plugins {
    id("com.android.library")
    `maven-publish`
}

android {
    namespace = "app.smallharbor.analytics"
    compileSdk = 37

    defaultConfig {
        minSdk = 26
        consumerProguardFiles("consumer-rules.pro")
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    publishing {
        singleVariant("release") { withSourcesJar() }
    }
}

dependencies {
    // Purchases (Store): same versions as the apps that use it; exposed because Store's API uses Flow.
    api("com.android.billingclient:billing-ktx:8.0.0")
    api("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.10.2")
    testImplementation("junit:junit:4.13.2")
    testImplementation("org.json:json:20240303") // android.jar's org.json is a stub on the JVM
}

afterEvaluate {
    publishing {
        publications {
            create<MavenPublication>("release") {
                from(components["release"])
                groupId = "app.smallharbor"
                artifactId = "analytics"
                version = "0.5.0"
            }
        }
    }
}
