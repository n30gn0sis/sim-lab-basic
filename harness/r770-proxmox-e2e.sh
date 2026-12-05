#!/usr/bin/env bash
#
# r770-proxmox-e2e.sh — the lab, end to end, on a throwaway Proxmox VM: full-
# clone a prepared Ubuntu 24.04 cloud-init template, install the bundle on it
# with the kit's own installer, prove it, then destroy the clone. Runs on the
# OPERATOR'S machine; every change to the hypervisor is one `qm` command sent
# over ssh, the channel harness/r770-staging-vm.sh uses. No API token.
# Every subcommand also takes --pve-user U --identity KEY (shown once here).
#
#   r770-proxmox-e2e.sh provision --pve H --node N --template-vmid T --vmid V
#                       --storage S --bridge B --guest-ip CIDR --guest-user U
#                       --sshkeys PVE-PATH --media-size GB --nameserver IP
#                       --searchdomain NAME [--guest-gw IP]
#                       [--boot-wait SECONDS]                      (GATED: clone)
#   r770-proxmox-e2e.sh storage   --pve H --vmid V --guest-ip CIDR --guest-user U
#                       --bundle DIR [--storage-scale PCT]
#   r770-proxmox-e2e.sh deploy    --pve H --vmid V --guest-ip CIDR --guest-user U
#                       --bundle DIR --install-conf FILE --media-mnt PATH
#                       [--mem-every SECS] [--mem-timeout SECS]
#                       [--mem-floor MIB] [--abort-silent N]
#   r770-proxmox-e2e.sh verify    --pve H --vmid V --guest-ip CIDR --guest-user U
#                       [--mgmt-peer IP]
#   r770-proxmox-e2e.sh capture   --pve H --vmid V --guest-ip CIDR --guest-user U
#                       --capture-feed BR:IF:CIDR[:CIDR2] [--capture-feed ...]
#                       [--capture-count N] [--capture-pps N]
#                       [--capture-wait SECS] [--reboot-wait SECS]
#   r770-proxmox-e2e.sh teardown  --pve H --vmid V                  (GATED: destroy)
#   r770-proxmox-e2e.sh all       every flag above; teardown is ALWAYS attempted
#
#   --pve H            the hypervisor's address or DNS name (key login; never a
#                      password). Not an alias from ~/.ssh/config: that file
#                      is never read, and never written
#   --pve-user U       the account on H (root for qm, or one allowed to run it)
#   --identity KEY     the dedicated key's PRIVATE half on THIS machine, an
#                      absolute path; used for H and for the guest (whose
#                      public half --sshkeys names). Only its path is written
#                      anywhere
#   --node N           the node name `hostname` prints there; checked, so a
#                      cluster member reached by mistake is refused
#   --template-vmid T  the prepared template (must carry `template: 1` and a
#                      cloud-init drive); it is read, never changed
#   --vmid V           the clone's id; refused if the cluster already has it
#   --storage S        where the full clone and its media disk are written
#   --bridge B         net0's bridge; must have no physical port (host-only)
#   --guest-ip CIDR    the clone's static address on B, set by cloud-init
#   --guest-gw IP      optional, and wrong for an air-gapped run: no gateway
#                      means no default route
#   --nameserver IP    the clone's resolver, set by cloud-init. Required: left
#                      unset, Proxmox copies the HOST's resolv.conf into the
#                      clone, a LAN resolver it cannot reach, and every lookup
#                      stalls. Must be on --guest-ip's subnet (the bridge's
#                      host address is the usual choice) or loopback; off it
#                      only with --guest-gw, which gives it a route
#   --searchdomain D   the clone's DNS search domain (e.g. lab). Required for
#                      the same reason: left unset, the host's is copied
#   --guest-user U     cloud-init's user; key login, passwordless sudo
#   --sshkeys PATH     a public key file ON THE PROXMOX HOST, for that user
#   --media-size GB    the media disk added to the clone (the stand-in USB)
#   --bundle DIR       the bundle on this machine, pushed onto the media disk
#   --install-conf F   install.conf for the TEMPLATE's hardware: CAPTURE_IFS,
#                      LAB_BRIDGE, MGMT_IF, MGMT_CIDR (from `r770-install.sh
#                      discover` on one clone); BUNDLE, MEDIA and DEVICE must
#                      be empty: this script fills them from what it discovers
#   --media-mnt PATH   where the media is mounted in the guest
#   --mgmt-peer IP     passed to r770-validate.sh's mgmt reachability check
#   --boot-wait SECS   how long provision waits for ssh (default 600)
#   --mem-every SECS   how often deploy samples the guest's memory while the
#                      installer runs (default 60). Recording only
#   --mem-timeout SECS how long one sample may take before THIS machine ends
#                      it and logs it unanswered (default 45). Recording only.
#                      Needs timeout (coreutils) here: deploy and all refuse
#                      to start without it
#   --mem-floor MIB    abort the installer when a sample shows less available
#                      memory than this. No default: without it nothing is
#                      aborted on a number, whatever the samples say
#   --abort-silent N   abort the installer when the guest leaves N samples in
#                      a row unanswered: ended by --mem-timeout or refused
#                      by ssh. At most N x (--mem-every + --mem-timeout)
#                      seconds of silence. No default either
#   --installer-env NAME=VALUE
#                      add NAME=VALUE to the environment the guest's installer
#                      (plan and run) is started with. Only MALCOLM_OS_MEM_G
#                      (OpenSearch heap, whole GiB) and MALCOLM_LS_MEM_M
#                      (Logstash heap, whole MiB) are accepted, each at most
#                      once; give the option once per name. A test-host aid,
#                      for a clone too small for the heaps the kit computes.
#                      A pass with capped heaps
#                      does not prove the R770's own heap sizing.
#                      Without it the installer's environment is unchanged
#                      and the kit sizes the heaps itself
#   --storage-scale PCT
#                      storage: pass STORAGE_TEST_SCALE_PCT=PCT (a whole
#                      number, 1 to 99) to the storage scripts, so the R770's
#                      layout fits the clone's small volume group. A test-host
#                      aid: the sizes are then not the R770's. Without it the
#                      scripts run unscaled and refuse a volume group too
#                      small for the layout
#   --pool-limit PCT   provision, deploy, all: refuse to go on when the
#                      storage's use on the Proxmox host (the % column of
#                      `pvesm status`) is over PCT, a whole number from 1 to
#                      99. Judged before the clone and again before the
#                      bundle is pushed, the two steps that fill a thin pool.
#                      No default: without it the pool's use is not judged.
#                      A figure that cannot be read is a refusal, not a pass.
#                      deploy takes the storage from --storage, or from the
#                      run marker provision wrote
#   --capture-feed BR:IF:CIDR[:CIDR2]
#                      capture, all: one capture stand-in. BR is its host-only
#                      capture bridge on the Proxmox host (made by
#                      r770-proxmox-prep.sh capture-bridge), IF the guest NIC
#                      on it (one of install.conf's CAPTURE_IFS), CIDR the
#                      IPv4 range its marked packets carry. With CIDR2 the
#                      guest is rebooted after the first proof and a second
#                      send, in CIDR2, must be captured with nobody touching
#                      the guest. Give the option once per capture NIC; all
#                      runs capture after verify exactly when it is given
#   --capture-count N  packets sent per feed and per send (default 60000)
#   --capture-pps N    packets a second (default 1000)
#   --capture-wait SECS
#                      how long capture waits for the ranges to show in
#                      Malcolm before it FAILs (default: the guest's PCAP
#                      rotation period plus 180: Arkime indexes a PCAP file
#                      only once it closes)
#   --reboot-wait SECS how long capture waits for the rebooted guest to
#                      answer ssh again (default 900)
#   --mgmt-ping        deploy, all: ping the guest's management address from
#                      the Proxmox host once a second for as long as the
#                      installer runs, and FAIL deploy when a reply is
#                      missing. capture always does this
#   --yes / --non-interactive / --dry-run   as everywhere in the kit
#
#   0  done · 2  done with warnings · 1  refused or failed
#
# Storage: the R770 gets its volumes from scripts/r770-phase3-run.sh, run
# before the installer. `storage` rehearses that on a clone whose template was
# built with `r770-proxmox-prep.sh template --layout r770` (the volume group
# ubuntu-vg0 and nothing of the lab's in it): it pushes the two storage
# scripts and their library FROM THE BUNDLE's kit/scripts/, the copies the
# R770 will run, into /var/tmp/r770-e2e-storage on the clone, runs `check`,
# then `apply` only when check refused nothing, and proves each of the nine
# mount points with findmnt. Both transcripts are kept in r770-evidence/ on
# THIS machine. A clone whose volume group already holds any of the nine
# volumes is refused with nothing pushed. `all` runs storage between
# provision and deploy exactly when the template's cicustom line names the
# r770 layout's vendor file, and never otherwise.
#
# Ownership: provision writes a run id to a marker file in the evidence
# directory BEFORE it clones, and `qm clone` itself stamps the description
# r770-e2e-run=<id> as it creates the VM (the tag r770-e2e follows, informative).
# deploy, verify and teardown refuse a VM whose description is not exactly the
# marker's run id: a VM this script did not create is never deployed to and
# never destroyed, whatever --vmid says. `all` tears down only the clone its
# OWN run id names, never an earlier run's leftover: that takes an explicit,
# gated `teardown`. Volumes no config references are reported, never deleted.
# The media disk is found in the guest by the serial provision gave it.
# Evidence from the guest is pulled back before anything is destroyed.
#
# Guest memory: while the installer runs, deploy asks the guest once per
# --mem-every for free -m, the processes with the largest RSS, docker stats
# and the kernel's out-of-memory lines, in one short ssh, and appends each
# answer (or NO ANSWER) and how long it took to
# r770-evidence/r770-proxmox-e2e-<vmid>-memory-<ts>.log on THIS machine: a
# guest that stops answering cannot take its own record with it. A sample is
# ended here after --mem-timeout seconds, so a guest whose sshd still answers
# while its commands crawl is counted unanswered too; what it had already
# sent is kept (INCOMPLETE) and the floor is judged on it. The first sample is
# taken as the installer starts, so Malcolm's start is always inside the
# record. The two abort triggers are the operator's and have no default. An
# abort TERMs the installer's session in the guest (best effort: a silent
# guest may not take it), ends the installer's ssh on this machine, FAILs
# deploy and still pulls the evidence. `all` then still runs verify, on the
# partial install, whenever ITS OWN deploy had started the installer, and
# always tears down.
# The clone's memory size is not set here: it is the template's, given to
# harness/r770-proxmox-prep.sh template --memory MIB.
#
# Capture: `capture` proves the capture ports of an installed clone from the
# outside. In order: (1) the management port is offered to the kit's capture
# step under --dry-run and must be refused; (2) the management path is
# compared with the baseline deploy recorded before the installer ran
# (address, link state, its routes, netplan's hash) and pinged from the
# Proxmox host once a second, where no reply may be missing; (3) each feed's
# bridge must be host-only with ageing time 0 and hold this clone's tap; (4)
# harness/lib/marker-send.py, piped to python3 ON THE PROXMOX HOST, puts
# --capture-count marked packets onto each bridge, and the guest NIC's
# receive counter must rise by all but 0.5 % of them (the tap's tx_dropped on
# the host is recorded beside it: a full ring shows only there); (5) the
# clone's r770-validate.sh must find every range in Malcolm, in Arkime's
# sessions and in Zeek's, within --capture-wait, while a few packets in
# 198.18.0.0/24 a minute keep each link from going silent (Malcolm closes a
# PCAP file only when a packet arrives after its rotation time); (6) with a CIDR2, the guest
# is rebooted and, untouched, must show the capture ports prepared, GNS3
# active, the management path unchanged, and a second send captured. Sockets'
# own drop counters inside Malcolm's containers are not read.
#
# ssh: every run writes its own ssh config, r770-evidence/r770-proxmox-e2e-
# <pve>-<vmid>.ssh_config, from the arguments alone, and every ssh call goes
# through it with -F, so the operator's ~/.ssh/config is neither read nor
# changed. It holds two hosts: the alias r770-e2e-pve (--pve, --pve-user,
# --identity; its host key checked against the operator's known_hosts, never
# accepted blind), and the guest's address, reached only by ProxyJump through
# that alias (the host-only bridge has no route) and checked against the
# clone's own known_hosts. It names the key file and holds no secret; teardown
# removes it with the run's marker. Written mode 0600 by harness/lib/ssh-config.sh,
# shared with r770-staging-vm.sh; an evidence directory whose path holds anything
# but [A-Za-z0-9._/-] is refused (ProxyJump passes -F to a shell unquoted).
set -uo pipefail
# shellcheck source-path=SCRIPTDIR
# shellcheck source=../scripts/lib/common.sh
. "$(dirname "${BASH_SOURCE[0]}")/../scripts/lib/common.sh"
# shellcheck source-path=SCRIPTDIR
# shellcheck source=lib/ssh-config.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/ssh-config.sh"

