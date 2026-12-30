# MNSCloud FreeSWITCH

Public standalone FreeSWITCH edge connector for MNSCloud.

This repository installs and configures local FreeSWITCH runtime assets that consume the MNSCloud API
contract. It can run on MNSCloud, customer, or partner infrastructure.

## Boundary

- This repository is public and auditable by design.
- It must remain standalone and must not depend on the private MNSCloud monorepo at runtime.
- The MNSCloud API is the source of truth for authorization, tenant scope, routing ownership, billing,
  policy, and secret resolution.
- Do not commit secrets, customer data, production infrastructure values, provider credentials, or
  private business rules.

## Contract

- Product/runtime: `mnscloud-freeswitch`
- Project directory: `/opt/mnscloud/mnscloud-freeswitch`
- Installer: `scripts/install-freeswitch.sh`
- Normal update: `scripts/update-latest-freeswitch.sh`
- Explicit update: `scripts/update-freeswitch.sh --ref <release-tag>`
- Validation: `scripts/validate-freeswitch.sh`
- Rollback: `scripts/rollback-freeswitch.sh --ref <known-good-release-tag>`
- Shared package installer: `mnscloud-runtime-kit`
- Service: `freeswitch.service`
- Local state prefix: `/etc/mnscloud/pabx`
- Node UUID: `/etc/mnscloud/pabx/node.uuid`
- API base URL: `/etc/mnscloud/pabx/api.base`
- SignalWire repository token: `/etc/mnscloud/pabx/signalwire-repo.token`
- ESL secret: `/etc/mnscloud/pabx/freeswitch-esl.secret`
- FreeSWITCH config directory: `/etc/freeswitch`
- FreeSWITCH recordings: `/var/lib/freeswitch/recordings`
- XML Curl config: `/etc/freeswitch/autoload_configs/xml_curl.conf.xml`
- Event Socket config: `/etc/freeswitch/autoload_configs/event_socket.conf.xml`
- Runtime sync script: `scripts/sync-freeswitch-runtime.sh`

## Install

