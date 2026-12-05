#!/usr/bin/env bats
# harness/r770-proxmox-e2e.sh: clone, deploy, verify, destroy — with ssh
# stubbed for both the hypervisor and the guest. No test reaches a Proxmox host,
# a VM or a guest; every VM below is a few files under $BATS_TEST_TMPDIR.
load helpers/stubs
load helpers/fixtures

setup() {
    kit_test_env
    SCRIPT="$BATS_TEST_DIRNAME/../harness/r770-proxmox-e2e.sh"
    export S="$BATS_TEST_TMPDIR/pve"; mkdir -p "$S"
    printf 'name: ubuntu-2404-tpl\ntemplate: 1\nmemory: 32768\nnet0: virtio=BC:24:11:00:00:01,bridge=vmbr9\nide2: local-lvm:vm-9000-cloudinit,media=cdrom\nscsi0: local-lvm:base-9000-disk-0,size=200G\n' > "$S/template.conf"
    printf 'vmbr9:\nvmbr8:\nvmbr0:eno1\n' > "$S/bridges"     # bridge:physical ports
    # ssh: the first non-option argument is the target — the per-run config's
    # alias "r770-e2e-pve" is the hypervisor, anything else the guest. Knobs: TAKEN (a VMID the cluster has), PVE_NODE,
    # STORAGE_RC, KEY_RC, DESTROY_KEEPS, GUEST_RC, CI_RC, PLAN_RC, RUN_RC,
    # VALIDATE_RC, FOREIGN_FS, RUN_HOLD, RELEASE_AT, SAMPLE_RC, MEMAVAIL_KB,
    # SAMPLE_RCS (one exit per sample, in order; 0 past the end), SAMPLE_HANG
    # (a sample that never answers), SAMPLE_PARTIAL (with SAMPLE_HANG: the
# MemAvailable line arrives, then nothing), PKILL_RC (the stop fails in the guest).
    # The guest's media mount is a real directory,
    # $S/media: what deploy streams, touches and tests there is on disk, so a
    # test can run the bundle's own verifier over the pushed tree.
    stub ssh '
echo "ssh $*" >> "$STUB_LOG"
while [ $# -gt 0 ]; do case "$1" in -o|-F) shift 2 ;; -*) shift ;; *) break ;; esac; done
tgt=$1; shift; cmd="$*"
if [ "$tgt" = r770-e2e-pve ]; then
    case "$cmd" in
        hostname)                     echo "${PVE_NODE:-pve1}" ;;
        "qm config 9000"*)            cat "$S/template.conf" ;;
        "qm config 9771"*)            [ -f "$S/vm.conf" ] || exit 2; cat "$S/vm.conf" ;;
        "pvesh get /cluster/nextid --vmid "*)
                                      id=${cmd##* }
                                      if [ -f "$S/vm.conf" ] || [ "$id" = "${TAKEN:-}" ]; then echo "400 Parameter verification failed. vmid: VM $id already exists" >&2; exit 2; fi
                                      echo "$id" ;;
        "pvesm status --storage "*)   [ "${STORAGE_RC:-0}" = 0 ] || exit "$STORAGE_RC"   # POOL_USED: the % column; POOL_BLANK: no row
                                      echo "Name Type Status Total Used Available %"
                                      [ "${POOL_BLANK:-0}" = 1 ] || echo "${cmd##* } lvmthin active 1000 64 936 ${POOL_USED:-6.44}%" ;;
        "pvesm list "*)               [ "${PVESM_LIST_RC:-0}" = 0 ] || { echo "storage does not exist" >&2; exit "$PVESM_LIST_RC"; }
                                      echo "Volid Format Type Size VMID"
                                      [ "${ORPHAN:-0}" = 1 ] && echo "local-lvm:vm-9771-disk-7 raw images 1073741824 9771"
                                      exit 0 ;;
        "test -r "*)                  exit "${KEY_RC:-0}" ;;
        "bash -s -- isolation "*)     cat > /dev/null; echo "${ISO:-0 1}"; exit 0 ;;   # forwarding, disable_ipv6
        "bash -s -- "*)               cat > /dev/null; br=${cmd##* }
                                      line=$(grep "^$br:" "$S/bridges") || { echo NOBRIDGE; exit 0; }
                                      printf "%s" "${line#*:}" | tr " " "\n"; exit 0 ;;
        "cat /sys/class/net/"*"/bridge/ageing_time") echo "${AGEING:-0}" ;;
        "ls /sys/class/net/"*"/brif") case "$cmd" in *vmbr8/brif) echo tap9771i1; [ "${TWO_TAPS:-0}" = 1 ] && echo tap9771i6 ;; *vmbr7/brif) echo tap9771i6 ;; esac; exit 0 ;;
        "cat /sys/class/net/tap"*"/statistics/tx_dropped") echo "${TAP_DROP:-0}" ;;
        "python3 - "*)                cat > "$S/sender.py"; [ "${SEND_RC:-0}" = 0 ] || { echo "PermissionError" >&2; exit "$SEND_RC"; }
                                      set -- $cmd; echo "sent ${SENT:-$5}" ;;
        "ping "*)                     echo "64 bytes from ${cmd##* }: icmp_seq=1 ttl=64 time=0.2 ms"
                                      [ "${PING_MISS:-0}" = 1 ] && echo "no answer yet for icmp_seq=2"
                                      [ "${PING_DEAD:-0}" = 1 ] && exit 1
                                      echo "64 bytes from ${cmd##* }: icmp_seq=3 ttl=64 time=0.2 ms" ;;
        "qm clone "*)                 prev=""; desc=""; for a in "$@"; do [ "$prev" = --description ] && desc=$a; prev=$a; done
                                      grep -E "^(memory|net[0-9]+|ide2):" "$S/template.conf" > "$S/vm.conf"
                                      printf "name: r770-e2e-9771\ndescription: %s\n" "$desc" >> "$S/vm.conf"
                                      echo stopped > "$S/state" ;;
        "qm set "*)                   [ "${QMSET_RC:-0}" = 0 ] || exit "$QMSET_RC"
                                      prev=""; for a in "$@"; do
                                          case "$prev" in
                                              --tags) echo "tags: $a" >> "$S/vm.conf" ;;
                                              --net0) sed -i "s|^net0: .*|net0: $a|" "$S/vm.conf" ;;
                                          esac; prev=$a; done ;;
        "qm start "*)                 echo running > "$S/state" ;;
        "qm status 9771")             [ -f "$S/vm.conf" ] || exit 2; echo "status: $(cat "$S/state")" ;;
        "qm stop "*)                  echo stopped > "$S/state" ;;
        "qm destroy "*)               [ "${DESTROY_KEEPS:-0}" = 1 ] || rm -f "$S/vm.conf" ;;
    esac
    exit 0
fi
case "$cmd" in
    true)                                     exit "${GUEST_RC:-0}" ;;
    "cloud-init status --wait")               exit "${CI_RC:-0}" ;;
    "lsblk -dnpo NAME,SERIAL")                printf "/dev/sda \n/dev/sdb r770e2emedia\n" ;;
    "lsblk -bdno SIZE /dev/sdb")              echo 214748364800 ;;
    "sudo blkid -p -o value -s TYPE /dev/sdb")
                                              [ "${FOREIGN_FS:-0}" = 1 ] && { echo xfs; exit 0; }
                                              [ -f "$S/fs" ] || exit 2; echo ext4 ;;
    "sudo blkid -p -o value -s LABEL /dev/sdb") [ -f "$S/fs" ] && echo R770E2E ;;
    "sudo test -e /mnt/r770-media/"*)         [ -e "$S/media/${cmd#sudo test -e /mnt/r770-media/}" ]; exit $? ;;
    "sudo mkfs.ext4 "*)                       touch "$S/fs" ;;
    "sudo tar -C /mnt/r770-media -xf -")      mkdir -p "$S/media"; tee "$S/bundle.tar" | tar -C "$S/media" -xf - ;;
    "sudo touch /mnt/r770-media/"*)           touch "$S/media/${cmd#sudo touch /mnt/r770-media/}" ;;
    "sudo rm -f /mnt/r770-media/"*)           rm -f "$S/media/${cmd#sudo rm -f /mnt/r770-media/}" ;;
    "sudo tee /etc/lab/install.conf >/dev/null") cat > "$S/install.conf" ;;
    "sudo cat /etc/lab/install.conf")         cat "$S/install.conf" ;;
    *MEMAVAIL_KB=*)                           # one memory sample; the RELEASE_AT-th lets a held installer finish
                                              n=$(( $(cat "$S/samples" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$S/samples"
                                              [ "$n" -lt "${RELEASE_AT:-1}" ] || touch "$S/release"
                                              if [ "${SAMPLE_HANG:-0}" = 1 ]; then    # sshd answered, the command never does
                                                  [ "${SAMPLE_PARTIAL:-0}" = 1 ] && echo "MEMAVAIL_KB=${MEMAVAIL_KB:-8388608}"
                                                  h=0; while [ "$h" -lt 30000000 ]; do h=$((h + 1)); done
                                                  touch "$S/sample-outlived"; exit 0
                                              fi
                                              if [ -n "${SAMPLE_RCS:-}" ]; then
                                                  set -- $SAMPLE_RCS; shift $((n - 1)) 2>/dev/null || set --
                                                  [ "${1:-0}" = 0 ] || exit "$1"
                                              fi
                                              [ "${SAMPLE_RC:-0}" = 0 ] || exit "$SAMPLE_RC"
                                              echo "MEMAVAIL_KB=${MEMAVAIL_KB:-8388608}"
                                              echo "Mem: 15991 7000 8991"; echo "4194304 123 java"
                                              echo "opensearch-1 6GiB / 16GiB 37.50%"; echo "Out of memory: Killed process 77 (java)" ;;
    "sudo lvs --noheadings -o lv_name ubuntu-vg0")   # storage: NO_VG, LVS_HAVE (names already there)
                                              [ "${NO_VG:-0}" = 1 ] && { echo "Volume group \"ubuntu-vg0\" not found" >&2; exit 5; }
                                              echo "  lv-var"; for l in ${LVS_HAVE:-}; do echo "  $l"; done ;;
    "sudo mkdir -p /var/tmp/r770-e2e-storage") mkdir -p "$S/storage" ;;
    "sudo tar -C /var/tmp/r770-e2e-storage -xf -") mkdir -p "$S/storage"; tar -C "$S/storage" -xf - ;;
    *"r770-phase3-run.sh check")              echo "== storage plan"; echo "CREATE  lv_pcap"; exit "${CHECK_RC:-0}" ;;
    *"r770-phase3-run.sh apply")              echo "DONE    lv_pcap mounted at /data/pcap"; exit "${APPLY_RC:-0}" ;;
    "findmnt -n -o SOURCE,FSTYPE,SIZE --mountpoint "*)
                                              m=${cmd##* }; case " ${UNMOUNTED:-} " in *" $m "*) exit 1 ;; esac
                                              echo "/dev/mapper/ubuntu--vg0-x xfs 14G" ;;
    *"pkill "*)                               [ "${PKILL_RC:-0}" = 0 ] || exit "$PKILL_RC"
                                              touch "$S/killed" ;;
    *"r770-install.sh plan "*)                exit "${PLAN_RC:-0}" ;;
    *"r770-install.sh run --yes "*)           # RUN_HOLD=1: the installer stays up until a sample releases it (or it is killed)
                                              echo "$$" > "$S/installer.pid"
                                              if [ "${RUN_HOLD:-0}" = 1 ]; then
                                                  n=0; while [ ! -e "$S/release" ]; do n=$((n + 1)); [ "$n" -lt 3000000 ] || { touch "$S/installer-outlived"; exit 97; }; done
                                              fi
                                              exit "${RUN_RC:-0}" ;;
    *"r770-capture-ports.sh apply --capture-ifs "*) echo "FAIL  ens18 carries an address — a capture port never has one"; exit "${REFUSE_RC:-1}" ;;
    "sudo test -e /etc/systemd/network/05-capture-"*) exit "${CAPFILE_RC:-1}" ;;
    "ip -o -4 addr show dev "*)               n=$(( $(cat "$S/snaps" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$S/snaps"
                                              echo "ens18 192.0.2.10/24"; echo up; echo "0f0f  /etc/netplan/50-cloud-init.yaml"
                                              [ "$n" -ge "${SNAP_DRIFT_AT:-99}" ] && echo "default via 192.0.2.254 dev ens18"; exit 0 ;;
    "cat /sys/class/net/"*"/statistics/rx_packets") n=$(cat "$S/rx" 2>/dev/null || echo 1000); echo "$n"; echo $((n + ${RX_STEP:-30000})) > "$S/rx" ;;
    "sudo sed -n s/^PCAP_ROTATE_MINUTES=//p "*) echo "${ROTATE:-10}" ;;
    "date +%s")                               echo 1700000000 ;;
    "sudo systemctl reboot")                  touch "$S/rebooted"; exit 255 ;;
    "systemctl is-active gns3")               echo "${GNS3_STATE:-active}" ;;
    *"r770-validate.sh --area capture "*)     n=$(( $(cat "$S/lookups" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$S/lookups"
                                              if [ "$n" -lt "${FOUND_AT:-1}" ]; then echo "FAIL  capture/marker x arkime: 0 session(s)"; exit 1; fi
                                              echo "PASS  capture/marker x arkime: 9 session(s)"; exit 0 ;;
    *"r770-validate.sh --area network --mgmt-if "*) exit "${NETWORK_RC:-0}" ;;
    *"r770-validate.sh --help")               echo "--mgmt-if IF"; [ "${OLD_VALIDATE:-0}" = 1 ] || echo "--mgmt-peer IP" ;;
    *"r770-validate.sh "*)                    exit "${VALIDATE_RC:-0}" ;;
    "sudo find /var/tmp/r770-e2e-verify -name *.md") [ "${NO_REPORT:-0}" = 1 ] || echo /var/tmp/r770-e2e-evidence/verify/validation-x.md ;;
    "sudo tar -C /var/tmp -cf - r770-e2e-"*)  echo "guest evidence" ;;
