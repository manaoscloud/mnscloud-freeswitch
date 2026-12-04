# FreeSWITCH

## Overview

This project includes a Debian 12-only FreeSWITCH installer that:

- Installs FreeSWITCH from the official SignalWire repo.
- Enables XML Curl modules for PABX integration.
- Optionally configures ODBC (MariaDB) for FreeSWITCH.
- Registers and starts the FreeSWITCH service.

Supported OS: Debian 12 only.

## How it works

The installer lives at `scripts/install-freeswitch.sh` and performs:

1. OS check (Debian 12).
2. Repo setup using SignalWire `fsget` (requires token).
3. Package install with explicit FreeSWITCH runtime modules, avoiding `freeswitch-meta-all`
   because that meta package pulls voicemail/mail transport dependencies such as `ssmtp`.
   The base package set includes `freeswitch`, `freeswitch-systemd`, `freeswitch-conf-vanilla`,
   SIP/XML Curl/XML dialplan/call center/audio file/tones/local stream runtime modules, build
   tools, `unixodbc`, `odbc-mariadb`, `libbcg729-0`, and `libbcg729-dev`.
   The installer also installs troubleshooting tools: `sngrep`, `tcpdump`, `ngrep`, `dnsutils`,
   `iputils-ping`, `traceroute`, `mtr-tiny`, `netcat-openbsd`, and `jq`.
4. Managed module generation in `/etc/freeswitch/autoload_configs/modules.conf.xml`, loading only
   modules whose `.so` files are present on the host.
5. XML Curl config generation at `/etc/freeswitch/autoload_configs/xml_curl.conf.xml`.
6. Clean SIP profile generation at `/etc/freeswitch/sip_profiles/internal.xml`.
7. Static demo directory cleanup under `/etc/freeswitch/directory`.
8. Optional ODBC DSN creation in `/etc/odbc.ini`.
9. `systemctl enable --now freeswitch`.

Before replacing any managed FreeSWITCH file or directory, the installer creates a one-time
`.bkp` copy beside the original path. Existing `.bkp` files are preserved.

XML Curl uses this endpoint:
`/api/v1/pabx/freeswitch` with FreeSWITCH native POST form payload.

The installer creates a persistent node UUID in `/etc/mnscloud/pabx/node.uuid` and sends it as
`node_uuid` in the XML Curl URL. The API also accepts `X-PABX-Node-UUID` for manual integrations.
The node UUID identifies the physical FreeSWITCH installation. The API resolves that value to
`VoipPabxServer.VpsUUID` internally, so FreeSWITCH does not need to know the database record UUID.

Production provisioning is Agent-first. Before FreeSWITCH is installed, the host
must have `mnscloud-agent` enrolled and active. The installer validates this with
`/opt/mnscloud/mnscloud-agent/scripts/validate-agent.sh --require-active --require-enrolled`.
After FreeSWITCH is installed, the Agent derives `voip.freeswitch.manage`. The app creates only a
short-lived Agent enrollment token; the Agent runtime token is issued directly to the server and is
never shown in the browser. Local PABX runtime updates should be applied through Agent jobs and
recorded in tenant/global Activity Logs.

## Codecs

The mnscloud default media order is:

```text
OPUS,PCMU,PCMA,G729,G722,H264
```

G.729 is standardized on the free `bcg729` library from the Debian repositories. The installer
installs `libbcg729-0` and `libbcg729-dev`, disables the commercial `mod_com_g729` if it is
present in `modules.conf.xml`, disables `mod_g729`, removes `freeswitch-mod-g729` from previous
installer attempts, and enables `mod_bcg729` only when the module exists.

If the configured repositories do not provide a ready `freeswitch-mod-bcg729` package, the
installer tries to build `mod_bcg729.so` from the local source in
`freeswitch/codecs/mod_bcg729`. The local source keeps reinstalls from depending on online
downloads. If the local directory is missing, the fallback source is configured by
`FREESWITCH_BCG729_SOURCE_URL` and `FREESWITCH_BCG729_SOURCE_REF`; the default is
`https://github.com/xadhoom/mod_bcg729.git` pinned at commit
`4203247dee4719545005ec7ab9ea536fc83df1d8`. The build uses the system `libbcg729` library and
FreeSWITCH headers. It does not install or enable the paid/ambiguous SignalWire G.729 module.

H.264 is enabled as a video codec/pass-through capability. The Provider `Default Audio Codecs`
and `Default Video Codecs` selections are the source of truth for generated directory/gateway
configuration; extension and trunk codec selections override Provider defaults only when filled.

The generated `xml_curl.conf.xml` creates explicit bindings:

- `directory`: extension authentication and directory lookup.
- `dialplan`: inbound DID routing lookup.
- `configuration`: complete `sofia.conf` rendering, including managed profiles and gateways.

