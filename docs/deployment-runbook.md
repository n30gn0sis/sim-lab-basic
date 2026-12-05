# R770 Deployment Runbook — from verified bundle to running lab

**Companion to:** `docs/rollback.md` · `docs/validation.md`
**Date:** 2026-09-21
**Runs on:** the air-gapped R770, as root, from a copy of this kit sitting beside the bundle on the transfer media.

**Nothing here reaches the internet.** If a step appears to need the network,
the step is wrong — stop and fix the bundle, not the box.

**Owned facts are not restated here.** What the bundle carries is in its own
`BUNDLE_NOTES.md`; the hardware of record arrives as arguments
(`--expect-threads`, `--capture-ifs`, …), and what a box is ready for is
discovered by each step. This runbook names no version and no measurement.

Malcolm, GNS3 and the offline analyst wiki are **three independent
pipelines**, each its own `... full` entry point in its own script — there
is no outer orchestrator. Run them in any order, or back to back on the same
box: the bundle-prep steps they share (`preflight gate copy apt phone-home
docker files`) are all idempotent, so a later pipeline's copy of them reports
"already done" and moves on (see `docs/CODEMAPS/architecture.md`). Once
Malcolm is up, an optional **front door** (one certificate, the three `.lab`
vhosts) is a separate, explicit sequence; it serves the wiki the docs
pipeline published at `docs.lab`.

---

## Where this runbook stops today

The install is **not** a single sitting.

| Steps | Needs on the box |
|---|---|
| Bundle-in prep: `preflight` `gate` `copy` `apt` `phone-home` `docker` `files` (shared by all three pipelines) | the storage layout's volumes mounted — `preflight` refuses otherwise |
| GNS3 pipeline: `load` `venv` `secrets` `config` `service` `labnet` | bundle-in prep done; `python3-venv`, `python3-pip-whl` and `ubridge` installed from the local repo |
| Malcolm pipeline: `load` `unpack` `capture` `configure` `secrets` `auth` `rebind` `start` | bundle-in prep done; `python3-ruamel.yaml`, `python3-dotenv` and `unzip` from the local repo (and `ethtool` once a physical capture port is named); physical capture ports named in `--capture-ifs` (the `capture` step prepares them; it refuses a port with an address, a master or the default route) |
| Docs pipeline: `load` `build` | bundle-in prep done |
| Front door: `ca` `cert` `htpasswd` `nginx` | `easy-rsa` and `nginx` from the local repo, and Malcolm's `auth` step already run |
| validate | runs at any point; SKIPs what is not set up, naming it |

None of these steps touch a network interface, an IP address, or SSH — GNS3
and Malcolm bind to `127.0.0.1` only, the docs pipeline's build runs with
`--network none`, and the front door's nginx answers on `0.0.0.0:443` (from
the moment the package installs, with its stock default site until the
portal's `nginx` step removes it). Proving iDRAC as a recovery path is a
prerequisite for management-networking work outside this kit, not for
anything these steps do — it does not gate the GNS3, Malcolm, docs or
front-door steps here. What gates them is what the box has: each step checks
its own prerequisites and refuses by name when one is missing (the table
above). The shared bundle-prep steps can run now
regardless:
they are the long ones, and they prove the bundle before anything else
begins. Run any pipeline with `--to files` to stop there.

---

## Step 0 — On the media, before anything

- [ ] The bundle passed `r770-bundle.sh verify --strict` **on staging, from the media**
- [ ] This kit sits beside the bundle on the same media (not inside it — the manifest must not change)
- [ ] Site AV/content scan done per policy (the kit cannot check this; the gate step reminds you)

```bash
lsblk -o NAME,SIZE,FSTYPE,LABEL,MOUNTPOINT      # identify the media — never assume
```

---

## Step S — storage, before the installer  *(GATED: it creates filesystems)*

The storage layout has nine mounts. The import preflight refuses a host
without eight of them; the ninth, `/var/lib/containerd`, holds the container
images, and without it the installer's image store check warns and the run
never ends INSTALLED (probe rehearsal, 2026-12-04).
On the R770 they are made once, by the two storage scripts the bundle carries
in `kit/scripts/`. Neither names a block device: both act only inside the
volume group `ubuntu-vg0`.

```bash
cd /root        # a writable directory OUTSIDE the media: the transcripts land in ./r770-evidence
sudo <media>/<bundle>/kit/scripts/r770-phase3-run.sh check     # read-only: identity, discard support, fstab, the plan
sudo <media>/<bundle>/kit/scripts/r770-phase3-run.sh apply     # grow /var, then one volume at a time, lv_pcap last
```