esac
exit 0'
    stub sleep 'exit 0'
    BUNDLE="$BATS_TEST_TMPDIR/media/bundle-fixture"; make_bundle "$BUNDLE"
    CONF="$BATS_TEST_TMPDIR/install.conf"
    printf '# from discover on a clone\nCAPTURE_IFS="lab_mirror0 ens20"\nLAB_BRIDGE=br-lab\nMGMT_IF=ens18\nMGMT_CIDR=192.0.2.0/24\nBUNDLE=\nMEDIA=\nDEVICE=\n' > "$CONF"
    MARKER="$KIT_EVIDENCE_DIR/r770-proxmox-e2e-pve-9771.run"
    SSHCFG="$KIT_EVIDENCE_DIR/r770-proxmox-e2e-pve-9771.ssh_config"
    # the dedicated key's private half, on the operator's machine (a fixture: never a real key)
    KEY="$BATS_TEST_TMPDIR/keys/e2e_agent"; mkdir -p "${KEY%/*}"
    printf -- '-----BEGIN OPENSSH %s KEY-----
fixture-key-material
-----END OPENSSH %s KEY-----
' PRIVATE PRIVATE > "$KEY"
    printf 'ssh-ed25519 AAAAfixture e2e
' > "$KEY.pub"
    PV=(--pve pve --pve-user root --identity "$KEY" --node pve1 --template-vmid 9000 --vmid 9771 --storage local-lvm --bridge vmbr9
        --guest-ip 192.0.2.10/24 --guest-user lab --sshkeys /root/e2e.pub --media-size 200 --boot-wait 0
        --nameserver 192.0.2.1 --searchdomain lab)
    TD=(--pve pve --pve-user root --identity "$KEY" --vmid 9771)
    GU=(--pve pve --pve-user root --identity "$KEY" --vmid 9771 --guest-ip 192.0.2.10/24 --guest-user lab)
    DP=("${GU[@]}" --bundle "$BUNDLE" --install-conf "$CONF" --media-mnt /mnt/r770-media)
    ST=("${GU[@]}" --bundle "$BUNDLE")
    cd "$BATS_TEST_TMPDIR"
}
e2e() { kit_run "$SCRIPT" "$@"; }
# own_vm — a clone this machine provisioned: marker + matching tag and description
own_vm() {
    mkdir -p "$KIT_EVIDENCE_DIR"; echo "20261120150000-4242" > "$MARKER"
    printf 'name: r770-e2e-9771\nnet0: virtio=BC:24:11:00:00:09,bridge=vmbr9\ntags: r770-e2e\ndescription: r770-e2e-run=20261120150000-4242\n' > "$S/vm.conf"
    echo "${1:-running}" > "$S/state"
}
# kit_in_bundle — the bundle carries the kit, storage scripts included, as a real cut does
kit_in_bundle() {
    mkdir -p "$BUNDLE/kit/scripts/lib"
    cp "$BATS_TEST_DIRNAME/../scripts/r770-phase3-run.sh" "$BATS_TEST_DIRNAME/../scripts/r770-storage-apply.sh" "$BUNDLE/kit/scripts/"
    cp "$BATS_TEST_DIRNAME/../scripts/lib/common.sh" "$BUNDLE/kit/scripts/lib/"
}
r770_template() { echo 'cicustom: vendor=local:snippets/r770-e2e-vendor-r770.yaml' >> "$S/template.conf"; }
guest_calls() { grep -E '^ssh .* lab@192\.0\.2\.10 ' "$STUB_LOG"; }
changed() { grep -E 'pve qm (clone|set|start|stop|destroy) ' "$STUB_LOG"; }

# ── refusals before anything is sent ────────────────────────────────────────

@test "a missing or malformed value is refused before any ssh" {
    run e2e teardown --vmid 9771
    [ "$status" -eq 1 ]; [[ "$output" == *"needs --pve"* ]]
    run e2e provision "${PV[@]}" --vmid '9771;reboot'
    [ "$status" -eq 1 ]; [[ "$output" == *"--vmid"* ]]
    run e2e provision "${PV[@]}" --guest-ip 192.0.2.300/24
    [ "$status" -eq 1 ]; [[ "$output" == *"--guest-ip"* ]]
    run e2e provision "${PV[@]}" --sshkeys 'key; rm -rf /'
    [ "$status" -eq 1 ]; [[ "$output" == *"--sshkeys"* ]]
    run e2e provision "${PV[@]}" --vmid 9000
    [ "$status" -eq 1 ]; [[ "$output" == *"template is never a clone target"* ]]
    for f in --node --template-vmid --storage --bridge --sshkeys --media-size --nameserver --searchdomain; do
        args=(); skipnext=0
        for a in "${PV[@]}"; do
            if [ "$skipnext" = 1 ]; then skipnext=0; continue; fi
            [ "$a" = "$f" ] && { skipnext=1; continue; }
            args+=("$a")
        done
        run e2e provision "${args[@]}"
        [ "$status" -eq 1 ]; [[ "$output" == *"needs $f"* ]]
    done
    run e2e deploy "${GU[@]}" --bundle "$BUNDLE" --media-mnt /mnt/r770-media
    [ "$status" -eq 1 ]; [[ "$output" == *"needs --install-conf"* ]]
    ! grep -q '^ssh' "$STUB_LOG"
}

@test "the clone's resolver is the operator's: off the guest's subnet without --guest-gw, or malformed, is refused before any ssh" {
    # an unset nameserver/searchdomain makes Proxmox copy the HOST's resolv.conf into the clone
    run e2e provision "${PV[@]}" --nameserver 198.51.100.1
    [ "$status" -eq 1 ]; [[ "$output" == *"--nameserver 198.51.100.1 is not on --guest-ip 192.0.2.10/24"* ]]
    # a /32 guest has no neighbour: only its own address or loopback is on its subnet
    run e2e provision "${PV[@]}" --guest-ip 192.0.2.10/32
    [ "$status" -eq 1 ]; [[ "$output" == *"--nameserver 192.0.2.1 is not on --guest-ip 192.0.2.10/32"* ]]
    # the unspecified address is no resolver, with or without a gateway
    for gw in "" "--guest-gw 192.0.2.254"; do
        # shellcheck disable=SC2086
        run e2e provision "${PV[@]}" --nameserver 0.0.0.0 $gw
        [ "$status" -eq 1 ]; [[ "$output" == *"--nameserver 0.0.0.0 is the unspecified address"* ]]
    done
    run e2e provision "${PV[@]}" --nameserver '192.0.2.1;reboot'
    [ "$status" -eq 1 ]; [[ "$output" == *"--nameserver"* ]]
    run e2e provision "${PV[@]}" --nameserver 192.0.2.256
    [ "$status" -eq 1 ]; [[ "$output" == *"--nameserver"* ]]
    for d in 'lab;reboot' '-lab' 'lab.' 'la b' 'a..b'; do
        run e2e provision "${PV[@]}" --searchdomain "$d"
        [ "$status" -eq 1 ]; [[ "$output" == *"--searchdomain"* ]]
    done
    ! grep -q '^ssh' "$STUB_LOG"
}

@test "provision passes --nameserver and --searchdomain to qm set: loopback, and an off-subnet one when --guest-gw routes to it" {
    run e2e provision "${PV[@]}" --nameserver 127.0.0.1 --searchdomain e2e.lab
    echo "$output"; [ "$status" -eq 0 ]
    grep -q -- '--ipconfig0 ip=192.0.2.10/24 --nameserver 127.0.0.1 --searchdomain e2e.lab --ciuser lab ' "$STUB_LOG"
    rm -f "$S/vm.conf"
    run e2e provision "${PV[@]}" --guest-gw 192.0.2.254 --nameserver 198.51.100.53
    echo "$output"; [ "$status" -eq 0 ]
    grep -q -- '--ipconfig0 ip=192.0.2.10/24,gw=192.0.2.254 --nameserver 198.51.100.53 --searchdomain lab ' "$STUB_LOG"
}

@test "the help prints the whole header" {
    run e2e --help
    [ "$status" -eq 0 ]; [[ "$output" == *"provision"* && "$output" == *"Evidence from the guest is pulled back"* ]]
}

# ── provision ───────────────────────────────────────────────────────────────

@test "provision refuses a VMID the cluster already has, and clones nothing" {
    TAKEN=9771 run e2e provision "${PV[@]}"
    echo "$output"; [ "$status" -eq 1 ]
    [[ "$output" == *"VMID 9771 is not free"*"already exists"* ]]
    run changed; [ "$status" -ne 0 ]
    [ ! -e "$MARKER" ]
}

@test "provision refuses the wrong node, a non-template, a template without cloud-init, an inactive storage, an unreadable key" {
    PVE_NODE=pve2 run e2e provision "${PV[@]}"
    [ "$status" -eq 1 ]; [[ "$output" == *"is node 'pve2', not 'pve1'"* ]]
    sed -i '/^template:/d' "$S/template.conf"
    run e2e provision "${PV[@]}"
    [ "$status" -eq 1 ]; [[ "$output" == *"is not a template"* ]]
    echo 'template: 1' >> "$S/template.conf"; sed -i '/cloudinit/d' "$S/template.conf"
    run e2e provision "${PV[@]}"
    [ "$status" -eq 1 ]; [[ "$output" == *"no cloud-init drive"* ]]
    echo 'ide2: local-lvm:vm-9000-cloudinit,media=cdrom' >> "$S/template.conf"
    STORAGE_RC=1 run e2e provision "${PV[@]}"
    [ "$status" -eq 1 ]; [[ "$output" == *"storage 'local-lvm' is not active"* ]]
    KEY_RC=1 run e2e provision "${PV[@]}"
    [ "$status" -eq 1 ]; [[ "$output" == *"not a readable file on pve"* ]]
    echo 'scsi9: local-lvm:vm-9000-disk-9,size=1G' >> "$S/template.conf"
    run e2e provision "${PV[@]}"
    [ "$status" -eq 1 ]; [[ "$output" == *"already uses scsi9"* ]]
    run changed; [ "$status" -ne 0 ]
}

@test "provision refuses a --bridge with a physical port, or one that does not exist" {
    run e2e provision "${PV[@]}" --bridge vmbr0
    echo "$output"; [ "$status" -eq 1 ]
    [[ "$output" == *"FAIL  "*"vmbr0 has physical port(s) eno1"* ]]
    run e2e provision "${PV[@]}" --bridge vmbr7
    [ "$status" -eq 1 ]; [[ "$output" == *"FAIL  "*"vmbr7 does not exist"* ]]
    run changed; [ "$status" -ne 0 ]
}

@test "provision re-reads the bridge's isolation and refuses forwarding, IPv6, or an unreadable value before cloning" {
    ISO="1 1" run e2e provision "${PV[@]}"
    echo "$output"; [ "$status" -eq 1 ]
    [[ "$output" == *"FAIL  --bridge: bridge vmbr9 forwards IPv4 on pve (net.ipv4.conf.vmbr9.forwarding=1)"*"r770-proxmox-prep.sh bridge"* ]]
    ISO="0 0" run e2e provision "${PV[@]}"
    [ "$status" -eq 1 ]; [[ "$output" == *"FAIL  --bridge: bridge vmbr9 has IPv6 on (net.ipv6.conf.vmbr9.disable_ipv6=0)"* ]]
    ISO="? 1" run e2e provision "${PV[@]}"
    [ "$status" -eq 1 ]; [[ "$output" == *"FAIL  --bridge: cannot read net.ipv4.conf.vmbr9.forwarding on pve"* ]]
    run changed; [ "$status" -ne 0 ]
    [ ! -e "$MARKER" ]
    ISO="0 none" run e2e provision "${PV[@]}" --dry-run   # no IPv6 on the host at all is fine
    echo "$output"; [ "$status" -eq 0 ]; [[ "$output" == *"PASS  --bridge: bridge vmbr9 does not forward"* ]]
}

@test "the clone is gated: unattended without --yes, the gate is shown and nothing is cloned" {
    KIT_YES=0 run e2e provision "${PV[@]}"
    echo "$output"; [ "$status" -eq 1 ]
    [[ "$output" == *"GATE: full clone of template 9000 as VM 9771"* ]]
    [[ "$output" == *"-- current --"*"name: ubuntu-2404-tpl"*"-- proposed --"*"qm clone 9000 9771 --full 1"*"-- rollback --"*"teardown --pve pve --pve-user root --identity $KEY --vmid 9771"* ]]
    [[ "$output" == *"-- proposed --"*"qm set 9771 "*"--ipconfig0 ip=192.0.2.10/24 --nameserver 192.0.2.1 --searchdomain lab "*"-- rollback --"* ]]
    run changed; [ "$status" -ne 0 ]
    [ ! -e "$MARKER" ]
}

@test "provision with --yes: marker first, full clone stamped with tag and run id, media disk by serial, bridges proven, then start" {
    run e2e provision "${PV[@]}"
    echo "$output"; [ "$status" -eq 0 ]
    id=$(cat "$MARKER")
    grep -q "pve qm clone 9000 9771 --full 1 --name r770-e2e-9771 --description r770-e2e-run=$id --storage local-lvm$" "$STUB_LOG"
    grep -q 'pve qm set 9771 --tags r770-e2e --net0 virtio,bridge=vmbr9 --ipconfig0 ip=192.0.2.10/24 --nameserver 192.0.2.1 --searchdomain lab --ciuser lab --sshkeys /root/e2e.pub --scsi9 local-lvm:200,serial=r770e2emedia$' "$STUB_LOG"
    seq=$(grep -oE 'qm (clone|set|start)|bash -s -- (isolation )?vmbr9' "$STUB_LOG" | tr '\n' ' ')
    [ "$seq" = "bash -s -- vmbr9 bash -s -- isolation vmbr9 qm clone qm set bash -s -- vmbr9 bash -s -- isolation vmbr9 qm start " ]
    [[ "$output" == *"PASS  --bridge: bridge vmbr9 does not forward"* ]]
    [[ "$output" == *"PASS  guest answers on lab@192.0.2.10"* && "$output" == *"PASS  cloud-init finished"* ]]
}

