# krew-harikube

This plugin wraps HariKube aggregation API endpoints behind
`kubectl harikube <verb> ...`, so you do not have to build raw `/apis/...`
paths by hand.

## Supported verbs

- `get` → `GET /apis/<group>/<version>/...`
- `list` → `GET /apis/<group>/<version>/...`
- `watch` → `GET /apis/<group>/<version>/...?watch=true`
- `create` → `POST /apis/<group>/<version>/...`
- `update` → `PUT /apis/<group>/<version>/...`
- `delete` → `DELETE /apis/<group>/<version>/...`

Resource names are resolved from aggregation API discovery, including:

- full resource names
- singular names
- short names
- qualified forms like `widgets.example.com` and `widgets.v1.example.com`

## Usage

```bash
kubectl harikube get widgets.example.com sample -n demo
kubectl harikube list widgets -n demo
kubectl harikube watch wdg -n demo
kubectl harikube create -f widget.yaml
kubectl harikube update -f widget.yaml
kubectl harikube delete widgets sample -n demo
```

Supported flags:

- `-n`, `--namespace`
- `-A`, `--all-namespaces` (cluster-wide list; also works for namespaced resources)
- `-l`, `--selector`
- `--field-selector`
- `-f`, `--filename`
- `-o`, `--output` (`json`, `yaml`, or `jsonpath={.items[0].spec.count}`)

## Install

### Download a release with curl

Linux `amd64` example with GNU `sha256sum` (resolves the latest release tag automatically; set `VERSION=vX.Y.Z` explicitly to pin):

```bash
REPO=HariKube/krew-harikube
VERSION=${VERSION:-$(curl -fsSL "https://api.github.com/repos/${REPO}/releases/latest" | sed -n 's/.*"tag_name": *"\([^"]*\)".*/\1/p')}
ARCHIVE=kubectl-harikube_linux_amd64.tar.gz
curl -fsSL -o "${ARCHIVE}" \
  "https://github.com/${REPO}/releases/download/${VERSION}/${ARCHIVE}"
curl -fsSL -o checksums.txt \
  "https://github.com/${REPO}/releases/download/${VERSION}/checksums.txt"
awk -v file="${ARCHIVE}" '$2 == file { print }' checksums.txt | sha256sum -c -
tar -xzf "${ARCHIVE}"
install -m 0755 ./kubectl-harikube ~/.local/bin/kubectl-harikube
```

Then `kubectl harikube --help` should print the plugin usage.

Release assets are published for:

- `linux/amd64`
- `linux/arm64`
- `darwin/amd64`
- `darwin/arm64`
- `windows/amd64`
- `windows/arm64`

Each release also includes a `checksums.txt` file for verification.

On macOS, use `shasum -a 256` and compare it with the matching line in
`checksums.txt`.

If you publish releases from a fork, replace `REPO` with your fork path.

### Build locally

Build the plugin binary and place it somewhere on your `PATH` as
`kubectl-harikube`:

```bash
go build -o kubectl-harikube .
install -m 0755 ./kubectl-harikube ~/.local/bin/kubectl-harikube
```

## Build

```bash
go build -o kubectl-harikube .
```
