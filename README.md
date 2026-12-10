# Publish artifacts of React Native dependencies to S3

The main purpose of this repository is to ease the process of adding and upgrading the React Native dependencies of Gutenberg, specifically, the part the related to publishing the artifacts of the Android libraries of the dependencies.

**For now, this repository only supports dependencies that don’t have a forked repository, so when adding a package note that we can only use versions from the NPM registry (e.g. `"react-native-get-random-values": "1.4.0"`).**

**NOTE:** This setup might not work for all dependencies. In the future, it might require further modifications to get new packages published.

## Project Setup

1. Clone this repository.
2. Run command `npm install` to install the dependencies.

## How to publish an artifact of a dependency

### If you're introducing breaking changes to the publisher

If you need to publish the same versions of the artifacts but with a breaking change, such as an updated `compileSdkVersion`, then the `publisherVersion` in `gradle.properties` will need to be incremented. Please see the documentation for `publisherVersion` in `build.gradle.kts` for more details.

### Testing a change before it's merged

Every pull request build publishes all the libraries, and the [upstream libraries rebuilt for 16 KB pages](#upstream-libraries-rebuilt-for-16-kb-pages), to S3 under a group of its own, so a client can build against the change first. The group is the usual one with `-pr<pull request number>-<first 7 characters of the commit>` added:

```
org.wordpress.react-native-libraries.v7-pr40-05d80fb:react-native-reanimated:3.6.2
```

### When it's a new package
1. Add the package to the `devDependencies` section of the [`package.json` file](./package.json).

**Example:**
`"react-native-get-random-values": "1.4.0"`

2. Add the Android project of the dependency to the [`settings.gradle.kts` file](./settings.gradle.kts).

**Example:**
```
include(":react-native-get-random-values")
project(":react-native-get-random-values").projectDir = File(rootProject.projectDir, "node_modules/react-native-get-random-values/android")
```

3. Add the name of the Android project to the `PROJECTS` array of [`.buildkite/publish-libraries.sh` file](.buildkite/publish-libraries.sh).
4. Run command `npm install` to install the new package.
5. Push the changes to a branch and create a PR.
6. Wait for the `buildkite/react-native-libraries-publisher/publish-to-s3` PR check to succeed.

### When upgrading a package
1. Update the version of the package in the [`package.json` file](package.json).
2. Run command `npm install` to install the specified version of the package.
3. Push the changes to a branch and create a PR.
4. Wait for the `buildkite/react-native-libraries-publisher/publish-to-s3` PR check to succeed.

## Upstream libraries rebuilt for 16 KB pages

Google Play requires the 64-bit native libraries in an app to be aligned to 16 KB pages. The versions of React Native, Hermes, fbjni and Fresco that Gutenberg Mobile is built on were published aligned to 4 KB pages, so the [`upstream-16kb`](upstream-16kb) folder republishes them under this repository's group with only their `arm64-v8a` and `x86_64` libraries replaced:

```
org.wordpress.react-native-libraries.v7:react-android:0.73.3
org.wordpress.react-native-libraries.v7:hermes-android:0.73.3
org.wordpress.react-native-libraries.v7:fbjni:0.5.1
org.wordpress.react-native-libraries.v7:imagepipeline-native:3.1.3
org.wordpress.react-native-libraries.v7:nativeimagefilters:3.1.3
org.wordpress.react-native-libraries.v7:nativeimagetranscoder:3.1.3
org.wordpress.react-native-libraries.v7:animated-gif:2.0.0
```

To build and package them on your machine, without publishing:

```
upstream-16kb/build.sh
./gradlew -p upstream-16kb publishS3PublicationToMavenLocal
```

- [`build.sh`](upstream-16kb/build.sh) builds each library from its upstream tag with the NDK it was first published with. The only change is the linker flag in [`patches`](upstream-16kb/patches), so the machine code stays the published code. It lists the tools it needs.
- [`build.gradle.kts`](upstream-16kb/build.gradle.kts) puts the rebuilt libraries into the published packages' `jni` folders, which is where an app takes its libraries from. Everything else in a package is the published file: the Java classes, the 32-bit libraries, the copies under `prefab` that other native code links against, the POM and the Gradle metadata, apart from the group.
- Two libraries can't be built that way. `libc++_shared.so` ships prebuilt in the NDK, and no released r25 aligns it to 16 KB, so it comes from [Google's later build of r25](https://developer.android.com/guide/practices/page-sizes) that does. Google doesn't promise to keep that build online. If it goes, the same two files are in the published `fbjni` package, under `jni`. Fresco's GIF library was first built with NDK r16, so it is built with r27c.

Before CI publishes them, [`check-16kb-alignment.sh`](.buildkite/check-16kb-alignment.sh) runs Google's own alignment check on the rebuilt libraries. It also fails on a library whose RELRO range ends past the library, which Android 14 and earlier refuse to load. CI runs it on Reanimated's native library too.

The names and versions are the upstream ones, so a client only changes the group, for example with a `resolutionStrategy.eachDependency` rule that sends `com.facebook.react:react-android` to `org.wordpress.react-native-libraries.v7:react-android`.

## How to include the artifact in Gutenberg

If you're introducing a new package:
1. Add the package as new dependency into [the `package.json` file of `react-native-editor` in Gutenberg](https://github.com/WordPress/gutenberg/blob/trunk/packages/react-native-editor/package.json).
2. Run command `npm install` within the Gutenberg project.

Once the package is added as a dependency, or if it was already included, add a `implementation` statement referencing the package into the following files in Gutenberg:

- `packages/react-native-bridge/android/react-native-bridge/build.gradle`
- `packages/react-native-editor/android/app/build.gradle`

**Example**:
```
implementation "org.wordpress.react-native-libraries:react-native-get-random-values:${extractPackageVersion(packageJson, 'react-native-get-random-values', 'dependencies')}"
```

**NOTE:** The version of the artifact will be extracted from the `package.json` file of the package.
