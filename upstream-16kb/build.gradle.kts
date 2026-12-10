import com.automattic.android.publish.CheckS3Version
import com.automattic.android.publish.PrepareToPublishToS3Task
import groovy.json.JsonOutput
import groovy.json.JsonSlurper
import java.security.MessageDigest
import java.util.Properties
import java.util.zip.ZipFile

plugins {
    id("com.automattic.android.publish-to-s3") apply false
}

// The same group as the libraries the root build publishes, so a client finds both in one place.
val publisherVersion: String = Properties()
    .apply { file("../gradle.properties").inputStream().use { load(it) } }
    .getProperty("publisherVersion")
val publishGroupId = "org.wordpress.react-native-libraries.$publisherVersion" +
    (System.getenv("PUBLISHER_VERSION_SUFFIX") ?: "")

// A package as it is published upstream. `buildTypes` are the classifiers of its AARs; a package
// with a single AAR has no classifier. `gradleMetadata` says whether it has a `.module` file.
class Upstream(
    val group: String,
    val version: String,
    val buildTypes: List<String> = listOf(""),
    val gradleMetadata: Boolean = true,
)

val upstreamPackages = mapOf(
    "react-android" to Upstream("com.facebook.react", "0.73.3", listOf("debug", "release")),
    "hermes-android" to Upstream("com.facebook.react", "0.73.3", listOf("debug", "release")),
    "fbjni" to Upstream("com.facebook.fbjni", "0.5.1"),
    "imagepipeline-native" to Upstream("com.facebook.fresco", "3.1.3"),
    "nativeimagefilters" to Upstream("com.facebook.fresco", "3.1.3"),
    "nativeimagetranscoder" to Upstream("com.facebook.fresco", "3.1.3"),
    "animated-gif" to Upstream("com.facebook.fresco", "2.0.0", gradleMetadata = false),
)

val rebuiltAbis = listOf("arm64-v8a", "x86_64")

// Both folders are filled by `build.sh`.
val publishedRoot = file("build/published")
val rebuiltRoot = file("build/rebuilt")

subprojects {
    apply(plugin = "com.automattic.android.publish-to-s3")

    val upstream = upstreamPackages.getValue(name)
    val baseName = "$name-${upstream.version}"
    val published = publishedRoot.resolve("${upstream.group.replace('.', '/')}/$name/${upstream.version}")

    // The published AAR with the 64-bit libraries under `jni` replaced by the rebuilt ones. Every
    // other entry, including the 32-bit libraries and the copies under `prefab`, is the published one.
    val repackagedAars = upstream.buildTypes.map { buildType ->
        val suffix = if (buildType.isEmpty()) "" else "-$buildType"
        val publishedAar = published.resolve("$baseName$suffix.aar")
        val rebuilt = rebuiltRoot.resolve("$name$suffix")
        tasks.register<Zip>("repackage${buildType.capitalize()}Aar") {
            from(zipTree(publishedAar)) { exclude(rebuiltAbis.map { "jni/$it/**" }) }
            from(rebuilt) { into("jni") }

            archiveBaseName.set(project.name)
            archiveVersion.set(upstream.version)
            archiveClassifier.set(buildType)
            archiveExtension.set("aar")
            destinationDirectory.set(layout.buildDirectory.dir("repackaged"))
            isPreserveFileTimestamps = false
            isReproducibleFileOrder = true

            doFirst {
                rebuiltAbis.forEach { abi ->
                    val expected = ZipFile(publishedAar).use { zip ->
                        zip.entries().asSequence().map { it.name }
                            .filter { it.startsWith("jni/$abi/") && it.endsWith(".so") }
                            .map { it.substringAfterLast('/') }.toSortedSet()
                    }
                    val actual = rebuilt.resolve(abi).list().orEmpty().toSortedSet()
                    check(expected == actual) {
                        "The rebuilt $abi libraries of ${publishedAar.name} must be the published set. " +
                            "Missing: ${expected - actual}. Unexpected: ${actual - expected}."
                    }
                }
            }
        }
    }

    // The published `.module` file with the group changed and the checksums of the repackaged
    // AARs. Sources and Javadoc are not republished, so their variants are left out.
    val moduleMetadataFile = layout.buildDirectory.file("module-metadata/$baseName.module")
    val rewriteModuleMetadata = tasks.register("rewriteModuleMetadata") {
        val publishedModule = published.resolve("$baseName.module")
        inputs.file(publishedModule)
        inputs.files(repackagedAars)
        inputs.property("group", publishGroupId)
        outputs.file(moduleMetadataFile)

        doLast {
            val aars = repackagedAars.map { it.get().archiveFile.get().asFile }.associateBy { it.name }
            @Suppress("UNCHECKED_CAST")
            val module = JsonSlurper().parse(publishedModule) as MutableMap<String, Any?>
            @Suppress("UNCHECKED_CAST")
            (module["component"] as MutableMap<String, Any?>)["group"] = publishGroupId
            @Suppress("UNCHECKED_CAST")
            val variants = (module["variants"] as List<Map<String, List<MutableMap<String, Any?>>>>)
                .filter { variant -> variant.getValue("files").all { it["name"] in aars } }
            variants.flatMap { it.getValue("files") }.forEach { file ->
                val aar = aars.getValue(file["name"] as String)
                file["size"] = aar.length()
                file["sha512"] = aar.digest("SHA-512")
                file["sha256"] = aar.digest("SHA-256")
                file["sha1"] = aar.digest("SHA-1")
                file["md5"] = aar.digest("MD5")
            }
            module["variants"] = variants
            moduleMetadataFile.get().asFile.writeText(JsonOutput.prettyPrint(JsonOutput.toJson(module)))
        }
    }

    configure<PublishingExtension> {
        publications {
            create<MavenPublication>("S3") {
                groupId = publishGroupId
                artifactId = project.name
                // Overridden by the 'publish-to-s3' plugin with `tagName`, which is set below.
                version = upstream.version

                repackagedAars.forEach { artifact(it) }
                if (upstream.gradleMetadata) {
                    artifact(moduleMetadataFile) {
                        builtBy(rewriteModuleMetadata)
                        classifier = null
                        extension = "module"
                    }
                }

                // The published POM with only the package's own group changed, so that its
                // dependencies are exactly the published ones.
                pom.withXml {
                    val publishedPom = published.resolve("$baseName.pom").readText()
                    val ownGroup = "<groupId>${upstream.group}</groupId>"
                    check(ownGroup in publishedPom.substringBefore("<dependencies>"))
                    asString().apply {
                        setLength(0)
                        append(publishedPom.replaceFirst(ownGroup, "<groupId>$publishGroupId</groupId>"))
                    }
                }
            }
        }
    }

    tasks.withType<PrepareToPublishToS3Task> {
        tagName = upstream.version
    }
    tasks.register("assertVersionIsNotAlreadyPublished") {
        doLast {
            if (CheckS3Version(publishGroupId, project.name, upstream.version).check()) {
                throw IllegalStateException("'${project.name}' version '${upstream.version}' is already published!")
            }
        }
    }
}

fun File.digest(algorithm: String): String {
    val digest = MessageDigest.getInstance(algorithm)
    forEachBlock { buffer, bytesRead -> digest.update(buffer, 0, bytesRead) }
    return digest.digest().joinToString("") { "%02x".format(it) }
}