Do not bind XML Curl without a `bindings` attribute. The `configuration` binding must only return
complete FreeSWITCH configuration XML. For `sofia.conf`, the API must render the full Sofia config
with profile settings and managed gateways; returning only dynamic gateways replaces the local
profile with an incomplete profile and Sofia will fail with `No Settings, check the new config!`.

## Inbound Routing

FreeSWITCH inbound routing is rendered by the API through the XML Curl `dialplan` binding. The
handler resolves the tenant from the requested SIP domain and then resolves the destination by exact
DID or by `VoipPabxInboundRoute.VriPattern`.

The minimal supported route types are:

- `extension`: bridges to the registered user with `sofia_contact(user@domain)`. The XML Curl
  renderer sets `continue_on_fail=true`, a bounded `call_timeout`, and an explicit post-bridge
  hangup cause. If the extension has no active registration and no configured fallback destination,
  the call must end deterministically with `USER_NOT_REGISTERED` instead of ringing indefinitely.
- `external`: bridges through the first enabled outbound/both FreeSWITCH gateway on the same PABX
  when the target is an external destination record, or through the first tenant gateway when the
  route stores a free number.
- `group`: bridges to enabled group members in priority order.
- `queue`: uses the native `mod_callcenter` application for FreeSWITCH-backed PABX queues. The
  installer must install `freeswitch-mod-callcenter` and load `mod_callcenter`; without it,
  basic PABX features continue to work but FreeSWITCH queue routes cannot execute. XML Curl serves
  `callcenter.conf` from the canonical `VoipPabxQueue`, `VoipPabxQueueMember`, and
  `VoipPabxQueueAgent` records. When a queue member extension has a queue agent, `LOGGED_OUT`
  removes it from the active tier, `AVAILABLE` exposes it as available, and `PAUSED` exposes it as
  `On Break`. Extensions without a queue agent remain fixed queue members for compatibility.
- `ivr`: answers, plays the configured prompt, collects one digit with `play_and_get_digits`, and
  then dispatches the result through a second generated extension using `execute_extension`. In
  `offline` media delivery mode, the prompt path must come from a completed
  `VoipPabxMediaFileSync` for the target PABX server. In `online` media delivery mode, the XML Curl
  renderer must provide the prompt as
  `<api-origin>/api/v1/pabx/media/<nodeUUID>/<mediaUUID>/content/<filename>?token=<runtime-credential>`.
  The API endpoint proxies the tenant-scoped media content and the filename suffix preserves a real
  audio extension for PBX media handling. Some FreeSWITCH 1.11 packages expose `mod_http_cache`
  APIs while failing to register the `http_cache://` file interface, so the renderer must not rely
  on remote HTTP file formats at call time. For online prompts, XML Curl downloads the URL with
  `curl` into `/var/cache/freeswitch/mnscloud/${uuid}-ivr.wav`, plays that local file, and then
  collects the digit with `play_and_get_digits` using the documented `silence` prompt. The installer
  must keep `/var/cache/freeswitch/mnscloud` writable by the `freeswitch` user. If no playable media path can be
  resolved, the renderer intentionally falls back to
  `silence_stream://1000` rather than blocking the route. IVR digit matching must happen after digit
  collection; conditions that read `${ivr_digit}` in the same XML condition that collects the digit
  will be evaluated too early by FreeSWITCH.

This keeps route changes API/database driven. FreeSWITCH only needs XML Curl active and does not need
static per-route dialplan files.

When a bridge destination cannot be reached, the API-generated dialplan must not leave the caller in
synthetic ringback. The expected fallback causes are `USER_NOT_REGISTERED` for direct extension
routes, `NO_ANSWER` for groups/queues with no reachable members, and `NORMAL_TEMPORARY_FAILURE` for
external/gateway failures. Voicemail or alternate forwarding should be modeled as an explicit route
or future feature, not as an implicit engine fallback.

## Operational lifecycle

First installation uses the generated MNSCloud install command or, from an
already cloned repository, `sudo bash scripts/install-freeswitch.sh`. Normal
updates must resolve the current approved release instead of tracking a branch:

```bash
cd /opt/mnscloud/mnscloud-freeswitch
sudo ./scripts/update-latest-freeswitch.sh
sudo ./scripts/validate-freeswitch.sh
```

The update retains `/etc/mnscloud/pabx/`, applies the canonical configuration,
validates FreeSWITCH and the external Sofia profile, and restores the previous
commit when validation fails. To return intentionally to a known-good release:

```bash
sudo ./scripts/rollback-freeswitch.sh --ref <known-good-release-tag>
```

## Local installer state