Both refuse to start when the transcript would land inside the bundle (the
bundle's verifier fails on any file its manifest does not list) or could not
be written at all.

Read `check`'s plan before `apply`: every line must be `GROW`, `CREATE` or
`SKIP`, and none `REFUSE` (a missing `mkfs` tool shows here, as a refusal for each volume that needs it). `apply` stops at the first failure and prints the
undo for that volume. Growing `/var` cannot be undone online. Add `--fstrim`
only when `check` showed the virtual disk advertises discard. Both write a
transcript under `r770-evidence/`.

This step has not been run on the R770. Its first rehearsal on real LVM is
the Proxmox probe run of
`docs/superpowers/specs/2026-12-01-phase3-in-rehearsal-design.md`.

---

## The installer: one run, from the media to a proven lab

Every bundle cut since 2026-10 carries this kit at `kit/` (manifest-covered,
so step 0's verify proves it). With Ubuntu 24.04 installed and the media
mounted:

```bash
sudo <media>/<bundle>/kit/scripts/r770-install.sh discover   # what this host has; writes /etc/lab/install.conf.template
sudo <media>/<bundle>/kit/scripts/r770-install.sh wizard     # or fill the template by hand and save it as /etc/lab/install.conf
sudo <media>/<bundle>/kit/scripts/r770-install.sh plan       # every gated change under --dry-run, in one review
sudo <media>/<bundle>/kit/scripts/r770-install.sh run --yes  # import, gns3, malcolm, docs, portal, dashboards, validate, e2e
```

`run` imports the bundle, then carries on in the local copy
(`/srv/bundles/<bundle>/kit/scripts/r770-install.sh`). After a failure,
rerun **that** copy with `run --yes --from <step>`. INSTALLED means every
step was clean and `scripts/r770-e2e.sh` proved every scenario in Malcolm;
anything less is NOT INSTALLED with the step to look at. The summary lands
in `r770-evidence/install-<host>-<ts>.md`. Rehearsed 2026-11-10 on VM 9770:
`docs/rehearsals/2026-11-10-installer-acceptance.md`. The last action is
`umount <media>`, as the summary prints. On a bare host `plan` prints SKIP rows,
each naming the step that provides it, for what the run itself will install or
create (Docker, apt packages, the CA, Malcolm's login file), and still reads READY.
On a first install the verdict is `READY WITH WARNINGS` (exit 2), and that is
expected: the import preflight warns that docker is not present yet and that
there is no previous bundle to roll back to. Any FAIL, or any other warning,
is to be read before `run`.
Malcolm's `capture` step is reviewed on its own row whenever Malcolm's review
stops before it, so a capture port the step would refuse (missing, not
physical, bridged, addressed, the management path) is a FAIL in `plan`, not a
stop mid-run; that row is a SKIP naming the apt step while `ethtool` is absent.

The per-pipeline procedures below stay as the reference for what each step
does, and for running one by hand.

## The short path: one command per pipeline

```bash
sudo ./scripts/r770-malcolm-deploy.sh full --bundle /mnt/bundle/bundle-YYYYMMDD \
    --media /mnt/bundle --device /dev/<discovered>

sudo ./scripts/r770-gns3-deploy.sh full --bundle /mnt/bundle/bundle-YYYYMMDD \
    --media /mnt/bundle --device /dev/<discovered>

sudo ./scripts/r770-docs-deploy.sh full --bundle /mnt/bundle/bundle-YYYYMMDD \
    --media /mnt/bundle --device /dev/<discovered>
```

Exit **0** every step clean · **2** finished with warnings to disposition ·
**1** a step refused — fix it, rerun with `--from <step>`. Each script's own
`--help` prints its step sequence. `--to files` stops after the bundle is in.
`--dry-run` prints every command a run would execute, including the gates'
current/proposed/rollback text, and executes none of it. The sections below
are the same three pipelines one step at a time, and remain the reference for
what each step does and why.

---

## Malcolm procedure

### Step M1 — preflight

```bash
sudo ./scripts/r770-import-bundle.sh preflight --bundle /mnt/bundle/bundle-YYYYMMDD
```

FAILs for every logical volume of the storage layout that is not its own
mount point. `docker load` into an unmounted `/var/lib/docker` writes onto
the root filesystem and fills it — that is the failure this step prevents.
WARNs when no previous bundle exists under `/srv/bundles`: this import then
has no bundle to roll back to.

### Step M2 — gate

```bash
sudo ./scripts/r770-import-bundle.sh gate --bundle /mnt/bundle/bundle-YYYYMMDD \
    --media /mnt/bundle --device /dev/<discovered>
```

Mounts the media **read-only** (a bundle that fails must not be writable by the
box that rejected it), then runs the verifier that travels in the bundle root:
`<bundle>/r770-bundle.sh verify`. Exit **0** PASS · **2** PASS WITH WARNINGS
(each needs a written disposition, and `--yes` to proceed unattended) · **1**
FAIL — **do not import**; the media is suspect, re-cut on staging.

Record the verifier's exact `RESULT:` line; the transcript under
`r770-evidence/` holds it.

### Step M3 — copy

```bash
sudo ./scripts/r770-import-bundle.sh copy --bundle /mnt/bundle/bundle-YYYYMMDD --media /mnt/bundle
```

`cp -a` to `/srv/bundles/`, then the verifier again **from the copy** (a
truncated or bit-flipped transfer costs minutes here and a bundle cycle if
found during a Malcolm deploy), then the media is unmounted. From here every
step takes `--bundle /srv/bundles/bundle-YYYYMMDD`; `full` switches by itself.
The previous bundle stays until this one validates end to end.

### Steps M4–M6 — apt, phone-home, docker  *(GATED)*

```bash
sudo ./scripts/r770-import-bundle.sh apt --bundle /srv/bundles/bundle-YYYYMMDD
sudo ./scripts/r770-import-bundle.sh phone-home
sudo ./scripts/r770-import-bundle.sh docker
```

`apt`'s gate shows the current `sources.list*`, the one proposed line
(`deb [trusted=yes] file:/srv/repo/apt ./`) and the rollback tarball
`/root/apt-sources-<date>.tar.gz`, written before anything moves. After the
rewrite, `apt-get update` must touch **only** `file:` — a surviving upstream
host FAILs the step and the old sources are restored automatically.

`phone-home` disables unattended-upgrades and the apt/pro/motd/fwupd timers,
purges snapd if present, silences motd-news. Updates now arrive only by
bundle — the accepted cost of the air gap. The rollback is per unit
(`docs/rollback.md`); snapd comes back only from a bundle that carries the
deb.

`docker` installs the engine from the local repo, then asserts: data root
`/var/lib/docker` **and** its own mount point, no registry mirrors, no daemon
proxy. There is no registry to reach.

- [ ] Disposition: every package the lab needs is in the curated set (an unplanned `apt install` will fail by design until the next bundle)

`apt` points APT at the local repo, then installs from it (and only from it)
whichever of the packages later steps need are missing — `python3-venv` and
`python3-pip-whl` (GNS3 `venv`), `python3-ruamel.yaml` and `python3-dotenv`
(Malcolm `unpack`/`configure`), `unzip` (Malcolm `unpack`), `ubridge` (GNS3 `service`), `easy-rsa` and
`nginx` (front door), `ethtool` (Malcolm `capture`, and the boot-time offload
unit `labnet` and `capture` enable), `tcpdump` and `tshark` (scenario `record`
and `verify`); the gate lists them. Each step still refuses by name when its
package is absent.

### Step M7 — files

```bash
sudo ./scripts/r770-import-bundle.sh files --bundle /srv/bundles/bundle-YYYYMMDD
```

| From the bundle | To | Note |
|---|---|---|
| `images/` | `/srv/vms/base` | `qemu-img info` when `qemu-img` is installed |
| `gns3/definitions/*.gns3a` | `/srv/gns3/appliances` | only for appliances whose image the bundle carries: the fetch ships no definition without its image, so licensed appliances (Cisco, FortiGate, Palo Alto) are imported by hand by the operator |
| `gns3/appliances/` | `/srv/gns3/images` (+ `checksums/`) | `README.txt` skipped; a definition with no image WARNs — it would appear in the GUI and fail at boot |
| `enrichment/` | `/opt/enrichment` (+ `rules/`) | staged only: Suricata is disabled by decision, GeoIP descoped |
| `docs/` | `/srv/docs` | best-effort mirrors; reading material only |

The GNS3 wheelhouse and the Malcolm/GNS3 image tarballs stay in the bundle;
each pipeline's own `load` step reads its list/payload pair straight off the
bundle root — `r770-import-bundle.sh` does no generic image loading.

**Stop here (`--to files`) until the GNS3, Malcolm and front-door steps'
prerequisites are on the box (the table at the top) — none of them need iDRAC
proven first.**

### Step M8 — load

```bash
sudo ./scripts/r770-malcolm-deploy.sh load --bundle /srv/bundles/bundle-YYYYMMDD
```

`docker load` of the Malcolm image tarball, then **every tag asserted
against the list that travelled with it** (`malcolm/image-list.txt`) —
`docker load` reports success even when the resulting tag set is incomplete.
A pair whose tags are already all present is skipped, so the step is safe to
rerun. A missing tag means the tarball is incomplete: re-cut; never patch by
hand.

### Steps M9–M15 — unpack, capture, configure, secrets, auth, rebind, start  *(capture and auth are GATED)*

```bash
B=/srv/bundles/bundle-YYYYMMDD
sudo ./scripts/r770-malcolm-deploy.sh unpack --bundle $B       # needs python3-ruamel.yaml, python3-dotenv, unzip (apt/)
sudo ./scripts/r770-malcolm-deploy.sh capture --capture-ifs "<if ...>"   # (GATED) physical capture ports only; SKIPs without --capture-ifs
sudo ./scripts/r770-malcolm-deploy.sh configure --bundle $B    # renders the kit's config template, replays it through install.py
#   add --capture-ifs lab_mirror0 for live capture of the lab (run GNS3's labnet first)
sudo ./scripts/r770-malcolm-deploy.sh secrets                  # /etc/lab/secrets/malcolm-admin.pw, once
sudo ./scripts/r770-malcolm-deploy.sh auth --bundle $B         # (GATED) the stack's owner into the docker group if not in it; then auth_setup, hashes generated on the box
sudo ./scripts/r770-malcolm-deploy.sh rebind                   # 0.0.0.0:443 -> 127.0.0.1:8443, the front door owns 443
sudo ./scripts/r770-malcolm-deploy.sh start                    # Malcolm's ./scripts/start, then wait for health
```

`capture` *(GATED)* writes `/etc/systemd/network/05-capture-<if>.network` (no address, no ARP, promiscuous) per physical port and enables `r770-capture-offloads@<if>.service`, then waits for networkd to settle (`CAPTURE_PORTS_WAIT_SECS`, default 10) and proves each port: promiscuous, offloads off (`rx-gro-hw` too: turned off in a call of its own, a FAIL if it stays on, only noted when the NIC reports it fixed) and no address at all — link-local included, as `configure` requires. It refuses without `ethtool` (the apt step installs it). To undo, remove those files, run `systemctl disable r770-capture-offloads@<if>.service`, `networkctl reload` and `ip link set <if> promisc off arp on` (the reload leaves the live port promiscuous with ARP off; a reboot does the same); the gate prints the same rollback. The unit template stays: `labnet`'s `lab_mirror0` instance shares it. `lab_mirror0` is passed over (GNS3's `labnet` owns it).

`auth` *(GATED)* first makes sure the stack's owner (the `PUID` user in `/opt/malcolm/malcolm/config/process.env`) is in the `docker` group: Malcolm's scripts run as that user and drive docker compose. The group exists only once the `docker` step has installed Docker Engine, so on a first install the owner is never in it yet. The gate shows the user's groups and the group's members, proposes `usermod -aG docker <user>`, and names the rollback, `gpasswd -d <user> docker`. Membership of `docker` is root-equivalent on this host — accept it knowingly. The step then carries on in the same run with no new login: the kit runs Malcolm's scripts through `runuser`, which reads the group database afresh. An owner already in the group meets no gate. With no `docker` group at all, `auth` refuses and names the `docker` step; the kit never creates the group. The gate applies even when the auth material is already there, so rerunning `auth` is the fix whenever `start` or `stop` find the owner outside the group.

After a reboot the stack comes back by itself (restart policy `unless-stopped`,
set at `configure`). `r770-malcolm-deploy.sh stop` takes it down until the next
`start`. A box configured before this change needs `configure`, `rebind` and
`start` rerun once.

`configure` asserts every flag it passes against the bundled installer's
`--help` and dies naming a missing one — a version bump fails by name, not by
surprise. The template pins PCAP to `/data/pcap/raw` and indexes to
`/data/index` (left at defaults, both land on the Docker volume and fill
`/var/lib/docker`), sizes the JVM heaps from this host, turns Suricata and the
Zeek feed pulls off. `--arkime-free-space-g N` turns on oldest-first deletion
of raw PCAP below N GB free; set it from measured feed rates; the
default is off. `--capture-ifs "<if ...>"` turns on live Arkime and Zeek
capture on those interfaces (each must exist, carry no address, and be a
shell identifier — Malcolm's `pcap-capture` exports each name as a variable,
so `lab-mirror0` would crash it), together with Zeek's `capture_loss.log`
that `--area capture` reads; without it live capture stays off. The
installer keeps live Arkime as netsniff (`pcapNetSniff`), which `configure`
accepts. The first `configure` runs the zip's `install.py` from
`/opt/malcolm`; once the stack exists it runs the installer inside the
stack (`/opt/malcolm/malcolm/scripts/install.py`). Malcolm's control scripts refuse root, so `auth`,
`start` and `stop` run as the stack's owner — the `PUID`/`PGID` in
`/opt/malcolm/malcolm/config/process.env`, which must not be root and must be in the `docker`
group (`auth` adds it, at its gate) — and `configure`/`rebind` give that user the stack and the configured
index and PCAP directories. `rebind` is re-applied after every installer run
because a compose override file is ignored. `configure` also sets
`ARKIME_default__trackESP=true` in
`/opt/malcolm/malcolm/config/arkime.env` after every installer run, the same
way — Malcolm ships no knob for it, and without it ESP (IP protocol 50) is
never an Arkime session, so the IPsec "ESP payload" search and view stay
empty. `start` refuses before `auth` and
before `rebind`. Arkime and logstash are the last to go healthy; `start` waits up to
`MALCOLM_WAIT_SECS` and can be rerun to keep waiting.

Once the stack is healthy, the lab's own saved objects and views go on top.
These are **not** part of `full`'s Malcolm sequence on purpose: they need a
started stack, and a dashboard that failed to import is not a reason to fail a
deployment that otherwise stood every service up.

```bash
sudo ./scripts/r770-malcolm-deploy.sh inventory                # read-only: what this Dashboards actually holds
sudo ./scripts/r770-malcolm-deploy.sh dashboards               # the lab's IPsec saved searches and dashboard
sudo ./scripts/r770-malcolm-deploy.sh arkime-views              # the same protocols, as Arkime views
```

`inventory` is the only honest answer to "what does this Malcolm ship?" — it
reads the saved objects off the running stack and prints them by type, and the
transcript is the record. Run it before the other two: `dashboards` attaches
the kit's objects to an index pattern it *reads* from the stack, and if the
stack carries more than one it refuses and lists them rather than choosing —
name the one you want with `--index-pattern <id|title>`.

`dashboards` then imports `config/malcolm/dashboards/ipsec.ndjson.template`
and **asserts every object id back**, because the import API reports success
for a partial import exactly as it reports a whole one — the same lie
`docker load` tells about tags. A `MISSING` line names the object that did not
land. `arkime-views` does the same for
`config/malcolm/arkime-views/ipsec.views`, reading each view back by name.

Both steps also generate the scenario pack's objects from `scenarios/`, so
each scenario's range and flows live once, in its `scenario.conf` and
`expect.txt`: a saved search and an Arkime view for its whole range
(`Scenario <name> - all traffic`), one of each per `expect.txt` row, and the
**Lab scenarios - Overview** dashboard with one panel per scenario. The
queries come from `scripts/lib/expect.sh`, the same translator
`r770-scenario.sh check` counts with. A row the translator refuses stops the
step before anything is imported, naming the file and row.

Both are idempotent. The import overwrites by id. `arkime-views` reads the
views Arkime already holds and leaves a view that is present by name as it
is, because Arkime stores a second copy of a name rather than refusing it; a
rerun therefore posts nothing. The flip side: a view whose expression changed
keeps its old expression until you delete the old view in Arkime and rerun.

Arkime keeps only `[-a-zA-Z0-9_: ]` of a view's name, so a row's view is named
by its row number and protocol (`Scenario bgp - row 1 tcp 179`), while its
saved search keeps the full label. `arkime-views` refuses, before posting
anything, any name that holds another character. Its posts carry Arkime's
`x-arkime-cookie` token, taken from the `ARKIME-COOKIE` cookie that the
`/arkime/sessions` page sets; the token travels in a 0600 header file, never
on the command line or in the transcript.

#### Authoring a new dashboard

The kit cannot design a dashboard; OpenSearch Dashboards can. The loop:

1. Build it in the UI on the running stack.
2. Export it: **Stack Management → Saved Objects → Export**, with related
   objects included.
3. Strip the version fields (`coreMigrationVersion`, `migrationVersion`) and
   replace the index-pattern id in every `references` entry with
   `__NETWORK_INDEX_PATTERN_ID__`. Both matter: a literal version trips
   `tests/no-pins.bats`, and a literal index-pattern id imports broken on any
   other stack.
4. Put each object on one line, ordered `{"id":…,"type":…,…}` — the verify step
   refuses a line it cannot read, rather than skipping it silently.
5. Drop it in `config/malcolm/dashboards/`, commit, rerun `dashboards`.

### Malcolm — validate note

Once `start` is healthy, `r770-validate.sh --area capture` and, once the
front door is up, `--area portal` are the first honest checks of this
pipeline; see the "Front door" section below and `docs/validation.md`.

---

## GNS3 procedure

Steps G1–G4 (`preflight` `gate` `copy` `apt` `phone-home` `docker` `files`)
are identical to Malcolm's M1–M7 above, against the same
`r770-import-bundle.sh`, and are idempotent — if the Malcolm procedure has
already run on this box, GNS3's copy of them reports "already done" and
`full` moves straight on. What follows is GNS3-specific.

### Step G5 — load

```bash
sudo ./scripts/r770-gns3-deploy.sh load --bundle /srv/bundles/bundle-YYYYMMDD
```

`docker load` of the GNS3 docker-node images tarball, then **every tag
asserted against `gns3/docker-nodes/image-list.txt`** — the same
`docker load`-lies-by-omission check as Malcolm's `load`. Skipped, and safe
to rerun, once every tag is already present.

### Steps G6–G9 — venv, secrets, config, service  *(service is GATED)*

```bash
B=/srv/bundles/bundle-YYYYMMDD
sudo ./scripts/r770-gns3-deploy.sh venv --bundle $B      # pip --no-index --find-links <wheelhouse>
sudo ./scripts/r770-gns3-deploy.sh secrets               # /etc/lab/secrets/gns3-admin.pw, once
sudo ./scripts/r770-gns3-deploy.sh config                # user gns3, /etc/gns3 OWNED by it, /srv/gns3/*
sudo ./scripts/r770-gns3-deploy.sh service                # unit; asserts 127.0.0.1:3080 only
```

`venv` refuses without `python3-venv` (the rehearsal's venv came up with no
pip) and refuses while a pip index is configured. `config` chowns `/etc/gns3`
to the service user because GNS3 v3 writes its database and JWT key beside its
config — root-owned, it fails with "unable to open database file" — and puts
it in the `kvm`, `docker` and `ubridge` groups. `service` refuses without
`ubridge` (GNS3 wires every node link through it; without it a project opens
with 409 "uBridge is not available"), whose binary is `root:ubridge 0754`
with `cap_net_admin,cap_net_raw` — hence the group. `service` FAILs if the
server listens on anything but loopback. The kit logs in through
`/v3/access/users/authenticate` (JSON); `/v3/access/users/login` is the
OAuth2 form endpoint and answers JSON with 422.

### Step G10 — labnet  *(GATED)*

```bash
sudo ./scripts/r770-gns3-deploy.sh labnet     # br-lab (hub mode), lab-tap0..3, lab-mon0 <-> lab_mirror0
```

The lab bridge every scenario shares, mirrored into Malcolm by construction:
`br-lab` runs with `ageing_time 0`, so it floods every frame to every port —
including `lab-mon0`, whose veth peer `lab_mirror0` is what Malcolm captures.
A scenario puts a link on the bridge by binding a GNS3 Cloud node to a
`lab-tapN` (owned by the `gns3` user) **on the Cloud's TAP tab, never its
Ethernet tab** — in a project file, the Cloud's `ports_mapping` entry has
`"type": "tap"` and `"interface": "lab-tapN"`. gns3-server types an interface
as a TAP only when its name starts with `tap`; bound from the Ethernet tab,
`lab-tapN` is opened with a raw packet socket, and a TAP that no process holds
open drops those frames, so nothing reaches `br-lab`. (Read from
gns3-server's source; the 2026-09-26 staging rehearsal confirmed TAP-tab
Clouds carrying every scenario's traffic onto `lab_mirror0`.)

The step installs `/etc/systemd/network/05-*lab*` files (the bridge with
MAC learning and multicast snooping off, the veth, the TAPs, and
`05-lab_mirror0.link`, which turns offloads off on the capture end), installs
the boot-time offload unit `/etc/systemd/system/r770-capture-offloads@.service`
and enables its `r770-capture-offloads@lab_mirror0.service` instance (it runs
`ethtool -K` each time the link appears, clearing the TSO sub-features the
`.link` file cannot name), and runs `networkctl reload`; it refuses while systemd-networkd is inactive, before
`config` has created the service user, and when one of its names already
belongs to something else. After the reload it waits for the whole end state,
then proves hub mode, no multicast snooping, the ports, that no physical
interface joined the bridge directly or through a VLAN or bond (rule 8), that
`lab_mirror0` is up, promiscuous and address-less with gro/lro/tso off (a
WARN when `ethtool` is absent, since the enabled unit would fail at every
boot), and whether Docker's `br_netfilter` + `FORWARD DROP` could drop bridged IP (a
WARN with the rule to add by hand — the kit adds none). `GNS3_LAB_TAPS`
changes the TAP count (default 4); lowering it removes the TAPs and files it
no longer declares, through the gate. Files in place but interfaces missing
(after someone deleted one) is an ungated `networkctl reload`. Nothing on
`br-lab` is bridged to a physical port or NATed: lab traffic cannot leave the
box.

Then turn Malcolm's live capture on (Malcolm procedure, `configure`):
`r770-malcolm-deploy.sh configure --bundle $B --capture-ifs lab_mirror0`.

Evidence that the feed is live, once a scenario runs:
- the Cloud's TAP binding brings `lab-tapN` to carrier — `ip link show
  lab-tap0` no longer says `NO-CARRIER` while the node runs;
- `tcpdump -c 5 -i lab_mirror0` shows frames;
- labnet's netfilter line is a PASS, or — if it WARNed — a ping between two
  scenario nodes shows up in `tcpdump -ni lab_mirror0` in both directions (if
  it does not, add `iptables -I DOCKER-USER -i br-lab -o br-lab -j ACCEPT`,
  record it, and rerun labnet);
- Arkime shows sessions from the scenario's address range within about a
  minute, with matching Zeek logs;
- `r770-validate.sh --area network --lab-bridge br-lab --capture-ifs
  lab_mirror0` and `--area capture` report the wiring and `capture_loss`.

### GNS3 — validate note

Once `service` is up, `r770-validate.sh --area gns3` is the first honest
check of this pipeline (unit active, `/v3/version` answers, admin login
issues a token); once the front door is up, `--area portal` covers
`gns3.lab`. See `docs/validation.md`.

---

## Scenarios (after GNS3's `labnet`)

```bash
B=/srv/bundles/bundle-YYYYMMDD
sudo ./scripts/r770-scenario.sh list --bundle $B        # which scenarios this bundle can run
sudo ./scripts/r770-scenario.sh up ospf --bundle $B     # import, start, configure, wait until ready
sudo ./scripts/r770-scenario.sh traffic ospf            # known traffic for traffic_secs; run record in r770-evidence/
sudo ./scripts/r770-scenario.sh status                  # what is up, on which TAPs, last run
sudo ./scripts/r770-scenario.sh down ospf               # stop and delete the imported project
sudo ./scripts/r770-scenario.sh check ospf              # every expect.txt row, as Arkime sessions in the run's window
```

Each scenario under `scenarios/` is a GNS3 project built only from bundled
images, with exactly one link on `br-lab` through two Cloud nodes bound to
kit TAPs (TAP type, picked free by `up`, or `--taps lab-tapN,lab-tapM`).
`up` configures every node from the scenario's `nodes/` files over
`docker exec` and waits for the scenario's readiness check; if that never
passes, the nodes are left running for inspection and `down` removes them.
`traffic` runs only when the scenario is ready and writes
`scenario-<name>-<host>-<ts>.run` (UTC start/end, range, TAPs) beside the
transcript. `ipsec-ike` refuses until a bundle carries a strongSwan image.
Each scenario owns one or more ranges, none overlapping another's (`client-server` 10.205, `ipsec-esp` 10.201,
`ipsec-ike` 10.202, `ospf` 10.203, `bgp` 10.204, `s0-w1` (198.18.10.0/24 and 10.210.0.0/16), `s1-w1-ss` (198.18.11.0/24 and 10.211.0.0/16), `dns` 10.206, `tls` 10.207, `ssh` 10.208), so two can share the hub.

A scenario's `expect.txt` lists the flows a run's window must show on the
mirror, and the pack is built so that every window does:
- FRR config is applied only once `vtysh -c 'show watchfrr'` reports every
  daemon Up — `vtysh -f` exits 0 while silently skipping a daemon still
  starting, which on staging left one router with no `router ospf`;
- BGP neighbours keep alive every 5 s (`timers 5 15`): the session comes up
  during `up`, and at FRR's 60 s default a window can hold no `tcp/179`;
- `ipsec-ike`'s traffic first tears the IKE SA down on `gw-a`, so `cl-a`'s
  ping makes the trap renegotiate inside the window — IKE_SA_INIT on
  `udp/500`, then IKE_AUTH on `udp/4500` (strongSwan floats to 4500, and a
  rekey never touches 500);
- every `iperf3` client is capped at 50 Mbit/s: uncapped, it floods `br-lab`
  and the capture side drops packets, control plane included.

`check` judges a finished run end to end. It reads the newest run record
(or `--run <file>`) and counts each `expect.txt` row in Arkime over the
run's window — the same expressions as the generated `Scenario <name> - …`
views — PASS above zero, FAIL at zero after `SCENARIO_CHECK_WAIT_SECS`.
This Malcolm is not capturing live: netsniff writes PCAP that rotates every
`PCAP_ROTATE_MINUTES`, and Arkime indexes a file only once it closes, so
`SCENARIO_CHECK_WAIT_SECS` defaults to that period (read from
`/opt/malcolm/malcolm/config/pcap-capture.env`) times 60 plus a 180 s margin
for Arkime's own indexing lag, falling back to a fixed 180 s when the file or
the value is not there. Rows only Arkime sees (ESP) land only once netsniff
next rotates, which needs a packet after `PCAP_ROTATE_MINUTES` — on a quiet
lab, `check` sends that packet itself: one marker frame, ethertype `0x88b5`,
out of `lab-mon0`, so it appears in the capture and netsniff rotates the
file it is holding.
A FAIL points at the mirror first, with the `tcpdump` filter for that row.
It counts sessions that *overlap* the window, because a BGP session or an
IKE SA outlives a traffic run. It SKIPs, with the reason, when Malcolm is
not answering or there is no run to judge.

The 2026-09-26 staging rehearsal (VM 9770, air gap blocked, bundle
`bundle-20260925`) ran all five: `up`, `traffic` and `down` PASS; every
`expect.txt` row seen on `lab_mirror0` with 0 kernel drops; `ipsec-esp` and
`ipsec-ike` showed no cleartext from the client ranges; Zeek's `conn.log`
carried each scenario (`http`, `ospf`, BGP on 179, `spicy_ipsec_ike_udp` and
`spicy_ipsec_udp` for IKE), and Arkime indexed `client-server`'s run as
sessions from 10.205.0.10.

---

## End to end (after Malcolm and GNS3 are up)

```bash
sudo ./scripts/r770-e2e.sh --bundle /srv/bundles/bundle-YYYYMMDD \
    --capture-ifs lab_mirror0 --lab-bridge br-lab     # both from discovery, never guessed
```

One command proves Malcolm working with GNS3. It validates the lab mirror,
Malcolm's capture and GNS3 (`r770-validate.sh` areas `network`, `capture`,
`gns3`), runs every scenario the bundle can run (`up`, `traffic`, `down`),
then judges every run in Malcolm with `r770-scenario.sh check`. All
traffic runs first, so only the first check waits for Malcolm's PCAP
rotation. The report is `r770-evidence/e2e-<host>-<ts>.md`, with every
child's output in the directory beside it; `--scenarios a,b` narrows the
run, `--skip-validate` skips the first phase. A scenario that fails `up`
is still taken down, an interrupted run takes down the one that is up
(a second Ctrl-C does not stop that), a scenario already up by hand is
refused rather than taken down, a check that could not judge (Malcolm
not answering) is a WARN, not a PASS, and a run in which no scenario ran
is a FAIL.

## IPsec & simulated-WAN scenarios (rehearsed 2026-11-10)

The IPsec & WAN scenario spec is filed as
`docs/superpowers/specs/2026-09-24-ipsec-scenarios-spec.md`; how the kit as
built carries it out is `docs/superpowers/specs/2026-10-07-ipsec-wan-scenarios-kit-design.md`,
and the work is sequenced in `docs/superpowers/plans/2026-10-07-ipsec-wan-scenarios.md`.
Status: rehearsed 2026-11-10 on VM 9770, bundle `bundle-20261110`, with open
findings — `docs/rehearsals/2026-11-10-ipsec-wan.md`. `record` (its captures,
idle tail, run directory, `--impair` and `--events`, and the ground truth under
`gt/`), `verify`, `ingest` and `check` ran against a real GNS3, tcpdump and
Malcolm there.

**As measured.**

| What | Measured |
|---|---|
| S0 baseline (`s0-w1`) | RTT 0.87 ms average gateway to gateway; 50.0 Mbit/s per iperf3 stream, two streams; path MTU 1500; no kernel drops in five of six runs (the first run after a reboot dropped packets on two captures) |
| `--impair <profile>@b` | shapes site A → site B: with `poor-broadband@b`, UDP offered at 20 Mbit/s arrived at 9.63 Mbit/s A → B and untouched B → A; RTT +80 ms |
| Keys (X7) | absent: the bundled strongSwan image carries no save-keys plugin, so X7 is SKIP and the inner capture is the plaintext truth |
| A real Ctrl-C during `record` | exit 130, `run.conf` closed `end=interrupted`, no verdict, no capture left, TAPs clean; `ingest` refuses that run. The traffic generator inside the node runs on until its own timer ends |
| tcpdump when its own TAP goes link-down | keeps running |
| Tags in Arkime after `ingest` | Malcolm splits the file name on `,` `-` `_` `.`: a run is found by its timestamp token (for example `tags == 20261110T1435Z`) plus `outer` or `inner` — not by `<run-id>` or `inner-<node>` |
| `check` after `record` | judge a run that followed a fresh `up`: Arkime stops recording a long-lived ESP flow at its packet cap, so a later run on the same tunnel shows no ESP session in its window |
| `wan-flap.txt` | every event ran; the IKE SA survived the 30 s outage (no DPD restart) |

| Row | `s1-w1-ss-20261110T1435Z` | `s1-w1-ss-20261110T1726Z` |
|---|---|---|
| X1 IKE on udp/500 | PASS | PASS |
| X2 nothing on udp/4500 | PASS | PASS |
| X3 data as ESP | PASS | PASS |
| X4 no site address outside | PASS | PASS |
| X5 a CHILD_SA rekey | PASS | PASS |
| X6 DPD in the idle tail | PASS | PASS |
| X7 decryption | SKIP (keys absent) | SKIP (keys absent) |
| X8 no kernel drops | PASS | PASS |
| X9 `ingest`, then `check` | PASS | PASS |

**What changes against the pack as it stands.** The spec assumes a
two-bridge fabric (`br-lab-tNN` outer, `br-lab-iNN` inner) and host tools
of those names (`lab-transit.sh`, a `wan-apply` binary) that the kit does not
have; the kit's `wan-apply` event action drives `scripts/r770-wan.sh` instead.
The kit keeps its one mirrored hub: the **outer** view is a gateway's uplink
on `br-lab` through two kit TAPs, as every pack scenario already does; the
**inner** view is the host's `tcpdump` run *inside the gateway container's
network namespace*, so it never touches the mirrored bridge and live Malcolm
is not doubled. Impairment is a kit script (`scripts/r770-wan.sh` `apply|show|clear`)
that shapes **only** `lab-tapN` and refuses any other name; its profiles are
files under `config/` carrying the wiki's values. Each WAN scenario owns one
`198.18.<k>.0/24` slice for its simulated public links and one
`10.2<xx>.0.0/16` for its sites (`range=` becomes a list), so two can still
share the hub.

**First increment (spec IP0–IP4):** two pack scenarios — `s0-w1`, the
plaintext baseline over a single FRR ISP, and `s1-w1-ss`, IKEv2 PSK
site-to-site over the same ISP with strongSwan both ends — and three new
`r770-scenario.sh` subcommands:

```bash
sudo ./scripts/r770-scenario.sh up s1-w1-ss --bundle $B
sudo ./scripts/r770-scenario.sh record s1-w1-ss [--impair branch-wan@b] [--events scenarios/s1-w1-ss/events/wan-flap.txt]
sudo ./scripts/r770-scenario.sh verify /data/pcap/cases/s1-w1-ss/<run-id>    # X1–X8 with tshark, on the box
sudo ./scripts/r770-scenario.sh ingest /data/pcap/cases/s1-w1-ss/<run-id>    # PCAPs into Malcolm's drop-off, never gt/
sudo ./scripts/r770-scenario.sh check  s1-w1-ss                              # the run's flows in Arkime (live view; the upload's proof is the tag search)
sudo ./scripts/r770-scenario.sh down   s1-w1-ss
```

`record` is `traffic` with evidence. It refuses, before any capture, when
free space on `SCENARIO_CASES_DIR` (`/data/pcap/cases`) is under
`SCENARIO_CASES_MIN_FREE_MB` (10240) plus the run's estimate. Then it starts
the captures — the outer one with `tcpdump` on the TAP that the Cloud named
`tap-a` binds (TAP_A, the gateway side; read from GNS3 by the Cloud's name,
never by node order and never typed — `tests/helpers/lint_scenarios.py
topology` holds every pack project to `tap-a`/`tap-b`), and one inner one
per `inner_capture=<node>:<iface>` with the host's `tcpdump` inside that
container's network namespace (`nsenter --net=/proc/<pid>/ns/net`, the pid
from `docker inspect`) — and only then runs `traffic.sh` in every traffic
node, so IKE_SA_INIT is in the file. After the traffic window it idles
`idle_secs` (so DPD and keepalives show), stops each capture with SIGINT
(SIGTERM after 5 s), and writes the run directory
`<SCENARIO_CASES_DIR>/<name>/<name>-<UTC yyyymmddThhmmZ>/`: `run.conf`
(scenario, run_id, TAPs, capture points, start, traffic_end, idle_start,
`keys=`, load, end), the outer and inner `.pcapng`, `capture-stats.txt`
(tcpdump's own counts; zero kernel drops is the bar) and `sha256sums` over
the captures, plus the pack's usual `.run` record in `r770-evidence/` with a
`case=` line, so `check` works unchanged. `gt/<node>/` is the ground truth:
each `gt=` command (e.g. `swanctl --list-sas`) is run in its node at the
start, after every non-`note` event and at the end, into
`gt/<node>/sa/<tag>-<UTC>.txt`; after the idle tail each `gt_dirs=` path is
`docker cp`'d into `gt/<node>/` (charon log, and ESP/IKE keys **only if** the
bundled strongSwan carries `save-keys`). `run.conf` gets `keys=present|absent|n/a`,
read from each node's `keys.state` (never assumed; `n/a` with no `gt_dirs`).
`gt/` is never in `sha256sums` and never ingested. Nothing under `cases/` is ever deleted by the kit.
An EXIT trap — success, failure or Ctrl-C — stops the event scheduler and
every capture still running, clears every impairment the run applied (from
`--impair` or a `wan-apply` event), brings up every TAP an event took down,
and closes `run.conf` with `end=interrupted <UTC>` if the run did not finish.

Impairment and events are run parameters, not scenario content.
`--impair <profile>@a|b` (repeatable) shapes the run's TAP_A or TAP_B — the
TAPs the Clouds named `tap-a` and `tap-b` bind, read from GNS3 — with a profile from
`config/wan/profiles/` through `scripts/r770-wan.sh apply`, once every capture
is open, so the capture holds the change; it is recorded in `run.conf` as
`impair=<profile>@<a|b>:<tap>`. The direction rule: netem shapes what the
host sends *into* a TAP, so `@b` shapes site A → site B (measured on
staging 2026-11-10). `--events <file>` runs `t|action|arg` lines, `t` in
whole seconds after traffic start and never decreasing, alongside the
traffic: `note <text>`, `wan-apply <profile>@a|b`, `wan-clear a|b`,
`link-down a|b`, `link-up a|b`, `exec <node>|<command>` (`sh -c` in that
node's container). Every event must fall inside `traffic_secs` +
`idle_secs`; the run waits for the last one. The file is copied into the run
directory as `events.txt`, named in `run.conf` as `events=<file>`, and every
executed event is a line of `events.log`:
`<YYYY-MM-DDTHH:MM:SS.mmmZ>|<t>|<action>|<arg>|<rc>` (UTC, milliseconds).
Read `t` and `action` as the first fields after the stamp and `rc` as the
**last** one: an `exec` or `note` argument may itself contain `|`. Timing is
±1 s — the scheduler ticks on whole seconds; the millisecond stamp records
when the event really ran. A non-zero `rc` does not stop the schedule, but
each one is a WARN naming the event, so the run exits 2. An interrupted run
that had `--impair` or `--events` kills the scheduler and everything it
started, then clears and brings up both of its TAPs whatever was recorded. An unknown profile, a malformed spec
or any bad line of the events file is refused before any capture starts, and
`tests/helpers/lint_scenarios.py events` holds the pack's own
`scenarios/<name>/events/*.txt` (`s1-w1-ss` ships `baseline.txt` and
`wan-flap.txt`) to the same rules.

`r770-scenario.sh verify <run-dir>` judges a finished run directory from its
files alone: no GNS3 login, no docker. It writes `expected.md` into the run
directory, which `record` made root-owned under `/data/pcap/cases`, so it runs
as the user who owns that directory (normally root, so `sudo`); a run directory
it cannot write `expected.md` into is refused (exit 1), never judged unrecorded. Each row of the scenario's
`pcap-expect.txt` (`<file>|<mode>|<filter>|<expectation>|<label>`: `outer` or
`inner-<node>`, `count` with `0` or `>0`, `distinct <field>` with `>=N`;
`__IDLE_START__` is the run's `idle_start`) is run with `tshark` against that
capture and is a PASS or a FAIL under its label. `X7 decryption` is a SKIP
naming `keys=<state>` unless `run.conf` says `keys=present`; with keys it builds
a throwaway Wireshark profile from `gt/*/keys/esp_sa` and needs at least one
outer ESP packet to decode. `X8 drops` judges each capture `run.conf`
names by its `capture-stats.txt` line: one that does not say `0 packets
dropped by kernel` is a FAIL for kernel drops; one `record` wrote as `exited
early (rc N) — <tcpdump's first stderr line>` (the capture ended before the
run did, so its file is partial) is a FAIL of its own, "capture ended
abnormally"; a capture with no line at all is a FAIL, "no stats". Every
verdict is also written to `expected.md` in the run directory. A directory
without `run.conf`, or a row it cannot read, is refused (exit 1), never
skipped. `tests/helpers/lint_scenarios.py pcap-expect` holds the pack's rows to
the same grammar. `tshark` comes from the bundle's apt set.

`r770-scenario.sh ingest <run-dir>` (root; no GNS3 login) hands a finished run's
captures to Malcolm. It copies only the files `run.conf` names in its `outer=`
and `inner=` lines, by those explicit names and never a glob over the run
directory, so `gt/` cannot travel. Each lands in Malcolm's upload drop-off
(`<pcapDir>/upload/`, owned `1000:1000`; `<pcapDir>` is read from the `source:` of the bind mount whose `target:` is `/pcap` in `<MALCOLM_HOME>/malcolm/docker-compose.yml`, never assumed; each file is copied to `<pcapDir>/.r770-ingest.<pid>` and renamed in, so the watcher never sees a half-written file) as
`<run-id>,<view>.pcapng` (`<run-id>,outer.pcapng`,
`<run-id>,inner-<node>.pcapng`); Malcolm tags an upload from the
comma-separated parts of its name, so the run id and the view become tags.
Every capture is checked present and non-empty before the first copy, so a bad
run leaves nothing behind; a `run.conf` that names no capture, a directory
without `run.conf`, or a host without the drop-off (Malcolm not set up here) is
refused (exit 1). A run without a clean `end=<UTC>` (its trap wrote
`end=interrupted …`) is refused as no reference set; a run `record` closed with
`result=FAIL` is handed over with a WARN (exit 2). On success `ingest=<UTC>` is
appended to `run.conf`; `--dry-run` copies nothing and claims no PASS.

What proves what: `r770-scenario.sh check <name>` proves the run's flows are in
Malcolm over the run's window — the live mirror's view, which already saw the
outer traffic during `record` — so it PASSes whether or not the upload was
ingested. The proof that the upload was ingested is an Arkime search on the
tag `<run-id>` (and `outer` / `inner-<node>`), done on staging in plan Task 11.
After `ingest` the outer sessions appear twice in Arkime, once live and once
from the upload, told apart by that tag.

Two findings from the design, to be confirmed on staging: the pack's
`ipsec-ike` rehearsal saw strongSwan float to `udp/4500` with no NAT in the
path — that is MOBIKE (on by default), not NAT detection, so `s1-w1-ss` sets
`mobike = no` and the spec's "stays on 500" observation (X2) holds as
written; and a profile applied to the TAP on the ISP side (`@b`) shapes
site A → site B, because a frame enters the host through one TAP and leaves
through the other (H7 measures this before it is stated as fact here).

Later increments (W2–W7, S2–S9, appliance variants, replay, the physical
ingress port) are a dependency-ordered roadmap in the plan, each with the
measurement or build-repo delivery it waits for.

---

## Docs procedure

Steps D1–D4 (`preflight` `gate` `copy` `apt` `phone-home` `docker` `files`)
are identical to Malcolm's M1–M7 above, against the same
`r770-import-bundle.sh`, and are idempotent — if another pipeline has
already run on this box, the docs pipeline's copy of them reports "already
done" and `full` moves straight on. What follows is docs-specific.

### Step D5 — load

```bash
sudo ./scripts/r770-docs-deploy.sh load --bundle /srv/bundles/bundle-YYYYMMDD
```

`docker load` of `docker/monitoring-images.tar.gz`, then **every tag asserted
against `docker/monitoring-image-list.txt`** (the names predate the cut of the
monitoring stack; the pair now carries only the mkdocs-material build image).
Skipped, and safe to rerun, once every tag is already present.

### Step D6 — build

```bash
sudo ./scripts/r770-docs-deploy.sh build --bundle /srv/bundles/bundle-YYYYMMDD
```

The kit's `docs/wiki` (or `--wiki <dir>`) built with the bundled image under
`--network none`, then published to `/srv/www/docs` by staging beside the live
tree and swapping it in with two renames. A failed build, or a failed copy,
leaves the previous site live; a `docs.new` or `docs.prev` left by an
interrupted run is cleared by the next `build`. `build` does not load the
image itself (unlike the retired portal `docs` step); it refuses with "run
'load' first" if the image is absent. To rebuild after the wiki source
changes: `r770-docs-deploy.sh full --bundle <local bundle> --only build`.

### Docs — validate note

`r770-docs-deploy.sh status` shows the page count, the build time, whether
the image is loaded (with `--bundle`) and whether `docs.lab` is being served.
Once the front door is up, `r770-validate.sh --area portal` covers `docs.lab`.

---

## Front door (optional, after Malcolm)

The front door is the internal CA, one three-SAN certificate and the `.lab`
vhosts — a separate, explicit sequence, never part of any `full`. It serves
`docs.lab` from whatever the docs pipeline last published; before the first
`build`, `docs.lab` answers 401 (auth), then 404. Run it once Malcolm's
`auth` step has produced `/opt/malcolm/malcolm/nginx/htpasswd`: `htpasswd`
below has a **hard dependency** on that file and refuses without it.

```bash
sudo ./scripts/r770-portal-deploy.sh ca                        # easy-rsa CA under /etc/lab/ca, ca.crt to /etc/nginx/ssl
sudo ./scripts/r770-portal-deploy.sh cert                       # one cert: malcolm, gns3, docs .lab
sudo ./scripts/r770-portal-deploy.sh htpasswd                   # the analyst login, from Malcolm's auth material — needs `auth` already run
sudo ./scripts/r770-portal-deploy.sh nginx                      # vhosts; nginx -t BEFORE reload; every name probed after
```

The CA is generated here and never carried in. Distribute `/etc/nginx/ssl/ca.crt`
to analyst browsers. `nginx` removes the stock default site (it answered on
`0.0.0.0:443` since the package installed) and probes each name at `127.0.0.1`
after the reload settles — a probe that races the reload reads the old cert.

### Front door — validate note

Once `nginx` has settled, `r770-validate.sh --area portal` is the first
honest check: each `.lab` name answers over TLS with the lab CA, no redirect
escapes to a loopback port, and only nginx owns `0.0.0.0:443`. See
`docs/validation.md`.

---

## Step V — validate

```bash
sudo ./scripts/r770-airgap-check.sh --mgmt-cidr <management subnet>
sudo ./scripts/r770-validate.sh --expect-threads <n> --expect-ram-gb <n> \
    --mgmt-if <if> --capture-ifs "<if> <if> ..." --mgmt-cidr <subnet> \
    [--mgmt-peer <an address on the management net that must answer>]
```

Every value is an argument taken from discovery; the kit never guesses one.
`docs/validation.md` lists the areas, the opt-in flags for the checks that
inject traffic or boot a guest, and what SKIPPED means.

---

## Re-entry

A step that refused prints the `--from <step>` to rerun `full` with. Every
step is idempotent: copies are stamped, loads skip present tags, secrets are
generated once, the rebind recognises itself, the CA and certificate are
reused. `--force` redoes a stamped or generated step.

## Record the cycle

- [ ] Copy `r770-evidence/` off the box and archive it next to the bundle it ran against (the transcripts and the validation report are the evidence)
- [ ] Record the cycle with it: verifier exit code and `RESULT:` line, WARN dispositions, courier, whether it imported
- [ ] Keep the previous bundle under `/srv/bundles` until this one has validated end to end

## Rehearsal: the whole lab on a throwaway Proxmox clone

Operator machine only; never the R770 and never the staging host.
`harness/r770-proxmox-e2e.sh` clones a prepared template, installs the bundle
on the clone with the same `r770-install.sh` this runbook uses, proves it, and
destroys the clone. Transport is ssh + `qm` on the Proxmox host, as for
`harness/r770-staging-vm.sh`; there is no API token.

**Prepare once, on the Proxmox host.** `harness/r770-proxmox-prep.sh` does
the first three items below. The operator runs it there as root, or an agent
the operator has authorized for the rehearsal does, over root ssh. Every change is gated, and a rerun reports what is already in
place and leaves it alone. The E2E driver checks what it can and changes none
of it.

```bash
# on the operator machine: the script and the library it sources, and the key
tar -cf - harness/r770-proxmox-prep.sh scripts/lib/common.sh | ssh <pve> 'mkdir -p /root/r770-prep && tar -C /root/r770-prep -xf -'
scp ~/.ssh/<key>.pub <pve>:/root/r770-prep/operator.pub
# on the Proxmox host: the Ubuntu 24.04 cloud image, checked against Ubuntu's SHA256SUMS
#   noble-server-cloudimg-amd64.img → /var/lib/vz/template/iso/ (or anywhere)
cd /root/r770-prep
./harness/r770-proxmox-prep.sh all --dry-run \
    --node <node> --bridge <new-bridge> --bridge-cidr <host-ip/n> \
    --pubkey /root/r770-prep/operator.pub --sshkeys /root/r770-e2e.pub \
    --template-vmid <T> --storage <images-storage> --snippet-storage <snippets-storage> \
    --image <path-to-noble-img> --root-size 64 --data-size 460
# then the same line without --dry-run (each gate asks), or one step at a time: bridge, key, template
```

The template is never booted. Each clone's first boot builds the volumes
listed below from vendor data (`cicustom vendor=`): one volume group on the
data disk with serial `r770e2edata`, plus `/var/lib/containerd`, as in the
2026-11-10 rehearsal.

`template --layout r770` builds the other kind of template, for rehearsing
the R770's storage step. Its clones boot with only the volume group
`ubuntu-vg0` on the data disk and a 1 GiB stand-in `lv-var` mounted at
`/mnt/lv-var-standin`; the nine volumes are then made on the clone by
`scripts/r770-phase3-run.sh`, as on the R770. `/var` stays on the clone's
root disk. A template has one layout for its whole life: to change it, remove
the template (`qm destroy <T> --purge 1`, with no clone of it still wanted)
and build it again.

For rehearsing capture on its own ports, give each capture stand-in a bridge
of its own before building the template:

```bash
./harness/r770-proxmox-prep.sh capture-bridge --dry-run --node <node> --bridge <capture-bridge-1>
./harness/r770-proxmox-prep.sh capture-bridge --dry-run --node <node> --bridge <capture-bridge-2>
# then each without --dry-run, and the template with:
#   --capture-bridge <capture-bridge-1> --capture-bridge2 <capture-bridge-2>
```

A capture bridge has no physical port and no address on the host, and its
ageing time is 0: it learns nothing, so every frame put onto it reaches the
guest's NIC, as a tap would deliver it. `--capture-bridge2` adds the second
capture NIC as `net6`, the first NIC Proxmox places on the guest's second PCI
bus. Run on a Proxmox host on 2026-12-05
(`docs/rehearsals/2026-12-05-proxmox-capture.md`).

- [ ] A **template VM** (`template: 1`) of Ubuntu 24.04 with a cloud-init
      drive. It must already carry what the import preflight demands of the
      R770: `/var/lib/docker`, `/data/pcap`, `/data/index`, `/data/staging`,
      `/srv/vms`, `/srv/gns3`, `/srv/work` and `/srv/backup`, each its own mount
      point. It also needs one extra NIC as the capture stand-in, as in the
      2026-11-12 rehearsal. Slot `scsi9` stays free: the media disk takes it.
- [ ] A **host-only bridge** (no physical port) for net0, the clone's
      management address, and for every NIC the template carries. A bridge with
      a physical port, even behind a VLAN or a bond, is refused. That is the
      hypervisor-side proof of the air gap. A `vmbr` holding the host's uplink
      NIC is a real FAIL for this run, not a false one: give the clone a
      host-only bridge rather than weakening the check.
- [ ] A **public key file on the Proxmox host** (`--sshkeys`) for the
      cloud-init user (`--guest-user`; cloud-init gives it passwordless sudo).
- [ ] A **VMID range** the cluster does not use; a taken `--vmid` is refused.
- [ ] An **install.conf for the template's hardware**. Provision one clone,
      run `r770-install.sh discover` in it, and fill `CAPTURE_IFS`,
      `LAB_BRIDGE`, `MGMT_IF` and `MGMT_CIDR` from its output. Leave `BUNDLE`,
      `MEDIA` and `DEVICE` empty: the harness fills them from each clone it makes.

**Reaching the guest: ssh ProxyJump through the Proxmox host, not a route.**
A bridge with no physical port cannot be routed to, and is not meant to be.
The Proxmox host holds an address on it (`--bridge-cidr`); give each clone
`--guest-ip` in that subnet and no `--guest-gw`. The driver reaches the clone
by ProxyJump through the host, from an ssh config **it writes for each run**:
`r770-evidence/r770-proxmox-e2e-<pve>-<V>.ssh_config`, rewritten from the
arguments on every run and removed by `teardown`. Every ssh the driver makes
goes through it with `ssh -F`, so `~/.ssh/config` is never read and never
edited, and nothing needs adding to it. The file looks like this:

```
Host r770-e2e-pve                       # the hypervisor
    HostName <--pve>
    User <--pve-user>
    IdentityFile "<--identity>"         # the key's path only: the file holds no secret
    IdentitiesOnly yes
    BatchMode yes
    ConnectTimeout 10
    StrictHostKeyChecking yes           # checked against your known_hosts, never accepted blind
Host <--guest-ip's address>             # the clone, and only through the hypervisor
    ProxyJump r770-e2e-pve
    IdentityFile "<--identity>"
    IdentitiesOnly yes
    BatchMode yes
    ConnectTimeout 10
    ServerAliveInterval 30
    StrictHostKeyChecking accept-new    # a new clone, a new host key: its own known_hosts
    UserKnownHostsFile "r770-evidence/r770-proxmox-e2e-<pve>-<V>.known_hosts"
```

`--identity` is the dedicated key's private half on the operator machine,
an absolute path; its public half is the one `key` installed as `--sshkeys`,
so the same key opens the host and the clone. The Proxmox host's own key must
already be in your `known_hosts`. Connect once by hand with that key and check
the fingerprint against the host's console
(`ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub` there). `bridge` still
prints a `Host <a>.<b>.<c>.*` / `ProxyJump` stanza, for reaching a guest by
hand from your own ssh config. The driver does not need it.

The file is written mode 0600 by `harness/lib/ssh-config.sh`, which
`harness/r770-staging-vm.sh` uses too. Run from a directory (or set
`KIT_EVIDENCE_DIR` to one) whose path holds only `A-Z a-z 0-9 . _ / -`: ssh
cannot quote a `"` or `%` in the file, and ProxyJump hands `-F <path>` to a
shell unquoted, so a space, `$`, `;` or backtick would break the jump. Such a path is
refused before any ssh.

**The clone's resolver is yours to name, never the host's.** Left unset,
Proxmox's cloud-init copies the host's `resolv.conf` (its LAN resolver and
search domain) into the clone. That resolver cannot be reached from a host-only
bridge, so every name lookup in the guest stalls until it times out (seconds
each, seen on the first live air-gap re-prove). `provision` therefore requires
`--nameserver` and `--searchdomain` and passes both to `qm set`. The nameserver
must be on `--guest-ip`'s subnet (usually the bridge's host address from
`--bridge-cidr`) or loopback. A nameserver off that subnet is refused unless
`--guest-gw` gives the clone a route to it.

