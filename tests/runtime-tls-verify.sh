#!/usr/bin/env bash
# Exercise only config functions; never source installer main or contact services.
set -euo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
for fn in xml_escape_attr preflight_runtime_tls write_runtime_api_config write_xml_curl write_json_cdr_config; do
  eval "$(sed -n "/^${fn}() {/,/^}/p" "${REPO}/scripts/install-freeswitch.sh")"
done
run() { :; }
backup_once() { :; }
warn() { printf 'WARN: %s\n' "$*" >&2; }
write_file() {
  printf '%s\n' "$2" >"${WORK}/${1##*/}"
  printf '%s\n' "$1" >>"${WORK}/writes"
}
mkdir "$WORK/bin"
cat >"$WORK/bin/curl" <<'SHIM'
#!/usr/bin/env bash
printf '%s\n' "$@" >"$CURL_ARGS"
printf 'untrusted response or error containing test-runtime-token\n' >&2
exit "$CURL_STATUS"
SHIM
for command in systemctl fs_cli; do
  cat >"$WORK/bin/$command" <<'SHIM'
#!/usr/bin/env bash
echo "Unexpected service command" >&2
exit 99
SHIM
done
chmod +x "$WORK/bin/"*
export PATH="$WORK/bin:$PATH" CURL_ARGS="$WORK/curl.args" CURL_STATUS=0
API_BASE="https://api.example.invalid"
API_TOKEN="test-runtime-token"
NODE_UUID="00000000-0000-0000-0000-000000000001"
export FREESWITCH_RUNTIME_CA_BUNDLE="$WORK/test-ca.pem"
render() {
  preflight_runtime_tls 2>"$WORK/warnings"
  write_xml_curl
  write_json_cdr_config
}
check_render() {
  python3 - "$WORK" "$1" <<'PY'
import pathlib, sys, xml.etree.ElementTree as ET
work, verify = pathlib.Path(sys.argv[1]), sys.argv[2]
bindings = ET.parse(work / 'xml_curl.conf.xml').findall('./bindings/binding')
assert [b.get('name') for b in bindings] == ['pabx-directory', 'pabx-dialplan', 'pabx-configuration']
settings = ET.parse(work / 'json_cdr.conf.xml').find('./settings')
for element in [*bindings, settings]:
    params = {p.get('name'): p.get('value') for p in element.findall('param')}
    assert params['enable-cacert-check'] == verify
    if verify == 'true':
        assert params['enable-ssl-verifyhost'] == 'true'
        assert params['ssl-cacert-file'] == str(work / 'test-ca.pem')
    else:
        assert 'ssl-cacert-file' not in params
        if element is settings:
            assert params['enable-ssl-verifyhost'] == 'false'
        else:
            assert 'enable-ssl-verifyhost' not in params
assert settings.find("param[@name='retries']").get('value') == '36'
PY
}
render
[[ "$RUNTIME_TLS_VERIFY" == true && ! -s "$WORK/warnings" ]] || fail "success preflight"
printf '%s\n' --fail --silent --show-error --max-time 10 --cacert "$FREESWITCH_RUNTIME_CA_BUNDLE" "$API_BASE/api/v1/health" >"$WORK/expected.args"
cmp "$WORK/expected.args" "$CURL_ARGS" || fail "curl must verify TLS without credentials"
check_render true
cp "$WORK/xml_curl.conf.xml" "$WORK/xml-on"
cp "$WORK/json_cdr.conf.xml" "$WORK/cdr-on"

CURL_STATUS=60
render
[[ "$RUNTIME_TLS_VERIFY" == false ]] || fail "failed preflight"
[[ "$(wc -l <"$WORK/warnings")" == 1 ]] || fail "exactly one warning"
grep -q '^WARN: .*legacy certificate verification settings' "$WORK/warnings" || fail "clear warning"
! grep -q "$API_TOKEN" "$WORK/warnings" || fail "secret in warning"
check_render false
# Removing only the TLS settings from either render must leave identical bytes.
python3 - "$WORK" <<'PY'
import pathlib, re, sys
work = pathlib.Path(sys.argv[1])
def without_tls(path):
    return re.sub(r'^.*<param name="(?:enable-cacert-check|enable-ssl-verifyhost|ssl-cacert-file)".*\n', '', path.read_text(), flags=re.M)
for before, after in [('xml-on', 'xml_curl.conf.xml'), ('cdr-on', 'json_cdr.conf.xml')]:
    assert without_tls(work / before) == without_tls(work / after)
PY
rm "$CURL_ARGS"
API_BASE="http://api.example.invalid"
render
[[ "$RUNTIME_TLS_VERIFY" == false && ! -e "$CURL_ARGS" ]] || fail "HTTP must skip curl"
[[ "$(wc -l <"$WORK/warnings")" == 1 ]] || fail "one HTTP warning"
check_render false

# Exercise the real change detector with a local path and count actual writes.
: >"$WORK/writes"
write_runtime_api_config "$WORK/unchanged.xml" 'same content'
write_runtime_api_config "$WORK/unchanged.xml" 'same content'
[[ "$(wc -l <"$WORK/writes")" == 1 ]] || fail "unchanged file rewritten"
write_runtime_api_config "$WORK/unchanged.xml" 'changed content'
[[ "$(wc -l <"$WORK/writes")" == 2 ]] || fail "changed file not written"
printf 'runtime-tls-verify: ok\n'
