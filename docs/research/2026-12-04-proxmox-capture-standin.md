# What a Proxmox guest can stand in for: a tagged management port and two capture NICs

Research for issue #73, 2026-12-04. Documentation and source only: nothing was
run against any Proxmox host, guest or server. Every claim carries the source
it was read from. Three marks are used:

- **[source]** read directly in the cited documentation or code.
- **[inferred]** follows from cited code, but no document states it in these words and it was not run.
- **[unconfirmed]** could not be established from a primary source; listed again in the last section.

Kernel code was read in the upstream Linux 6.8 tree (the Ubuntu 24.04 GA
kernel series), pinned by commit so the line anchors hold. Ubuntu's own
patches and the Proxmox host's (newer) kernel were not read: **[unconfirmed]**
that neither changes the passages cited. Proxmox, QEMU, ethtool, iproute2 and
ifupdown2 were read at their development branch heads on the date above, so
those links carry a function name instead of a line number.

What the kit does today, for reference:

- `harness/r770-proxmox-prep.sh` writes the host-only bridge as an
  `/etc/network/interfaces.d/` stanza with the host's address on the bridge
  itself, `bridge-ports none`, `bridge-stp off`, `bridge-fd 0`, and turns IPv4
  forwarding off and IPv6 off on that interface. It creates the template with
  `--net0 virtio,bridge=<B> --net1 virtio,bridge=<CB>`: no `tag=`, no
  `firewall=`, no `queues=`. Guests are reached by ssh ProxyJump through the
  host.
