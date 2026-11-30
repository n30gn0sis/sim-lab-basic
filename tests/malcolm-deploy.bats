#!/usr/bin/env bats
#
# Malcolm is the stack the staging rehearsal burned the most time on. Every
# trap it hit is a refusal here, and every refusal is a test: the installer's
# and auth_setup's interfaces are asserted before use, the port rebind is an
# assert-then-edit that is idempotent and refuses drift, secrets never reach
# the transcript, and start goes through Malcolm's own script.

load helpers/fixtures
load helpers/stubs

setup() {
    kit_test_env
    SCRIPT="$BATS_TEST_DIRNAME/../scripts/r770-malcolm-deploy.sh"
    BUNDLE="$BATS_TEST_TMPDIR/bundle-fixture"
    make_bundle "$BUNDLE"
    make_root "$ROOT"
    export MALCOLM_STUB_LOG="$BATS_TEST_TMPDIR/malcolm-stub.log"
    export MALCOLM_WAIT_SECS=1
    export BATS_TEST_TMPDIR
    stub dpkg 'exit 0'
    # the stub installer is bash; the real one is python -- but scenario_ndjson
    # feeds real python source to `python3 -` (a heredoc), so only redirect the
    # install.py-style call (a script path, not "-") to the bash stub
    stub python3 'case "$1" in -) command -p python3 "$@" ;; *) exec bash "$@" ;; esac'
    # the stack's owner: PUID 1000 in the fixture's config/process.env, in the docker group
    stub getent 'case "$1 $2" in "passwd 1000") echo "labop:x:1000:1000::/home/labop:/bin/bash";; "group docker") echo "docker:x:988:labop";; *) exit 2;; esac'
    stub runuser 'echo "runuser $*" >> "$STUB_LOG"; [ "$1" = -u ] && shift 2; [ "$1" = -- ] && shift; exec "$@"'
    stub free 'echo "               total        used        free"; echo "Mem:             128           4         124"'
    stub_log unzip
    stub_log chown
    stub ss 'echo "LISTEN 0 4096 127.0.0.1:8443 0.0.0.0:*"'
    stub docker 'echo "docker $*" >> "$STUB_LOG"
case "$1" in
  image) [ "$2" = ls ] && cat "$BATS_TEST_TMPDIR/present.txt" 2>/dev/null ;;
  run)   echo "analyst:\$2y\$10\$fixturehash" ;;
  compose) [ "$2" = ps ] && printf "arkime running healthy\nzeek running healthy\nnginx-proxy running healthy\n" ;;
esac
exit 0'
    export SCENARIO_DIR="$BATS_TEST_TMPDIR/no-scenarios"   # tests that want the pack call use_pack
}

malcolm() { kit_run "$SCRIPT" "$@"; }
stub_docker_reporting() {  # docker image ls prints the given tags
    printf '%s\n' "$@" > "$BATS_TEST_TMPDIR/present.txt"
}

# stub_import_bundle — a fake r770-import-bundle.sh that records "<subcommand>
# <argv...>" to $IMPORT_LOG and exits per IMPORT_RC_<SUBCOMMAND> (default 0),
# the same shape as make_bundle's r770-bundle.sh stub. Exercises the
# IMPORT_BUNDLE_CMD test seam `full` uses for its shared steps.
stub_import_bundle() {
    cat > "$BATS_TEST_TMPDIR/import-bundle-stub.sh" <<'STUB'
#!/usr/bin/env bash
echo "import-bundle $*" >> "$IMPORT_LOG"
sub="$1"
var="IMPORT_RC_$(printf '%s' "$sub" | tr 'a-z-' 'A-Z_')"
exit "${!var:-0}"
STUB
    chmod +x "$BATS_TEST_TMPDIR/import-bundle-stub.sh"
    export IMPORT_BUNDLE_CMD="$BATS_TEST_TMPDIR/import-bundle-stub.sh"
    export IMPORT_LOG="$BATS_TEST_TMPDIR/import-bundle.log"
    : > "$IMPORT_LOG"
}

# ── load / assert-tags ──────────────────────────────────────────────────────

@test "assert-tags passes when every listed tag is present" {
    stub_docker_reporting ghcr.io/idaholab/malcolm/arkime:0.0.0-fixture ghcr.io/idaholab/malcolm/nginx-proxy:0.0.0-fixture
    run malcolm assert-tags --bundle "$BUNDLE"
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"all images present"* ]]
}

@test "assert-tags FAILS when a tag is missing, and names it" {
    stub_docker_reporting ghcr.io/idaholab/malcolm/arkime:0.0.0-fixture
    run malcolm assert-tags --bundle "$BUNDLE"
    echo "$output"
    [ "$status" -ne 0 ]
    [[ "$output" == *"nginx-proxy:0.0.0-fixture"* ]]
}

@test "load runs docker load on the bundle's tarball and then asserts the tags" {
    stub_docker_reporting ghcr.io/idaholab/malcolm/arkime:0.0.0-fixture ghcr.io/idaholab/malcolm/nginx-proxy:0.0.0-fixture
    run malcolm load --bundle "$BUNDLE"
    echo "$output"
    [ "$status" -eq 0 ]
    grep -q "^docker load -i $BUNDLE/malcolm/malcolm-images-0.0.0-fixture.tar.gz" "$STUB_LOG"
}

@test "a missing image list never reports success (the subshell regression)" {
    rm "$BUNDLE/malcolm/image-list.txt"
    run malcolm assert-tags --bundle "$BUNDLE"
    echo "$output"
    [ "$status" -ne 0 ]
    [[ "$output" != *"all images present"* ]]
}

@test "a list holding only comments is refused, not treated as 'nothing to check'" {
    printf '# nothing here\n\n' > "$BUNDLE/malcolm/image-list.txt"
    run malcolm assert-tags --bundle "$BUNDLE"
    echo "$output"
    [ "$status" -ne 0 ]
    [[ "$output" != *"all images present"* ]]
}

@test "a bare bundle path still works, as older call sites pass it" {
    stub_docker_reporting ghcr.io/idaholab/malcolm/arkime:0.0.0-fixture ghcr.io/idaholab/malcolm/nginx-proxy:0.0.0-fixture
    run malcolm assert-tags "$BUNDLE"
    [ "$status" -eq 0 ]
}

@test "a non-bundle directory is refused by name" {
    run malcolm assert-tags --bundle "$BATS_TEST_TMPDIR"
    echo "$output"
    [ "$status" -ne 0 ]
    [[ "$output" == *"is not a bundle"* ]]
}

# ── unpack / configure ──────────────────────────────────────────────────────

@test "unpack refuses when the installer's python deps are not installed, naming them" {
    stub dpkg 'case "$*" in *ruamel*) exit 1;; *) exit 0;; esac'
    run malcolm unpack --bundle "$BUNDLE"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"python3-ruamel.yaml"* ]]
    ! grep -q '^unzip' "$STUB_LOG"
}

@test "unpack refuses by name when the unzip package is not installed, before any work" {
    # E2E rehearsal 2026-11-30: nothing installed unzip, and unpack found out at the
    # call itself ("unzip: command not found"). setup's unzip stub stands in for the
    # binary in every other test, so the refusal is judged on the package, as
    # require_pkg does.
    stub dpkg 'case "$*" in "-s unzip") exit 1;; *) exit 0;; esac'
    run malcolm unpack --bundle "$BUNDLE"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"package(s) not installed: unzip"* ]]
    ! grep -q '^unzip' "$STUB_LOG"
    [ ! -d "$ROOT/opt/malcolm" ]
}

@test "unpack unzips the one bundled installer into /opt/malcolm and is idempotent" {
    # the real docker_install.zip (measured on staging VM 9770, 2026-09-25) puts
    # install.py at its root, beside the stack tarball -- not under scripts/
    stub unzip 'echo "unzip $*" >> "$STUB_LOG"; mkdir -p "$ROOT/opt/malcolm"; touch "$ROOT/opt/malcolm/install.py" "$ROOT/opt/malcolm/malcolm_fixture.tar.gz"'
    export ROOT
    run malcolm unpack --bundle "$BUNDLE"
    echo "$output"
    [ "$status" -eq 0 ]
    grep -q "^unzip -o -q $BUNDLE/malcolm/malcolm-0.0.0-fixture-docker_install.zip -d $ROOT/opt/malcolm" "$STUB_LOG"
    run malcolm unpack --bundle "$BUNDLE"
    [[ "$output" == *"already unpacked"* ]]
}

