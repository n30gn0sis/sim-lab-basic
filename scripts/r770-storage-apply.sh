#!/usr/bin/env bash
#
# r770-storage-apply.sh — the R770's storage step: create the lab's logical
# volumes in the volume group ubuntu-vg0, one at a time.
#
# Runs ON the R770, as root, from the bundle's kit/scripts/ on the transfer
# media, before r770-install.sh: the import preflight refuses a host without
# these mounts. It never names a block device: it acts only on volumes inside
# the volume group discovery confirmed. r770-phase3-run.sh runs it in order.
#
# The LAYOUT table below owns the layout. It came from simlab-build's buildout
# design (section 3.2, storage design of 2026-09-23), which now points here.
# tests/storage-apply.bats keeps its mount points equal to the import
# preflight's list.
#
#   --plan              default. Read-only: state, proposed action, exact commands
#   --apply --lv NAME   create, format, fstab and mount ONE volume
#   --grow-var          grow lv-var to 50 GiB online. NOT reversible online.
#
#   0  done, or nothing to do
#   1  refused (REFUSE: nothing changed) or failed (FAIL: see the output for
#      what changed and how to undo it)
#
# It writes a transcript under ./r770-evidence (KIT_EVIDENCE_DIR moves it) and
# REFUSES to run when that directory cannot be written, or lies inside the
# bundle it was started from: run it from a writable directory outside the
# media. KIT_DRY_RUN is refused by --apply and --grow-var; --plan is the
# read-only mode.
#
# Its lines are its own (SKIP, GROW, CREATE, APPLY, DONE, REFUSE, FAIL), not
# the kit's PASS/WARN table: each is one volume's state or one change.
#
# STORAGE_TEST_SCALE_PCT=N (a whole number, 1 to 99) is for a REHEARSAL CLONE
# only: every row's size, and the lv-var target, become N percent of the
# design, rounded down to a whole GiB and never under 1. The first line
# after the transcript's own heading then says so. It is REFUSED on a volume group that could hold the
# full layout with the reserve floor, which is the R770's case, and for any
# other value. Unset, nothing here changes.
#
# Test overrides: STORAGE_FSTAB, STORAGE_ROOT (prefix for mount-point dirs).
set -uo pipefail
# shellcheck source-path=SCRIPTDIR
# shellcheck source=lib/common.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
# LVM prints sizes with the locale's decimal separator and awk parses them.
export LC_ALL=C

VG=ubuntu-vg0
FSTAB="${STORAGE_FSTAB:-/etc/fstab}"
MPROOT="${STORAGE_ROOT:-}"
VAR_LV=lv-var
VAR_TARGET_G=50
MIN_FREE_PCT=5

# name        GiB  fs   mount point
LAYOUT="
lv_docker     250  ext4 /var/lib/docker
lv_containerd 100  ext4 /var/lib/containerd
lv_pcap      3328  xfs  /data/pcap
lv_index     1024  xfs  /data/index
lv_staging    250  xfs  /data/staging
lv_vms        500  xfs  /srv/vms
lv_gns3       400  xfs  /srv/gns3
lv_work       200  xfs  /srv/work
lv_backup     250  xfs  /srv/backup
"

# lv_containerd holds Docker's containerd image store (operator's decision of
# 2026-12-04, after the probe rehearsal: with no volume there the import's
# image store check warns and the installer never reports INSTALLED). The
# bundle's images took 24 GiB on the probe's clone. They are no smaller on a
# rehearsal clone, so a scaled layout never takes this row below the floor.
SCALE_FLOOR_LV=lv_containerd
SCALE_FLOOR_G=32

usage() { usage_from_header 3; exit 0; }
refuse() { printf 'REFUSE  %s\n' "$*"; exit 1; }  # pre-mutation checks only
failed() { printf 'FAIL    %s\n' "$*"; exit 1; }  # a mutating command itself failed

