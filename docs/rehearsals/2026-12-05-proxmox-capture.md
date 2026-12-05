# Proxmox capture-port run — 2026-12-05

**Date:** 2026-12-05 (UTC).
**VMs:** hypervisor `proxmox`; test VM 9300 `r770-testvm`; lab clones 9814
(first attempt) and 9815, full clones of template 9800 `r770-e2e-template` in
the R770 layout, with two capture NICs.
**Bundle:** `bundle-20261205-capture`, cut in the test VM by `staging/` in
this run, with no seed. **Kit commit under test:** `9912296` (the branch tip
merged to `main` as `9070679`). The capture phase's rerun used the harness
from `b06db52` (Finding F3); the bundle and the installed lab did not change.
**Run by:** Claude Code, on the operator's instruction ("yes, start the run"),
for [map #72](https://github.com/n30gn0sis/sim-lab-basic/issues/72).

**Result.** The run **passed** on its second install attempt and the capture
phase's second try. In one install on clone 9815:

- `r770-install.sh run` printed **INSTALLED**; its validation had no FAIL
  (53 passed, 13 skipped) and all ten end-to-end scenarios passed over the
  mirror with both capture NICs live (40 checks).
- **Capture ports.** 60,000 of 60,000 marked packets arrived on each capture
  NIC, before and after a reboot, and each of the four marker ranges showed
  in Arkime's sessions (100 each) and in Zeek's.
- **Management untouched.** The capture step refused the management port and
  wrote nothing. Address, link, routes and netplan read the same before the
  install, after it and after the reboot. The host's ping, once a second,
  lost no reply: 1,669 during the install, 874 and 1,369 during capture.
- **Reboot.** The guest was back in 60 s with the capture ports, the lab
  bridge, the mirror and `gns3` as prepared, nobody touching it, and captured
  the second send.

Two things had to change to get there: the clone's memory (F2) and the
harness's wait for Malcolm (F3). Everything the run made on the Proxmox host
was removed afterwards (last section).

## Stand-ins

| Stand-in | Instead of | Why |
|---|---|---|
| Lab clone 9815: 8 cores, 24576 MiB (9814 had 21504) | the R770 | the Proxmox host has 29 GiB; see F2 |
| Two virtio NICs, `ens19` on the guest's first PCI bus and `enp2s1` on its second, each on a host-only bridge of its own (`vmbr9801`, `vmbr9802`) with ageing time 0 | two of the eight 10GBASE-T capture ports, one per OCP quad | map #72's decision; virtio has no hardware counters, RSS or ring of the Broadcom's size |
| Marked packets generated on the Proxmox host by `harness/lib/marker-send.py`: 60,000 per NIC per send at 1,000 a second, 100 flows, UDP and TCP | a TAP or SPAN feed | no traffic source on a host-only bridge; nothing installed on the host |
| One untagged management NIC (`eth0`, 192.168.98.15/24) on host-only bridge `vmbr9800` | the R770's 802.3ad bond with VLAN 10 | the operator's decision: test the management port as a separate port, no VLAN |
| The storage layout at 6 % (`--storage-scale 6`) on a 460 GiB data disk | the R770's sizes | as in the finish-line run |
| A 32 GB ext4 virtual disk as the transfer media | a USB disk carried by hand | the bundle never leaves the two throwaway VMs |
| The phases run one at a time (`provision`, `storage`, `deploy`, `verify`, `capture`, `teardown`) | one `all` | the capture phase had never run against a guest; this let it be retried on the same install |
| `install.conf` written by hand, `CAPTURE_IFS=lab_mirror0 ens19 enp2s1` | the `wizard` | the wizard needs a terminal |
| The test VM cut the bundle at 8192 MiB and was restarted at 2048 MiB before clone 9815 was made | a separate staging host | host memory |
| The run's key admitted on the host by a `from="<test VM>"` line for the run only | the operator's own key | the settled design of issue #42 |

## Steps

| Step | Expected | Observed | Verdict | Transcript |
|---|---|---|---|---|
| Prep on the host: `bridge`, `capture-bridge` twice, `template --capture-bridge2`, `staging-vm`, `key` | every check PASS | all PASS; template has `net0`, `net1`, `net6` on three bridges | PASS | `prep.log` |
| Delivery spike on a throwaway clone 9811 | every packet counted on its NIC | 3,000 of 3,000 on `ens19`, 2,000 of 2,000 on `enp2s1`; clone destroyed | PASS | `discover-clone.txt`, `delivery-spike.txt` |
| Test gate in the test VM: `./tests/run.sh` | green | 831 ok, exit 0 | PASS | `gate.log` |
| Cut: `staging/r770-build-bundle.sh --yes` | BUNDLE READY | BUNDLE READY, 14G, no WARN line in `BUNDLE_NOTES.md`, exit 0 | PASS | `cut-1.log` |
| First attempt, clone 9814 at 21504 MiB: `deploy --mgmt-ping --abort-silent 5` | INSTALLED | aborted: five memory samples in a row unanswered; 86 MiB available at the lowest; the ping still lost none of 1,754 | FAIL (F2) | `attempt1/` |
| `provision` 9815 at 24576 MiB | the clone up, three NICs on host-only bridges | cloned, all three bridges proven host-only | WARN (F1) | `phase-provision.log` |
| `storage --storage-scale 6` | nine volumes made and mounted | 15 checks passed | PASS | `phase-storage.log` |
| `deploy --mgmt-ping` | INSTALLED, no validate FAIL, no ping lost | INSTALLED; validation 53 passed, 13 skipped; e2e 40 passed; 1,669 replies, none missing; lowest memory 1,254 MiB available, no sample unanswered | WARN (F1) | `phase-deploy.log` |
| Capture step inside the install | both NICs silent, promiscuous, offloads off, persistent | `rx-gro-hw off` run on both; validate rows for address, master, promisc, offloads and persistence all PASS for `ens19` and `enp2s1` | PASS | `phase-deploy.log` |
| `verify` | no FAIL | 45 passed, 9 skipped | PASS | `phase-verify.log` |
| `capture`, first try | all four proofs | everything PASS except Arkime: 0 sessions in every range after 780 s and 1,380 s; Zeek showed all four | FAIL (F3) | `capture-try1/phase-capture.log` |
| `capture`, second try, harness with F3's fix, same install | all four proofs | 19 checks passed, exit 0; rows below | PASS | `phase-capture.log` |
| – refusal | the management port refused, nothing written | refused (`carries an address`), no `05-capture-eth0.network` | PASS | `phase-capture.log` |
| – management path | as before the install; no ping lost | identical after the install and after the reboot; 874 and 1,369 replies, none missing | PASS | `phase-capture.log` |
| – delivery | under 0.5 % lost | 60,000 of 60,000 on each NIC, both sends; host taps dropped 0 | PASS | `phase-capture.log` |
| – Malcolm, first send | each range in Arkime and Zeek | Arkime 100 and 100; Zeek 251 and 201; after 300 s | PASS | `phase-capture.log` |
| – reboot | back untouched within 15 min | ssh after 60 s; `--area network` 21 passed; `gns3` active | PASS | `phase-capture.log` |
| – Malcolm, second send | each range in Arkime and Zeek | Arkime 100 and 100; Zeek 182 and 251; after 540 s | PASS (F4) | `phase-capture.log` |
| `teardown` 9815 | clone and volumes gone | gone | PASS | `phase-teardown.log` |

## Findings

- **F1, WARN, expected.** The two warnings every run has had: cloud-init's
  recoverable error at provision, and the installer plan's first-install
  warnings (no Docker yet, no previous bundle). No change.
- **F2, FAIL, fixed by sizing.** With three capture interfaces (the mirror
  and two NICs) the lab did not fit in 21504 MiB: the guest fell to 86 MiB
  available with no swap and stopped answering ssh during the last scenario.
  The finish-line run, with two interfaces, had 1,128 MiB to spare at the same
  size. Malcolm runs a `netsniff-ng` and a set of Zeek workers per interface.
  One change: the clone at 24576 MiB. Rerun: INSTALLED, 1,254 MiB at the
  lowest. No kit change. **For the R770:** eight capture ports multiply this
  cost; it has not been measured there.
- **F3, FAIL, fixed in the harness (PR #86, `b06db52`).** Malcolm's
  `netsniff-ng` closes a PCAP file only when a packet arrives after its
  rotation time. The links went silent after each send, the files stayed open
  (27 minutes, until looked at), and Arkime, which indexes closed files, saw
  nothing. Twenty more packets on each bridge rotated both files within
  seconds and Arkime then showed 100 sessions in each range
  (`probe-after-nudge.txt`). One change: `capture` sends five packets in
  `198.18.0.0/24` onto each feed before every lookup. Rerun on the same
  install: PASS. The installed lab was not changed. **For the R770:** a
  capture port whose feed goes quiet holds its last file open until the next
  packet; Arkime shows that traffic only then. Zeek is not affected.
- **F4, observation, not explained.** After the reboot Zeek showed 182 and,
  on the first try, 187 sessions for the first NIC's second send, against
  251 or 252 for a full one. Arkime showed all 100 flows both times and the
  NIC counted all 60,000 packets. The send starts about two minutes after
  boot; Zeek may not yet have been listening on that port. Not confirmed, no
  change. On the second try the second NIC's first send also showed fewer
  (201).

## Not exercised

- The capture sockets' own drop counters inside Malcolm's containers. The
  guest NIC's counters, the host tap's `tx_dropped` and Zeek's `capture_loss`
  (0.0 every time) were read.
- The validate script's `capture <if> drops` row: it was a SKIP each time it
  ran, because it ran before anything had been sent since boot.
- The management state around each of the two steps separately. It was
  compared before the installer and after it; the ping covered the time
  between.
- The bond and the VLAN of the R770's management path, all eight capture
  ports, real NIC hardware (rings, RSS, hardware counters), rates above
  1,000 packets a second, and the rollbacks of either step.
- One `all` run with the capture phase in it.
- Nothing was checked on the R770. It was not touched.

## Removal

Done the same day, by hand, as on 2026-12-04.

| Step | Observed | Verdict | Transcript |
|---|---|---|---|
| `qm destroy 9300 --purge 1`, `qm destroy 9800 --purge 1` | both VMs and their five volumes removed | PASS | `removal/removal.log` |
| `ifdown` and delete `vmbr9800`, `vmbr9801`, `vmbr9802` | none of the three exists | PASS | `removal/removal.log` |
| Delete the key file, this run's snippet, `/root/r770-prep/run3/` | removed | PASS | `removal/removal.log` |
| Take the run's key out of root's `authorized_keys` | the file hashes as it did before the run (`339e3b6a…`) | PASS | `removal/removal.log` |
| Read-only proof | `qm list` empty; no volume; pool 0.00 % used; bridges are `vmbr0`, `vmbr1000`, `vmbr1001`; `interfaces.d` empty; `/etc/network/interfaces` hashes the same before and after | PASS | `removal/after.txt` |
| Leftover files | `/root/r770-prep/` (older copies), `/root/r770-testvm/id.pub` and the vendor snippet of 2026-11-23 remain, as on 2026-12-04; none is from this run | WARN | `removal/after.txt` |

The bundle went with the test VM's disk. The R770's bundle is cut fresh.

## Evidence

Operator PC, outside git: `~/r770-rehearsals/2026-12-05-capture/`
(`prep.log`, `discover-clone.txt`, `delivery-spike.txt`,
`probe-after-nudge.txt`, `testvm-evidence.tar` holding the phase logs,
`attempt1/`, `capture-try1/` and the harness's own evidence, and `removal/`).
