# syntax=docker/dockerfile:1

# JDK 17 is the version Flutter and the Android Gradle plugin are tested with.
# Pinned by digest so every build uses the same base. Dependabot opens a PR when
# the tag gets a new digest (e.g. OS security updates), and merging it rebuilds
# every image.
FROM eclipse-temurin:25-jdk-noble@sha256:4ddc1a8bdaf283421df5487411aff10b797ccf1e06a339041005114c8f489b5c

# Android command-line tools build number and SHA-256, from
# https://developer.android.com/studio#command-line-tools-only
ARG ANDROID_CMDLINE_TOOLS_BUILD=15859902
ARG ANDROID_CMDLINE_TOOLS_SHA256=4e4c464f145a7512b57d088ac6c278c03c9eea610886b35a5e0804e74eedf583

# Keep this at the default build-tools version of the Android Gradle plugin
# that Flutter's app template uses, or Gradle downloads it on every build. See
# "SDK Build Tools" in https://developer.android.com/build/releases/gradle-plugin
ARG ANDROID_BUILD_TOOLS=36.0.0

ENV ANDROID_HOME=/opt/android-sdk
ENV PATH=${ANDROID_HOME}/cmdline-tools/latest/bin:${ANDROID_HOME}/platform-tools:${PATH}

# Retry downloads so a brief Ubuntu mirror outage doesn't fail the build
RUN apt-get -o Acquire::Retries=5 update \
    && apt-get -o Acquire::Retries=5 install --yes --no-install-recommends \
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
    && sdkmanager --install platform-tools "build-tools;${ANDROID_BUILD_TOOLS}"

# Everything below depends on the Flutter version; the layers above are shared.
# FLUTTER_VERSION is a release tag or channel branch (stable, beta) in flutter/flutter.
ARG FLUTTER_VERSION

ENV FLUTTER_HOME=/opt/flutter \
    FLUTTER_VERSION=${FLUTTER_VERSION}
ENV FLUTTER_ROOT=${FLUTTER_HOME} \
    PATH=${FLUTTER_HOME}/bin:${FLUTTER_HOME}/bin/cache/dart-sdk/bin:${PATH}

RUN if [ -z "${FLUTTER_VERSION}" ]; then echo "Build arg FLUTTER_VERSION is required" >&2; exit 1; fi \
    && git clone --depth 1 --branch "${FLUTTER_VERSION}" https://github.com/flutter/flutter.git "${FLUTTER_HOME}" \
    && flutter config --no-analytics \
    && dart --disable-analytics

# Install the Android platform and NDK that this Flutter version's app template
# uses, so `flutter build apk` doesn't download them on every run. The Linux NDK
# is x86_64 only, so it's installed in the amd64 image only.
ARG TARGETARCH
RUN ext="${FLUTTER_HOME}/packages/flutter_tools/gradle/src/main/kotlin/FlutterExtension.kt" \
    && compile_sdk="$(sed -n 's/.*val compileSdkVersion: Int = \([0-9][0-9]*\).*/\1/p' "$ext")" \
    && ndk="$(sed -n 's/.*val ndkVersion: String = "\([^"]*\)".*/\1/p' "$ext")" \
    && if [ -z "$compile_sdk" ] || [ -z "$ndk" ]; then echo "Could not read compileSdkVersion and ndkVersion from $ext" >&2; exit 1; fi \
    && echo "Flutter ${FLUTTER_VERSION}: compileSdk ${compile_sdk}, NDK ${ndk}" \
    && packages="platforms;android-${compile_sdk}" \
    && if [ "${TARGETARCH}" = "amd64" ]; then packages="$packages ndk;${ndk}"; fi \
    && sdkmanager --install $packages \
    && flutter precache --android \
    && flutter doctor -v