@test "configure renders the template with host-derived values and replays it through the installer" {
    make_malcolm_tree "$ROOT"
    run malcolm configure --bundle "$BUNDLE"
    echo "$output"
    [ "$status" -eq 0 ]
    grep -q -- "--import-malcolm-config-file $ROOT/opt/malcolm/malcolm-config.rendered.json" "$MALCOLM_STUB_LOG"
    grep -q -- '--non-interactive' "$MALCOLM_STUB_LOG"
    # the installer finds its stack tarball in its working directory, so the
    # kit must run it from /opt/malcolm (measured on staging VM 9770, 2026-09-25)
    grep -qx "install.py cwd $ROOT/opt/malcolm" "$MALCOLM_STUB_LOG"
    r="$ROOT/opt/malcolm/malcolm-config.rendered.json"
    ! grep -q '__[A-Z_]*__' "$r"
    grep -q '"osMemory": "24g"' "$r"                # 128 GB host -> 24g (3/16 of RAM)
    grep -q '"lsMemory": "4096m"' "$r"
    grep -q "\"pcapNodeName\": \"$(hostname -s)\"" "$r"
    grep -q '"version": "0.0.0-fixture"' "$r"        # from the fixture zip's name
    grep -q '"arkimeManagePCAP": false' "$r"
    grep -q '"pcapDir": "/data/pcap/raw"' "$r"
    grep -q '^chown 1000:1000 ' "$STUB_LOG"
    [[ "$output" == *"0.0.0.0:443 -> 127.0.0.1:8443"* ]]
}

@test "configure caps the OpenSearch heap at 31g on a very large host and honours --arkime-free-space-g" {
    make_malcolm_tree "$ROOT"
    stub free 'echo "Mem: 512 4 500"'
    run malcolm configure --bundle "$BUNDLE" --arkime-free-space-g 200
    echo "$output"
    [ "$status" -eq 0 ]
    r="$ROOT/opt/malcolm/malcolm-config.rendered.json"
    grep -q '"osMemory": "31g"' "$r"
    grep -q '"arkimeManagePCAP": true' "$r"
    grep -q '"arkimeFreeSpaceG": "200"' "$r"
}

@test "configure refuses when the bundled installer no longer advertises a flag the kit relies on" {
    make_malcolm_tree "$ROOT"
    cat > "$ROOT/opt/malcolm/install.py" <<'STUB'
#!/usr/bin/env bash
echo "install.py $*" >> "$MALCOLM_STUB_LOG"
case " $* " in *" --help "*) echo "usage: install.py [--non-interactive] [--configure] [--skip-splash]"; exit 0;; esac
STUB
    run malcolm configure --bundle "$BUNDLE"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"--import-malcolm-config-file"* ]]
    [[ "$output" == *"BUNDLE_NOTES.md"* ]]
    ! grep -q -- '--configure' "$MALCOLM_STUB_LOG"
}

@test "configure without --capture-ifs keeps live capture off, exactly as before" {
    make_malcolm_tree "$ROOT"
    run malcolm configure --bundle "$BUNDLE"
    echo "$output"
    [ "$status" -eq 0 ]
    r="$ROOT/opt/malcolm/malcolm-config.rendered.json"
    grep -q '"pcapIface": \[\],' "$r"
    grep -q '"captureLiveNetworkTraffic": false,' "$r"
    grep -q '"liveArkime": false,' "$r"
    grep -q '"liveZeek": false,' "$r"
    grep -q '"captureStats": false,' "$r"
    grep -q '"liveSuricata": false,' "$r"
    grep -q '"tweakIface": false,' "$r"
}

@test "configure --capture-ifs turns on live Arkime and Zeek on exactly those interfaces" {
    make_malcolm_tree "$ROOT"
    mkdir -p "$ROOT/sys/class/net/lab_mirror0"
    stub ip 'exit 0'
    run malcolm configure --bundle "$BUNDLE" --capture-ifs lab_mirror0
    echo "$output"
    [ "$status" -eq 0 ]
    r="$ROOT/opt/malcolm/malcolm-config.rendered.json"
    grep -q '"pcapIface": \["lab_mirror0"\],' "$r"
    grep -q '"captureLiveNetworkTraffic": true,' "$r"
    grep -q '"liveArkime": true,' "$r"
    grep -q '"liveZeek": true,' "$r"
    grep -q '"captureStats": true,' "$r"
    grep -q '"liveSuricata": false,' "$r"
    grep -q '"tweakIface": false,' "$r"
    [[ "$output" == *"live capture on: lab_mirror0"* ]]
}

@test "configure --capture-ifs renders several interfaces as one JSON list" {
    make_malcolm_tree "$ROOT"
    mkdir -p "$ROOT/sys/class/net/lab_mirror0" "$ROOT/sys/class/net/cap0"
    stub ip 'exit 0'
    run malcolm configure --bundle "$BUNDLE" --capture-ifs "lab_mirror0 cap0"
    echo "$output"
    [ "$status" -eq 0 ]
    grep -q '"pcapIface": \["lab_mirror0", "cap0"\],' "$ROOT/opt/malcolm/malcolm-config.rendered.json"
}

@test "configure --capture-ifs proves the installer kept every live key in its exported config (F5)" {
    make_malcolm_tree "$ROOT"
    mkdir -p "$ROOT/sys/class/net/lab_mirror0" "$ROOT/sys/class/net/cap0"
    stub ip 'exit 0'
    run malcolm configure --bundle "$BUNDLE" --capture-ifs "lab_mirror0 cap0"
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"PASS  the installer kept live capture on lab_mirror0 cap0 (Zeek live; Arkime via liveArkime)"* ]]
}

@test "configure accepts Arkime capture through netsniff when the installer turns liveArkime off (measured on staging)" {
    make_malcolm_tree "$ROOT"
    mkdir -p "$ROOT/sys/class/net/lab_mirror0"
    stub ip 'exit 0'
    MALCOLM_STUB_EXPORT_SED='s/"liveArkime": true/"liveArkime": false/; s/"pcapNetSniff": false/"pcapNetSniff": true/' \
        run malcolm configure --bundle "$BUNDLE" --capture-ifs lab_mirror0
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"PASS  the installer kept live capture on lab_mirror0 (Zeek live; Arkime via pcapNetSniff)"* ]]
}

@test "configure FAILs when the installer kept no capture path into Arkime" {
    make_malcolm_tree "$ROOT"
    mkdir -p "$ROOT/sys/class/net/lab_mirror0"
    stub ip 'exit 0'
    MALCOLM_STUB_EXPORT_SED='s/"liveArkime": true/"liveArkime": false/' \
        run malcolm configure --bundle "$BUNDLE" --capture-ifs lab_mirror0
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"FAIL  the installer kept no capture path into Arkime (liveArkime, pcapNetSniff, pcapTcpDump all off)"* ]]
}

@test "configure reconfigures an extracted stack with the stack's own installer, from inside the stack" {
    make_malcolm_tree "$ROOT"
    # once the stack is extracted, the zip-root installer refuses ("already
    # exists"); the stack carries scripts/install.py to reconfigure itself
    cp "$ROOT/opt/malcolm/install.py" "$ROOT/opt/malcolm/malcolm/scripts/install.py"
    run malcolm configure --bundle "$BUNDLE"
    echo "$output"
    [ "$status" -eq 0 ]
    grep -qx "install.py cwd $ROOT/opt/malcolm/malcolm" "$MALCOLM_STUB_LOG"
    ! grep -qx "install.py cwd $ROOT/opt/malcolm" "$MALCOLM_STUB_LOG"
    [[ "$output" == *"reconfiguring the extracted stack with its own installer"* ]]
}

@test "configure --capture-ifs FAILs, naming the key, when the installer's export dropped liveZeek (F5)" {
    make_malcolm_tree "$ROOT"
    mkdir -p "$ROOT/sys/class/net/lab_mirror0"
    stub ip 'exit 0'
    MALCOLM_STUB_EXPORT_DROP=liveZeek run malcolm configure --bundle "$BUNDLE" --capture-ifs lab_mirror0
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"FAIL  the installer did not keep \"liveZeek\": true — live capture will not start; read $ROOT/opt/malcolm/malcolm-config.exported.json"* ]]
    [[ "$output" != *"did not keep \"liveArkime\""* ]]
}

@test "status reads live capture from the installer's export, and labels a rendered-only config unconfirmed (F5)" {
    make_malcolm_tree "$ROOT"
    mkdir -p "$ROOT/sys/class/net/lab_mirror0"
    stub ip 'exit 0'
    run malcolm configure --bundle "$BUNDLE" --capture-ifs lab_mirror0
    [ "$status" -eq 0 ]
    run malcolm status
    echo "$output"
    [[ "$output" == *'live capture'*'on ["lab_mirror0"]'* ]]
    [[ "$output" != *"not yet confirmed"* ]]
    rm -f "$ROOT/opt/malcolm/malcolm-config.exported.json"
    run malcolm status
    echo "$output"
    [[ "$output" == *'on ["lab_mirror0"] (rendered, not yet confirmed)'* ]]
}

@test "configure refuses a capture interface that does not exist, pointing a lab-* name at labnet" {
    make_malcolm_tree "$ROOT"
    run malcolm configure --bundle "$BUNDLE" --capture-ifs lab_mirror0
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"capture interface lab_mirror0 does not exist"* ]]
    [[ "$output" == *"r770-gns3-deploy.sh labnet"* ]]
    ! grep -q -- '--configure' "$MALCOLM_STUB_LOG"
}

@test "configure refuses a capture interface that carries an address (rule 8)" {
    make_malcolm_tree "$ROOT"
    mkdir -p "$ROOT/sys/class/net/cap0"
    stub ip 'case "$*" in *"addr show dev cap0"*) echo "3: cap0    inet 10.0.0.9/24 scope global cap0";; esac; exit 0'
    run malcolm configure --bundle "$BUNDLE" --capture-ifs cap0
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"capture interface cap0 carries an address"* ]]
    ! grep -q -- '--configure' "$MALCOLM_STUB_LOG"
}

