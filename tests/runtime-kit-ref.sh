#!/usr/bin/env bash
# The runtime kit channel is read from the manifest of the newest release tag: kit releases
# commit the manifest on the tag, not on main. Local git fixture; no network.
set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT

manifest() { printf '{\n  "channels": {\n    "stable": {\n      "version": "%s",\n      "ref": "v%s"\n    }\n  }\n}\n' "$1" "$1"; }
git init -q -b main "${WORK}/kit"
cd "${WORK}/kit"
git config user.email t@example.invalid; git config user.name t
mkdir releases
manifest 0.1.64 > releases/manifest.json; git add -A; git commit -qm base
git update-ref refs/remotes/origin/main HEAD
git tag v0.1.64
git checkout -q --detach
for v in 0.1.9 0.1.91; do manifest "$v" > releases/manifest.json; git commit -qam "release $v"; git tag "v$v"; done
git tag v0.2.0-rc1
git checkout -q main

eval "$(sed -n '/^resolve_runtime_kit_ref() {$/,/^}$/p' "${REPO}/scripts/install-freeswitch.sh")"
err() { echo "ERR $*" >&2; }

ref="$(resolve_runtime_kit_ref "${WORK}/kit" stable)"
[[ "$ref" == "v0.1.91" ]] || { echo "FAIL: expected v0.1.91 from the newest tag, got ${ref}" >&2; exit 1; }

git -C "${WORK}/kit" tag -l | xargs git -C "${WORK}/kit" tag -d >/dev/null
ref="$(resolve_runtime_kit_ref "${WORK}/kit" stable)"
[[ "$ref" == "v0.1.64" ]] || { echo "FAIL: expected origin/main fallback v0.1.64, got ${ref}" >&2; exit 1; }
echo "runtime kit ref: ok"
