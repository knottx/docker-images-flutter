#!/usr/bin/env python3
"""Plans and publishes the Flutter images for .github/workflows/build.yml.

Tags:
  <version>         Immutable. The first image built for a Flutter release.
  <version>-r<N>    Immutable. Revision N (2, 3, ...) of that release, built on
                    request for base image, dependency or security updates.
  stable, beta      Rolling. The newest revision of the channel's version in
                    flutter-versions.yml on the default branch.
  latest            Rolling. Same image as stable.

Immutable tags are never overwritten, and a rolling tag never moves to an image
older than the one it points at. Every registry answer other than "found" or
"not found" is an error, so when a tag's state can't be verified nothing is
published.

Commands:
  plan      Print the images to build, as JSON for the build matrix.
  publish   Tag the images built by this run and update the rolling tags.
  missing   Print the channel versions that have no published image.

Uses only the standard library. Configured through environment variables; see
each command.
"""

from __future__ import annotations

import argparse
import base64
import json
import os
import re
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

# Rolling tags, in the order they're updated. "latest" follows stable and comes
# last because GHCR shows the most recently pushed tag as the package's "Latest".
CHANNELS = ("beta", "stable")
LATEST_CHANNEL = "stable"
PLATFORMS = {"linux/amd64", "linux/arm64"}
VERSION_LABEL = "org.opencontainers.image.version"
MAX_REVISIONS = 100

ACCEPT_MANIFEST = ", ".join(
    [
        "application/vnd.oci.image.index.v1+json",
        "application/vnd.docker.distribution.manifest.list.v2+json",
        "application/vnd.oci.image.manifest.v1+json",
        "application/vnd.docker.distribution.manifest.v2+json",
    ]
)
INDEX_TYPES = {
    "application/vnd.oci.image.index.v1+json",
    "application/vnd.docker.distribution.manifest.list.v2+json",
}

# Flutter releases: 3.38.5, 3.39.0-0.1.pre, 1.22.0+hotfix.1 (or -hotfix.1 once
# "+" is replaced for the Docker tag).
VERSION_RE = re.compile(
    r"(\d+)\.(\d+)\.(\d+)(?:-(\d+)\.(\d+)\.pre)?(?:[-+]hotfix\.(\d+))?"
)
TAG_RE = re.compile(r"(?P<version>.+?)(?:-r(?P<revision>\d+))?")


class RegistryError(Exception):
    """A registry answer that isn't "found" or "not found"."""


class PublishError(Exception):
    """Something that must fail the run without stopping the other images."""


# Version tags ---------------------------------------------------------------


def version_tag(version: str) -> str:
    """Docker tags can't contain "+"."""
    return version.replace("+", "-")


def revision_tag(version: str, revision: int) -> str:
    base = version_tag(version)
    return base if revision == 1 else f"{base}-r{revision}"


def tag_key(tag: str) -> tuple:
    """Sort key for an immutable tag: Flutter release, then revision.

    Pre-releases sort before their release (3.39.0-0.1.pre < 3.39.0), unlike
    `sort -V`. Raises ValueError for anything that isn't a release tag.
    """
    match = TAG_RE.fullmatch(tag)
    version = VERSION_RE.fullmatch(match.group("version")) if match else None
    if not version:
        raise ValueError(f"{tag!r} isn't a Flutter release tag")
    major, minor, patch, pre_a, pre_b, hotfix = version.groups()
    pre = (0, int(pre_a), int(pre_b)) if pre_a is not None else (1, 0, 0)
    revision = int(match.group("revision") or 1)
    return (int(major), int(minor), int(patch), pre, int(hotfix or 0), revision)


# Registry access --------------------------------------------------------------


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