@test "configure refuses a repeated, empty or malformed --capture-ifs" {
    make_malcolm_tree "$ROOT"
    mkdir -p "$ROOT/sys/class/net/lab_mirror0"
    stub ip 'exit 0'
    run malcolm configure --bundle "$BUNDLE" --capture-ifs "lab_mirror0 lab_mirror0"
    [ "$status" -eq 1 ]
    [[ "$output" == *"names lab_mirror0 twice"* ]]
    run malcolm configure --bundle "$BUNDLE" --capture-ifs ""
    [ "$status" -eq 1 ]
    [[ "$output" == *"names no interface"* ]]
    run malcolm configure --bundle "$BUNDLE" --capture-ifs 'bad"name'
    [ "$status" -eq 1 ]
    [[ "$output" == *"not an interface name"* ]]
    ! grep -q -- '--configure' "$MALCOLM_STUB_LOG"
}

# ── configure turns Arkime ESP tracking on (measured on staging VM 9770,
# 2026-09-26: Malcolm's Arkime tracks no ESP by default, so no ESP scenario
# ever became a session, until ARKIME_default__trackESP=true was added to
# config/arkime.env) ─────────────────────────────────────────────────────────

@test "configure turns Arkime's ESP tracking on in config/arkime.env" {
    make_malcolm_tree "$ROOT"
    run malcolm configure --bundle "$BUNDLE"
    echo "$output"
    [ "$status" -eq 0 ]
    f="$ROOT/opt/malcolm/malcolm/config/arkime.env"
    [ "$(grep -c '^ARKIME_default__trackESP=' "$f")" -eq 1 ]
    grep -qx 'ARKIME_default__trackESP=true' "$f"
    [[ "$output" == *"PASS  trackESP turned on in $f — ESP (IP protocol 50) becomes an Arkime session"* ]]
}

@test "a second configure leaves exactly one trackESP line, already on" {
    make_malcolm_tree "$ROOT"
    run malcolm configure --bundle "$BUNDLE"
    [ "$status" -eq 0 ]
    f="$ROOT/opt/malcolm/malcolm/config/arkime.env"
    run malcolm configure --bundle "$BUNDLE"
    echo "$output"
    [ "$status" -eq 0 ]
    [ "$(grep -c '^ARKIME_default__trackESP=' "$f")" -eq 1 ]
    [[ "$output" == *"PASS  trackESP already on in $f"* ]]
}

@test "configure replaces a pre-existing trackESP=false rather than duplicating it" {
    make_malcolm_tree "$ROOT"
    printf 'ARKIME_default__trackESP=false\n' >> "$ROOT/opt/malcolm/malcolm/config/arkime.env"
    run malcolm configure --bundle "$BUNDLE"
    echo "$output"
    [ "$status" -eq 0 ]
    f="$ROOT/opt/malcolm/malcolm/config/arkime.env"
    [ "$(grep -c '^ARKIME_default__trackESP=' "$f")" -eq 1 ]
    grep -qx 'ARKIME_default__trackESP=true' "$f"
    [[ "$output" == *"PASS  trackESP turned on in $f (was: false)"* ]]
}

@test "configure FAILs, naming the file, when the installer did not write arkime.env" {
    make_malcolm_tree "$ROOT"
    rm -f "$ROOT/opt/malcolm/malcolm/config/arkime.env"
    run malcolm configure --bundle "$BUNDLE"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"FAIL  $ROOT/opt/malcolm/malcolm/config/arkime.env is missing — the installer did not write it"* ]]
}

@test "configure --dry-run prints the ESP-tracking change and makes none of it" {
    make_malcolm_tree "$ROOT"
    run malcolm configure --bundle "$BUNDLE" --dry-run
    echo "$output"
    [ "$status" -eq 0 ]
    f="$ROOT/opt/malcolm/malcolm/config/arkime.env"
    [[ "$output" == *"DRY-RUN: set ARKIME_default__trackESP=true in $f"* ]]
    ! grep -q trackESP "$f"
}

# ── rebind ──────────────────────────────────────────────────────────────────

@test "rebind rewrites exactly one publish line and is idempotent" {
    make_malcolm_tree "$ROOT"
    run malcolm rebind
    echo "$output"
    [ "$status" -eq 0 ]
    c="$ROOT/opt/malcolm/malcolm/docker-compose.yml"
    [ "$(grep -c '    - 127.0.0.1:8443:443/tcp' "$c")" -eq 1 ]
    ! grep -q '0.0.0.0:443:443' "$c"
    run malcolm rebind
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"already bound"* ]]
}

@test "rebind refuses a compose file whose format moved, and leaves it untouched" {
    make_malcolm_tree "$ROOT"
    c="$ROOT/opt/malcolm/malcolm/docker-compose.yml"
    sed -i 's|    - 0.0.0.0:443:443/tcp|    - "443:443"|' "$c"
    before=$(sha256sum "$c")
    run malcolm rebind
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"format is not the one this edit was written for"* ]]
    [ "$(sha256sum "$c")" = "$before" ]
}

# ── secrets / auth ──────────────────────────────────────────────────────────

@test "auth refuses when auth_setup no longer advertises a flag, and never invokes it" {
    make_malcolm_tree "$ROOT"
    malcolm secrets >/dev/null
    export MALCOLM_STUB_AUTH_FLAGS="auth-noninteractive auth-method auth-admin-username"
    run malcolm auth --bundle "$BUNDLE"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"--auth-generate-keycloak-db-password"* ]]
    ! grep -q '^auth_setup --auth-noninteractive' "$MALCOLM_STUB_LOG"
}

@test "auth derives the nginx-proxy image from the bundle's list and never prints the password" {
    make_malcolm_tree "$ROOT"
    malcolm secrets >/dev/null
    pw=$(head -1 "$ROOT/etc/lab/secrets/malcolm-admin.pw")
    run malcolm auth --bundle "$BUNDLE"
    echo "$output"
    [ "$status" -eq 0 ]
    grep -q 'docker run --rm --network none -e PW=.* --entrypoint sh ghcr.io/idaholab/malcolm/nginx-proxy:0.0.0-fixture' "$STUB_LOG"
    grep -q '^auth_setup --auth-noninteractive --auth-method basic --auth-admin-username analyst' "$MALCOLM_STUB_LOG"
    [[ "$output" != *"$pw"* ]]
    [ -s "$ROOT/opt/malcolm/malcolm/nginx/htpasswd" ]
}

@test "auth dies when the bundle's list carries no nginx-proxy image" {
    make_malcolm_tree "$ROOT"
    malcolm secrets >/dev/null
    printf 'ghcr.io/idaholab/malcolm/arkime:0.0.0-fixture\n' > "$BUNDLE/malcolm/image-list.txt"
    run malcolm auth --bundle "$BUNDLE"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"nginx-proxy"* ]]
}

@test "auth is idempotent once the material exists" {
    make_malcolm_tree "$ROOT"
    malcolm secrets >/dev/null
    echo "x" > "$ROOT/opt/malcolm/malcolm/nginx/htpasswd"
    run malcolm auth --bundle "$BUNDLE"
    [ "$status" -eq 0 ]
    [[ "$output" == *"already present"* ]]
    ! grep -q '^auth_setup' "$MALCOLM_STUB_LOG"
}

# ── start ───────────────────────────────────────────────────────────────────

@test "start uses Malcolm's own start script, never raw compose up, and waits for health" {
    make_malcolm_tree "$ROOT"
    echo "x" > "$ROOT/opt/malcolm/malcolm/nginx/htpasswd"
    malcolm rebind >/dev/null
    run malcolm start
    echo "$output"
    [ "$status" -eq 0 ]
    grep -q '^start' "$MALCOLM_STUB_LOG"
    ! grep -q 'compose up' "$STUB_LOG"
    [[ "$output" == *"all 3 services running/healthy"* ]]
    [[ "$output" == *"127.0.0.1:8443"* ]]
}

@test "start refuses before auth material exists, and before the rebind" {
    make_malcolm_tree "$ROOT"
    run malcolm start
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"run auth first"* ]]
    echo "x" > "$ROOT/opt/malcolm/malcolm/nginx/htpasswd"
    run malcolm start
    [ "$status" -eq 1 ]
    [[ "$output" == *"run rebind first"* ]]
}

@test "start FAILs, naming the count, when services are still not ready at the deadline" {
    make_malcolm_tree "$ROOT"
    echo "x" > "$ROOT/opt/malcolm/malcolm/nginx/htpasswd"
    malcolm rebind >/dev/null
    stub docker 'case "$1 $2" in "compose ps") printf "arkime running starting\nzeek running healthy\n";; esac; exit 0'
    run malcolm start
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"1 of 2 services not ready"* ]]
}


