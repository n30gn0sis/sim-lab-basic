# Proxmox probe run — 2026-12-04

**Date:** 2026-12-04 (UTC; the Proxmox host's own clock is UTC-10).
**VMs:** hypervisor `proxmox`; test VM 9300 `r770-testvm`; lab clone 9812
`r770-e2e-9812`, a full clone of template 9800 `r770-e2e-template`, rebuilt for
this run with `--layout r770`.
**Bundle:** `bundle-20261204`, cut in the test VM by `staging/` in this run,
seeded from the baseline's `bundle-20261203`. **Kit commit under test:**
`bdb25d716adf35` (the bundle's `kit/KIT_COMMIT`; `main` with the storage
scripts, the scaled layout, the template layout, the harness's storage stage
and the pool guard).
**Run by:** Claude Code, under the operator's 2026-12-03 authorization (spec D9
as amended).

**Result.** This is the **probe** of the three runs in
`docs/superpowers/specs/2026-12-01-phase3-in-rehearsal-design.md`; it does not
count as the pass. One unattended
`harness/r770-proxmox-e2e.sh all --yes --storage-scale 7`, started inside the
test VM, ran the R770's storage step on the clone with the bundle's own
scripts: `lv-var` grown, eight volumes made and mounted, nothing refused. The
installer then ran every step, its end-to-end stage passed 40 checks and
`r770-validate.sh` reported no FAIL (39 passed, 7 skipped), but the installer
reported **NOT INSTALLED**, on one warning repeated in three steps: the
container image store is on `/`, not on a volume of its own (F1). That warning
is the question the probe was run to answer, and the answer is the operator's
D7 decision. The run took 30 minutes (00:14 to 00:44 UTC) and ended 2.

## The image store check (spec, "Records")

Verbatim, from the installer's `docker` step before the Malcolm images are
loaded:

```
WARN  image store /var/lib/containerd is on / (not its own volume, not the docker LV): needs ~27 GiB, 43 GiB free — it fits, but the images live outside the guarded volume
        1. mount a volume at /var/lib/containerd (stop docker and containerd first), then: findmnt /var/lib/containerd
        2. or turn the containerd image store off — /etc/docker/daemon.json: {"features": {"containerd-snapshotter": false}} — restart docker, then: docker info --format '{{json .DriverStatus}}'
```

It printed three times: `needs ~27 GiB, 43 GiB free` (step `gns3`),
`needs ~26 GiB, 42 GiB free` (step `malcolm`), and
`needs ~0 GiB, 19 GiB free` (step `docs`, after the images were loaded).

**Against the R770's 50 GiB `/var`.** On the R770 `/var` is `lv-var`, which the
grow step leaves at 50 GiB, and `/var/lib/containerd` would sit on it.

- Space need printed: about 27 GiB. 50 − 27 = 23 GiB left for everything else
  in `/var`.
- Space actually taken on the clone: free space on `/` went from 43 GiB to
  19 GiB across the load, so 24 GiB.
- So the images fit in a 50 GiB `/var` with about 23 GiB over, provided `/var`
  holds little else. What the R770's `/var` holds today was not measured here.
- Fitting does not clear the warning. With the layout as designed the check
  warns, and the installer never reports INSTALLED while a step warns. The
  finish-line run therefore needs one of the check's two remedies: a ninth
  volume for `/var/lib/containerd`, or the containerd image store turned off.

## Stand-ins

