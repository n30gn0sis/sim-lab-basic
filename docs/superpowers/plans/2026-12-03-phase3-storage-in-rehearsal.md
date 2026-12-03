# Phase 3 storage in the Proxmox rehearsal: implementation plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The kit carries the R770's two storage scripts, can run them scaled on a rehearsal clone, and the Proxmox harness runs them between `provision` and `deploy`.

**Architecture:** The two scripts move from `simlab-build` into `scripts/` unchanged in what they do to LVM. One environment setting scales the layout for a small volume group and is refused on a large one. The prep script gains a second template layout that leaves the volumes for the scripts to make. The E2E driver gains a `storage` stage and a thin-pool guard.

**Tech stack:** bash, bats, shellcheck. No new dependency.

**Spec:** `docs/superpowers/specs/2026-12-01-phase3-in-rehearsal-design.md` (step 4 of its order of work: D3, D5, D6, D4, and the pool guard).

## Global constraints

- One PR per task, tests first, each branch stacked on the one before it. Merging is the operator's.
- `./tests/run.sh` green before each PR. Shellcheck with no exclusions.
- No three-part version number anywhere outside the fetch pin block (`tests/no-pins.bats`).
- Every `scripts/r770-*.sh` and `harness/r770-*.sh` prints its whole header on `--help` (`tests/lint.bats`).
- The storage scripts' gates stay as they are: `--plan` is the default and read-only, `--apply` takes one volume at a time, `r770-phase3-run.sh` stops at the first failure.
- Unset, the scale setting changes nothing: today's output byte for byte.
- The existing template layout stays the default, so earlier records stay reproducible.
- The pool guard has no default limit.
- Nothing in this plan runs on the R770 or on the Proxmox host. Every test uses stubs.

## Names this plan fixes

| Name | Value | Used by |
|---|---|---|
| Scale setting | `STORAGE_TEST_SCALE_PCT` (whole number, 1 to 99) | Tasks 2, 4 |
| Scaled banner, first line of output | `SCALED  layout at <N>% of the design (STORAGE_TEST_SCALE_PCT=<N>): a rehearsal layout, NOT the R770's` | Task 2 |
| Template layout option | `--layout rehearsed` (default) or `--layout r770` | Task 3 |
| Vendor snippet, `r770` layout | `r770-e2e-vendor-r770.yaml` (the existing one keeps `r770-e2e-vendor.yaml`) | Tasks 3, 4 |
| Stand-in volume | `ubuntu-vg0/lv-var`, 1 GiB, ext4, mounted at `/mnt/lv-var-standin` | Task 3 |
| Harness options | `--storage-scale PCT`, `--pool-limit PCT` | Tasks 4, 5 |
| Guest directory for the pushed scripts | `/var/tmp/r770-e2e-storage` | Task 4 |

## Review focus

1. A scale so small that the stand-in `lv-var` already meets the scaled target: the grow step says SKIP and the run continues. Test in Task 2.
2. `STORAGE_TEST_SCALE_PCT` set but empty: REFUSE, same as any other bad value. Test in Task 2.
3. `mkfs.xfs` missing on the host: refuse before `lvcreate`, not after. Test in Task 1.
4. A template built with one layout and a rerun asking for the other: FAIL and change nothing. Test in Task 3.
5. `storage` run twice on one clone: the second run refuses, names the volumes it found, and changes nothing. Test in Task 4.

---

### Task 1: the storage scripts join the kit (D3)

Branch `storage-scripts-join-kit`, from `main`.

**Files:**
- Create: `scripts/r770-storage-apply.sh`, `scripts/r770-phase3-run.sh` (from `simlab-build/scripts/`)
- Create: `tests/storage-apply.bats`, `tests/phase3-run.bats` (from `simlab-build/tests/`)
- Modify: `README.md` (status note, two rows), `tests/README.md` (two suites), `.claude/settings.json` (two `allow` entries), `docs/backlog.md` (the "R770's logical volumes" item), `docs/deployment-runbook.md` (the storage step before `plan`)

**Interfaces:**
- Produces: `r770-storage-apply.sh [--plan | --apply --lv NAME | --grow-var]`, exit 0 or 1; `r770-phase3-run.sh check | apply [--fstrim]`. Both source `lib/common.sh` beside them, take `--help`, and write a transcript through `kit_init`. Refusal lines stay `REFUSE  …`, failures `FAIL    …`.

