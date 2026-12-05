#!/usr/bin/env python3
"""marker-send.py IFACE CIDR COUNT PPS — put COUNT marked IPv4 packets onto IFACE.

Run ON THE PROXMOX HOST by harness/r770-proxmox-e2e.sh (piped to python3 over
ssh; nothing is installed). IFACE is a host-only capture bridge. Every packet
has both addresses inside CIDR, so the run can be found in Malcolm by that
range alone, and is addressed to a MAC no guest owns: it reaches a capture NIC
only because the bridge floods and the NIC is promiscuous.

The packets form 100 flows, half UDP and half TCP (a SYN, then data segments
with rising sequence numbers), with correct IP and TCP checksums. The last
line printed is "sent N".
"""
import ipaddress
import socket
import struct
import sys
import time

FLOWS = 100
DST_MAC = bytes.fromhex("02005e000001")   # locally administered; no guest's
SRC_MAC = bytes.fromhex("02005e000002")
PAYLOAD = b"r770-e2e capture marker " * 4


def csum(data):
    if len(data) % 2:
        data += b"\0"
    total = sum(struct.unpack("!%dH" % (len(data) // 2), data))
    while total >> 16:
        total = (total & 0xFFFF) + (total >> 16)
    return ~total & 0xFFFF


def ipv4(src, dst, proto, body, ident):
    head = struct.pack("!BBHHHBBH4s4s", 0x45, 0, 20 + len(body), ident & 0xFFFF, 0, 64, proto, 0, src, dst)
    return head[:10] + struct.pack("!H", csum(head)) + head[12:] + body


def udp(sport, dport, data):
    return struct.pack("!HHHH", sport, dport, 8 + len(data), 0) + data   # checksum 0: none, valid for IPv4


def tcp(src, dst, sport, dport, seq, flags, data):
    head = struct.pack("!HHIIBBHHH", sport, dport, seq, 0, 5 << 4, flags, 65535, 0, 0)
    pseudo = src + dst + struct.pack("!BBH", 0, 6, len(head) + len(data))
    return head[:16] + struct.pack("!H", csum(pseudo + head + data)) + head[18:] + data


def main():
    if len(sys.argv) != 5:
        sys.exit("usage: marker-send.py IFACE CIDR COUNT PPS")
    iface, net = sys.argv[1], ipaddress.ip_network(sys.argv[2])
    count, pps = int(sys.argv[3]), int(sys.argv[4])
    if net.version != 4 or net.num_addresses < 4 or count < 1 or pps < 1:
        sys.exit("marker-send.py: need an IPv4 CIDR of /30 or wider, COUNT >= 1 and PPS >= 1")
    hosts = list(net.hosts())
    sock = socket.socket(socket.AF_PACKET, socket.SOCK_RAW)
    sock.bind((iface, 0))
    seqs = [1000] * FLOWS
    start, sent = time.monotonic(), 0
    for n in range(count):
        flow = n % FLOWS
        src = hosts[flow % len(hosts)].packed
        dst = hosts[(flow + len(hosts) // 2) % len(hosts)].packed
        sport, dport = 20000 + flow, 9000 + flow % 2
        if flow % 2:
            body, proto = udp(sport, dport, PAYLOAD), 17
        else:
            first = seqs[flow] == 1000
            data = b"" if first else PAYLOAD
            body, proto = tcp(src, dst, sport, dport, seqs[flow], 0x02 if first else 0x18, data), 6
            seqs[flow] += 1 if first else len(data)
        sock.send(DST_MAC + SRC_MAC + b"\x08\x00" + ipv4(src, dst, proto, body, n))
        sent += 1
        ahead = start + sent / pps - time.monotonic()
        if ahead > 0:
            time.sleep(ahead)
    print("sent %d" % sent)


main()