The driver's own options (its per-clone known_hosts file, BatchMode) still
apply to the guest hop. The Proxmox host needs `AllowTcpForwarding` set to yes
or local; `bridge` checks this and, when it is refused, stops before changing
anything. A route was rejected. It needs IP forwarding on the Proxmox host and
a route on the operator machine, which together give the host-only subnet a
path off the host. The air-gap proof rests on that path not existing.
`--mgmt-peer` can be the host's bridge address: the one peer the guest can
reach.

`bridge` enforces that, rather than trusting it. The new subnet is refused if
it overlaps any address, route or gateway the host already has, either way
round: a subnet nested inside the host's own LAN would take that range, the
gateway with it, off the uplink. The bridge's stanza turns IPv4 forwarding off
on it (`post-up sysctl -qw net/ipv4/conf/<bridge>/forwarding=0`) and IPv6 off
on it (`disable_ipv6=1`). Once it is up, `bridge` FAILs unless forwarding is
off there and no NAT rule (`iptables-save -t nat`, `nft list ruleset`) names
the bridge or covers its subnet. A masquerade with no source match (the usual
uplink form, `-o vmbr0 -j MASQUERADE`) covers every source, so it FAILs too, as
does one whose source is a named nft set; a negated source that excludes the
whole lab subnet (`! -s <wider-range>`) passes; an nft negated set
(`saddr != { … }`) is not read and FAILs, which is safe. If `ip` reads no
address at all, or neither `iptables-save` nor `nft` can be read, the check
FAILs rather than passing on nothing. The overlap check reads only the main
routing table, so before the first run also check by hand that
`ip -4 route show table all | grep -F <net>` prints nothing. A host that
forwards for other reasons (Docker, Ludus) is fine, as long as this bridge does
not. The kernel resets every per-interface forwarding value whenever
`net.ipv4.ip_forward` changes, as a daemon starting can do, so
`harness/r770-proxmox-e2e.sh provision` re-reads the bridge's `forwarding`
(must be 0) and `disable_ipv6` (must be 1, or no IPv6 on the host) before it clones, and again for
every NIC before it starts the clone, and refuses otherwise. When it refuses,
rerun `bridge` on the Proxmox host: it changes nothing on a prepared bridge,
and its FAIL names the `sysctl -w` line that restores the setting.