@test "provision does not start a clone whose template NIC sits on a bridge with a physical port" {
    echo 'net1: virtio=BC:24:11:00:00:02,bridge=vmbr0' >> "$S/template.conf"
    run e2e provision "${PV[@]}"
    echo "$output"; [ "$status" -eq 1 ]
    [[ "$output" == *"FAIL  VM 9771 NIC: bridge vmbr0 has physical port(s) eno1"* && "$output" == *"NOT started"* ]]
    ! grep -q 'pve qm start' "$STUB_LOG"
    [ -s "$MARKER" ]   # the clone exists and is still this run's to tear down
}

@test "provision with --guest-gw adds the gateway; a guest that never answers is a FAIL" {
    GUEST_RC=255 run e2e provision "${PV[@]}" --guest-gw 192.0.2.1
    echo "$output"; [ "$status" -eq 1 ]
    grep -q -- '--ipconfig0 ip=192.0.2.10/24,gw=192.0.2.1 ' "$STUB_LOG"
    [[ "$output" == *"FAIL  guest lab@192.0.2.10 did not answer ssh within 0s"* ]]
}

@test "cloud-init: 2 is a WARN, anything else but 0 a FAIL" {
    CI_RC=2 run e2e provision "${PV[@]}"
    [ "$status" -eq 2 ]; [[ "$output" == *"WARN  cloud-init"* ]]
    rm -f "$S/vm.conf"
    CI_RC=1 run e2e provision "${PV[@]}"
    [ "$status" -eq 1 ]; [[ "$output" == *"FAIL  cloud-init did not finish cleanly"* ]]
}

@test "provision --dry-run reads, but clones, sets and starts nothing, and writes no marker" {
    run e2e provision "${PV[@]}" --dry-run
    echo "$output"; [ "$status" -eq 0 ]
    [[ "$output" == *"DRY-RUN: ssh"*"qm clone 9000 9771 --full 1"* && "$output" == *"DRY-RUN: ssh"*"qm start 9771"* ]]
    run changed; [ "$status" -ne 0 ]
    [ ! -e "$MARKER" ]
}

# ── ownership and teardown ──────────────────────────────────────────────────

@test "teardown refuses a VM this machine did not provision: no marker, another run id, a run id only as a substring, a template" {
    own_vm; rm -f "$MARKER"
    run e2e teardown "${TD[@]}"
    [ "$status" -eq 1 ]; [[ "$output" == *"no run marker"* ]]
    own_vm; echo "20990101000000-1" > "$MARKER"
    run e2e teardown "${TD[@]}"
    [ "$status" -eq 1 ]; [[ "$output" == *"is not exactly r770-e2e-run=20990101000000-1"* ]]
    own_vm; sed -i 's/^description: .*/description: r770-e2e-run=20261120150000-42420/' "$S/vm.conf"
    run e2e teardown "${TD[@]}"
    [ "$status" -eq 1 ]; [[ "$output" == *"is not exactly"* ]]
    own_vm; sed -i 's/^description: .*/description: x r770-e2e-run=20261120150000-4242/' "$S/vm.conf"
    run e2e teardown "${TD[@]}"
    [ "$status" -eq 1 ]; [[ "$output" == *"is not exactly"* ]]
    own_vm; echo 'template: 1' >> "$S/vm.conf"
    run e2e teardown "${TD[@]}"
    [ "$status" -eq 1 ]; [[ "$output" == *"is a template"* ]]
    own_vm; echo 'not-a-run-id' > "$MARKER"
    run e2e teardown "${TD[@]}"
    [ "$status" -eq 1 ]; [[ "$output" == *"does not hold a run id"* ]]
    run changed; [ "$status" -ne 0 ]
}

@test "a clone whose qm set failed is still removable: no tag is a WARN, the run id in its description decides" {
    QMSET_RC=5 run e2e provision "${PV[@]}"
    echo "$output"; [ "$status" -eq 1 ]
    [[ "$output" == *"qm set failed"*"teardown --pve pve --pve-user root --identity $KEY --vmid 9771"* ]]
    ! grep -q '^tags:' "$S/vm.conf"
    run e2e teardown "${TD[@]}"
    echo "$output"; [ "$status" -eq 2 ]
    [[ "$output" == *"WARN  VM 9771 is this run's clone"*"lacks the tag r770-e2e"* && "$output" == *"PASS  VM 9771 no longer exists"* ]]
    [ ! -e "$S/vm.conf" ]
}

@test "the description's '=' may come back percent-encoded" {
    own_vm; sed -i 's/^description: r770-e2e-run=/description: r770-e2e-run%3D/' "$S/vm.conf"
    run e2e teardown "${TD[@]}"
    [ "$status" -eq 0 ]; [[ "$output" == *"PASS  VM 9771 no longer exists"* ]]
}

@test "pvesm list failing is never read as 'no volume': provision refuses, teardown FAILs the leftover check" {
    PVESM_LIST_RC=2 run e2e provision "${PV[@]}"
    echo "$output"; [ "$status" -eq 1 ]
    [[ "$output" == *"cannot list storage local-lvm's volumes"*"storage does not exist"* ]]
    [[ "$output" != *"holds no volume"* ]]
    run changed; [ "$status" -ne 0 ]
    own_vm; printf 'local-lvm
' >> "$MARKER"
    PVESM_LIST_RC=2 run e2e teardown "${TD[@]}"
    echo "$output"; [ "$status" -eq 1 ]
    [[ "$output" == *"FAIL  could not list storage local-lvm after the destroy"* && "$output" != *"holds no volume"* ]]
}

@test "provision refuses when the storage already holds a volume of that VMID; teardown names such leftovers and deletes none" {
    ORPHAN=1 run e2e provision "${PV[@]}"
    [ "$status" -eq 1 ]; [[ "$output" == *"already holds volume(s) of VMID 9771 (local-lvm:vm-9771-disk-7"* ]]
    run changed; [ "$status" -ne 0 ]
    own_vm; printf 'local-lvm
' >> "$MARKER"
    ORPHAN=1 run e2e teardown "${TD[@]}"
    echo "$output"; [ "$status" -eq 2 ]
    [[ "$output" == *"WARN  storage local-lvm still holds volume(s) of VMID 9771: local-lvm:vm-9771-disk-7 — not removed"* ]]
    ! grep -q 'pvesm free' "$STUB_LOG"
    run grep -c 'destroy-unreferenced-disks 1' "$STUB_LOG"; [ "$output" = 0 ]
}

@test "teardown is gated: unattended without --yes, nothing is stopped or destroyed" {
    own_vm
    KIT_YES=0 run e2e teardown "${TD[@]}"
    echo "$output"; [ "$status" -eq 1 ]
    [[ "$output" == *"GATE: destroy VM 9771"*"-- current --"*"is running"*"tags: r770-e2e"*"-- proposed --"*"qm destroy 9771 --purge 1"*"-- rollback --"* ]]
    run changed; [ "$status" -ne 0 ]
}

@test "teardown --yes stops, destroys with --purge, proves the VM is gone, and clears the marker" {
    own_vm
    run e2e teardown "${TD[@]}"
    echo "$output"; [ "$status" -eq 0 ]
    grep -q 'pve qm stop 9771$' "$STUB_LOG"
    grep -q 'pve qm destroy 9771 --purge 1 --destroy-unreferenced-disks 0$' "$STUB_LOG"
    [[ "$output" == *"PASS  VM 9771 no longer exists"* ]]
    [ ! -e "$MARKER" ]
}

@test "teardown FAILs when the VM is still there after qm destroy, and keeps the marker" {
    own_vm stopped
    DESTROY_KEEPS=1 run e2e teardown "${TD[@]}"
    [ "$status" -eq 1 ]; [[ "$output" == *"FAIL  VM 9771 still exists"* ]]
    ! grep -q 'pve qm stop' "$STUB_LOG"   # already stopped
    [ -s "$MARKER" ]
}

# ── deploy ──────────────────────────────────────────────────────────────────

@test "deploy refuses an install.conf that sets BUNDLE, MEDIA or DEVICE, and a VM that is not this run's" {
    own_vm
    sed -i 's|^DEVICE=$|DEVICE=/dev/sdz|' "$CONF"
    run e2e deploy "${DP[@]}"
    [ "$status" -eq 1 ]; [[ "$output" == *"--install-conf sets DEVICE"* ]]
    sed -i 's|^DEVICE=.*|DEVICE=|' "$CONF"; rm -f "$MARKER"
    run e2e deploy "${DP[@]}"
    [ "$status" -eq 1 ]; [[ "$output" == *"no run marker"* ]]
    ! grep -q 'lab@' "$STUB_LOG"
}

@test "deploy: the media disk found by serial, formatted, the bundle streamed on, remounted read-only, install.conf filled, plan then run" {
    own_vm
    run e2e deploy "${DP[@]}"
    echo "$output"; [ "$status" -eq 0 ]
    grep -q 'lab@192.0.2.10 sudo mkfs.ext4 -q -L R770E2E /dev/sdb$' "$STUB_LOG"
    tar -tf "$S/bundle.tar" | grep -q '^bundle-fixture/r770-bundle.sh$'
    grep -q 'lab@192.0.2.10 sudo mount -o ro /dev/sdb /mnt/r770-media$' "$STUB_LOG"
    grep -qx 'CAPTURE_IFS="lab_mirror0 ens20"' "$S/install.conf"
    grep -qx 'BUNDLE=/mnt/r770-media/bundle-fixture' "$S/install.conf"
    grep -qx 'MEDIA=/mnt/r770-media' "$S/install.conf"
    grep -qx 'DEVICE=/dev/sdb' "$S/install.conf"
    [ "$(grep -c '^DEVICE=' "$S/install.conf")" -eq 1 ]
    seq=$(grep -oE 'r770-install.sh (plan|run --yes)' "$STUB_LOG" | tr '\n' ' ')
    [ "$seq" = "r770-install.sh plan r770-install.sh run --yes " ]
    grep -q 'sudo env KIT_EVIDENCE_DIR=/var/tmp/r770-e2e-evidence /mnt/r770-media/bundle-fixture/kit/scripts/r770-install.sh run --yes --conf /etc/lab/install.conf' "$STUB_LOG"
    [[ "$output" == *"PASS  installer run: INSTALLED"* ]]
    ls "$KIT_EVIDENCE_DIR"/r770-proxmox-e2e-9771-deploy-*.tar
}

@test "deploy is re-entrant: a pushed bundle is not pushed or formatted again" {
    own_vm
    run e2e deploy "${DP[@]}"
    [ "$status" -eq 0 ]
    : > "$STUB_LOG"
    run e2e deploy "${DP[@]}"
    [ "$status" -eq 0 ]; [[ "$output" == *"already on the media"* ]]
    ! grep -qE 'mkfs|tar -C /mnt/r770-media -xf' "$STUB_LOG"
}

# The installer's plan runs the bundle's own verifier over the media, and that
# verifier FAILs any file the manifest does not list. So the tree deploy leaves
# on the media is put through the REAL verifier here, not the fixture's stub.
real_verifier_bundle() {
    local f
    stage_manual "$BUNDLE"
    rm "$BUNDLE/r770-bundle.sh" "$BUNDLE/MANIFEST.sha256"
    cp "$BATS_TEST_DIRNAME/../staging/r770-bundle.sh" "$BUNDLE/"
    for f in $(sed -n 's/^KIT_REQUIRED_FILES=(\(.*\))$/\1/p' "$BUNDLE/r770-bundle.sh"); do
        mkdir -p "$BUNDLE/kit/$(dirname "$f")"; echo '#!/bin/sh' > "$BUNDLE/kit/$f"
    done
    kit_run "$BUNDLE/r770-bundle.sh" manifest "$BUNDLE"
    kit_run "$BUNDLE/r770-bundle.sh" verify "$BUNDLE" --strict
}

@test "deploy leaves a bundle the real verifier still passes: the push marker is on the media, outside the bundle root" {
    own_vm; real_verifier_bundle
    run e2e deploy "${DP[@]}"
    echo "$output"; [ "$status" -eq 0 ]
    run kit_run "$S/media/bundle-fixture/r770-bundle.sh" verify "$S/media/bundle-fixture" --strict
    echo "$output"; [ "$status" -eq 0 ]
    [[ "$output" == *"no unmanifested files"* ]]
    [ -e "$S/media/.r770-e2e-pushed-bundle-fixture" ]
    [ -z "$(find "$S/media/bundle-fixture" -name '.r770-e2e-pushed*')" ]
}

@test "deploy onto media an earlier harness marked inside the bundle root: pushed again, the stray marker removed, the verifier passes" {
    own_vm; real_verifier_bundle
    touch "$S/fs"; mkdir -p "$S/media"; cp -a "$BUNDLE" "$S/media/"; touch "$S/media/bundle-fixture/.r770-e2e-pushed"
    run kit_run "$S/media/bundle-fixture/r770-bundle.sh" verify "$S/media/bundle-fixture" --strict
    [ "$status" -eq 1 ]; [[ "$output" == *".r770-e2e-pushed"* ]]
    run e2e deploy "${DP[@]}"
    echo "$output"; [ "$status" -eq 0 ]
    grep -q 'tar -C /mnt/r770-media -xf -' "$STUB_LOG"
    [ -e "$S/media/.r770-e2e-pushed-bundle-fixture" ]
    [ ! -e "$S/media/bundle-fixture/.r770-e2e-pushed" ]
    run kit_run "$S/media/bundle-fixture/r770-bundle.sh" verify "$S/media/bundle-fixture" --strict
    echo "$output"; [ "$status" -eq 0 ]
}