Na primeira execução, o instalador solicita a URL base da API e salva em
`/etc/mnscloud/pabx/api.base`. O token/PAT do repo SignalWire é solicitado com entrada visível,
para que o operador consiga conferir o que digitou ou colou, e salvo em
`/etc/mnscloud/pabx/signalwire-repo.token`, com permissão restrita. Essas informações não ficam no
`.env`.

O instalador ainda aceita variáveis runtime pontuais para seleção SIP/RTP local, mas não lê esses
valores do `.env`:

- `FREESWITCH_LOCAL_IP` (optional, default: `$${local_ip_v4}` in FreeSWITCH config).
- `FREESWITCH_EXT_SIP_IP` (optional runtime-only override) Explicit public SIP IP.
- `FREESWITCH_EXT_RTP_IP` (optional runtime-only override) Explicit public RTP IP.
- `FREESWITCH_AUTO_DISCOVER_PUBLIC_IP` (optional runtime-only, default: `1`) Set to `0` to disable
  automatic public IPv4 discovery and keep `auto-nat` unless explicit external IPs are provided.

O control plane ESL é configurado pelo instalador com porta `8021`, listen em `0.0.0.0`,
ACL `mnscloud-control` descoberta automaticamente e senha forte local em
`/etc/mnscloud/pabx/freeswitch-esl.secret`. Esses dados são enviados no heartbeat e persistidos no
cadastro `VoipPabxServer`, sem depender de overrides no `.env`.

External SIP/RTP IPs are resolved in this order: explicit runtime env override, API-validated
`VoipPabxServer.VpsPublicIPv4`, public IPv4 discovery over HTTPS, then `auto-nat`. The installer does
not read `FREESWITCH_EXT_SIP_IP`, `FREESWITCH_EXT_RTP_IP`, or
`FREESWITCH_AUTO_DISCOVER_PUBLIC_IP` from `.env`; keep those as per-run overrides only.

## Managed FreeSWITCH files

The installer treats these paths as mnscloud-managed and writes clean versions:

- `/etc/freeswitch/autoload_configs/modules.conf.xml`
- `/etc/freeswitch/autoload_configs/sofia.conf.xml`
- `/etc/freeswitch/autoload_configs/xml_curl.conf.xml`
- `/etc/freeswitch/autoload_configs/event_socket.conf.xml`
- `/etc/freeswitch/autoload_configs/acl.conf.xml`
- `/etc/fs_cli.conf`
- `/etc/freeswitch/sip_profiles/internal.xml`
- `/etc/freeswitch/directory`
- `/etc/odbc.ini` when ODBC env vars are provided

The generated internal SIP profile is domain-neutral for multitenant PABX. It intentionally does
not set `force-register-domain`, `force-subscription-domain`, or `force-register-db-domain`.
SIP clients must register using the tenant PABX domain as realm/domain.

The internal profile is NAT-aware for remote softphones. It keeps `sip-ip`/`rtp-ip` on the local
interface and advertises `ext-sip-ip`/`ext-rtp-ip` from the explicit/API/discovered public IP. The
profile also enables `local-network-acl=localnet.auto`, `apply-nat-acl=nat.auto`,
`aggressive-nat-detection`, `NDLB-force-rport`, `NDLB-connectile-dysfunction`,
`NDLB-received-in-nat-reg-contact`, and `rewrite-contact` so remote registrations behind carrier NAT
keep the received IP/port instead of trusting private Contact data.

## Optional DB (ODBC) configuration

If these are provided, the installer writes `/etc/odbc.ini`:

- `FS_DB_HOST` (or `DB_HOST`)
- `FS_DB_PORT` (or `DB_PORT`, default `3306`)
- `FS_DB_NAME` (or `DB_NAME`)
- `FS_DB_USER` (or `DB_USER`)
- `FS_DB_PASS` (or `DB_PASS`)

## Output files

- XML Curl config: `/etc/freeswitch/autoload_configs/xml_curl.conf.xml`
- ESL secret: `/etc/mnscloud/pabx/freeswitch-esl.secret`
- Local `fs_cli` config: `/etc/fs_cli.conf`
- Node UUID: `/etc/mnscloud/pabx/node.uuid`
- ODBC DSN: `/etc/odbc.ini`
- Logs: `/var/log/freeswitch/xml_curl`

## Troubleshooting

- If packages are missing, set `FREESWITCH_REPO_SUITE=bookworm` and rerun.
- Ensure the SignalWire token is valid and has repo access.
- If node binding fails, confirm the registered PABX server has `VpsHostname`, `VpsPublicIPv4`,
  `VpsPublicIPv6`, `VpsPrivateIPv4`, or `VpsPrivateIPv6` matching this host, or copy
  `/etc/mnscloud/pabx/node.uuid` into `VpsNodeUUID`.