Forwarding off stops a guest's traffic from leaving the host, which is the air
gap. It does not stop a guest from reaching the host itself on the bridge
address (ssh, the web UI on 8006): that is local delivery, not forwarding. The
clones are the kit's own, so this is accepted; restricting it (a Proxmox host
firewall rule on the bridge) is a later hardening step.

**Run it**

```bash
./harness/r770-proxmox-e2e.sh all --dry-run \
    --pve <pve-address> --pve-user <user> --identity <abs-path-to-key>     --node <node> --template-vmid <T> --vmid <V> \
    --storage <storage> --bridge <host-only-bridge> \
    --guest-ip <a.b.c.d/n> --guest-user <user> --sshkeys <path-on-pve> \
    --nameserver <bridge-host-address> --searchdomain <domain> \
    --media-size <GB> --bundle <bundle-dir> --install-conf <file> \
    --media-mnt <guest-mount-point>        # reads the hypervisor, changes nothing
# then the same line with --yes instead of --dry-run, or one phase at a time:
#   provision → [storage] → deploy → verify → [capture] → teardown
```

- `capture` runs after `verify` when `--capture-feed BRIDGE:IF:CIDR[:CIDR2]`
  is given, once per capture NIC. It proves the capture ports from outside
  the guest. The management port, offered to the capture step under
  `--dry-run`, must be refused. The management path must read as `deploy`
  recorded it before the installer ran, and answer every ping from the
  Proxmox host. `harness/lib/marker-send.py`, piped to `python3` on the
  Proxmox host, puts a counted set of marked packets onto each capture
  bridge; the guest NIC's receive counter must show all but 0.5 % of them,
  and the clone's `r770-validate.sh --capture-marker` must find each range in
  Malcolm, waiting the PCAP rotation period plus 180 s. While it waits it
  sends a few packets a minute in `198.18.0.0/24` onto each bridge: Malcolm
  closes a PCAP file only when a packet arrives after its rotation time, so
  a link that goes silent after the send would never be indexed by Arkime. With a `CIDR2` the
  guest is rebooted and proven again, untouched: ports, `gns3`, the
  management path, a second send. `--mgmt-ping` makes `deploy` ping the
  guest for as long as the installer runs. Run on a Proxmox host on 2026-12-05
