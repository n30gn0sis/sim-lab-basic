#!/usr/bin/env bats
#
# The import script's value is REFUSAL at the right moments: it must gate on
# the verifier the bundle carries, refuse to write when a precondition is
# missing, undo an APT rewrite that reached upstream, and never call an
# incomplete image load a success. Every host tool is stubbed; every write
# lands in a fake root.

load helpers/fixtures
load helpers/stubs

setup() {
    kit_test_env
    SCRIPT="$BATS_TEST_DIRNAME/../scripts/r770-import-bundle.sh"
    BUNDLE="$BATS_TEST_TMPDIR/media/bundle-fixture"
    make_bundle "$BUNDLE"
    make_root "$ROOT"
    export FIXTURE_VERIFY_LOG="$BATS_TEST_TMPDIR/verify.log"
    # A healthy host: every LV is its own mount point, tools respond, docker
    # holds every tag the fixture lists.
    stub findmnt 'case "$1 $2" in "-n -o") echo "$5";; *) exit 1;; esac'
    stub docker 'echo "docker $*" >> "$STUB_LOG"
case "$1" in
  image) [ "$2" = ls ] && cat "$BATS_TEST_TMPDIR/present.txt" 2>/dev/null ;;
  info)  case "${3:-}" in *DockerRootDir*) echo /var/lib/docker;; *Mirrors*) echo "[]";; *Proxy*) echo;; *) echo 0.0.0-fixture;; esac ;;
esac
exit 0'
    stub_log apt-get; stub_log systemctl; stub_log mount; stub_log umount
    stub apt-cache 'echo "docker-ce: Candidate: fixture"'
    stub dpkg 'case "$*" in "-s snapd") exit 1;; *) exit 0;; esac'
    export BATS_TEST_TMPDIR
}

import() { kit_run "$SCRIPT" "$@"; }

# ── gate ────────────────────────────────────────────────────────────────────

@test "gate runs the verifier that travels IN the bundle, never a kit copy or a raw checksum" {
    run import gate --bundle "$BUNDLE"
    echo "$output"
    [ "$status" -eq 0 ]
    grep -q "^r770-bundle.sh verify $BUNDLE" "$FIXTURE_VERIFY_LOG"
    [[ "$output" != *"sha256sum -c"* ]]
    [[ "$output" == *"RESULT: PASS"* ]]
}

@test "gate refuses a bundle the verifier FAILS, and nothing is copied" {
    export FIXTURE_VERIFY_RC=1
    run import gate --bundle "$BUNDLE"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"do not import"* ]]
    [ ! -e "$ROOT/srv/bundles/bundle-fixture" ]
}

@test "gate with verifier warnings needs --yes when unattended, and passes them through when given" {
    export FIXTURE_VERIFY_RC=2
    unset KIT_YES
    run import gate --bundle "$BUNDLE" --non-interactive
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"non-interactive"* ]]
    run import gate --bundle "$BUNDLE" --non-interactive --yes
    echo "$output"
    [ "$status" -eq 2 ]
    [[ "$output" == *"fixture warning"* ]]
}

@test "gate mounts a DISCOVERED device read-only when told to, and never picks one itself" {
    run import gate --bundle "$BUNDLE" --media "$BATS_TEST_TMPDIR/media" --device /dev/fixture0
    echo "$output"
    [ "$status" -eq 0 ]
    grep -q '^mount -o ro /dev/fixture0' "$STUB_LOG"
    run import gate --bundle "$BUNDLE" --device /dev/fixture0
    [ "$status" -eq 1 ]
    [[ "$output" == *"--media"* ]]
}

# ── preflight ───────────────────────────────────────────────────────────────

@test "preflight FAILs naming every logical volume that is not its own mount point" {
    stub findmnt 'case "$*" in *"/data/index"*) echo /; exit 0;; *"/srv/work"*) echo /srv; exit 0;; -n\ -o\ TARGET\ -T\ *) echo "$5";; *) exit 1;; esac'
    run import preflight --bundle "$BUNDLE"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"FAIL  /data/index is NOT a mount point"* ]]
    [[ "$output" == *"FAIL  /srv/work is NOT a mount point"* ]]
    [[ "$output" == *"PASS  /data/pcap is its own mount point"* ]]
}

