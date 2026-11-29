# Docker Images for [Flutter](https://flutter.dev/)

Multi-arch (`linux/amd64`, `linux/arm64`) Docker images with the Flutter SDK and Android SDK preinstalled, for running Flutter builds and tests in CI and locally, including on Apple Silicon Macs.

## Usage

Run `flutter test` against the project in the current directory:

```bash
docker run --rm -it -v "${PWD}:/build" --workdir /build ghcr.io/knottx/flutter:stable flutter test
```

Build an Android APK:

```bash
docker run --rm -it -v "${PWD}:/build" --workdir /build ghcr.io/knottx/flutter:stable flutter build apk
```

## Tags

| Tag         | Flutter version                                                               |
| ----------- | ----------------------------------------------------------------------------- |
| `stable`    | Current stable release                                                        |
| `latest`    | Same as `stable`                                                              |
| `beta`      | Current beta release                                                          |
| `<version>` | A specific release, e.g. `3.50.1`. A `+` in the version is replaced with `-`. |

Images are published to the [GitHub Container Registry](https://github.com/users/knottx/packages/container/package/flutter).

## What's in the image

- Base image: [`eclipse-temurin:17-jdk-noble`](https://hub.docker.com/_/eclipse-temurin) (Ubuntu 24.04 with JDK 17)
- Android SDK at `/opt/android-sdk` (`$ANDROID_HOME`): command-line tools, platform-tools, `platforms;android-36` and `build-tools;36.0.0`, with licenses accepted. Gradle downloads any other SDK packages a project needs, such as the NDK.
- Flutter SDK at `/opt/flutter` (`$FLUTTER_HOME`), with `flutter` and `dart` on `PATH` and Android artifacts precached
- Flutter and Dart analytics turned off
- Runs as `root`

## How versions are updated

1. [`flutter-versions.yml`](flutter-versions.yml) records the current release on the `stable` and `beta` channels.
2. Every 2 hours, the [Check Flutter versions](.github/workflows/check_flutter_versions.yml) workflow runs [`scripts/update_flutter_versions.sh`](scripts/update_flutter_versions.sh). The script reads Flutter's [release manifest](https://storage.googleapis.com/flutter_infra_release/releases/releases_linux.json). If a channel has a new release, the workflow opens a pull request that updates `flutter-versions.yml`.
3. When `flutter-versions.yml` changes on `main`, the [Build images](.github/workflows/build.yml) workflow builds one image per distinct version. It creates a sample app and builds a debug APK in the amd64 image, then builds amd64 + arm64 and pushes both. Pull requests build and test without pushing.

To update the file locally (requires `curl`, `jq` and [`yq`](https://github.com/mikefarah/yq)):

```bash
scripts/update_flutter_versions.sh
```

## Building locally

```bash
docker buildx build --platform linux/amd64 \
  --build-arg FLUTTER_VERSION=3.50.1 \
  --tag flutter:3.50.1 \
  sdk
```

`FLUTTER_VERSION` must be a tag in the [flutter/flutter](https://github.com/flutter/flutter/tags) repository. Other build args:

| Build arg | Default | |
| --- | --- | --- |
| `BASE_IMAGE` | `eclipse-temurin:17-jdk-noble` | Any Debian/Ubuntu image with a JDK |
| `ANDROID_PLATFORM` | `36` | Android API level to install |
| `ANDROID_BUILD_TOOLS` | `36.0.0` | Build-tools version to install |
| `ANDROID_CMDLINE_TOOLS_BUILD` | `15859902` | Command-line tools build number. Change it together with `ANDROID_CMDLINE_TOOLS_SHA256`. |
| `ANDROID_CMDLINE_TOOLS_SHA256` | | SHA-256 of the command-line tools zip, from [the download page](https://developer.android.com/studio#command-line-tools-only) |

## License

[MIT](LICENSE)