(`docs/rehearsals/2026-12-05-proxmox-capture.md`).

- `provision` shows the clone gate (current · proposed · rollback). It writes
  a run marker to `r770-evidence/` **before** it clones. `qm clone` itself
  stamps the run id into the clone's description as it creates the VM, and the
  tag `r770-e2e` follows. Every later phase refuses a VM whose description is
  not exactly the marker's run id. A clone whose `qm set` failed still
  qualifies, without its tag. `provision` also refuses when `--storage` already
  holds a volume of that VMID.
- `storage` rehearses the R770's storage step (Step S). It runs only on a
  clone of a template built with `template --layout r770`, and `all` includes
  it exactly then. It pushes `r770-phase3-run.sh`, `r770-storage-apply.sh` and
  `lib/common.sh` from the bundle's own `kit/scripts/` into
  `/var/tmp/r770-e2e-storage` on the clone, runs `check`, runs `apply` only
  when `check` refused nothing, and proves each of the nine mount points with
  `findmnt`. Both transcripts land in `r770-evidence/` as
  `r770-proxmox-e2e-<V>-storage-check-*.log` and `-storage-apply-*.log`.
  `--storage-scale <PCT>` passes `STORAGE_TEST_SCALE_PCT` to both, so the
  layout fits the clone's small volume group; the sizes are then not the
  R770's, and the record must say so. A clone whose volume group already
  holds any of the nine volumes is refused: run it again on a fresh clone.
