#!/usr/bin/env bash
# The installer restarts FreeSWITCH only when the Event Socket settings change, never because the
# runtime reconcile rewrote acl.conf.xml (it applies ACLs live with reloadacl).
set -euo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
eval "$(sed -n '/^FS_EVENT_SOCKET_CONFIG=/,/^}/p' "${REPO}/scripts/install-freeswitch.sh")"
FS_EVENT_SOCKET_CONFIG="${WORK}/event_socket.conf.xml"
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
printf '<param name="password" value="a"/>\n' >"$FS_EVENT_SOCKET_CONFIG"
before="$(control_config_fingerprint)"
printf 'changed by the runtime reconcile\n' >"${WORK}/acl.conf.xml"
[[ "$(control_config_fingerprint)" == "$before" ]] || fail "acl change requested a restart"
printf '<param name="password" value="b"/>\n' >"$FS_EVENT_SOCKET_CONFIG"
[[ "$(control_config_fingerprint)" != "$before" ]] || fail "event socket change ignored"
grep -q 'acl.conf.xml 2>/dev/null | sha256sum' "${REPO}/scripts/install-freeswitch.sh" && fail "acl still fingerprinted"
printf 'control-restart: ok\n'