@test "preflight warns, not fails, when there is no previous bundle to roll back to" {
    run import preflight --bundle "$BUNDLE"
    echo "$output"
    [ "$status" -eq 2 ]
    [[ "$output" == *"WARN  no previous bundle"* ]]
    mkdir -p "$ROOT/srv/bundles/bundle-older"
    run import preflight --bundle "$BUNDLE"
    [[ "$output" == *"PASS  previous bundle present"* ]]
}

@test "preflight: every tool it promises 'a later stage' installs is in a package list a stage installs" {
    # E2E rehearsal 2026-11-30: preflight promised unzip "from the bundle's apt/ by a
    # later stage", no stage installed it, and Malcolm's unpack died on a host without it
    unstub docker
    run import preflight --bundle "$BUNDLE"
    echo "$output"
    local promised base dock t pkg list
    promised=$(printf '%s\n' "$output" | sed -n 's/^WARN  tool not yet present: \([^ ]*\) .*/\1/p' | tr '\n' ' ')
    [[ " $promised" == *" docker "* ]]
    [[ " $promised" == *" unzip "* ]]
    base=$(sed -n 's/^BASE_PKGS="\(.*\)"$/\1/p' "$SCRIPT")
    dock=$(sed -n 's/^DOCKER_PKGS="\(.*\)"$/\1/p' "$SCRIPT")
    for t in $promised; do
        # the docker CLI is the docker stage's; every other promised tool is the apt stage's
        case "$t" in docker) pkg=docker-ce-cli; list=$dock ;; *) pkg=$t; list=$base ;; esac
        [[ " $list " == *" $pkg "* ]] || { echo "preflight promises $t, but no stage installs package $pkg"; return 1; }
    done
    grep -qE '^[[:space:]]+([a-z0-9.+-]+ )*unzip( |$)' staging/r770-offline-fetch.sh     # and the bundle's curated apt set carries it
}

# ── copy ────────────────────────────────────────────────────────────────────

@test "copy lands the bundle under /srv/bundles, verifies the COPY, stamps, and is idempotent" {
    run import copy --bundle "$BUNDLE"
    echo "$output"
    [ "$status" -eq 0 ]
    [ -x "$ROOT/srv/bundles/bundle-fixture/r770-bundle.sh" ]
    grep -q "^r770-bundle.sh verify $ROOT/srv/bundles/bundle-fixture" "$FIXTURE_VERIFY_LOG"
    [ -f "$ROOT/srv/bundles/.kit-stamps/copied.bundle-fixture" ]
    run import copy --bundle "$BUNDLE"
    [[ "$output" == *"already copied"* ]]
}

# ── apt ─────────────────────────────────────────────────────────────────────

@test "apt shows current, proposed and rollback and refuses to write when unattended without --yes" {
    unset KIT_YES
    run import apt --bundle "$BUNDLE" --non-interactive
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"-- current --"*"archive.example"*"-- proposed --"*"file:/srv/repo/apt"*"-- rollback --"*"apt-sources-"* ]]
    [ ! -e "$ROOT/etc/apt/sources.list.d/r770-local.list" ]
    [ -s "$ROOT/etc/apt/sources.list" ]                       # untouched
}

@test "apt rewrites the sources to the local repo only and asserts apt-get update stayed on file:" {
    stub apt-get 'echo "apt-get $*" >> "$STUB_LOG"; echo "Ign:1 file:/srv/repo/apt ./ InRelease"; echo "Get:2 file:/srv/repo/apt ./ Packages [1 kB]"; echo "Reading package lists..."'
    run import apt --bundle "$BUNDLE"
    echo "$output"
    [ "$status" -eq 0 ]
    [ "$(cat "$ROOT/etc/apt/sources.list.d/r770-local.list")" = 'deb [trusted=yes] file:/srv/repo/apt ./' ]
    [ ! -s "$ROOT/etc/apt/sources.list" ]
    [ -f "$ROOT/etc/apt/sources.list.d.upstream/ubuntu.list" ]
    [ -s "$ROOT/srv/repo/apt/Packages.gz" ]
    ls "$ROOT"/root/apt-sources-*.tar.gz
    [[ "$output" == *"PASS  apt-get update contacted only file:"* ]]
}

