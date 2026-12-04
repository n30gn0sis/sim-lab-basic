#!/usr/bin/env bats
#
# r770-storage-apply.sh writes filesystems on the R770, so what matters most
# here is the refusals: every one of them must exit non-zero and change nothing.
#
# LVM, blkid, findmnt, mount and systemctl are all stubs backed by a state
# directory ($S). The script sees ONLY the stubs plus a fixed list of real
# tools, so a real LVM on the test host can never answer for the fake VG.
#
#   $S/vg_size, $S/vg_free    GiB, as vgs --units g --nosuffix prints them
#   $S/lv/<name>              "<size_GiB> <fs>"   (fs empty until mkfs)
#   $S/mounted                one mount point per line
#   $S/verify_rc              exit code for `findmnt --verify` before any append (default 0)
#   $S/verify_new_rc          exit code for `findmnt --verify` once the new UUID= line is present
#   $S/lvcreate_rc, $S/lvextend_rc   exit code for those commands (default 0)
#   $S/mount_rc               exit code for `mount` (default 0)
#   $S/mount_noop             if present, `mount` exits 0 but records nothing (simulates nofail)
#   $S/calls                  every mutating call, one per line

setup() {
    SCRIPT="$BATS_TEST_DIRNAME/../scripts/r770-storage-apply.sh"
    BIN="$BATS_TEST_TMPDIR/bin"; REAL="$BATS_TEST_TMPDIR/real"
    export S="$BATS_TEST_TMPDIR/state"
    export STORAGE_ROOT="$BATS_TEST_TMPDIR/root"
    export STORAGE_FSTAB="$BATS_TEST_TMPDIR/fstab"
    export FAKE_UID=0
    export KIT_NO_TEE=1
    mkdir -p "$BIN" "$REAL" "$S/lv" "$STORAGE_ROOT"
    for t in bash env awk sed grep tr cat cp mv mkdir ls date head tail rm cmp dirname hostname tee wc find touch; do
        p=$(command -v "$t" 2>/dev/null) && ln -sf "$p" "$REAL/$t"
    done
    TEST_PATH="$BIN:$REAL"

    # A VG shaped like discovery found it (GiB), lv-var 6G.
    echo 7153 > "$S/vg_size"; echo 7004 > "$S/vg_free"
    echo "6 ext4" > "$S/lv/lv-var"
    printf '%s\n' \
        '/dev/disk/by-id/dm-uuid-LVM-root / ext4 defaults 0 1' \
        '/dev/disk/by-id/dm-uuid-LVM-var /var ext4 defaults 0 1' > "$STORAGE_FSTAB"
    cp "$STORAGE_FSTAB" "$BATS_TEST_TMPDIR/fstab.orig"

    stub id        'echo "$FAKE_UID"'
    stub vgs       'case "$*" in *vg_size*) echo "  $(cat "$S/vg_size").00";; *vg_free*) echo "  $(cat "$S/vg_free").00";; *) [ -f "$S/vg_size" ];; esac'
    stub lvs       'for a; do t=$a; done; f="$S/lv/${t#*/}"; [ -f "$f" ] || exit 5; read -r sz _ < "$f"; echo "  ${sz}.00"'
    stub blkid     'k=$2; for a; do d=$a; done; n=${d##*/}; f="$S/lv/$n"; [ -f "$f" ] || exit 2; read -r _ fs < "$f"; [ -n "$fs" ] || exit 2; if [ "$k" = UUID ]; then echo "uuid-$n"; else echo "$fs"; fi'
    stub lvcreate  'echo "lvcreate $*" >> "$S/calls"; rc="$(cat "$S/lvcreate_rc" 2>/dev/null || echo 0)"; [ "$rc" -eq 0 ] || exit "$rc"; while [ $# -gt 0 ]; do case $1 in -n) n=$2; shift;; -L) l=${2%G}; shift;; esac; shift; done; echo "$l" > "$S/lv/$n"'
    stub mkfs.xfs  'echo "mkfs.xfs $*" >> "$S/calls"; n=${1##*/}; read -r sz _ < "$S/lv/$n"; echo "$sz xfs" > "$S/lv/$n"'
    stub mkfs.ext4 'echo "mkfs.ext4 $*" >> "$S/calls"; n=${1##*/}; read -r sz _ < "$S/lv/$n"; echo "$sz ext4" > "$S/lv/$n"'
    stub lvextend  'echo "lvextend $*" >> "$S/calls"; rc="$(cat "$S/lvextend_rc" 2>/dev/null || echo 0)"; [ "$rc" -eq 0 ] || exit "$rc"; echo "50 ext4" > "$S/lv/lv-var"'
    stub systemctl 'echo "systemctl $*" >> "$S/calls"'
    stub chattr    'echo "chattr $*" >> "$S/calls"'
    stub mount     'echo "mount $*" >> "$S/calls"; rc="$(cat "$S/mount_rc" 2>/dev/null || echo 0)"; if [ "$rc" -eq 0 ] && [ ! -f "$S/mount_noop" ]; then for a; do t=$a; done; echo "$t" >> "$S/mounted"; fi; exit "$rc"'
    stub findmnt   'if [ "$1" = --verify ]; then
        rc="$(cat "$S/verify_rc" 2>/dev/null || echo 0)"
        if [ "$rc" -ne 0 ]; then echo "[E] fake verify error"; exit "$rc"; fi
        shift 2; tabfile="$1"
        if [ -n "$tabfile" ] && grep -qF "UUID=uuid-" "$tabfile"; then
            rc="$(cat "$S/verify_new_rc" 2>/dev/null || echo 0)"
            if [ "$rc" -ne 0 ]; then echo "[E] fake verify error"; exit "$rc"; fi
        fi
        exit 0
    fi
    for a; do t=$a; done
    grep -qxF "$t" "$S/mounted" 2>/dev/null || exit 1
    echo "$t"'
}