@test "deploy never formats a disk holding someone else's filesystem" {
    own_vm
    FOREIGN_FS=1 run e2e deploy "${DP[@]}"
    [ "$status" -eq 1 ]; [[ "$output" == *"refusing to format it"* ]]
    ! grep -q 'mkfs' "$STUB_LOG"
}

@test "deploy: plan's first-install warnings are a WARN, a refusing plan stops before run, a failing run is a FAIL; evidence is pulled every time" {
    own_vm
    PLAN_RC=2 run e2e deploy "${DP[@]}"
    [ "$status" -eq 2 ]; [[ "$output" == *"WARN  installer plan: READY WITH WARNINGS"* ]]
    : > "$STUB_LOG"
    PLAN_RC=1 run e2e deploy "${DP[@]}"
    [ "$status" -eq 1 ]; [[ "$output" == *"FAIL  installer plan refused"* ]]
    ! grep -q 'r770-install.sh run' "$STUB_LOG"
    grep -q 'sudo tar -C /var/tmp -cf - r770-e2e-evidence' "$STUB_LOG"
    RUN_RC=1 run e2e deploy "${DP[@]}"
    [ "$status" -eq 1 ]; [[ "$output" == *"FAIL  installer run stopped"* ]]
}

# ── verify ──────────────────────────────────────────────────────────────────

@test "verify runs the installed bundle's r770-validate.sh with the interfaces read from the guest's install.conf" {
    own_vm
    printf 'CAPTURE_IFS="lab_mirror0 ens20"\nLAB_BRIDGE=br-lab\nMGMT_IF=ens18\nMGMT_CIDR=192.0.2.0/24\nBUNDLE=/mnt/r770-media/bundle-fixture\n' > "$S/install.conf"
    run e2e verify "${GU[@]}"
    echo "$output"; [ "$status" -eq 0 ]
    grep -qF "/srv/bundles/bundle-fixture/kit/scripts/r770-validate.sh --area host --area network --area portal --area airgap --mgmt-if ens18 --mgmt-cidr 192.0.2.0/24 --capture-ifs 'lab_mirror0 ens20' --lab-bridge br-lab --out /var/tmp/r770-e2e-verify --non-interactive" "$STUB_LOG"
    ! grep -q -- '--mgmt-peer' "$STUB_LOG"
    run e2e verify "${GU[@]}" --mgmt-peer 192.0.2.1
    grep -qF -- "--lab-bridge br-lab --mgmt-peer 192.0.2.1 --out" "$STUB_LOG"
    VALIDATE_RC=2 run e2e verify "${GU[@]}"
    [ "$status" -eq 2 ]
    VALIDATE_RC=1 run e2e verify "${GU[@]}"
    [ "$status" -eq 1 ]; [[ "$output" == *"FAIL  r770-validate.sh: at least one FAIL"* ]]
    VALIDATE_RC=1 NO_REPORT=1 run e2e verify "${GU[@]}"
    [ "$status" -eq 1 ]; [[ "$output" == *"FAIL  r770-validate.sh did not run"* ]]
}

@test "verify passes --mgmt-peer only when the bundle's validate lists it; an older one is a SKIP, never a pass" {
    own_vm
    printf 'CAPTURE_IFS="lab_mirror0 ens20"\nLAB_BRIDGE=br-lab\nMGMT_IF=ens18\nMGMT_CIDR=192.0.2.0/24\nBUNDLE=/mnt/r770-media/bundle-fixture\n' > "$S/install.conf"
    OLD_VALIDATE=1 run e2e verify "${GU[@]}" --mgmt-peer 192.0.2.1
    echo "$output"; [ "$status" -eq 0 ]
    [[ "$output" == *"SKIP  mgmt reachability: this bundle's r770-validate.sh predates --mgmt-peer"* ]]
    ! grep -q -- '--mgmt-peer 192.0.2.1' "$STUB_LOG"
}

@test "verify refuses a guest install.conf value that is not shell-safe, and one with a key missing" {
    own_vm
    printf 'CAPTURE_IFS="lab_mirror0;reboot"\nLAB_BRIDGE=br-lab\nMGMT_IF=ens18\nMGMT_CIDR=192.0.2.0/24\nBUNDLE=/mnt/r770-media/b\n' > "$S/install.conf"
    run e2e verify "${GU[@]}"
    [ "$status" -eq 1 ]; [[ "$output" == *"CAPTURE_IFS"* ]]
    printf 'LAB_BRIDGE=br-lab\nMGMT_IF=ens18\nMGMT_CIDR=192.0.2.0/24\nBUNDLE=/mnt/r770-media/b\n' > "$S/install.conf"
    run e2e verify "${GU[@]}"
    [ "$status" -eq 1 ]; [[ "$output" == *"lacks one of"* ]]
    ! grep -q 'r770-validate.sh' "$STUB_LOG"
}

# ── all ─────────────────────────────────────────────────────────────────────

@test "all, clean: provision, deploy, verify, then teardown; the VM is gone and every phase PASSes" {
    run e2e all "${PV[@]}" --bundle "$BUNDLE" --install-conf "$CONF" --media-mnt /mnt/r770-media
    echo "$output"; [ "$status" -eq 0 ]
    for p in provision deploy verify teardown; do [[ "$output" == *"PASS  phase $p"* ]]; done
    seq=$(grep -oE 'qm (clone|start|destroy)|r770-install.sh run|r770-validate.sh' "$STUB_LOG" | tr '\n' ' ')
    [ "$seq" = "qm clone qm start r770-install.sh run r770-validate.sh qm destroy " ]
    [ ! -e "$S/vm.conf" ]; [ ! -e "$MARKER" ]
}

@test "all tears the clone down even when deploy fails; verify is skipped when the installer never started" {
    PLAN_RC=1 run e2e all "${PV[@]}" --bundle "$BUNDLE" --install-conf "$CONF" --media-mnt /mnt/r770-media
    echo "$output"; [ "$status" -eq 1 ]
    [[ "$output" == *"FAIL  phase deploy"* && "$output" == *"SKIP  phase verify"* && "$output" == *"PASS  phase teardown"* ]]
    ! grep -q 'r770-validate.sh' "$STUB_LOG"
    grep -q 'pve qm destroy 9771 --purge 1' "$STUB_LOG"
    [ ! -e "$S/vm.conf" ]
}

@test "all: an installer that started and then failed is still verified, as a partial install, before teardown" {
    RUN_RC=1 run e2e all "${PV[@]}" --bundle "$BUNDLE" --install-conf "$CONF" --media-mnt /mnt/r770-media
    echo "$output"; [ "$status" -eq 1 ]
    [[ "$output" == *"FAIL  phase deploy"* && "$output" == *"partial install"* && "$output" == *"PASS  phase teardown"* ]]
    [[ "$output" != *"SKIP  phase verify"* ]]
    seq=$(grep -oE 'r770-install.sh run|r770-validate.sh --area|qm destroy' "$STUB_LOG" | tr '\n' ' ')
    [ "$seq" = "r770-install.sh run r770-validate.sh --area qm destroy " ]
    [ ! -e "$S/vm.conf" ]; [ -z "$(ls "$KIT_EVIDENCE_DIR" | grep -F '.installing' || true)" ]
}

# ── guest memory: sampled while the installer runs, and the two abort triggers ─

memlog() { ls "$KIT_EVIDENCE_DIR"/r770-proxmox-e2e-9771-memory-*.log; }

@test "deploy samples the guest's memory while the installer runs: free, top RSS, docker stats, OOM lines, into the evidence" {
    own_vm
    RUN_HOLD=1 RELEASE_AT=3 run e2e deploy "${DP[@]}"
    echo "$output"; [ "$status" -eq 0 ]
    [[ "$output" == *"PASS  installer run: INSTALLED"* && "$output" == *"guest memory log: "* ]]
    log=$(memlog); [ -f "$log" ]
    [ "$(grep -c '^== sample ' "$log")" -ge 3 ]
    grep -q '^MEMAVAIL_KB=8388608' "$log"; grep -q '^Mem: ' "$log"; grep -q 'java' "$log"
    grep -q 'opensearch-1' "$log"; grep -q 'Out of memory' "$log"
    # the sample asks the guest for all four, in one ssh
    s=$(grep 'MEMAVAIL_KB=' "$STUB_LOG" | head -1)
    [[ "$s" == *"free -m"* && "$s" == *"--sort=-rss"* && "$s" == *"docker stats --no-stream"* && "$s" == *"dmesg"* ]]
    # no floor, no silence limit given: nothing is aborted, whatever the numbers say
    ! grep -q 'pkill' "$STUB_LOG"
}

@test "without --mem-floor a starving guest is recorded, never aborted: no floor is assumed" {
    own_vm
    MEMAVAIL_KB=1024 RUN_HOLD=1 RELEASE_AT=3 run e2e deploy "${DP[@]}"
    echo "$output"; [ "$status" -eq 0 ]
    [[ "$output" != *"aborted"* ]]; ! grep -q 'pkill' "$STUB_LOG"
    grep -q '^MEMAVAIL_KB=1024' "$(memlog)"
}

@test "--mem-floor: available memory under the operator's floor aborts the installer, FAILs deploy and still pulls the evidence" {
    own_vm
    MEMAVAIL_KB=102400 RUN_HOLD=1 RELEASE_AT=999 run e2e deploy "${DP[@]}" --mem-floor 512
    echo "$output"; [ "$status" -eq 1 ]
    [[ "$output" == *"FAIL  installer run aborted"*"100 MiB"*"--mem-floor 512"* ]]
    grep -q 'pkill' "$STUB_LOG"; [ -e "$S/killed" ]
    grep -q 'sudo tar -C /var/tmp -cf - r770-e2e-evidence' "$STUB_LOG"
    grep -q 'ABORT' "$(memlog)"
    # above the floor nothing is aborted
    rm -f "$S/samples" "$S/release" "$S/killed"; : > "$STUB_LOG"
    MEMAVAIL_KB=1048576 RUN_HOLD=1 RELEASE_AT=3 run e2e deploy "${DP[@]}" --mem-floor 512
    echo "$output"; [ "$status" -eq 0 ]; ! grep -q 'pkill' "$STUB_LOG"
}

@test "--abort-silent N: a guest that leaves N samples in a row unanswered aborts the installer; fewer do not" {
    own_vm
    SAMPLE_RC=255 RUN_HOLD=1 RELEASE_AT=999 run e2e deploy "${DP[@]}" --abort-silent 3
    echo "$output"; [ "$status" -eq 1 ]
    [[ "$output" == *"FAIL  installer run aborted"*"3 samples in a row"*"--abort-silent 3"* ]]
    [ "$(cat "$S/samples")" -eq 3 ]
    [ "$(grep -c 'NO ANSWER' "$(memlog)")" -eq 3 ]
    # the stop is still attempted, and an unanswered stop is said, not hidden
    grep -q 'pkill' "$STUB_LOG"
    # without the flag, silence is recorded and nothing is aborted
    rm -f "$S/samples" "$S/release" "$S/killed" "$KIT_EVIDENCE_DIR"/r770-proxmox-e2e-9771-memory-*.log; : > "$STUB_LOG"
    SAMPLE_RC=255 RUN_HOLD=1 RELEASE_AT=4 run e2e deploy "${DP[@]}"
    echo "$output"; [ "$status" -eq 0 ]; ! grep -q 'pkill' "$STUB_LOG"
    [ "$(grep -c 'NO ANSWER' "$(memlog)")" -ge 4 ]
}

@test "all: an installer aborted under the floor still gets verify on the partial install, then teardown" {
    MEMAVAIL_KB=102400 RUN_HOLD=1 RELEASE_AT=999 run e2e all "${PV[@]}" --bundle "$BUNDLE" --install-conf "$CONF" --media-mnt /mnt/r770-media --mem-floor 512
    echo "$output"; [ "$status" -eq 1 ]
    [[ "$output" == *"FAIL  installer run aborted"* && "$output" == *"FAIL  phase deploy"* && "$output" == *"PASS  phase teardown"* ]]
    [[ "$output" != *"SKIP  phase verify"* ]]
    seq=$(grep -oE 'pkill|r770-validate.sh --area|qm destroy' "$STUB_LOG" | tr '\n' ' ')
    [ "$seq" = "pkill r770-validate.sh --area qm destroy " ]
    [ ! -e "$S/vm.conf" ]
}

@test "the memory arguments are the operator's: malformed values are refused before any ssh, and none has an abort default" {
    own_vm
    run e2e deploy "${DP[@]}" --mem-floor lots
    [ "$status" -eq 1 ]; [[ "$output" == *"--mem-floor"* ]]
    run e2e deploy "${DP[@]}" --abort-silent 0
    [ "$status" -eq 1 ]; [[ "$output" == *"--abort-silent"* ]]
    run e2e deploy "${DP[@]}" --mem-every 0
    [ "$status" -eq 1 ]; [[ "$output" == *"--mem-every"* ]]
    ! grep -q '^ssh' "$STUB_LOG"
    run e2e --help
    [[ "$output" == *"--mem-floor MIB"* && "$output" == *"--abort-silent N"* && "$output" == *"--mem-every SECS"* ]]
    # no floor and no silence limit is set anywhere in the script unless the operator gives one
    grep -qE '^MEM_FLOOR=""' "$SCRIPT"; grep -qE '^ABORT_SILENT=""' "$SCRIPT"
}

