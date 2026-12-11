<div align="center">

[Русский](README.md) · **English**

# DNS Manager for OpenWrt

DNS-over-HTTPS and DNSCrypt in LuCI: choose resolvers, configure DNS for your devices, and see how the router handles queries.

</div>

[Quick start](#quick-start) · [Installation](#installation) · [Updates](#updates) · [Engines](#engines-and-profiles) · [Catalog](#dns-catalog) · [Log](#logs-and-diagnostics)

![DNS Manager in LuCI: DNS status, the path to a resolver, and a cached response](docs/readme/luci-overview.gif)

*The LuCI demos show the Russian interface with sample data.*

## Quick start

1. Open **LuCI → Services → DNS Manager**.
2. On the **Secure DNS** tab, choose an engine, then select a profile or your own server set. Switching the engine does not apply a profile.
3. Apply your settings and run a DNS check. Check service status on **Overview**, or open **Log** to see queries if logging is enabled.

![Installation, opening LuCI, selecting DNS, and checking the result](docs/readme/setup-flow-en.gif)

## Installation

Connect to your OpenWrt router over SSH as `root` and run:

```sh
wget -O /tmp/dns-manager-luci.sh https://raw.githubusercontent.com/PoTuStoronu222/DNS-Manager/main/dns-manager-luci.sh && DNS_MANAGER_SOURCE_REF=main sh /tmp/dns-manager-luci.sh install
```

The installer supports `apk` and `opkg`. It installs LuCI if needed. If the DNS engine package is not already installed, it is installed when you select the engine; profile settings are applied separately.

## Updates

Go to **Overview → Versions**, check for updates, and use the update button offered there. The manager update button updates DNS Manager, LuCI, and the built-in catalog. Use the separate update button for the DNS engine package. If an older LuCI interface cannot download the new installer, run the **Installation** command over the existing installation. This does not select a new DNS profile.

Long-running jobs execute on the router. You can leave the page and return to check their status in LuCI. When a LuCI update succeeds, the tab that started it reloads the new interface if it is still active and visible. Otherwise, refresh manually if needed.

## Engines and profiles

![Query from a device through dnsmasq and HTTPS DNS Proxy to a DoH resolver](docs/readme/dns-flow-en.gif)

| | HTTPS DNS Proxy | DNSCrypt Proxy 2 |
|---|---|---|
| Connection to resolver | DNS-over-HTTPS (DoH) | DNSCrypt or DoH |
| Server set | Up to six separate DoH slots | One shared set: up to six manually selected servers, or automatic selection with the No filtering profile |
| Device assignments | Assign a device to a separate slot | No separate slots |
| Server selection | Slot and profile settings | Native DNSCrypt strategy; list order alone does not set priority |

Profiles select servers for a purpose: no filtering, threat protection, privacy, ad blocking, family filtering, DNSSEC, or geoblock bypass. The result depends on the protocol and which servers are reachable from your network. DNS Manager operates at the DNS layer; it does not replace a VPN or DPI bypass tools.

![DNSCrypt Proxy 2 selecting a resolver from the shared set](docs/readme/dnscrypt-flow-en.gif)

Automatic selection in the **No filtering** profile uses the [signed DNSCrypt public resolver catalog](https://github.com/DNSCrypt/dnscrypt-resolvers/blob/master/v3/public-resolvers.md). It excludes four specific entries: `dnscry.pt-moscow-ipv4`, `dnscry.pt-moscow-ipv6`, `dnscry.pt-doh-moscow-ipv4`, and `dnscry.pt-doh-moscow-ipv6`. This is not a city or country filter.

> Changing engines resets the profile, slots, and device assignments. LuCI warns you before applying the change.

## LuCI tabs

| Tab | What you'll find |
|---|---|
| **Overview** | Service status, DNS query flow, versions, and updates. |
| **Secure DNS** | Engine, profile, and DNS for Russian and CIS websites. |
| **DNS servers** | Individual DoH slots or the shared DNSCrypt server set. |
| **Devices** | Assignments to HTTPS DNS Proxy slots. |
| **Network** | Checks, domain diagnostics, port 53, caching, and engine-specific DNS settings. |
| **Time** | System time servers. |
| **DNS catalog** | Resolver search, filters, testing, and manual selection. |
| **Log** | DNS queries separate from events and errors. |

## DNS catalog

![Filtering DNS resolvers by country in LuCI](docs/readme/luci-catalog.gif)

The catalog lets you filter servers, test one server or a group, and stop group tests. **All DNS** has a country filter and groups variants from the same provider. When DNSCrypt Proxy 2 is active, the catalog lets you select a protocol. In **DNSCrypt only** mode, you can view DoH entries but cannot add them to your server set.

## Checks and recovery

![Scheduled check and replacement of an unavailable DoH server](docs/readme/watchdog-actions-en.gif)

Scheduled checks run through `cron`. In **HTTPS DNS Proxy**, slot checks and automatic replacement are separate settings. An overall network outage should not trigger server replacement. In **DNSCrypt Proxy 2**, the engine selects a working resolver itself. After repeated failures, the check can restart the service if the network is up, without replacing the profile.

![Applying settings and verifying the result](docs/readme/apply-flow-en.gif)

LuCI shows progress and the verification result. Recovery and removal are separate actions. Before confirming, check which settings, profiles, or assignments will be reset.

## Regional and bootstrap DNS

For `.ru`, `.su`, `.рф`, `.by`, `.kz`, and selected domains used by Russian services, you can keep the shared secure DNS, choose Yandex DNS, or use your ISP's DNS. The last two options send those queries directly, without encryption by the DNS engine. Changing the profile does not change this setting.

![Initial DNS lookup to get the DoH resolver's IP address](docs/readme/bootstrap-flow-en.gif)

**Bootstrap DNS** finds a DoH server's IP address before the secure connection is established. With HTTPS DNS Proxy, you can choose presets or enter your own IP addresses. These initial lookups are not encrypted with DoH. Changing bootstrap DNS does not change the DNS profile.

## Forced DNS

- DNS interception sends ordinary device queries to the router's DNS on port **53**, over **TCP and UDP**.
- A separate bypass restriction rejects LAN → WAN connections on port **853**: **TCP** for DoT and **UDP** for DoQ. It works independently of forced DNS and does not block arbitrary DoH over HTTPS on port **443**.
- The hint that asks compatible browsers and devices to use the router's DNS is a separate option. It does not override manual client settings.
- If Steer or another service intercepts a query first, its rules also affect the route. Device assignments to DoH slots may then not apply. DNS encryption does not route queries through a VPN by itself.

## Logs and diagnostics

![Searching DNS queries by domain in the LuCI log](docs/readme/luci-journal.gif)

**DNS queries** and **Events and errors** are separate in **Log**. Query logging must be enabled separately. Domain search and grouping use the last 10,000 available entries and show up to 160 results. The actual history depends on log size; the temporary DNSCrypt log is cleared on reboot.

| Source | How to read an entry |
|---|---|
| **dnsmasq** | “Query received” means the query reached dnsmasq. This log does not measure response time, so it has no latency column. |
| **DNSCrypt Proxy 2** | An entry may include a result, latency, resolver, or cache marker. A `127.0.0.1` address between components does not identify the original device. |

Domain diagnostics run an **A** query from the router and show hints based on configuration, including Steer rules. They do not prove which upstream resolver answered or which path a specific client's query will take. The **DNS · port 53** panel lists listeners and detected redirect rules separately: a rule alone does not show that traffic used it.

For a basic check over SSH:

```sh
nslookup example.com 127.0.0.1
logread -e dns-manager
```

In DNSCrypt mode, the local proxy uses port `5053`; clients normally query `dnsmasq` on port `53`.

## Author and support

By [PoTuStoronu222](https://github.com/PoTuStoronu222) · [Support the author](https://pay.cloudtips.ru/p/4b34af49) · [Star the project on GitHub](https://github.com/PoTuStoronu222/DNS-Manager)

[Apache License 2.0](LICENSE) · [Attribution](NOTICE). Third-party components have their own licenses. [Report vulnerabilities privately through GitHub](https://github.com/PoTuStoronu222/DNS-Manager/security/advisories); see the [security policy](SECURITY.md) for details.
