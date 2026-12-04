# Proxmox finish-line run — 2026-12-04

**Date:** 2026-12-04 (UTC; the Proxmox host's own clock is UTC-10).
**VMs:** hypervisor `proxmox`; test VM 9300 `r770-testvm`; lab clone 9813
`r770-e2e-9813`, a full clone of template 9800 `r770-e2e-template` in the
R770 layout (`--layout r770`, as built for the probe).
**Bundle:** `bundle-20261204-finish`, cut in the test VM by `staging/` in this
run, seeded from the probe's `bundle-20261204`. **Kit commit under test:**
`8246d0d320eb41` (the bundle's `kit/KIT_COMMIT`; `main` with the ninth volume,
`lv_containerd`, the operator's D7 decision).
**Run by:** Claude Code, under the operator's 2026-12-03 authorization (spec D9
as amended).

**Result.** This is the **finish line** of the three runs in
`docs/superpowers/specs/2026-12-01-phase3-in-rehearsal-design.md`, and it
**counts as the pass**: each of the spec's conditions held in one unattended
`harness/r770-proxmox-e2e.sh all --yes --storage-scale 6`, started inside the
test VM, from a bundle cut there by `staging/`.

- The storage scripts made the clone's volumes before the installer ran:
  `lv-var` grown and nine volumes created and mounted, nothing refused.
- `r770-install.sh run` printed **INSTALLED** ("every step clean and the lab
  proven end to end"). The image store check passed all three times:
  `image store /var/lib/containerd is on its own mount`.
- `r770-validate.sh` reported no FAIL in any area: 39 passed, 7 skipped.
- This file is the record.

No Malcolm heap cap was passed: the kit sized the heaps itself. The run took
29 minutes (03:39 to 04:08 UTC) and ended 2, on two warnings that are both
expected (Findings). The clone was destroyed.

**What this gates.** With this record the spec's gate on the R770 is met.
The bundle for the R770 is cut from the commit that passed, `8246d0d`, or a
later one that changes nothing the run exercised. Every R770 step keeps its
own gate and the operator's confirmation.

## Stand-ins

| Stand-in | Instead of | Why |
|---|---|---|
| Lab clone 9813: 8 cores, 21504 MiB, virtio disks | the R770 | the Proxmox host has 29 GiB |
| The layout at 6 % of the design (`STORAGE_TEST_SCALE_PCT=6`) on a 460 GiB data disk: docker 15, pcap 199, index 61, staging 15, vms 30, gns3 24, work 12, backup 15 GiB; `lv_containerd` held at 32 GiB, not scaled; `lv-var` grown from 1 to 3 GiB; 54 GiB left | the R770's sizes, `lv_containerd` at 100 GiB, `lv-var` grown to 50 GiB | the full layout does not fit the host's thin pool. The script printed the `SCALED` banner and the line for the held row, and refuses the override where the full layout fits |
| `ubuntu-vg0` made by the clone's first boot on the data disk, with a 1 GiB `lv-var` mounted at `/mnt/lv-var-standin`; `/var` itself on the clone's 64 GB root disk | the R770's `ubuntu-vg0` from the Ubuntu installer, with `/var` on `lv-var` | the cloud image has one root filesystem (spec D6) |
| The storage scripts pushed from the bundle's `kit/scripts/` into `/var/tmp/r770-e2e-storage` and run there, before the media is mounted | run from the media, as the runbook's Step S says | the harness makes the volumes before it loads the media; the files are the bundle's own copies |
| A 32 GB ext4 virtual disk as the transfer media, the bundle streamed onto it over ssh | a USB disk carried by hand | the bundle never leaves the two throwaway VMs |
| One extra virtio NIC (`ens19` in the guest) | a physical capture port | the only place the `capture` step is exercised |
| The air gap is a host-only bridge (`vmbr9800`) and no gateway in the clone | a host with no uplink | checked by the harness before the clone starts |
| `install.conf` reused from the baseline run | the `wizard` | the wizard needs a terminal; the interfaces are the same |
| The test VM cut the bundle at 8192 MiB and was restarted at 3072 MiB before the clone was made | a separate staging host | host memory |
| The run's key admitted on the host by a `from="<test VM>"` line for the run only; removed afterwards, and the login then refused | the operator's own key | the settled design of issue #42 |
| Nothing was staged in the manual category | licensed appliance images | none are shipped or claimed |

## Steps

| Step | Expected | Observed | Verdict | Transcript |
|---|---|---|---|---|
| Test gate in the test VM: `./tests/run.sh` | green | 804 ok, exit 0 | PASS | `gate.log` |
| `staging/r770-staging-preflight.sh` | READY | READY | PASS | `preflight.log` |
| Cut: `staging/r770-build-bundle.sh --yes`, seeded from `bundle-20261204` | BUNDLE READY, strict gate PASS | 1821 manifest entries, 14G; `kit/` at `8246d0d320eb41`; no WARN line in `BUNDLE_NOTES.md`; exit 0 | PASS | `cut-1.log` |
| `all`: provision 9813 | the clone up on a host-only bridge | cloned, both NICs proven host-only, guest answered | WARN (F1) | `finish-all.log` |
| `all`: storage, `r770-phase3-run.sh check` | the `SCALED` banner; a plan with no refusal | banner and the held-row line printed; GROW `lv-var` 1 → 3 GiB and nine CREATE rows; no refusal | PASS | `e2e/r770-proxmox-e2e-9813-storage-check-*.log` |
| `all`: storage, `r770-phase3-run.sh apply` | every volume made, in fstab, mounted | `lv-var` grown online; nine volumes made, two ext4 and seven xfs; the closing plan all SKIP, 54 GiB of 460 left | PASS | `e2e/r770-proxmox-e2e-9813-storage-apply-*.log` |
| `all`: storage, proof from the harness | each of the nine mount points is its own volume | nine `mounted:` lines, `/var/lib/containerd` on `ubuntu--vg0-lv_containerd` among them; stage 15 checks | PASS | `finish-all.log` |
| `all`: deploy, media and `r770-install.sh plan` | bundle verified from the media; READY WITH WARNINGS on a first install | as expected | WARN (F2) | `finish-all.log` |
| `all`: deploy, `r770-install.sh run --yes` | INSTALLED | **INSTALLED**; image store check PASS in each of the three steps that load images; end-to-end stage 40 checks over 10 scenarios; heaps the kit chose: OpenSearch 3g, Logstash 2500m | PASS | `finish-all.log`, `e2e/r770-proxmox-e2e-9813-deploy-*.tar` |
| Memory samples during the install | every sample answered | 25 samples, none unanswered, no OOM line; available memory from 20,362 MiB down to a low of 1,128 MiB | PASS | `e2e/r770-proxmox-e2e-9813-memory-*.log` |
| `all`: verify, `r770-validate.sh` | no FAIL in any area | 39 passed, 7 skipped, 0 failed; 27 containers running; `zeek capture_loss` 0.0; no default route | PASS | `finish-all.log`, `e2e/r770-proxmox-e2e-9813-verify-*.tar` |
| `all`: teardown | the clone and its disks gone | VM 9813 absent, no volume of it on `local-lvm` | PASS | `finish-all.log` |

## Findings

- **F1 (WARN, expected).** `provision` warns that cloud-init finished with
  recoverable errors, as in the baseline and the probe: the deprecated `user`
  key Proxmox writes. No change.
- **F2 (WARN, expected).** `plan` is READY WITH WARNINGS on a host with no
  Docker, no `unzip` and no previous bundle, by construction.
- **The probe's F1 is closed.** With `lv_containerd` in the layout (kit
  `8246d0d`, first shipped in this run's bundle) the image store check
  passes and the installer reports INSTALLED.
- **Memory headroom.** The lowest sample left 1,128 MiB available (baseline
  1,251, probe 856). `--abort-silent 5` never triggered.
- **Thin pool.** `local-lvm` read 15.09 % with the clone running, late in the
  run, and 6.92 % after teardown. No `--pool-limit` was given.

## Not exercised

- The layout at full size: 100 GiB for `lv_containerd`, `lv-var` to 50 GiB,
  the other rows at their design sizes. `/var` on `lv-var`.
- The storage scripts run from the media, as the runbook's Step S has them.
- A host where `/var/lib/containerd` already exists and holds something. The
  storage script refuses a mount point that is not empty; whether the R770 is
  in that state has not been looked at.
- The R770's own heap sizing, on its own memory: no cap was passed here, and
  the heaps were sized for a 21 GiB guest.
- `--pool-limit`: no limit was given.
- `wizard`; a real capture port; a USB disk as media; licensed appliance
  images; a reboot of the installed clone; a re-entry with `--from`.
- `validate` skips in the final verify, by name: host `chrony` and `lab-dns`
  (chrony and dnsmasq not installed), the three portal vhosts through DNS,
  airgap `dnsmasq`, airgap `ubuntu pro`. The verify phase runs the host,
  network, portal and airgap areas; capture, gns3 and storage were judged
  inside the installer's own validation (47 passed, 10 skipped).
- Site checks in a browser; the Ubuntu ISO's GPG signature check.

## Evidence

Operator PC, outside git: `~/r770-rehearsals/2026-12-04-finish-line/`
(`testvm-evidence.tar`, holding `gate.log`, `preflight.log`, `cut-1.log`,
`finish-all.log` and the harness's `e2e/` transcripts, memory samples and
guest archives; and the `r770-staging-vm` transcripts of the test VM's stops
and starts). `MANIFEST.sha256` of the bundle hashes to `fcb3bdcb…63775af5`.
Still on the Proxmox host when this was written: test VM 9300 (holding the
bundle), template 9800, bridge `vmbr9800`, the key file and the vendor
snippets. Their removal, with its read-only proof, is recorded in
[2026-12-04-proxmox-removal.md](2026-12-04-proxmox-removal.md).