# scale_layout — STORAGE_TEST_SCALE_PCT, judged before anything is read as
# the layout. Refuses, or rewrites LAYOUT and VAR_TARGET_G and says so.
scale_layout() {
    [ -n "${STORAGE_TEST_SCALE_PCT+set}" ] || return 0
    local pct=$STORAGE_TEST_SCALE_PCT vgsize full
    [[ "$pct" =~ ^[1-9][0-9]?$ ]] \
        || refuse "STORAGE_TEST_SCALE_PCT='$pct' is not a whole percentage from 1 to 99 — unset it for the real layout; nothing changed"
    vgsize=$(vg_field size)
    [[ "$vgsize" =~ ^[0-9]+(\.[0-9]+)?$ ]] \
        || refuse "STORAGE_TEST_SCALE_PCT is set and the size of $VG could not be read ('$vgsize'); nothing changed"
    full=$(awk -v v="$VAR_TARGET_G" 'NF == 4 {s += $2} END {print s + v}' <<< "$LAYOUT")
    if awk -v s="$vgsize" -v f="$full" -v p="$MIN_FREE_PCT" 'BEGIN {exit !(s - f >= s*p/100)}'; then
        refuse "STORAGE_TEST_SCALE_PCT is set, but $VG (${vgsize}G) can hold the full layout (${full}G) with the ${MIN_FREE_PCT}% reserve floor — a scaled layout is for a rehearsal clone, never for this host; unset it; nothing changed"
    fi
    local held
    held=$(awk -v p="$pct" -v n="$SCALE_FLOOR_LV" -v f="$SCALE_FLOOR_G" '$1 == n {g = int($2 * p / 100); if (g < 1) g = 1; if (g < f) print g}' <<< "$LAYOUT")
    LAYOUT=$(awk -v p="$pct" -v n="$SCALE_FLOOR_LV" -v f="$SCALE_FLOOR_G" \
        'NF == 4 {g = int($2 * p / 100); if (g < 1) g = 1; if ($1 == n && g < f) g = f; print $1, g, $3, $4}' <<< "$LAYOUT")
    VAR_TARGET_G=$(( VAR_TARGET_G * pct / 100 )); [ "$VAR_TARGET_G" -ge 1 ] || VAR_TARGET_G=1
    echo "SCALED  layout at ${pct}% of the design (STORAGE_TEST_SCALE_PCT=${pct}): a rehearsal layout, NOT the R770's"
    [ -z "$held" ] || echo "        $SCALE_FLOOR_LV is held at ${SCALE_FLOOR_G}G, not ${held}G: the bundle's images are no smaller on a clone"
}

layout_row() { awk -v n="$1" '$1 == n' <<< "$LAYOUT"; }

vg_field() {  # vg_field size|free -> GiB
    vgs --noheadings --nosuffix --units g -o "vg_$1" "$VG" 2>/dev/null | tr -d ' '
}

lv_size() {  # lv_size NAME -> GiB, empty if the LV does not exist
    lvs --noheadings --nosuffix --units g -o lv_size "$VG/$1" 2>/dev/null | tr -d ' '
}

lv_fs() { blkid -s TYPE -o value "/dev/$VG/$1" 2>/dev/null; }

fstab_has() { awk -v m="$1" '$1 !~ /^#/ && $2 == m {f = 1} END {exit !f}' "$FSTAB"; }

dir_nonempty() { [ -d "$MPROOT$1" ] && [ -n "$(ls -A "$MPROOT$1")" ]; }

is_mounted() { findmnt -n "$1" >/dev/null 2>&1; }

ge() { awk -v a="$1" -v b="$2" 'BEGIN {exit !(a >= b)}'; }

sub() { awk -v a="$1" -v b="$2" 'BEGIN {printf "%.2f", a - b}'; }

room_reason() {  # room_reason FREE NEED VGSIZE -> empty when there is room
    awk -v f="$1" -v n="$2" -v s="$3" -v p="$MIN_FREE_PCT" 'BEGIN {
        if (f < n)                printf "VG free %.2fG < %.2fG needed", f, n
        else if (f - n < s*p/100) printf "would leave %.2fG free, under the %d%% reserve floor (%.2fG)", f - n, p, s*p/100
    }'
}