# who owns the wildcard 443 listener decides: the front door's nginx is expected
# (a re-entry on an installed host), Malcolm's docker-proxy means the rebind did not take
start_443() {  # start_443 <ss lines…> — a started stack whose ss -ltnp prints these lines too
    make_malcolm_tree "$ROOT"; echo "x" > "$ROOT/opt/malcolm/malcolm/nginx/htpasswd"
    malcolm rebind >/dev/null
    printf '%s\n' 'echo "LISTEN 0 4096 127.0.0.1:8443 0.0.0.0:*"' > "$BATS_TEST_TMPDIR/ss-body"
    local l; for l in "$@"; do printf 'echo %q\n' "$l" >> "$BATS_TEST_TMPDIR/ss-body"; done
    stub ss "$(cat "$BATS_TEST_TMPDIR/ss-body")"
}
@test "start: a wildcard 443 listener owned by nginx is the front door, a PASS" {
    start_443 'LISTEN 0 511 0.0.0.0:443 0.0.0.0:* users:(("nginx",pid=1,fd=6))' 'LISTEN 0 511 [::]:443 [::]:* users:(("nginx",pid=1,fd=7))'
    run malcolm start; echo "$output"; [ "$status" -eq 0 ]
    [[ "$output" == *"PASS  "*"443"*"front door's nginx"*"not Malcolm"* ]]
}
@test "start: a wildcard 443 listener owned by docker-proxy is a FAIL naming rebind" {
    start_443 'LISTEN 0 4096 0.0.0.0:443 0.0.0.0:* users:(("docker-proxy",pid=7,fd=4))'
    run malcolm start; echo "$output"; [ "$status" -eq 1 ]
    [[ "$output" == *"FAIL  "*"docker-proxy"*"rebind"* ]]
}
@test "start: a wildcard 443 listener nobody can name, or another program, stays a WARN naming the owner if known" {
    start_443 'LISTEN 0 4096 0.0.0.0:443 0.0.0.0:*'
    run malcolm start; echo "$output"; [ "$status" -eq 2 ]
    [[ "$output" == *"WARN  "*"443"* ]]
    start_443 'LISTEN 0 4096 *:443 *:* users:(("haproxy",pid=9,fd=3))'
    run malcolm start; echo "$output"; [ "$status" -eq 2 ]
    [[ "$output" == *"WARN  "*"haproxy"* ]]
}
@test "start: no wildcard 443 listener is the existing PASS" {
    start_443
    run malcolm start; echo "$output"; [ "$status" -eq 0 ]
    [[ "$output" == *"PASS  nothing on 0.0.0.0:443"* ]]
}

# ── dashboards and arkime views ─────────────────────────────────────────────
# The stack is a curl stub: these prove the kit's side of the contract — that
# it reads the index pattern rather than assuming one, that it asserts every
# saved object back after an import that claims success, and that the admin
# credential reaches curl through a netrc and never through argv.

malcolm_secret() {  # the admin credential the API calls authenticate with
    mkdir -p "$ROOT/etc/lab/secrets"
    printf 'fixture-credential\n' > "$ROOT/etc/lab/secrets/malcolm-admin.pw"
}

stub_curl_osd() {  # a stack that answers; $1.. are the object ids that exist
    # The Arkime side models the answers measured on Malcolm's Arkime (staging
    # VM, through 127.0.0.1:8443): the pre-5 /api/user/views is a 404 "Old
    # API"; GET /api/views is {"data":[...]}; GET /sessions sets the
    # ARKIME-COOKIE cookie (URL-encoded); POST /api/view without the
    # x-arkime-cookie header is "Missing token", with it the view is stored
    # (twice if posted twice: Arkime refuses no duplicate). views.json is the
    # list Arkime holds; touch views.nostore for an Arkime that accepts a post
    # and stores nothing.
    printf '%s\n' "$@" > "$BATS_TEST_TMPDIR/present-objects.txt"
    : > "$BATS_TEST_TMPDIR/views.json"
    [ -s "$BATS_TEST_TMPDIR/index-patterns.json" ] || \
        printf '{"saved_objects":[{"type":"index-pattern","id":"idx-net","attributes":{"title":"lab-sessions-*"}}]}' \
            > "$BATS_TEST_TMPDIR/index-patterns.json"
    stub curl "$(cat <<'EOF'
echo "curl $*" >> "$STUB_LOG"
T="$BATS_TEST_TMPDIR"
url=""; method=GET; fail=0; jar=""; data=""; hdrs=""
while [ $# -gt 0 ]; do
  case "$1" in
    -X) method="$2"; shift ;;
    -c) jar="$2"; stat -c %a "$2" >> "$T/secret-modes.log"; shift ;;
    -d) data="$2"; shift ;;
    -H) case "$2" in
          @*) hdrs="$hdrs$(cat "${2#@}")"$'\n'; stat -c %a "${2#@}" >> "$T/secret-modes.log" ;;
        esac; shift ;;
    --fail) fail=1 ;;
    https://*) url="$1" ;;
  esac
  shift
done
case "$url" in
  */api/status*)               echo '{"status":{"overall":{"state":"green"}}}' ;;
  */_find*type=search*)        cat "$T/objects.json" 2>/dev/null || echo '{"saved_objects":[]}' ;;
  */_find*type=index-pattern*) cat "$T/index-patterns.json" ;;
  */_find*)                    cat "$T/objects.json" 2>/dev/null || echo '{"saved_objects":[]}' ;;
  */_import*)                  echo '{"success":true}' ;;
  */arkime/api/user/views*)    printf 'Old API'; [ "$fail" = 1 ] && exit 22 ;;
  */arkime/api/views)          v=$(cat "$T/views.json" 2>/dev/null); printf '{"data":%s}' "${v:-[]}" ;;
  */arkime/sessions)
      [ -n "$jar" ] && printf '# Netscape HTTP Cookie File\n#HttpOnly_127.0.0.1\tFALSE\t/\tTRUE\t0\tARKIME-COOKIE\ttok%%3Dabc\n' > "$jar"
      echo '<html>' ;;
  */arkime/api/view)
      printf '%s' "$hdrs" >> "$T/view-headers.log"
      if [ "$method" = POST ] && printf '%s' "$hdrs" | grep -q '^x-arkime-cookie: '; then
        if [ ! -e "$T/views.nostore" ]; then
          v=$(cat "$T/views.json" 2>/dev/null)
          case "$v" in ''|'[]') v="[$data]" ;; *) v="${v%]},$data]" ;; esac
          printf '%s' "$v" > "$T/views.json"
        fi
        echo '{"success":true,"text":"Created view!"}'
      else
        echo '{"success":false,"text":"Missing token","i18n":"api.viewer.missingToken"}'
      fi ;;
  */saved_objects/*)
      id="${url##*/}"
      if grep -qxF "$id" "$T/present-objects.txt" 2>/dev/null; then
        echo "{\"id\":\"$id\"}"
      else
        echo '{"statusCode":404}'
      fi ;;
esac
exit 0
EOF
)"
}

stub_curl_down() { stub curl 'echo "curl $*" >> "$STUB_LOG"; exit 7'; }

ipsec_ids() {  # every id the shipped template declares
    sed -n 's/^{"id":"\([^"]*\)".*/\1/p' config/malcolm/dashboards/ipsec.ndjson.template
}

@test "inventory SKIPs with a reason when Dashboards does not answer, and changes nothing" {
    make_malcolm_tree "$ROOT"; malcolm_secret
    stub_curl_down
    run malcolm inventory
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"SKIP"* ]]
    [[ "$output" == *"did not answer on 127.0.0.1:8443"* ]]
}

@test "inventory lists what the stack holds, grouped by type" {
    make_malcolm_tree "$ROOT"; malcolm_secret
    printf '{"saved_objects":[{"type":"index-pattern","id":"idx-net","attributes":{"title":"lab-sessions-*"}},{"type":"dashboard","id":"malcolm-overview","attributes":{"title":"Malcolm Overview"}}]}' \
        > "$BATS_TEST_TMPDIR/objects.json"
    stub_curl_osd
    run malcolm inventory
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"idx-net"* ]]
    [[ "$output" == *"malcolm-overview"* ]]
    [[ "$output" == *"Malcolm Overview"* ]]
}

@test "dashboards refuses to choose between several index patterns, and names them" {
    make_malcolm_tree "$ROOT"; malcolm_secret
    printf '{"saved_objects":[{"type":"index-pattern","id":"idx-net","attributes":{"title":"lab-sessions-*"}},{"type":"index-pattern","id":"idx-other","attributes":{"title":"lab-other-*"}}]}' \
        > "$BATS_TEST_TMPDIR/index-patterns.json"
    stub_curl_osd
    run malcolm dashboards
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"2 index patterns"* ]]
    [[ "$output" == *"--index-pattern"* ]]
    [[ "$output" == *"does not choose for you"* ]]
}

@test "dashboards takes the index pattern it is given, by title, and renders it in" {
    make_malcolm_tree "$ROOT"; malcolm_secret
    printf '{"saved_objects":[{"type":"index-pattern","id":"idx-net","attributes":{"title":"lab-sessions-*"}},{"type":"index-pattern","id":"idx-other","attributes":{"title":"lab-other-*"}}]}' \
        > "$BATS_TEST_TMPDIR/index-patterns.json"
    stub_curl_osd $(ipsec_ids)
    run malcolm dashboards --index-pattern 'lab-sessions-*'
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"index pattern: idx-net"* ]]
    grep -q '"id":"idx-net"' "$ROOT/opt/malcolm/ipsec.ndjson"
    run grep -c '__NETWORK_INDEX_PATTERN_ID__' "$ROOT/opt/malcolm/ipsec.ndjson"
    [ "$status" -ne 0 ]
}