PVE=""; PVE_USER=""; IDENTITY=""; NODE=""; TEMPLATE=""; VMID=""; STORAGE=""; BRIDGE=""; GUEST_IP=""; GUEST_GW=""
NAMESERVER=""; SEARCHDOMAIN=""
GUEST_USER=""; SSHKEYS=""; MEDIA_SIZE=""; BUNDLE=""; INSTALL_CONF=""; MEDIA_MNT=""
MGMT_PEER=""; BOOT_WAIT=600; RUN_ID=""; GUEST=""
MEM_EVERY=60                    # seconds between memory samples: recording only
MEM_TIMEOUT=45                  # seconds one sample may take before it is ended here: recording only
# The two abort triggers are the operator's: empty means that trigger is off.
MEM_FLOOR=""
ABORT_SILENT=""
TAG="r770-e2e"
MEDIA_SERIAL="r770e2emedia"     # the media disk's serial: how the guest finds it
MEDIA_SLOT="scsi9"              # the clone's media disk slot; refused if the template uses it
MEDIA_LABEL="R770E2E"
PVE_ALIAS="r770-e2e-pve"       # the hypervisor's Host in the per-run ssh config
GUEST_EVIDENCE="/var/tmp/r770-e2e-evidence"
VERIFY_OUT="/var/tmp/r770-e2e-verify"        # r770-validate.sh --out, as agreed for #2
GUEST_CONF="/etc/lab/install.conf"
CAPTURE_OUT="/var/tmp/r770-e2e-capture"      # r770-validate.sh --out for the capture phase
CAPTURE_FEEDS=()                # --capture-feed, as given
CAP_COUNT=60000; CAP_PPS=1000; CAP_WAIT=""; REBOOT_WAIT=900; MGMT_PING=0
SENDER="$(dirname "${BASH_SOURCE[0]}")/lib/marker-send.py"
PING_PID=""
READY_FEEDS=()
NUDGE_CIDR="198.18.0.0/24"     # RFC 2544's range: the packets that only keep a quiet capture link's PCAP rotating
POOL_LIMIT=""                   # --pool-limit: empty means the storage's use is never judged
STORAGE_SCALE=""                # --storage-scale: empty means the storage scripts run unscaled
STORAGE_DIR="/var/tmp/r770-e2e-storage"      # where the bundle's storage scripts land in the guest
STORAGE_VG="ubuntu-vg0"
STORAGE_LVS="lv_containerd lv_docker lv_pcap lv_index lv_staging lv_vms lv_gns3 lv_work lv_backup"
# the import preflight's list (scripts/r770-import-bundle.sh LVS) plus the image store's volume; a test keeps them in step
STORAGE_MOUNTS=(/var/lib/containerd /var/lib/docker /data/pcap /data/index /data/staging /srv/vms /srv/gns3 /srv/work /srv/backup)
R770_SNIPPET="r770-e2e-vendor-r770.yaml"     # r770-proxmox-prep.sh's vendor file for --layout r770
INSTALLER_ENV_ARGS=()           # --installer-env, as given; checked by installer_env_check
INSTALLER_ENV=("KIT_EVIDENCE_DIR=$GUEST_EVIDENCE")   # what the guest's installer is started with
PLANNED=0                       # all --dry-run: the VM is never created, so nothing of it is read
STATE_DIR="${KIT_EVIDENCE_DIR:-$PWD/r770-evidence}"
usage() { usage_from_header 3; exit 0; }

need_arg() { [ -n "$2" ] || die "$SUB needs $1"; }
valid() {  # valid <flag> <value> <regex> — die when a given value is not of the expected shape
    [ -z "$2" ] && return 0
    [[ "$2" =~ $3 ]] || die "$1 '$2' is not acceptable (expected $3)"
}
valid_ipv4() {  # valid_ipv4 <flag> <a.b.c.d[/n]> — octets 0-255, prefix 1-32
    local v=$2 o
    [ -z "$v" ] && return 0
    for o in $(printf '%s' "${v%/*}" | tr . ' '); do
        [ "$((10#$o))" -le 255 ] || die "$1 '$v' is not acceptable (each octet must be 0-255)"
    done
    case "$v" in */*) { [ "$((10#${v#*/}))" -ge 1 ] && [ "$((10#${v#*/}))" -le 32 ]; } \
        || die "$1 '$v' is not acceptable (the prefix must be 1-32)" ;; esac
}

SSHCFG=""                       # this run's ssh config: every ssh below goes through it
pve()     { ssh -F "$SSHCFG" "$PVE_ALIAS" "$@"; }          # reads
pve_run() { run ssh -F "$SSHCFG" "$PVE_ALIAS" "$@"; }      # changes; honours --dry-run
known_hosts() { printf '%s/r770-proxmox-e2e-%s-%s.known_hosts' "$STATE_DIR" "$PVE" "$VMID"; }
ssh_config() { printf '%s/r770-proxmox-e2e-%s-%s.ssh_config' "$STATE_DIR" "$PVE" "$VMID"; }
# The guest: a fresh clone has a fresh host key on a reused address, so each
# clone gets its own known_hosts file (in the ssh config), never the operator's.
guest_init() { GUEST="${GUEST_USER}@${GUEST_IP%/*}"; }
guest()     { ssh -F "$SSHCFG" "$GUEST" "$@"; }
guest_run() { run ssh -F "$SSHCFG" "$GUEST" "$@"; }
# guest_quick — a guest call with an overall time limit on THIS machine (the
# memory sampler and the stop it sends on an abort). The ssh options bound a
# dead connection; timeout bounds a guest whose sshd answers while the
# command itself never returns. Exit 124 or 137: ended here.
guest_quick() {
    timeout --foreground -k 5 "$MEM_TIMEOUT" \
        ssh -F "$SSHCFG" -o ConnectTimeout=15 -o ServerAliveInterval=5 -o ServerAliveCountMax=3 "$GUEST" "$@"
}
td_hint() { printf 'teardown --pve %s --pve-user %s --identity %s --vmid %s' "$PVE" "$PVE_USER" "$IDENTITY" "$VMID"; }
# write_ssh_config — this run's ssh config, rewritten from the arguments every
# run (a file left on disk is never trusted). Written under --dry-run too: the
# dry run still reads the hypervisor, and the file changes nothing anywhere.
write_ssh_config() {
    SSHCFG=$(ssh_config)
    if [ -n "$GUEST_IP" ]; then
        ssh_config_write "$SSHCFG" r770-proxmox-e2e.sh "$PVE_ALIAS" "$PVE" "$PVE_USER" "$IDENTITY" "${GUEST_IP%/*}" "$(known_hosts)"
    else
        ssh_config_write "$SSHCFG" r770-proxmox-e2e.sh "$PVE_ALIAS" "$PVE" "$PVE_USER" "$IDENTITY"
    fi
}
marker() { printf '%s/r770-proxmox-e2e-%s-%s.run' "$STATE_DIR" "$PVE" "$VMID"; }
# installing — written as the installer starts: from then on a failed deploy
# has left a PARTIAL install, which `all` still verifies before tearing down
installing() { printf '%s.installing' "$(marker)"; }

# ── ownership ───────────────────────────────────────────────────────────────
# owned — 0 when VM $VMID is the one this machine's provision created: the
# marker holds a run id, and the VM's live description is exactly
# r770-e2e-run=<that id> — set by `qm clone` itself, in the same command that
# creates the VM, so no clone can exist without it. The tag, set afterwards
# by `qm set`, is informative only: a clone whose `qm set` failed is still
# ours to remove. A template is never ours. Dies naming what is missing.
RUN_ID_RE='^[0-9]{14}-[0-9]+$'
owned() {
    local m id cfg
    if [ "$PLANNED" = "1" ]; then note "dry-run of all: VM $VMID is not created, so its ownership is not read"; return 0; fi
    m=$(marker)
    [ -s "$m" ] || die "no run marker for VM $VMID on $PVE ($m) — this machine did not provision it; refusing to touch it"
    id=$(head -1 "$m")
    [[ "$id" =~ $RUN_ID_RE ]] || die "the run marker $m does not hold a run id — refusing to touch VM $VMID"
    cfg=$(pve qm config "$VMID" --current 2>/dev/null) || cfg=""
    [ -n "$cfg" ] || die "cannot read VM $VMID's config on $PVE — does it still exist? (marker: $m)"
    printf '%s\n' "$cfg" | grep -q '^template: 1' && die "VM $VMID is a template — refusing to touch it"
    # Proxmox may print the '=' of a description percent-encoded
    printf '%s\n' "$cfg" | grep -qE "^description: r770-e2e-run(=|%3D)${id}\$" \
        || die "VM $VMID's description is not exactly r770-e2e-run=$id (this machine's run id) — refusing to touch it"
    if printf '%s\n' "$cfg" | grep -qE "^tags:(.*[ ;,])?${TAG}([ ;,]|$)"; then
        pass "VM $VMID is this run's clone (run id $id, tag $TAG)"
    else
        warn "VM $VMID is this run's clone (run id $id) but lacks the tag $TAG — its qm set did not complete"
    fi
}

# bridge_phys <bridge> — on the hypervisor: print the bridge's physical ports
# (a port with a sysfs device link, or one whose VLAN/bond lowers have one),
# NOBRIDGE when the bridge does not exist. Same rule as bridge_physical_ports().
bridge_phys() {
    pve bash -s -- "$1" <<'EOF'
br=$1; sys=/sys/class/net
[ -d "$sys/$br/bridge" ] || { echo NOBRIDGE; exit 0; }
phys() { local n=$1 d=${2:-0} l; [ "$d" -le 8 ] || return 1; [ -e "$sys/$n/device" ] && return 0
         for l in "$sys/$n"/lower_*; do [ -e "$l" ] || continue; phys "${l##*/lower_}" $((d + 1)) && return 0; done; return 1; }
for p in "$sys/$br"/brif/*; do [ -e "$p" ] || continue; phys "${p##*/}" && echo "${p##*/}"; done
exit 0
EOF
}
check_bridge() {  # check_bridge <bridge> <what> — FAIL unless host-only
    local out
    out=$(bridge_phys "$1") || { fail "$2: could not inspect bridge $1 on $PVE"; return 1; }
    if [ "$out" = "NOBRIDGE" ]; then fail "$2: bridge $1 does not exist on $PVE"; return 1; fi
    if [ -n "$out" ]; then fail "$2: bridge $1 has physical port(s) $(printf '%s' "$out" | tr '\n' ' ')— not host-only, the clone would not be air-gapped"; return 1; fi
    pass "$2: bridge $1 has no physical port (host-only)"
}
# bridge_isolation <bridge> — on the hypervisor: "<forwarding> <disable_ipv6>", the
# second "none" when the host has no IPv6 at all. Read on every run: the kernel resets
# a bridge's forwarding whenever net.ipv4.ip_forward changes (a daemon starting, say),
# so what r770-proxmox-prep.sh proved at ifup may not hold today.
bridge_isolation() {
    pve bash -s -- isolation "$1" <<'EOF'
br=$2
v4=$(cat "/proc/sys/net/ipv4/conf/$br/forwarding" 2>/dev/null) || v4="?"
f6=/proc/sys/net/ipv6/conf/$br/disable_ipv6
if [ -e "$f6" ]; then v6=$(cat "$f6" 2>/dev/null) || v6="?"; else v6=none; fi
echo "${v4:-?} ${v6:-?}"
EOF
}
check_isolation() {  # check_isolation <bridge> <what> — FAIL unless the bridge forwards nothing off the host
    local out v4 v6
    out=$(bridge_isolation "$1") || { fail "$2: could not read bridge $1's forwarding on $PVE"; return 1; }
    read -r v4 v6 <<< "$out"
    case "$v4" in
        0) ;;
        1) fail "$2: bridge $1 forwards IPv4 on $PVE (net.ipv4.conf.$1.forwarding=1) — a clone could be routed off the host; rerun r770-proxmox-prep.sh bridge on $NODE (or sysctl -w net/ipv4/conf/$1/forwarding=0 there)"; return 1 ;;
        *) fail "$2: cannot read net.ipv4.conf.$1.forwarding on $PVE — the clone's isolation is not proven"; return 1 ;;
    esac
    case "$v6" in
        1|none) ;;
        *) fail "$2: bridge $1 has IPv6 on (net.ipv6.conf.$1.disable_ipv6=$v6) — a clone could be routed off the host over IPv6; rerun r770-proxmox-prep.sh bridge on $NODE (or sysctl -w net/ipv6/conf/$1/disable_ipv6=1 there)"; return 1 ;;
    esac
    pass "$2: bridge $1 does not forward (IPv4 forwarding 0, IPv6 ${v6/1/off})"
}

