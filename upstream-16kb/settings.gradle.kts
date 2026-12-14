pluginManagement {
    plugins {
        id("com.automattic.android.publish-to-s3").version("0.8.0")
    }
    repositories {
        maven {
            url = uri("https://a8c-libs.s3.amazonaws.com/android")
            content {
                includeGroup("com.automattic.android")
                includeGroup("com.automattic.android.publish-to-s3")
            }
        }
        gradlePluginPortal()
        google()
    }
}

rootProject.name = "upstream-16kb"

// One project per package, because the 'publish-to-s3' plugin gives every publication in a
// project the same version. The projects have no files of their own, so their directories
// are created under `build`.
include(
    "react-android",
    "hermes-android",
    "fbjni",
    "imagepipeline-native",
    "nativeimagefilters",
    "nativeimagetranscoder",
    "animated-gif",
)
rootProject.children.forEach { it.projectDir = file("build/projects/${it.name}").apply { mkdirs() } }
