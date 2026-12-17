import com.automattic.android.publish.CheckS3Version
import org.json.JSONObject

// This value is introduced to control breaking changes to the publisher itself.
// Whenever we need to make a change, such as updating the `compileSdkVersion`, we will want to
// publish the artifacts of the libraries again using the version. However, we don't want to
// override existing artifacts, so we are using a value hardcoded in `gradle.properties` that's
// supposed to be updated after every breaking change. The `upstream-16kb` build reads it too.
//
// For example, let's say we have already published the `9.13.6` version of the `react-native-svg`
// library with `compileSdkVersion = 30`. Then, we decided to update the `compileSdkVersion` to 31.
// In this case, we'll want to increment the `publisherVersion` so that the artifacts will be
// published again in a different path.
//
// Although this allows different clients to use different artifacts, since we only have one client
// this is now the most important use case for this implementation. Instead, this implementation
// aims to make it easier to test publisher changes without having to override the artifacts.
val publisherVersion: String by project

// Pull request builds set this to publish under a group of their own, such as `v7-pr40-05d80fb`,
// so that a client can build against a change before it is merged.
val publisherVersionSuffix = System.getenv("PUBLISHER_VERSION_SUFFIX") ?: ""

plugins {
    id("com.android.library") apply false
    id("com.automattic.android.publish-to-s3") apply false
}

val defaultCompileSdkVersion = 34
val defaultMinSdkVersion = 24
val defaultTargetSdkVersion = 34
val excludeAppGlideModule = true
val kotlinVersion = "1.8.0"
val javaVersion = JavaVersion.VERSION_1_8

// Set project extra properties
project.ext.set("compileSdkVersion", defaultCompileSdkVersion)
project.ext.set("minSdkVersion", defaultMinSdkVersion)
project.ext.set("targetSdkVersion", defaultTargetSdkVersion)
project.ext.set("excludeAppGlideModule", excludeAppGlideModule)
project.ext.set("kotlinVersion", kotlinVersion)

// Fetch dependencies versions from package.json
val packageJson = JSONObject(File("$rootDir/package.json").readText())
val packageDevDependencies: JSONObject = packageJson.optJSONObject("devDependencies")
val reactNativeVersion: String = packageDevDependencies.optString("react-native")

val publishGroupId = "org.wordpress.react-native-libraries.$publisherVersion$publisherVersionSuffix"

subprojects {
    apply(plugin = "maven-publish")
    apply(plugin = "com.automattic.android.publish-to-s3")

    repositories {
        exclusiveContent {
            forRepository {
                maven {
                    url = uri("https://a8c-libs.s3.amazonaws.com/android/react-native-mirror")
                }
            }
            filter {
                includeModule("com.facebook.react", "react-native")
            }
        }

        mavenCentral()
        google()
    }

    // On Gradle 8, Kotlin targets the JDK's version unless told otherwise. Match the Java target.
    // On Gradle 8, Kotlin targets the JDK's version unless told otherwise, so set Java and Kotlin together.
    afterEvaluate {
        configure<com.android.build.gradle.LibraryExtension> {
            compileOptions {
                sourceCompatibility = javaVersion
                targetCompatibility = javaVersion
            }
            if (pluginManager.hasPlugin("kotlin-android")) {
                withGroovyBuilder {
                    "kotlinOptions" { setProperty("jvmTarget", javaVersion.toString()) }
                }
            }
        }
    }

    configurations.all {
        resolutionStrategy {
            dependencySubstitution {
                // This substitution is based on React Native Gradle plugin.
                // Reference: https://t.ly/38jk
                substitute(module("com.facebook.react:react-android"))
                    .using(module("com.facebook.react:react-android:$reactNativeVersion"))
                substitute(module("com.facebook.react:hermes-android"))
                    .using(module("com.facebook.react:hermes-android:$reactNativeVersion"))
                // For backward-compatibility, we also substitute `react-native` module
                // with the new module `react-android`.
                substitute(module("com.facebook.react:react-native"))
                    .using(module("com.facebook.react:react-android:$reactNativeVersion"))
            }
        }
    }

    afterEvaluate {
        afterEvaluate {
            configure<PublishingExtension> {
                publications {
                    create<MavenPublication>("S3") {
                        from(components["release"])
                        groupId = publishGroupId
                        artifactId = project.name

                        // Version is overriden by 'publish-to-s3' plugin, however there seems to be an
                        // edge case where the `.module` metadata file doesn't contain the correct
                        // version information for some libraries (i.e. "react-native-fast-image").
                        // So, we are setting the version information here as well.
                        //
                        // Hopefully we can address this in the `publish-to-s3-gradle-plugin`, but
                        // even after it's fixed in the plugin, this is OK to keep. The reason we 
                        // normally don't set it is to communicate that it'll be overriden, but with
                        // this documentation in place, that's not a problem.
                        version = getPackageVersion(project.name)

                        versionMapping {
                            allVariants {
                                fromResolutionOf("releaseRuntimeClasspath")
                            }
                        }
                    }
                }
            }
        }
    }

    tasks.withType(com.automattic.android.publish.PrepareToPublishToS3Task::class.java) {
        val packageVersion = getPackageVersion(project.name)

        // Override the default behaviour of 'publish-to-s3' plugin since we always want to specify the version
        tagName = packageVersion
    }
    tasks.register("assertVersionIsNotAlreadyPublished") {
        doLast {
            val packageVersion = getPackageVersion(project.name)
            val checkS3Version = CheckS3Version(publishGroupId, project.name, packageVersion)
            if (checkS3Version.check()) {
                throw IllegalStateException("'${project.name}' version '$packageVersion' is already published!")
            }
        }
    }
}

fun getPackageVersion(projectName: String): String {
    val jsonProperty = when (projectName) {
        "react-native-masked-view" -> "@react-native-masked-view/masked-view"
        "react-native-clipboard" -> "@react-native-clipboard/clipboard"
        else -> projectName
    }
    return packageDevDependencies.optString(jsonProperty)
}
