# Validation — proving capabilities

**Companion to:** `docs/deployment-runbook.md`
**Date:** 2026-09-14

`scripts/r770-validate.sh` is the R770 side of the lab's capability checks: a
read-only or self-cleaning suite that writes one row per check —
**check · expected · observed · verdict · evidence** — to
`r770-evidence/validation-<host>-<ts>.md`, followed by the SKIPPED list and a
diagnosis for every FAIL.

Exit **0** every executed check passed · **2** warnings · **1** at least one
FAIL. SKIPPED checks never change the exit code, and are never omitted.

## Areas

| Area | Checks | Needs | Opt-in | Touches the host? |
|---|---|---|---|---|
| `host` | sshd active, or `ssh.socket` listening (Ubuntu 24.04 starts sshd on the first connection) · chrony leap status Normal · the three `.lab` names resolve · APT sources are `file:` only | chrony and dnsmasq installed (else SKIP, naming the package) | — | no |
| `cpu-ram` | `kvm-ok` · thread count · memory · EDAC error counters zero | `--expect-threads N --expect-ram-gb N` (else SKIP: expectations are arguments, never hard-coded) | — | no |
| `storage` | every layout volume is its own mount point, with its size · SMART health per NVMe · PERC virtual disk optimal | `nvme-cli`, `smartmontools`; `perccli2` from the bundle's `dell/` (else SKIP) | — | no |
| `network` | management interface up with an address · with --mgmt-peer: the kernel's route to the peer leaves by --mgmt-if (control plane), then the peer answers 3/3 pings (data plane; 1–2 is a WARN) · each capture port: **no address**, no master (never a port of a bridge or bond), PROMISC, gro/lro/tso off and rx-gro-hw off unless the NIC reports it fixed; a physical capture port also: its networkd file and enabled offload unit (the same after a reboot), and under 0.5 % of received frames lost by the NIC's own counters (SKIP while nothing has been received) · with --lab-bridge: bridge operationally up, in hub mode (ageing_time 0), no multicast snooping, no physical port (directly or through a VLAN or bond), a --capture-ifs interface fed by a bridge port (one that is itself a port of the bridge is a FAIL, never counted as fed — rule 8), and that mirror end address-less (link-local included) | `--mgmt-if IF --capture-ifs "a b c"` (else SKIP: interfaces are never guessed) ; --lab-bridge BR (else SKIP: bridges are never guessed) ; --mgmt-peer ADDR with --mgmt-if (else SKIP: peers are never guessed) | — | three pings to the peer you name, on the management interface; nothing else |
| `virtualization` | a throwaway cirros guest: overlay, define, boot to `running`, destroy, undefine, overlay removed | libvirt (`virt-install`, `virsh`), a cirros image under `/srv/vms/base` | `--allow-vm --lab-bridge BR` | self-cleaning (creates and destroys a guest) |
| `gns3` | unit active · `/v3/version` answers · admin login issues a token | the gns3 unit (`r770-gns3-deploy.sh service`), the admin secret | — | no |
| `wan` | apply a 40 ms profile, measure, clear | not automated by this suite: impair with `scripts/r770-wan.sh` and measure by hand | `--allow-wan` | SKIPs with that reason |
| `capture` | Zeek `capture_loss` below 0.5 % · with --capture-marker: each address range has sessions in Malcolm since --marker-since (default: the last hour), both in Arkime's own and in Zeek's (read-only; 0 is a FAIL that names the PCAP rotation wait) · optional replay: packets sent by `tcpreplay` into a feed | Malcolm running with live capture on (`configure --capture-ifs`, which turns Zeek's stats on — the check SKIPs naming `ZEEK_DISABLE_STATS` otherwise); a reference PCAP for the replay; the Malcolm admin secret for the marker lookup (else SKIP) | `--capture-marker "CIDR ..."` (else SKIP: ranges are never guessed) ; `--feed IF --pcap FILE` | injects traffic into a capture feed |
| `backup` | restore one file from the latest restic snapshot and compare | restic, a repo under `/srv/backup`, `/etc/lab/secrets/restic.pw` | — | writes to a temp dir only |
| `airgap` | the posture report from `scripts/r770-airgap-check.sh`, folded in row by row, including the default route read from the kernel (none: PASS · gateway inside `--mgmt-cidr`: PASS, the management network's policy — confirm with that network's owner that the gateway forwards nothing off-site, because the box cannot see past it · `unreachable`/`blackhole`/`prohibit` default: PASS · a live IPv6 default: FAIL, the IPv4 `--mgmt-cidr` cannot vouch for it · on a downed link: WARN, the gap is physical only · live and outside: FAIL); no packet is sent to prove it | — | `--mgmt-cidr` judges resolvers and the default route | no |
| `portal` | each of the 3 `.lab` names answers over TLS with the lab CA · no redirect escapes to a loopback port · each name, resolved by DNS rather than pinned to 127.0.0.1, lands on an address of this box and answers there (an unresolved name SKIPs: `host`'s lab-dns row owns resolution) · only nginx owns `0.0.0.0:443` | the lab CA (`r770-portal-deploy.sh ca`) | — | no |

`--allow-vm --lab-bridge br-lab` boots the throwaway guest onto the mirrored
hub, so its DHCP and ARP chatter appears in Malcolm (Arkime sessions, Zeek
`dhcp.log`/`conn.log`) as lab traffic. That is harmless — the guest lives for
seconds and is destroyed — but expect it in the next look at the dashboards,
or point `--allow-vm` at another bridge; `--lab-bridge` then names that bridge
for the network area's lab-bridge rows too, so run the two areas separately.

## What SKIPPED means

A check that cannot run reports SKIP with the reason — a tool not installed, a
prerequisite not set up, an opt-in flag not given, an interface not named. It is
listed in the report under its area and again under "SKIPPED". It is never
counted as a pass and never affects the exit code. A report with many SKIPs is
honest about a box that is not fully set up yet; a report with none on a box
that is not fully set up would be lying.

## What a FAIL means

A FAIL drives exit 1 and carries a one-line diagnosis with the single most
likely next step. The suite never attempts a fix: fixing happens one change at
a time (reproduce, one hypothesis, one change), and the suite is rerun.

Two verdicts deserve a note:

- **Indexing lag is a WARN, not a FAIL.** On the rehearsal, Zeek logs existed
  on disk while the OpenSearch index was still empty half an hour later. The
  `arkime-count` row therefore asks you to compare in Arkime after the pipeline
  catches up rather than failing the capture area on a pipeline-throughput
  symptom.
- **A capture port with an address is a FAIL** whatever else is true. Capture
  ports never get an IP and never join the lab fabric.

## Mapping areas to capabilities

Host · CPU/RAM · Storage · Network · Virtualization · GNS3 · WAN · Capture ·
Backup map one-to-one onto the areas above; `airgap` and `portal`
add the two properties the air gap and the portal integration introduced. The
GNS3 "one QEMU node + one Docker node pass traffic" check and the WAN
measurement are not automated by this kit and are SKIPPED with that reason;
run them by hand and record the result with the cycle's evidence (`docs/deployment-runbook.md`, Record the cycle).

## Reading a report

```
| Check | Expected | Observed | Verdict | Evidence |
|---|---|---|---|---|
| mount /data/pcap | own mount point | mounted, 3.2T | PASS | findmnt -T /data/pcap |
```

The evidence column is the command whose output constitutes the observation.
Observed values are what the command printed, never a paraphrase.
