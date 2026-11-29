# syntax=docker/dockerfile:1

# JDK 17 is the version Flutter and the Android Gradle plugin are tested with.
ARG BASE_IMAGE=eclipse-temurin:17-jdk-noble
FROM ${BASE_IMAGE}

# Android command-line tools build number and SHA-256, from
# https://developer.android.com/studio#command-line-tools-only
ARG ANDROID_CMDLINE_TOOLS_BUILD=15859902
ARG ANDROID_CMDLINE_TOOLS_SHA256=4e4c464f145a7512b57d088ac6c278c03c9eea610886b35a5e0804e74eedf583
ARG ANDROID_PLATFORM=36
ARG ANDROID_BUILD_TOOLS=36.0.0

ENV ANDROID_HOME=/opt/android-sdk
ENV PATH=${ANDROID_HOME}/cmdline-tools/latest/bin:${ANDROID_HOME}/platform-tools:${PATH}

RUN apt-get update \
    && apt-get install --yes --no-install-recommends \
        ca-certificates curl git libglu1-mesa unzip xz-utils zip \
    && rm -rf /var/lib/apt/lists/*

RUN curl --fail --silent --show-error --location --output /tmp/cmdline-tools.zip \
        "https://dl.google.com/android/repository/commandlinetools-linux-${ANDROID_CMDLINE_TOOLS_BUILD}_latest.zip" \
    && echo "${ANDROID_CMDLINE_TOOLS_SHA256}  /tmp/cmdline-tools.zip" | sha256sum --check - \
    && unzip -q /tmp/cmdline-tools.zip -d /tmp \
    && mkdir -p "${ANDROID_HOME}/cmdline-tools" \
    && mv /tmp/cmdline-tools "${ANDROID_HOME}/cmdline-tools/latest" \
    && rm /tmp/cmdline-tools.zip \
    && yes | sdkmanager --licenses > /dev/null \
    && sdkmanager --install \
        platform-tools \
        "platforms;android-${ANDROID_PLATFORM}" \
        "build-tools;${ANDROID_BUILD_TOOLS}"

# Flutter comes last so the Android layers above are reused across Flutter versions.
# FLUTTER_VERSION must be a tag in flutter/flutter, e.g. 3.50.1.
ARG FLUTTER_VERSION

ENV FLUTTER_HOME=/opt/flutter \
    FLUTTER_VERSION=${FLUTTER_VERSION}
ENV FLUTTER_ROOT=${FLUTTER_HOME} \
    PATH=${FLUTTER_HOME}/bin:${FLUTTER_HOME}/bin/cache/dart-sdk/bin:${PATH}

RUN if [ -z "${FLUTTER_VERSION}" ]; then echo "Build arg FLUTTER_VERSION is required" >&2; exit 1; fi \
    && git clone --depth 1 --branch "${FLUTTER_VERSION}" https://github.com/flutter/flutter.git "${FLUTTER_HOME}" \
    && flutter config --no-analytics \
    && dart --disable-analytics \
    && flutter precache --android \
    && flutter doctor -v
