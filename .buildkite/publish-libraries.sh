#!/bin/bash

set -euo pipefail

# Publish each project individually after verifying the specific version is not already published

PROJECTS=(
react-native-get-random-values
react-native-safe-area-context
react-native-screen
react-native-svg
react-native-webview
react-native-masked-view
react-native-clipboard
react-native-fast-image
react-native-reanimated
react-native-gesture-handler
react-native-linear-gradient
)

# `react-native-reanimated` library uses JSC by default. These env vars will force it to use Hermes instead.
# Reference: https://t.ly/DQou
export JS_RUNTIME="hermes"

for project in "${PROJECTS[@]}"
do
    EXIT_CODE=0
    ./gradlew :$project:assertVersionIsNotAlreadyPublished || EXIT_CODE=$?
    # If the project is not published already, publish it
    if [ $EXIT_CODE -eq 0 ]; then
        # Reanimated is the only one of these libraries with native code.
        if [ "$project" = "react-native-reanimated" ]; then
            ./gradlew :$project:publishS3PublicationToMavenLocal
            unzip -q ~/.m2/repository/org/wordpress/react-native-libraries/*/$project/*/*.aar "jni/arm64-v8a/*" "jni/x86_64/*" -d reanimated-libraries
            .buildkite/check-16kb-alignment.sh reanimated-libraries
        fi
        ./gradlew :$project:publishS3PublicationToS3Repository
    fi
done