# ── provision ───────────────────────────────────────────────────────────────
TPL_CFG=""
pv_current() {
    printf 'template %s on %s:\n' "$TEMPLATE" "$NODE"
    printf '%s\n' "$TPL_CFG" | grep -E '^(name|template|memory|cores|scsihw|net[0-9]+|(scsi|virtio|sata|ide)[0-9]+):' | sed 's/^/  /'
    printf 'VMID %s: free on the cluster\n' "$VMID"
}
ipconfig() { printf 'ip=%s%s' "$GUEST_IP" "${GUEST_GW:+,gw=$GUEST_GW}"; }
ip2int() {  # ip2int <a.b.c.d> — the address as one 32-bit integer
    local a b c d
    IFS=. read -r a b c d <<< "$1"
    echo $(( (10#$a << 24) + (10#$b << 16) + (10#$c << 8) + 10#$d ))
}
in_cidr() {  # in_cidr <a.b.c.d/n> <a.b.c.d> — true when the address lies inside the CIDR
    local p=$((10#${1#*/})) m
    m=$(( (0xFFFFFFFF << (32 - p)) & 0xFFFFFFFF ))
    [ $(( $(ip2int "${1%/*}") & m )) -eq $(( $(ip2int "$2") & m )) ]
}
pv_proposed() {
    echo "qm clone $TEMPLATE $VMID --full 1 --name r770-e2e-$VMID --description r770-e2e-run=$RUN_ID --storage $STORAGE"
    echo "qm set $VMID --tags $TAG --net0 virtio,bridge=$BRIDGE --ipconfig0 $(ipconfig) --nameserver $NAMESERVER --searchdomain $SEARCHDOMAIN --ciuser $GUEST_USER --sshkeys $SSHKEYS --$MEDIA_SLOT $STORAGE:$MEDIA_SIZE,serial=$MEDIA_SERIAL"
    echo "qm start $VMID   (after every NIC's bridge is proven host-only)"
}
# pool_guard <storage> <what-comes-next> — the operator's limit on the
# storage's use, read on the hypervisor. Says nothing without --pool-limit.
pool_guard() {
    [ -n "$POOL_LIMIT" ] || return 0
    local used
    used=$(pve pvesm status --storage "$1" 2>/dev/null | awk -v s="$1" 'NR > 1 && $1 == s { print $NF }')
    used=${used%\%}
    [[ "$used" =~ ^[0-9]+(\.[0-9]+)?$ ]] \
        || die "--pool-limit $POOL_LIMIT was given, but the use of storage $1 could not be read on $PVE (pvesm status --storage $1) — refusing to $2 without the figure"
    if awk -v u="$used" -v l="$POOL_LIMIT" 'BEGIN { exit !(u > l) }'; then
        die "storage $1 is ${used}% used, over --pool-limit ${POOL_LIMIT}% — refusing to $2; free space on it, or raise the limit if that is your decision"
    fi
    pass "storage $1 is ${used}% used (--pool-limit ${POOL_LIMIT}%)"
}
cmd_provision() {
    local host out vols nets b ci_rc deadline
    banner "provision — full clone of template $TEMPLATE as VM $VMID"
    host=$(pve hostname 2>/dev/null) || die "cannot reach $PVE over ssh (key login, BatchMode)"
    [ "$host" = "$NODE" ] || die "$PVE is node '$host', not '$NODE' — refusing to act on a node you did not name"
    pass "$PVE is node $NODE"
    TPL_CFG=$(pve qm config "$TEMPLATE" 2>/dev/null) || TPL_CFG=""
    [ -n "$TPL_CFG" ] || die "cannot read template $TEMPLATE on $NODE — does it exist? (qm list)"
    printf '%s\n' "$TPL_CFG" | grep -q '^template: 1' || die "VM $TEMPLATE is not a template (no 'template: 1') — a full clone is only taken from a template"
    printf '%s\n' "$TPL_CFG" | grep -q 'cloudinit' || die "template $TEMPLATE has no cloud-init drive — the clone's user, key and address could not be set"
    printf '%s\n' "$TPL_CFG" | grep -q "^${MEDIA_SLOT}:" && die "template $TEMPLATE already uses $MEDIA_SLOT, the slot the media disk takes"
    pass "template $TEMPLATE: template, cloud-init drive, $MEDIA_SLOT free"
    out=$(pve pvesh get /cluster/nextid --vmid "$VMID" 2>&1) || true
    [ "$(printf '%s' "$out" | tr -d '"[:space:]')" = "$VMID" ] \
        || die "VMID $VMID is not free on the cluster — refusing to clone over it (pvesh said: $(printf '%s' "$out" | head -1))"
    pass "VMID $VMID is free on the cluster"
    pve pvesm status --storage "$STORAGE" >/dev/null 2>&1 || die "storage '$STORAGE' is not active on $NODE (pvesm status)"
    pass "storage $STORAGE is active"
    pool_guard "$STORAGE" "clone onto it"
    vols=$(pve pvesm list "$STORAGE" --vmid "$VMID" 2>&1)         || die "cannot list storage $STORAGE's volumes on $PVE (pvesm list failed: $(printf '%s' "$vols" | head -1)) — refusing to clone without knowing what VMID $VMID already owns there"
    out=$(printf '%s
' "$vols" | awk 'NR > 1 && NF { print $1 }')
    [ -z "$out" ] || die "storage $STORAGE already holds volume(s) of VMID $VMID ($(printf '%s' "$out" | tr '\n' ' ')) — not this run's; refusing to clone beside them"
    pass "storage $STORAGE holds no volume of VMID $VMID"
    pve test -r "$SSHKEYS" || die "$SSHKEYS is not a readable file on $PVE — --sshkeys is a path on the Proxmox host"
    pass "public key file $SSHKEYS is readable on $PVE"
    check_bridge "$BRIDGE" "--bridge" || footer "provision"
    check_isolation "$BRIDGE" "--bridge" || footer "provision"

    # all passes its own RUN_ID down, so it can tell its clone from an earlier run's
    [ -n "$RUN_ID" ] || RUN_ID="$(date +%Y%m%d%H%M%S)-$RANDOM$RANDOM"
    gate "full clone of template $TEMPLATE as VM $VMID" pv_current pv_proposed \
        "r770-proxmox-e2e.sh $(td_hint) — stops and destroys only this clone and its disks (run id $RUN_ID); template $TEMPLATE is never changed"
    if [ "$DRY" != "1" ]; then
        mkdir -p "$STATE_DIR"
        # BEFORE the clone: `qm clone` stamps the run id into the description as
        # it creates the VM, so whatever is left after a failure or a Ctrl-C is
        # still recognisably ours. Line 2: the storage, for teardown's leftover check.
        printf '%s\n%s\n' "$RUN_ID" "$STORAGE" > "$(marker)"
        rm -f "$(known_hosts)"                  # a new clone has a new host key on the same address
        rm -f "$(installing)"                   # and no installer has run on it
    fi
    pve_run qm clone "$TEMPLATE" "$VMID" --full 1 --name "r770-e2e-$VMID" \
        --description "r770-e2e-run=$RUN_ID" --storage "$STORAGE" \
        || die "qm clone failed — read the line above; if a VM $VMID was left, run: $(td_hint)"
    pve_run qm set "$VMID" --tags "$TAG" --net0 "virtio,bridge=$BRIDGE" --ipconfig0 "$(ipconfig)" \
        --nameserver "$NAMESERVER" --searchdomain "$SEARCHDOMAIN" \
        --ciuser "$GUEST_USER" --sshkeys "$SSHKEYS" "--$MEDIA_SLOT" "$STORAGE:$MEDIA_SIZE,serial=$MEDIA_SERIAL" \
        || die "qm set failed — VM $VMID is left stopped; remove it with: $(td_hint) (its run id is in its description)"
    if [ "$DRY" = "1" ]; then
        pve_run qm start "$VMID"
        note "DRY-RUN: every NIC's bridge would be proven host-only before the start, then ssh awaited for ${BOOT_WAIT}s and cloud-init's end"
        footer "provision"
    fi
    pass "VM $VMID cloned and configured"

    nets=$(pve qm config "$VMID" --current | sed -nE 's/^net[0-9]+:.*bridge=([^,]+).*/\1/p' | sort -u)
    [ -n "$nets" ] || { fail "could not read VM $VMID's NICs — not starting it"; footer "provision"; }
    for b in $nets; do
        [[ "$b" =~ ^[A-Za-z][A-Za-z0-9_.-]{0,14}$ ]] || { fail "VM $VMID has a bridge name '$b' this script will not send through a shell"; continue; }
        check_bridge "$b" "VM $VMID NIC" && check_isolation "$b" "VM $VMID NIC"
    done
    [ "$FAILED" -eq 0 ] || { note "VM $VMID is NOT started; remove it with teardown"; footer "provision"; }

    pve_run qm start "$VMID" || die "qm start failed — run teardown"
    pass "VM $VMID started"
    guest_init
    deadline=$((SECONDS + BOOT_WAIT))
    until guest true 2>/dev/null; do
        if [ "$SECONDS" -ge "$deadline" ]; then fail "guest $GUEST did not answer ssh within ${BOOT_WAIT}s"; footer "provision"; fi
        sleep 5
    done
    pass "guest answers on $GUEST"
    ci_rc=0; guest cloud-init status --wait >/dev/null 2>&1 || ci_rc=$?
    case "$ci_rc" in
        0) pass "cloud-init finished" ;;
        2) warn "cloud-init finished with recoverable errors — read 'cloud-init status --long' in the guest" ;;
        *) fail "cloud-init did not finish cleanly (exit $ci_rc)" ;;
    esac
    footer "provision"
}

# ── storage ─────────────────────────────────────────────────────────────────
# storage_step <check|apply> — run the pushed r770-phase3-run.sh in the guest,
# its transcript kept on this machine; returns the script's own exit code.
STORAGE_ENV=()
storage_step() {
    local log rc
    mkdir -p "$STATE_DIR"
    log="$STATE_DIR/r770-proxmox-e2e-$VMID-storage-$1-$(date +%Y%m%d-%H%M%S).log"
    printf '+'; printf ' %q' ssh -F "$SSHCFG" "$GUEST" sudo env "${STORAGE_ENV[@]}" bash "$STORAGE_DIR/r770-phase3-run.sh" "$1"; printf '\n'
    guest sudo env "${STORAGE_ENV[@]}" bash "$STORAGE_DIR/r770-phase3-run.sh" "$1" 2>&1 | tee "$log"
    rc=${PIPESTATUS[0]}
    note "transcript: $log"
    return "$rc"
}
cmd_storage() {
    local b src f have found="" lv m out rc
    banner "storage — the R770's storage step on VM $VMID, with the bundle's own scripts"
    b=$(bundle_dir "$BUNDLE") || exit 1
    src="$b/kit/scripts"
    for f in r770-phase3-run.sh r770-storage-apply.sh lib/common.sh; do
        [ -f "$src/$f" ] || die "bundle $(basename "$b") has no kit/scripts/$f — it was cut from a kit without the storage scripts; cut a new bundle from this kit"
    done
    pass "bundle $(basename "$b") carries the storage scripts (kit/scripts/)"
    STORAGE_ENV=("KIT_EVIDENCE_DIR=$GUEST_EVIDENCE")
    if [ -n "$STORAGE_SCALE" ]; then
        STORAGE_ENV+=("STORAGE_TEST_SCALE_PCT=$STORAGE_SCALE")
        note "the layout is scaled to ${STORAGE_SCALE}% (STORAGE_TEST_SCALE_PCT=$STORAGE_SCALE): a test-host aid, not the R770's sizes"
    else
        note "no --storage-scale: the storage scripts run with the R770's own sizes"
    fi
    owned
    guest_init
    if [ "$DRY" = "1" ]; then
        note "DRY-RUN: read $STORAGE_VG's volumes in the guest; refuse if any of ($STORAGE_LVS) is there"
        note "DRY-RUN: push r770-phase3-run.sh, r770-storage-apply.sh and lib/common.sh from $src to $STORAGE_DIR"
        note "DRY-RUN: sudo env ${STORAGE_ENV[*]} bash $STORAGE_DIR/r770-phase3-run.sh check"
        note "DRY-RUN: sudo env ${STORAGE_ENV[*]} bash $STORAGE_DIR/r770-phase3-run.sh apply   (only when check refused nothing)"
        note "DRY-RUN: findmnt each of: ${STORAGE_MOUNTS[*]}"
        footer "storage"
    fi

    if ! have=$(guest sudo lvs --noheadings -o lv_name "$STORAGE_VG" 2>/dev/null); then
        fail "the guest has no volume group $STORAGE_VG — its template was not built with r770-proxmox-prep.sh template --layout r770, so there is no storage step to rehearse on it"
        footer "storage"
    fi
    for lv in $STORAGE_LVS; do
        printf '%s\n' "$have" | tr -d ' ' | grep -qxF "$lv" && found="$found $lv"
    done
    [ -z "$found" ] || die "$STORAGE_VG in the guest already holds${found} — the storage step has already run on this clone; nothing was pushed and nothing was run (a fresh clone is the way to run it again)"
    pass "$STORAGE_VG is there and holds none of the lab's volumes"

    guest sudo mkdir -p "$STORAGE_DIR" || die "cannot create $STORAGE_DIR in the guest"
    echo "+ tar -C $src -cf - r770-phase3-run.sh r770-storage-apply.sh lib/common.sh | ssh $GUEST sudo tar -C $STORAGE_DIR -xf -"
    tar -C "$src" -cf - r770-phase3-run.sh r770-storage-apply.sh lib/common.sh | guest "sudo tar -C $STORAGE_DIR -xf -" \
        || die "pushing the storage scripts failed — nothing was run"
    pass "the bundle's storage scripts are in $STORAGE_DIR"

    rc=0; storage_step check || rc=$?
    if [ "$rc" != "0" ]; then
        fail "storage check refused or failed (exit $rc) — apply was not run; nothing was created"
        footer "storage"
    fi
    pass "storage check: the plan has no refusal"
    rc=0; storage_step apply || rc=$?
    if [ "$rc" = "0" ]; then pass "storage apply: every volume made"
    else fail "storage apply stopped (exit $rc) — its transcript names the volume and the undo; the mounts below are what it left"; fi
    for m in "${STORAGE_MOUNTS[@]}"; do
        if out=$(guest findmnt -n -o SOURCE,FSTYPE,SIZE --mountpoint "$m" 2>/dev/null) && [ -n "$out" ]; then
            pass "mounted: $m ($(printf '%s' "$out" | tr -s ' '))"
        else
            fail "not mounted: $m"
        fi
    done
    footer "storage"
}

# ── deploy ──────────────────────────────────────────────────────────────────
# collect <name> <guest-dir> — pull a guest directory back as a tarball; never fatal.
collect() {
    local dest
    if [ "$DRY" = "1" ]; then note "DRY-RUN: $2 would be pulled back from the guest"; return 0; fi
    mkdir -p "$STATE_DIR"
    dest="$STATE_DIR/r770-proxmox-e2e-$VMID-$1-$(date +%Y%m%d-%H%M%S).tar"
    if guest "sudo tar -C $(dirname "$2") -cf - $(basename "$2")" > "$dest" 2>/dev/null && [ -s "$dest" ]; then
        note "guest evidence: $dest"
    else
        rm -f "$dest"; warn "could not pull $2 back from the guest — its evidence stays in the VM until teardown"
    fi
}

# ── guest memory, sampled while the installer runs ──────────────────────────
# One ssh per sample. MEMAVAIL_KB= is the line --mem-floor is judged on; the
# rest is the record: who holds the memory, and whether the kernel killed for it.
read -r -d '' SAMPLE_CMD <<'EOS' || true
echo "MEMAVAIL_KB=$(awk '/^MemAvailable:/ { print $2 }' /proc/meminfo)"; free -m; ps -eo rss,pid,comm --sort=-rss | head -15; sudo -n timeout 20 docker stats --no-stream --format '{{.Name}} {{.MemUsage}} {{.MemPerc}}' 2>/dev/null; sudo -n dmesg 2>/dev/null | grep -iE 'out of memory|oom-kill|killed process' | tail -5; true
EOS
# The installer's whole session, found by its command line ([l]: the pattern
# must not match the shell that carries it).
read -r -d '' STOP_CMD <<'EOS' || true
p=$(pgrep -o -f 'r770-instal[l]\.sh run') && s=$(ps -o sid= -p "$p" | tr -d ' ') && sudo -n pkill -TERM -s "$s"
EOS
MEMLOG=""; SAMPLES=0; UNANSWERED=0; SILENT_RUN=0; ABORT_WHY=""
# mem_sample — append one sample to $MEMLOG; set ABORT_WHY when a trigger the
# operator armed fires. An unanswered sample is recorded as such, never guessed.
mem_sample() {
    local out rc=0 kb mib how t0=$SECONDS
    SAMPLES=$((SAMPLES + 1))
    printf '== sample %s %s ==\n' "$SAMPLES" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" >> "$MEMLOG"
    out=$(guest_quick "$SAMPLE_CMD" 2>/dev/null) || rc=$?
    if [ "$rc" != "0" ]; then
        # A sample cut short still counts as unanswered, but the lines the
        # guest had already sent are kept and the floor is judged on them.
        UNANSWERED=$((UNANSWERED + 1)); SILENT_RUN=$((SILENT_RUN + 1))
        how="NO ANSWER (no reply"; [ -z "$out" ] || { how="INCOMPLETE (no full reply"; printf '%s\n' "$out" >> "$MEMLOG"; }
        case "$rc" in
            124|137) printf '%s within %ss: the sample was ended on this machine, --mem-timeout)\n' "$how" "$MEM_TIMEOUT" >> "$MEMLOG" ;;
            *)       printf '%s (ssh exit %s)\n' "${how%% (*}" "$rc" >> "$MEMLOG" ;;
        esac
    else
        SILENT_RUN=0
        printf '%s\n' "$out" >> "$MEMLOG"
    fi
    printf 'took %ss\n' "$((SECONDS - t0))" >> "$MEMLOG"
    kb=$(printf '%s\n' "$out" | sed -n 's/^MEMAVAIL_KB=\([0-9][0-9]*\)$/\1/p' | head -1)
    if [ -n "$kb" ]; then
        mib=$((kb / 1024))
        if [ -n "$MEM_FLOOR" ] && [ "$mib" -lt "$MEM_FLOOR" ]; then
            ABORT_WHY="the guest has $mib MiB available, under the floor (--mem-floor $MEM_FLOOR)"
        fi
    elif [ "$rc" = "0" ]; then
        printf 'MemAvailable not readable in this sample\n' >> "$MEMLOG"
    fi
    if [ -z "$ABORT_WHY" ] && [ "$rc" != "0" ] && [ -n "$ABORT_SILENT" ] && [ "$SILENT_RUN" -ge "$ABORT_SILENT" ]; then
        ABORT_WHY="the guest left $SILENT_RUN samples in a row unanswered (--abort-silent $ABORT_SILENT)"
    fi
}
# triggers_said — the abort triggers the operator armed, in words
triggers_said() {
    local f="no --mem-floor given" n="no --abort-silent given"
    [ -z "$MEM_FLOOR" ] || f="abort under $MEM_FLOOR MiB available"
    [ -z "$ABORT_SILENT" ] || n="abort after $ABORT_SILENT samples in a row unanswered"
    printf '%s; %s' "$f" "$n"
}
# installer_env_check — --installer-env NAME=VALUE, as given, into INSTALLER_ENV.
# The two names and the digits-only value are the shell-safety guarantee for
# what this adds to the remote `sudo env` line: nothing else gets through.
installer_env_check() {
    local a n v seen=" "
    for a in ${INSTALLER_ENV_ARGS[@]+"${INSTALLER_ENV_ARGS[@]}"}; do
        [[ "$a" =~ ^([^=[:space:]]+)=(.*)$ ]] || die "--installer-env '$a' is not NAME=VALUE (e.g. --installer-env MALCOLM_OS_MEM_G=2)"
        n=${BASH_REMATCH[1]}; v=${BASH_REMATCH[2]}
        case "$n" in
            MALCOLM_OS_MEM_G|MALCOLM_LS_MEM_M) ;;
            *) die "--installer-env '$n' is refused: only MALCOLM_OS_MEM_G and MALCOLM_LS_MEM_M may be passed to the installer" ;;
        esac
        [[ "$v" =~ ^[1-9][0-9]{0,4}$ ]] || die "--installer-env $n '$v' is not acceptable (expected a whole number, 1 to 99999, no unit)"
        case "$seen" in *" $n "*) die "--installer-env $n is given twice — give each name once" ;; esac
        seen+="$n "
        INSTALLER_ENV+=("$n=$v")
    done
}
# installer_env_said — the transcript's record of what --installer-env passed; silent without it
installer_env_said() {
    [ "${#INSTALLER_ENV[@]}" -gt 1 ] || return 0
    note "installer environment (--installer-env): ${INSTALLER_ENV[*]:1} — a test-host aid: a pass with these caps does not prove the R770's own heap sizing"
}
# run_installer <installer> — the installer over ssh, sampled until it ends.
# Returns the installer's exit; on an abort ABORT_WHY says why and the exit is 1.
run_installer() {
    local inst=$1 pid i rc=0
    mkdir -p "$STATE_DIR"
    MEMLOG="$STATE_DIR/r770-proxmox-e2e-$VMID-memory-$(date +%Y%m%d-%H%M%S).log"
    : > "$MEMLOG"; : > "$(installing)"
    printf '+'; printf ' %q' ssh -F "$SSHCFG" "$GUEST" sudo env "${INSTALLER_ENV[@]}" "$inst" run --yes --conf "$GUEST_CONF"; printf '\n'
    # ssh itself is the background job, not a function around it: $! must be
    # the ssh, or an abort would end a wrapper and leave the ssh connected.
    ssh -F "$SSHCFG" "$GUEST" sudo env "${INSTALLER_ENV[@]}" "$inst" run --yes --conf "$GUEST_CONF" &
    pid=$!
    # A background job does not get the terminal's Ctrl-C, so an interrupted
    # deploy ends the installer's ssh itself.
    trap 'kill "$pid" 2>/dev/null; echo; echo "interrupted — the installer'"'"'s ssh was ended; the guest is left as it is"; exit 1' INT TERM
    while :; do
        mem_sample
        [ -z "$ABORT_WHY" ] || break
        i=0
        while [ "$i" -lt "$MEM_EVERY" ] && kill -0 "$pid" 2>/dev/null; do sleep 1; i=$((i + 1)); done
        kill -0 "$pid" 2>/dev/null || break
    done
    if [ -n "$ABORT_WHY" ]; then
        printf 'ABORT: %s\n' "$ABORT_WHY" >> "$MEMLOG"
        if guest_quick "$STOP_CMD" >/dev/null 2>&1; then
            note "the installer's session in the guest was sent TERM"
        else
            note "the stop did not reach the installer in the guest (no answer, or it had already ended) — teardown destroys the clone either way"
        fi
        kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null
        trap - INT TERM
        return 1
    fi
    wait "$pid" || rc=$?
    trap - INT TERM
    return "$rc"
}