@test "dashboards asserts every saved object back and PASSes when they all landed" {
    make_malcolm_tree "$ROOT"; malcolm_secret
    stub_curl_osd $(ipsec_ids)
    run malcolm dashboards
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"lab-ipsec-overview"* ]]
    [[ "$output" == *"saved object(s) present"* ]]
}

@test "dashboards regression: an import that claims success with an object missing is a FAIL that names it" {
    make_malcolm_tree "$ROOT"; malcolm_secret
    # the import reports {"success":true} but the dashboard never landed
    stub_curl_osd lab-ipsec-esp lab-ipsec-ah lab-ipsec-ike lab-ipsec-natt lab-ipsec-all
    run malcolm dashboards
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"MISSING dashboard/lab-ipsec-overview"* ]]
    [[ "$output" == *"absent after import"* ]]
}

@test "dashboards sends the credential through a netrc, never through argv" {
    make_malcolm_tree "$ROOT"; malcolm_secret
    stub_curl_osd $(ipsec_ids)
    run malcolm dashboards
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" != *"fixture-credential"* ]]
    run grep -c 'fixture-credential' "$STUB_LOG"
    [ "$status" -ne 0 ]
    grep -q -- '--netrc-file' "$STUB_LOG"
}

@test "the Malcolm netrc is written in one place, scripts/lib/malcolm-api.sh, which both API users source" {
    cd "$BATS_TEST_DIRNAME/.."
    run grep -l -- '--netrc-file' scripts/*.sh scripts/lib/*.sh
    [ "$output" = "scripts/lib/malcolm-api.sh" ]
    grep -q '^\. "$(dirname "${BASH_SOURCE\[0\]}")/lib/malcolm-api.sh"' scripts/r770-malcolm-deploy.sh
}

@test "arkime-views posts every view in the kit's file and reads them all back" {
    make_malcolm_tree "$ROOT"; malcolm_secret
    stub_curl_osd
    run malcolm arkime-views
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"IPsec - ESP payload"* ]]
    [[ "$output" == *"view(s) present"* ]]
    grep -q 'ip.protocol == 50' "$STUB_LOG"
}

@test "arkime-views FAILs, naming the view, when Arkime accepted the post but stored nothing" {
    make_malcolm_tree "$ROOT"; malcolm_secret
    stub_curl_osd
    touch "$BATS_TEST_TMPDIR/views.nostore"
    run malcolm arkime-views
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"MISSING IPsec - ESP payload"* ]]
    [[ "$output" == *"did not store them"* ]]
}

@test "arkime-views dies naming the endpoint when Arkime's view API does not answer" {
    make_malcolm_tree "$ROOT"; malcolm_secret
    stub_curl_down
    run malcolm arkime-views
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"GET /api/views"* ]]
    [[ "$output" == *"BUNDLE_NOTES.md"* ]]
}

@test "arkime-views sends Arkime's cookie token only through a 0600 header file, URL-decoded, and removes it" {
    make_malcolm_tree "$ROOT"; malcolm_secret
    stub_curl_osd
    run malcolm arkime-views
    echo "$output"
    [ "$status" -eq 0 ]
    # the token came from the sessions page's cookie jar ...
    grep -q 'arkime/sessions' "$STUB_LOG"
    # ... reached every POST as a header read from a file, decoded (%3D -> =)
    grep -qx 'x-arkime-cookie: tok=abc' "$BATS_TEST_TMPDIR/view-headers.log"
    run grep -c 'Missing token' <<< "$output"
    [ "$output" = 0 ]
    # ... and never through argv or the transcript
    run grep -cE 'tok=abc|tok%3Dabc|x-arkime-cookie' "$STUB_LOG"
    [ "$output" = 0 ]
    run malcolm arkime-views
    [[ "$output" != *"tok=abc"* ]] && [[ "$output" != *"tok%3Dabc"* ]]
    # the jar and the header file are 0600, and live only for the run
    [ -s "$BATS_TEST_TMPDIR/secret-modes.log" ]
    run grep -cvx 600 "$BATS_TEST_TMPDIR/secret-modes.log"
    [ "$output" = 0 ]
    for f in $(grep -oE -- '(-c|-H @)[^ ]+' "$STUB_LOG" | sed -E 's/^(-c|-H @)//' | sort -u); do
        [ ! -e "$f" ] || { echo "left behind: $f"; return 1; }
    done
}

@test "arkime-views dies naming the cookie when Arkime hands out no token, and posts nothing" {
    make_malcolm_tree "$ROOT"; malcolm_secret
    stub_curl_osd
    # an Arkime whose sessions page sets no cookie
    sed -i 's|\[ -n "\$jar" \] \&\&|false \&\&|' "$BIN/curl"
    run malcolm arkime-views
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"/arkime/sessions"* ]]
    [[ "$output" == *"ARKIME-COOKIE"* ]]
    run grep -c -- '-X POST' "$STUB_LOG"
    [ "$output" = 0 ]
}

@test "arkime-views leaves a view already present by name as it is, so a rerun adds nothing" {
    make_malcolm_tree "$ROOT"; malcolm_secret
    stub_curl_osd
    printf '[{"name":"IPsec - ESP payload","expression":"ip.protocol == 50","users":"","user":"analyst","id":"x1"}]' \
        > "$BATS_TEST_TMPDIR/views.json"
    run malcolm arkime-views
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"present IPsec - ESP payload"* ]]
    [[ "$output" == *"+ POST /api/view   (IPsec - AH authenticated)"* ]]
    run grep -c '"name":"IPsec - ESP payload"' "$STUB_LOG"
    [ "$output" = 0 ]
    # a second run finds every view by name: no POST, and no token needed
    : > "$STUB_LOG"
    run malcolm arkime-views
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"view(s) present"* ]]
    run grep -c -- '-X POST' "$STUB_LOG"
    [ "$output" = 0 ]
    run grep -c 'arkime/sessions' "$STUB_LOG"
    [ "$output" = 0 ]
    run grep -o '"name":"IPsec - AH authenticated"' "$BATS_TEST_TMPDIR/views.json"
    [ "${#lines[@]}" -eq 1 ]
}

@test "every fixed view name keeps to the characters Arkime stores ([-a-zA-Z0-9_: ])" {
    run bash -c "sed -n 's/^\\([^#|][^|]*\\)|.*/\\1/p' config/malcolm/arkime-views/*.views | LC_ALL=C grep -v '^[-a-zA-Z0-9_: ]*\$'"
    echo "$output"
    [ -z "$output" ]
}

@test "arkime-views refuses a view name outside Arkime's character set before posting anything, naming it" {
    make_malcolm_tree "$ROOT"; malcolm_secret
    export SCENARIO_DIR="$BATS_TEST_TMPDIR/dotted-pack"
    mkdir -p "$SCENARIO_DIR/lab.v2"
    printf 'name=lab.v2\nrange=10.250.0.0/16\n' > "$SCENARIO_DIR/lab.v2/scenario.conf"
    printf 'icmp||10.250.0.1/32|10.250.0.2/32\n' > "$SCENARIO_DIR/lab.v2/expect.txt"
    stub_curl_osd
    run malcolm arkime-views
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"'Scenario lab.v2 - all traffic'"* ]]
    [[ "$output" == *"[-a-zA-Z0-9_: ]"* ]]
    run grep -c -- '-X POST' "$STUB_LOG"
    [ "$output" = 0 ]
}

# ── the scenario pack's generated objects ────────────────────────────────────
use_pack() { export SCENARIO_DIR="$BATS_TEST_DIRNAME/../scenarios"; }

pack_ids() {  # every id dashboards should generate from $SCENARIO_DIR, in file order
    local d s n i
    for d in "$SCENARIO_DIR"/*/; do
        s=$(basename "$d"); echo "lab-scenario-$s"
        n=$(grep -cvE '^(#|$)' "$d/expect.txt")
        for i in $(seq 1 "$n"); do echo "lab-scenario-$s-row-$i"; done
    done
    echo lab-scenarios-overview
}

search_of() {  # search_of <ndjson> <id> — its title, then its query
    python3 -c 'import json, sys
for l in open(sys.argv[1]):
    o = json.loads(l)
    if o["id"] == sys.argv[2]:
        print(o["attributes"]["title"])
        print(json.loads(o["attributes"]["kibanaSavedObjectMeta"]["searchSourceJSON"])["query"]["query"])' "$1" "$2"
}

bad_pack() {  # a one-scenario pack whose second row the translator refuses
    export SCENARIO_DIR="$BATS_TEST_TMPDIR/bad-pack"
    mkdir -p "$SCENARIO_DIR/bad"
    printf 'name=bad\nrange=10.250.0.0/16\n' > "$SCENARIO_DIR/bad/scenario.conf"
    printf 'icmp||10.250.0.1/32|10.250.0.2/32\nsctp||10.250.0.1/32|10.250.0.2/32\n' > "$SCENARIO_DIR/bad/expect.txt"
}

@test "dashboards generates a range search per scenario, a search per expect row, and an overview of exactly the range searches" {
    make_malcolm_tree "$ROOT"; malcolm_secret; use_pack
    stub_curl_osd $(ipsec_ids) $(pack_ids)
    run malcolm dashboards
    echo "$output"
    [ "$status" -eq 0 ]
    f="$ROOT/opt/malcolm/scenarios.ndjson"
    [ "$(sed -n 's/^{"id":"\([^"]*\)".*/\1/p' "$f")" = "$(pack_ids)" ]
    run python3 -c 'import json, sys
d = [json.loads(l) for l in open(sys.argv[1]) if json.loads(l)["type"] == "dashboard"][0]
print(d["attributes"]["title"]); print(" ".join(r["id"] for r in d["references"]))' "$f"
    [ "${lines[0]}" = "Lab scenarios - Overview (lab)" ]
    [ "${lines[1]}" = "$(for d in "$SCENARIO_DIR"/*/; do printf 'lab-scenario-%s ' "$(basename "$d")"; done | sed 's/ $//')" ]
    grep -q '"id":"idx-net"' "$f"
    run grep -c '__NETWORK_INDEX_PATTERN_ID__' "$f"
    [ "$output" = 0 ]
}

