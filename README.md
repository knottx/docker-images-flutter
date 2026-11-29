# Flutter Docker Image for CI/CD: Flutter SDK + Android SDK

[![Build images](https://github.com/knottx/docker-images-flutter/actions/workflows/build.yml/badge.svg)](https://github.com/knottx/docker-images-flutter/actions/workflows/build.yml)
[![Platforms](https://img.shields.io/badge/platform-linux%2Famd64%20%7C%20linux%2Farm64-blue)](https://github.com/knottx/docker-images-flutter/pkgs/container/flutter)
[![Docker Pulls](https://img.shields.io/docker/pulls/knottx/flutter)](https://hub.docker.com/r/knottx/flutter)
[![License: MIT](https://img.shields.io/badge/license-MIT-green)](LICENSE)

A **Flutter Docker image** with the **Flutter SDK**, **Dart** and **Android SDK** preinstalled. Run `flutter test` or build Android and web apps in **GitHub Actions**, **GitLab CI** or any Docker-based CI/CD pipeline.

- Multi-arch: `linux/amd64` and `linux/arm64`
- Flutter **stable** and **beta**, updated automatically within an hour of each release
- A tag for every Flutter version, tested before it's published

## Usage

Available on [GitHub Container Registry](https://github.com/knottx/docker-images-flutter/pkgs/container/flutter) and [Docker Hub](https://hub.docker.com/r/knottx/flutter):

```bash
docker pull ghcr.io/knottx/flutter:stable
docker pull knottx/flutter:stable
```

```bash
docker run --rm -v "$PWD:/app" -w /app ghcr.io/knottx/flutter:stable flutter test
```

GitHub Actions:

```yaml
jobs:
  test:
    runs-on: ubuntu-latest
    container: ghcr.io/knottx/flutter:stable
    steps:
      - uses: actions/checkout@v7
      - run: flutter test
```

GitLab CI:

```yaml
test:
  image: ghcr.io/knottx/flutter:stable
  script:
    - flutter test
```

## Tags

| Tag                | Flutter                                                     |
| ------------------ | ----------------------------------------------------------- |
| `stable`, `latest` | Current stable release                                      |
| `beta`             | Current beta release                                        |
| `<version>`        | That exact release, e.g. `3.50.1`. Never changes.           |
| `<version>-r<N>`   | A rebuild of that release with base image or security fixes |

`stable`, `latest` and `beta` always point at the newest rebuild.

All tags: [GHCR](https://github.com/knottx/docker-images-flutter/pkgs/container/flutter) · [Docker Hub](https://hub.docker.com/r/knottx/flutter/tags)

## What's included

Ubuntu 24.04, JDK 17, Flutter SDK (`/opt/flutter`), Android SDK (`/opt/android-sdk`) with platform-tools, build-tools and the platform and NDK that Flutter's app template uses.

## FAQ

**Which platforms can I build for?**
Android and web. Not Linux desktop, iOS, macOS or Windows.

**Does it work on ARM64 / Apple Silicon?**
Yes. On arm64, Android builds may fail because the Android NDK is x86_64 only. Use `--platform linux/amd64` for those.
