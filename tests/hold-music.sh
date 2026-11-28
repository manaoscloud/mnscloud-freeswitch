#!/usr/bin/env bash
# Hold music: local_stream.conf points "moh" and "default" at the directories the music package
# installed, changes only when the content changes, and is left alone without music.
set -euo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# Load only the hold music block of the installer (it runs main when sourced whole).
eval "$(sed -n '/^HOLD_MUSIC_PACKAGE=/,/^wait_for_freeswitch_cli() {/p' "${REPO}/scripts/install-freeswitch.sh" |
  sed '$d')"

DRY_RUN=false
log() { :; }
info() { :; }
ok() { :; }
warn() { printf 'WARN %s\n' "$*" >>"${WORK}/warnings"; }
backup_once() { :; }
write_file() { printf '%s\n' "$2" >"$1"; }

HOLD_MUSIC_SOUNDS_ROOT="${WORK}/music"
LOCAL_STREAM_CONFIG="${WORK}/local_stream.conf.xml"
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

# 1. Without music the vanilla configuration stays as it is.
printf 'vanilla\n' >"$LOCAL_STREAM_CONFIG"
write_local_stream_config
[[ "$(cat "$LOCAL_STREAM_CONFIG")" == "vanilla" ]] || fail "config changed without music"
[[ "$LOCAL_STREAM_CONFIG_CHANGED" == false ]] || fail "reload requested without music"
grep -q 'No hold music' "${WORK}/warnings" || fail "missing warning without music"

# 2. Music under music/default/<rate> (package layout): moh/<rate> and default point there.
for rate in 8000 16000; do
  mkdir -p "${HOLD_MUSIC_SOUNDS_ROOT}/default/${rate}"
  : >"${HOLD_MUSIC_SOUNDS_ROOT}/default/${rate}/track.wav"
done
mkdir -p "${HOLD_MUSIC_SOUNDS_ROOT}/default/32000" # empty rate directory is skipped
write_local_stream_config
[[ "$LOCAL_STREAM_CONFIG_CHANGED" == true ]] || fail "reload not requested after the change"
config="$(cat "$LOCAL_STREAM_CONFIG")"
grep -q "<directory name=\"default\" path=\"${HOLD_MUSIC_SOUNDS_ROOT}/default/8000\">" <<<"$config" ||
  fail "default stream path"
grep -q "<directory name=\"moh/8000\" path=\"${HOLD_MUSIC_SOUNDS_ROOT}/default/8000\">" <<<"$config" ||
  fail "moh/8000 stream path"
grep -q "<directory name=\"moh/16000\"" <<<"$config" || fail "moh/16000 stream"
grep -q 'moh/32000' <<<"$config" && fail "empty rate directory listed"
grep -q '<param name="rate" value="16000"/>' <<<"$config" || fail "rate parameter"
grep -q '^<configuration name="local_stream.conf"' <<<"$config" || fail "configuration element"

# 3. Rewriting the same content does not request another reload.
LOCAL_STREAM_CONFIG_CHANGED=false
write_local_stream_config
[[ "$LOCAL_STREAM_CONFIG_CHANGED" == false ]] || fail "reload requested without a change"

# 4. Music directly under music/<rate> (source layout) is found too.
rm -rf "${HOLD_MUSIC_SOUNDS_ROOT}"
mkdir -p "${HOLD_MUSIC_SOUNDS_ROOT}/8000"
: >"${HOLD_MUSIC_SOUNDS_ROOT}/8000/track.wav"
[[ "$(hold_music_base_dir)" == "${HOLD_MUSIC_SOUNDS_ROOT}" ]] || fail "source layout base dir"

# 5. Dry run neither writes nor reloads.
# shellcheck disable=SC2034  # read by the evaluated installer functions
DRY_RUN=true
LOCAL_STREAM_CONFIG_CHANGED=false
before="$(cat "$LOCAL_STREAM_CONFIG")"
write_local_stream_config
reload_local_stream_if_changed
[[ "$(cat "$LOCAL_STREAM_CONFIG")" == "$before" ]] || fail "dry run wrote the config"

printf 'hold-music: ok\n'