@test "deploy --dry-run names the sampling and starts no installer and no sample" {
    own_vm
    run e2e deploy "${DP[@]}" --dry-run --mem-floor 512
    echo "$output"; [ "$status" -eq 0 ]
    [[ "$output" == *"DRY-RUN"*"memory"* ]]
    ! grep -q 'MEMAVAIL_KB=' "$STUB_LOG"; ! grep -q 'pkill' "$STUB_LOG"
}

# ── review of PR #56: R1-R3, T1-T3, N1, N3 ──────────────────────────────────

@test "all never verifies an earlier run's clone: a stale .installing file and a VMID that is not free still SKIP verify" {
    own_vm      # an earlier run's clone, and the file its interrupted deploy left
    : > "$MARKER.installing"
    run e2e all "${PV[@]}" --bundle "$BUNDLE" --install-conf "$CONF" --media-mnt /mnt/r770-media
    echo "$output"; [ "$status" -eq 1 ]
    [[ "$output" == *"FAIL  phase provision"* && "$output" == *"SKIP  phase deploy"* && "$output" == *"SKIP  phase verify"* ]]
    [[ "$output" != *"partial install"* ]]
    ! grep -q 'r770-validate.sh' "$STUB_LOG"; ! grep -q 'lab@' "$STUB_LOG"
    run changed; [ "$status" -ne 0 ]
}

@test "an abort ends the installer's own ssh on this machine: none survives the run" {
    own_vm
    MEMAVAIL_KB=102400 RUN_HOLD=1 RELEASE_AT=999 run e2e deploy "${DP[@]}" --mem-floor 512
    echo "$output"; [ "$status" -eq 1 ]
    [ -s "$S/installer.pid" ]
    ! kill -0 "$(cat "$S/installer.pid")" 2>/dev/null
    [ ! -e "$S/installer-outlived" ]
}

@test "a TERM to a stand-alone deploy ends the installer's ssh with it" {
    own_vm
    # the script itself is the background job (kit_run is a function: $! would be its wrapper)
    PATH="$KIT_PATH" RUN_HOLD=1 RELEASE_AT=999 "$SCRIPT" deploy "${DP[@]}" > "$BATS_TEST_TMPDIR/deploy.out" 2>&1 &
    h=$!
    for _ in $(seq 1 100); do [ -s "$S/installer.pid" ] && break; sleep 0.1; done
    [ -s "$S/installer.pid" ]
    kill -TERM "$h"; rc=0; wait "$h" || rc=$?
    cat "$BATS_TEST_TMPDIR/deploy.out"; [ "$rc" -eq 1 ]
    grep -q 'interrupted' "$BATS_TEST_TMPDIR/deploy.out"
    ! kill -0 "$(cat "$S/installer.pid")" 2>/dev/null
    [ ! -e "$S/installer-outlived" ]
}

@test "--mem-timeout: a sample the guest accepts but never answers is ended here, logged NO ANSWER and counted silent" {
    own_vm
    SAMPLE_HANG=1 RUN_HOLD=1 RELEASE_AT=999 run e2e deploy "${DP[@]}" --mem-timeout 1 --abort-silent 2
    echo "$output"; [ "$status" -eq 1 ]
    [[ "$output" == *"FAIL  installer run aborted"*"2 samples in a row"* ]]
    log=$(memlog)
    [ "$(grep -c 'NO ANSWER (no reply within 1s' "$log")" -eq 2 ]
    [ ! -e "$S/sample-outlived" ]
    run e2e deploy "${DP[@]}" --mem-timeout 0
    [ "$status" -eq 1 ]; [[ "$output" == *"--mem-timeout"* ]]
    run e2e --help
    [[ "$output" == *"--mem-timeout SECS"* ]]
}

@test "every sample records how long it took, answered or not" {
    own_vm
    SAMPLE_RCS="0 255 0" RUN_HOLD=1 RELEASE_AT=3 run e2e deploy "${DP[@]}"
    echo "$output"; [ "$status" -eq 0 ]
    log=$(memlog); cat "$log"
    n=$(grep -c '^== sample ' "$log")
    [ "$(grep -cE '^took [0-9]+s$' "$log")" -eq "$n" ]
    grep -qE '^NO ANSWER \(ssh exit 255\)$' "$log"
}

@test "--abort-silent counts samples IN A ROW: an answered sample between unanswered ones starts the count again" {
    own_vm
    SAMPLE_RCS="255 255 0 255 255 0" RUN_HOLD=1 RELEASE_AT=6 run e2e deploy "${DP[@]}" --abort-silent 3
    echo "$output"; [ "$status" -eq 0 ]
    [[ "$output" != *"aborted"* ]]; ! grep -q 'pkill' "$STUB_LOG"
    [ "$(grep -c 'NO ANSWER' "$(memlog)")" -eq 4 ]
    # the same four unanswered samples with no answer between them do abort
    rm -f "$S/samples" "$S/release" "$S/killed" "$KIT_EVIDENCE_DIR"/r770-proxmox-e2e-9771-memory-*.log; : > "$STUB_LOG"
    SAMPLE_RCS="255 255 255 255" RUN_HOLD=1 RELEASE_AT=999 run e2e deploy "${DP[@]}" --abort-silent 3
    echo "$output"; [ "$status" -eq 1 ]; [ "$(cat "$S/samples")" -eq 3 ]
}

@test "a stop the guest does not take is said, not hidden: the abort still FAILs deploy and pulls the evidence" {
    own_vm
    PKILL_RC=1 MEMAVAIL_KB=102400 RUN_HOLD=1 RELEASE_AT=999 run e2e deploy "${DP[@]}" --mem-floor 512
    echo "$output"; [ "$status" -eq 1 ]
    [[ "$output" == *"the stop did not reach the installer in the guest"* ]]
    [[ "$output" != *"was sent TERM"* ]]
    [[ "$output" == *"FAIL  installer run aborted"* ]]
    grep -q 'pkill' "$STUB_LOG"; [ ! -e "$S/killed" ]
    grep -q 'sudo tar -C /var/tmp -cf - r770-e2e-evidence' "$STUB_LOG"
}

@test "--mem-floor is a floor: available memory equal to it is not under it" {
    own_vm
    MEMAVAIL_KB=524288 RUN_HOLD=1 RELEASE_AT=3 run e2e deploy "${DP[@]}" --mem-floor 512
    echo "$output"; [ "$status" -eq 0 ]; ! grep -q 'pkill' "$STUB_LOG"
    rm -f "$S/samples" "$S/release"; : > "$STUB_LOG"
    MEMAVAIL_KB=524287 RUN_HOLD=1 RELEASE_AT=999 run e2e deploy "${DP[@]}" --mem-floor 512
    echo "$output"; [ "$status" -eq 1 ]; grep -q 'pkill' "$STUB_LOG"
}

@test "deploy --dry-run with no trigger says none is armed, in words that read" {
    own_vm
    run e2e deploy "${DP[@]}" --dry-run
    echo "$output"; [ "$status" -eq 0 ]
    [[ "$output" != *"given MiB"* && "$output" != *"given unanswered"* ]]
    [[ "$output" == *"no --mem-floor given"* && "$output" == *"no --abort-silent given"* ]]
    run e2e deploy "${DP[@]}" --dry-run --mem-floor 512 --abort-silent 4
    [[ "$output" == *"under 512 MiB available"* && "$output" == *"after 4 samples in a row unanswered"* ]]
}

# ── re-review of PR #56: F1, F2 ─────────────────────────────────────────────

@test "deploy and all refuse to start on a machine without timeout: no sample could be bounded, and no ssh is made" {
    own_vm
    rm -f "$REAL/timeout"
    RUN_HOLD=1 RELEASE_AT=2 run e2e deploy "${DP[@]}" --abort-silent 2
    echo "$output"; [ "$status" -eq 1 ]
    [[ "$output" == *"timeout"*"coreutils"* ]]
    [[ "$output" != *"aborted"* ]]
    ! grep -q '^ssh ' "$STUB_LOG"; [ ! -e "$S/installer.pid" ]
    rm -f "$S/vm.conf" "$MARKER"
    run e2e all "${PV[@]}" --bundle "$BUNDLE" --install-conf "$CONF" --media-mnt /mnt/r770-media
    echo "$output"; [ "$status" -eq 1 ]
    [[ "$output" == *"timeout"*"coreutils"* ]]
    ! grep -q '^ssh ' "$STUB_LOG"; [ -z "$(changed)" ]
    # the subcommands that take no sample are not held to it
    run e2e teardown "${TD[@]}" --dry-run
    echo "$output"; [[ "$output" != *"coreutils"* ]]
}

@test "a sample ended by --mem-timeout keeps what the guest had already said, and the floor is judged on it" {
    own_vm
    SAMPLE_HANG=1 SAMPLE_PARTIAL=1 MEMAVAIL_KB=102400 RUN_HOLD=1 RELEASE_AT=999 run e2e deploy "${DP[@]}" --mem-timeout 1 --mem-floor 512
    echo "$output"; [ "$status" -eq 1 ]
    [[ "$output" == *"FAIL  installer run aborted"*"100 MiB available, under the floor"* ]]
    log=$(memlog); cat "$log"
    grep -q '^MEMAVAIL_KB=102400$' "$log"
    grep -q '^INCOMPLETE (no full reply within 1s' "$log"
    [ "$(cat "$S/samples")" -eq 1 ]
    # above the floor the cut-short sample is still one the guest did not finish: --abort-silent counts it
    rm -f "$S/samples" "$S/release" "$S/killed" "$KIT_EVIDENCE_DIR"/r770-proxmox-e2e-9771-memory-*.log; : > "$STUB_LOG"
    SAMPLE_HANG=1 SAMPLE_PARTIAL=1 RUN_HOLD=1 RELEASE_AT=999 run e2e deploy "${DP[@]}" --mem-timeout 1 --mem-floor 512 --abort-silent 2
    echo "$output"; [ "$status" -eq 1 ]
    [[ "$output" == *"2 samples in a row"* ]]
    [ "$(grep -c '^MEMAVAIL_KB=8388608$' "$(memlog)")" -eq 2 ]
}

@test "all tears the clone down when provision fails after the clone (a NIC on a physical bridge)" {
    echo 'net1: virtio=BC:24:11:00:00:02,bridge=vmbr0' >> "$S/template.conf"
    run e2e all "${PV[@]}" --bundle "$BUNDLE" --install-conf "$CONF" --media-mnt /mnt/r770-media
    [ "$status" -eq 1 ]
    [[ "$output" == *"FAIL  phase provision"* && "$output" == *"SKIP  phase deploy"* && "$output" == *"PASS  phase teardown"* ]]
    [ ! -e "$S/vm.conf" ]
}

@test "all destroys nothing when provision refused before cloning: a VMID that already existed is left alone" {
    TAKEN=9771 run e2e all "${PV[@]}" --bundle "$BUNDLE" --install-conf "$CONF" --media-mnt /mnt/r770-media
    echo "$output"; [ "$status" -eq 1 ]
    [[ "$output" == *"SKIP  phase teardown: this run cloned nothing"* ]]
    run changed; [ "$status" -ne 0 ]
}

@test "all never tears down an earlier run's clone: a stale marker and a VMID that is not free mean nothing is stopped or destroyed" {
    own_vm      # an earlier run's clone, still up, with its marker on this machine
    run e2e all "${PV[@]}" --bundle "$BUNDLE" --install-conf "$CONF" --media-mnt /mnt/r770-media
    echo "$output"; [ "$status" -eq 1 ]
    [[ "$output" == *"FAIL  phase provision"* && "$output" == *"SKIP  phase teardown: this run cloned nothing"* ]]
    run changed; [ "$status" -ne 0 ]
    [ -f "$S/vm.conf" ]; [ "$(head -1 "$MARKER")" = "20261120150000-4242" ]
}

@test "all refuses to start unattended without --yes: teardown could never pass its gate" {
    KIT_YES=0 run e2e all "${PV[@]}" --bundle "$BUNDLE" --install-conf "$CONF" --media-mnt /mnt/r770-media
    [ "$status" -eq 1 ]; [[ "$output" == *"teardown could not pass its gate"* ]]
    ! grep -q '^ssh' "$STUB_LOG"
}

@test "all --dry-run shows the clone and the destroy, changes nothing, reaches no guest, writes no marker" {
    run e2e all "${PV[@]}" --bundle "$BUNDLE" --install-conf "$CONF" --media-mnt /mnt/r770-media --dry-run
    echo "$output"; [ "$status" -eq 0 ]
    [[ "$output" == *"DRY-RUN: ssh"*"qm clone 9000 9771"* && "$output" == *"DRY-RUN: ssh"*"qm destroy 9771 --purge 1"* ]]
    [[ "$output" == *"r770-install.sh run --yes"* && "$output" == *"r770-validate.sh"* ]]
    run changed; [ "$status" -ne 0 ]
    ! grep -q 'lab@' "$STUB_LOG"
    [ ! -e "$MARKER" ]
}

@test "the only VM this script can destroy is its own --vmid, and it never touches the template or a container" {
    run grep -nE '(pve_run|pve|ssh) .*qm destroy' "$SCRIPT"
    [ "$status" -eq 0 ]
    [ "$(printf '%s\n' "$output" | grep -vc 'pve_run qm destroy "\$VMID" ')" -eq 0 ]
    run grep -nE 'pct |qm (set|destroy|rollback|delsnapshot) "?\$TEMPLATE|lvremove|zfs destroy' "$SCRIPT"
    [ "$status" -ne 0 ]
}

# ── the per-run ssh config ──────────────────────────────────────────────────

