# Proxmox rehearsal removal — 2026-12-04

Date: 2026-12-04, 20:56 UTC. Hypervisor: the operator's Proxmox host. Removed:
test VM 9300 and template 9800 (clones 9812 and 9813 were destroyed after
their runs). No bundle and no kit commit: nothing was installed or run. Run
by the agent on the operator's instruction ("Remove everything"), by hand:
`harness/r770-proxmox-prep.sh` has no removal mode.

This closes the three runs recorded in
[baseline](2026-12-03-proxmox-baseline.md), [probe](2026-12-04-proxmox-probe.md)
and [finish line](2026-12-04-proxmox-finish-line.md).

## Stand-ins

None. This record is about the hypervisor, not a stand-in for the R770.

## Steps

| Step | Expected | Observed | Verdict | Transcript |
|---|---|---|---|---|
| State before | Two stopped VMs, bridge `vmbr9800`, key file, snippets | 9300 and 9800 stopped; five volumes on `local-lvm`; pool 6.92 % used | PASS | `before.txt` |
| Copy the host's prep logs home | Logs off the host before anything goes | 46 `r770-proxmox-prep` logs copied | PASS | `host-prep-logs/` |
| `qm destroy 9300 --purge 1` | VM and its two volumes gone | `vm-9300-cloudinit`, `vm-9300-disk-0` removed | PASS | `removal.log` |
| `qm destroy 9800 --purge 1` | Template and its three volumes gone | `vm-9800-cloudinit`, `base-9800-disk-0`, `base-9800-disk-1` removed | PASS | `removal.log` |
| `ifdown vmbr9800`, delete its file | Bridge gone, others untouched | `Device "vmbr9800" does not exist` | PASS | `removal.log` |
| Delete the key file and this rehearsal's snippet | `/root/r770-e2e-9300.pub` and `r770-e2e-vendor-r770.yaml` gone | Both removed | PASS | `removal.log` |
| Read-only proof | No VM, volume, config or bridge of the rehearsal left; host's own files unchanged | `qm list` empty; no `9300` or `98xx` volume or config; bridges are `vmbr0`, `vmbr1000`, `vmbr1001`; no `9800` under `/etc/network`; pool 0.00 % used; `authorized_keys` and `/etc/network/interfaces` hash the same before and after; no `r770-e2e` key in `authorized_keys` | PASS | `after.txt` |
| Leftover files | Nothing of the harness on the host | `/root/r770-prep/` (script copies and prep logs, 730 KiB) and `/var/lib/vz/snippets/r770-e2e-vendor.yaml` (dated 2026-11-23) still there | WARN | `after.txt` |

## Findings

- **WARN, leftover files.** `/root/r770-prep/` and the older vendor snippet
  both predate these three runs (the directory holds a copy from 2026-11-27,
  the snippet is from 2026-11-23), so they were not removed with them. Both
  are inert files written by `harness/r770-proxmox-prep.sh`; no VM refers to
  them. No change was made; removing them is the operator's call.

## Not exercised

- The three bundles on VM 9300 (`bundle-20261203`, `bundle-20261204`,
  `bundle-20261204-finish`) went with its disk. No copy was kept: the R770's
  bundle is to be cut fresh, on a new staging host, from kit `8246d0d` or
  later.
- Nothing was checked on the R770. It was not touched.

## Evidence

Operator PC, outside git: `~/r770-rehearsals/2026-12-04-removal/`
(`before.txt`, `removal.log`, `after.txt`, `host-prep-logs/`).