- [ ] **Step 1: bring the two suites over and adapt them first.** Copy both `.bats` files. Changes: add `dirname hostname tee wc` to each suite's real-tool list (the library needs them); export `KIT_NO_TEE=1`; replace `the script's LAYOUT matches buildout §3.2 exactly` with `the layout's mount points are exactly the import preflight's volumes` (the second column of mount points in `LAYOUT`, sorted, equals the words of `LVS=` in `scripts/r770-import-bundle.sh`, sorted); add `--help prints the header and changes nothing` to both; add to `storage-apply.bats`:

```bash
@test "--apply refuses before lvcreate when the mkfs tool is missing" {
    rm "$BIN/mkfs.xfs"
    run apply_script --apply --lv lv_pcap
    [ "$status" -eq 1 ]
    [[ "$output" == *"REFUSE"*"mkfs.xfs"* ]]
    no_mutations; fstab_unchanged
}
```

- [ ] **Step 2: run them, see them fail.** `bats tests/storage-apply.bats tests/phase3-run.bats`. Expected: every test fails, the scripts do not exist.
- [ ] **Step 3: bring the two scripts over.** Changes, and no others: source `lib/common.sh`; `usage() { usage_from_header 3; exit 0; }` and `-h|--help`; `kit_init` after argument parsing; the local `die` becomes `refuse` and the local `fail` becomes `failed` (the library owns those two names, with other meanings); `apply_lv` refuses when `command -v "mkfs.$fs"` finds nothing, before `lvcreate`; headers rewritten for the kit (the table in the script is the layout's owner; the scripts run from the bundle's `kit/scripts/`; design references name `simlab-build`).
- [ ] **Step 4: run the two suites.** Expected: all pass.
- [ ] **Step 5: docs and settings.** README status note (D3 reopens scope for this one item), a row each, the two `allow` entries, the backlog item pointing at the scripts, the runbook's storage step.
- [ ] **Step 6: whole suite.** `./tests/run.sh`. Expected: all pass.
- [ ] **Step 7: commit, push, open the PR.**

### Task 2: the scaled layout (D5)

Branch `storage-scale-override`, from Task 1's branch.

**Files:**
- Modify: `scripts/r770-storage-apply.sh`, `scripts/r770-phase3-run.sh`, `tests/storage-apply.bats`, `tests/phase3-run.bats`, `README.md`

**Interfaces:**
- Consumes: Task 1's scripts.
- Produces: `STORAGE_TEST_SCALE_PCT` read by `r770-storage-apply.sh` in every mode. `r770-phase3-run.sh` passes the environment through unchanged and says so in `check`.

Rules, each a test:

| Condition | Result |
|---|---|
| unset | output identical to Task 1's (compare against a saved `--plan` transcript) |
| set, and `vg_size - (sum of the full layout + 50) >= 5%` of `vg_size` | `REFUSE`, names the setting, no mutation |
| set to empty, `0`, `100`, `07`, `7.5`, `abc`, `-3` | `REFUSE`, no mutation |
| set and accepted | every row and the `lv-var` target become `max(1, floor(size * N / 100))`; the banner is the first line of `--plan`, `--apply` and `--grow-var` |
| accepted, `lv-var` already at or above the scaled target | `SKIP`, exit 0 |

- [ ] **Step 1: write the tests** for the five rows, on a 460 GiB volume group with a 1 GiB `lv-var` (the rehearsal's shape). Include: at 7 %, `--plan` proposes `lv_pcap 232G` and `lv_docker 17G` and `GROW lv-var 1.00G -> 3G`; `--apply --lv lv_work` at 7 % calls `lvcreate … -L 14G`; on the 7153 GiB volume group any value is refused.
- [ ] **Step 2: run, see them fail.** Expected: the new tests fail, the old ones pass.
- [ ] **Step 3: implement.** One function `scale_layout` run after the root and volume-group checks: it validates, refuses, or rewrites `LAYOUT` and `VAR_TARGET_G` and prints the banner. `r770-phase3-run.sh check` prints the setting's value under its own step heading when set.
- [ ] **Step 4: run the suites, then `./tests/run.sh`.** Expected: all pass.
- [ ] **Step 5: commit, push, open the PR.**

### Task 3: the template's second layout (D6)

Branch `template-r770-layout`, from Task 2's branch.

**Files:**
- Modify: `harness/r770-proxmox-prep.sh`, `tests/proxmox-prep.bats`, `README.md`, `docs/deployment-runbook.md`

**Interfaces:**
- Produces: `template --layout rehearsed|r770`. With `r770` the template's `cicustom` names `r770-e2e-vendor-r770.yaml`; a clone's first boot makes `ubuntu-vg0` on the data disk and the stand-in volume, and nothing else. Task 4 reads the snippet name from the template's config to learn the layout.

- [ ] **Step 1: write the tests.** `--layout r770` writes a snippet holding `vgcreate` for `ubuntu-vg0`, one `lvcreate` for `lv-var`, the stand-in mount point, and none of the nine mount points; `qm set` names the new snippet. Without `--layout` the snippet and the `qm` calls are byte-identical to today's. An unknown `--layout` value is refused. A rerun asking for a layout the existing template does not have is a FAIL that changes nothing. The under-rehearsed-size warning does not fire for `r770`.
- [ ] **Step 2: run, see them fail.**
- [ ] **Step 3: implement.** `LAYOUT_KIND` from `--layout`; `vendor_data` dispatches on it; `SNIPPET` follows it; the "already exists" branch compares the template's `cicustom` with the snippet asked for.
- [ ] **Step 4: run the suite, then `./tests/run.sh`.**
- [ ] **Step 5: commit, push, open the PR.**

### Task 4: the harness's storage stage (D4)

Branch `harness-storage-stage`, from Task 3's branch.

**Files:**
- Modify: `harness/r770-proxmox-e2e.sh`, `tests/proxmox-e2e.bats`, `README.md`, `docs/deployment-runbook.md`

**Interfaces:**
- Consumes: Task 1's scripts as the bundle ships them (`<bundle>/kit/scripts/`), Task 2's setting, Task 3's snippet name.
- Produces: `r770-proxmox-e2e.sh storage --pve H --vmid V --guest-ip CIDR --guest-user U --bundle DIR [--storage-scale PCT]`; `all` runs it between `provision` and `deploy` when the template's `cicustom` names `r770-e2e-vendor-r770.yaml`.

Behaviour, each a test:

- refuses a VM this run does not own (the existing `owned` check);
- refuses a bundle without `kit/scripts/r770-phase3-run.sh`, `r770-storage-apply.sh` or `lib/common.sh`;
- FAILs when the clone has no `ubuntu-vg0`, naming `--layout r770`;
- refuses when `ubuntu-vg0` already holds any of the eight volumes, naming them, with nothing pushed and nothing run;
- pushes the three files to `/var/tmp/r770-e2e-storage/`, runs `check`, keeps its transcript in the evidence directory, runs `apply` only when `check` exited 0;
- passes `STORAGE_TEST_SCALE_PCT` to both only when `--storage-scale` was given; `--storage-scale` takes 1 to 99;
- proves each of the eight mount points with `findmnt`, one PASS or FAIL each; the list in the harness equals `LVS=` in `scripts/r770-import-bundle.sh`;
- `all` with a `rehearsed` template never runs it; `all` with an `r770` template runs provision, storage, deploy in that order and skips deploy when storage failed;
- `--dry-run` prints what it would do and reaches no guest.

- [ ] **Step 1: write the tests.**
- [ ] **Step 2: run, see them fail.**
- [ ] **Step 3: implement `cmd_storage`, the option, and the `all` wiring.**
- [ ] **Step 4: run the suite, then `./tests/run.sh`.**
- [ ] **Step 5: commit, push, open the PR.**

### Task 5: the thin-pool guard

Branch `harness-pool-guard`, from Task 4's branch.

**Files:**
- Modify: `harness/r770-proxmox-e2e.sh`, `tests/proxmox-e2e.bats`, `README.md`

**Interfaces:**
- Produces: `--pool-limit PCT` (1 to 99, no default). When given, `provision` and `deploy` read the storage's use from `pvesm status --storage S` on the Proxmox host and refuse above the limit. `deploy` takes the storage from `--storage`, or from the run marker's second line.

- [ ] **Step 1: write the tests.** Not given: no `pvesm status` read for the guard, behaviour unchanged. Given and under: one PASS line with the figure. Given and over: refused before the gate in `provision`, and before anything is pushed in `deploy`. Use unreadable: refused. `0` and `100` refused.
- [ ] **Step 2: run, see them fail.**
- [ ] **Step 3: implement `pool_guard`.**
- [ ] **Step 4: run the suite, then `./tests/run.sh`.**
- [ ] **Step 5: commit, push, open the PR.**

### Task 6: `simlab-build` points at the kit

On `simlab-build`'s open records branch (`records-kit-owns-the-pipeline`).

**Files:**
- Modify: `scripts/r770-storage-apply.sh`, `scripts/r770-phase3-run.sh` (headed as moved to the kit), `docs/plans/r770-network-lab-buildout.md` §3.2 (the kit's table is the owner), `OWNERS.md`, `tests/storage-apply.bats` (the layout check follows the new ownership)

- [ ] **Step 1: edit, run `./tests/run.sh` there, commit, push.** Done only after Task 1's PR exists, so the pointer has a target.

## After this plan

Spec step 5 (the template rebuilt with `--layout r770`, a bundle cut from the merged kit, the probe run and its record) is not code and is not in this plan.
