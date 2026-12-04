# Phase 3 in the Proxmox rehearsal: the storage scripts join the kit, and three runs to a recorded pass

**Date:** 2026-12-01
**Status:** reviewed and merged by the operator (PR #58, 2026-12-03). **Amended 2026-12-03 (operator):** D9 is reversed and D10's removal changes hands; see both rows
**Redraws:** the destination of issue #42 (Wayfinder map: Proxmox E2E)
**Builds on:** `harness/r770-proxmox-prep.sh`, `harness/r770-proxmox-e2e.sh`, and
the records in `docs/rehearsals/`.
**Supersedes:** `simlab-build`'s AWS end-to-end rehearsal (its spec and plan of
2026-10-20, never run). The Proxmox clone has nested KVM, which was the AWS
plan's reason for a bare-metal instance.

## Purpose

Issue #42 ended with "nothing left to decide": cut a bundle in a throwaway
test VM, install it on an air-gapped lab clone, prove it, remove everything.
Three things were found on 2026-12-01 that the map does not cover.

1. **The R770's storage step has never been rehearsed.** The lab clone gets its
   volumes from the template's cloud-init (volume group `r770e2e`, nine
   volumes by percentage). The real R770 gets them from
   `r770-storage-apply.sh` and `r770-phase3-run.sh`, which act on the volume
   group `ubuntu-vg0` and live only in `simlab-build`. No record shows either
   script run against real LVM.
2. **The R770's storage layout has no volume for `/var/lib/containerd`.**
   `image_store_check` in `scripts/r770-import-bundle.sh` passes only when
   that path is its own mount or sits on the Docker volume; otherwise it
   warns (the images fit) or fails (they do not). Every rehearsal so far gave
   the stand-in host its own containerd volume, so none could show what the
   R770's layout does.
3. **The Malcolm pin move is unmerged** (draft PR #40), so a run from `main`
   would prove a Malcolm the R770 will not get.

This work closes all three and ends with one recorded, unattended pass.

## Finish line

One unattended run of `harness/r770-proxmox-e2e.sh`, from a bundle cut in the
test VM by `staging/`, in which:

- the storage scripts create the clone's volumes before the installer runs;
- `r770-install.sh run` prints **INSTALLED**;
- `r770-validate.sh` reports no FAIL in any area;
- the run is written up in `docs/rehearsals/`.

A pass with capped Malcolm heaps (`--installer-env`) counts. The record names
the caps and says the R770's own heap sizing stays unproven until the real
install.

**What the pass gates.** Nothing is run on the R770, read-only steps
included, until that record exists. The bundle for the R770 is then cut from
the commit that passed.

## Decisions

| # | Decision | Rejected |
|---|---|---|
| D1 | The work happens in this kit, on the existing harness and issue #42's settled design: a throwaway test VM, a throwaway air-gapped lab clone, run-id ownership, a temporary key, the bundle streamed over ssh onto the clone's media disk | a second harness in `simlab-build`; the AWS rehearsal |
| D2 | `staging/` is the pipeline that cuts the R770's bundle and the one pin owner. `simlab-build`'s copies are marked superseded there | bringing November's changes back into `simlab-build` |
| D3 | `r770-storage-apply.sh` and `r770-phase3-run.sh` move into `scripts/` with their bats suites, and so ship in the bundle as `kit/`. This reopens the kit's "closed to new scope" status for this one item | the harness copying them from a `simlab-build` checkout (the rehearsal would depend on two repos again) |
| D4 | The harness gains a storage stage between `provision` and `deploy`: `r770-phase3-run.sh check`, then `apply`, on the clone | leaving Phase 3 to be first exercised on the R770 |
| D5 | The clone runs a **scaled** layout through a test-only override in the storage script: one percentage shrinks every row alike and is printed at the top of `--plan` and `--apply`. The script **refuses** the override on a volume group large enough for the full layout, which is the R770's case | a thin 7 TiB over-provisioned disk with the real sizes (operator's choice against); a banner with no refusal; the harness rewriting the size table in a copy |
| D6 | The clone's `ubuntu-vg0` carries a small stand-in `lv-var`, so the grow step runs. `/var` itself stays on the clone's root disk. The R770's containerd verdict is worked out from the space need the import step prints, against the 50 GiB `/var` the grow step leaves | building the template with `/var` mounted from `lv-var`; skipping the grow step |
| D7 | The layout is rehearsed **as designed** first. Whether the R770 gets a ninth volume for `/var/lib/containerd`, or Docker's containerd image store is turned off, is decided by the operator after the probe run shows the import step's verdict **Decided 2026-12-04, after the probe (`docs/rehearsals/2026-12-04-proxmox-probe.md`): a ninth volume.** `lv_containerd`, 100 GiB ext4 at `/var/lib/containerd`, is a row in the script's table; a scaled layout holds it at 32 GiB, because the bundle's images are no smaller on a clone, so the finish-line run scales at 6 % | adding `lv_containerd` to the design before seeing a run |
| D8 | PR #40 (the Malcolm pin move) is finished and merged before any run | proving the harness on the 2026-11-12 pin first |
| D9 | **Reversed 2026-12-03 (operator: "yes run the full prep and final removal").** The agent runs `harness/r770-proxmox-prep.sh` on the Proxmox host over root ssh, every step (bridge, key, template, test VM, and the template rebuild), and the script's header and the runbook say so. Its gates stay: each change is still printed as current, proposed and rollback in the transcript, and the agent answers them with `--yes` under the operator's standing authorization for this rehearsal. That authorization covers what the rehearsal creates on the Proxmox host and nothing else there; it never covers the R770. *As first decided on 2026-12-01: the operator ran prep and the agent ran everything from the test VM onward* | keeping prep with the operator (the 2026-12-01 decision) |
| D10 | Across the three runs the test bridge and the key stay in place. The template is rebuilt once, when the storage stage changes what it must hold. Everything is removed, with the read-only proof, after the finish-line run. Since 2026-12-03 the agent does both (see D9) | a full preparation and removal for each run |