- Confirm the API is reachable at `$(cat /etc/mnscloud/pabx/api.base)/api/v1/pabx/freeswitch`.
- HTTP 401 from `mod_xml_curl` means the server-side runtime credential provisioned by the Agent is
  not accepted by the API, or FreeSWITCH has not reloaded
  `/etc/freeswitch/autoload_configs/xml_curl.conf.xml`.
- If plain `fs_cli` cannot connect, verify `/etc/fs_cli.conf` has a `[default]` section and the
  password matches `/etc/mnscloud/pabx/freeswitch-esl.secret`.
- Confirm media support with `fs_cli -x "show codecs" | grep -Ei "G729|H264"` and
  `fs_cli -x "module_exists mod_bcg729"`.
- Confirm the module load log shows bindings such as `[directory]`, `[dialplan]`, and
  `[configuration]`, not `[]`.
- Confirm ESL is restricted by `mnscloud-control`; the installer always allows `127.0.0.1/32` for
  local `fs_cli` and adds the API/worker source IPs for remote control.
- Keep SIP domains dynamic for multitenant PABX. Do not hard-code a single tenant domain in
  `sip_profiles/internal.xml`; use the domain/realm sent by the SIP client.

## Engine log settings (server Logs tab)

The PABX server **Logs** tab (enable, level `error|warning|notice|info|debug`, retention 1-90 days)
is applied by `mnscloud-freeswitch-logs.timer`, installed by the installer and run every minute as
root from `/usr/local/lib/mnscloud/engine-logs/freeswitch-logs.py` (shared core:
`scripts/mnscloud_engine_logs.py`, identical in every engine repository).

- Source: authenticated `POST /api/v1/pabx/runtime/log-config` with the node identity; HTTPS only, no
  redirects. When the API is unreachable the last applied settings stay in force.
- Disabled log = level `error` (errors and security events are always kept). Debug is a 4 hour
  window decided by the API; it falls back to `notice`. Below 15% free disk debug/info are capped at
  `notice`.
- Live apply: `reload mod_logfile`, `fsctl loglevel`, `sofia loglevel all 0|9` and `sofia global siptrace on|off` (debug only). `logfile.conf.xml` is rendered by the script. Re-applied after an engine restart.
- Retention: Native rotation (`rotate-on-hup` + `fsctl send_sighup`) of `/var/log/freeswitch/freeswitch.log`, gzip, deletion past the retention; `xml_curl/` debug files follow the same retention. `json_cdr/` is never touched (failed CDR posts are billing data). The shared installer log `/var/log/mnscloud-install.log` follows the same
  retention.
- Status: `journalctl -u mnscloud-freeswitch-logs` (one JSON line per run, never tokens).
- Tests: `python3 tests/engine-logs.py && python3 tests/freeswitch-logs.py`.


## PhoneWeb contact-center agents

The installer enables `mnscloud-freeswitch-phone-agent.service`. It consumes local ESL callcenter::info bridge-agent-start/bridge-agent-end events and reconciles only `agent-<UUID>` (PhoneWeb) and `extension-<UUID>` (queue members without an agent record, which mod_callcenter otherwise reads only at module load) queue members from the authenticated control-plane `/pabx/runtime/agents` endpoint. Only AVAILABLE routes calls; PAUSED, ON_CALL and WRAP_UP do not. LOGGED_OUT removes memberships. The API owns session, tenant, queue and commercial authorization. mod_callcenter keeps tiers in its own database across reloads and restarts, so each synchronization also lists the engine tiers (`callcenter_config tier list`) and deletes every `agent-`/`extension-` tier of an `mnscloud-` queue that is neither in the desired list nor in the `configured` list (the `callcenter.conf` members) the API returns; each removal is logged with the member name. An API without `configured` disables this pruning.

The bridge reads existing host-local node credentials without logging them, rejects HTTP redirects, and persists pending events with mode 0600 under its systemd StateDirectory. Duplicate events are idempotent in the control plane. A control-plane outage pauses managed members until recovery; retired memberships discard refused replay events. Legacy extension members remain outside the bridge.

Install/update/validate/rollback use the normal Agent module lifecycle. Validation requires the bridge service; rollback to a release predating it disables its service and removes the generated executable/unit. Tests: `python3 tests/phone-agent-runtime.py`. No direct host changes are required.

Queue observations use a separate authenticated local ESL queue-list query. Only aggregate count/wait is sent to the API; caller details are neither persisted by the bridge nor logged. Counters expire in the control plane. The bridge never follows redirects or prints local credentials.

The event reader runs independently from HTTP synchronization: a local contact event immediately pauses the member and fences stale AVAILABLE responses until the durable event is acknowledged. Service shutdown retires only its managed memberships; the spool survives for replay. Runtime validation requires both an active service and a successful control-plane synchronization within 60 seconds.
