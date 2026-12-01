#!/usr/bin/env bash
# Render the installer's JSON CDR configuration without touching host configuration.
set -euo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# Load only these functions: sourcing the entire installer would run main.
eval "$(sed -n '/^xml_escape_attr() {/,/^}/p' "${REPO}/scripts/install-freeswitch.sh")"
eval "$(sed -n '/^write_json_cdr_config() {/,/^}/p' "${REPO}/scripts/install-freeswitch.sh")"

eval "$(sed -n '/^write_runtime_api_config() {/,/^}/p' "${REPO}/scripts/install-freeswitch.sh")"

run() { :; }
backup_once() { :; }
write_file() {
  [[ "$1" == /etc/freeswitch/autoload_configs/json_cdr.conf.xml ]] || fail "unexpected config path"
  printf '%s\n' "$2" >"${WORK}/json_cdr.conf.xml"
}
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

API_BASE="https://api.example.invalid"
NODE_UUID="00000000-0000-0000-0000-000000000001"
API_TOKEN="test-runtime-token"
write_json_cdr_config
config="${WORK}/json_cdr.conf.xml"
grep -Fq '<param name="retries" value="36"/>' "$config" || fail "retry window"
grep -Fq '<param name="delay" value="5000"/>' "$config" || fail "retry delay"
grep -Fq "<param name=\"url\" value=\"${API_BASE}/api/v1/voip/pabx/cdr/freeswitch/internal/${NODE_UUID}\"/>" "$config" || fail "CDR URL"
grep -Fq '<param name="err-log-dir" value="/var/log/freeswitch/json_cdr/errors"/>' "$config" || fail "error log directory"

printf 'json-cdr-config: ok\n'
