#!/usr/bin/env bash
# A saved SignalWire token that the repository rejects (expired/revoked, HTTP 401) is replaced by
# the token in master Parameters (API); a valid one is kept without asking the API. The token
# never reaches the curl command line. Stubbed curl and API fetch; no root, no network.
set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT

cat > "${WORK}/curl" <<STUB
#!/usr/bin/env bash
echo "\$*" >> "${WORK}/curl-args"
cat >> "${WORK}/curl-stdin"
printf %s "\${CURL_STATUS}"
STUB
chmod +x "${WORK}/curl"

run_fixture() {
  local status="$1" api_token="$2"
  rm -f "${WORK}/curl-args" "${WORK}/curl-stdin" "${WORK}/api-calls" "${WORK}/messages"
  printf 'old-saved-token\n' > "${WORK}/token"
  # shellcheck disable=SC2016 # the inner script expands its own variables
  env -i PATH="${WORK}:/usr/bin:/bin" CURL_STATUS="${status}" API_TOKEN_VALUE="${api_token}" \
    WORK="${WORK}" REPO="${REPO}" bash -c '
      set -euo pipefail
      eval "$(sed -n "/^SIGNALWIRE_REPO_URL=/p; /^signalwire_repo_token_status() {\$/,/^}\$/p; /^refresh_rejected_signalwire_repo_token() {\$/,/^}\$/p" "${REPO}/scripts/install-freeswitch.sh")"
      DRY_RUN=false
      SIGNALWIRE_REPO_TOKEN_FILE="${WORK}/token"
      TOKEN="$(cat "${WORK}/token")"
      warn() { echo "WARN $*" >> "${WORK}/messages"; }
      ok() { echo "OK $*" >> "${WORK}/messages"; }
      write_file() { printf "%s\n" "$2" > "$1"; }
      fetch_signalwire_repo_token_from_api() {
        echo call >> "${WORK}/api-calls"
        [[ -n "${API_TOKEN_VALUE}" ]] || return 1
        TOKEN="${API_TOKEN_VALUE}"
      }
      refresh_rejected_signalwire_repo_token
      echo "token=${TOKEN}" >> "${WORK}/messages"
    '
}

fail() { echo "FAIL: $*" >&2; cat "${WORK}/messages" >&2 2>/dev/null || true; exit 1; }

# Valid saved token: kept, API not called.
run_fixture 200 new-token
[[ ! -e "${WORK}/api-calls" ]] || fail "API called for a valid token"
grep -qx 'token=old-saved-token' "${WORK}/messages" || fail "valid token changed"
grep -q 'old-saved-token' "${WORK}/curl-args" && fail "token on the curl command line"
grep -q 'user = "signalwire:old-saved-token"' "${WORK}/curl-stdin" || fail "token not sent through curl config"

# Rejected saved token, newer token in master Parameters: refreshed and saved.
run_fixture 401 new-token
grep -qx 'token=new-token' "${WORK}/messages" || fail "rejected token not refreshed"
grep -qx 'new-token' "${WORK}/token" || fail "refreshed token not saved"

# Rejected saved token, API has the same (or no) token: keeps it and warns; the kit disables the source.
run_fixture 403 old-saved-token
grep -qx 'token=old-saved-token' "${WORK}/messages" || fail "same token not kept"
grep -q 'stay paused' "${WORK}/messages" || fail "missing paused warning"
run_fixture 401 ""
grep -qx 'token=old-saved-token' "${WORK}/messages" || fail "token lost when the API had none"

# Unreachable repository: no refresh attempt.
run_fixture 000 new-token
[[ ! -e "${WORK}/api-calls" ]] || fail "API called when the repository was unreachable"

echo "signalwire token refresh: ok"