- `--pool-limit <PCT>` is the operator's guard on a thin pool: `provision`
  and `deploy` read the storage's use on the Proxmox host and refuse to go on
  above it. It has no default, so without it the pool's use is not judged.
- `deploy` exits 2 on a first install, because `plan` reads READY WITH
  WARNINGS there (no Docker yet, no previous bundle). That is expected.
- While the installer runs, `deploy` samples the guest's memory every
  `--mem-every` seconds (default 60): `free -m`, the processes with the
  largest RSS, `docker stats` and the kernel's out-of-memory lines. Each
  answer, or `NO ANSWER`, is appended with the time it took to
  `r770-evidence/r770-proxmox-e2e-<V>-memory-<ts>.log` on the operator's
  machine, so a guest that stops answering cannot take its record with it.
  The first sample is taken as the installer starts.
- A sample that takes longer than `--mem-timeout` seconds (default 45) is
  ended on the operator's machine and logged `NO ANSWER`. That covers a
  guest whose sshd still answers while its commands no longer return, which
  the ssh connection timeouts alone do not. When the guest had already sent
  part of its answer, those lines are kept, the sample is logged
  `INCOMPLETE` and still counted unanswered, and `--mem-floor` is judged on
  the available memory it reported. This needs `timeout` (coreutils) on the
  operator's machine: `deploy` and `all` refuse to start without it, before
  any ssh, because every sample would otherwise read as unanswered.
