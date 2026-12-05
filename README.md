# sim-lab-basic — R770 offline deployment kit

> **Status (2026-11-13):** closed to new scope. The bundle cut on 2026-11-12
> installed to INSTALLED from a bare host on the staging VM, survived a reboot
> and re-entered cleanly (`docs/rehearsals/2026-11-12-final-pass.md`). The one
> step left is the operator's install on the real R770 with that bundle.
> Everything deferred is listed in `docs/backlog.md`.
>
> **Reopened for one item (2026-12-01):** the R770's storage step.
> `scripts/r770-storage-apply.sh` and `scripts/r770-phase3-run.sh` joined the
> kit so the Proxmox rehearsal can run them before the R770 does
> (`docs/superpowers/specs/2026-12-01-phase3-in-rehearsal-design.md`).

Both sides of the air gap, in one clone. `staging/` builds the bundle on the
internet-connected staging host; `scripts/` **takes the bundle onto the
air-gapped Dell PowerEdge R770 and stands the services up** — verified, gated,
idempotent, and with evidence for every step. Nothing under `scripts/` reaches
the internet, and the only version pins in the kit are in the fetch script's
pin block, their one owner.

```
Staging host (internet)      staging/r770-build-bundle.sh → bundle-YYYYMMDD/
        │  checksummed ext4 media, carrying the bundle AND this kit side by side
        ▼
R770 (air-gapped, Ubuntu 24.04)   three independent entry points, each gated and evidenced:
                                     scripts/r770-malcolm-deploy.sh full
                                     scripts/r770-gns3-deploy.sh full
                                     scripts/r770-docs-deploy.sh full
                                   plus the optional front door (portal-deploy), once Malcolm is up
        ▲
iDRAC (out-of-band)               recovery path — prove it before any change to management networking
```

## Cutting a bundle (staging host)

```bash
KIT_SRC_ROOT=<this kit's checkout> ./staging/r770-build-bundle.sh   # preflight → fetch → manual-items pause → manifest → verify --strict
```

The fetch's `kit` stage ships this kit's committed tree into the bundle as
`kit/`, so it needs `KIT_SRC_ROOT` to name the checkout (`staging/README.md`).

Exit **0** gated clean · **2** built with warnings to disposition · **1**
failed, do not move the media. `staging/README.md` says what each of the four
scripts does and how to change them.

## Quick start

On the R770, as root, with the media mounted (device name **discovered** with
`lsblk`, never assumed). Malcolm, GNS3 and the docs pipeline
(`scripts/r770-docs-deploy.sh`) are three independent pipelines, each its own
`full` entry point; run any of them first, or all three back to back — the
shared bundle-prep steps are idempotent, so each later pipeline's copy of
`preflight`/`gate`/`copy`/`apt`/`phone-home`/`docker`/`files` just reports
"already done":

```bash
sudo ./scripts/r770-malcolm-deploy.sh full \
    --bundle /mnt/bundle/bundle-YYYYMMDD \
    --media /mnt/bundle --device /dev/<discovered>

sudo ./scripts/r770-gns3-deploy.sh full \
    --bundle /mnt/bundle/bundle-YYYYMMDD \
    --media /mnt/bundle --device /dev/<discovered>
```

The offline analyst wiki is a third, equally independent pipeline, built with
the bundle's own mkdocs image and published to `/srv/www/docs`:

```bash
sudo ./scripts/r770-docs-deploy.sh full \
    --bundle /mnt/bundle/bundle-YYYYMMDD \
    --media /mnt/bundle --device /dev/<discovered>
# later, to rebuild just the wiki from the copied bundle:
sudo ./scripts/r770-docs-deploy.sh full --bundle /srv/bundles/bundle-YYYYMMDD --only build
```

Once Malcolm is up, the optional front door (one certificate, the three `.lab`
vhosts, `docs.lab` serving whatever the docs pipeline last published) is a
separate, explicit sequence:

```bash
sudo ./scripts/r770-portal-deploy.sh ca
sudo ./scripts/r770-portal-deploy.sh cert
sudo ./scripts/r770-portal-deploy.sh htpasswd   # needs Malcolm's auth step already run
sudo ./scripts/r770-portal-deploy.sh nginx
```