@test "apt regression: an upstream host surviving the rewrite FAILS and the old sources are restored" {
    stub apt-get 'echo "Hit:1 https://archive.ubuntu.com/ubuntu noble InRelease"; echo "Get:2 file:/srv/repo/apt ./ Packages"'
    run import apt --bundle "$BUNDLE"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"archive.ubuntu.com"* ]]
    [[ "$output" == *"restoring the previous sources"* ]]
    [ -f "$ROOT/etc/apt/sources.list.d/ubuntu.list" ]
}

@test "apt installs the kit's missing base packages from the local repo only, and names them in the gate" {
    stub apt-get 'echo "apt-get $*" >> "$STUB_LOG"; echo "Get:2 file:/srv/repo/apt ./ Packages [1 kB]"'
    stub dpkg 'case "$*" in "-s snapd"|"-s python3-venv"|"-s ubridge") exit 1;; *) exit 0;; esac'
    run import apt --bundle "$BUNDLE"
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"-- proposed --"*"python3-venv"*"ubridge"* ]]
    grep -qx "apt-get install -y python3-venv ubridge" "$STUB_LOG"
    [[ "$output" == *"PASS  base packages installed from the local repo: python3-venv ubridge"* ]]
}

@test "the apt stage's base packages include the scenario harness's capture and judge tools" {
    # record needs tcpdump, verify needs tshark; both ship in the bundle's apt/ (rehearsal 2026-11-10)
    grep -qE '^BASE_PKGS=".* tcpdump tshark"$' scripts/r770-import-bundle.sh
}

@test "I2: the apt stage installs ethtool — the capture step requires it and the boot-time offload unit runs it" {
    grep -qE '^BASE_PKGS=".*\bethtool\b.*"$' scripts/r770-import-bundle.sh
    grep -qE '^[[:space:]]+ethtool\b' staging/r770-offline-fetch.sh      # and the bundle's curated apt set carries it
    stub apt-get 'echo "apt-get $*" >> "$STUB_LOG"; echo "Get:2 file:/srv/repo/apt ./ Packages [1 kB]"'
    stub dpkg 'case "$*" in "-s snapd"|"-s ethtool") exit 1;; *) exit 0;; esac'
    run import apt --bundle "$BUNDLE"
    echo "$output"
    [ "$status" -eq 0 ]
    grep -qx "apt-get install -y ethtool" "$STUB_LOG"
}

@test "apt: base packages already present are a PASS and nothing is installed" {
    stub apt-get 'echo "apt-get $*" >> "$STUB_LOG"; echo "Get:2 file:/srv/repo/apt ./ Packages [1 kB]"'
    run import apt --bundle "$BUNDLE"
    echo "$output"
    [ "$status" -eq 0 ]
    ! grep -q '^apt-get install' "$STUB_LOG"
    [[ "$output" == *"PASS  base packages already installed"* ]]
}

@test "apt: a base package the local repo cannot supply is a FAIL naming it" {
    stub apt-get 'echo "apt-get $*" >> "$STUB_LOG"; case "$1" in install) echo "E: Unable to locate package ubridge"; exit 100;; *) echo "Get:2 file:/srv/repo/apt ./ Packages [1 kB]";; esac'
    stub dpkg 'case "$*" in "-s snapd"|"-s ubridge") exit 1;; *) exit 0;; esac'
    run import apt --bundle "$BUNDLE"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"FAIL  base packages"*"ubridge"* ]]
}

@test "apt refuses a bundle whose flat-repo index is missing" {
    rm "$BUNDLE/apt/Packages.gz"
    run import apt --bundle "$BUNDLE"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"Packages.gz"* ]]
}

# ── phone-home ──────────────────────────────────────────────────────────────

@test "phone-home disables the timers, purges snapd only when installed, and silences motd" {
    stub dpkg 'case "$*" in "-s snapd") exit 0;; *) exit 0;; esac'
    run import phone-home --bundle "$BUNDLE"
    echo "$output"
    [ "$status" -eq 0 ]
    grep -q '^systemctl disable --now unattended-upgrades.service' "$STUB_LOG"
    grep -q '^systemctl disable --now apt-daily.timer' "$STUB_LOG"
    grep -q '^apt-get purge -y snapd' "$STUB_LOG"
    grep -q '^ENABLED=0' "$ROOT/etc/default/motd-news"
    [ ! -x "$ROOT/etc/update-motd.d/50-motd-news" ]
}