CONF_BODY=""
read_install_conf() {  # the operator's file, minus comments; BUNDLE/MEDIA/DEVICE must be empty
    local line key val
    [ -f "$INSTALL_CONF" ] || die "--install-conf $INSTALL_CONF: no such file"
    while IFS= read -r line || [ -n "$line" ]; do
        line=${line%$'\r'}
        case "$line" in ''|'#'*) continue ;; esac
        key=${line%%=*}; val=${line#*=}
        [[ "$key" =~ ^[A-Z_]+$ ]] || die "--install-conf: '$line' is not KEY=value"
        case "$key" in
            BUNDLE|MEDIA|DEVICE)
                [ -z "$val" ] || die "--install-conf sets $key — leave BUNDLE, MEDIA and DEVICE empty: this script fills them from the clone" ;;
            *) CONF_BODY+="$line"$'\n' ;;
        esac
    done < "$INSTALL_CONF"
}

cmd_deploy() {
    local b name kb dev size fsrc=0 fstype label inst rc pushed st
    banner "deploy — the bundle onto VM $VMID's media disk, then the kit's installer"
    b=$(bundle_dir "$BUNDLE") || exit 1
    name=$(basename "$b")
    read_install_conf
    pass "bundle $name and install.conf read"
    installer_env_said
    owned
    if [ -n "$POOL_LIMIT" ]; then
        st=$STORAGE; [ -n "$st" ] || st=$(sed -n 2p "$(marker)" 2>/dev/null)
        [[ "$st" =~ ^[A-Za-z][A-Za-z0-9_-]*$ ]] \
            || die "--pool-limit was given, but deploy does not know which storage to judge: give --storage, or deploy a clone whose run marker names it (provision writes it)"
        pool_guard "$st" "push the bundle onto the clone's media disk"
    fi
    guest_init
    inst="$MEDIA_MNT/$name/kit/scripts/r770-install.sh"
    # The push marker sits on the media BESIDE the bundle, never inside it: the
    # bundle's verifier FAILs any file its manifest does not list, so a marker
    # in the bundle root makes the installer's plan refuse the bundle.
    pushed="$MEDIA_MNT/.r770-e2e-pushed-$name"
    if [ "$PLANNED" = "1" ]; then
        note "DRY-RUN: find the disk with serial $MEDIA_SERIAL (lsblk), mkfs.ext4 -L $MEDIA_LABEL it, stream $name onto it, remount it read-only at $MEDIA_MNT"
        note "DRY-RUN: write $GUEST_CONF (the operator's keys + BUNDLE=$MEDIA_MNT/$name MEDIA=$MEDIA_MNT DEVICE=<that disk>)"
        note "DRY-RUN: sudo $inst plan, then sudo $inst run --yes; pull $GUEST_EVIDENCE back"
        note "DRY-RUN: while the installer runs, the guest's memory would be sampled every ${MEM_EVERY}s, each sample ended after ${MEM_TIMEOUT}s ($(triggers_said))"
        footer "deploy"
    fi

    dev=$(guest lsblk -dnpo NAME,SERIAL 2>/dev/null | awk -v s="$MEDIA_SERIAL" '$2 == s { print $1 }')
    [ "$(printf '%s' "$dev" | grep -c .)" -eq 1 ] \
        || die "the guest does not show exactly one disk with serial $MEDIA_SERIAL (found: '${dev}') — was it provisioned by this script?"
    [[ "$dev" =~ ^/dev/[a-z0-9]+$ ]] || die "the media disk's name '$dev' is not a plain /dev/<name>"
    pass "media disk: $dev (serial $MEDIA_SERIAL)"
    kb=$(du -sk "$b" | awk '{ print $1 }')
    size=$(guest lsblk -bdno SIZE "$dev" 2>/dev/null | tr -d '[:space:]')
    [[ "$size" =~ ^[0-9]+$ ]] || die "cannot read the size of $dev in the guest"
    [ "$size" -ge $((kb * 1024 * 11 / 10)) ] || die "$dev is $((size / 1048576)) MiB; the bundle needs $((kb * 11 / 10 / 1024)) MiB with 10% room — provision with a larger --media-size"
    # blkid -p exits 2 when the disk holds no recognisable filesystem at all
    fstype=$(guest sudo blkid -p -o value -s TYPE "$dev" 2>/dev/null) || fsrc=$?
    label=""; [ -n "$fstype" ] && label=$(guest sudo blkid -p -o value -s LABEL "$dev" 2>/dev/null)

    if guest sudo test -e "$pushed" 2>/dev/null; then
        pass "the bundle is already on the media (marker $pushed present) — not pushed again"
    else
        if [ "$fstype" = "ext4" ] && [ "$label" = "$MEDIA_LABEL" ]; then
            note "$dev already carries $MEDIA_LABEL — pushing into it"
        elif [ "$fsrc" = "2" ] && [ -z "$fstype" ]; then
            guest_run sudo mkfs.ext4 -q -L "$MEDIA_LABEL" "$dev" || die "mkfs on $dev failed"
        else
            die "$dev holds a filesystem that is not this script's ($MEDIA_LABEL) — refusing to format it"
        fi
        guest_run sudo umount "$MEDIA_MNT" 2>/dev/null || true
        guest_run sudo mkdir -p "$MEDIA_MNT" || die "cannot create $MEDIA_MNT in the guest"
        guest_run sudo mount "$dev" "$MEDIA_MNT" || die "cannot mount $dev at $MEDIA_MNT"
        if [ "$DRY" = "1" ]; then
            echo "DRY-RUN: tar -C $(dirname "$b") -cf - $name | ssh $GUEST sudo tar -C $MEDIA_MNT -xf -"
        else
            echo "+ tar -C $(dirname "$b") -cf - $name | ssh $GUEST sudo tar -C $MEDIA_MNT -xf -"
            tar -C "$(dirname "$b")" -cf - "$name" | guest "sudo tar -C $MEDIA_MNT -xf -" \
                || die "pushing the bundle failed — rerun deploy; the copy restarts"
        fi
        # media an earlier version of this script pushed carries its marker inside the bundle root
        guest_run sudo rm -f "$MEDIA_MNT/$name/.r770-e2e-pushed" || die "cannot remove the earlier in-bundle push marker"
        guest_run sudo touch "$pushed" || die "cannot mark the push done"
        pass "bundle $name pushed onto $dev"
    fi
    guest_run sudo umount "$MEDIA_MNT" 2>/dev/null || true
    guest_run sudo mount -o ro "$dev" "$MEDIA_MNT" || die "cannot mount $dev read-only at $MEDIA_MNT"

    guest_run sudo mkdir -p /etc/lab || die "cannot create /etc/lab in the guest"
    if [ "$DRY" = "1" ]; then
        echo "DRY-RUN: write $GUEST_CONF in the guest: the operator's keys + BUNDLE=$MEDIA_MNT/$name MEDIA=$MEDIA_MNT DEVICE=$dev"
    else
        printf '%sBUNDLE=%s\nMEDIA=%s\nDEVICE=%s\n' "$CONF_BODY" "$MEDIA_MNT/$name" "$MEDIA_MNT" "$dev" \
            | guest "sudo tee $GUEST_CONF >/dev/null" || die "cannot write $GUEST_CONF in the guest"
        pass "$GUEST_CONF written (BUNDLE, MEDIA, DEVICE from the clone)"
    fi

    rc=0; guest_run sudo env "${INSTALLER_ENV[@]}" "$inst" plan --conf "$GUEST_CONF" --non-interactive || rc=$?
    if [ "$DRY" = "1" ]; then
        guest_run sudo env "${INSTALLER_ENV[@]}" "$inst" run --yes --conf "$GUEST_CONF"
        note "DRY-RUN: while the installer runs, the guest's memory would be sampled every ${MEM_EVERY}s, each sample ended after ${MEM_TIMEOUT}s ($(triggers_said))"
        collect deploy "$GUEST_EVIDENCE"; footer "deploy"
    fi
    case "$rc" in
        0) pass "installer plan: READY" ;;
        2) warn "installer plan: READY WITH WARNINGS — expected on a first install (no Docker yet, no previous bundle)" ;;
        *) fail "installer plan refused (exit $rc) — nothing was installed"; collect deploy "$GUEST_EVIDENCE"; footer "deploy" ;;
    esac
    mgmt_baseline
    [ "$MGMT_PING" != "1" ] || ping_start install
    rc=0; run_installer "$inst" || rc=$?
    [ "$MGMT_PING" != "1" ] || ping_judge install "while the installer ran"
    note "guest memory log: $MEMLOG ($SAMPLES sample(s), $UNANSWERED unanswered)"
    if [ -n "$ABORT_WHY" ]; then
        fail "installer run aborted: $ABORT_WHY — the install is partial; the memory log says what held the memory"
    else
        case "$rc" in
            0) pass "installer run: INSTALLED" ;;
            2) warn "installer run finished with warnings — never INSTALLED; read its summary" ;;
            *) fail "installer run stopped (exit $rc) — its summary names the step; rerun in the guest with --from <step>" ;;
        esac
    fi
    collect deploy "$GUEST_EVIDENCE"
    footer "deploy"
}

