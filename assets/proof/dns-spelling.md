# Wireshark case study · Two letters out of order

**Micheal Breedlove · Synthetic support ticket · Four packets over 1.508 seconds**

The ordering page won't open from a saved link. Is DNS down? The resolver replied to both requests. The first name, `ordres.example`, received a negative answer. The second name, `orders.example`, resolved. I would check the saved link before changing any DNS settings.

[Open the capture](dns-spelling.pcap) · [Read the TShark export](dns-spelling.tsv) · [Inspect the Python generator](dns-spelling.py)

## How I matched the replies

I compared the spelling in each question, matched the transaction ID and checked that the client and resolver ports reversed in each reply. The workstation is `192.0.2.10`. Both questions went to `192.0.2.53` on UDP port 53.

| Frame | Elapsed | DNS ID | Observation |
| --- | --- | --- | --- |
| 1 | 0.000 s | `0x4101` | Client port 53101 asks for the IPv4 address of `ordres.example`. |
| 2 | 0.012 s | `0x4101` | Resolver returns NXDOMAIN after 12 ms, with zero answers and an SOA record in the authority section. |
| 3 | 1.500 s | `0x4102` | Client port 53102 asks for `orders.example`. The letters `r` and `e` after the `d` have changed places. |
| 4 | 1.508 s | `0x4102` | Resolver returns one A record, `203.0.113.80`, after 8 ms. |

The 1.488 seconds between frames 2 and 3 are a gap between lookups. Counting that gap as DNS latency would make the resolver look slow.

## Reproduce the finding

Open the PCAP in Wireshark. Apply each display filter separately.

| Question | Wireshark display filter | Frames |
| --- | --- | --- |
| Did the resolver reply twice? | `dns.flags.response == 1` | 2, 4 |
| Which question produced the error? | `dns.qry.name == "ordres.example"` | 1, 2 |
| Which reply says the name does not exist? | `dns.flags.response == 1 && dns.flags.rcode == 3` | 2 |
| Which name returned the expected address? | `dns.qry.name == "orders.example" && dns.a == 203.0.113.80` | 4 |
| Did the client connect to that address? | `ip.addr == 203.0.113.80` | None |

The last filter checks IP endpoints. The address in frame 4 is inside the DNS answer. No packet in this sample shows a connection to that address.

## Support handoff

**Keep the ticket open pending a retest.** Compare the saved link against the approved address. A transposition in the bookmark is plausible, but the packets cannot identify the source of the first spelling. A stale application link could generate the same query. If the approved address opens, update the link and confirm with the user. If it resolves but the page still fails, capture the browser error and check the connection and TLS handshake next. Two replies alone cannot establish the overall health of DNS.

## Evidence and boundaries

This is an offline exercise. All names, addresses and timings are invented. The PCAP contains no workplace traffic. The generator builds the frames locally without querying a DNS server. The TShark 4.6.4 export includes the response pairings and timings. All four IPv4 and UDP checksums passed with verification enabled.

To compare the downloaded file or create a fresh copy, use Python 3.9 or later in the folder containing these files. The generator refuses to overwrite existing files.

```text
python dns-spelling.py --check dns-spelling.pcap
python dns-spelling.py --write rebuilt.pcap
tshark -n -r rebuilt.pcap -T fields -e frame.number -e dns.qry.name -e dns.flags.rcode -e dns.a -e dns.response_to -e dns.time
```

Expected PCAP size is 472 bytes. SHA-256 is `9ed953de2c5ce614be4d77ac67e895f443e15e40b4deee74ec83dac7a205f5f5`.

[Wireshark DNS fields](https://www.wireshark.org/docs/dfref/d/dns.html) · [RFC 2308 on negative DNS answers](https://www.rfc-editor.org/rfc/rfc2308.html) · [RFC 5737 documentation addresses](https://www.rfc-editor.org/rfc/rfc5737.html) · [RFC 2606 reserved names](https://www.rfc-editor.org/rfc/rfc2606.html)