# classify NAME SIZE FS MP FREE VGSIZE -> SKIP | CREATE | REFUSE: <reason>
classify() {
    local name=$1 size=$2 fs=$3 mp=$4 free=$5 vgsize=$6 cur curfs reason
    cur=$(lv_size "$name")
    if [ -n "$cur" ]; then
        curfs=$(lv_fs "$name")
        if ! awk -v a="$cur" -v b="$size" 'BEGIN {exit !(a == b)}' || [ "$curfs" != "$fs" ]; then
            echo "REFUSE: $VG/$name exists as ${cur}G ${curfs:-unformatted}; layout wants ${size}G $fs"
        elif is_mounted "$mp" && fstab_has "$mp"; then
            echo "SKIP"
        else
            echo "REFUSE: $VG/$name exists but is not both mounted at $mp and in fstab — partially applied; inspect, then remove with: umount $mp; lvremove $VG/$name"
        fi
        return
    fi
    if is_mounted "$mp";   then echo "REFUSE: $mp is already a mount point"; return; fi
    if dir_nonempty "$mp"; then echo "REFUSE: $mp exists and is not empty"; return; fi
    if fstab_has "$mp";    then echo "REFUSE: $FSTAB already has an entry for $mp"; return; fi
    reason=$(room_reason "$free" "$size" "$vgsize")
    if [ -n "$reason" ]; then echo "REFUSE: $reason"; return; fi
    if ! command -v "mkfs.$fs" >/dev/null 2>&1; then
        echo "REFUSE: mkfs.$fs is not installed here, so the volume could be created but not formatted"; return
    fi
    echo "CREATE"
}

print_cmds() {  # print_cmds NAME SIZE FS MP
    printf '        %s\n' \
        "lvcreate --yes --wipesignatures y -n $1 -L ${2}G $VG" \
        "mkfs.$3 /dev/$VG/$1" \
        "mkdir -p $4" \
        "chattr +i $4" \
        "cp -p $FSTAB $FSTAB.pre-$1-<timestamp>" \
        "echo 'UUID=<uuid of /dev/$VG/$1> $4 $3 noatime,nofail 0 2' >> $FSTAB" \
        "systemctl daemon-reload" \
        "findmnt --verify --tab-file $FSTAB" \
        "mount --fstab $FSTAB $4"
}

plan() {
    local free vgsize refused=0 cur delta reason name size fs mp verdict
    free=$(vg_field free); vgsize=$(vg_field size)
    echo "== storage plan: VG $VG size ${vgsize}G, free ${free}G =="

    # lv-var first: it is the first thing applied.
    cur=$(lv_size "$VAR_LV")
    if [ -z "$cur" ]; then
        echo "REFUSE  $VAR_LV not found in $VG"; refused=1
    elif ge "$cur" "$VAR_TARGET_G"; then
        echo "SKIP    $VAR_LV — already ${cur}G"
    else
        delta=$(sub "$VAR_TARGET_G" "$cur")
        reason=$(room_reason "$free" "$delta" "$vgsize")
        if [ -n "$reason" ]; then
            echo "REFUSE  $VAR_LV — $reason"; refused=1
        else
            echo "GROW    $VAR_LV ${cur}G -> ${VAR_TARGET_G}G  (online; NOT reversible online)"
            printf '        %s\n' "lvextend --resizefs -L ${VAR_TARGET_G}G $VG/$VAR_LV"
            free=$(sub "$free" "$delta")
        fi
    fi

    while read -r name size fs mp; do
        [ -n "$name" ] || continue
        verdict=$(classify "$name" "$size" "$fs" "$mp" "$free" "$vgsize")
        case "$verdict" in
            SKIP)   echo "SKIP    $name — already applied" ;;
            CREATE) echo "CREATE  $name ${size}G $fs $mp"
                    print_cmds "$name" "$size" "$fs" "$mp"
                    free=$(sub "$free" "$size") ;;
            *)      echo "REFUSE  $name — ${verdict#REFUSE: }"; refused=1 ;;
        esac
    done <<< "$LAYOUT"

    echo "== VG free after this plan: ${free}G of ${vgsize}G =="
    return "$refused"
}