# ── verify ──────────────────────────────────────────────────────────────────
# guest_conf — the clone's install.conf, as deploy wrote it: G_CAP G_BR G_MIF G_MCIDR G_BUNDLE
guest_conf() {
    local conf
    conf=$(guest sudo cat "$GUEST_CONF" 2>/dev/null) || conf=""
    [ -n "$conf" ] || die "cannot read $GUEST_CONF in the guest — run deploy first"
    G_CAP=$(conf_val "$conf" CAPTURE_IFS); G_BR=$(conf_val "$conf" LAB_BRIDGE)
    G_MIF=$(conf_val "$conf" MGMT_IF); G_MCIDR=$(conf_val "$conf" MGMT_CIDR); G_BUNDLE=$(conf_val "$conf" BUNDLE)
    valid "CAPTURE_IFS" "$G_CAP" '^[A-Za-z0-9_.-]+( [A-Za-z0-9_.-]+)*$'
    valid "LAB_BRIDGE" "$G_BR" '^[A-Za-z0-9_.-]+$'
    valid "MGMT_IF" "$G_MIF" '^[A-Za-z0-9_.-]+$'
    valid "MGMT_CIDR" "$G_MCIDR" '^([0-9]{1,3}\.){3}[0-9]{1,3}/[0-9]{1,2}$'
    valid "BUNDLE" "$G_BUNDLE" '^/[A-Za-z0-9_./-]+$'
    { [ -n "$G_CAP" ] && [ -n "$G_BR" ] && [ -n "$G_MIF" ] && [ -n "$G_MCIDR" ] && [ -n "$G_BUNDLE" ]; } \
        || die "$GUEST_CONF lacks one of CAPTURE_IFS LAB_BRIDGE MGMT_IF MGMT_CIDR BUNDLE"
}
conf_val() { printf '%s\n' "$1" | sed -n "s/^$2=//p" | tail -1 | tr -d '\r' | sed 's/^"\(.*\)"$/\1/'; }
cmd_verify() {
    local conf cap br mif mcidr bundle validate rc args
    banner "verify — r770-validate.sh in VM $VMID"
    owned
    guest_init
    if [ "$PLANNED" = "1" ]; then
        note "DRY-RUN: read $GUEST_CONF in the guest, then sudo /srv/bundles/<bundle>/kit/scripts/r770-validate.sh --area host --area network --area portal --area airgap --mgmt-if <MGMT_IF> --mgmt-cidr <MGMT_CIDR> --capture-ifs <CAPTURE_IFS> --lab-bridge <LAB_BRIDGE>${MGMT_PEER:+ --mgmt-peer $MGMT_PEER} --out $VERIFY_OUT --non-interactive"
        footer "verify"
    fi
    guest_conf
    cap=$G_CAP; br=$G_BR; mif=$G_MIF; mcidr=$G_MCIDR; bundle=$G_BUNDLE
    validate="/srv/bundles/$(basename "$bundle")/kit/scripts/r770-validate.sh"
    # --capture-ifs travels through the guest's shell: single-quoted so its spaces stay one argument
    args=(--area host --area network --area portal --area airgap --mgmt-if "$mif" --mgmt-cidr "$mcidr"
          --capture-ifs "'$cap'" --lab-bridge "$br")
    if [ -n "$MGMT_PEER" ]; then
        # a bundle cut before --mgmt-peer existed would die on it as an unknown option
        if guest "$validate" --help 2>/dev/null | grep -q -- '--mgmt-peer'; then args+=(--mgmt-peer "$MGMT_PEER")
        else skip "mgmt reachability: this bundle's r770-validate.sh predates --mgmt-peer — not checked"; fi
    fi
    rc=0; guest_run sudo env "KIT_EVIDENCE_DIR=$GUEST_EVIDENCE" "$validate" "${args[@]}" --out "$VERIFY_OUT" --non-interactive || rc=$?
    if [ "$DRY" = "1" ]; then collect verify "$VERIFY_OUT"; footer "verify"; fi
    case "$rc" in
        0) pass "r770-validate.sh: every executed check passed" ;;
        2) warn "r770-validate.sh: warnings — read its report" ;;
        *) if [ -n "$(guest sudo find "$VERIFY_OUT" -name '*.md' 2>/dev/null)" ]; then
               fail "r770-validate.sh: at least one FAIL (exit $rc) — read its report"
           else
               fail "r770-validate.sh did not run (exit $rc, no report under $VERIFY_OUT) — see its output above"
           fi ;;
    esac
    collect verify "$VERIFY_OUT"
    collect verify-logs "$GUEST_EVIDENCE"
    footer "verify"
}