class Registry:
    """Read-only access to one image repository through the registry API."""

    def __init__(self, image: str, username: str = "", password: str = ""):
        host, _, self.repository = image.partition("/")
        if not self.repository:
            raise ValueError(f"{image!r} isn't registry/repository")
        self.image = image
        self.host = "registry-1.docker.io" if host == "docker.io" else host
        self.credentials = (username or "token", password) if password else None
        self.token: str | None = None
        self.opener = urllib.request.build_opener(_NoRedirect)

    def _authenticate(self, challenge: str) -> None:
        params = dict(re.findall(r'(\w+)="([^"]*)"', challenge))
        if not challenge.lower().startswith("bearer ") or "realm" not in params:
            raise RegistryError(f"{self.image}: unsupported auth challenge {challenge!r}")
        query = {"service": params.get("service", self.host)}
        query["scope"] = params.get("scope", f"repository:{self.repository}:pull")
        request = urllib.request.Request(
            params["realm"] + "?" + urllib.parse.urlencode(query)
        )
        if self.credentials:
            raw = ":".join(self.credentials).encode()
            request.add_header("Authorization", "Basic " + base64.b64encode(raw).decode())
        body = json.loads(self._send(request)[2])
        self.token = body.get("token") or body.get("access_token")
        if not self.token:
            raise RegistryError(f"{self.image}: no token from {params['realm']}")

    def _send(self, request: urllib.request.Request):
        """Sends a request, retrying network errors, 429 and 5xx."""
        last = ""
        for attempt in range(5):
            if attempt:
                time.sleep(2**attempt)
            try:
                with self.opener.open(request, timeout=30) as response:
                    return response.status, response.headers, response.read()
            except urllib.error.HTTPError as error:
                if error.code == 429 or error.code >= 500:
                    last = f"HTTP {error.code}"
                    continue
                return error.code, error.headers, error.read()
            except (urllib.error.URLError, TimeoutError, ConnectionError) as error:
                last = str(error)
        raise RegistryError(f"{request.get_method()} {request.full_url}: {last}")

    def _get(self, path: str, method: str = "GET", accept: str | None = None):
        url = f"https://{self.host}/v2/{self.repository}/{path}"
        for authenticated in (False, True):
            request = urllib.request.Request(url, method=method)
            if accept:
                request.add_header("Accept", accept)
            if self.token:
                request.add_header("Authorization", f"Bearer {self.token}")
            status, headers, body = self._send(request)
            if status == 401 and not authenticated:
                self._authenticate(headers.get("WWW-Authenticate", ""))
                continue
            if status in (301, 302, 303, 307, 308) and method == "GET":
                # Blobs redirect to a CDN, which rejects the registry token
                status, headers, body = self._send(
                    urllib.request.Request(headers["Location"])
                )
            if status in (200, 404):
                return status, headers, body
            raise RegistryError(f"{method} {url}: HTTP {status}")
        raise RegistryError(f"{method} {url}: still unauthorized after authenticating")

    def digest(self, reference: str) -> str | None:
        """The manifest digest of a tag, or None if the tag doesn't exist."""
        status, headers, _ = self._get(f"manifests/{reference}", "HEAD", ACCEPT_MANIFEST)
        if status == 404:
            return None
        digest = headers.get("Docker-Content-Digest")
        if not digest:
            raise RegistryError(f"{self.image}:{reference}: no digest in the response")
        return digest

    def manifest(self, reference: str) -> dict:
        status, _, body = self._get(f"manifests/{reference}", accept=ACCEPT_MANIFEST)
        if status == 404:
            raise RegistryError(f"{self.image}@{reference}: not found")
        return json.loads(body)

    def config(self, manifest: dict) -> dict:
        status, _, body = self._get(f"blobs/{manifest['config']['digest']}")
        if status == 404:
            raise RegistryError(f"{self.image}: config blob not found")
        return json.loads(body)

    def platforms(self, reference: str) -> set[str]:
        """The os/arch platforms of an image, without attestation manifests."""
        manifest = self.manifest(reference)
        if manifest.get("mediaType") in INDEX_TYPES or "manifests" in manifest:
            return {
                f"{p['os']}/{p['architecture']}"
                for entry in manifest["manifests"]
                if (p := entry.get("platform")) and p.get("os") != "unknown"
            }
        config = self.config(manifest)
        return {f"{config['os']}/{config['architecture']}"}

    def version_label(self, reference: str) -> str | None:
        """The image's org.opencontainers.image.version label (linux/amd64)."""
        manifest = self.manifest(reference)
        if "manifests" in manifest:
            entries = [
                e for e in manifest["manifests"]
                if e.get("platform", {}).get("architecture") == "amd64"
            ]
            if not entries:
                return None
            manifest = self.manifest(entries[0]["digest"])
        labels = self.config(manifest).get("config", {}).get("Labels") or {}
        return labels.get(VERSION_LABEL)

    def latest_revision(self, version: str) -> tuple[int, str] | None:
        """(revision, tag) of the newest published revision, or None."""
        latest = None
        for revision in range(1, MAX_REVISIONS + 1):
            tag = revision_tag(version, revision)
            if not self.digest(tag):
                return latest
            latest = (revision, tag)
        raise RegistryError(f"{self.image}: more than {MAX_REVISIONS} revisions of {version}")


# Helpers ----------------------------------------------------------------------


def env(name: str, default: str | None = None) -> str:
    value = os.environ.get(name, default)
    if value is None:
        sys.exit(f"{name} isn't set")
    return value