fail_after_lv() {  # fail_after_lv NAME MP MESSAGE
    # Always show the chattr -i undo step: harmless if the flag is already clear.
    printf 'FAIL    %s\n        to undo: chattr -i %s; lvremove %s/%s\n' "$3" "$2" "$VG" "$1"
    exit 1
}

restore_fstab() {  # restore_fstab BACKUP -> 0 only when FSTAB is byte-identical to BACKUP again
    local tmp="$FSTAB.restore.$$"
    cp -p "$1" "$tmp" && mv -f "$tmp" "$FSTAB" && cmp -s "$1" "$FSTAB"
}

rollback_fstab() {  # rollback_fstab BACKUP NAME MP REASON
    local reason="$4"
    # The mount point was made immutable before mounting (F2); clear it before
    # handing it back, whether or not the flag actually got set.
    chattr -i "$MPROOT$3" 2>/dev/null || reason="$reason (chattr -i $3 also failed — clear it by hand)"
    if restore_fstab "$1"; then
        systemctl daemon-reload
        fail_after_lv "$2" "$3" "$reason — $FSTAB restored from $1"
    else
        printf 'FAIL    %s RESTORE FAILED — restore it by hand now: cp -p %s %s\n        to undo: chattr -i %s; lvremove %s/%s\n' "$FSTAB" "$1" "$FSTAB" "$3" "$VG" "$2"
        exit 1
    fi
}

apply_lv() {
    local row name size fs mp verdict uuid backup out
    row=$(layout_row "$1")
    [ -n "$row" ] || refuse "no LV named '$1' in the layout (names: $(awk 'NF {printf "%s ", $1}' <<< "$LAYOUT"))"
    read -r name size fs mp <<< "$row"
    verdict=$(classify "$name" "$size" "$fs" "$mp" "$(vg_field free)" "$(vg_field size)")
    case "$verdict" in
        SKIP)    echo "SKIP    $name — already applied"; return 0 ;;
        REFUSE*) refuse "$name — ${verdict#REFUSE: }" ;;
    esac

    # A trailing newline is required: we append with >>, and a fstab whose last
    # line lacks one would otherwise be corrupted by concatenation.
    [ ! -s "$FSTAB" ] || [ -z "$(tail -c1 "$FSTAB")" ] \
        || refuse "$FSTAB does not end with a newline — fix it first; nothing changed"

    if ! out=$(findmnt --verify --tab-file "$FSTAB" 2>&1); then
        [ -z "$out" ] || printf '%s\n' "$out" | sed 's/^/        /'
        refuse "$FSTAB does not pass findmnt --verify as it stands — fix it first; nothing changed"
    fi

    echo "APPLY   $name ${size}G $fs $mp"
    lvcreate --yes --wipesignatures y -n "$name" -L "${size}G" "$VG" \
        || failed "lvcreate failed — check: lvs $VG/$name (lvcreate normally cleans up after itself)"
    "mkfs.$fs" "/dev/$VG/$name" || fail_after_lv "$name" "$mp" "mkfs.$fs failed"
    mkdir -p "$MPROOT$mp"         || fail_after_lv "$name" "$mp" "mkdir $mp failed"
    # With nofail, an LV that fails to mount at boot leaves this directory on /
    # or /var; immutable, it makes services fail loudly instead of filling it.
    chattr +i "$MPROOT$mp"        || fail_after_lv "$name" "$mp" "chattr +i $mp failed"
    uuid=$(blkid -s UUID -o value "/dev/$VG/$name")
    [ -n "$uuid" ]              || fail_after_lv "$name" "$mp" "no filesystem UUID on /dev/$VG/$name"

    backup="$FSTAB.pre-$name-$(date +%Y%m%dT%H%M%S)"
    cp -p "$FSTAB" "$backup"    || fail_after_lv "$name" "$mp" "could not back up $FSTAB"
    printf 'UUID=%s %s %s noatime,nofail 0 2\n' "$uuid" "$mp" "$fs" >> "$FSTAB" \
        || rollback_fstab "$backup" "$name" "$mp" "could not append to $FSTAB"
    systemctl daemon-reload
    if ! out=$(findmnt --verify --tab-file "$FSTAB" 2>&1); then
        [ -z "$out" ] || printf '%s\n' "$out" | sed 's/^/        /'
        rollback_fstab "$backup" "$name" "$mp" "fstab verify failed"
    elif ! mount --fstab "$FSTAB" "$mp"; then
        rollback_fstab "$backup" "$name" "$mp" "mount failed"
    fi
    is_mounted "$mp" || rollback_fstab "$backup" "$name" "$mp" "mount reported success but $mp is not mounted"
    echo "DONE    $name mounted at $mp (fstab backup: $backup)"
    findmnt -n -o SOURCE,FSTYPE,SIZE,OPTIONS "$mp" || true   # evidence only
}

