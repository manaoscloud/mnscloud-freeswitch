# MNSCloud FreeSWITCH Connector Skill

Use this contract when changing the `freeswitch/` module or publishing `manaoscloud/mnscloud-freeswitch`.

## Public Repository Boundary

This module is a public edge connector. It may run on MNSCloud, customer, or partner servers and
consume the MNSCloud API contract. It must be fully standalone and must not depend on the private
monorepo at runtime.

## Security Rules

- Do not commit secrets, tokens, private keys, provider credentials, customer data, production IPs, or
  tenant-specific values.
- Do not copy API-side authorization, billing, tenant scoping, routing ownership, or private business
  rules into this module.
- Do not add hidden API bypasses, static master tokens, default production credentials, or privileged
  shortcuts.
- Use placeholders in examples: `<api_base>`, `<node_uuid>`, `<token>`, `<tenant_domain>`.
- Node UUIDs generated, persisted, displayed, or sent by installers must be normalized to lowercase.
- Local secrets must be generated on the target host and stored with restrictive permissions.
- Permanent provider credentials stay out of source control. SignalWire repository tokens should be
  configured in MNSCloud Master Parameters and fetched by the installer with the node runtime token;
  they may also be provided interactively, by protected local file, environment variable, or installer
  argument.
- UI-generated PABX install commands may expose the server runtime token only once. The API must
  store only its hash, and regenerating the command must replace the previous token.
- Agent remains the preferred executor for remote operational commands after installation.

## Contract

- Product repository: `manaoscloud/mnscloud-freeswitch`
- Local installer: `scripts/install-freeswitch.sh`
- Runtime API consumer: MNSCloud PABX FreeSWITCH endpoints under `/api/v1/pabx/freeswitch/*`
- Local state prefix: `/etc/mnscloud/pabx`
- Install flags: `--api-base`, `--node-uuid`, `--runtime-token`/`--install-token`, and optional
  `--signalwire-token`.
- Install-time secret lookup: `POST /api/v1/pabx/freeswitch/install-config` with the runtime bearer
  token. Never print the returned SignalWire token in logs or generated commands.

## Checklist

- Validate `scripts/install-freeswitch.sh` with `bash -n`.
- Search the module for sensitive values before publishing.
- Keep all required installer helpers inside this repository.
- Keep the module consuming API contracts only.

## Contribution Governance

- External contributions must be submitted through Pull Requests.
- Follow `CONTRIBUTING.md`, `SECURITY.md`, `AGENTS.md`, and this `SKILL.md` before proposing changes.
- Do not add secrets, customer data, private infrastructure details, production domains/IPs, or hidden bypass logic.
- MNSCloud may choose to pay, sponsor, contract, or hire contributors when work demonstrates strong value, but paid work requires explicit written agreement and is never implied by opening a Pull Request.
- Keep security-sensitive decisions, tenant scope, billing, authorization, routing ownership, and secret resolution in the MNSCloud API/control plane.

## Gateway reconciliation

- Reconcile through `scripts/sync-freeswitch-runtime.sh`, which invokes the isolated Python helper.
- Accept retirement identities only from authenticated API materialization. Never infer authorization
  from a local gateway name, stale job payload, or a single-job environment whitelist.
- Preserve unchanged gateways; journal interrupted changes and serialize local execution.
- The installer must preserve existing canonical Sofia XML. First-install profile includes are
  valid previous state, but API snapshots must contain the external profile. Test both paths.
- FreeSWITCH `REGED` is registration state, independent of OPTIONS reachability. `DOWN` and local
  absence do not prove remote registrar removal; report remote removal as unconfirmed.
- Validate multiple removals, unchanged registrations, failure replay and unauthorized removal with
  `bash tests/sync-runtime-gateways.sh` before publishing.

## PhoneWeb contact-center agents

The installer enables `mnscloud-freeswitch-phone-agent.service`. It consumes local ESL callcenter::info bridge-agent-start/bridge-agent-end events and reconciles only `agent-<UUID>` (PhoneWeb) and `extension-<UUID>` (queue members without an agent record, which mod_callcenter otherwise reads only at module load) queue members from the authenticated control-plane `/pabx/runtime/agents` endpoint. Only AVAILABLE routes calls; PAUSED, ON_CALL and WRAP_UP do not. LOGGED_OUT removes memberships. The API owns session, tenant, queue and commercial authorization.

The bridge reads existing host-local node credentials without logging them, rejects HTTP redirects, and persists pending events with mode 0600 under its systemd StateDirectory. Duplicate events are idempotent in the control plane. A control-plane outage pauses managed members until recovery; retired memberships discard refused replay events. Legacy extension members remain outside the bridge.

Install/update/validate/rollback use the normal Agent module lifecycle. Validation requires the bridge service; rollback to a release predating it disables its service and removes the generated executable/unit. Tests: `python3 tests/phone-agent-runtime.py`. No direct host changes are required.

The event reader runs independently from HTTP synchronization: a local contact event immediately pauses the member and fences stale AVAILABLE responses until the durable event is acknowledged. Service shutdown retires only its managed memberships; the spool survives for replay. Runtime validation requires both an active service and a successful control-plane synchronization within 60 seconds.
