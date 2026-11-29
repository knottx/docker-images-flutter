# Flutter Docker Images

[![Build images](https://github.com/knottx/docker-images-flutter/actions/workflows/build.yml/badge.svg)](https://github.com/knottx/docker-images-flutter/actions/workflows/build.yml)

Flutter SDK and Android SDK in one image, ready for CI. Built for `linux/amd64` and `linux/arm64`, following Flutter's stable and beta channels.

## Usage

```bash
docker run --rm -v "$PWD:/app" -w /app ghcr.io/knottx/flutter:stable flutter test
```

In GitHub Actions:

```yaml
jobs:
  test:
    runs-on: ubuntu-latest
    container: ghcr.io/knottx/flutter:stable
    steps:
      - uses: actions/checkout@v7
      - run: flutter test
```

## Tags

| Tag                | Flutter                |
| ------------------ | ---------------------- |
| `stable`, `latest` | Current stable release |
| `beta`             | Current beta release   |
| `<version>`        | That exact release     |

[All tags on GitHub Container Registry →](https://github.com/knottx/docker-images-flutter/pkgs/container/flutter)