def load_versions(path: str) -> dict[str, str]:
    """flutter-versions.yml, converted to JSON by yq."""
    versions = {k: str(v) for k, v in json.loads(Path(path).read_text()).items()}
    for channel in CHANNELS:
        if channel not in versions:
            raise ValueError(f"{path} has no {channel} version")
        tag_key(version_tag(versions[channel]))
    return versions


def ghcr() -> Registry:
    return Registry(env("IMAGE"), env("GITHUB_ACTOR", ""), env("GITHUB_TOKEN", ""))


def log(kind: str, message: str) -> None:
    """GitHub Actions annotation: notice, warning or error."""
    print(f"::{kind}::{message}", flush=True)


def imagetools(tags: list[str], sources: list[str]) -> None:
    command = ["docker", "buildx", "imagetools", "create"]
    for tag in tags:
        command += ["--tag", tag]
    print("+", " ".join(command + sources), flush=True)
    subprocess.run(command + sources, check=True)


# plan -------------------------------------------------------------------------


def plan() -> list[dict]:
    """Images to build.

    Env: IMAGE, VERSIONS (JSON file), INPUT_VERSION, INPUT_REVISION ("true"),
    BUILD_ALL ("true" to build published versions too, without publishing).
    """
    registry = ghcr()
    versions = load_versions(env("VERSIONS"))
    requested = env("INPUT_VERSION", "").strip()
    new_revision = env("INPUT_REVISION", "false") == "true"
    build_all = env("BUILD_ALL", "false") == "true"

    if requested:
        try:
            tag_key(version_tag(requested))
        except ValueError:
            sys.exit(f"::error::'{requested}' isn't a Flutter release version such as 3.38.5")
        candidates = [requested]
    else:
        # The stable version last, so its image is pushed last (see CHANNELS)
        stable = versions[LATEST_CHANNEL]
        others = [versions[c] for c in CHANNELS if versions[c] != stable]
        candidates = list(dict.fromkeys(others)) + [stable]

    images = []
    for version in candidates:
        latest = registry.latest_revision(version)
        if latest is None:
            revision = 1
        elif new_revision:
            revision = latest[0] + 1
        elif build_all:
            # Validation only (pull requests): built and tested, never pushed
            revision = latest[0]
        else:
            log("notice", f"{version} is already published as {latest[1]}; skipping it")
            continue
        tag = revision_tag(version, revision)
        print(f"Build {version} as {tag}")
        images.append({"version": version, "tag": tag})
    return images


# publish ----------------------------------------------------------------------


def publish_built(registry: Registry, image: dict, digests_dir: Path) -> str | None:
    """Creates the immutable tag for one built image. Returns the tag, or None."""
    tag = image["tag"]
    digests = {}
    for arch in ("amd64", "arm64"):
        files = list((digests_dir / f"digests-{tag}-{arch}").glob("*"))
        if len(files) != 1:
            raise PublishError(f"{tag}: no {arch} image (its build or tests failed). Not publishing it.")
        digests[arch] = "sha256:" + files[0].name

    # Check what each digest really is before it gets a public tag
    for arch, digest in digests.items():
        found = registry.platforms(digest)
        if found != {f"linux/{arch}"}:
            raise PublishError(f"{tag}: the {arch} image is for {sorted(found)}. Not publishing it.")

    existing = registry.digest(tag)
    if existing:
        if tag_key(tag)[-1] > 1:
            raise PublishError(
                f"{tag} was published by another run while this one was building. "
                "Not overwriting it; run the revision build again for the next number."
            )
        log("notice", f"{tag} was published by another run; not overwriting it")
        return tag

    imagetools(
        [f"{registry.image}:{tag}"],
        [f"{registry.image}@{d}" for d in digests.values()],
    )
    if registry.platforms(tag) != PLATFORMS:
        raise PublishError(f"{tag}: the published image isn't for {sorted(PLATFORMS)}")
    log("notice", f"Published {registry.image}:{tag}")
    return tag