With GNS3's `labnet` done (and Malcolm's live capture on, to see the traffic),
a scenario from the pack is three commands:

```bash
sudo ./scripts/r770-scenario.sh up ipsec-esp --bundle /srv/bundles/bundle-YYYYMMDD
sudo ./scripts/r770-scenario.sh traffic ipsec-esp     # 60 s of known traffic, a run record in r770-evidence/
sudo ./scripts/r770-scenario.sh down ipsec-esp
```

IPsec over simulated WANs is built on top of the pack, rehearsed 2026-11-10, with open
findings (`docs/rehearsals/2026-11-10-ipsec-wan.md`): `s0-w1` (the plaintext baseline) and `s1-w1-ss` (IKEv2/ESP site to
site across a single-ISP underlay); `r770-scenario.sh record` (outer and inner
reference PCAPs, `--impair`, timed `--events`, ground truth under `gt/`),
`verify` (tshark over the run directory) and `ingest` (the captures into
Malcolm, tagged by run id); and `scripts/r770-wan.sh` (netem WAN profiles on a
kit TAP). See the runbook's "IPsec & simulated-WAN scenarios" section and
`docs/superpowers/plans/2026-10-07-ipsec-wan-scenarios.md`.

Exit **0** every step clean · **2** finished with warnings to disposition ·
**1** a step refused or failed — fix it, then rerun with `--from <step>`
(`full` only).

Every gate prints *current · proposed · rollback* and waits for a `y`, or for
`--yes`. An unattended run (`--non-interactive`) without `--yes` stops at the
first gate on purpose: a gate is a question, and a run that cannot answer must
not assume. `--dry-run` prints every command instead of executing it.

Read `docs/deployment-runbook.md` before the first run; it shows which steps
need what on the box first — each step checks its own prerequisites and refuses by name.

## What's here

