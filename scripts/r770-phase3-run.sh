#!/usr/bin/env bash
#
# r770-phase3-run.sh — the R770's storage step as one reviewed sequence
# instead of pasted command blocks: r770-storage-apply.sh, in order.
#
# Runs ON the R770, as root, from the bundle's kit/scripts/ on the transfer
# media, before r770-install.sh. r770-storage-apply.sh must sit beside it.
# Keep the transcript it writes: it is the record of what was done. It lands
# under ./r770-evidence (KIT_EVIDENCE_DIR moves it), and both modes REFUSE to
# run when that directory cannot be written or lies inside the bundle: start
# it from a writable directory outside the media. KIT_DRY_RUN is refused by
# apply.
#
#   check              read-only: identity, storage-script hash, the virtual
#                      disk's discard support, fstab's last byte, and the
#                      storage plan
#   apply [--fstrim]   grow /var, create every volume (lv_pcap last), enable
#                      fstrim.timer only with --fstrim, then post-checks.
#                      Stops at the first failure.
#
#   0  done · 1  refused or failed
#
# STORAGE_TEST_SCALE_PCT, when set, reaches r770-storage-apply.sh unchanged
# (see its header: a rehearsal clone only, refused on the R770's volume
# group) and is named at the top of check and apply.
#
# Test overrides: PHASE3_STORAGE, PHASE3_SYS, PHASE3_FSTAB.
set -uo pipefail
# shellcheck source-path=SCRIPTDIR
# shellcheck source=lib/common.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
export LC_ALL=C

HERE=$(cd "$(dirname "$0")" && pwd)
STORAGE="${PHASE3_STORAGE:-$HERE/r770-storage-apply.sh}"
SYS="${PHASE3_SYS:-/sys}"
FSTAB="${PHASE3_FSTAB:-/etc/fstab}"
VG=ubuntu-vg0
LV_ORDER=(lv_docker lv_containerd lv_index lv_staging lv_vms lv_gns3 lv_work lv_backup lv_pcap)
MOUNTS=(/var /var/lib/docker /var/lib/containerd /data/index /data/staging /srv/vms /srv/gns3 /srv/work /srv/backup /data/pcap)

usage()  { usage_from_header 3; exit 0; }
refuse() { printf 'REFUSE  %s\n' "$*"; exit 1; }
step()   { printf '\n== %s\n' "$*"; }
show()   { printf '$ %s\n' "$*"; "$@"; }

scaled() {
    [ -n "${STORAGE_TEST_SCALE_PCT+set}" ] || return 0
    step "scaled layout"
    echo "STORAGE_TEST_SCALE_PCT=${STORAGE_TEST_SCALE_PCT} — a rehearsal layout, NOT the R770's; the storage script judges the value"
}

check() {
    local pv vd f
    scaled
    step "identity"
    show hostname
    printf 'product_serial=%s\n' "$(cat "$SYS/class/dmi/id/product_serial")"
    step "storage script"
    show sha256sum "$STORAGE"
    step "PV of $VG"
    pv=$(pvs --noheadings -o pv_name,vg_name | awk -v vg="$VG" '$2 == vg {print $1}')
    [ -n "$pv" ] || { echo "no PV found for $VG — stop"; return 1; }
    vd=$(lsblk -no PKNAME "$pv" | head -1)
    vd=${vd:-$(basename "$pv")}      # a whole-disk PV has no parent
    echo "PV=$pv VD=/dev/$vd"
    step "discard"
    show lsblk -D "/dev/$vd"
    for f in discard_granularity discard_max_bytes discard_max_hw_bytes; do
        printf '%s=%s\n' "$f" "$(cat "$SYS/block/$vd/queue/$f")"
    done
    step "fstab last byte (must be \\n)"
    tail -c1 "$FSTAB" | od -c | head -1
    step "storage plan"
    show bash "$STORAGE" --plan
}

apply() {
    local fstrim=$1 lv
    scaled
    step "grow /var"
    show bash "$STORAGE" --grow-var || return 1
    for lv in "${LV_ORDER[@]}"; do
        step "apply $lv"
        show bash "$STORAGE" --apply --lv "$lv" || return 1
    done
    step "fstrim.timer"
    if [ "$fstrim" = 1 ]; then
        show systemctl enable --now fstrim.timer || return 1
    else
        echo "left disabled — the VD does not advertise discard"
    fi
    step "post-checks"
    show bash "$STORAGE" --plan || return 1
    show findmnt --verify || return 1
    show df -h "${MOUNTS[@]}"
}

case "${1:-}" in -h|--help) usage ;; esac
[ "$(id -u)" = 0 ] || refuse "must run as root"
[ "$DRY" != "1" ] || [ "${1:-}" != apply ] \
    || refuse "KIT_DRY_RUN is set, and apply has no dry run: check is the read-only mode; nothing changed"
case "${1:-}" in check|apply)
    why=$(transcript_dir_reason)
    [ -z "$why" ] || refuse "the transcript cannot be kept: $why — run from a writable directory outside the bundle, or set KIT_EVIDENCE_DIR to one; nothing changed"
    kit_init "r770-phase3-run"
    # One transcript, this one: the storage script's lines arrive through it in order.
    export KIT_NO_TEE=1 ;;
esac
case "${1:-}" in
    check)
        [ $# -eq 1 ] || refuse "check takes no arguments"
        check; exit $? ;;
    apply)
        case "${2:-}" in
            "")       [ $# -eq 1 ] || refuse "unexpected argument"; apply 0 ;;
            --fstrim) [ $# -eq 2 ] || refuse "unexpected argument"; apply 1 ;;
            *)        refuse "unknown argument: $2" ;;
        esac
        exit $? ;;
    *)  refuse "usage: $0 check | apply [--fstrim]" ;;
esac
