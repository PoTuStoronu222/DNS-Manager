<div align="center">

[Русский](README.md) · **English** · [Project website](https://potustoronu222.github.io/DNS-Manager/en/)

# DNS Manager for OpenWrt

HTTPS DNS Proxy, DNSCrypt Proxy 2, and AdGuard dnsproxy in LuCI: choose resolvers, configure DNS for your devices, and see how the router handles queries.

</div>

[Quick start](#quick-start) · [Installation](#installation) · [Updates](#updates) · [Engines](#engines-and-profiles) · [Catalog](#dns-catalog) · [Log](#logs-and-diagnostics)

![DNS Manager in LuCI: DNS status, the path to a resolver, and a cached response](docs/readme/luci-overview-en.gif)

*The LuCI demos use sample data. Labels in the recordings are translated for this guide.*

## Quick start

1. If DNS Manager is not installed yet, start with [Installation](#installation). Then open **LuCI → Services → DNS Manager**.
2. On the **Secure DNS** tab, choose an engine, then select a profile or your own server set. With AdGuard dnsproxy, install any required packages separately and apply the chosen set. Opening the settings does not change DNS.
3. Apply your settings. On **Secure DNS**, choose **Check current DNS** for HTTPS DNS Proxy or **Check DNS** for DNSCrypt Proxy 2, or **Check DNS now** for active AdGuard dnsproxy. See service status on **Overview** and query entries on **Log** if query logging is enabled.

![Installation, opening LuCI, selecting DNS, and checking the result](docs/readme/setup-flow-en.gif)

## Installation

Connect to your OpenWrt router over SSH as `root`. You can also copy the command from the [installation page](https://potustoronu222.github.io/DNS-Manager/en/install/):

```sh
wget -O /tmp/dns-manager-luci.sh https://raw.githubusercontent.com/PoTuStoronu222/DNS-Manager/main/dns-manager-luci.sh && DNS_MANAGER_SOURCE_REF=main sh /tmp/dns-manager-luci.sh install
```

The installer supports `apk` and `opkg`. It installs LuCI if needed. If the DNS engine package is missing, it is installed when you select the engine and confirm. AdGuard dnsproxy requires the `dnsproxy` and `bind-dig` packages; installing them does not switch the active DNS. Profile settings are applied separately.

## Updates

Go to **Overview → Versions**, check for updates, and use the update button offered there. The manager update button updates DNS Manager, LuCI, and the built-in catalog. Use **Update DNS engine** for the engine package. When the DNSCrypt catalog appears in the versions list, **Check for updates** also starts refreshing this signed list. If an older LuCI interface cannot download the new installer, run the **Installation** command over the existing installation. This does not select a new DNS profile.

Long-running jobs execute on the router. You can leave the page and return to check their status in LuCI. When a LuCI update succeeds, the tab that started it reloads the new interface if it is still active and visible. Otherwise, refresh manually if needed.

## Engines and profiles

![Query from a device through dnsmasq and HTTPS DNS Proxy to a DoH resolver](docs/readme/dns-flow-en.gif)

| | HTTPS DNS Proxy | DNSCrypt Proxy 2 | AdGuard dnsproxy |
|---|---|---|---|
| Connection to resolver | DNS-over-HTTPS (DoH) | DNSCrypt or DoH | DoH for preset profiles; custom sets accept other protocols |
| Server set | Up to six separate DoH slots | One shared set: up to six manually selected servers, or automatic selection with the No filtering profile | Up to six servers in a shared set with routing options |
| Device assignments | One or more available slots | No individual assignments or separate slots: queries to the router's DNS use the shared set | Slots explicitly enabled for devices only |
| Server selection | Slot and profile settings | Native DNSCrypt strategy; list order alone does not set priority | Load balancing or parallel queries |

**HTTPS DNS Proxy.** With parallel querying (`allservers`) enabled, dnsmasq sends an uncached query to all eligible servers and returns the first response. This is a dnsmasq setting, not a server health check or a DNSCrypt strategy.

Six main profiles select servers for a purpose: no filtering, threat protection, privacy, ad blocking, family filtering, or geoblock bypass. Additional selection of DNS servers with signature validation is available in HTTPS DNS Proxy and DNSCrypt Proxy 2. The result depends on the protocol and which servers are reachable from your network. DNS Manager operates at the DNS layer; it does not replace a VPN or DPI bypass tools.

![Query from a device through dnsmasq and DNSCrypt Proxy 2 to a DNSCrypt or DoH resolver](docs/readme/dnscrypt-flow-en.gif)

In **DNSCrypt Proxy 2**, **DNSCrypt and DoH** allows both protocols; **DNSCrypt only** excludes DoH. The strategy, such as **Smart selection** or **Fastest**, controls how DNSCrypt Proxy 2 picks among available servers. Protocol and strategy are saved when you apply the profile or server set. Profile badges count catalog entries, not servers that are currently responding.

Automatic selection in the **No filtering** profile uses the [signed DNSCrypt public resolver catalog](https://github.com/DNSCrypt/dnscrypt-resolvers/blob/master/v3/public-resolvers.md). It excludes four specific entries: `dnscry.pt-moscow-ipv4`, `dnscry.pt-moscow-ipv6`, `dnscry.pt-doh-moscow-ipv4`, and `dnscry.pt-doh-moscow-ipv6`. This is not a city or country filter. When automatic selection is on, LuCI does not show the full list of responding servers.

**AdGuard dnsproxy** is a separate DNS proxy (not AdGuard Home). Preset profiles use DoH from the catalog; a **Custom set** accepts up to six UDP, TCP, DoH, DoT, DoQ, DoH3 addresses or supported DNS stamps, including DNSCrypt. Accepting these formats does not guarantee that every protocol or IPv6 is reachable on your network: connectivity depends on the package version and network. Ordinary UDP/TCP are not encrypted. **Load balancing** distributes queries; **Parallel** uses the first response.

> Changing engines resets the profile, slots, and device assignments. LuCI warns you before applying the change.

## LuCI tabs

| Tab | What you'll find |
|---|---|
| **Overview** | Service status, DNS query flow, versions, and updates. |
| **Secure DNS** | Engine and profile; separate regional DNS in HTTPS DNS Proxy and DNSCrypt Proxy 2. |
| **DNS servers** | Individual DoH slots, the shared DNSCrypt set, or the AdGuard dnsproxy set and routes. |
| **Devices** | Assignments to available HTTPS DNS Proxy or AdGuard dnsproxy slots; DNSCrypt provides a device list without individual DNS settings. |
| **Network** | Checks, domain diagnostics, port 53, caching, and engine-specific DNS settings. |
| **Time** | System time servers. |
| **DNS catalog** | Resolver search, filters, testing, and manual selection. |
| **Log** | DNS queries separate from events and errors. |

### System: connectivity and resource usage

![System card showing connectivity, ping, and smooth CPU and memory meter updates](docs/readme/luci-system-en.gif)

On **Overview**, the **System** card checks connectivity from the router when opened and about every **5 seconds** while visible. Ping uses IP addresses and tries an alternate address if the first does not reply. Latency is shown with up to one decimal place. The gently pulsing green indicator means connectivity was confirmed; it does not represent live traffic. If there are no replies, LuCI shows that reachability could not be confirmed, not that the internet is down. This check does not measure website or DNS availability.

CPU and memory use one request about every **5 seconds**. The meters ease to the new readings without flashing the numbers, and follow the system’s reduced-motion preference.

## DNS catalog

![Filtering DNS resolvers by country in LuCI](docs/readme/luci-catalog-en.gif)

The catalog lets you filter servers, test one server or a group, and stop group tests. Testing does not change the active DNS settings. **All DNS** has a country filter and groups variants from the same provider. When DNSCrypt Proxy 2 or AdGuard dnsproxy is active, the catalog lets you select a protocol (DoH or DNSCrypt). In DNSCrypt Proxy 2’s **DNSCrypt only** mode, you can view DoH entries but cannot add them to your server set.

In the HTTPS DNS Proxy panel, choose parallel or ordered dnsmasq forwarding. Ordered mode tries eligible upstreams in configuration order; cache, regional routing, and per-domain rules are unchanged. Changing mode restarts dnsmasq and verifies DNS resolution.

For HTTPS DNS Proxy, on the DNS Servers tab, drag slots 1–6 by a free area of the card (its top row on touchscreens) (or use Up/Down on a focused handle), then apply the order. The first eligible upstream for general queries is tried first in ordered mode. Slot IDs, device assignments, per-domain routes, and the separate RU slot do not change. If the upstream list is unchanged, the order is saved without restarting dnsmasq.

Next to the country filter, sort DNS servers by latency or availability, or show only responding servers. Sorting applies to the full filtered catalog before pagination, using the active engine’s last measurement. An unmeasured server is never treated as a fast server. AdGuard dnsproxy catalog test results are stored for the current interface session and do not change the applied set.

## Checks and recovery

![Scheduled check and replacement of an unavailable DoH server](docs/readme/watchdog-actions-en.gif)

Configure HTTPS DNS Proxy and DNSCrypt Proxy 2 scheduled checks in **Network → Network tuning**. They run through `cron` and are separate from one-off checks and catalog tests.

- **HTTPS DNS Proxy.** You can enable checks without automatic replacement. If replacement is enabled and failures repeat, DNS Manager first looks for a replacement in the same category. It does not replace custom or system DoH servers, and avoids replacing servers blindly when several active servers fail together.
- **DNSCrypt Proxy 2.** The engine chooses among available resolvers. After repeated failures, the check may restart the service if the network is up, without changing the profile. There is no per-slot automatic replacement.
- **AdGuard dnsproxy.** Enable automatic checks in the engine panel to check the router DNS and dnsproxy over UDP and TCP every five minutes. These checks do not change servers.

For DNSCrypt Proxy 2, **Network → DNSCrypt settings** has a separate **Update DNSCrypt catalog daily** option (03:17 router time). It refreshes the signed list displayed in LuCI, not the selected servers or profile. DNSCrypt’s own signed-list refresh in automatic-selection or relay mode is a separate mechanism.

![Applying settings and verifying the result](docs/readme/apply-flow-en.gif)

LuCI shows progress and the verification result. Recovery and removal are separate actions. Before confirming, check which settings, profiles, or assignments will be reset.

## Regional and bootstrap DNS

With HTTPS DNS Proxy or DNSCrypt Proxy 2, for `.ru`, `.su`, `.рф`, `.by`, `.kz`, and selected domains used by Russian services, you can keep the shared secure DNS, choose Yandex DNS, or use your ISP's DNS. The last two options send those queries directly, without encryption by the DNS engine. Changing the profile does not change this setting.

![Initial DNS lookup to get the DoH resolver's IP address](docs/readme/bootstrap-flow-en.gif)

**Bootstrap DNS** finds a DoH server's IP address before the secure connection is established. With HTTPS DNS Proxy, you can choose presets or enter your own IP addresses. These initial lookups are not encrypted with DoH. Changing bootstrap DNS does not change the DNS profile.

## Forced DNS

- DNS interception sends ordinary device queries to the router's DNS on port **53**, over **TCP and UDP**.
- A separate bypass restriction rejects LAN → WAN connections on port **853**: **TCP** for DoT and **UDP** for DoQ. The HTTPS DNS Proxy interface exposes this as a separate setting. It does not block arbitrary DoH over HTTPS on port **443**. Built-in HTTPS DNS Proxy rules or rules from another service may block port 853 independently.
- The hint that asks compatible browsers and devices to use the router's DNS is a separate option. It does not override manual client settings.
- If Steer or another service intercepts a query first, its rules also affect the route. Individual assignments to HTTPS DNS Proxy or AdGuard dnsproxy slots may then not apply. DNS encryption does not route queries through a VPN by itself.

For HTTPS DNS Proxy, open **DNS servers → Domains via DNS N**. By default, the slot is used only for the listed domains and their subdomains. Enable **Also use for ordinary queries** to include the slot in the default pool as well. The manager refuses to leave the default pool empty.

For AdGuard dnsproxy, use **DNS servers** to configure domains, ordinary-query use, and device availability for each slot. At least one shared DNS server is required. Enabling device availability creates a separate local process; assign the available slot on **Devices** once the running engine state is confirmed. Domain rules take priority. Dragging cards only changes list appearance, not DNS priority. Remove existing device assignments before changing the set or routes; separate processes depend on available memory.

**Network → Local DNS names** lets you add A (IPv4), AAAA (IPv6), and CNAME (alias) records. A short name gets a `.lan` suffix; an alias points to an existing saved local A/AAAA name, and CNAME validation requires `bind-dig`. The router’s dnsmasq serves these records with any of the three engines, but a separate DNS listener or external resolver may not know them.

## Logs and diagnostics

**Log → DNS queries** shows incoming dnsmasq queries and DNSCrypt records in one timeline when both logs are enabled. These records are independent: the app does not match resolver replies to devices by domain or timestamp. For all three engines, use **Network → DNS log → Log DNS queries**. The Overview map uses both sources without a source selector. Names come from the router’s current DHCP and IPv4/IPv6 neighbor data; unknown or ambiguous names fall back to IP addresses. Queries that bypass dnsmasq cannot be attributed to a device.

![Filtering the LuCI query log by operator, resolver, and cached replies](docs/readme/luci-journal-en.gif)

Query logging must be enabled separately. Domain search (partial match) or exact client IPv4/IPv6 search and grouping use the last 10,000 available entries per source and show up to 160 results. The actual history depends on log size; the temporary DNSCrypt log is cleared on reboot. Result and source filters narrow only the loaded rows, without changing the raw log. **Hide clients** hides client identities and the raw lines in the DNS queries view. Domains, sources, and the separate events tab are unchanged; it does not erase the router log.

In the DNSCrypt query log, the source filter groups known resolvers by operator and separates cache and local responses. Choose a specific server within its group; expand its row to see its original ID. Unknown names are left as logged. With HTTPS DNS Proxy and AdGuard dnsproxy, a dnsmasq entry records a received query, not which upstream resolver answered. Queries bypassing dnsmasq do not appear as incoming entries in this log.

| Source | How to read an entry |
|---|---|
| **dnsmasq** | “Query received” means the query reached dnsmasq. This log does not measure response time, so it has no latency column. |
| **DNSCrypt Proxy 2** | An entry may include a result, latency, resolver, or cache marker. A `127.0.0.1` address between components does not identify the original device. |

Domain diagnostics ask the router’s DNS listener for an **A**, **AAAA**, **CNAME**, **MX**, **TXT**, **HTTPS**, or **SVCB** record and show configuration hints, including Steer rules. Record types other than A and AAAA require the `bind-dig` package. When an IP address is entered, **PTR** shows local device-name information rather than querying an external resolver. These are DNS record types, not tests of DoH3 or DoQ. They do not prove which upstream resolver answered or which path a specific client's query will take. The **DNS · port 53** panel lists listeners and detected redirect rules separately: a rule alone does not show that traffic used it.

For a basic check over SSH:

```sh
nslookup example.com 127.0.0.1
logread -e dns-manager
```

In DNSCrypt mode, the local proxy uses port `5053`; clients normally query `dnsmasq` on port `53`.

## Author and support

By [PoTuStoronu222](https://github.com/PoTuStoronu222) · [Support the author](https://pay.cloudtips.ru/p/4b34af49) · [Star the project on GitHub](https://github.com/PoTuStoronu222/DNS-Manager)

[Apache License 2.0](LICENSE) · [Attribution](NOTICE). Third-party components have their own licenses. [Report vulnerabilities privately through GitHub](https://github.com/PoTuStoronu222/DNS-Manager/security/advisories); see the [security policy](SECURITY.md) for details.
