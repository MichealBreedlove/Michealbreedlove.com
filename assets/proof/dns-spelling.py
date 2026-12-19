"""Build four synthetic DNS frames offline, or compare an existing PCAP.

Python 3.9+ with only the standard library. No interfaces or network calls.
Run with --help to see the two modes. The writer never replaces a file.
"""

import argparse
import hashlib
from datetime import datetime, timezone
from ipaddress import IPv4Address
from pathlib import Path
from struct import pack, unpack


def ipv4(address):
    return IPv4Address(address).packed


CLIENT = (bytes.fromhex("00005e005310"), ipv4("192.0.2.10"))
RESOLVER = (bytes.fromhex("00005e005353"), ipv4("192.0.2.53"))
ANSWER = ipv4("203.0.113.80")
EPOCH = int(datetime(2026, 12, 1, 12, tzinfo=timezone.utc).timestamp())


def checksum(data):
    """Internet checksum for an IPv4 header or a UDP datagram."""
    if len(data) % 2:
        data += b"\x00"
    total = sum(unpack(f"!{len(data) // 2}H", data))
    while total >> 16:
        total = (total & 0xFFFF) + (total >> 16)
    return (~total) & 0xFFFF


def name(host):
    labels = [label.encode("ascii") for label in host.split(".")]
    return b"".join(bytes([len(label)]) + label for label in labels) + b"\x00"


def dns(txid, hostname, reply, exists):
    # IN A question. The resolver advertises recursion in both replies.
    question = name(hostname) + pack("!HH", 1, 1)
    if not reply:
        return pack("!6H", txid, 0x0100, 1, 0, 0, 0) + question
    if exists:
        # The owner points to the question name at DNS header offset 12.
        header = pack("!6H", txid, 0x8180, 1, 1, 0, 0)
        record = pack("!HHHIH", 0xC00C, 1, 1, 300, len(ANSWER)) + ANSWER
    else:
        # NXDOMAIN, with an SOA in the authority section for negative caching.
        header = pack("!6H", txid, 0x8183, 1, 0, 1, 0)
        soa = (name("ns1.example") + name("hostmaster.example")
               + pack("!5I", 2026120101, 3600, 600, 86400, 60))
        record = name("example") + pack("!HHIH", 6, 1, 60, len(soa)) + soa
    return header + question + record


def frame(index, port, payload, reply):
    source, target = (RESOLVER, CLIENT) if reply else (CLIENT, RESOLVER)
    src_port, dst_port = (53, port) if reply else (port, 53)
    addresses = source[1] + target[1]
    size = 8 + len(payload)
    udp = pack("!HHHH", src_port, dst_port, size, 0)
    pseudo = addresses + pack("!BBH", 0, 17, size)
    udp_sum = checksum(pseudo + udp + payload) or 0xFFFF
    udp = udp[:6] + pack("!H", udp_sum)
    ip = pack("!BBHHHBBH", 0x45, 0, 20 + size, index, 0x4000, 64, 17, 0) + addresses
    ip = ip[:10] + pack("!H", checksum(ip)) + ip[12:]
    ethernet = target[0] + source[0] + pack("!H", 0x0800)
    return ethernet + ip + udp + payload


def capture():
    # Little-endian PCAP, microsecond timestamps, link type Ethernet.
    data = bytearray(pack("<IHHIIII", 0xA1B2C3D4, 2, 4, 0, 0, 65535, 1))
    pairs = [
        ("ordres.example", 0x4101, 53101, False, (0, 12000)),
        ("orders.example", 0x4102, 53102, True, (1500000, 1508000)),
    ]
    for index, (host, txid, port, exists, offsets) in enumerate(pairs):
        for reply, offset in zip((False, True), offsets):
            payload = dns(txid, host, reply, exists)
            packet = frame(2 * index + int(reply) + 1, port, payload, reply)
            seconds, micros = divmod(offset, 1_000_000)
            data.extend(pack("<IIII", EPOCH + seconds, micros, len(packet), len(packet)))
            data.extend(packet)
    return bytes(data)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    modes = parser.add_mutually_exclusive_group(required=True)
    modes.add_argument("--write", type=Path, help="Write a new PCAP to a new file")
    modes.add_argument("--check", type=Path, help="Compare an existing PCAP byte for byte")
    args = parser.parse_args()
    data = capture()
    try:
        if args.write:
            with args.write.open("xb") as output:
                output.write(data)
            print("Created four synthetic frames.")
        elif args.check.read_bytes() != data:
            parser.error("File differs from the four expected synthetic frames.")
        else:
            print("All four synthetic frames match byte for byte.")
    except OSError as error:
        parser.error(str(error))
    print(f"{len(data)} bytes, SHA-256 {hashlib.sha256(data).hexdigest()}")


if __name__ == "__main__":
    main()