@test "--pve-user and --identity are required, shape-checked, and the identity must be a private key on this machine" {
    for f in --pve-user --identity; do
        args=(); skipnext=0
        for a in "${PV[@]}"; do
            if [ "$skipnext" = 1 ]; then skipnext=0; continue; fi
            [ "$a" = "$f" ] && { skipnext=1; continue; }
            args+=("$a")
        done
        run e2e provision "${args[@]}"
        [ "$status" -eq 1 ]; [[ "$output" == *"needs $f"* ]]
    done
    run e2e teardown --pve pve --vmid 9771 --identity "$KEY"
    [ "$status" -eq 1 ]; [[ "$output" == *"needs --pve-user"* ]]
    run e2e provision "${PV[@]}" --pve-user 'root;reboot'
    [ "$status" -eq 1 ]; [[ "$output" == *"--pve-user"* ]]
    run e2e provision "${PV[@]}" --identity "$BATS_TEST_TMPDIR/keys/no such key"
    [ "$status" -eq 1 ]; [[ "$output" == *"--identity"* ]]
    run e2e provision "${PV[@]}" --identity "$BATS_TEST_TMPDIR/keys/absent"
    [ "$status" -eq 1 ]; [[ "$output" == *"--identity"*"no such readable file"* ]]
    run e2e provision "${PV[@]}" --identity "$KEY.pub"
    [ "$status" -eq 1 ]; [[ "$output" == *"--identity"*"not a private key"* ]]
    ! grep -q '^ssh' "$STUB_LOG"
    [ ! -e "$SSHCFG" ]
}

@test "the per-run ssh config: an alias for the hypervisor with the dedicated key, the guest only through it, the per-clone known_hosts, no secret" {
    run e2e provision "${PV[@]}"
    echo "$output"; [ "$status" -eq 0 ]
    [ -f "$SSHCFG" ]
    cat "$SSHCFG"
    run awk '/^Host /{h=$2} h=="r770-e2e-pve" && NF {print $1, $2}' "$SSHCFG"
    [[ "$output" == *"HostName pve"* && "$output" == *"User root"* ]]
    [[ "$output" == *"IdentityFile \"$KEY\""* && "$output" == *"IdentitiesOnly yes"* ]]
    [[ "$output" == *"BatchMode yes"* && "$output" == *"StrictHostKeyChecking yes"* ]]
    [[ "$output" != *"UserKnownHostsFile"* ]]          # the hypervisor's key: the operator's known_hosts, never accept-new
    run awk '/^Host /{h=$2} h=="192.0.2.10" && NF {print $1, $2}' "$SSHCFG"
    [[ "$output" == *"ProxyJump r770-e2e-pve"* && "$output" == *"IdentityFile \"$KEY\""* ]]
    [[ "$output" == *"UserKnownHostsFile \"$KIT_EVIDENCE_DIR/r770-proxmox-e2e-pve-9771.known_hosts\""* ]]
    [[ "$output" == *"StrictHostKeyChecking accept-new"* && "$output" == *"BatchMode yes"* ]]
    # only those two hosts: no catch-all a stray name could fall into
    [ "$(grep -c '^Host ' "$SSHCFG")" -eq 2 ]
    ! grep -q 'fixture-key-material\|PRIVATE' "$SSHCFG"
}

@test "every ssh call goes through the per-run config with -F, and the operator's ~/.ssh is never touched" {
    export HOME="$BATS_TEST_TMPDIR/home"; mkdir -p "$HOME/.ssh"
    printf 'Host *\n    User someone-else\n' > "$HOME/.ssh/config"
    before=$(ls -la "$HOME/.ssh"; cat "$HOME/.ssh/config")
    run e2e all "${PV[@]}" --bundle "$BUNDLE" --install-conf "$CONF" --media-mnt /mnt/r770-media
    echo "$output"; [ "$status" -eq 0 ]
    grep -q 'r770-e2e-pve qm clone' "$STUB_LOG"; grep -q 'lab@192.0.2.10 sudo mkfs.ext4' "$STUB_LOG"
    run grep -c '^ssh ' "$STUB_LOG"; [ "$output" -gt 0 ]
    run grep -vc "^ssh -F $SSHCFG " "$STUB_LOG"; [ "$output" = 0 ]
    [ "$before" = "$(ls -la "$HOME/.ssh"; cat "$HOME/.ssh/config")" ]
    # teardown removed the clone, so its config goes with its marker and known_hosts
    [ ! -e "$SSHCFG" ] && [ ! -e "$MARKER" ]
    # no scp, no bare ssh anywhere in the script: every caller passes -F first
    run grep -nE '(^|[^-])\bscp\b|(run |^|[|(] *)ssh (-o|"\$)' "$SCRIPT"
    [ "$status" -ne 0 ]
}

@test "the per-run config is rewritten from the arguments on every run, never trusted from disk" {
    mkdir -p "$KIT_EVIDENCE_DIR"; printf 'Host r770-e2e-pve\n    HostName 198.51.100.66\n' > "$SSHCFG"
    run e2e provision "${PV[@]}" --dry-run
    echo "$output"; [ "$status" -eq 0 ]
    ! grep -q 198.51.100.66 "$SSHCFG"
    grep -q '^    HostName pve$' "$SSHCFG"
}

@test "the per-run ssh config is mode 0600, even over a looser file left on disk" {
    mkdir -p "$KIT_EVIDENCE_DIR"; printf 'Host x\n' > "$SSHCFG"; chmod 644 "$SSHCFG"
    run e2e provision "${PV[@]}" --dry-run
    echo "$output"; [ "$status" -eq 0 ]
    [ "$(stat -c %a "$SSHCFG")" = 600 ]
    [ -z "$(find "$KIT_EVIDENCE_DIR" -name '*.tmp.*')" ]
}

@test "an evidence directory ssh cannot carry through ProxyJump (space, \$, ;, quote, %) is refused before any ssh" {
    for d in "with space" 'dollar$x' 'semi;colon' 'quo"te' 'per%cent'; do
        KIT_EVIDENCE_DIR="$BATS_TEST_TMPDIR/$d" run e2e provision "${PV[@]}" --dry-run
        echo "$d: $output"
        [ "$status" -eq 1 ]; [[ "$output" == *"[A-Za-z0-9._/-]"* ]]
        [ ! -e "$BATS_TEST_TMPDIR/$d/r770-proxmox-e2e-pve-9771.ssh_config" ]
    done
    ! grep -q '^ssh' "$STUB_LOG"
}

# ── --installer-env: the two Malcolm heap caps, a test-host aid ──────────────

INST='/mnt/r770-media/bundle-fixture/kit/scripts/r770-install.sh'

@test "--installer-env passes the two heap caps to the installer's plan and run, in the order given, and the transcript says so" {
    own_vm
    run e2e deploy "${DP[@]}" --installer-env MALCOLM_OS_MEM_G=2 --installer-env MALCOLM_LS_MEM_M=1500
    echo "$output"; [ "$status" -eq 0 ]
    grep -qE "^ssh -F [^ ]+ lab@192\.0\.2\.10 sudo env KIT_EVIDENCE_DIR=/var/tmp/r770-e2e-evidence MALCOLM_OS_MEM_G=2 MALCOLM_LS_MEM_M=1500 $INST plan --conf /etc/lab/install.conf --non-interactive\$" "$STUB_LOG"
    grep -qE "^ssh -F [^ ]+ lab@192\.0\.2\.10 sudo env KIT_EVIDENCE_DIR=/var/tmp/r770-e2e-evidence MALCOLM_OS_MEM_G=2 MALCOLM_LS_MEM_M=1500 $INST run --yes --conf /etc/lab/install.conf\$" "$STUB_LOG"
    [[ "$output" == *"installer environment (--installer-env): MALCOLM_OS_MEM_G=2 MALCOLM_LS_MEM_M=1500"* ]]
    [[ "$output" == *"test-host aid"*"does not prove the R770's own heap sizing"* ]]
    [[ "$output" == *"PASS  installer run: INSTALLED"* ]]
    # one of the two alone, and through `all`
    rm -f "$S/vm.conf" "$MARKER"; : > "$STUB_LOG"
    run e2e all "${PV[@]}" --bundle "$BUNDLE" --install-conf "$CONF" --media-mnt /mnt/r770-media --installer-env MALCOLM_LS_MEM_M=1500
    echo "$output"; [ "$status" -eq 0 ]
    grep -qE "sudo env KIT_EVIDENCE_DIR=/var/tmp/r770-e2e-evidence MALCOLM_LS_MEM_M=1500 $INST run --yes --conf /etc/lab/install.conf\$" "$STUB_LOG"
    ! grep -q 'MALCOLM_OS_MEM_G' "$STUB_LOG"
}

@test "without --installer-env the installer's plan and run command lines are exactly what they were, and nothing is said about an environment" {
    own_vm
    run e2e deploy "${DP[@]}"
    echo "$output"; [ "$status" -eq 0 ]
    grep -qE "^ssh -F [^ ]+ lab@192\.0\.2\.10 sudo env KIT_EVIDENCE_DIR=/var/tmp/r770-e2e-evidence $INST plan --conf /etc/lab/install.conf --non-interactive\$" "$STUB_LOG"
    grep -qE "^ssh -F [^ ]+ lab@192\.0\.2\.10 sudo env KIT_EVIDENCE_DIR=/var/tmp/r770-e2e-evidence $INST run --yes --conf /etc/lab/install.conf\$" "$STUB_LOG"
    ! grep -q 'MALCOLM_' "$STUB_LOG"
    [[ "$output" != *"installer environment"* && "$output" != *"MALCOLM_"* ]]
    [[ "$output" == *"+ ssh -F "*" lab@192.0.2.10 sudo env KIT_EVIDENCE_DIR=/var/tmp/r770-e2e-evidence $INST run --yes --conf /etc/lab/install.conf"* ]]
}

@test "--installer-env refuses every name but the two heap caps, by name, and every value that is not a whole number, before any ssh" {
    own_vm
    for n in MALCOLM_WAIT_SECS MALCOLM_HOME PATH LD_PRELOAD KIT_EVIDENCE_DIR malcolm_os_mem_g MALCOLM_OS_MEM_G2; do
        run e2e deploy "${DP[@]}" --installer-env "$n=2"
        echo "$output"; [ "$status" -eq 1 ]
        [[ "$output" == *"--installer-env"*"'$n'"*"only MALCOLM_OS_MEM_G and MALCOLM_LS_MEM_M"* ]]
    done
    for v in '' 0 02 -1 1.5 2g 1500m ' 2' '2 ' '2;reboot' '$(id)' 'a=b' 123456; do
        run e2e deploy "${DP[@]}" --installer-env "MALCOLM_OS_MEM_G=$v"
        echo "$output"; [ "$status" -eq 1 ]
        [[ "$output" == *"--installer-env MALCOLM_OS_MEM_G"*"whole number"* ]]
    done
    for a in '' MALCOLM_OS_MEM_G '=2' 'MALCOLM_OS_MEM_G 2'; do
        run e2e deploy "${DP[@]}" --installer-env "$a"
        echo "$output"; [ "$status" -eq 1 ]
        [[ "$output" == *"--installer-env"*"NAME=VALUE"* ]]
    done
    run e2e deploy "${DP[@]}" --installer-env
    [ "$status" -eq 1 ]; [[ "$output" == *"--installer-env"*"NAME=VALUE"* ]]
    run e2e deploy "${DP[@]}" --installer-env MALCOLM_OS_MEM_G=2 --installer-env MALCOLM_OS_MEM_G=3
    echo "$output"; [ "$status" -eq 1 ]
    [[ "$output" == *"--installer-env MALCOLM_OS_MEM_G is given twice"* ]]
    ! grep -q '^ssh' "$STUB_LOG"
}

@test "deploy --dry-run names the installer environment and starts no installer" {
    own_vm
    run e2e deploy "${DP[@]}" --dry-run --installer-env MALCOLM_OS_MEM_G=2 --installer-env MALCOLM_LS_MEM_M=1500
    echo "$output"; [ "$status" -eq 0 ]
    [[ "$output" == *"installer environment (--installer-env): MALCOLM_OS_MEM_G=2 MALCOLM_LS_MEM_M=1500"* ]]
    [[ "$output" == *"DRY-RUN"*"sudo env KIT_EVIDENCE_DIR=/var/tmp/r770-e2e-evidence MALCOLM_OS_MEM_G=2 MALCOLM_LS_MEM_M=1500 $INST run --yes"* ]]
    ! grep -q 'r770-install.sh run' "$STUB_LOG"
}

@test "the help names --installer-env, its two names, and that a capped pass does not prove the R770's heap sizing" {
    run e2e --help
    [ "$status" -eq 0 ]
    [[ "$output" == *"--installer-env NAME=VALUE"* && "$output" == *"MALCOLM_OS_MEM_G"* && "$output" == *"MALCOLM_LS_MEM_M"* ]]
    [[ "$output" == *"does not prove the R770's own heap sizing"* ]]
}

# ── storage: the R770's storage step on the clone, before the installer ─────

@test "storage: the bundle's scripts pushed, check then apply, each of the nine mounts proven" {
    kit_in_bundle; own_vm
    run e2e storage "${ST[@]}"
    echo "$output"; [ "$status" -eq 0 ]
    cmp "$S/storage/r770-phase3-run.sh" "$BUNDLE/kit/scripts/r770-phase3-run.sh"
    cmp "$S/storage/r770-storage-apply.sh" "$BUNDLE/kit/scripts/r770-storage-apply.sh"
    cmp "$S/storage/lib/common.sh" "$BUNDLE/kit/scripts/lib/common.sh"
    seq=$(grep -oE 'lvs --noheadings|tar -C /var/tmp/r770-e2e-storage|r770-phase3-run.sh (check|apply)|findmnt' "$STUB_LOG" | uniq | tr '\n' ' ')
    [ "$seq" = "lvs --noheadings tar -C /var/tmp/r770-e2e-storage r770-phase3-run.sh check r770-phase3-run.sh apply findmnt " ]
    grep -q 'sudo env KIT_EVIDENCE_DIR=/var/tmp/r770-e2e-evidence bash /var/tmp/r770-e2e-storage/r770-phase3-run.sh check' "$STUB_LOG"
    ! grep -q 'STORAGE_TEST_SCALE_PCT' "$STUB_LOG"
    [ "$(grep -c '^PASS  mounted: ' <<< "$output")" -eq 9 ]
    for m in /var/lib/docker /var/lib/containerd /data/pcap /data/index /data/staging /srv/vms /srv/gns3 /srv/work /srv/backup; do
        [[ "$output" == *"PASS  mounted: $m "* ]]
    done
    [[ "$output" == *"PASS  storage check: the plan has no refusal"* && "$output" == *"PASS  storage apply: every volume made"* ]]
    # both transcripts are kept on this machine
    grep -q 'CREATE  lv_pcap' "$KIT_EVIDENCE_DIR"/r770-proxmox-e2e-9771-storage-check-*.log
    grep -q 'DONE    lv_pcap' "$KIT_EVIDENCE_DIR"/r770-proxmox-e2e-9771-storage-apply-*.log
}