stub() {  # stub <name> <body>
    printf '#!/usr/bin/env bash\n%s\n' "$2" > "$BIN/$1"
    chmod +x "$BIN/$1"
}

apply_script() { PATH="$TEST_PATH" "$SCRIPT" "$@"; }

no_mutations() { [ ! -s "$S/calls" ] || { cat "$S/calls"; false; }; }

fstab_unchanged() { cmp "$STORAGE_FSTAB" "$BATS_TEST_TMPDIR/fstab.orig"; }

# ── plan mode ────────────────────────────────────────────────────────────────

@test "plan on the discovered VG proposes the grow and all nine LVs, changes nothing" {
    run apply_script --plan
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"GROW    lv-var"* ]]
    [ "$(grep -c '^CREATE  ' <<< "$output")" -eq 9 ]
    [[ "$output" == *"lvcreate --yes --wipesignatures y -n lv_pcap -L 3328G ubuntu-vg0"* ]]
    [[ "$output" == *"CREATE  lv_containerd 100G ext4 /var/lib/containerd"* ]]
    no_mutations
    fstab_unchanged
}

@test "no arguments means --plan" {
    run apply_script
    [ "$status" -eq 0 ]
    [[ "$output" == *"== storage plan"* ]]
    no_mutations
}

@test "plan refuses when the layout would breach the 5% reserve floor" {
    echo 6500 > "$S/vg_free"
    run apply_script --plan
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"reserve floor"* ]]
    no_mutations
}

# ── refusals common to every mode ────────────────────────────────────────────

@test "refuses to run as a non-root user" {
    FAKE_UID=1000 run apply_script --plan
    [ "$status" -eq 1 ]
    [[ "$output" == *"must run as root"* ]]
    no_mutations
}

@test "refuses when the VG is absent" {
    rm "$S/vg_size"
    run apply_script --plan
    [ "$status" -eq 1 ]
    [[ "$output" == *"VG ubuntu-vg0 not found"* ]]
}

@test "refuses an unknown argument" {
    run apply_script --frobnicate
    [ "$status" -eq 1 ]
    [[ "$output" == *"unknown argument"* ]]
}

# ── layout drift guard ───────────────────────────────────────────────────────
# The table in the script owns the layout. The import preflight demands a
# mount for each of its rows by its own list, except the image store's:
# /var/lib/containerd is judged by the import's image store check instead
# (operator's D7 decision, 2026-12-04). This keeps the two in step.