| Stand-in | Instead of | Why |
|---|---|---|
| Lab clone 9812: 8 cores, 21504 MiB, virtio disks | the R770 | the Proxmox host has 29 GiB |
| The layout at 7 % of the design (`STORAGE_TEST_SCALE_PCT=7`) on a 460 GiB data disk: docker 17, pcap 232, index 71, staging 17, vms 35, gns3 28, work 14, backup 17 GiB; `lv-var` grown from 1 to 3 GiB | the R770's sizes; `lv-var` grown to 50 GiB | the full layout does not fit the host's thin pool; the script prints the `SCALED` banner and refuses the override where the full layout fits |
| `ubuntu-vg0` made by the clone's first boot on the data disk, with a 1 GiB `lv-var` mounted at `/mnt/lv-var-standin`; `/var` itself on the clone's 64 GB root disk | the R770's `ubuntu-vg0` from the Ubuntu installer, with `/var` on `lv-var` | the cloud image has one root filesystem; the stand-in gives the grow step something to grow (spec D6) |
| The storage scripts pushed from the bundle's `kit/scripts/` into `/var/tmp/r770-e2e-storage` and run there, before the media is mounted | run from the media, as the runbook's Step S says | the harness makes the volumes before it loads the media |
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
| Host: destroy the baseline's template 9800, then `r770-proxmox-prep.sh template --layout r770`, dry-run first | READY; `cicustom` names the R770 layout's vendor file | READY, 14 checks; `vendor=local:snippets/r770-e2e-vendor-r770.yaml` | PASS | `prep/r770-proxmox-prep-proxmox-20261203-13*.log` |
| Test gate in the test VM: `./tests/run.sh` | green | 801 ok, 1 not ok (F3); the one test passes when run in the foreground | WARN (F3) | `gate.log` |
| `staging/r770-staging-preflight.sh` | READY | READY | PASS | `preflight.log` |
| Cut: `staging/r770-build-bundle.sh --yes`, seeded from `bundle-20261203` | BUNDLE READY, strict gate PASS | 1820 files, 14G; version-pinned files reused from the baseline bundle, each logged; `kit/` at `bdb25d716adf35`; no WARN line in `BUNDLE_NOTES.md`; exit 0 | PASS | `cut-1.log` |
| `all`: provision 9812 | the clone up on a host-only bridge | cloned, both NICs proven host-only, guest answered | WARN (F2) | `probe-all.log` |
| `all`: storage, preconditions | this run's clone; `ubuntu-vg0` there with none of the lab's volumes; scripts from the bundle | all three | PASS | `probe-all.log` |
| `all`: storage, `r770-phase3-run.sh check` | the `SCALED` banner; a plan with no refusal | banner printed; GROW `lv-var` 1 → 3 GiB and eight CREATE rows; no refusal; `mkfs.xfs` and `findmnt` present on the cloud image | PASS | `e2e/r770-proxmox-e2e-9812-storage-check-*.log` |
| `all`: storage, `r770-phase3-run.sh apply` | every volume made, in fstab, mounted | `lv-var` grown online; eight volumes made, one ext4 and seven xfs; the closing `findmnt --verify` reports no errors or warnings; the closing plan all SKIP, 26 GiB of 460 left | PASS | `e2e/r770-proxmox-e2e-9812-storage-apply-*.log` |
| `all`: storage, proof from the harness | each of the eight mount points is its own volume | eight `mounted:` lines, each on `ubuntu--vg0-lv_*` | PASS | `probe-all.log` |
| `all`: deploy, media and `r770-install.sh plan` | bundle verified from the media; READY WITH WARNINGS on a first install | as expected | WARN (expected, as in the baseline) | `probe-all.log` |
| `all`: deploy, `r770-install.sh run --yes` | INSTALLED, or the image store check's verdict | every step ran; **NOT INSTALLED** — "finished with warnings from: gns3 malcolm docs", each the image store warning (F1); end-to-end stage 40 checks, 10 scenarios; heaps the kit chose: OpenSearch 3g, Logstash 2500m | WARN (F1) | `probe-all.log`, `e2e/r770-proxmox-e2e-9812-deploy-*.tar` |
| Memory samples during the install | every sample answered | 25 samples, none unanswered, no OOM line; available memory from 20,380 MiB down to a low of 856 MiB | PASS | `e2e/r770-proxmox-e2e-9812-memory-*.log` |
| `all`: verify, `r770-validate.sh` | no FAIL | 39 passed, 7 skipped, 0 failed; the eight storage mounts each PASS; 27 containers running; `zeek capture_loss` 0.0; no default route | PASS | `probe-all.log`, `e2e/r770-proxmox-e2e-9812-verify-*.tar` |
| `all`: teardown | the clone and its disks gone | VM 9812 absent, no volume of it on `local-lvm` | PASS | `probe-all.log` |

## Findings

- **F1 (WARN; the probe's answer).** With the layout as designed there is no
  volume for `/var/lib/containerd`, so the installer's image store check warns
  in each step that loads images, and the run ends NOT INSTALLED although
  every step did its work and validation is clean. No change was made: spec
  D7 leaves the choice between the check's two remedies to the operator. The
  numbers are in "The image store check" above.
- **F2 (WARN, expected).** `provision` warns that cloud-init finished with
  recoverable errors, as in the baseline (its F1): the deprecated `user` key
  Proxmox writes. The layout script ran: the volume group and the stand-in
  were there when the storage stage looked.
- **F3 (WARN, the launch, not the kit).** In the test VM the gate was started
  as a background job of a non-interactive shell, which starts its children
  with SIGINT ignored. `tests/install.bats` "Ctrl-C mid-run" sends SIGINT and
  so could not pass. Run in the foreground in the same VM, on the same commit,
  it passes; CI passed all 802 on this commit.
- **Memory headroom.** The lowest sample left 856 MiB available, against
  1,251 MiB in the baseline. No sample went unanswered and `--abort-silent 5`
  never triggered.
- **Thin pool.** `local-lvm` read 6.72 % used after the run. No `--pool-limit`
  was given: the operator has not set one.

## Not exercised

- INSTALLED on the R770's layout: that is the finish-line run, after D7.
- The layout at full size; `/var` on `lv-var`; the grow to 50 GiB.
- The storage scripts run from the media, as the runbook's Step S has them.
- `--pool-limit`: no limit was given.
- The R770's own heap sizing, on its own memory.
- `wizard`; a real capture port; a USB disk as media; licensed appliance
  images; a reboot of the installed clone; a re-entry with `--from`.
- `validate` skips, by name: capture `tcpreplay`, gns3 `node-boot`, storage
  `smart` and `perc-vd`, the three portal vhosts through DNS, airgap
  `dnsmasq`, airgap `ubuntu pro`.
- Site checks in a browser; the Ubuntu ISO's GPG signature check.

## Evidence

Operator PC, outside git: `~/r770-rehearsals/2026-12-04-probe/`
(`testvm-evidence.tar`, holding `gate.log`, `preflight.log`, `cut-1.log`,
`probe-all.log` and the harness's `e2e/` transcripts, memory samples and guest
archives; `prep/`, the host-side template transcripts; and the
`r770-staging-vm` transcripts of the test VM's stops and starts). The bundle
stays on the test VM at `/home/gate/bundle-20261204` (`MANIFEST.sha256` hashes
to `108a4d49…855b732c`) until the removal after the finish-line run. Left in
place on the host for the finish-line run: test VM 9300 (stopped), template
9800 in the R770 layout, bridge `vmbr9800`, the key file
`/root/r770-e2e-9300.pub`, and both vendor snippets.