@test "a generated row search carries the translator's KQL; the range search, the scenario's range" {
    make_malcolm_tree "$ROOT"; malcolm_secret; use_pack
    stub_curl_osd $(ipsec_ids) $(pack_ids)
    run malcolm dashboards
    [ "$status" -eq 0 ]
    f="$ROOT/opt/malcolm/scenarios.ndjson"
    run search_of "$f" lab-scenario-bgp-row-1
    [ "${lines[0]}" = 'Scenario bgp - tcp/179 10.204.0.0/24 -> 10.204.0.0/24 (lab)' ]
    [ "${lines[1]}" = 'network.transport:tcp and (source.port:179 or destination.port:179) and ((source.ip:"10.204.0.0/24" and destination.ip:"10.204.0.0/24") or (source.ip:"10.204.0.0/24" and destination.ip:"10.204.0.0/24" and destination.packets > 0))' ]
    run search_of "$f" lab-scenario-bgp
    [ "${lines[0]}" = 'Scenario bgp - all traffic (lab)' ]
    [ "${lines[1]}" = 'source.ip:"10.204.0.0/16" or destination.ip:"10.204.0.0/16"' ]
}

@test "the generated objects are identical across runs, so a re-import overwrites rather than piles up" {
    make_malcolm_tree "$ROOT"; malcolm_secret; use_pack
    stub_curl_osd $(ipsec_ids) $(pack_ids)
    run malcolm dashboards
    [ "$status" -eq 0 ]
    cp "$ROOT/opt/malcolm/scenarios.ndjson" "$BATS_TEST_TMPDIR/first.ndjson"
    run malcolm dashboards
    [ "$status" -eq 0 ]
    cmp "$BATS_TEST_TMPDIR/first.ndjson" "$ROOT/opt/malcolm/scenarios.ndjson"
}

@test "a generated object that did not land is a FAIL that names it" {
    make_malcolm_tree "$ROOT"; malcolm_secret; use_pack
    stub_curl_osd $(ipsec_ids) $(pack_ids | grep -v '^lab-scenarios-overview$')
    run malcolm dashboards
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"MISSING dashboard/lab-scenarios-overview"* ]]
}

@test "a row the translator refuses stops dashboards before any import, naming the file and the row" {
    make_malcolm_tree "$ROOT"; malcolm_secret; bad_pack
    stub_curl_osd $(ipsec_ids)
    run malcolm dashboards
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"refusing scenarios/bad/expect.txt row 2: unknown protocol 'sctp'"* ]]
    run grep -c '_import' "$STUB_LOG"
    [ "$output" = 0 ]
}

# ── arkime-views generates the scenario pack's views ─────────────────────────