@test "the layout's mount points are the import preflight's volumes plus the image store's" {
    want="$( { sed -n 's/^LVS="\(.*\)"$/\1/p' "$BATS_TEST_DIRNAME/../scripts/r770-import-bundle.sh" | tr ' ' '\n'; echo /var/lib/containerd; } | sort)"
    have="$(sed -n '/^LAYOUT="/,/^"$/p' "$SCRIPT" | awk 'NF == 4 {print $4}' | sort)"
    echo "import:"; echo "$want"; echo "layout:"; echo "$have"
    [ "$(wc -l <<< "$have")" -eq 9 ]
    [ "$want" = "$have" ]
}

@test "--help prints the header and changes nothing" {
    run apply_script --help
    [ "$status" -eq 0 ]
    [[ "$output" == *"--grow-var"* ]]
    [[ "$output" != *"set -uo pipefail"* ]]
    no_mutations
}

# ── --apply --lv ─────────────────────────────────────────────────────────────

@test "--apply needs --lv" {
    run apply_script --apply
    [ "$status" -eq 1 ]
    [[ "$output" == *"--apply needs --lv NAME"* ]]
    no_mutations
}

@test "--apply refuses a name that is not in the layout" {
    run apply_script --apply --lv lv_bogus
    [ "$status" -eq 1 ]
    [[ "$output" == *"no LV named 'lv_bogus'"* ]]
    no_mutations
}

@test "--apply creates exactly one LV, one fstab line, and mounts it" {
    run apply_script --apply --lv lv_work
    echo "$output"; cat "$S/calls"
    [ "$status" -eq 0 ]
    [ "$(grep -c '^lvcreate ' "$S/calls")" -eq 1 ]
    grep -qxF 'lvcreate --yes --wipesignatures y -n lv_work -L 200G ubuntu-vg0' "$S/calls"
    grep -qxF 'mkfs.xfs /dev/ubuntu-vg0/lv_work' "$S/calls"
    grep -qxF "chattr +i $STORAGE_ROOT/srv/work" "$S/calls"
    grep -qxF 'mount --fstab '"$STORAGE_FSTAB"' /srv/work' "$S/calls"
    [ "$(grep -n '^chattr +i' "$S/calls" | cut -d: -f1)" -lt "$(grep -n '^mount ' "$S/calls" | cut -d: -f1)" ]
    [ "$(diff "$BATS_TEST_TMPDIR/fstab.orig" "$STORAGE_FSTAB" | grep -c '^>')" -eq 1 ]
    tail -1 "$STORAGE_FSTAB" | grep -qxF 'UUID=uuid-lv_work /srv/work xfs noatime,nofail 0 2'
    [ -d "$STORAGE_ROOT/srv/work" ]
    ls "$STORAGE_FSTAB".pre-lv_work-* >/dev/null
    [[ "$output" == *"DONE    lv_work"* ]]
}

@test "--apply refuses before lvcreate when the mkfs tool is missing" {
    # the same refusal --plan gives, reached through --apply
    rm "$BIN/mkfs.xfs"
    run apply_script --apply --lv lv_pcap
    [ "$status" -eq 1 ]
    [[ "$output" == *"REFUSE"*"mkfs.xfs"* ]]
    no_mutations; fstab_unchanged
}

@test "lv_docker gets ext4" {
    run apply_script --apply --lv lv_docker
    [ "$status" -eq 0 ]
    grep -qxF 'mkfs.ext4 /dev/ubuntu-vg0/lv_docker' "$S/calls"
    tail -1 "$STORAGE_FSTAB" | grep -qxF 'UUID=uuid-lv_docker /var/lib/docker ext4 noatime,nofail 0 2'
}

@test "a re-run after success is a no-op" {
    apply_script --apply --lv lv_work
    : > "$S/calls"
    run apply_script --apply --lv lv_work
    [ "$status" -eq 0 ]
    [[ "$output" == *"SKIP    lv_work — already applied"* ]]
    no_mutations
}