- `--installer-env NAME=VALUE` adds a variable to the environment the
  guest's installer (`plan` and `run`) is started with. Only
  `MALCOLM_OS_MEM_G` (OpenSearch heap, whole GiB) and `MALCOLM_LS_MEM_M`
  (Logstash heap, whole MiB) are accepted, each once; any other name and any
  value that is not a whole number is refused before any ssh. The transcript
  names what was passed. It is a test-host aid, for a clone too small for the
  heaps `scripts/r770-malcolm-deploy.sh` computes from the guest's memory: a
  pass with capped heaps does not prove the R770's own heap sizing, which the
  R770 computes from its own memory. Without the option the installer's
  command line is unchanged. Nothing on the R770 takes this option.
- Two abort triggers exist, and neither has a default: `--mem-floor <MiB>`
  aborts the installer when a sample shows less available memory than that,
  and `--abort-silent <N>` aborts it when the guest leaves N samples in a row
  unanswered, which is at most N x (`--mem-every` + `--mem-timeout`) seconds
  of silence. An answered sample starts the count again. Without them the
  run only records. An abort sends TERM to the installer's session in the
  guest and says so when the guest did not take it, ends the installer's ssh
  on the operator's machine, FAILs `deploy` and still pulls the evidence.
  Malcolm's containers are not stopped by an abort: the clone keeps running
  until `teardown`. Choose the floor from an earlier run's memory log, not
  from a guess.