# ── docker ──────────────────────────────────────────────────────────────────

@test "docker installs from the local repo and asserts the daemon's data root, mirrors and proxy" {
    run import docker --bundle "$BUNDLE"
    echo "$output"
    [ "$status" -eq 0 ]
    grep -q '^apt-get install -y docker-ce docker-ce-cli containerd.io docker-compose-plugin' "$STUB_LOG"
    grep -q '^systemctl enable --now docker' "$STUB_LOG"
    [[ "$output" == *"PASS  docker data root is /var/lib/docker on its own mount"* ]]
}

@test "docker FAILs when the data root is not a mount point, or a registry mirror is configured" {
    stub findmnt 'echo /'
    run import docker --bundle "$BUNDLE"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"not a mount point"* ]]

    stub findmnt 'case "$*" in -n\ -o\ TARGET\ -T\ *) echo "$5";; esac'
    stub docker 'case "$*" in *Mirrors*) echo "[https://mirror.example]";; *DockerRootDir*) echo /var/lib/docker;; *) echo;; esac'
    run import docker --bundle "$BUNDLE"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"registry mirrors configured"* ]]
}

# ── storage — where `docker load` really writes ─────────────────────────────
# A docker stub whose DriverStatus says the containerd snapshotter is on, and a
# findmnt that puts /var/lib/containerd wherever $CTRD_MP says.
snapshotter_host() {
    stub docker 'echo "docker $*" >> "$STUB_LOG"
case "$*" in
  *DriverStatus*) echo "[[\"driver-type\",\"io.containerd.snapshotter.v1\"]]" ;;
  *DockerRootDir*) echo /var/lib/docker ;; *Mirrors*) echo "[]" ;; *Proxy*) echo ;; *) echo 0.0.0-fixture ;;
esac'
    stub findmnt 'case "$*" in *-T\ /var/lib/containerd) echo "$CTRD_MP" ;; *-T\ *) echo "${@: -1}" ;; *) exit 1 ;; esac'
}

@test "storage: no containerd snapshotter means images live under the data root — PASS, nothing else read" {
    run import storage --bundle "$BUNDLE"
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"PASS  image store is the data root"* ]]
}

@test "storage: the containerd store on its own mount, or on the docker LV, is a PASS" {
    snapshotter_host
    CTRD_MP=/var/lib/containerd run import storage --bundle "$BUNDLE"
    echo "$output"; [ "$status" -eq 0 ]
    [[ "$output" == *"PASS  image store /var/lib/containerd is on its own mount"* ]]
    CTRD_MP=/var/lib/docker run import storage --bundle "$BUNDLE"
    echo "$output"; [ "$status" -eq 0 ]
    [[ "$output" == *"on the docker volume"* ]]
}

@test "storage: on the root disk with room is a WARN that prints both remedies" {
    snapshotter_host
    stub df 'printf "Filesystem 1024-blocks Used Available Capacity Mounted\n/dev/sda1 400000000 1 300000000 1%% /\n"'
    CTRD_MP=/ run import storage --bundle "$BUNDLE"
    echo "$output"
    [ "$status" -eq 2 ]
    [[ "$output" == *"WARN  image store /var/lib/containerd is on / "* ]]
    [[ "$output" == *"mount a volume at /var/lib/containerd"* ]]
    [[ "$output" == *"containerd-snapshotter"* ]]
}

@test "storage: on the root disk without room is a FAIL, and the docker step stops before any load" {
    snapshotter_host
    # the fixture archives are tiny: make one big enough that 1 KiB free is not enough
    truncate -s 10M "$BUNDLE/malcolm/malcolm-images-0.0.0-fixture.tar.gz"
    stub df 'printf "Filesystem 1024-blocks Used Available Capacity Mounted\n/dev/sda1 400 399 1 99%% /\n"'
    CTRD_MP=/ run import storage --bundle "$BUNDLE"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"FAIL  image store /var/lib/containerd is on / "* ]]
    CTRD_MP=/ run import docker --bundle "$BUNDLE"
    echo "$output"
    [ "$status" -eq 1 ]
    ! grep -q '^docker load' "$STUB_LOG"
}