@test "a pre-existing fstab error refuses before anything is created" {
    echo 1 > "$S/verify_rc"
    run apply_script --apply --lv lv_work
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"does not pass findmnt --verify"* ]]
    [[ "$output" == *"        [E] fake verify error"* ]]
    ! grep -q '^lvcreate ' "$S/calls"
    fstab_unchanged
}

@test "a verify failure on the new line restores fstab and names the lvremove" {
    echo 1 > "$S/verify_new_rc"
    run apply_script --apply --lv lv_work
    echo "$output"
    [ "$status" -eq 1 ]
    fstab_unchanged
    [[ "$output" == *"restored from"* ]]
    [[ "$output" == *"lvremove ubuntu-vg0/lv_work"* ]]
    [[ "$output" == *"        [E] fake verify error"* ]]
    ! grep -q '^mount ' "$S/calls"
}

@test "a mount failure restores fstab and names the lvremove" {
    echo 32 > "$S/mount_rc"
    run apply_script --apply --lv lv_work
    echo "$output"
    [ "$status" -eq 1 ]
    fstab_unchanged
    [[ "$output" == *"restored from"* ]]
    [[ "$output" == *"lvremove ubuntu-vg0/lv_work"* ]]
    grep -qxF "chattr -i $STORAGE_ROOT/srv/work" "$S/calls"
}

@test "mount returning 0 with nothing mounted (nofail) rolls back" {
    touch "$S/mount_noop"
    run apply_script --apply --lv lv_work
    echo "$output"
    [ "$status" -eq 1 ]
    fstab_unchanged
    [[ "$output" == *"restored from"* ]]
    [[ "$output" == *"lvremove ubuntu-vg0/lv_work"* ]]
}

@test "lvcreate failure is FAIL, not REFUSE, and changes nothing else" {
    echo 1 > "$S/lvcreate_rc"
    run apply_script --apply --lv lv_work
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"FAIL"* ]]
    [[ "$output" != *"REFUSE"* ]]
    [[ "$output" == *"lvcreate failed — check: lvs ubuntu-vg0/lv_work (lvcreate normally cleans up after itself)"* ]]
    fstab_unchanged
}

@test "refuses an fstab that does not end with a newline" {
    printf '%s' "$(cat "$STORAGE_FSTAB")" > "$STORAGE_FSTAB"
    cp "$STORAGE_FSTAB" "$BATS_TEST_TMPDIR/fstab.orig"
    run apply_script --apply --lv lv_work
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"REFUSE"* ]]
    [[ "$output" == *"does not end with a newline"* ]]
    ! grep -q '^lvcreate ' "$S/calls"
    fstab_unchanged
}

@test "refuses an existing LV of a different size" {
    echo "100 xfs" > "$S/lv/lv_work"
    run apply_script --apply --lv lv_work
    [ "$status" -eq 1 ]
    [[ "$output" == *"exists as 100.00G xfs"* ]]
    no_mutations
}

@test "refuses a matching LV that is not mounted (partial apply)" {
    echo "200 xfs" > "$S/lv/lv_work"
    run apply_script --apply --lv lv_work
    [ "$status" -eq 1 ]
    [[ "$output" == *"partially applied"* ]]
    no_mutations
}

@test "refuses a non-empty mount point" {
    mkdir -p "$STORAGE_ROOT/srv/work"; touch "$STORAGE_ROOT/srv/work/keep"
    run apply_script --apply --lv lv_work
    [ "$status" -eq 1 ]
    [[ "$output" == *"/srv/work exists and is not empty"* ]]
    no_mutations
}

@test "refuses a mount point that is already mounted" {
    echo /srv/work > "$S/mounted"
    run apply_script --apply --lv lv_work
    [ "$status" -eq 1 ]
    [[ "$output" == *"already a mount point"* ]]
    no_mutations
}

@test "refuses when fstab already has the mount point" {
    echo 'UUID=other /srv/work xfs defaults 0 2' >> "$STORAGE_FSTAB"
    run apply_script --apply --lv lv_work
    [ "$status" -eq 1 ]
    [[ "$output" == *"already has an entry for /srv/work"* ]]
    no_mutations
}

@test "refuses when VG free is below the LV size" {
    echo 100 > "$S/vg_free"
    run apply_script --apply --lv lv_work
    [ "$status" -eq 1 ]
    [[ "$output" == *"VG free 100.00G < 200.00G needed"* ]]
    no_mutations
}