- Ctrl-C on a stand-alone `deploy` ends the installer's ssh as well; the
  guest is left as it is.
- The clone's memory is the template's: it is set once, with
  `harness/r770-proxmox-prep.sh template --memory <MiB>`, and this script
  never changes it.
- `verify` runs the installed bundle's `r770-validate.sh` on the areas host,
  network, portal and airgap. It takes the interfaces from the guest's
  `/etc/lab/install.conf`, writes its report to `/var/tmp/r770-e2e-verify`,
  and passes `--mgmt-peer` only when given and the bundle's validate knows it.
- `all` attempts `teardown` every time, after a failure and after Ctrl-C,
  but only of the clone **that invocation** made. It never removes an earlier
  run's leftover; that takes an explicit `teardown` naming its VMID.
  Unattended, it needs `--yes`, or the destroy gate would leave the clone
  behind. When that invocation's own `deploy` fails after the installer
  started (a failed step, or an abort), `all` still runs `verify` on the
  partial install before the teardown. It skips `verify` when the installer
  never started, and when the VM is not the clone that invocation made.
- `teardown` destroys only the disks the clone's config references
  (`--destroy-unreferenced-disks 0`). A volume of that VMID still on the
  storage afterwards is reported as a WARN and left for you to judge. Guest evidence lands as `r770-proxmox-e2e-<V>-*.tar` in
  `r770-evidence/` before anything is destroyed.
- If a run is cut short, run `teardown --pve <pve-address> --pve-user <user>
  --identity <key> --vmid <V>` from the same machine. The marker is what lets
  it act.

**A staging host on the same Proxmox, if you have none.** The bundle the
E2E run installs is cut on an internet-connected staging host, which is not
part of the air-gapped lab. `harness/r770-proxmox-prep.sh staging-vm` makes
one: a plain Ubuntu 24.04 cloud-init VM from the same cloud image, on the
bridge that carries the host's uplink, left stopped. It takes every value as
an argument, is gated (current · proposed · rollback), and is never part of
`all`.

```bash
./harness/r770-proxmox-prep.sh staging-vm --dry-run \
    --node <node> --vmid <S> --storage <images-storage> --bridge <uplink-bridge> \
    --image <path-to-noble-img> --disk-size 300 --memory 8192 --cores 4 \
    --guest-user <user> --sshkeys /root/r770-e2e.pub --ip dhcp      # or --ip <a.b.c.d/n> --gw <gw>
# then the same line without --dry-run; then, from the operator machine:
#   ./harness/r770-staging-vm.sh start --pve <pve-address> --pve-user <user> \
#       --identity <abs-path-to-key> --vmid <S>                       # gated: current · proposed · rollback
```

`harness/r770-staging-vm.sh` reaches the hypervisor and the guest the same way
the E2E driver does: its own per-run ssh config,
`r770-evidence/r770-staging-vm-<pve>-<S>.ssh_config`, rewritten from the
arguments on every run (mode 0600, no secret), and every ssh through it with
`ssh -F`, so `~/.ssh/config` is never used and nothing in `~/.ssh` is
written; the hypervisor's host key is still checked against your
`~/.ssh/known_hosts`, by design. Every subcommand takes
`--pve --pve-user --identity --vmid`. The ones that talk to the guest
(`airgap`, `wait-ssh`, `tunnel`) add `--mgmt-host <guest-address>` and
`--guest-user <user>`: the guest is reached only by ProxyJump through
`r770-staging-pve`, its host key kept in
`r770-evidence/r770-staging-vm-<pve>-<S>.known_hosts` (accepted on first
contact, then checked; a rollback keeps the guest's keys, so the file is kept).
The same dedicated key opens both; the guest needs its public half in the
guest user's `authorized_keys`.

Its one disk holds the OS, the container image store and the bundle; under
200 GB is a WARN. A host-only `--bridge` is a WARN: the VM would reach the
internet only through this host's routing, and it must never sit on the E2E
clones' bridge. Inside it, install Docker CE and run
`staging/r770-staging-preflight.sh`; that judges the box, including free
space on the runtime's image store when it is not the bundle's filesystem.

## If it goes wrong

| Symptom | First move |
|---|---|
| gate exits 1 | Do not import. Re-cut on staging; the media is suspect |
| apt step FAILs with an upstream host | The old sources were restored automatically; find the file that survived and remove it, rerun |
| a `load` step names a MISSING tag | The tarball is incomplete. Re-cut; do not patch by hand |
| `venv` dies naming `python3-venv` | The apt step did not run, or the curated set lacks it |
| `configure` dies naming a flag | The bundled installer's interface moved; read `BUNDLE_NOTES.md`, update the kit, then rerun |
| `auth` stops at the gate `add <user> to the docker group` | Expected once on a fresh box: the `docker` group exists only after the `docker` step. Read current · proposed · rollback, then answer `y`, or rerun with `--yes` (`--from auth` under `full`). No new login is needed |
| `auth` refuses: `the docker group does not exist` | Docker Engine is not installed yet: run the `docker` step (`full --from docker`), then `auth` |
| `start` or `stop` refuses: `<user> is not in the docker group` | Malcolm's scripts run as the `PUID` user and drive docker. Rerun `r770-malcolm-deploy.sh auth --bundle <dir>` (or `full --from auth`): it adds the user at its gate. Then rerun the step |
| `start` FAILs on unready services | Rerun `start` to keep waiting; then `docker compose logs` in the stack directory |
| `service` FAILs on `0.0.0.0:3080` | The rendered config's host is not loopback; rerun `config` |
| `nginx -t` rejects | Nothing was reloaded; the previous config is live. Fix the vhost, rerun |
| `htpasswd` refuses, no source file | Malcolm's `auth` step has not run yet — run it, then rerun `htpasswd` |
| a vhost probes 502 | Its backend is down — Malcolm or GNS3 |
| SSH lost during a networking step | iDRAC is the recovery path — prove it before any networking change |

One change at a time: reproduce, read the transcript, one hypothesis, one
controlled change, `--from <step>`, then keep or revert.