@test "I4: an archive whose every tag is already loaded is not counted again — a re-entry is not a false FAIL" {
    snapshotter_host
    stub docker 'case "$*" in
  *DriverStatus*) echo "[[\"driver-type\",\"io.containerd.snapshotter.v1\"]]" ;;
  "image ls"*) printf "ghcr.io/idaholab/malcolm/arkime:0.0.0-fixture\nghcr.io/idaholab/malcolm/nginx-proxy:0.0.0-fixture\n" ;;
  *DockerRootDir*) echo /var/lib/docker ;; *Mirrors*) echo "[]" ;; *Proxy*) echo ;; *) echo 0.0.0-fixture ;;
esac'
    truncate -s 10M "$BUNDLE/malcolm/malcolm-images-0.0.0-fixture.tar.gz"
    stub df 'printf "Filesystem 1024-blocks Used Available Capacity Mounted\n/dev/sda1 400 300 100 75%% /\n"'
    CTRD_MP=/ run import storage --bundle "$BUNDLE"
    echo "$output"
    [ "$status" -eq 2 ]
    [[ "$output" == *"WARN  image store /var/lib/containerd is on / "* ]]
}

@test "storage: unrelated containerd usage never lowers the need (only this bundle's loaded tags do)" {
    snapshotter_host
    truncate -s 10M "$BUNDLE/malcolm/malcolm-images-0.0.0-fixture.tar.gz"
    stub df 'printf "Filesystem 1024-blocks Used Available Capacity Mounted\n/dev/sda1 400 399 1 99%% /\n"'
    stub du 'printf "99999999\t/var/lib/containerd\n"'
    CTRD_MP=/ run import storage --bundle "$BUNDLE"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"FAIL  image store /var/lib/containerd is on / "* ]]
}

@test "storage: docker not answering yet is a SKIP, not a pass and not a failure" {
    stub docker 'exit 1'
    run import storage --bundle "$BUNDLE"
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"SKIP  image store: docker is not answering"* ]]
}

# ── files ───────────────────────────────────────────────────────────────────

@test "files routes payload into place: README skipped, signatures to checksums/, definitions without images WARN" {
    run import files --bundle "$BUNDLE"
    echo "$output"
    [ "$status" -eq 0 ]
    [ -f "$ROOT/srv/vms/base/noble-server-cloudimg-amd64.img" ]
    [ -f "$ROOT/srv/gns3/appliances/vyos.gns3a" ]
    [ -f "$ROOT/srv/gns3/images/vyos-0.0.0-fixture-generic-amd64.iso" ]
    [ -f "$ROOT/srv/gns3/images/checksums/vyos-0.0.0-fixture-generic-amd64.iso.minisig" ]
    [ -f "$ROOT/srv/gns3/images/checksums/OPNsense-0.0.0-fixture-checksums-amd64.sha256" ]
    [ ! -e "$ROOT/srv/gns3/images/README.txt" ]
    [ -f "$ROOT/opt/enrichment/oui.txt" ]
    [ -f "$ROOT/opt/enrichment/rules/rules/emerging-fixture.rules" ]
    [ -f "$ROOT/srv/docs/gns3-docs/index.html" ]
    [ -f "$ROOT/srv/docs/malcolm/index.html" ]
    [[ "$output" != *"definition without image: vyos"* ]]
    [[ "$output" != *"definition without image: opnsense"* ]]
    echo '{"name": "IOSv"}' > "$BUNDLE/gns3/definitions/cisco-iosv.gns3a"
    run import files --bundle "$BUNDLE" --force
    echo "$output"
    [ "$status" -eq 2 ]
    [[ "$output" == *"WARN  definition without image: cisco-iosv"* ]]
}

@test "files is dry-runnable: nothing lands outside the plan" {
    export KIT_DRY_RUN=1
    run import files --bundle "$BUNDLE"
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"DRY-RUN:"* ]]
    [ ! -e "$ROOT/srv/vms/base/noble-server-cloudimg-amd64.img" ]
}

@test "an unknown subcommand or option is rejected rather than ignored" {
    run import frobnicate --bundle "$BUNDLE"
    [ "$status" -eq 1 ]
    run import gate --bundle "$BUNDLE" --wat
    [ "$status" -eq 1 ]
}
