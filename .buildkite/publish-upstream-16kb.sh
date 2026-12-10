#!/bin/bash

set -euo pipefail

# Publish each package individually after verifying the specific version is not already published

PACKAGES=(
react-android
hermes-android
fbjni
imagepipeline-native
nativeimagefilters
nativeimagetranscoder
animated-gif
)

# The task also fails when it can't reach S3, which is not a reason to skip a package
TO_PUBLISH=()
for package in "${PACKAGES[@]}"
do
    if OUTPUT="$(./gradlew -p upstream-16kb ":$package:assertVersionIsNotAlreadyPublished" 2>&1)"; then
        TO_PUBLISH+=("$package")
    elif grep --quiet "is already published!" <<< "$OUTPUT"; then
        echo "$package is already published."
    else
        echo "$OUTPUT"
        exit 1
    fi
done

# The rebuild is slow, so skip it when there is nothing left to publish
if [ ${#TO_PUBLISH[@]} -eq 0 ]; then
    echo "Every package is already published."
    exit 0
fi

# The build image has no Yarn, no C++ compiler or ICU headers for the host, and no NDK or CMake.
# React Native's build needs all of them. See `upstream-16kb/build.sh`.
apt-get update
apt-get install --yes build-essential libicu-dev
npm install --global yarn@1.22.22
sdkmanager --install "ndk;25.1.8937393" "ndk;27.2.12479018" "cmake;3.22.1"

# The published libraries hold the paths they were built in: React Native in `/root/react-native`
# and Gradle's files in `/root/.gradle`. Building in the same places gives the same strings. In
# the build image `/root/.gradle` is a link, and Gradle records the folder it points to.
if [ -L /root/.gradle ]; then
    rm /root/.gradle
fi
REACT_NATIVE_DIR=/root/react-native upstream-16kb/build.sh
.buildkite/check-16kb-alignment.sh upstream-16kb/build/rebuilt

for package in "${TO_PUBLISH[@]}"
do
    ./gradlew -p upstream-16kb ":$package:publishS3PublicationToS3Repository"
done