Install GitHub CLI if needed:
[cli/cli installation](https://github.com/cli/cli#installation).

Authenticate GitHub CLI:

```bash
gh auth login
```

Clone the private repository and install:

```bash
sudo install -d -m 0755 /opt/mnscloud
cd /opt/mnscloud
gh repo clone manaoscloud/mnscloud-freeswitch
cd /opt/mnscloud/mnscloud-freeswitch
sudo bash scripts/install-freeswitch.sh
```

The recommended production flow is to create the FreeSWITCH PABX server in MNSCloud and use
**Generate Install Command**. The platform returns a visible-once runtime token, stores only its hash,
and generates a command that clones/updates this repository and runs:

```bash
sudo bash scripts/install-freeswitch.sh \
  --api-base <api_base> \
  --node-uuid <node_uuid> \
  --runtime-token <visible_once_runtime_token>
```

FreeSWITCH package installation still requires the SignalWire repository token. In the recommended
flow, configure it once in Master Parameters > Integrations and the installer fetches it from the API
with the node UUID and visible-once runtime token. You can still provide it interactively when
prompted, through the local `/etc/mnscloud/pabx/signalwire-repo.token` file, or through
`SIGNALWIRE_REPO_TOKEN`/`--signalwire-token`. Do not commit this provider token.

When SignalWire rejects the saved token (expired or revoked), the installer asks the API for the
token in Master Parameters and saves it if it is a different one. Without a valid token on a host
that already has FreeSWITCH, the runtime kit disables the SignalWire apt source and keeps the
installed packages, so `apt-get update`, the Agent self-update and security patches keep working;
FreeSWITCH package updates resume on the next runtime update after a valid token is configured.

Before installing FreeSWITCH PABX, enroll `mnscloud-agent` on the host. The installer validates the
shared Agent prerequisite contract with
`/opt/mnscloud/mnscloud-agent/scripts/validate-agent.sh --require-active --require-enrolled`.
After FreeSWITCH is installed, the Agent derives and reports `voip.freeswitch.manage`.

See `freeswitch.md` and `SECURITY.md` for details.

### Install log and diagnostics

Every installer run appends its full session to `/var/log/mnscloud-install.log` (mode `0640`):
a `START` line with the module version, argument names (never values), host context (OS, kernel,
CPUs, RAM, swap, disk), every command with its complete stdout/stderr, and an `END OK` or
`END FAILED` line with elapsed time. Nothing is filtered or sent to `/dev/null`.

On any failure the log records the failing command plus diagnostics: installed `freeswitch*`
packages, the tail of `/var/log/apt/term.log`, `freeswitch.service` status, `free`, `df`, kernel
OOM/kill events since the install started, and failed systemd units. The install ends by running
`scripts/validate-freeswitch.sh`; because the external Sofia profile depends on the API runtime
sync, a failed final validation is logged as a warning instead of aborting.

To review a failed install: `grep -nE 'ERROR|END ' /var/log/mnscloud-install.log | tail`.

Right after boot, `unattended-upgrades`/apt-daily often hold the dpkg or apt lists lock. The
installer waits for those locks before any apt/dpkg command (up to 600s, override with
`MNSCLOUD_APT_LOCK_TIMEOUT`) and logs progress every 30s, instead of failing with exit 100.
Packages installed through `mnscloud-runtime-kit` use the same wait.

Runtime secrets (runtime token, Event Socket password, database password, SignalWire token) are
registered with the installer log and masked as `***` in every `RUN:`/failure line; `fs_cli`
checks read the Event Socket password from `/etc/mnscloud/pabx/freeswitch-esl.secret` instead of
passing it inline.

When the Event Socket or ACL configuration changes on a host where FreeSWITCH is already running
(for example after rotating the control secret by removing that file before an update), the
installer restarts `freeswitch` so the new settings take effect; `systemctl enable --now` alone
does not restart a running service.

### Runtime API TLS operations notes

The installer checks HTTPS `/api/v1/health` with a 10-second timeout and
`/etc/ssl/certs/ca-certificates.crt` (override with `FREESWITCH_RUNTIME_CA_BUNDLE`).
A successful preflight enables certificate and hostname verification for all three XML Curl
bindings and JSON CDR posts using that bundle. A failed preflight or an HTTP API base emits
one warning and retains the legacy verification-disabled settings.

The installer does not reload `mod_xml_curl` or `mod_json_cdr`: both read their configuration
at module load, so changed settings apply on the next FreeSWITCH start. Identical runtime API
configuration files are left untouched.

## Update

The normal operator path resolves the latest approved release at execution
time. It retains the node identity and credentials in `/etc/mnscloud/pabx/`,
reapplies the managed FreeSWITCH configuration, validates the service, and
automatically restores the previous checkout if the update cannot validate.

```bash
cd /opt/mnscloud/mnscloud-freeswitch
sudo ./scripts/update-latest-freeswitch.sh
```

Older installations that predate the lifecycle scripts need this one-time
bootstrap. It intentionally retrieves only the signed repository scripts; the
helper then checks out the approved release tag and performs the full update.

```bash
cd /opt/mnscloud/mnscloud-freeswitch
sudo git fetch origin main --tags --prune
sudo git checkout origin/main -- scripts/update-freeswitch.sh scripts/update-latest-freeswitch.sh scripts/validate-freeswitch.sh scripts/rollback-freeswitch.sh
sudo chmod +x scripts/{update-freeswitch,update-latest-freeswitch,validate-freeswitch,rollback-freeswitch}.sh
sudo ./scripts/update-latest-freeswitch.sh
```

For a planned rollback, use an explicit known-good release tag. This is the
only supported rollback path; do not use `git pull` as an operational update.

```bash
cd /opt/mnscloud/mnscloud-freeswitch
sudo ./scripts/rollback-freeswitch.sh --ref v0.1.4
```

Validate the installed runtime at any time:

```bash
sudo ./scripts/validate-freeswitch.sh
```

## Runtime synchronization

The MNSCloud Agent is the only control-plane executor for PABX runtime changes. When a trunk,
route, dial plan, or dial-plan rule changes, the API queues an Agent job for the server assigned to
that PABX. For FreeSWITCH, the Agent runs `scripts/sync-freeswitch-runtime.sh`, which retrieves the
authorized canonical Sofia configuration, replaces `sofia.conf.xml` atomically, reloads XML, and
reconciles the managed external Sofia gateways before rescanning the profile. A control-plane trunk
removal is a typed Agent reconciliation. The API materialization includes a server-scoped
`mnscloud-retirements` inventory. The module validates both Sofia and ACL documents before
mutation, holds a host lock, and compares only managed gateways. Unchanged gateways remain
loaded; changed and explicitly retired gateways are stopped before removal. FreeSWITCH 1.11.3
transitions `UNREGISTER` to `DOWN`, not `UNREGED`. Local `DOWN` or absence is **not** proof that
the carrier acknowledged removal: results explicitly retain `remoteRemoval=unconfirmed`.
An absent retired gateway is an idempotent local success and is never recreated just to delete it.

A private, non-secret phase journal under `/var/lib/mnscloud/freeswitch-reconcile` allows the next
attempt to finish activation from a fresh API snapshot after interruption. XML credentials remain
only in the root-controlled Sofia configuration. No credentials or credential digests are reported.
The module verifies loaded/removed gateways after rescan and returns separate configuration and
registration observations. It never restarts the whole Sofia profile for an ordinary trunk change.
Run `bash tests/sync-runtime-gateways.sh` for crash, removal, preservation and authorization tests.
Deploy the compatible API before this module, then the Agent with `voip.pabx.reconcile.v2`.