pack_view_names() {  # every view name arkime-views should generate from $SCENARIO_DIR
    local d s n p port src dst
    for d in "$SCENARIO_DIR"/*/; do
        s=$(basename "$d"); echo "Scenario $s - all traffic"; n=0
        grep -vE '^(#|$)' "$d/expect.txt" | while IFS='|' read -r p port src dst; do
            n=$((n + 1)); echo "Scenario $s - row $n $p${port:+ $port}"
        done
    done
}

@test "arkime-views posts a range view and a view per expect row for every scenario, and reads them all back" {
    make_malcolm_tree "$ROOT"; malcolm_secret; use_pack
    stub_curl_osd
    run malcolm arkime-views
    echo "$output"
    [ "$status" -eq 0 ]
    while IFS= read -r v; do
        [[ "$output" == *"ok      $v"* ]] || { echo "not read back: $v"; return 1; }
    done < <(pack_view_names)
    [[ "$output" == *"ok      Scenario bgp - row 1 tcp 179"* ]]
    [[ "$output" == *"ok      Scenario ospf - row 1 ospf"* ]]
    [[ "$output" == *"view(s) present"* ]]
    grep -qF 'ip.protocol == tcp && port == 179 && ((ip.src == 10.204.0.0/24 && ip.dst == 10.204.0.0/24) || (ip.src == 10.204.0.0/24 && ip.dst == 10.204.0.0/24 && packets.dst > 0))' "$STUB_LOG"
    grep -qF '"name":"Scenario bgp - all traffic","expression":"ip == 10.204.0.0/16"' "$STUB_LOG"
    grep -qF 'ip.protocol == 89 && ((ip.src == 10.203.23.0/24 && ip.dst == 224.0.0.5/32) || (ip.src == 224.0.0.5/32 && ip.dst == 10.203.23.0/24 && packets.dst > 0))' "$STUB_LOG"
}

@test "a generated row view's posted expression carries the either-orientation alternative (||) intact" {
    make_malcolm_tree "$ROOT"; malcolm_secret; use_pack
    stub_curl_osd
    run malcolm arkime-views
    echo "$output"
    [ "$status" -eq 0 ]
    grep -qF '"name":"Scenario bgp - row 1 tcp 179","expression":"ip.protocol == tcp && port == 179 && ((ip.src == 10.204.0.0/24 && ip.dst == 10.204.0.0/24) || (ip.src == 10.204.0.0/24 && ip.dst == 10.204.0.0/24 && packets.dst > 0))"' \
        "$BATS_TEST_TMPDIR/views.json"
}

@test "a row the translator refuses stops arkime-views before any view is posted" {
    make_malcolm_tree "$ROOT"; malcolm_secret; bad_pack
    stub_curl_osd
    run malcolm arkime-views
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"refusing scenarios/bad/expect.txt row 2: unknown protocol 'sctp'"* ]]
    run grep -c -- '-X POST' "$STUB_LOG"
    [ "$output" = 0 ]
}

multi_pack() {  # a one-scenario pack whose range is a list of two CIDRs
    export SCENARIO_DIR="$BATS_TEST_TMPDIR/multi-pack"
    mkdir -p "$SCENARIO_DIR/multi"
    printf 'name=multi\nrange=%s\n' "$1" > "$SCENARIO_DIR/multi/scenario.conf"
    printf 'icmp||198.18.250.1/32|198.18.250.2/32\n' > "$SCENARIO_DIR/multi/expect.txt"
}

@test "a range list becomes one clause per CIDR in the range search and the range view" {
    make_malcolm_tree "$ROOT"; malcolm_secret; multi_pack '198.18.250.0/24 10.250.0.0/16'
    stub_curl_osd $(ipsec_ids) lab-scenario-multi lab-scenario-multi-row-1 lab-scenarios-overview
    run malcolm dashboards
    echo "$output"
    [ "$status" -eq 0 ]
    run search_of "$ROOT/opt/malcolm/scenarios.ndjson" lab-scenario-multi
    [ "${lines[1]}" = 'source.ip:"198.18.250.0/24" or destination.ip:"198.18.250.0/24" or source.ip:"10.250.0.0/16" or destination.ip:"10.250.0.0/16"' ]
    stub_curl_osd
    run malcolm arkime-views
    echo "$output"
    [ "$status" -eq 0 ]
    grep -qF '"name":"Scenario multi - all traffic","expression":"ip == 198.18.250.0/24 || ip == 10.250.0.0/16"' "$STUB_LOG"
}

@test "a range list holding a malformed CIDR is refused naming it, with nothing imported" {
    make_malcolm_tree "$ROOT"; malcolm_secret; multi_pack '10.250.0.0/16 nope'
    stub_curl_osd
    run malcolm dashboards
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"'nope' is not an IPv4 CIDR"* ]]
    run malcolm arkime-views
    [ "$status" -eq 1 ]
    [[ "$output" == *"'nope' is not an IPv4 CIDR"* ]]
    run grep -c -- '-X POST' "$STUB_LOG"
    [ "$output" = 0 ]
}

# ── full ─────────────────────────────────────────────────────────────────────

@test "full runs preflight through start in order: r770-import-bundle.sh for the shared steps, this script's own subcommands after" {
    make_malcolm_tree "$ROOT"
    stub_import_bundle
    stub_docker_reporting ghcr.io/idaholab/malcolm/arkime:0.0.0-fixture ghcr.io/idaholab/malcolm/nginx-proxy:0.0.0-fixture
    stub capture-stub 'echo "capture-ports $*" >> "$STUB_LOG"'
    export CAPTURE_PORTS_CMD="$BIN/capture-stub"
    run malcolm full --bundle "$BUNDLE"
    echo "$output"
    [ "$status" -eq 0 ]
    [ "$(awk '{print $2}' "$IMPORT_LOG" | paste -sd' ')" = "preflight gate copy apt phone-home docker files" ]
    grep -q "^import-bundle preflight --bundle $BUNDLE\$" "$IMPORT_LOG"
    grep -q "^import-bundle gate --bundle $BUNDLE\$" "$IMPORT_LOG"
    grep -q "^import-bundle copy --bundle $BUNDLE\$" "$IMPORT_LOG"
    grep -q "^docker load -i $BUNDLE/malcolm/malcolm-images-0.0.0-fixture.tar.gz" "$STUB_LOG"
    grep -q -- '--import-malcolm-config-file' "$MALCOLM_STUB_LOG"
    grep -q '^auth_setup --auth-noninteractive' "$MALCOLM_STUB_LOG"
    grep -q '^start' "$MALCOLM_STUB_LOG"
    [[ "$output" == *"DEPLOYED — every step clean"* ]]
}

@test "full runs the capture step between unpack and configure, handing it --capture-ifs; with none given the step SKIPs" {
    make_malcolm_tree "$ROOT"
    stub_import_bundle
    stub_docker_reporting ghcr.io/idaholab/malcolm/arkime:0.0.0-fixture ghcr.io/idaholab/malcolm/nginx-proxy:0.0.0-fixture
    stub capture-stub 'echo "capture-ports $*" >> "$STUB_LOG"'
    export CAPTURE_PORTS_CMD="$BIN/capture-stub"
    run malcolm full --bundle "$BUNDLE" --only capture
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"SKIP  no --capture-ifs given"* ]]
    ! grep -q '^capture-ports' "$STUB_LOG"
    mkdir -p "$ROOT/sys/class/net/ens2f0"
    run malcolm full --bundle "$BUNDLE" --only capture --capture-ifs "ens2f0"
    echo "$output"
    [ "$status" -eq 0 ]
    grep -qx 'capture-ports apply --capture-ifs ens2f0' "$STUB_LOG"
}

@test "M5: capture --force reaches r770-capture-ports.sh; without it, no --force is passed" {
    stub capture-stub 'echo "capture-ports $*" >> "$STUB_LOG"'
    export CAPTURE_PORTS_CMD="$BIN/capture-stub"
    run malcolm capture --capture-ifs ens2f0 --force
    echo "$output"
    [ "$status" -eq 0 ]
    grep -qx 'capture-ports apply --capture-ifs ens2f0 --force' "$STUB_LOG"
    : > "$STUB_LOG"
    run malcolm capture --capture-ifs ens2f0
    [ "$status" -eq 0 ]
    grep -qx 'capture-ports apply --capture-ifs ens2f0' "$STUB_LOG"
}

@test "full with --media/--device passes them to the gate step only, and --media alone to copy" {
    stub_import_bundle
    run malcolm full --bundle "$BUNDLE" --media /mnt/usb --device /dev/fixture0 --only gate
    echo "$output"
    [ "$status" -eq 0 ]
    grep -q "^import-bundle gate --bundle $BUNDLE --media /mnt/usb --device /dev/fixture0\$" "$IMPORT_LOG"

    : > "$IMPORT_LOG"
    run malcolm full --bundle "$BUNDLE" --media /mnt/usb --only copy
    echo "$output"
    [ "$status" -eq 0 ]
    grep -q "^import-bundle copy --bundle $BUNDLE --media /mnt/usb\$" "$IMPORT_LOG"
}

@test "full --only slices to exactly one step" {
    stub_import_bundle
    stub_docker_reporting ghcr.io/idaholab/malcolm/arkime:0.0.0-fixture ghcr.io/idaholab/malcolm/nginx-proxy:0.0.0-fixture
    run malcolm full --bundle "$BUNDLE" --only load
    echo "$output"
    [ "$status" -eq 0 ]
    [ ! -s "$IMPORT_LOG" ]
    grep -q '^docker load' "$STUB_LOG"
    ! grep -q -- '--import-malcolm-config-file' "$MALCOLM_STUB_LOG"
    [[ "$output" == *"DEPLOYED — every step clean"* ]]
}

@test "full --from/--to slices to a contiguous range of steps" {
    stub_import_bundle
    run malcolm full --bundle "$BUNDLE" --from apt --to files
    echo "$output"
    [ "$status" -eq 0 ]
    [ "$(awk '{print $2}' "$IMPORT_LOG" | paste -sd' ')" = "apt phone-home docker files" ]
    ! grep -q '^docker load' "$STUB_LOG"
    ! grep -q -- '--import-malcolm-config-file' "$MALCOLM_STUB_LOG"
}

@test "full refuses when --from comes after --to, and names both" {
    run malcolm full --bundle "$BUNDLE" --from start --to apt
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"--from start"* ]]
    [[ "$output" == *"--to apt"* ]]
}

@test "full refuses naming an unknown --from/--to step" {
    run malcolm full --bundle "$BUNDLE" --from bogus
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"unknown step: bogus"* ]]
}

@test "full stops after a step that warns without --yes, and finishes exit 2 once the warning is accepted" {
    stub_import_bundle
    export IMPORT_RC_APT=2
    unset KIT_YES
    run malcolm full --bundle "$BUNDLE" --only apt
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"warned and this run is non-interactive"* ]]

    export KIT_YES=1
    : > "$IMPORT_LOG"
    run malcolm full --bundle "$BUNDLE" --only apt
    echo "$output"
    [ "$status" -eq 2 ]
    [[ "$output" == *"accepted via --yes"* ]]
    [[ "$output" == *"DEPLOYED WITH WARNINGS"* ]]
    [[ "$output" == *"steps: apt"* ]]
}

# ── Malcolm's control scripts refuse root (measured on staging) ─────────────

@test "configure gives the stack to the user in config/process.env, whom Malcolm's scripts run as" {
    make_malcolm_tree "$ROOT"
    run malcolm configure --bundle "$BUNDLE"
    echo "$output"
    [ "$status" -eq 0 ]
    grep -q "^chown -R 1000:1000 $ROOT/opt/malcolm/malcolm$" "$STUB_LOG"
    [[ "$output" == *"PASS  $ROOT/opt/malcolm/malcolm owned by labop (1000:1000, from config/process.env)"* ]]
    # Malcolm writes its indexes and PCAP as that user too (start died on a
    # root-owned /data/index on staging): the dirs the exported config names
    grep -q "^chown -R 1000:1000 $ROOT/data/index$" "$STUB_LOG"
    grep -q "^chown -R 1000:1000 $ROOT/data/pcap/raw$" "$STUB_LOG"
    [ -d "$ROOT/data/pcap/raw" ]
    [[ "$output" == *"PASS  data dirs owned by labop: /data/index /data/pcap/raw"* ]]
}

@test "configure refuses a stack whose recorded PUID is root" {
    make_malcolm_tree "$ROOT"
    printf 'PUID=0\nPGID=0\n' > "$ROOT/opt/malcolm/malcolm/config/process.env"
    run malcolm configure --bundle "$BUNDLE"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"PUID is 0"* ]]
}

@test "auth runs auth_setup as the stack's owner, never as root" {
    make_malcolm_tree "$ROOT"
    mkdir -p "$ROOT/etc/lab/secrets"; echo fixture-pw > "$ROOT/etc/lab/secrets/malcolm-admin.pw"
    rm -f "$ROOT/opt/malcolm/malcolm/nginx/htpasswd"
    run malcolm auth --bundle "$BUNDLE"
    echo "$output"
    [ "$status" -eq 0 ]
    grep -q '^runuser -u labop -- ./scripts/auth_setup --auth-noninteractive' "$STUB_LOG"
}

@test "auth refuses an owner outside the docker group before generating anything, and never invokes auth_setup" {
    # The 2026-10-06 EC2 rehearsal: a fresh box's PUID user is not in docker,
    # and auth_setup then dies with Malcolm's own "requires docker, please run
    # install.py" -- which points at the installer, not at the group. Since
    # F2 the kit offers the fix at a gate; an unattended run without --yes
    # still stops there, before anything is generated.
    auth_ready; owner_outside_docker
    unset KIT_YES
    run malcolm auth --bundle "$BUNDLE"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"labop is not in the docker group"* ]]
    [[ "$output" == *"usermod -aG docker labop"* ]]
    ! grep -q '^usermod' "$STUB_LOG"
    ! grep -q 'auth_setup --auth-noninteractive' "$STUB_LOG"
    ! grep -q '^docker run' "$STUB_LOG"
}

# ── F2: the owner joins the docker group at a gate (final pass, 2026-11-12) ──
# The docker group exists only once the kit's own docker step has run, so on
# a first install no operator could have added the owner beforehand: every
# bare-OS run stopped once at auth. The kit now makes the change itself,
# gated — docker membership is root-equivalent.

auth_ready() {  # a configured stack, the admin secret, no auth material yet
    make_malcolm_tree "$ROOT"
    mkdir -p "$ROOT/etc/lab/secrets"; echo fixture-pw > "$ROOT/etc/lab/secrets/malcolm-admin.pw"
    rm -f "$ROOT/opt/malcolm/malcolm/nginx/htpasswd"
}
# owner_outside_docker — labop is not in docker until usermod adds it: the
# stub records the call and flips the group listing, as the group database
# would. groupadd/gpasswd only record, so a test can prove neither ran.
owner_outside_docker() {
    stub getent 'case "$1 $2" in
  "passwd 1000") echo "labop:x:1000:1000::/home/labop:/bin/bash";;
  "group docker") if [ -f "$BATS_TEST_TMPDIR/joined" ]; then echo "docker:x:988:labop"; else echo "docker:x:988:"; fi;;
  *) exit 2;;
esac'
    stub usermod 'echo "usermod $*" >> "$STUB_LOG"; [ "$*" = "-aG docker labop" ] && touch "$BATS_TEST_TMPDIR/joined"; exit 0'
    stub id "case \"\$1 \${2:-}\" in \"-nG labop\") echo 'labop adm sudo';; *) exec \"$REAL/id\" \"\$@\";; esac"
    stub_log groupadd
    stub_log gpasswd
}

@test "F2: auth adds an owner outside the docker group at a gate, then runs auth_setup as before" {
    auth_ready; owner_outside_docker
    run malcolm auth --bundle "$BUNDLE"
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"== GATE: add labop to the docker group =="* ]]
    [[ "$output" == *"-- current --"*"labop adm sudo"*"-- proposed --"*"usermod -aG docker labop"*"root-equivalent"*"docker compose"*"-- rollback --"*"gpasswd -d labop docker"* ]]
    grep -qx 'usermod -aG docker labop' "$STUB_LOG"
    [[ "$output" == *"PASS  labop added to the docker group"* ]]
    [[ "$output" != *"log in again"* ]]
    # and on with auth in the same run, exactly as the passing auth tests assert
    grep -q '^runuser -u labop -- ./scripts/auth_setup --auth-noninteractive' "$STUB_LOG"
    grep -q '^auth_setup --auth-noninteractive --auth-method basic --auth-admin-username analyst' "$MALCOLM_STUB_LOG"
    [ -s "$ROOT/opt/malcolm/malcolm/nginx/htpasswd" ]
    [ "$(grep -n '^usermod' "$STUB_LOG" | cut -d: -f1)" -lt "$(grep -n '^runuser' "$STUB_LOG" | cut -d: -f1)" ]
    ! grep -q '^gpasswd' "$STUB_LOG"
    ! grep -q '^groupadd' "$STUB_LOG"
}

@test "F2: --non-interactive without --yes stops at the docker-group gate; nothing after it runs" {
    auth_ready; owner_outside_docker
    unset KIT_YES
    run malcolm auth --bundle "$BUNDLE" --non-interactive
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"== GATE: add labop to the docker group =="* ]]
    [[ "$output" == *"needs a decision and this run is non-interactive"* ]]
    ! grep -q '^usermod' "$STUB_LOG"
    ! grep -q '^docker run' "$STUB_LOG"
    ! grep -q '^runuser' "$STUB_LOG"
    [ ! -e "$ROOT/opt/malcolm/malcolm/nginx/htpasswd" ]
}

@test "F2: a declined docker-group gate changes nothing" {
    auth_ready; owner_outside_docker
    unset KIT_YES KIT_NON_INTERACTIVE
    run malcolm auth --bundle "$BUNDLE" <<< "n"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"stopped at gate 'add labop to the docker group'"* ]]
    ! grep -q '^usermod' "$STUB_LOG"
    ! grep -q '^runuser' "$STUB_LOG"
    [ ! -e "$ROOT/opt/malcolm/malcolm/nginx/htpasswd" ]
}

@test "F2: an owner already in the docker group meets no gate and no usermod" {
    auth_ready
    stub_log usermod
    run malcolm auth --bundle "$BUNDLE"
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" != *"GATE"* ]]
    ! grep -q '^usermod' "$STUB_LOG"
    grep -q '^runuser -u labop -- ./scripts/auth_setup --auth-noninteractive' "$STUB_LOG"
}

@test "F2: no docker group yet is a refusal naming the docker step; the kit creates no group" {
    auth_ready; owner_outside_docker
    stub getent 'case "$1 $2" in "passwd 1000") echo "labop:x:1000:1000::/home/labop:/bin/bash";; *) exit 2;; esac'
    run malcolm auth --bundle "$BUNDLE"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"docker group does not exist"*"docker step"* ]]
    [[ "$output" != *"GATE"* ]]
    ! grep -q '^groupadd' "$STUB_LOG"
    ! grep -q '^usermod' "$STUB_LOG"
    ! grep -q '^runuser' "$STUB_LOG"
}

@test "F2: --dry-run shows the docker-group gate in full and executes no usermod" {
    auth_ready; owner_outside_docker
    run malcolm auth --bundle "$BUNDLE" --dry-run
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"-- current --"*"labop adm sudo"*"-- proposed --"*"usermod -aG docker labop"*"-- rollback --"*"gpasswd -d labop docker"* ]]
    [[ "$output" == *"DRY-RUN: usermod -aG docker labop"* ]]
    [[ "$output" == *"DRY-RUN: (cd "*"auth_setup"* ]]
    ! grep -q '^usermod' "$STUB_LOG"
    ! grep -q '^runuser' "$STUB_LOG"
    [ ! -e "$BATS_TEST_TMPDIR/joined" ]
}

@test "F2: --dry-run before the docker group exists SKIPs naming the docker step, never FAILs" {
    auth_ready; owner_outside_docker
    stub getent 'case "$1 $2" in "passwd 1000") echo "labop:x:1000:1000::/home/labop:/bin/bash";; *) exit 2;; esac'
    run malcolm auth --bundle "$BUNDLE" --dry-run
    echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"SKIP  "*"docker group"*"docker step"* ]]
    [[ "$output" != *"FAIL  "* ]]
    ! grep -q '^usermod' "$STUB_LOG"
    ! grep -q '^groupadd' "$STUB_LOG"
}

@test "F2: auth adds the owner even when the auth material is already there, so the fix start and stop name works" {
    auth_ready; owner_outside_docker
    echo "analyst:hash" > "$ROOT/opt/malcolm/malcolm/nginx/htpasswd"
    run malcolm auth --bundle "$BUNDLE"
    echo "$output"
    [ "$status" -eq 0 ]
    grep -qx 'usermod -aG docker labop' "$STUB_LOG"
    [[ "$output" == *"already present"* ]]
    ! grep -q '^auth_setup' "$MALCOLM_STUB_LOG"
}

@test "F2: start and stop still refuse an owner outside the docker group, naming auth as the kit's fix" {
    auth_ready; owner_outside_docker
    echo "analyst:hash" > "$ROOT/opt/malcolm/malcolm/nginx/htpasswd"
    sed -i 's|0.0.0.0:443:443/tcp|127.0.0.1:8443:443/tcp|' "$ROOT/opt/malcolm/malcolm/docker-compose.yml"
    for sub in start stop; do
        run malcolm "$sub"
        echo "$output"
        [ "$status" -eq 1 ]
        [[ "$output" == *"labop is not in the docker group"*"r770-malcolm-deploy.sh auth"*"--from auth"* ]]
        [[ "$output" != *"log in again"* ]]
    done
    ! grep -q '^usermod' "$STUB_LOG"
    ! grep -q '^runuser' "$STUB_LOG"
}

@test "start and stop run Malcolm's scripts as the stack's owner, and refuse an owner outside the docker group" {
    make_malcolm_tree "$ROOT"
    echo "analyst:hash" > "$ROOT/opt/malcolm/malcolm/nginx/htpasswd"
    sed -i 's|0.0.0.0:443:443/tcp|127.0.0.1:8443:443/tcp|' "$ROOT/opt/malcolm/malcolm/docker-compose.yml"
    run malcolm start
    echo "$output"
    grep -q '^runuser -u labop -- ./scripts/start' "$STUB_LOG"
    run malcolm stop
    grep -q '^runuser -u labop -- ./scripts/stop' "$STUB_LOG"
    stub getent 'case "$1 $2" in "passwd 1000") echo "labop:x:1000:1000::/home/labop:/bin/bash";; "group docker") echo "docker:x:988:";; *) exit 2;; esac'
    run malcolm start
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"labop is not in the docker group"* ]]
}

@test "configure refuses a capture interface whose name is not a shell identifier (Malcolm's pcap-capture exports it)" {
    make_malcolm_tree "$ROOT"
    mkdir -p "$ROOT/sys/class/net/lab-mirror0"
    stub ip 'exit 0'
    run malcolm configure --bundle "$BUNDLE" --capture-ifs lab-mirror0
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"lab-mirror0 cannot be a Malcolm capture interface"* ]]
    ! grep -q -- '--configure' "$MALCOLM_STUB_LOG"
}