# ── capture ─────────────────────────────────────────────────────────────────
# The management path, as the guest has it: address, link state, the routes
# through it, the default route, netplan's hash. Other interfaces' routes are
# left out on purpose: the install adds docker's and the lab's.
mgmt_file() { printf '%s/r770-proxmox-e2e-%s-%s-mgmt-baseline.txt' "$STATE_DIR" "$PVE" "$VMID"; }
mgmt_snap() {  # mgmt_snap <mgmt-if>
    guest "ip -o -4 addr show dev $1 | awk '{print \$2, \$4}'; cat /sys/class/net/$1/operstate; ip -4 route show dev $1; ip -4 route show default; sudo sha256sum /etc/netplan/*.yaml" 2>/dev/null
}
mgmt_baseline() {  # deploy, before the installer: what capture later compares against
    local mif snap
    mif=$(conf_val "$CONF_BODY" MGMT_IF)
    case "$mif" in ''|*[!A-Za-z0-9_.-]*) note "management baseline not taken: the install.conf names no usable MGMT_IF"; return 0 ;; esac
    snap=$(mgmt_snap "$mif") || snap=""
    if [ -n "$snap" ]; then printf '%s\n' "$snap" > "$(mgmt_file)"; note "management baseline recorded: $(mgmt_file)"
    else rm -f "$(mgmt_file)"; note "management baseline not taken: the guest printed nothing for $mif"; fi
}
mgmt_same() {  # mgmt_same <mgmt-if> <when> — PASS only when the path reads exactly as the baseline
    local now
    [ -s "$(mgmt_file)" ] || { fail "management path $2: no baseline to compare with ($(mgmt_file)) — deploy records it before the installer runs"; return 0; }
    now=$(mgmt_snap "$1") || now=""
    [ -n "$now" ] || { fail "management path $2: the guest printed nothing for $1 — not proven unchanged"; return 0; }
    if [ "$now" = "$(cat "$(mgmt_file)")" ]; then pass "management path $2: address, link, routes and netplan are as before the install"
    else fail "management path $2: differs from the baseline — diff $(mgmt_file) against: $(printf '%s' "$now" | tr '\n' ';')"; fi
}
ping_log() { printf '%s/r770-proxmox-e2e-%s-%s-ping-%s.log' "$STATE_DIR" "$PVE" "$VMID" "$1"; }
ping_start() {  # ping_start <tag> — the Proxmox host pings the guest once a second until ping_judge
    if [ "$DRY" = "1" ]; then note "DRY-RUN: ping ${GUEST_IP%/*} from $PVE once a second ($1)"; return 0; fi
    pve ping -n -O -i 1 "${GUEST_IP%/*}" > "$(ping_log "$1")" 2>&1 &
    PING_PID=$!
}
ping_judge() {  # ping_judge <tag> <what> — stop the ping; no reply may be missing
    local log got missing
    [ "$DRY" = "1" ] && return 0
    log=$(ping_log "$1")
    if [ -n "$PING_PID" ]; then kill "$PING_PID" 2>/dev/null || true; wait "$PING_PID" 2>/dev/null || true; PING_PID=""; fi
    got=$(grep -c 'bytes from' "$log" 2>/dev/null || true); missing=$(grep -c 'no answer yet' "$log" 2>/dev/null || true)
    if [ "${got:-0}" -eq 0 ]; then fail "management ping $2: no reply was recorded ($log) — the path is not proven up"
    elif [ "${missing:-0}" -gt 0 ]; then fail "management ping $2: $missing unanswered beside $got replies ($log)"
    else pass "management ping $2: $got replies, none missing"; fi
}
num() { case "$1" in ''|*[!0-9]*) echo -1 ;; *) echo "$1" ;; esac; }
# feed_ready <bridge> <if> — the bridge is a tap for this clone's NIC; sets F_TAP
feed_ready() {
    local age taps
    case " $G_CAP " in *" $2 "*) ;; *) fail "feed $1: $2 is not one of the clone's CAPTURE_IFS ($G_CAP)"; return 1 ;; esac
    check_bridge "$1" "feed $1" || return 1
    age=$(pve cat "/sys/class/net/$1/bridge/ageing_time" 2>/dev/null) || age="?"
    [ "$age" = "0" ] || { fail "feed $1: ageing time is $age, not 0 — the bridge learns and would stop flooding; r770-proxmox-prep.sh capture-bridge makes one that does not"; return 1; }
    taps=$(pve ls "/sys/class/net/$1/brif" 2>/dev/null | grep -E "^tap${VMID}i[0-9]+\$" || true)
    [ "$(printf '%s\n' "$taps" | grep -c .)" -eq 1 ] || { fail "feed $1: expected exactly one tap of VM $VMID on it, found '$(printf '%s' "$taps" | tr '\n' ' ')'"; return 1; }
    F_TAP=$taps
    pass "feed $1: host-only, ageing time 0, and $F_TAP of VM $VMID is on it"
}
# feed_send <bridge> <if> <tap> <cidr> — send, then judge what the guest NIC counted
feed_send() {
    local rx0 rx1 td0 td1 out sent got lost
    if [ "$DRY" = "1" ]; then note "DRY-RUN: on $PVE: python3 - $1 $4 $CAP_COUNT $CAP_PPS < harness/lib/marker-send.py; then $2's rx_packets must rise by all but 0.5 %"; return 0; fi
    rx0=$(num "$(guest cat "/sys/class/net/$2/statistics/rx_packets" 2>/dev/null)"); td0=$(num "$(pve cat "/sys/class/net/$3/statistics/tx_dropped" 2>/dev/null)")
    out=$(pve python3 - "$1" "$4" "$CAP_COUNT" "$CAP_PPS" < "$SENDER" 2>&1) || { fail "feed $1: the sender failed on $PVE: $(printf '%s' "$out" | tail -1)"; return 0; }
    sent=$(num "$(printf '%s\n' "$out" | sed -n 's/^sent \([0-9][0-9]*\)$/\1/p' | tail -1)")
    [ "$sent" -gt 0 ] || { fail "feed $1: the sender did not say how many packets it sent: $(printf '%s' "$out" | tail -1)"; return 0; }
    sleep 2
    rx1=$(num "$(guest cat "/sys/class/net/$2/statistics/rx_packets" 2>/dev/null)"); td1=$(num "$(pve cat "/sys/class/net/$3/statistics/tx_dropped" 2>/dev/null)")
    if [ "$rx0" -lt 0 ] || [ "$rx1" -lt 0 ]; then fail "feed $1: could not read $2's rx_packets in the guest — delivery is not proven"; return 0; fi
    got=$((rx1 - rx0)); lost=$((sent - got)); [ "$lost" -ge 0 ] || lost=0
    out="$got of $sent packets in $4 arrived on $2 (tap $3 dropped $([ "$td0" -ge 0 ] && [ "$td1" -ge 0 ] && echo $((td1 - td0)) || echo '?'))"
    if [ $((lost * 200)) -lt "$sent" ]; then pass "feed $1: $out"; else fail "feed $1: $out — $lost lost is 0.5 % or more"; fi
}
# feeds_nudge — a few packets outside every marker range onto each feed. Malcolm's
# netsniff-ng closes a PCAP file only when a packet arrives after its rotation
# time: on a link that went silent after the send, the file stays open and
# Arkime never indexes it (seen on the first run, 2026-12-05).
feeds_nudge() {
    local f br
    for f in "${READY_FEEDS[@]}"; do
        br=${f%%:*}
        pve python3 - "$br" "$NUDGE_CIDR" 5 5 < "$SENDER" >/dev/null 2>&1 || note "could not nudge $br — an idle capture file may stay open"
    done
}
# markers_wait <validate> <since> <limit> "<cidr> ..." — until Malcolm shows every range, or the limit
markers_wait() {
    local waited=0 rc out
    if [ "$DRY" = "1" ]; then note "DRY-RUN: in the guest, every 60s for up to ${3}s: sudo $1 --area capture --capture-marker '$4' --marker-since $2"; return 0; fi
    while :; do
        feeds_nudge
        rc=0; out=$(guest sudo env "KIT_EVIDENCE_DIR=$GUEST_EVIDENCE" "$1" --area capture --capture-marker "'$4'" --marker-since "$2" --out "$CAPTURE_OUT" --non-interactive 2>&1) || rc=$?
        case "$rc" in 0|2) printf '%s\n' "$out" | grep -E '^(PASS|WARN|FAIL|SKIP) ' || true
                           pass "Malcolm shows $4 in Arkime's sessions and in Zeek's (after ${waited}s)"; return 0 ;; esac
        if [ "$waited" -ge "$3" ]; then
            printf '%s\n' "$out" | grep -E '^(PASS|WARN|FAIL|SKIP) ' || true
            fail "Malcolm does not show $4 after ${waited}s (r770-validate.sh --area capture exit $rc) — its rows are above"; return 0
        fi
        sleep 60; waited=$((waited + 60))
    done
}
cmd_capture() {
    local f br ifn n1 n2 validate capports out rc since limit rot all1="" all2="" ok=1 waited
    local -a ready=()
    READY_FEEDS=()
    banner "capture — the capture ports of VM $VMID, proven from outside"
    [ "${#CAPTURE_FEEDS[@]}" -gt 0 ] || die "capture needs --capture-feed BR:IF:CIDR[:CIDR2], once per capture NIC"
    [ -r "$SENDER" ] || die "the sender is not beside this script: $SENDER"
    owned
    guest_init
    if [ "$PLANNED" = "1" ]; then
        note "DRY-RUN: refusal test, management baseline and ping, then per feed (${CAPTURE_FEEDS[*]}): bridge check, $CAP_COUNT marked packets at $CAP_PPS/s, the guest NIC's counter, the ranges in Malcolm; with a CIDR2, a reboot and a second send"
        footer "capture"
    fi
    guest_conf
    validate="/srv/bundles/$(basename "$G_BUNDLE")/kit/scripts/r770-validate.sh"
    capports="/srv/bundles/$(basename "$G_BUNDLE")/kit/scripts/r770-capture-ports.sh"

    # (1) the management port, offered as a capture port: refused, and under --dry-run so nothing could be written either way
    rc=0; out=$(guest sudo "$capports" apply --capture-ifs "$G_MIF" --dry-run --yes --non-interactive 2>&1) || rc=$?
    if [ "$rc" = "1" ] && printf '%s' "$out" | grep -qE 'carries an address|holds the default route|has a master'; then
        if guest sudo test -e "/etc/systemd/network/05-capture-$G_MIF.network"; then fail "refusal: the capture step refused $G_MIF, yet /etc/systemd/network/05-capture-$G_MIF.network exists"
        else pass "refusal: the capture step refuses the management port $G_MIF ($(printf '%s' "$out" | grep -oE 'carries an address|holds the default route|has a master' | head -1)), and nothing was written"; fi
    else fail "refusal: the capture step did not refuse the management port $G_MIF (exit $rc) — $(printf '%s' "$out" | tail -1)"; fi

    # (2) the management path
    mgmt_same "$G_MIF" "after the install"
    ping_start capture

    # (3) every feed's bridge, before anything is sent
    for f in "${CAPTURE_FEEDS[@]}"; do
        IFS=: read -r br ifn n1 n2 <<< "$f"
        if feed_ready "$br" "$ifn"; then ready+=("$br:$ifn:$F_TAP:$n1:$n2"); all1="$all1${all1:+ }$n1"; [ -z "$n2" ] || all2="$all2${all2:+ }$n2"; else ok=0; fi
    done
    READY_FEEDS=("${ready[@]}")
    if [ "$ok" = "0" ]; then ping_judge capture "during capture"; note "nothing was sent"; footer "capture"; fi

    # (4) and (5): send, count, then find the ranges in Malcolm
    limit=$CAP_WAIT
    if [ -z "$limit" ]; then
        rot=$(num "$(guest sudo sed -n 's/^PCAP_ROTATE_MINUTES=//p' /opt/malcolm/malcolm/config/pcap-capture.env 2>/dev/null | tail -1)")
        [ "$rot" -gt 0 ] || rot=10
        limit=$((rot * 60 + 180))
    fi
    since=$(num "$(guest date +%s 2>/dev/null)"); [ "$since" -gt 0 ] || since=$(date +%s)
    for f in "${ready[@]}"; do IFS=: read -r br ifn F_TAP n1 n2 <<< "$f"; feed_send "$br" "$ifn" "$F_TAP" "$n1"; done
    markers_wait "$validate" "$since" "$limit" "$all1"
    ping_judge capture "during capture"

    # (6) the reboot: everything back, capturing again, nobody touching the guest
    if [ -n "$all2" ]; then
        if [ "$DRY" = "1" ]; then note "DRY-RUN: reboot the guest, wait up to ${REBOOT_WAIT}s for ssh, then prove the ports, GNS3, the management path and a second send ($all2)"
        else
            guest sudo systemctl reboot >/dev/null 2>&1 || true
            sleep 20; waited=20
            until guest true 2>/dev/null; do
                [ "$waited" -lt "$REBOOT_WAIT" ] || break
                sleep 10; waited=$((waited + 10))
            done
            if ! guest true 2>/dev/null; then fail "reboot: the guest does not answer ssh ${waited}s after the reboot"
            else
                pass "reboot: the guest answers ssh again after ${waited}s"
                ping_start reboot
                mgmt_same "$G_MIF" "after the reboot"
                rc=0; guest sudo env "KIT_EVIDENCE_DIR=$GUEST_EVIDENCE" "$validate" --area network --mgmt-if "$G_MIF" --capture-ifs "'$G_CAP'" --lab-bridge "$G_BR" --out "$CAPTURE_OUT" --non-interactive || rc=$?
                case "$rc" in 0) pass "reboot: capture ports, lab bridge and mirror feed are as prepared (r770-validate.sh --area network)" ;;
                              2) warn "reboot: r770-validate.sh --area network has warnings — read its rows above" ;;
                              *) fail "reboot: r770-validate.sh --area network has a FAIL (exit $rc) — its rows are above" ;; esac
                if [ "$(guest systemctl is-active gns3 2>/dev/null)" = "active" ]; then pass "reboot: gns3 is active with nobody starting it"; else fail "reboot: gns3 is not active after the reboot"; fi
                since=$(num "$(guest date +%s 2>/dev/null)"); [ "$since" -gt 0 ] || since=$(date +%s)
                for f in "${ready[@]}"; do IFS=: read -r br ifn F_TAP n1 n2 <<< "$f"; [ -z "$n2" ] || feed_send "$br" "$ifn" "$F_TAP" "$n2"; done
                markers_wait "$validate" "$since" "$((limit + 600))" "$all2"    # Malcolm's own start is inside this wait
                ping_judge reboot "after the reboot"
            fi
        fi
    fi
    note "not read: the capture sockets' own drop counters inside Malcolm's containers"
    collect capture "$CAPTURE_OUT"
    collect capture-logs "$GUEST_EVIDENCE"
    footer "capture"
}