@test "storage: the harness's mount list is the import preflight's plus the image store's" {
    want=$(sed -n 's/^LVS="\(.*\)"$/\1/p' "$BATS_TEST_DIRNAME/../scripts/r770-import-bundle.sh")
    have=$(sed -n 's/^STORAGE_MOUNTS=(\(.*\))$/\1/p' "$SCRIPT")
    [ -n "$want" ]; [ "/var/lib/containerd $want" = "$have" ]
    grep -q '^STORAGE_LVS="lv_containerd lv_docker ' "$SCRIPT"
}

@test "storage --storage-scale: the setting reaches check and apply, and is said" {
    kit_in_bundle; own_vm
    run e2e storage "${ST[@]}" --storage-scale 7
    echo "$output"; [ "$status" -eq 0 ]
    grep -q 'sudo env KIT_EVIDENCE_DIR=/var/tmp/r770-e2e-evidence STORAGE_TEST_SCALE_PCT=7 bash /var/tmp/r770-e2e-storage/r770-phase3-run.sh check' "$STUB_LOG"
    grep -q 'STORAGE_TEST_SCALE_PCT=7 bash /var/tmp/r770-e2e-storage/r770-phase3-run.sh apply' "$STUB_LOG"
    [[ "$output" == *"scaled to 7%"*"not the R770's"* ]]
}

@test "storage --storage-scale takes a whole percentage from 1 to 99, refused before any ssh" {
    kit_in_bundle; own_vm
    for v in 0 100 07 7.5 abc; do
        run e2e storage "${ST[@]}" --storage-scale "$v"
        [ "$status" -eq 1 ]; [[ "$output" == *"--storage-scale"* ]]
    done
    ! grep -q '^ssh' "$STUB_LOG"
}

@test "storage refuses a bundle without the storage scripts, before any ssh" {
    own_vm
    run e2e storage "${ST[@]}"
    echo "$output"; [ "$status" -eq 1 ]
    [[ "$output" == *"kit/scripts/r770-phase3-run.sh"* ]]
    ! grep -q '^ssh' "$STUB_LOG"
    kit_in_bundle; rm "$BUNDLE/kit/scripts/lib/common.sh"
    run e2e storage "${ST[@]}"
    [ "$status" -eq 1 ]; [[ "$output" == *"kit/scripts/lib/common.sh"* ]]
    ! grep -q '^ssh' "$STUB_LOG"
}

@test "storage refuses a VM that is not this run's, and needs --bundle" {
    kit_in_bundle
    run e2e storage "${ST[@]}"
    [ "$status" -eq 1 ]; [[ "$output" == *"no run marker"* ]]
    run guest_calls; [ "$status" -ne 0 ]
    run e2e storage "${GU[@]}"
    [ "$status" -eq 1 ]; [[ "$output" == *"storage needs --bundle"* ]]
}

@test "storage FAILs on a clone with no ubuntu-vg0 and names the template layout" {
    kit_in_bundle; own_vm
    NO_VG=1 run e2e storage "${ST[@]}"
    echo "$output"; [ "$status" -eq 1 ]
    [[ "$output" == *"FAIL  "*"no volume group ubuntu-vg0"*"--layout r770"* ]]
    ! grep -q 'r770-e2e-storage' "$STUB_LOG"
}

@test "storage run twice: a clone that already holds the volumes is refused, nothing pushed, nothing run" {
    kit_in_bundle; own_vm
    LVS_HAVE="lv_docker lv_pcap" run e2e storage "${ST[@]}"
    echo "$output"; [ "$status" -eq 1 ]
    [[ "$output" == *"already holds lv_docker lv_pcap"* ]]
    ! grep -q 'r770-e2e-storage' "$STUB_LOG"
    [ ! -e "$S/storage" ]
}

@test "storage: a check that refuses stops before apply" {
    kit_in_bundle; own_vm
    CHECK_RC=1 run e2e storage "${ST[@]}"
    echo "$output"; [ "$status" -eq 1 ]
    [[ "$output" == *"FAIL  storage check"* ]]
    ! grep -q 'r770-phase3-run.sh apply' "$STUB_LOG"
    ! grep -q 'findmnt' "$STUB_LOG"
}

@test "storage: a failed apply is a FAIL and the mounts are still read; a missing mount is its own FAIL" {
    kit_in_bundle; own_vm
    APPLY_RC=1 UNMOUNTED="/srv/gns3 /data/pcap" run e2e storage "${ST[@]}"
    echo "$output"; [ "$status" -eq 1 ]
    [[ "$output" == *"FAIL  storage apply"* ]]
    [[ "$output" == *"FAIL  not mounted: /srv/gns3"* && "$output" == *"FAIL  not mounted: /data/pcap"* ]]
    [ "$(grep -c '^PASS  mounted: ' <<< "$output")" -eq 7 ]
    own_vm; : > "$STUB_LOG"
    UNMOUNTED="/srv/work" run e2e storage "${ST[@]}"
    [ "$status" -eq 1 ]; [[ "$output" == *"FAIL  not mounted: /srv/work"* ]]
}

@test "storage --dry-run says what it would do and reaches no guest" {
    kit_in_bundle; own_vm
    run e2e storage "${ST[@]}" --storage-scale 7 --dry-run
    echo "$output"; [ "$status" -eq 0 ]
    [[ "$output" == *"DRY-RUN"*"r770-phase3-run.sh check"*"r770-phase3-run.sh apply"* ]]
    [[ "$output" == *"STORAGE_TEST_SCALE_PCT=7"* ]]
    run guest_calls; [ "$status" -ne 0 ]
}

@test "all with a rehearsed template never runs storage" {
    kit_in_bundle
    run e2e all "${PV[@]}" --bundle "$BUNDLE" --install-conf "$CONF" --media-mnt /mnt/r770-media
    echo "$output"; [ "$status" -eq 0 ]
    [[ "$output" != *"phase storage"* ]]
    ! grep -q 'r770-phase3-run.sh\|lvs --noheadings' "$STUB_LOG"
}

@test "all with an r770 template: provision, storage, deploy, verify, teardown, in that order" {
    kit_in_bundle; r770_template
    run e2e all "${PV[@]}" --bundle "$BUNDLE" --install-conf "$CONF" --media-mnt /mnt/r770-media --storage-scale 7
    echo "$output"; [ "$status" -eq 0 ]
    for p in provision storage deploy verify teardown; do [[ "$output" == *"PASS  phase $p"* ]]; done
    seq=$(grep -oE 'qm (clone|start|destroy)|r770-phase3-run.sh (check|apply)|r770-install.sh run|r770-validate.sh' "$STUB_LOG" | tr '\n' ' ')
    [ "$seq" = "qm clone qm start r770-phase3-run.sh check r770-phase3-run.sh apply r770-install.sh run r770-validate.sh qm destroy " ]
    grep -q 'STORAGE_TEST_SCALE_PCT=7 bash /var/tmp/r770-e2e-storage/r770-phase3-run.sh apply' "$STUB_LOG"
}

@test "all with an r770 template: a failed storage stage skips deploy and verify, and still tears down" {
    kit_in_bundle; r770_template
    CHECK_RC=1 run e2e all "${PV[@]}" --bundle "$BUNDLE" --install-conf "$CONF" --media-mnt /mnt/r770-media
    echo "$output"; [ "$status" -eq 1 ]
    [[ "$output" == *"FAIL  phase storage"* && "$output" == *"SKIP  phase deploy: storage did not finish"* ]]
    [[ "$output" == *"SKIP  phase verify"* && "$output" == *"PASS  phase teardown"* ]]
    ! grep -q 'r770-install.sh' "$STUB_LOG"
    [ ! -e "$S/vm.conf" ]
}

@test "all refuses --storage-scale with a rehearsed template, before it clones" {
    kit_in_bundle
    run e2e all "${PV[@]}" --bundle "$BUNDLE" --install-conf "$CONF" --media-mnt /mnt/r770-media --storage-scale 7
    echo "$output"; [ "$status" -eq 1 ]
    [[ "$output" == *"--storage-scale"*"rehearsed"* ]]
    run changed; [ "$status" -ne 0 ]
    [ ! -e "$MARKER" ]
}

@test "all --dry-run with an r770 template shows the storage stage and reaches no guest" {
    kit_in_bundle; r770_template
    run e2e all "${PV[@]}" --bundle "$BUNDLE" --install-conf "$CONF" --media-mnt /mnt/r770-media --dry-run
    echo "$output"; [ "$status" -eq 0 ]
    [[ "$output" == *"r770-phase3-run.sh check"* ]]
    run changed; [ "$status" -ne 0 ]
    ! grep -q 'lab@' "$STUB_LOG"
}

# ── the thin-pool guard: the operator's limit, no default ───────────────────

@test "pool guard: without --pool-limit nothing is judged and nothing about it is said" {
    POOL_USED=99.9 run e2e provision "${PV[@]}"
    echo "$output"; [ "$status" -eq 0 ]
    [[ "$output" != *"pool-limit"* && "$output" != *"% used"* ]]
    own_vm
    POOL_USED=99.9 run e2e deploy "${DP[@]}"
    [[ "$output" != *"pool-limit"* && "$output" != *"% used"* ]]
}

@test "pool guard: provision under the limit says the figure and clones" {
    POOL_USED=6.44 run e2e provision "${PV[@]}" --pool-limit 70
    echo "$output"; [ "$status" -eq 0 ]
    [[ "$output" == *"PASS  storage local-lvm is 6.44% used (--pool-limit 70%)"* ]]
    grep -q 'pve qm clone 9000 9771' "$STUB_LOG"
}

@test "pool guard: provision over the limit is refused before the gate; at the limit it goes on" {
    POOL_USED=70.01 run e2e provision "${PV[@]}" --pool-limit 70
    echo "$output"; [ "$status" -eq 1 ]
    [[ "$output" == *"storage local-lvm is 70.01% used, over --pool-limit 70%"* ]]
    [[ "$output" != *"GATE"* ]]
    run changed; [ "$status" -ne 0 ]
    [ ! -e "$MARKER" ]
    POOL_USED=70.00 run e2e provision "${PV[@]}" --pool-limit 70
    [ "$status" -eq 0 ]
}

@test "pool guard: a figure that cannot be read is a refusal, never a pass" {
    POOL_BLANK=1 run e2e provision "${PV[@]}" --pool-limit 70
    echo "$output"; [ "$status" -eq 1 ]
    [[ "$output" == *"could not be read"* ]]
    run changed; [ "$status" -ne 0 ]
}

@test "pool guard: deploy reads the storage from the run marker and refuses over the limit before anything is pushed" {
    own_vm; echo local-lvm >> "$MARKER"
    POOL_USED=81 run e2e deploy "${DP[@]}" --pool-limit 80
    echo "$output"; [ "$status" -eq 1 ]
    [[ "$output" == *"storage local-lvm is 81% used, over --pool-limit 80%"* ]]
    grep -q 'pvesm status --storage local-lvm' "$STUB_LOG"
    run guest_calls; [ "$status" -ne 0 ]
    : > "$STUB_LOG"
    POOL_USED=12 run e2e deploy "${DP[@]}" --pool-limit 80
    echo "$output"; [ "$status" -eq 2 ] || [ "$status" -eq 0 ]
    [[ "$output" == *"PASS  storage local-lvm is 12% used (--pool-limit 80%)"* ]]
    grep -q 'r770-install.sh run' "$STUB_LOG"
}

@test "pool guard: deploy with a limit and no storage to judge is refused" {
    own_vm      # this marker has no second line, and --storage is not given
    run e2e deploy "${DP[@]}" --pool-limit 80
    echo "$output"; [ "$status" -eq 1 ]
    [[ "$output" == *"--pool-limit"*"--storage"* ]]
    run guest_calls; [ "$status" -ne 0 ]
}

@test "pool guard: all judges before provision and again before deploy" {
    run e2e all "${PV[@]}" --bundle "$BUNDLE" --install-conf "$CONF" --media-mnt /mnt/r770-media --pool-limit 70
    echo "$output"; [ "$status" -eq 0 ]
    [ "$(grep -c 'PASS  storage local-lvm is 6.44% used' <<< "$output")" -eq 2 ]
}

@test "pool guard: --pool-limit takes 1 to 99 and only where a clone or a deploy happens" {
    for v in 0 100 7.5 abc 070; do
        run e2e provision "${PV[@]}" --pool-limit "$v"
        [ "$status" -eq 1 ]; [[ "$output" == *"--pool-limit"* ]]
    done
    run e2e teardown "${TD[@]}" --pool-limit 70
    [ "$status" -eq 1 ]; [[ "$output" == *"--pool-limit is for"* ]]
    ! grep -q '^ssh' "$STUB_LOG"
}