| Path | What |
|---|---|
| `scripts/r770-import-bundle.sh` | Bundle in: preflight, gate (the verifier **that travels in the bundle**), copy, local APT repo, phone-home neutralised, Docker (then `storage`: where `docker load` will really write, and whether it fits — also runnable alone, read-only), the VM/GNS3/enrichment/docs payload into place. No generic image loading — Malcolm, GNS3 and docs each load their own |
| `scripts/r770-capture-ports.sh` | Physical capture ports: `apply` (gated) renders one silent, promiscuous `.network` per port you name and enables the boot-time offload unit; `status` proves a port. Run by Malcolm's `full` as its `capture` step |
| `scripts/r770-malcolm-deploy.sh` | Malcolm: `full` runs its own bundle-in prep, then load/assert-tags, unpack, capture (physical capture ports), configure by replaying the kit's config template through the installer, secrets, auth, the port rebind, start with Malcolm's own script; then `inventory` (read-only, what Dashboards holds), `dashboards` and `arkime-views` (the lab's IPsec saved searches and views, each asserted back after install) |
| `scripts/r770-gns3-deploy.sh` | GNS3: `full` runs its own bundle-in prep, then load/assert-tags for the docker-node images, venv from the wheelhouse (`--no-index`), service user, config owned by that user, systemd unit on 127.0.0.1, then `labnet`: the hub-mode lab bridge whose mirror (`lab_mirror0`) Malcolm captures with `--capture-ifs` |
| `scripts/r770-docs-deploy.sh` | The analyst wiki: `full` runs its own bundle-in prep, then load/assert-tags for the mkdocs image, then `build` (`--network none`) with an atomic publish to `/srv/www/docs` — a failed build never leaves `docs.lab` empty |
| `scripts/r770-scenario.sh` | The scenario pack's driver: `list`, `up` (import into GNS3, start, configure each node, wait until ready), `traffic` (a bounded window and a run record under `r770-evidence/`), `record` (`traffic` with an outer capture on the TAP and inner captures inside node netns, an idle tail, and a run directory with `run.conf`, drop stats and `sha256sums` under `/data/pcap/cases`; `--impair <profile>@a` or `@b` shapes a TAP through `r770-wan.sh` for the run, `--events <file>` runs timed events, one per line, logged to `events.log`), `verify <run-dir>` (the run's `pcap-expect.txt` rows with `tshark`, decryption only with discovered keys, zero kernel drops, `expected.md` in the run directory; no GNS3 needed), `ingest <run-dir>` (the run's captures into Malcolm's upload drop-off as `<run-id>,<view>.pcapng`, by the names `run.conf` lists, never `gt/`), `down`, `status`. Not gated: it touches only the projects it imported |
| `scripts/r770-wan.sh` | WAN impairment on kit TAPs only: `apply <profile> <lab-tapN>`, `show`, `clear`; profiles in `config/wan/profiles/`. Not gated: it touches only interfaces `labnet` created |
| `scripts/r770-e2e.sh` | The whole lab end to end in one command: validates the mirror, Malcolm's capture and GNS3, runs every scenario (up → traffic → down), then judges every run in Malcolm with `check`; one report under `r770-evidence/`. A test runner, not a deploy step — not gated |
| `scripts/r770-install.sh` | The offline installer: `discover` (what the host has; a template with nothing chosen), `wizard` (pick from what was found), `plan` (every gated change under `--dry-run`, in one review), `run` (import, gns3, malcolm, docs, portal, dashboards, validate, e2e; INSTALLED only when every step is clean), `status`. Ships in every bundle as `kit/scripts/r770-install.sh` |
| `scenarios/` | Ten repeatable GNS3 scenarios built from bundled images (`client-server`, `ipsec-esp`, `ospf`, `bgp`, `dns`, `tls`, `ssh`, `s0-w1`, and `ipsec-ike` and `s1-w1-ss`, which need a bundle carrying the strongSwan image), each on the mirrored `br-lab` through two kit TAPs, the Clouds `tap-a` and `tap-b` |
| `scripts/r770-portal-deploy.sh` | The optional front door, run after Malcolm: easy-rsa CA generated here, one three-SAN cert (`malcolm gns3 docs`.lab), vhosts (`nginx -t` before reload, probe after); serves the wiki the docs pipeline built |
| `scripts/r770-storage-apply.sh` | The R770's storage step, run before the installer: the lab's nine logical volumes in the volume group `ubuntu-vg0`. `--plan` (the default, read-only: each volume's state and the exact commands), `--apply --lv NAME` (one volume: create, format, fstab with a backup, mount; restores fstab and names the undo when a step fails), `--grow-var` (`lv-var` to 50 GiB online). Never names a block device. Its layout table is the layout's owner, kept equal to the import preflight's list by a test. `STORAGE_TEST_SCALE_PCT=N` shrinks every row to N percent for a rehearsal clone, says so on the first line, and is refused on a volume group that could hold the full layout (the R770's) |
| `scripts/r770-phase3-run.sh` | The storage step as one sequence: `check` (read-only: identity, the storage script's hash, discard support, fstab's last byte, the plan) and `apply [--fstrim]` (grow `/var`, every volume with `lv_pcap` last, post-checks; stops at the first failure) |
| `scripts/r770-airgap-check.sh` | Read-only posture report: no APT source, resolver, mirror, proxy, snap or pip index points outside |
| `scripts/r770-validate.sh` | The lab's capability checks as a check · expected · observed · verdict · evidence table; SKIP with a reason, never silence |
| `staging/` | The bundle pipeline: preflight, fetch (the pin owner), the one-command builder, and the verifier the fetch places inside every bundle. Runs on the staging host only |
| `harness/r770-staging-vm.sh` | Rehearsals only, run on the operator's machine: drives the Proxmox VM that stands in for the R770 through `qm` over ssh — `status`, `rollback`, `start`, `stop` (each **gated**; a `start` or `stop` that would change nothing is a PASS with no gate), `snapshot` (never overwrites), `airgap on|off` (**gated**; the internet NIC link-down, proven by a probe from inside the guest), `wait-ssh`, `tunnel`. Destroys nothing; every name is an argument. Every ssh goes through its own per-run config (`ssh -F`, mode 0600, built from `--pve --pve-user --identity`; the guest only by ProxyJump through the hypervisor with its own known_hosts), shared with the E2E driver via `harness/lib/ssh-config.sh`; `~/.ssh/config` is never used and nothing in `~/.ssh` is written (the hypervisor's key is checked against `~/.ssh/known_hosts`) |
| `harness/r770-proxmox-e2e.sh` | Rehearsals only, run on the operator's machine: the lab end to end on a throwaway Proxmox VM — `provision` (full `qm clone` of a prepared Ubuntu 24.04 cloud-init template, **gated**; refuses a VMID the cluster has and any NIC on a bridge with a physical port), `storage` (the R770's storage step on a clone of an `--layout r770` template: the bundle's own `r770-phase3-run.sh` pushed to the clone, `check`, then `apply` only when check refused nothing, then each of the nine mount points proven with `findmnt`; `--storage-scale PCT` shrinks the layout for the clone as a test-host aid; refuses a clone that already holds the volumes; run by `all` exactly when the template has that layout), `deploy` (the bundle onto a media disk the clone carries, then the bundle's own `r770-install.sh plan` and `run --yes`; while the installer runs the guest's memory is sampled into `r770-evidence/` every `--mem-every` seconds, each sample ended on the operator's machine after `--mem-timeout` seconds and then logged unanswered, and the installer is aborted only on a trigger the operator gives: `--mem-floor MIB` or `--abort-silent N`, neither with a default; `--installer-env NAME=VALUE` passes `MALCOLM_OS_MEM_G` or `MALCOLM_LS_MEM_M`, and no other name, to that installer as a test-host aid for a clone too small for the heaps the kit computes — a pass with capped heaps does not prove the R770's own heap sizing), `--pool-limit PCT` makes `provision` and `deploy` refuse when the storage's use on the Proxmox host is over the operator's limit (no default; an unreadable figure is a refusal), `verify` (the installed `r770-validate.sh`), `teardown` (`qm destroy --purge`, **gated**, only a VM whose description carries the run id in the local marker; volumes it cannot attribute are reported, never deleted), `all` (teardown always attempted, and only of the clone that invocation made; an install that invocation's own deploy started and that then failed or was aborted is still verified, as a partial install), and `capture` (with `--capture-feed`: marked packets sent onto each capture bridge from the Proxmox host by `harness/lib/marker-send.py`, counted on the guest NIC and found in Malcolm; the management port refused as a capture port; the management path unchanged and answering; optionally all of it again after a reboot). Every value is an argument; every ssh goes through an ssh config the run writes from them (`--pve`, `--pve-user`, `--identity`; the guest by ProxyJump), never `~/.ssh/config` |
| `harness/r770-proxmox-prep.sh` | Rehearsals only, run by the operator **on the Proxmox host** (never by an agent): the one-time preparation `r770-proxmox-e2e.sh` expects — `bridge` (a host-only bridge with the host's address on it and forwarding off on it; refuses a physical port and a subnet overlapping any of the host's addresses, routes or gateways; checks sshd allows the ProxyJump the operator uses to reach the guests; FAILs if forwarding or a NAT rule would let the guests out), `key` (the cloud-init user's public key file, never over a different one), `template` (an Ubuntu 24.04 cloud-init template, never booted: a capture stand-in NIC, `scsi9` free, and vendor data that lays out the import preflight's volumes on each clone's first boot; `--layout r770` instead makes only the volume group `ubuntu-vg0` and a stand-in `lv-var` there, leaving the lab's volumes to the kit's storage scripts as on the R770; a template is built with one layout and a rerun asking for the other FAILs), `all`; and, separately, `staging-vm` (the internet-connected staging host as a plain cloud-init VM on the uplink bridge, left stopped; never part of `all`). Every change **gated**; anything already in place is reported, not redone |
| `harness/r770-site-shot.ps1` | Rehearsals only, operator PC (PowerShell): one screenshot of one `.lab` page through the harness tunnel, in a private headless browser whose resolver maps the three names to loopback — the hosts file is never edited. An optional auth file supplies the login without it reaching a command line. No bats suite; proven by use in the rehearsal record |
| `docs/rehearsals/` | One record per rehearsal: bundle, kit commit, stand-ins, a verdict per step with its transcript's name |
| `scripts/lib/common.sh` | The one set of seams (`KIT_ROOT`, `KIT_DRY_RUN`, `KIT_YES`, `KIT_NON_INTERACTIVE`, `KIT_EVIDENCE_DIR`), gates, rendering, image-list handling, `run_step`/`step_index` (what `full` uses to slice its step sequence), the call into the bundle's verifier |
| `scripts/lib/expect.sh` | One scenario `expect.txt` row as the Arkime expression and the Dashboards (KQL) query that find it — the one translator behind the generated scenario searches and views and `r770-scenario.sh check`; refuses a protocol it does not know |
| `scripts/lib/malcolm-api.sh` | Malcolm's Dashboards and Arkime APIs through 127.0.0.1:8443 only, the credential through a 0600 netrc and never argv — sourced by `r770-malcolm-deploy.sh` and `r770-scenario.sh` |
| `config/` | nginx vhosts, GNS3 template + unit, Malcolm config template + saved objects, mkdocs — `config/README.md` says how each differs from its proven copy |
| `docs/deployment-runbook.md` | The R770-side procedure: the Malcolm, GNS3 and docs pipelines, and the optional front door, with the gate you will see and the failure each step prevents |
| `docs/rollback.md` | Per step: what changed, where the backup is, the exact undo, what is not reversible |
| `docs/validation.md` | Areas, opt-in flags, what SKIPPED means, how a FAIL is handled |
| `docs/secrets-locations.md` | Where every generated credential lives, by location and mode only |
| `docs/wiki/` | The analyst wiki source, built by `scripts/r770-docs-deploy.sh` and served at `docs.lab` on the R770 |
| `docs/CODEMAPS/` | Token-lean maps for getting oriented fast: `architecture.md` (the two hosts, the three pipelines plus the front door, what `common.sh` owns), `stages.md` (pipeline → script → `full` step sequence → operator-invoked extras, and which steps are gated), `dependencies.md` (the bundle layout, packages required but never installed, the loopback port map). They name owners rather than restating them |
| `tests/` | `./tests/run.sh` — shellcheck with no exclusions, and bats suites that stub every host tool and write into a fake root. Offline, read-only, never a real bundle |
| `.claude/settings.json` | Agent guardrails for a session opened in this kit: destructive disk commands, `curl`/`wget`/`pip install`/`docker pull`/`snap` denied; every kit script is allowed by name |
| `CLAUDE.md` | Operating rules for an agent working in this kit |

## Two rules the kit enforces on itself

- **The verifier is the bundle's.** `r770-bundle.sh verify` ships inside the
  bundle root and is covered by the bundle's manifest; the kit calls that copy
  and ships none of its own. A hand-rolled checksum gate cannot see files added
  after the manifest was written, and `tests/no-legacy-manifest.bats` refuses
  one.
- **One pin owner.** `staging/r770-offline-fetch.sh` carries the pin block;
  nothing else in the kit may restate a version.
  Image tags on the R770 side are read from the bundle's `*/image-list.txt`,
  the Malcolm installer is found by glob and its version derived from its
  filename, the config templates carry tokens. `tests/no-pins.bats` fails on
  any `x.y.z` outside the owner that is not an address or a `0.0.0-fixture`.
  What a bundle carries is in its own `BUNDLE_NOTES.md`.

## Evidence

Every script tees its transcript to `./r770-evidence/<script>-<host>-<ts>.log`
(`KIT_EVIDENCE_DIR` moves it); `r770-validate.sh` also writes
`validation-<host>-<ts>.md`. Archive that directory off the box, next to the bundle it ran against, when the cycle is recorded — an assertion is not evidence, a transcript is.

## Tests

```bash
sudo apt-get install -y shellcheck bats     # once, on any Linux box (not the R770)
./tests/run.sh
```

Never commit secrets, keys, evidence, or a bundle to this repo.
