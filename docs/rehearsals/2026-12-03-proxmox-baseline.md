# Proxmox baseline run — 2026-12-03

**Date:** 2026-12-03 (UTC; the Proxmox host's own clock is UTC-10).
**VMs:** hypervisor `proxmox`; test VM 9300 `r770-testvm`; lab
clone 9811 `r770-e2e-9811`, a full clone of template 9800 `r770-e2e-template`.
**Bundle:** `bundle-20261203`, cut in the test VM by `staging/` in this run,
unseeded. **Kit commit under test:** `de3a9ac451a024` (the bundle's
`kit/KIT_COMMIT`; `main` after the Malcolm pin move, harness unchanged).
**Run by:** Claude Code. The operator authorized the agent on 2026-12-03 to run
the Proxmox preparation and every gated step of this rehearsal with `--yes`
(spec D9 as amended that day).

**Result.** This is the **baseline** of the three runs in
`docs/superpowers/specs/2026-12-01-phase3-in-rehearsal-design.md`; it does not
count as the pass. One unattended `harness/r770-proxmox-e2e.sh all --yes`,
started inside the test VM, provisioned an air-gapped clone, pushed the bundle
onto its media disk, and the kit's installer reported **INSTALLED** with the
new Malcolm (the release the pin names) on the cloud-init layout. `r770-validate.sh` reported no
FAIL (39 passed, 7 skipped), the installer's own end-to-end stage passed 40
checks, and the clone was destroyed. The run took 32 minutes (18:24 to 18:56
UTC) and ended 2, on two warnings that are both expected (Findings). No
Malcolm heap cap was passed: the kit sized the heaps itself.

## Stand-ins

| Stand-in | Instead of | Why |
|---|---|---|
| Lab clone 9811: 8 cores, 21504 MiB, virtio disks | the R770 | the Proxmox host has 29 GiB |
| Nine volumes made by the clone's first boot from the template's vendor cloud-config (volume group `r770e2e`, sizes by percentage), `/var/lib/containerd` its own volume among them | the R770's volumes from the storage scripts on `ubuntu-vg0` | the baseline is the harness as it stands; the storage step joins in the probe run |
| A 32 GB ext4 virtual disk (`scsi9`, serial `r770e2emedia`) as the transfer media, the bundle streamed onto it over ssh from the test VM | a USB disk carried by hand | the bundle never leaves the two throwaway VMs |
| One extra virtio NIC (`net1`; `ens19` in the guest) | a physical capture port | the only place the `capture` step is exercised |
| The air gap is a host-only bridge (`vmbr9800`, no physical port, forwarding off, no NAT rule) and no gateway in the clone | a host with no uplink | checked by the harness before the clone and before each NIC starts |
| `install.conf` filled by hand from `r770-install.sh discover`, run on a first clone (9810) that was then torn down; `INDEX_PATTERN` taken from the 2026-11-10 rehearsal | the `wizard`, and a pattern read after Malcolm is up | the wizard needs a terminal |
| The test VM (Ubuntu 24.04 with Docker CE, 300 GB) cut the bundle at 8192 MiB and was restarted at 3072 MiB before the clone was made | a separate staging host | host memory: the clone and the full-size test VM do not fit together |
| The run's key was generated inside the test VM; its public half was the clone's cloud-init key and, for the E2E phases only, a `from="<test VM>"` line in the host's root `authorized_keys` | the operator's own key | the settled design of issue #42; the line was removed after the run and the login then refused |
| Nothing was staged in the manual category | licensed appliance images | none are shipped or claimed |

## Steps

| Step | Expected | Observed | Verdict | Transcript |
|---|---|---|---|---|
| Preparation on the host: `r770-proxmox-prep.sh staging-vm`, `bridge`, `template`, `key`, each dry-run first | each READY | READY: 9, 9, 14 and 3 checks; the cloud image's SHA-256 matched Ubuntu's `SHA256SUMS` for build 20261017 | PASS | `prep/r770-proxmox-prep-proxmox-20261203-*.log` |
| Test gate in the test VM: `./tests/run.sh` | green | 711 ok, exit 0 | PASS | `gate.log` |
| `staging/r770-staging-preflight.sh` | READY | READY, 9 checks; 286 GB free | PASS | `preflight.log` |
| Cut: `staging/r770-build-bundle.sh --yes`, `SEED_FROM=none` | BUNDLE READY, strict gate PASS | 1816 files, 14G; Malcolm as one release, the pinned one; no WARN line in `BUNDLE_NOTES.md`; exit 0 in about 25 minutes | PASS | `cut-1.log` |
| First clone (9810): `provision`, `r770-install.sh discover`, `teardown` | a template for `install.conf`; the clone gone afterwards | `eth0` up on 192.168.98.10/24, `ens19` down, nine volumes mounted, no default route; teardown 3 checks | PASS (provision WARN, F1) | `e2e/provision-discover.log`, `e2e/r770-proxmox-e2e-r770-testvm-20261203-182355.log` |
| `all`: provision 9811 | the clone up on a host-only bridge | cloned, both NICs proven host-only and non-forwarding, guest answered | WARN (F1) | `baseline-all.log` |
| `all`: deploy, media | the bundle on the media, verified from it | streamed, mounted read-only, `r770-bundle.sh verify` clean from the media | PASS | `baseline-all.log` |
| `all`: deploy, `r770-install.sh plan` | READY WITH WARNINGS on a first install | as expected (F2) | WARN (F2) | `baseline-all.log` |
| `all`: deploy, `r770-install.sh run --yes` | INSTALLED | **INSTALLED**; the image store check passed (`/var/lib/containerd` is its own mount); heaps the kit chose: OpenSearch 3g, Logstash 2500m; the installer's e2e stage 40 checks | PASS | `baseline-all.log`, `e2e/r770-proxmox-e2e-9811-deploy-20261203-185235.tar` |
| Memory samples during the install | every sample answered | 25 samples, none unanswered, no OOM line; available memory from 20,837 MiB down to a low of 1,251 MiB | PASS | `e2e/r770-proxmox-e2e-9811-memory-20261203-182640.log` |
| `all`: verify, `r770-validate.sh` | no FAIL | 39 passed, 7 skipped, 0 failed; 27 containers running; `zeek capture_loss` 0.0; no default route | PASS | `baseline-all.log`, `e2e/r770-proxmox-e2e-9811-verify-20261203-185452.tar` |
| `all`: teardown | the clone and its disks gone | VM 9811 absent, no volume of it on `local-lvm` | PASS | `baseline-all.log` |

## Findings

- **F1 (WARN, expected).** `provision` warns that cloud-init finished with
  recoverable errors. `cloud-init status --long` in the clone lists one thing:
  the `user` key Proxmox writes into the cloud-init drive is deprecated since
  cloud-init 22.2. `errors` is empty and the volumes, the user and the key were
  all made. No change.
- **F2 (WARN, expected).** `plan` is READY WITH WARNINGS on a host with no
  Docker, no `unzip` and no previous bundle, by construction; the harness says
  so in its own line.
- **Memory headroom.** With the heaps the kit computed for a 21 GiB guest the
  install passed without a cap, and the lowest sample left 1,251 MiB
  available. `--abort-silent 5` was armed and never triggered; no
  `--mem-floor` was given. These are the baseline measurements the spec asks
  for before the abort numbers are chosen.
- **Thin pool.** `pve/data` read 6.44 % used after the run (test VM, template
  and nothing else).

## Not exercised

- The R770's storage step (`r770-storage-apply.sh`, `r770-phase3-run.sh`): the
  volumes came from cloud-init. This is the probe run's question.
- A layout with no volume for `/var/lib/containerd`.
- The R770's own heap sizing, on its own memory.
- `wizard` (needs a terminal; covered by `tests/install.bats`).
- A real physical capture port, a USB disk as media, licensed appliance images.
- A reboot of the installed clone, and a re-entry with `--from`.
- `validate` skips, by name: capture `tcpreplay` (not opted in), gns3
  `node-boot` (not automated), storage `smart` and `perc-vd` (tools not
  installed), the three portal vhosts through DNS and airgap `dnsmasq` (dnsmasq
  is not installed), airgap `ubuntu pro` (status unreadable).
- Site checks in a browser.
- The Ubuntu ISO's GPG signature check that the builder's closing message asks
  for.

## Evidence

Operator PC, outside git: `~/r770-rehearsals/2026-12-03-baseline/`
(`testvm-evidence.tar`, holding `gate.log`, `preflight.log`, `cut-1.log`,
`install.conf`, `baseline-all.log` and the harness's `e2e/` transcripts,
memory samples and guest archives; `prep/`, the host-side preparation
transcripts; and the `r770-staging-vm` transcripts of the test VM's stops and
starts). The bundle stays on the test VM at `/home/gate/bundle-20261203`
(`MANIFEST.sha256` hashes to `fab98627…54c7`) until the removal after the
finish-line run. Left in place on the host for the next two runs: test VM
9300, template 9800, bridge `vmbr9800`, and the key file
`/root/r770-e2e-9300.pub`.