@test "all refuses, before it clones, when the template's layout cannot be read" {
    kit_in_bundle; rm "$S/template.conf"
    run e2e all "${PV[@]}" --bundle "$BUNDLE" --install-conf "$CONF" --media-mnt /mnt/r770-media
    echo "$output"; [ "$status" -eq 1 ]
    [[ "$output" == *"cannot read template 9000"*"storage stage"* ]]
    run changed; [ "$status" -ne 0 ]
    [ ! -e "$MARKER" ]
}

# ── capture: the capture ports, proven from outside (map #72) ───────────────
cap_vm() {  # a deployed clone with its baseline, two capture NICs, each on a bridge of its own
    own_vm
    printf 'vmbr9:\nvmbr8:\nvmbr7:\nvmbr0:eno1\n' > "$S/bridges"
    printf 'CAPTURE_IFS="lab_mirror0 ens19 ens27"\nLAB_BRIDGE=br-lab\nMGMT_IF=ens18\nMGMT_CIDR=192.0.2.0/24\nBUNDLE=/mnt/r770-media/bundle-fixture\n' > "$S/install.conf"
    printf 'ens18 192.0.2.10/24\nup\n0f0f  /etc/netplan/50-cloud-init.yaml\n' > "$KIT_EVIDENCE_DIR/r770-proxmox-e2e-pve-9771-mgmt-baseline.txt"
    F1=(--capture-feed vmbr8:ens19:198.51.100.0/24)
    F2=(--capture-feed vmbr8:ens19:198.51.100.0/24:192.0.2.0/25 --capture-feed vmbr7:ens27:203.0.113.0/24:192.0.2.128/25)
}

@test "capture needs a feed, and refuses a malformed one or a feed given to another phase, before any ssh" {
    own_vm
    run e2e capture "${GU[@]}"
    [ "$status" -eq 1 ]; [[ "$output" == *"--capture-feed BR:IF:CIDR"* ]]
    run e2e capture "${GU[@]}" --capture-feed 'vmbr8:ens19;id:198.51.100.0/24'
    [ "$status" -eq 1 ]; [[ "$output" == *"--capture-feed"*"not acceptable"* ]]
    run e2e verify "${GU[@]}" --capture-feed vmbr8:ens19:198.51.100.0/24
    [ "$status" -eq 1 ]; [[ "$output" == *"--capture-feed is for capture"* ]]
    [ ! -s "$STUB_LOG" ]
}

@test "capture, clean: the management port is refused, the path is unchanged and answers, the packets arrive and Malcolm shows them" {
    cap_vm
    RX_STEP=60000 run e2e capture "${GU[@]}" "${F1[@]}"
    echo "$output"; [ "$status" -eq 0 ]
    grep -qF "r770-capture-ports.sh apply --capture-ifs ens18 --dry-run --yes --non-interactive" "$STUB_LOG"
    [[ "$output" == *"PASS  refusal: the capture step refuses the management port ens18 (carries an address), and nothing was written"* ]]
    [[ "$output" == *"PASS  management path after the install: address, link, routes and netplan are as before the install"* ]]
    [[ "$output" == *"PASS  feed vmbr8: host-only, ageing time 0, and tap9771i1 of VM 9771 is on it"* ]]
    grep -q "r770-e2e-pve python3 - vmbr8 198.51.100.0/24 60000 1000" "$STUB_LOG"
    cmp "$S/sender.py" "$BATS_TEST_DIRNAME/../harness/lib/marker-send.py"       # the sender travels over ssh; nothing is installed
    [[ "$output" == *"PASS  feed vmbr8: 60000 of 60000 packets in 198.51.100.0/24 arrived on ens19 (tap tap9771i1 dropped 0)"* ]]
    grep -qF -- "--area capture --capture-marker '198.51.100.0/24' --marker-since 1700000000" "$STUB_LOG"
    [[ "$output" == *"PASS  Malcolm shows 198.51.100.0/24 in Arkime's sessions and in Zeek's (after 0s)"* ]]
    [[ "$output" == *"PASS  management ping during capture: 2 replies, none missing"* ]]
    [ ! -e "$S/rebooted" ]                                                   # no CIDR2: no reboot
    ! changed
}

@test "capture counts what the guest NIC received: under 0.5 % lost passes, 0.5 % or more FAILs" {
    cap_vm
    RX_STEP=59800 run e2e capture "${GU[@]}" "${F1[@]}"
    echo "$output"; [ "$status" -eq 0 ]
    [[ "$output" == *"PASS  feed vmbr8: 59800 of 60000 packets"* ]]
    rm -f "$S/rx"
    RX_STEP=59700 TAP_DROP=7 run e2e capture "${GU[@]}" "${F1[@]}"
    echo "$output"; [ "$status" -eq 1 ]
    [[ "$output" == *"FAIL  feed vmbr8: 59700 of 60000 packets"*"300 lost is 0.5 % or more"* ]]
}

@test "capture FAILs when the management port is not refused, when the path drifted, and when a ping went unanswered" {
    cap_vm
    REFUSE_RC=0 RX_STEP=60000 run e2e capture "${GU[@]}" "${F1[@]}"
    [ "$status" -eq 1 ]; [[ "$output" == *"FAIL  refusal: the capture step did not refuse the management port ens18 (exit 0)"* ]]
    rm -f "$S/rx" "$S/snaps"
    SNAP_DRIFT_AT=1 RX_STEP=60000 run e2e capture "${GU[@]}" "${F1[@]}"
    [ "$status" -eq 1 ]; [[ "$output" == *"FAIL  management path after the install: differs from the baseline"* ]]
    rm -f "$S/rx" "$S/snaps"
    PING_MISS=1 RX_STEP=60000 run e2e capture "${GU[@]}" "${F1[@]}"
    echo "$output"; [ "$status" -eq 1 ]; [[ "$output" == *"FAIL  management ping during capture: 1 unanswered beside 2 replies"* ]]
    rm -f "$S/rx" "$S/snaps" "$KIT_EVIDENCE_DIR/r770-proxmox-e2e-pve-9771-mgmt-baseline.txt"
    RX_STEP=60000 run e2e capture "${GU[@]}" "${F1[@]}"
    [ "$status" -eq 1 ]; [[ "$output" == *"FAIL  management path after the install: no baseline to compare with"* ]]
}

@test "capture sends nothing onto a bridge that is not a tap for this clone" {
    cap_vm
    AGEING=30000 run e2e capture "${GU[@]}" "${F1[@]}"
    [ "$status" -eq 1 ]; [[ "$output" == *"FAIL  feed vmbr8: ageing time is 30000, not 0"* ]]; [[ "$output" == *"nothing was sent"* ]]
    TWO_TAPS=1 run e2e capture "${GU[@]}" "${F1[@]}"
    [ "$status" -eq 1 ]; [[ "$output" == *"expected exactly one tap of VM 9771"* ]]
    run e2e capture "${GU[@]}" --capture-feed vmbr0:ens19:198.51.100.0/24
    [ "$status" -eq 1 ]; [[ "$output" == *"FAIL  feed vmbr0: bridge vmbr0 has physical port(s) eno1"* ]]
    run e2e capture "${GU[@]}" --capture-feed vmbr8:ens99:198.51.100.0/24
    [ "$status" -eq 1 ]; [[ "$output" == *"ens99 is not one of the clone's CAPTURE_IFS"* ]]
    ! grep -q "python3 - " "$STUB_LOG"
}

@test "capture waits for Malcolm the PCAP rotation plus 180s, in 60s steps, and FAILs at the limit" {
    cap_vm
    FOUND_AT=3 RX_STEP=60000 run e2e capture "${GU[@]}" "${F1[@]}"
    echo "$output"; [ "$status" -eq 0 ]
    [[ "$output" == *"(after 120s)"* ]]
    rm -f "$S/rx" "$S/lookups"
    FOUND_AT=99 ROTATE=2 RX_STEP=60000 run e2e capture "${GU[@]}" "${F1[@]}"
    echo "$output"; [ "$status" -eq 1 ]
    [[ "$output" == *"FAIL  Malcolm does not show 198.51.100.0/24 after 300s"* ]]
    rm -f "$S/rx" "$S/lookups"
    FOUND_AT=99 RX_STEP=60000 run e2e capture "${GU[@]}" "${F1[@]}" --capture-wait 60
    [ "$status" -eq 1 ]; [[ "$output" == *"after 60s"* ]]
}

@test "capture keeps each quiet link awake while it waits: a few packets outside the marker ranges before every lookup" {
    cap_vm
    FOUND_AT=3 RX_STEP=60000 run e2e capture "${GU[@]}" "${F1[@]}"
    echo "$output"; [ "$status" -eq 0 ]
    [ "$(grep -c 'python3 - vmbr8 198.18.0.0/24 5 5' "$STUB_LOG")" -eq 3 ]      # one per lookup
    # the first nudge comes after the marked send, never before it
    [ "$(grep -n 'python3 - vmbr8 198.51.100.0/24' "$STUB_LOG" | cut -d: -f1)" -lt "$(grep -n 'python3 - vmbr8 198.18.0.0/24' "$STUB_LOG" | head -1 | cut -d: -f1)" ]
    run e2e capture "${GU[@]}" --capture-feed vmbr8:ens19:198.18.0.0/24
    [ "$status" -eq 1 ]; [[ "$output" == *"keeps the links awake"* ]]
}

@test "capture with a CIDR2 reboots the guest and proves it again untouched: ports, gns3, management, a second send" {
    cap_vm
    RX_STEP=60000 run e2e capture "${GU[@]}" "${F2[@]}"
    echo "$output"; [ "$status" -eq 0 ]
    [ -e "$S/rebooted" ]
    [[ "$output" == *"PASS  reboot: the guest answers ssh again after 20s"* ]]
    [[ "$output" == *"PASS  management path after the reboot:"* ]]
    [[ "$output" == *"PASS  reboot: capture ports, lab bridge and mirror feed are as prepared"* ]]
    [[ "$output" == *"PASS  reboot: gns3 is active with nobody starting it"* ]]
    grep -q "python3 - vmbr8 192.0.2.0/25 60000 1000" "$STUB_LOG"; grep -q "python3 - vmbr7 192.0.2.128/25 60000 1000" "$STUB_LOG"
    grep -qF -- "--capture-marker '198.51.100.0/24 203.0.113.0/24'" "$STUB_LOG"
    grep -qF -- "--capture-marker '192.0.2.0/25 192.0.2.128/25'" "$STUB_LOG"
    [[ "$output" == *"PASS  management ping after the reboot: 2 replies, none missing"* ]]
    # the first sends come before the reboot, the second after it
    [ "$(grep -n 'python3 - vmbr8 198.51.100.0/24' "$STUB_LOG" | cut -d: -f1)" -lt "$(grep -n 'sudo systemctl reboot' "$STUB_LOG" | cut -d: -f1)" ]
    [ "$(grep -n 'python3 - vmbr8 192.0.2.0/25' "$STUB_LOG" | cut -d: -f1)" -gt "$(grep -n 'sudo systemctl reboot' "$STUB_LOG" | cut -d: -f1)" ]
}

@test "after the reboot: a guest that never answers, gns3 down, or ports not as prepared are each a FAIL" {
    cap_vm
    GNS3_STATE=inactive NETWORK_RC=1 RX_STEP=60000 run e2e capture "${GU[@]}" "${F2[@]}"
    echo "$output"; [ "$status" -eq 1 ]
    [[ "$output" == *"FAIL  reboot: gns3 is not active after the reboot"* ]]
    [[ "$output" == *"FAIL  reboot: r770-validate.sh --area network has a FAIL"* ]]
}

@test "deploy records the management baseline before the installer, and --mgmt-ping judges the ping across it" {
    own_vm
    run e2e deploy "${DP[@]}" --mgmt-ping
    echo "$output"; [ "$status" -eq 0 ]
    f="$KIT_EVIDENCE_DIR/r770-proxmox-e2e-pve-9771-mgmt-baseline.txt"
    head -1 "$f" | grep -qx 'ens18 192.0.2.10/24'
    [ "$(grep -n 'ip -o -4 addr show dev ens18' "$STUB_LOG" | head -1 | cut -d: -f1)" -lt "$(grep -n 'r770-install.sh run --yes' "$STUB_LOG" | head -1 | cut -d: -f1)" ]
    [[ "$output" == *"PASS  management ping while the installer ran: 2 replies, none missing"* ]]
    rm -f "$S/fs"; PING_MISS=1 run e2e deploy "${DP[@]}" --mgmt-ping
    [ "$status" -eq 1 ]; [[ "$output" == *"FAIL  management ping while the installer ran: 1 unanswered"* ]]
    run e2e deploy "${DP[@]}"
    ! [[ "$output" == *"management ping"* ]]
}

@test "all runs capture after verify exactly when a feed is given, and still tears down" {
    printf 'vmbr9:\nvmbr8:\nvmbr0:eno1\n' > "$S/bridges"
    printf 'CAPTURE_IFS="lab_mirror0 ens19"\nLAB_BRIDGE=br-lab\nMGMT_IF=ens18\nMGMT_CIDR=192.0.2.0/24\nBUNDLE=\nMEDIA=\nDEVICE=\n' > "$CONF"
    RX_STEP=60000 run e2e all "${PV[@]}" --bundle "$BUNDLE" --install-conf "$CONF" --media-mnt /mnt/r770-media --yes --capture-feed vmbr8:ens19:198.51.100.0/24
    echo "$output"; [ "$status" -eq 0 ]
    [[ "$output" == *"PASS  phase verify"*"PASS  phase capture"*"PASS  phase teardown"* ]]
    [ ! -f "$S/vm.conf" ]
    run e2e all "${PV[@]}" --bundle "$BUNDLE" --install-conf "$CONF" --media-mnt /mnt/r770-media --yes
    [ "$status" -eq 0 ]; ! [[ "$output" == *"phase capture"* ]]
}