- `scripts/r770-capture-ports.sh` runs `ethtool -K <if> tso off gso off gro off lro off`
  (the same line is the boot-time unit's `ExecStart`), and its proof reads
  `ethtool -k` for three lines only: `generic-receive-offload`,
  `large-receive-offload`, `tcp-segmentation-offload`. It also requires the
  port to be "physical" (a `device` entry in sysfs), promiscuous
  (`flags & 0x100`), without a master and without any address.
- `config/networkd/capture-port.network.template` sets `Promiscuous=yes`,
  `ARP=no`, no addressing of any kind.

## 1. How a guest NIC gets a VLAN, and what the host needs to still reach it

### The three ways, as Proxmox documents them

The admin guide lists the modes: VLAN awareness on the Linux bridge ("each
guest's virtual network card is assigned to a VLAN tag, which is transparently
supported by the Linux bridge"), the "traditional" mode ("creates a VLAN
device with associated bridge for each VLAN"), and guest-configured VLAN
("the setup is completely done inside the guest and can not be influenced
from the outside"). **[source]**
<https://pve.proxmox.com/pve-docs/chapter-sysadmin.html#_vlan_for_guest_networks>

The guest option itself is `tag=<integer> (1 - 4094)`, "VLAN tag to apply to
packets on this interface", with `trunks=<vlanid[;vlanid...]>` beside it.
**[source]** <https://pve.proxmox.com/pve-docs/qm.conf.5.html>

### (a) `tag=10` on the guest's `netN`

What Proxmox does when the tap is plugged (`tap_plug`, `activate_bridge_vlan`
and the `$bridge_add_interface` helper in `PVE::Network`):
<https://github.com/proxmox/pve-common/blob/master/src/PVE/Network.pm>

- **Bridge not VLAN-aware: it cannot work on a host-only bridge.** `tap_plug`
  calls `activate_bridge_vlan`, which collects the bridge's physical ports and
  ends with `die "no physical interface on bridge '$bridge'\n"` when there are
  none. The traditional mode builds its per-VLAN bridge from VLAN
  sub-interfaces of the physical ports, and a host-only bridge has none.
  **[source]** The visible consequence, a guest that fails to start with that
  message, is **[inferred]**.
- **Bridge VLAN-aware: it works with no physical port.** The helper reads
  `/sys/class/net/<bridge>/bridge/vlan_filtering`; when set, it removes VLANs
  1-4094 from the tap and runs `bridge vlan add dev <tap> vid <tag> pvid untagged`.
  Nothing in that path looks at physical ports. **[source]** The guest then
  sees untagged frames and needs no VLAN configuration.

Host side, for the host to reach the guest's address:

1. The host-only bridge needs `bridge-vlan-aware yes` (the documented example
   also sets `bridge-vids 2-4094`). **[source]**
   <https://pve.proxmox.com/pve-docs/chapter-sysadmin.html#_vlan_on_the_host>
2. The host's address has to move to a VLAN interface on the bridge,
   `<bridge>.10`, exactly as the documented management example does with
   `vmbr0.5`. **[source]** same section. An address left on the bridge itself
   is in the bridge's own default VLAN and no longer shares a VLAN with the
   guest port, whose only membership is 10. **[inferred]** from the port
   membership above.
3. VLAN 10 must be a member on the bridge device itself (`bridge vlan add dev
   <bridge> vid 10 self`): the bridge passes a frame up to its own interface
   only when the bridge's VLAN group allows it, "except in promisc mode"
   (`br_pass_frame_up`). **[source]**
   <https://github.com/torvalds/linux/blob/e8f897f4afef0031fe618a8e94127a0934896aba/net/bridge/br_input.c#L33-L57>
   ifupdown2 does this by itself when it brings up a VLAN interface whose
   lower device is a VLAN-aware bridge (`_bridge_vid_add_del` in the `vlan`
   addon, which calls a netlink `bridge vlan add ... self`). **[source]** for
   upstream ifupdown2:
   <https://github.com/CumulusNetworks/ifupdown2/blob/master/ifupdown2/addons/vlan.py>
   and <https://github.com/CumulusNetworks/ifupdown2/blob/master/ifupdown2/lib/nlcache.py>.
   **[unconfirmed]** for the ifupdown2 package Proxmox ships, which is its own
   build of that code and was not read.

### (b) VLAN-aware bridge, tag made inside the guest

With no `tag=` and no `trunks=` on a VLAN-aware bridge, the same helper gives
the tap VLANs 2-4094 as tagged members and VLAN 1 as `pvid untagged`: the
port is a trunk. **[source]** `Network.pm`, as above. The guest creates its own
VLAN 10 sub-interface on the NIC, and its untagged traffic stays in VLAN 1.

Host side: the same three items as (a). The difference is that an address
left on the bridge itself still reaches the guest's *untagged* side (both are
in VLAN 1), while `<bridge>.10` reaches the guest's VLAN 10 address.
**[inferred]** from the memberships above.

### (c) Plain host-only bridge, VLAN sub-interface on the host's bridge

The bridge stays as the harness creates it (not VLAN-aware). A bridge without
VLAN filtering does not act on tags, so the guest's tagged frames cross it
unchanged; the guest creates VLAN 10 inside, as in (b). **[inferred]**: the
kernel's bridge documentation describes VLAN filtering as an option that is
off unless enabled <https://docs.kernel.org/networking/bridge.html>, and
Proxmox's own guest-configured mode relies on it.

Host side: one VLAN interface on the bridge, `<bridge>.10`, carrying the
host's address in the guest's subnet. Proxmox states "It is possible to apply
VLAN tags to any network device (NIC, Bond, Bridge)" and recommends the
bridge as the place for it. **[source]**
<https://pve.proxmox.com/pve-docs/chapter-sysadmin.html#_vlan_on_the_host>
No bridge option changes and no `bridge vlan` membership are needed.

The documented trap ("Host not reachable on VLAN interface after guest
start") concerns a VLAN interface on a *port* of a non-VLAN-aware bridge
combined with a guest `tag=`; (c) uses neither. **[source]**
<https://pve.proxmox.com/pve-docs/chapter-sysadmin.html#vlan_common_issues>

### What follows for the harness (all **[inferred]** from its code and the above)

| | (a) `tag=` | (b) aware bridge, guest tags | (c) plain bridge, guest tags |
|---|---|---|---|
| Works with no physical port | only if the bridge is VLAN-aware | yes | yes |
| Bridge stanza change | `bridge-vlan-aware yes`, `bridge-vids` | same | none |
| Host address | on `<bridge>.10` | on `<bridge>.10` (bridge address still reaches untagged side) | on `<bridge>.10` |
| VLAN visible inside the guest | no | yes | yes |
| Guest network config | plain | VLAN sub-interface | VLAN sub-interface |

- The R770 carries its management address on a VLAN sub-interface made in the
  operating system. Only (b) and (c) make the guest do the same; (a) hides the
  tag from the guest entirely.
- `ipconfigN` has only `ip`, `gw`, `ip6`, `gw6`: it cannot describe a VLAN
  sub-interface. For (b) and (c) the guest's network config has to come from
  `cicustom: network=<volume>` or from the image. **[source]** for the option
  lists: <https://pve.proxmox.com/pve-docs/qm.conf.5.html>
- A `<bridge>.10` interface is a new interface with its own
  `net/ipv4/conf/<if>/forwarding` and `net/ipv6/conf/<if>/disable_ipv6`. The
  harness proves isolation by reading those for the bridge by name and by
  searching NAT rules for the bridge name and subnet; a VLAN interface would
  need the same proof under its own name, and the ProxyJump address moves to
  it.
- `firewall=1` on a `netN` inserts a second bridge (`fwbr...`) and a veth pair
  between the tap and the bridge (`$create_firewall_bridge_linux`). The
  harness sets no firewall flag; keeping it that way keeps one bridge in the
  path. **[source]** `Network.pm`, as above.

## 2. Does a host-only bridge deliver frames not addressed to the guest?

### Forwarding, learning and ageing, from the bridge code

- **Unknown unicast is flooded to every port.** On ingress the bridge looks up
  the destination; a hit is forwarded to that one port, a miss goes to
  `br_flood`. **[source]**
  <https://github.com/torvalds/linux/blob/e8f897f4afef0031fe618a8e94127a0934896aba/net/bridge/br_input.c#L176-L213>
  `br_flood` skips a port for unicast only when its `BR_FLOOD` flag is off,
  and for broadcast or multicast only when the matching flag is off.
  **[source]**
  <https://github.com/torvalds/linux/blob/e8f897f4afef0031fe618a8e94127a0934896aba/net/bridge/br_forward.c#L197-L240>
  `bridge(8)`: flood "controls whether unicast traffic for which there is no
  FDB entry will be flooded towards this given port. By default this flag is
  on." **[source]**
  <https://git.kernel.org/pub/scm/network/iproute2/iproute2.git/tree/man/man8/bridge.8>
- **Known unicast is not.** Once a destination MAC is in the forwarding
  database, the frame goes to that port alone, and a capture guest on another
  port does not see it. A default bridge is a switch, not a hub. **[source]**
  same `br_input.c` passage.
- **Never back out of the ingress port.** `should_deliver` refuses the port
  the frame came in on unless hairpin mode is set. **[source]**
  <https://github.com/torvalds/linux/blob/e8f897f4afef0031fe618a8e94127a0934896aba/net/bridge/br_forward.c#L20-L31>
- **Learning** happens on ingress from a port, only when the port has
  `BR_LEARNING`. **[source]**
  <https://github.com/torvalds/linux/blob/e8f897f4afef0031fe618a8e94127a0934896aba/net/bridge/br_input.c#L137-L138>
  Frames the host sends *on the bridge device itself* take `br_dev_xmit`,
  which looks up and floods but never calls the learning function.
  **[source]**
  <https://github.com/torvalds/linux/blob/e8f897f4afef0031fe618a8e94127a0934896aba/net/bridge/br_device.c#L82-L105>
- **Ageing.** Entries are removed after `ageing_time` seconds without traffic
  from that address (`ip-link(8)`, bridge type). **[source]**
  <https://git.kernel.org/pub/scm/network/iproute2/iproute2.git/tree/man/man8/ip-link.8.in>
  With an ageing time of zero the kernel does not learn at all: `br_fdb_update`
  opens with the comment "some users want to always flood" and returns when
  the hold time is 0. **[source]**
  <https://github.com/torvalds/linux/blob/e8f897f4afef0031fe618a8e94127a0934896aba/net/bridge/br_fdb.c#L893-L900>
- **Having no physical port changes none of this.** The paths above never
  test for one. **[inferred]** (absence of any such test in the files cited).
- **Link-local group addresses are an exception.** Frames to
  `01:80:C2:00:00:0X` (STP, LACP, LLDP and the like) arriving on a port are
  not forwarded unless `group_fwd_mask` allows it; the default is "the bridge
  does not forward any link-local frames". **[source]** `ip-link.8.in`, as
  above. A replayed capture that contains them loses them when it enters
  through a port.

### Does the frame get past the tap and into a promiscuous guest NIC?

- The guest driver sends `VIRTIO_NET_CTRL_RX_PROMISC` when the interface's
  promiscuous flag changes, provided `VIRTIO_NET_F_CTRL_RX` was negotiated.
  **[source]**
  <https://github.com/torvalds/linux/blob/e8f897f4afef0031fe618a8e94127a0934896aba/drivers/net/virtio_net.c#L2715-L2735>
  QEMU offers `ctrl_rx` by default, and its `receive_filter` returns "accept"
  first thing when the device is promiscuous. **[source]**
  <https://github.com/qemu/qemu/blob/master/hw/net/virtio-net.c>
- Proxmox adds `vhost=on` to a virtio NIC's netdev whenever `/dev/vhost-net`
  exists (`print_netdev_full`). **[source]**
  <https://github.com/proxmox/qemu-server/blob/master/src/PVE/QemuServer.pm>
  The kernel vhost-net data path contains no destination-MAC filter (no
  occurrence of a MAC comparison or of "promisc" in the file). **[source]**
  for the absence:
  <https://github.com/torvalds/linux/blob/e8f897f4afef0031fe618a8e94127a0934896aba/drivers/vhost/net.c>
- Together: whatever the bridge sends to the tap reaches a promiscuous guest
  NIC. **[inferred]**; the kit's own rehearsal records show a virtio stand-in
  passing the `capture` step, but none of them replayed traffic at it.

### Settings that make the bridge behave like a tap or mirror

| Setting | Effect | Where it is set | Source |
|---|---|---|---|
| `ageing_time 0` on the bridge (`ip link set <bridge> type bridge ageing_time 0`; `bridge-ageing 0` in the stanza) | no learning on any port, so every unicast frame is flooded: hub behaviour | once, on the bridge; holds for taps that join later | `br_fdb.c` above; ifupdown2 `bridge-ageing` attribute <https://github.com/CumulusNetworks/ifupdown2/blob/master/ifupdown2/addons/bridge.py> |
| `bridge link set dev <port> learning off` | that port's source MACs are never learned: "the bridge will end up flooding any traffic for which it has no FDB entry" | per port; a tap exists only while its guest runs, so it must be reapplied at each start | `bridge.8` above |
| `bridge link set dev <port> flood on` | default; needed on the capture guest's tap | per port | `bridge.8` above |
| `bridge link set dev <port> flood off` | keeps flooded unicast away from a port that should not see the replay | per port | `bridge.8` above |
| `tc ... action mirred egress mirror dev <tap>` | copies frames from one interface to another with no bridge logic at all; the man page calls mirroring "Switch Port Analyzer (SPAN)" | per source interface, needs an ingress (or clsact) qdisc | <https://git.kernel.org/pub/scm/network/iproute2/iproute2.git/tree/man/man8/tc-mirred.8> |

One Proxmox option does the opposite and must stay off on a capture bridge:
`bridge-disable-mac-learning 1` makes Proxmox write `learning` 0 **and**
`unicast_flood` 0 on each guest port and add the guest's own MAC as a static
entry, so a guest receives only frames addressed to it. **[source]**
`$bridge_disable_interface_learning` in `Network.pm`, and
<https://pve.proxmox.com/pve-docs/chapter-sysadmin.html#_disabling_mac_learning_on_a_bridge>

`ageing_time 0` is copied by Proxmox from the main bridge to any `fwbr`
bridge it creates (`copy_bridge_config` lists `ageing_time`). **[source]**
`Network.pm`.

### Injecting replayed packets from the host

`tcpreplay` needs only an output interface (`--intf1`: "Client to
server/RX/primary traffic output interface"). **[source]**
<https://tcpreplay.appneta.com/reference/man/tcpreplay/> It "injects packets
with PF_PACKET, which writes directly to the network driver below the IP
stack", and the sending machine's own IP stack does not process them.
**[source]** <https://tcpreplay.appneta.com/faq/>

Two ways onto a host-only bridge:

1. **`tcpreplay -i <bridge>`: send on the bridge device.** Frames enter
   `br_dev_xmit`: broadcast and multicast are flooded, unicast is flooded
   unless its destination is already in the forwarding database, and source
   addresses are not learned. With only capture guests on the bridge, which
   never transmit (`ARP=no`, no address), the database holds no dynamic
   entries and every replayed frame reaches every guest port. The port-ingress
   link-local filter is not on this path. **[inferred]** from `br_device.c`
   and `br_input.c` above; the FAQ does not cover bridges.
2. **A veth pair, one end a bridge port, `tcpreplay -i <other end>`.** Frames
   now arrive as port ingress, so learning applies, and that breaks a replay
   on a default bridge: both directions of every conversation enter through
   the same port, each side's MAC is learned on that port, and from then on
   frames to those MACs resolve to the ingress port and are dropped by the
   `should_deliver` rule. Only the first frames of each conversation, and
   broadcast and multicast, would be seen. `learning off` on the veth port or
   `ageing_time 0` on the bridge removes the problem. **[inferred]** from the
   code cited; not run.

Limits that apply to both, each **[inferred]** unless marked:

- Frames longer than the output interface's MTU are skipped by tcpreplay
  ("Packet length ... is greater then MTU; skipping packet"). **[source]** FAQ
  above. Proxmox sets each tap's MTU to the bridge's (`read_bridge_mtu` in the
  helper). **[source]** `Network.pm`. A capture with jumbo or VLAN-stacked
  frames needs the bridge MTU raised first.
- On a VLAN-aware bridge, tagged replay frames are subject to VLAN membership
  on entry and on each tap; on a plain bridge they pass unchanged. Another
  reason to give the capture NICs a plain bridge of their own, which the
  harness's `--capture-bridge` already allows.
- Replayed frames are not GSO frames, so the receive-coalescing question in
  section 3 does not arise for them.

## 3. virtio-net: offloads, and ethtool counters for drop accounting

### What the capture script's `ethtool -K` meets

Feature set-up in the guest driver (`virtnet_probe`): **[source]**
<https://github.com/torvalds/linux/blob/e8f897f4afef0031fe618a8e94127a0934896aba/drivers/net/virtio_net.c#L4614-L4650>

| Script keyword | `ethtool -k` line the proof reads | On virtio-net |
|---|---|---|
| `tso off` | `tcp-segmentation-offload` | changeable when the host offered checksum and TSO features (QEMU defaults); accepted |
| `gso off` | `generic-segmentation-offload` | a software feature of the stack; accepted |
| `gro off` | `generic-receive-offload` | a software feature of the stack; accepted |
| `lro off` | `large-receive-offload` | the driver never puts LRO in its changeable set, so it reads off and fixed; nothing to change |

- The three lines the proof checks can all read off, so `port_assert` can
  pass on virtio. **[inferred]** from the feature code; the kit's records say
  the same from observation ("`capture` PASSes the stand-in port", offloads
  off after reboot on both capture interfaces):
  `docs/rehearsals/2026-11-12-final-pass.md` and the three December Proxmox
  records.
- Exit status of the `ethtool -K` line: ethtool fails with "Could not change
  any device features" only when *none* of the requested bits could be
  applied; a request that is already satisfied, or partly applied, exits 0
  (`do_sfeatures` and the netlink `nl_sfeatures`). **[source]**
  <https://git.kernel.org/pub/scm/network/ethtool/ethtool.git/tree/ethtool.c>
  and
  <https://git.kernel.org/pub/scm/network/ethtool/ethtool.git/tree/netlink/features.c>
  The exact text printed for the fixed LRO bit on virtio is **[unconfirmed]**.

**The gap: `rx-gro-hw`.** virtio-net does not expose receive coalescing as
LRO. When the host offers guest TSO, the driver turns on `NETIF_F_GRO_HW`
(shown by ethtool as `rx-gro-hw`), and makes it changeable when
`VIRTIO_NET_F_CTRL_GUEST_OFFLOADS` was negotiated; turning it off sends the
host a new guest-offload set (`virtnet_set_features`). **[source]** probe
passage above and
<https://github.com/torvalds/linux/blob/e8f897f4afef0031fe618a8e94127a0934896aba/drivers/net/virtio_net.c#L4075-L4096>
The core only drops it automatically when receive checksumming or FCS
settings force that, not when `gro` or `lro` is turned off. **[source]**
<https://github.com/torvalds/linux/blob/e8f897f4afef0031fe618a8e94127a0934896aba/net/core/dev.c#L9773-L9801>

So after the script's four keywords, `rx-gro-hw` is still on, and the script's
proof does not read that line. **[inferred]** While it is on, the host may
hand the guest TCP segments larger than the wire MTU when the sender is the
host's own stack or another guest using TSO; `ethtool -K <if> rx-gro-hw off`
is the virtio equivalent of "LRO off". **[inferred]** from the driver code;
QEMU declares `ctrl_guest_offloads` and the guest TSO features on by default
(**[source]** the property table in `hw/net/virtio-net.c`, linked in section
2), but what a running Proxmox guest actually negotiates, and so whether
`rx-gro-hw` reads on there, is **[unconfirmed]**. This is a property of the
stand-in, not of the R770's ports.

Other properties the script tests:

- "Physical": the driver sets the netdev's parent device
  (`SET_NETDEV_DEV(dev, &vdev->dev)`), which is what creates the sysfs
  `device` entry the kit's `net_is_physical` looks for. **[source]** probe
  passage above. A virtio NIC passes that test; a veth or dummy would not.
- Promiscuous and no ARP are ordinary netdev flags; see section 2 for what
  promiscuous does on the device side.

### Counters

`ethtool_ops` of the driver: **[source]**
<https://github.com/torvalds/linux/blob/e8f897f4afef0031fe618a8e94127a0934896aba/drivers/net/virtio_net.c#L3829-L3842>

| Query | Exists on virtio-net | What it gives | Source |
|---|---|---|---|
| `ethtool -S` | yes | per queue only: `rx_queue_N_packets`, `_bytes`, `_drops`, `_xdp_packets`, `_xdp_tx`, `_xdp_redirects`, `_xdp_drops`, `_kicks`; `tx_queue_N_packets`, `_bytes`, `_xdp_tx`, `_xdp_tx_drops`, `_kicks`, `_tx_timeouts` | [stat tables](https://github.com/torvalds/linux/blob/e8f897f4afef0031fe618a8e94127a0934896aba/drivers/net/virtio_net.c#L105-L129) |
| `ethtool -g` | yes | current and maximum ring size, read from the virtqueues | [`virtnet_get_ringparam`](https://github.com/torvalds/linux/blob/e8f897f4afef0031fe618a8e94127a0934896aba/drivers/net/virtio_net.c#L2963-L2974) |
| `ethtool -G` | conditional | resizes through a virtqueue reset; the helper returns "Transport or device not supported" without that device feature | [`virtnet_set_ringparam`](https://github.com/torvalds/linux/blob/e8f897f4afef0031fe618a8e94127a0934896aba/drivers/net/virtio_net.c#L2976-L3040), [`virtqueue_resize`](https://github.com/torvalds/linux/blob/e8f897f4afef0031fe618a8e94127a0934896aba/drivers/virtio/virtio_ring.c) |
| `ethtool -l` / `-L` | yes | queue pairs; more than one only if the guest NIC has `queues=` | ops table above; `queues=` in <https://pve.proxmox.com/pve-docs/qm.conf.5.html> |
| `ip -s link` (`rx_dropped`) | yes | the sum of the per-queue `drops`, plus `rx_length_errors`, `rx_frame_errors` | [`virtnet_stats`](https://github.com/torvalds/linux/blob/e8f897f4afef0031fe618a8e94127a0934896aba/drivers/net/virtio_net.c#L2606-L2645) |

What those counters do and do not mean:

- The guest's `drops` counts frames the *guest driver* threw away (bad
  length, allocation failure, XDP). It is not a "ring was full" counter: there
  is no `rx_missed`, `rx_fifo` or `rx_no_buffer` equivalent in the 6.8 driver,
  because an overflow does not happen inside the guest. **[source]** stat
  tables above; the interpretation is **[inferred]**.
- When the guest does not empty its ring fast enough, the loss is on the
  host: the tap's transmit path drops the frame when its queue is full and
  counts it as the tap's `tx_dropped` (`tun_net_xmit`, drop reason
  `SKB_DROP_REASON_FULL_RING`). **[source]**
  <https://github.com/torvalds/linux/blob/e8f897f4afef0031fe618a8e94127a0934896aba/drivers/net/tun.c#L1071-L1152>
  So the honest NIC-level drop counter for a virtio stand-in is `ip -s link
  show tap<vmid>i<n>` on the Proxmox host, not anything inside the guest.
  The tap name pattern is from `print_netdev_full`. **[source]** `QemuServer.pm`.
- Ring sizes: Proxmox passes `rx_queue_size=1024,tx_queue_size=256` for a
  virtio NIC on current machine versions (`print_netdevice_full`). **[source]**
  `QemuServer.pm`. QEMU's own defaults are 256 and 256. **[source]**
  `hw/net/virtio-net.c`. `netN` has no option for either, so `ethtool -g` in
  the guest should report 1024 and 256. **[inferred]**
- Whether `ethtool -G` succeeds in a Proxmox guest is **[unconfirmed]**: QEMU
  implements a queue reset for virtio-net, including a vhost path
  (`virtio_net_queue_reset`, `vhost_net_virtqueue_reset`), but whether the
  feature is negotiated with Proxmox's arguments (and with `packed=on`, which
  Proxmox adds for multiqueue) was not established.

In short: the *commands* of the kit's drop accounting run on virtio and
return numbers, but the numbers are of a different kind from a hardware
port's. The stand-in can prove the accounting reads and compares counters; it
cannot stand for the R770's ring-overflow counters.

## 4. Can a guest NIC stand for "a different quad"?

On the R770 a quad is one four-port card, the two capture quads are separate
PCI devices on separate buses, and discovery found them on different NUMA
nodes (the build repo's records). Two things could carry that distinction in
a guest: PCI placement and NUMA node.

### PCI placement: fixed by the NIC's index, and it does give two buses

Proxmox assigns every `netN` a fixed PCI address from a table
(`get_pci_addr_map`): `net0` to `net5` are bus 0, slots 18 to 23; `net6` to
`net31` are bus 1 (behind the bridge Proxmox calls `pci.1`), slots 1 to 26.
The address is appended to the device as `bus=pci.<n>,addr=<slot>`. There is
no `netN` option that changes it. **[source]**
<https://github.com/proxmox/qemu-server/blob/master/src/PVE/QemuServer/PCI.pm>
and `print_netdevice_full` in `QemuServer.pm`.

- Two capture NICs given as, say, `net1` and `net6` sit on different PCI
  buses; `net1` and `net2` sit on the same bus in adjacent slots. That is a
  cheap, fully supported stand-in for "same card or another card" as far as
  PCI addresses and interface names go. **[inferred]** from the table.
- It is weaker than hardware: a real quad is one device with four functions
  (same bus and slot), and Proxmox gives every NIC its own slot with no
  multifunction grouping. Four guest NICs on one bus resemble a quad only by
  sharing the bus. **[inferred]**
- Names: the kit's records show `net1` as `ens19` and `net2` as `ens20`,
  which matches slots 19 and 20. The name a NIC behind `pci.1` receives was
  not found in a source and is **[unconfirmed]** (systemd's naming scheme
  derives it from the slot and bus,
  <https://www.freedesktop.org/software/systemd/man/latest/systemd.net-naming-scheme.html>).
- The table was read for the default machine type. Whether a `q35` guest
  ends up with the same two-bus split is **[unconfirmed]**.

### NUMA node: guest nodes are easy, a NIC's node is not

- Guest NUMA topology is a first-class option: `numa: 1` plus
  `numa[n]: cpus=...,hostnodes=...,memory=...,policy=...`. **[source]**
  <https://pve.proxmox.com/pve-docs/qm.conf.5.html> and
  <https://pve.proxmox.com/pve-docs/chapter-qm.html#_numa>
  It does not need a multi-socket host: QEMU's own example maps two guest
  nodes to one host node. **[source]**
  <https://github.com/qemu/qemu/blob/master/docs/pci_expander_bridge.txt>
- A PCI device's `numa_node` in the guest "comes from an ACPI _PXM method or
  a similar firmware source" and is "-1 if the node is unknown". **[source]**
  <https://github.com/torvalds/linux/blob/master/Documentation/ABI/testing/sysfs-bus-pci>
  In QEMU the device that gives a PCI bus a NUMA node is the PCI expander
  bridge: its bus "can be associated with a NUMA node (different from the main
  host bridge)", with a `numa_node=` property. **[source]** QEMU document
  above (which also says that device is for the default machine type only; a
  PCIe variant for `q35` was not read).
- Proxmox has no option that creates an expander bridge, and it places
  `netN` devices itself. The only route is the free-form `args:` option
  ("Arbitrary arguments passed to kvm"), defining both the expander bridge and
  the NIC with its tap by hand, outside Proxmox's management of bridge
  plugging, VLAN and MTU. **[source]** for `args:` in `qm.conf`;
  the judgement that this is impractical for a harness is **[inferred]**, and
  whether it works at all alongside Proxmox's generated devices is
  **[unconfirmed]**.
- So with stock Proxmox, every guest NIC reports node -1 regardless of
  `numa:` settings. **[inferred]**
- A guest-side substitute exists: the same sysfs file "can be written to
  override the node". The kernel accepts a write by root when the node is
  online, logs a firmware-bug alert and taints the kernel
  (`TAINT_FIRMWARE_WORKAROUND`). **[source]** ABI document above and
  <https://github.com/torvalds/linux/blob/e8f897f4afef0031fe618a8e94127a0934896aba/drivers/pci/pci-sysfs.c#L331-L356>
  With two guest NUMA nodes configured, writing 0 and 1 to the two capture
  NICs' PCI devices would make node-reading code see two nodes. It is a
  label only: it does not survive a reboot, and nothing about memory or
  interrupt locality becomes real. **[inferred]**
- One path detail for anything that reads the node: a virtio NIC's netdev
  parent is the virtio device, a child of the PCI device (the
  `SET_NETDEV_DEV` line cited in section 3), and the `numa_node` file is
  documented for PCI devices. Whether `/sys/class/net/<if>/device/numa_node`
  exists on virtio, or only one level up, is **[unconfirmed]**.

### Practicality, summed up

| Stand-in for "a different quad" | Supported by Proxmox | Effort | What it proves |
|---|---|---|---|
| NIC index chosen so the PCI bus differs (`net1` vs `net6`) | yes, no extra option | none | names and PCI addresses differ by bus; ordering and grouping logic |
| Guest NUMA nodes (`numa: 1`, `numaN:`) | yes | low | the guest has two nodes; NICs still report -1 |
| Writing the NIC's `numa_node` in the guest | not a Proxmox matter | low, taints the guest kernel | node-reading logic sees two nodes; no real locality |
| Expander bridge with `numa_node=` through `args:` | no | high, hand-built NIC | a firmware-reported node per NIC |

None of them reproduces the performance meaning of a quad on the far socket.

## What remains unconfirmed

1. That Ubuntu's 6.8 kernel and the Proxmox host's kernel match the upstream
   6.8 passages cited (bridge, tun, virtio-net).
2. That the ifupdown2 build Proxmox ships adds the VLAN to the bridge's own
   membership when `<bridge>.10` comes up, as upstream does. If it does not,
   one `bridge vlan add dev <bridge> vid 10 self` is the missing step for (a)
   and (b).
3. The exact messages `ethtool -K ... lro off` prints on virtio (exit status
   0 is supported by source and by the kit's own rehearsal records).
4. Whether `rx-gro-hw` is on, and changeable, in a running Proxmox guest:
   QEMU's defaults say yes, the negotiated result was not observed.
5. Whether `ethtool -G` can resize a virtio ring in a Proxmox guest.
6. The interface name of a NIC placed on Proxmox's second PCI bus, and the
   PCI layout under `q35`.
7. Whether an expander bridge added through `args:` coexists with Proxmox's
   generated devices, and where exactly `numa_node` appears in sysfs for a
   virtio NIC.
8. Everything marked **[inferred]** about traffic actually reaching a
   promiscuous guest: the code says so, no document states it for a host-only
   Proxmox bridge, and the kit has never replayed traffic at the stand-in.