# ── --grow-var ───────────────────────────────────────────────────────────────

@test "--grow-var extends lv-var to 50G online, and only that" {
    run apply_script --grow-var
    echo "$output"
    [ "$status" -eq 0 ]
    [ "$(cat "$S/calls")" = "lvextend --resizefs -L 50G ubuntu-vg0/lv-var" ]
    fstab_unchanged
}

@test "--grow-var is a no-op once lv-var is 50G" {
    echo "50 ext4" > "$S/lv/lv-var"
    run apply_script --grow-var
    [ "$status" -eq 0 ]
    [[ "$output" == *"SKIP    lv-var"* ]]
    no_mutations
}

@test "--grow-var respects the reserve floor" {
    echo 380 > "$S/vg_free"
    run apply_script --grow-var
    [ "$status" -eq 1 ]
    [[ "$output" == *"reserve floor"* ]]
    no_mutations
}

@test "--grow-var: lvextend failure is FAIL, not REFUSE" {
    echo 1 > "$S/lvextend_rc"
    run apply_script --grow-var
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"FAIL"* ]]
    [[ "$output" != *"REFUSE"* ]]
    [[ "$output" == *"lvextend/resizefs failed — the LV may already have grown; check: lvs ubuntu-vg0/lv-var; df -h /var"* ]]
    fstab_unchanged
}

# ── argument conflicts ───────────────────────────────────────────────────────

@test "refuses more than one mode flag" {
    run apply_script --apply --grow-var
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"REFUSE"* ]]
    [[ "$output" == *"mutually exclusive"* ]]
    no_mutations
}

@test "refuses --lv unless the mode is --apply" {
    run apply_script --grow-var --lv lv_work
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"REFUSE"* ]]
    [[ "$output" == *"--lv is only valid with --apply"* ]]
    no_mutations
}

# ── the scaled layout: a rehearsal clone only ────────────────────────────────
# STORAGE_TEST_SCALE_PCT shrinks every row alike so the layout fits a small
# volume group. What matters: unset it changes nothing, a volume group that
# could hold the real layout refuses it, and a bad value never half-applies.

clone_vg() {  # the rehearsal clone's shape: a 460 GiB volume group, a 1 GiB lv-var
    echo 460 > "$S/vg_size"; echo 459 > "$S/vg_free"
    echo "1 ext4" > "$S/lv/lv-var"
}

@test "scale unset: the plan is the full layout, byte for byte" {
    run apply_script --plan
    [ "$status" -eq 0 ]
    [[ "$output" != *"SCALED"* ]]
    diff <(sed "s|$BATS_TEST_TMPDIR|TMP|g" <<< "$output") "$BATS_TEST_DIRNAME/fixtures/storage-plan-full.txt"
}

@test "scale 6 on the clone: banner first, every row and the lv-var target shrunk alike" {
    clone_vg
    STORAGE_TEST_SCALE_PCT=6 run apply_script --plan
    echo "$output"
    [ "$status" -eq 0 ]
    [ "${lines[0]}" = "SCALED  layout at 6% of the design (STORAGE_TEST_SCALE_PCT=6): a rehearsal layout, NOT the R770's" ]
    [[ "$output" == *"GROW    lv-var 1.00G -> 3G"* ]]
    [[ "$output" == *"CREATE  lv_docker 15G ext4 /var/lib/docker"* ]]
    [[ "$output" == *"CREATE  lv_pcap 199G xfs /data/pcap"* ]]
    [[ "$output" == *"CREATE  lv_index 61G xfs /data/index"* ]]
    [[ "$output" == *"CREATE  lv_work 12G xfs /srv/work"* ]]
    [ "$(grep -c '^CREATE  ' <<< "$output")" -eq 9 ]
    no_mutations; fstab_unchanged
}