## The three runs

| Run | Kit under test | What it answers | Counts as the pass |
|---|---|---|---|
| **Baseline** | `main` after PR #40, harness unchanged | Does the harness, with the new Malcolm, reach INSTALLED on the cloud-init layout? A failure here is a harness or refresh matter, separate from anything Phase 3 adds | No |
| **Probe** | D3–D6 merged; the R770's eight-volume layout, scaled | What does `image_store_check` say with no containerd volume, and how much space does it report needing? Do the storage scripts behave on real LVM? | No. Its containerd verdict is a finding, whatever it is |
| **Finish line** | the probe's kit plus the operator's D7 decision, in the layout design and the script's table | The whole route, as the R770 will run it | Yes, when the finish-line conditions above hold |

One change at a time: a run that fails for a reason outside its question is
fixed in its own PR and rerun before the next run starts.

## What changes in the kit

**Moved in (D3).** `scripts/r770-storage-apply.sh`, `scripts/r770-phase3-run.sh`,
their suites under `tests/`, a row each in `README.md`, an `allow` entry each
in `.claude/settings.json`. They are brought under the kit's rules as they
arrive: `scripts/lib/common.sh` for vocabulary and exit codes where that does
not change what they do to LVM, shellcheck with no exclusions. Their gates stay
as they are: `--plan` is the default and read-only, `--apply` takes one volume
at a time, and `r770-phase3-run.sh` stops at the first failure.

The layout table inside `r770-storage-apply.sh` is a permitted copy of the
layout's owner, `simlab-build`'s buildout design §3.2, checked there by a
test. With the script in this kit that check cannot follow it. **The table in
the script becomes the layout's owner**, and `simlab-build`'s design points at
it; D7's outcome is then one edit, here.

**The override (D5).** An environment setting read by `r770-storage-apply.sh`
(and passed through by `r770-phase3-run.sh`). Behaviour, each line a test:

- unset: today's behaviour, byte for byte;
- set, and the volume group could hold the full layout plus the reserve
  floor: REFUSE, nothing changed, naming the setting;
- set to anything but a whole percentage from 1 to 99: REFUSE;
- set and accepted: every row's size, and the `lv-var` target, are scaled by
  the same percentage and rounded down to a whole GiB (never below 1); the
  first line of output says the layout is scaled, by how much, and that it is
  not the R770's.

**The template (D4, D6).** `r770-proxmox-prep.sh template` gains a layout
choice. The existing one (nine volumes from cloud-init) stays the default, so
the baseline run and every earlier record remain reproducible. The new one
makes the clone's first boot create only the volume group `ubuntu-vg0` on the
data disk and the stand-in `lv-var` (ext4, mounted outside `/var`), and
nothing else.

**The harness stage (D4).** `r770-proxmox-e2e.sh` gains a `storage`
subcommand, run by `all` between `provision` and `deploy` when the template
was built with the new layout: push the two scripts, run `check`, keep its
transcript, run `apply`, then prove each of the eight mount points with
`findmnt`. It refuses a clone whose volume group already holds the volumes.

**Pool guard.** Before `provision` and again before `deploy`, the harness reads
the thin pool's use on the Proxmox host and refuses to go on above a limit the
operator gives. No default.

## Records

- Each run gets a file in `docs/rehearsals/`, in that directory's format,
  including the baseline and the probe.
- The probe's record carries the `image_store_check` line verbatim, the space
  need it printed, and the arithmetic against the R770's 50 GiB `/var`.
- Issue #42's destination and decisions are redrawn to match this text.
- `simlab-build` gets one records PR: its state file corrected (the staging
  VMs and the bundle it names no longer exist), its AWS spec and plan marked
  superseded, this kit named as pipeline owner, and its pipeline scripts
  headed "superseded by the kit".

## Order of work

1. This spec and the redrawn issue #42, for the operator's review.
2. PR #40: brought up to `main`, its failing check fixed, merged.
3. Agent (operator until 2026-12-03, see D9): prep (bridge, key, template with the existing layout, test VM).
   Baseline run. Record.
4. D3, D5, then D6 and D4, each its own PR with its tests first.
5. Agent: template rebuilt with the new layout. Probe run. Record.
6. Operator: the D7 decision. Its change, as a PR.
7. Finish-line run. Record. Agent: removal, with the read-only proof.

## Differences from the R770 that remain

Recorded in each run's file, not fixed here: scaled volume sizes; `/var` on
the root disk; capped Malcolm heaps on a 29 GB host; a virtio NIC for the
capture port; EXT4 on a virtual media disk for the USB media; no licensed
appliance images.

## Out of scope

- Anything on the R770 itself.
- A long-lived lab instance on Proxmox (issue #42's exclusion stands).
- `simlab-build`'s site-side installer (`labca`, `portal`, `ufw`): the kit's
  own portal step covers the front door, and UFW is a separate decision.
- The open findings in `docs/backlog.md` (F6, F7, I4–I7, F5), unless one stops
  a run.