def update_rolling(registry: Registry, versions: dict[str, str]) -> list[str]:
    """Points each rolling tag at the newest revision of its channel's version."""
    targets = {}
    for channel in CHANNELS:
        latest = registry.latest_revision(versions[channel])
        if latest is None:
            log("notice", f"{channel}: {versions[channel]} isn't published yet; {channel} stays where it is")
            continue
        targets[channel] = latest[1]
    if LATEST_CHANNEL in targets:
        targets["latest"] = targets[LATEST_CHANNEL]

    errors = []
    for rolling, tag in targets.items():
        try:
            target = registry.digest(tag)
            current = registry.digest(rolling)
            if current == target:
                print(f"{rolling} already points at {tag}")
                continue
            if current:
                label = registry.version_label(rolling)
                try:
                    newer = tag_key(tag) >= tag_key(label or "")
                except ValueError:
                    raise PublishError(
                        f"{rolling}: can't tell which release it points at "
                        f"({VERSION_LABEL}={label!r}). Not moving it to {tag}."
                    )
                if not newer:
                    log("warning", f"{rolling} points at {label}, newer than {tag}. Not moving it back.")
                    continue
            imagetools([f"{registry.image}:{rolling}"], [f"{registry.image}@{target}"])
            if registry.digest(rolling) != target:
                raise PublishError(f"{rolling} doesn't point at {tag} after tagging")
            log("notice", f"{registry.image}:{rolling} -> {tag}")
        except (PublishError, RegistryError) as error:
            errors.append(str(error))
    if errors:
        raise PublishError("\n".join(errors))
    return list(targets)


def mirror(source: Registry, mirror_image: str, immutable: list[str], rolling: list[str]) -> None:
    """Copies tags from GHCR to the mirror, by digest, so both serve the same image."""
    target = Registry(mirror_image, env("MIRROR_USERNAME", ""), env("MIRROR_PASSWORD", ""))
    errors = []
    for tag in immutable + rolling:
        try:
            digest = source.digest(tag)
            if not digest:
                continue
            current = target.digest(tag)
            if current == digest:
                continue
            if current and tag in immutable:
                log("warning", f"{mirror_image}:{tag} is a different image than on {source.image}. Not overwriting it.")
                continue
            imagetools([f"{mirror_image}:{tag}"], [f"{source.image}@{digest}"])
            if target.digest(tag) != digest:
                raise PublishError(f"{mirror_image}:{tag} doesn't match {source.image}:{tag} after copying")
            log("notice", f"Copied {tag} to {mirror_image}")
        except (PublishError, RegistryError) as error:
            errors.append(str(error))
    if errors:
        raise PublishError("\n".join(errors))


def publish() -> None:
    """Publishes this run's images, then updates the rolling tags.

    Env: IMAGE, IMAGES (plan JSON), DIGESTS (dir), VERSIONS (JSON file of
    flutter-versions.yml on the default branch), MIRROR (optional image),
    MIRROR_USERNAME, MIRROR_PASSWORD, GITHUB_ACTOR, GITHUB_TOKEN.
    """
    registry = ghcr()
    digests_dir = Path(env("DIGESTS"))
    failed = False

    published = []
    for image in json.loads(env("IMAGES")):
        try:
            if tag := publish_built(registry, image, digests_dir):
                published.append(tag)
        except (PublishError, RegistryError) as error:
            log("error", str(error))
            failed = True

    # The default branch decides where the rolling tags go, so a run that
    # started before a newer release was merged can't move them back.
    versions = load_versions(env("VERSIONS"))
    rolling = []
    try:
        rolling = update_rolling(registry, versions)
    except (PublishError, RegistryError) as error:
        log("error", str(error))
        failed = True

    if mirror_image := env("MIRROR", ""):
        current = []
        for channel in CHANNELS:
            if latest := registry.latest_revision(versions[channel]):
                current.append(latest[1])
        try:
            mirror(registry, mirror_image, list(dict.fromkeys(published + current)), rolling)
        except (PublishError, RegistryError) as error:
            log("error", str(error))
            failed = True

    sys.exit(1 if failed else 0)


# missing ----------------------------------------------------------------------


def missing() -> list[str]:
    """Channel versions with no published image. Env: IMAGE, VERSIONS."""
    registry = ghcr()
    versions = load_versions(env("VERSIONS"))
    return [
        v for v in dict.fromkeys(versions[c] for c in CHANNELS)
        if registry.latest_revision(v) is None
    ]


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("command", choices=["plan", "publish", "missing"])
    parser.add_argument("--output", help="plan: file to write the JSON to (default: stdout)")
    args = parser.parse_args()
    command = args.command
    try:
        if command == "plan":
            images = json.dumps(plan(), separators=(",", ":"))
            if args.output:
                Path(args.output).write_text(images)
            else:
                print(images)
        elif command == "publish":
            publish()
        else:
            print("\n".join(missing()))
    except (RegistryError, ValueError) as error:
        # Couldn't verify the registry's state: fail without publishing
        sys.exit(f"::error::{error}")


if __name__ == "__main__":
    main()