# The bundle's images are the same size on a clone as on the R770, so the
# image store's volume is the one row a percentage cannot shrink at will.
@test "scale: lv_containerd is held at 32 GiB, said under the banner, and scales freely above it" {
    clone_vg
    STORAGE_TEST_SCALE_PCT=6 run apply_script --plan
    echo "$output"
    [ "$status" -eq 0 ]
    [ "${lines[1]}" = "        lv_containerd is held at 32G, not 6G: the bundle's images are no smaller on a clone" ]
    [[ "$output" == *"CREATE  lv_containerd 32G ext4 /var/lib/containerd"* ]]
    echo 4000 > "$S/vg_size"; echo 3999 > "$S/vg_free"
    STORAGE_TEST_SCALE_PCT=50 run apply_script --plan
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"CREATE  lv_containerd 50G ext4 /var/lib/containerd"* ]]
    [[ "$output" != *"is held at"* ]]
    no_mutations; fstab_unchanged
}

@test "scale 7 with the image store's volume no longer fits the clone: the plan refuses on the reserve floor" {
    clone_vg
    STORAGE_TEST_SCALE_PCT=7 run apply_script --plan
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"reserve floor"* ]]
    no_mutations; fstab_unchanged
}

@test "scale 7: --apply creates the scaled size and says so first" {
    clone_vg
    STORAGE_TEST_SCALE_PCT=7 run apply_script --apply --lv lv_work
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "${lines[0]}" == "SCALED  layout at 7%"* ]]
    grep -qx 'lvcreate --yes --wipesignatures y -n lv_work -L 14G ubuntu-vg0' "$S/calls"
}

@test "scale 7: --grow-var grows to the scaled target and says so first" {
    clone_vg
    STORAGE_TEST_SCALE_PCT=7 run apply_script --grow-var
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "${lines[0]}" == "SCALED  layout at 7%"* ]]
    grep -qx 'lvextend --resizefs -L 3G ubuntu-vg0/lv-var' "$S/calls"
}

@test "scale 1: no row falls under 1 GiB, and an lv-var already at the target is a SKIP" {
    clone_vg
    STORAGE_TEST_SCALE_PCT=1 run apply_script --plan
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"SKIP    lv-var"* ]]
    [[ "$output" == *"CREATE  lv_work 2G xfs /srv/work"* ]]
    [[ "$output" != *" 0G "* ]]
    STORAGE_TEST_SCALE_PCT=1 run apply_script --grow-var
    [ "$status" -eq 0 ]
    [[ "$output" == *"SKIP    lv-var"* ]]
    no_mutations
}

@test "scale refused on a volume group that could hold the full layout, in every mode" {
    for args in "--plan" "--apply --lv lv_work" "--grow-var"; do
        # shellcheck disable=SC2086
        STORAGE_TEST_SCALE_PCT=7 run apply_script $args
        echo "$output"
        [ "$status" -eq 1 ]
        [[ "$output" == *"REFUSE"*"STORAGE_TEST_SCALE_PCT"* ]]
        [[ "$output" != *"SCALED"* ]]
    done
    no_mutations; fstab_unchanged
}

@test "scale refused at the boundary: a volume group one GiB past the full layout plus the floor" {
    # full layout 6302 + lv-var 50 = 6352; 6687 leaves 335, the floor is 334.35
    echo 6687 > "$S/vg_size"; echo 6686 > "$S/vg_free"
    STORAGE_TEST_SCALE_PCT=50 run apply_script --plan
    [ "$status" -eq 1 ]
    [[ "$output" == *"REFUSE"*"STORAGE_TEST_SCALE_PCT"* ]]
    echo 6686 > "$S/vg_size"; echo 6685 > "$S/vg_free"     # leaves 334, under the floor of 334.3
    STORAGE_TEST_SCALE_PCT=50 run apply_script --plan
    [[ "${lines[0]}" == "SCALED  layout at 50%"* ]]
}

@test "scale refused for anything but a whole percentage from 1 to 99" {
    clone_vg
    for v in "" 0 100 07 7.5 abc -3 " 7" 7%; do
        STORAGE_TEST_SCALE_PCT="$v" run apply_script --apply --lv lv_work
        echo "[$v] $output"
        [ "$status" -eq 1 ]
        [[ "$output" == *"REFUSE"*"STORAGE_TEST_SCALE_PCT"*"1 to 99"* ]]
    done
    no_mutations; fstab_unchanged
}