# ── teardown ────────────────────────────────────────────────────────────────
TD_CFG=""; TD_STATE=""
td_current() {
    printf 'VM %s on %s is %s\n' "$VMID" "$PVE" "${TD_STATE:-(not read: dry-run of all)}"
    printf '%s\n' "$TD_CFG" | grep -E '^(name|tags|description|net[0-9]+|(scsi|virtio|sata|ide)[0-9]+):' | sed 's/^/  /'
}
td_proposed() {
    echo "qm stop $VMID          (hard stop: the clone is disposable)"
    echo "qm destroy $VMID --purge 1 --destroy-unreferenced-disks 0   (only the disks its config references)"
}
cmd_teardown() {
    local storage="" left vols
    banner "teardown — VM $VMID"
    owned
    [ "$PLANNED" = "1" ] || storage=$(sed -n 2p "$(marker)")
    [[ "$storage" =~ ^[A-Za-z][A-Za-z0-9_-]*$ ]] || storage=""
    if [ "$PLANNED" != "1" ]; then
        TD_CFG=$(pve qm config "$VMID" --current 2>/dev/null)
        TD_STATE=$(pve qm status "$VMID" 2>/dev/null | awk '/^status:/ { print $2 }')
    fi
    gate "destroy VM $VMID and its disks" td_current td_proposed \
        "none — the clone and its disks are gone. The template is untouched; provision again to recreate"
    if [ "$TD_STATE" != "stopped" ]; then pve_run qm stop "$VMID" || die "qm stop failed — VM $VMID is left as it was"; fi
    pve_run qm destroy "$VMID" --purge 1 --destroy-unreferenced-disks 0 || die "qm destroy failed — read the line above; VM $VMID may be locked"
    if [ "$DRY" = "1" ]; then note "DRY-RUN: VM $VMID would be destroyed"; footer "teardown"; fi
    if pve qm status "$VMID" >/dev/null 2>&1; then
        fail "VM $VMID still exists after qm destroy"
    else
        pass "VM $VMID no longer exists on $PVE"
        # volumes no config referenced (a qm set that died mid-allocation) are
        # never deleted blind: they are named, for the operator to judge
        if [ -n "$storage" ]; then
            if ! vols=$(pve pvesm list "$storage" --vmid "$VMID" 2>&1); then
                fail "could not list storage $storage after the destroy (pvesm list failed: $(printf '%s' "$vols" | head -1)) — leftover volumes of VMID $VMID are unproven; check by hand"
            else
                left=$(printf '%s
' "$vols" | awk 'NR > 1 && NF { print $1 }')
                if [ -n "$left" ]; then warn "storage $storage still holds volume(s) of VMID $VMID: $(printf '%s' "$left" | tr '
' ' ' | sed 's/ $//') — not removed; check them, then pvesm free each"
                else pass "storage $storage holds no volume of VMID $VMID"; fi
            fi
        fi
        rm -f "$(marker)" "$(installing)" "$(known_hosts)" "$SSHCFG"
    fi
    footer "teardown"
}

# ── all ─────────────────────────────────────────────────────────────────────
TORN=0
phase() {  # phase <name> — run cmd_<name> in a subshell (its footer exits there); report its verdict
    local rc=0
    # the subshell starts its own tally: its footer judges this phase alone
    ( PASSED=0; WARNED=0; FAILED=0; SKIPPED=0; "cmd_$1" ) || rc=$?
    case "$rc" in
        0) pass "phase $1" ;;
        2) warn "phase $1 finished with warnings" ;;
        *) fail "phase $1 refused or failed (exit $rc)" ;;
    esac
    return "$rc"
}
all_teardown() {
    [ "$TORN" = "1" ] && return 0
    TORN=1
    trap '' INT TERM   # a second Ctrl-C must not leave the clone half destroyed
    # Only the clone THIS invocation made: the marker must hold this run's id.
    # A marker left by an earlier run is never acted on here — removing that
    # clone is an explicit, gated `teardown` of its own.
    if [ "$PLANNED" = "1" ] || [ "$(head -1 "$(marker)" 2>/dev/null)" = "$RUN_ID" ]; then
        phase teardown || true
    else
        skip "phase teardown: this run cloned nothing (no marker with run id $RUN_ID), so there is nothing of this run's to destroy"
    fi
}
cmd_all() {
    local rc tcfg want_storage=0 stopped=""
    if [ "${KIT_NON_INTERACTIVE:-0}" = "1" ] && [ "${KIT_YES:-0}" != "1" ]; then
        die "all is unattended here but has no --yes: teardown could not pass its gate, so the clone would be left behind — rerun with --yes"
    fi
    [ "$DRY" = "1" ] && PLANNED=1
    # The template's layout decides whether there is a storage stage: read
    # before anything is cloned, and never guessed. A read that failed must not
    # send a clone that needs the storage stage on to deploy without it.
    tcfg=$(pve qm config "$TEMPLATE" 2>/dev/null) || tcfg=""
    [ -n "$tcfg" ] || die "cannot read template $TEMPLATE on $PVE (qm config) — its layout decides whether there is a storage stage, so nothing is cloned without it"
    printf '%s\n' "$tcfg" | grep -qE "^cicustom: .*snippets/${R770_SNIPPET}(,|\$)" && want_storage=1
    [ -z "$STORAGE_SCALE" ] || [ "$want_storage" = "1" ] \
        || die "--storage-scale was given, but template $TEMPLATE has the rehearsed layout (cloud-init makes its volumes), so no storage stage would run — drop --storage-scale, or build the template with r770-proxmox-prep.sh template --layout r770"
    RUN_ID="$(date +%Y%m%d%H%M%S)-$RANDOM$RANDOM"   # provision stamps this one; teardown acts only on it
    trap 'all_teardown' EXIT
    trap 'echo; echo "interrupted — tearing VM $VMID down before exiting"; all_teardown; exit 1' INT TERM
    local deployed=0
    rc=0; phase provision || rc=$?
    [ "$rc" != "1" ] || stopped="provision"
    if [ -z "$stopped" ] && [ "$want_storage" = "1" ]; then
        rc=0; phase storage || rc=$?
        [ "$rc" != "1" ] || stopped="storage"
    fi
    if [ -z "$stopped" ]; then deployed=1; rc=0; phase deploy || rc=$?; else rc=1; skip "phase deploy: $stopped did not finish"; fi
    if [ "$rc" != "1" ]; then phase verify || true
    elif [ "$deployed" = "1" ] && [ "$(head -1 "$(marker)" 2>/dev/null)" = "$RUN_ID" ] && [ -e "$(installing)" ]; then
        # THIS run's deploy started the installer (the marker holds this run's
        # id, and provision cleared the file as it cloned): what it left is a
        # partial install, and it is still judged. A file an earlier run left
        # beside a VM this run did not make is never acted on.
        note "deploy failed after the installer started — verify runs on the partial install"
        phase verify || true
    else skip "phase verify: deploy did not finish"; fi
    if [ "${#CAPTURE_FEEDS[@]}" -gt 0 ]; then
        if [ "$rc" != "1" ]; then phase capture || true; else skip "phase capture: deploy did not finish"; fi
    fi
    all_teardown
    footer "all"
}

