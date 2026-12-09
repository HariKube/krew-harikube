#!/usr/bin/env bash
# Validates the README "Download a release with curl" install method.
# Env: REPO (default HariKube/krew-harikube), VERSION (default: latest), ARCH (default: detected).
set -euo pipefail

REPO="${REPO:-HariKube/krew-harikube}"
VERSION="${VERSION:-}"
ARCH="${ARCH:-}"

if ! command -v curl >/dev/null 2>&1 && ! command -v wget >/dev/null 2>&1; then
  echo "error: required tool 'curl' (or 'wget') not found" >&2
  exit 1
fi
for tool in sed awk tar install; do
  command -v "$tool" >/dev/null 2>&1 || { echo "error: required tool '$tool' not found" >&2; exit 1; }
done
if command -v sha256sum >/dev/null 2>&1; then
  SHASUM="sha256sum"
elif command -v shasum >/dev/null 2>&1; then
  SHASUM="shasum -a 256"
else
  echo "error: required tool 'sha256sum' (or 'shasum') not found" >&2
  exit 1
fi

if command -v curl >/dev/null 2>&1; then
  fetch() { curl -fsSL ${1:+-o "$1"} "$2"; }
elif command -v wget >/dev/null 2>&1; then
  fetch() { if [ "${1:-}" = "-" ] || [ -z "${1:-}" ]; then wget -q -O - "$2"; else wget -q -O "$1" "$2"; fi; }
else
  echo "error: neither curl nor wget found" >&2; exit 1
fi

if [ -z "$ARCH" ]; then
  case "$(uname -m)" in
    x86_64) ARCH=amd64 ;;
    aarch64|arm64) ARCH=arm64 ;;
    *) echo "error: unsupported architecture '$(uname -m)'" >&2; exit 1 ;;
  esac
fi

TMPDIR_ARG="$(mktemp -d)"
cleanup() { rm -rf "$TMPDIR_ARG"; }
trap cleanup EXIT

if [ -z "$VERSION" ]; then
  # The GitHub "latest" release pointer can lag for a while right after a
  # release is created (CDN/cache propagation), returning 404. Resolve the
  # tag via the git refs API instead, which stays consistent, and pick the
  # highest semver version.
  VERSION="$(fetch - "https://api.github.com/repos/${REPO}/git/refs/tags" \
    | sed -n 's/.*"ref": *"refs\/tags\/\(v[0-9][^"]*\)".*/\1/p' \
    | sort -t. -k1,1V -k2,2n -k3,3n \
    | tail -n 1)"
fi
if [ -z "$VERSION" ]; then
  echo "error: could not resolve latest release version for ${REPO}" >&2
  exit 1
fi

ARCHIVE="kubectl-harikube_linux_${ARCH}.tar.gz"
BASE_URL="https://github.com/${REPO}/releases/download/${VERSION}"
mkdir -p "${TMPDIR_ARG}/work" "${TMPDIR_ARG}/bin"
cd "${TMPDIR_ARG}/work"

fetch_checksums() { fetch checksums.txt "${BASE_URL}/checksums.txt"; }

# Right after a release is created its assets can take a few seconds to
# propagate (404 while the release page itself already exists). Retry briefly.
if ! fetch "${ARCHIVE}" "${BASE_URL}/${ARCHIVE}"; then
  echo "note: ${ARCHIVE} not available yet; retrying for up to 60s" >&2
  ok=""
  for _ in $(seq 1 6); do
    sleep 10
    if fetch "${ARCHIVE}" "${BASE_URL}/${ARCHIVE}"; then ok=1; break; fi
  done
  [ -n "$ok" ] || { echo "error: could not download ${BASE_URL}/${ARCHIVE}" >&2; exit 1; }
fi
if ! fetch_checksums; then
  for _ in $(seq 1 6); do
    sleep 10
    if fetch_checksums; then break; fi
  done
fi

awk -v file="${ARCHIVE}" '$2 == file { print }' checksums.txt | ${SHASUM} -c -

tar -xzf "${ARCHIVE}"
install -m 0755 ./kubectl-harikube "${TMPDIR_ARG}/bin/kubectl-harikube"
tmpbin="${TMPDIR_ARG}/bin"
export PATH="${tmpbin}:${PATH}"

if out="$(kubectl-harikube --help 2>&1)"; then rc=0; else rc=$?; fi
if [ "$rc" -ne 0 ] && [ "$rc" -ne 2 ]; then
  echo "error: kubectl-harikube --help failed (exit $rc)" >&2; echo "$out" >&2; exit 1
fi
case "$out" in
  *harikube*) ;;
  *) echo "error: help output does not mention 'harikube'" >&2; exit 1 ;;
esac

if command -v kubectl >/dev/null 2>&1; then
  if out="$(PATH="${tmpbin}:$PATH" kubectl harikube --help 2>&1)"; then rc=0; else rc=$?; fi
  if [ "$rc" -ne 0 ] && [ "$rc" -ne 2 ]; then
    echo "error: 'kubectl harikube --help' failed (exit $rc)" >&2; echo "$out" >&2; exit 1
  fi
  case "$out" in
    *harikube*) ;;
    *) echo "error: kubectl plugin output does not mention 'harikube'" >&2; exit 1 ;;
  esac
else
  echo "note: kubectl not found on PATH; skipping kubectl plugin resolution check"
fi

echo "install validation OK: ${REPO} ${VERSION} linux/${ARCH}"