grow_var() {
    local cur free vgsize delta reason
    cur=$(lv_size "$VAR_LV")
    [ -n "$cur" ] || refuse "$VAR_LV not found in $VG"
    if ge "$cur" "$VAR_TARGET_G"; then echo "SKIP    $VAR_LV — already ${cur}G"; return 0; fi
    free=$(vg_field free); vgsize=$(vg_field size)
    delta=$(sub "$VAR_TARGET_G" "$cur")
    reason=$(room_reason "$free" "$delta" "$vgsize")
    [ -z "$reason" ] || refuse "$VAR_LV — $reason"
    echo "GROW    $VAR_LV ${cur}G -> ${VAR_TARGET_G}G  (online; NOT reversible online)"
    lvextend --resizefs -L "${VAR_TARGET_G}G" "$VG/$VAR_LV" \
        || failed "lvextend/resizefs failed — the LV may already have grown; check: lvs $VG/$VAR_LV; df -h /var"
    findmnt -n -o SOURCE,FSTYPE,SIZE /var || true   # evidence only
}

MODE=plan; MODE_SET=0; LV=""; LV_SET=0
while [ $# -gt 0 ]; do
    case "$1" in
        --plan)     MODE=plan; MODE_SET=$((MODE_SET + 1)) ;;
        --apply)    MODE=apply; MODE_SET=$((MODE_SET + 1)) ;;
        --grow-var) MODE=grow;  MODE_SET=$((MODE_SET + 1)) ;;
        --lv)       LV="${2:-}"; LV_SET=1; shift ;;
        -h|--help)  usage ;;
        *)          refuse "unknown argument: $1" ;;
    esac
    shift
done

[ "$MODE_SET" -le 1 ] || refuse "--plan, --apply and --grow-var are mutually exclusive — give exactly one"
[ "$LV_SET" -eq 0 ] || [ "$MODE" = apply ] || refuse "--lv is only valid with --apply"

[ "$(id -u)" = 0 ] || refuse "must run as root (LVM and $FSTAB)"
[ "$DRY" != "1" ] || [ "$MODE" = plan ] \
    || refuse "KIT_DRY_RUN is set, and this script has no dry run of a change: --plan is its read-only mode; nothing changed"
why=$(transcript_dir_reason)
[ -z "$why" ] || refuse "the transcript cannot be kept: $why — run from a writable directory outside the bundle, or set KIT_EVIDENCE_DIR to one; nothing changed"
kit_init "r770-storage-apply"
vgs "$VG" >/dev/null 2>&1 || refuse "VG $VG not found — discovery says it exists; stop and look at vgs"

scale_layout
case "$MODE" in
    plan)  plan; exit $? ;;
    apply) [ -n "$LV" ] || refuse "--apply needs --lv NAME"; apply_lv "$LV" ;;
    grow)  grow_var ;;
esac