SUB="${1:-}"; [ $# -gt 0 ] && shift
while [ $# -gt 0 ]; do
    case "$1" in
        -h|--help)        usage ;;
        --pve)            PVE="${2:-}"; shift ;;
        --pve-user)       PVE_USER="${2:-}"; shift ;;
        --identity)       IDENTITY="${2:-}"; shift ;;
        --node)           NODE="${2:-}"; shift ;;
        --template-vmid)  TEMPLATE="${2:-}"; shift ;;
        --vmid)           VMID="${2:-}"; shift ;;
        --storage)        STORAGE="${2:-}"; shift ;;
        --bridge)         BRIDGE="${2:-}"; shift ;;
        --guest-ip)       GUEST_IP="${2:-}"; shift ;;
        --guest-gw)       GUEST_GW="${2:-}"; shift ;;
        --nameserver)     NAMESERVER="${2:-}"; shift ;;
        --searchdomain)   SEARCHDOMAIN="${2:-}"; shift ;;
        --guest-user)     GUEST_USER="${2:-}"; shift ;;
        --sshkeys)        SSHKEYS="${2:-}"; shift ;;
        --media-size)     MEDIA_SIZE="${2:-}"; shift ;;
        --bundle)         BUNDLE="${2:-}"; shift ;;
        --install-conf)   INSTALL_CONF="${2:-}"; shift ;;
        --media-mnt)      MEDIA_MNT="${2:-}"; shift ;;
        --mgmt-peer)      MGMT_PEER="${2:-}"; shift ;;
        --boot-wait)      BOOT_WAIT="${2:-}"; shift ;;
        --mem-every)      MEM_EVERY="${2:-}"; [ -n "$MEM_EVERY" ] || MEM_EVERY=0; shift ;;
        --mem-timeout)    MEM_TIMEOUT="${2:-}"; [ -n "$MEM_TIMEOUT" ] || MEM_TIMEOUT=0; shift ;;
        --mem-floor)      MEM_FLOOR="${2:-}"; [ -n "$MEM_FLOOR" ] || MEM_FLOOR=0; shift ;;
        --abort-silent)   ABORT_SILENT="${2:-}"; [ -n "$ABORT_SILENT" ] || ABORT_SILENT=0; shift ;;
        --installer-env)  INSTALLER_ENV_ARGS+=("${2:-}"); shift ;;
        --pool-limit)     POOL_LIMIT="${2:-}"; [ -n "$POOL_LIMIT" ] || POOL_LIMIT=0; shift ;;
        --capture-feed)   CAPTURE_FEEDS+=("${2:-}"); shift ;;
        --capture-count)  CAP_COUNT="${2:-}"; [ -n "$CAP_COUNT" ] || CAP_COUNT=0; shift ;;
        --capture-pps)    CAP_PPS="${2:-}"; [ -n "$CAP_PPS" ] || CAP_PPS=0; shift ;;
        --capture-wait)   CAP_WAIT="${2:-}"; [ -n "$CAP_WAIT" ] || CAP_WAIT=x; shift ;;
        --reboot-wait)    REBOOT_WAIT="${2:-}"; [ -n "$REBOOT_WAIT" ] || REBOOT_WAIT=x; shift ;;
        --mgmt-ping)      MGMT_PING=1 ;;
        --storage-scale)  STORAGE_SCALE="${2:-}"; [ -n "$STORAGE_SCALE" ] || STORAGE_SCALE=0; shift ;;
        -*)               common_flag "$1" || die "unknown option: $1 (try --help)" ;;
        *)                die "unexpected argument: $1 (try --help)" ;;
    esac
    shift
done
case "$SUB" in -h|--help|help|"") usage ;; esac
SELF="r770-proxmox-e2e"
# These regexes are the shell-safety guarantee for every value interpolated into
# a remote command: loosening one needs the remote quoting re-audited.
valid --pve "$PVE" '^[A-Za-z0-9][A-Za-z0-9._-]*$'
valid --pve-user "$PVE_USER" '^[a-z_][a-z0-9_-]{0,31}$'
valid --identity "$IDENTITY" '^/[A-Za-z0-9._/-]+$'
valid --node "$NODE" '^[A-Za-z0-9][A-Za-z0-9.-]*$'
valid --template-vmid "$TEMPLATE" '^[1-9][0-9]{2,8}$'
valid --vmid "$VMID" '^[1-9][0-9]{2,8}$'
valid --storage "$STORAGE" '^[A-Za-z][A-Za-z0-9_-]*$'
valid --bridge "$BRIDGE" '^[A-Za-z][A-Za-z0-9_.-]{0,14}$'
valid --guest-ip "$GUEST_IP" '^([0-9]{1,3}\.){3}[0-9]{1,3}/[0-9]{1,2}$'; valid_ipv4 --guest-ip "$GUEST_IP"
valid --guest-gw "$GUEST_GW" '^([0-9]{1,3}\.){3}[0-9]{1,3}$'; valid_ipv4 --guest-gw "$GUEST_GW"
valid --nameserver "$NAMESERVER" '^([0-9]{1,3}\.){3}[0-9]{1,3}$'; valid_ipv4 --nameserver "$NAMESERVER"
valid --searchdomain "$SEARCHDOMAIN" '^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?)*$'
valid --mgmt-peer "$MGMT_PEER" '^([0-9]{1,3}\.){3}[0-9]{1,3}$'; valid_ipv4 --mgmt-peer "$MGMT_PEER"
valid --guest-user "$GUEST_USER" '^[a-z_][a-z0-9_-]{0,31}$'
valid --sshkeys "$SSHKEYS" '^/[A-Za-z0-9._/-]+$'
valid --media-size "$MEDIA_SIZE" '^[1-9][0-9]{0,4}$'
valid --media-mnt "$MEDIA_MNT" '^/[A-Za-z0-9._/-]+$'
valid --boot-wait "$BOOT_WAIT" '^[0-9]+$'
valid --mem-every "$MEM_EVERY" '^[1-9][0-9]{0,3}$'
valid --mem-timeout "$MEM_TIMEOUT" '^[1-9][0-9]{0,3}$'
valid --mem-floor "$MEM_FLOOR" '^[1-9][0-9]{0,6}$'
valid --abort-silent "$ABORT_SILENT" '^[1-9][0-9]{0,2}$'
valid --storage-scale "$STORAGE_SCALE" '^[1-9][0-9]?$'
valid --pool-limit "$POOL_LIMIT" '^[1-9][0-9]?$'
valid --capture-count "$CAP_COUNT" '^[1-9][0-9]{0,7}$'
valid --capture-pps "$CAP_PPS" '^[1-9][0-9]{0,5}$'
valid --capture-wait "$CAP_WAIT" '^[0-9]{1,5}$'
valid --reboot-wait "$REBOOT_WAIT" '^[0-9]{1,5}$'
for f in "${CAPTURE_FEEDS[@]}"; do
    [[ $f =~ ^[A-Za-z][A-Za-z0-9_.-]{0,14}:[A-Za-z][A-Za-z0-9_.-]{0,14}:([0-9]{1,3}\.){3}[0-9]{1,3}/[0-9]{1,2}(:([0-9]{1,3}\.){3}[0-9]{1,3}/[0-9]{1,2})?$ ]] \
        || die "--capture-feed '$f' is not acceptable (BRIDGE:IF:CIDR, or BRIDGE:IF:CIDR:CIDR2 for the reboot proof)"
    case "$f" in *:198.18.*) die "--capture-feed '$f': 198.18.0.0/15 is the range capture keeps the links awake with — mark with another" ;; esac
done
installer_env_check
[ -n "$TEMPLATE" ] && [ "$TEMPLATE" = "$VMID" ] && die "--vmid and --template-vmid are the same — the template is never a clone target"
case "$SUB" in provision|storage|deploy|verify|capture|teardown|all) ;; *) die "unknown subcommand: $SUB (try --help)" ;; esac
# deploy ends every memory sample with timeout(1). Without it each sample
# would fail to start and read as unanswered, and --abort-silent would abort
# a healthy install — so deploy (and all, before it clones) refuses here.
case "$SUB" in
    deploy|all) command -v timeout >/dev/null 2>&1 \
        || die "timeout (coreutils) is not on this machine's PATH — $SUB ends every memory sample with it; without it each sample would read as unanswered. Install coreutils' timeout and rerun" ;;
esac
need_arg --pve "$PVE"; need_arg --pve-user "$PVE_USER"; need_arg --identity "$IDENTITY"; need_arg --vmid "$VMID"
{ [ -f "$IDENTITY" ] && [ -r "$IDENTITY" ]; } || die "--identity $IDENTITY: no such readable file on this machine"
head -1 "$IDENTITY" | grep -qE '^-----BEGIN [A-Z ]*PRIVATE KEY-----' \
    || die "--identity $IDENTITY is not a private key (give the key file itself, not its .pub)"
case "$SUB" in provision|all)
    need_arg --node "$NODE"; need_arg --template-vmid "$TEMPLATE"; need_arg --storage "$STORAGE"
    need_arg --bridge "$BRIDGE"; need_arg --sshkeys "$SSHKEYS"; need_arg --media-size "$MEDIA_SIZE"
    need_arg --nameserver "$NAMESERVER"; need_arg --searchdomain "$SEARCHDOMAIN"
    [ "$NAMESERVER" = "0.0.0.0" ] && die "--nameserver 0.0.0.0 is the unspecified address, not a resolver (give the bridge's host address, or loopback)"
    # without --guest-gw the bridge is the clone's whole world: a resolver off its subnet never answers
    case "$NAMESERVER" in 127.*) ;; *)
        [ -n "$GUEST_GW" ] || [ -z "$GUEST_IP" ] || in_cidr "$GUEST_IP" "$NAMESERVER" \
            || die "--nameserver $NAMESERVER is not on --guest-ip $GUEST_IP and there is no --guest-gw: the clone could never reach it (give the bridge's host address, or loopback)" ;;
    esac ;; esac
[ "${#CAPTURE_FEEDS[@]}" -eq 0 ] || case "$SUB" in capture|all) ;; *) die "--capture-feed is for capture (and all), not $SUB" ;; esac
[ "$MGMT_PING" = "0" ] || case "$SUB" in deploy|all) ;; *) die "--mgmt-ping is for deploy (and all), not $SUB: capture always pings" ;; esac
case "$SUB" in provision|storage|deploy|verify|capture|all) need_arg --guest-ip "$GUEST_IP"; need_arg --guest-user "$GUEST_USER" ;; esac
case "$SUB" in storage) need_arg --bundle "$BUNDLE" ;; esac
[ -z "$POOL_LIMIT" ] || case "$SUB" in provision|deploy|all) ;; *) die "--pool-limit is for provision, deploy and all, not $SUB" ;; esac
[ -z "$STORAGE_SCALE" ] || case "$SUB" in storage|all) ;; *) die "--storage-scale is for storage (and all), not $SUB" ;; esac
case "$SUB" in deploy|all) need_arg --bundle "$BUNDLE"; need_arg --install-conf "$INSTALL_CONF"; need_arg --media-mnt "$MEDIA_MNT" ;; esac
kit_init "r770-proxmox-e2e"
write_ssh_config
"cmd_$SUB"