# ── the transcript, and the kit's dry-run seam ───────────────────────────────
# The script runs from the bundle on the transfer media. Its transcript must
# never land inside the bundle (the verifier FAILs a file the manifest does not
# list), and it must never change LVM with no transcript at all.

with_tee() { unset KIT_NO_TEE; export KIT_EVIDENCE_DIR="$BATS_TEST_TMPDIR/ev"; }

@test "the transcript is written, holds the verdict, and the exit code survives it" {
    with_tee
    run apply_script --apply --lv lv_work
    echo "$output"; [ "$status" -eq 0 ]
    grep -q 'DONE    lv_work mounted at /srv/work' "$KIT_EVIDENCE_DIR"/r770-storage-apply-*.log
    : > "$S/calls"; rm -f "$KIT_EVIDENCE_DIR"/*.log
    run apply_script --apply --lv nope
    [ "$status" -eq 1 ]
    grep -q 'REFUSE  no LV named' "$KIT_EVIDENCE_DIR"/r770-storage-apply-*.log
}

@test "an evidence directory that cannot be made is a refusal before anything changes" {
    with_tee; export KIT_EVIDENCE_DIR="$BATS_TEST_TMPDIR/file/ev"; : > "$BATS_TEST_TMPDIR/file"
    for args in "--plan" "--apply --lv lv_work" "--grow-var"; do
        # shellcheck disable=SC2086
        run apply_script $args
        echo "$output"; [ "$status" -eq 1 ]
        [[ "$output" == *"REFUSE"*"transcript"*"KIT_EVIDENCE_DIR"* ]]
    done
    no_mutations; fstab_unchanged
}

@test "run from a bundle's kit, a transcript inside the bundle is refused" {
    with_tee
    B="$BATS_TEST_TMPDIR/bundle-x"; mkdir -p "$B/kit/scripts/lib"
    cp "$SCRIPT" "$B/kit/scripts/"; cp "$BATS_TEST_DIRNAME/../scripts/lib/common.sh" "$B/kit/scripts/lib/"
    echo abc123 > "$B/kit/KIT_COMMIT"
    export KIT_EVIDENCE_DIR="$B/kit/r770-evidence"
    run env PATH="$TEST_PATH" "$B/kit/scripts/r770-storage-apply.sh" --apply --lv lv_work
    echo "$output"; [ "$status" -eq 1 ]
    [[ "$output" == *"REFUSE"*"inside the bundle"* ]]
    [ ! -e "$B/kit/r770-evidence" ]
    no_mutations
    export KIT_EVIDENCE_DIR="$BATS_TEST_TMPDIR/ev"
    run env PATH="$TEST_PATH" "$B/kit/scripts/r770-storage-apply.sh" --plan
    [ "$status" -eq 0 ]
    [ -z "$(find "$B" -newer "$B/kit/KIT_COMMIT" -type f)" ]
}

@test "a non-root run refuses before it writes any transcript" {
    with_tee
    FAKE_UID=1000 run apply_script --plan
    [ "$status" -eq 1 ]; [[ "$output" == *"must run as root"* ]]
    [ ! -e "$KIT_EVIDENCE_DIR" ]
}

@test "KIT_DRY_RUN is refused by the modes that change things, and --plan still runs" {
    for args in "--apply --lv lv_work" "--grow-var"; do
        # shellcheck disable=SC2086
        KIT_DRY_RUN=1 run apply_script $args
        echo "$output"; [ "$status" -eq 1 ]
        [[ "$output" == *"REFUSE"*"KIT_DRY_RUN"*"--plan"* ]]
    done
    no_mutations; fstab_unchanged
    KIT_DRY_RUN=1 run apply_script --plan
    [ "$status" -eq 0 ]
}

@test "--plan refuses a row whose mkfs tool is missing, so check catches it before anything is grown" {
    rm "$BIN/mkfs.xfs"
    run apply_script --plan
    echo "$output"; [ "$status" -eq 1 ]
    [ "$(grep -c '^REFUSE  .*mkfs.xfs is not installed' <<< "$output")" -eq 7 ]
    [[ "$output" == *"CREATE  lv_docker"* ]]
    no_mutations
}
