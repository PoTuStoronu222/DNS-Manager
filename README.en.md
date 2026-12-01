<div align="center">

[Русский](https://github.com/PoTuStoronu222/DNS-Manager#readme) · **English**

<img src="docs/readme/banner.png" alt="DNS Manager — secure DNS for OpenWrt" width="100%">

Choose servers and profiles, check DNS, and manage network settings.

[![OpenWrt](https://img.shields.io/badge/OpenWrt-168a4a?style=flat-square&logo=openwrt&logoColor=white)](https://openwrt.org/)
[![LuCI](https://img.shields.io/badge/Interface-LuCI-168a4a?style=flat-square)](#dns-manager-tabs)
[![DNS over HTTPS](https://img.shields.io/badge/DNS-over_HTTPS-168a4a?style=flat-square)](#engines-and-servers)
[![DNSCrypt](https://img.shields.io/badge/DNSCrypt-Proxy_2-168a4a?style=flat-square)](#engines-and-servers)
[![License](https://img.shields.io/badge/License-Apache_2.0-168a4a?style=flat-square)](LICENSE)

[Installation](#installation) · [Features](#features) · [Engines](#engines-and-servers) · [Diagnostics](#diagnostics)

[![Stars](https://img.shields.io/github/stars/PoTuStoronu222/DNS-Manager?style=flat-square&label=GitHub%20Stars&color=168a4a)](https://github.com/PoTuStoronu222/DNS-Manager/stargazers)
[![Support the author](https://img.shields.io/badge/Support_the_author-CloudTips-168a4a?style=flat-square)](https://pay.cloudtips.ru/p/4b34af49)

</div>

---

### Features

- **Two engines** — HTTPS DNS Proxy and DNSCrypt Proxy 2 are installed when selected.
- **DNS catalog** — browse categories, test servers and choose a set manually.
- **Profiles and devices** — choose DNS by purpose; HTTPS DNS Proxy supports separate slots and device assignments.
- **Monitoring and recovery** — periodic DNS checks and background operations that continue after leaving the page.
- **Network settings** — forced DNS, cache options and separate DNS selection for Russian and CIS websites.

> Switching engines resets profiles, slots and device assignments. LuCI displays a warning before applying the change.

## Installation

![Installation, opening LuCI, checking and applying DNS](docs/readme/setup-flow-en.gif)

Connect to the router over SSH:

```sh
wget -O /tmp/dns-manager-luci.sh https://raw.githubusercontent.com/PoTuStoronu222/DNS-Manager/main/dns-manager-luci.sh && DNS_MANAGER_SOURCE_REF=main sh /tmp/dns-manager-luci.sh install
```

When upgrading from an older version for the first time, run the same installation command over the existing installation. It updates the backend and LuCI, moves DNS checks to cron and does not select a new DNS profile. The old LuCI updater may be unable to download the new installer because of a file size limit, so use the SSH command above for the first upgrade.

The `apk` and `opkg` package managers are supported. After installation, open **LuCI → Services → DNS Manager**, select an engine and configure DNS. A profile is not applied automatically.

## Engines and servers

![Example DNS request through dnsmasq and DNS over HTTPS](docs/readme/dns-flow-en.gif)

The diagram shows a request over DoH. Devices send queries to the router's DNS; dnsmasq forwards them to the selected secure DNS service. With DNSCrypt Proxy 2, the connection to the server can use DNSCrypt or DoH.

| | HTTPS DNS Proxy | DNSCrypt Proxy 2 |
|---|---|---|
| **Protocols** | DNS over HTTPS | DNSCrypt and DNS over HTTPS |
| **Servers** | Up to six separate slots | A manually selected set of up to six servers or automatic selection from the official catalog |
| **Device selection** | Assignment to a separate slot | One shared set for the router |
| **Server selection** | Slot settings and profiles | Native DNSCrypt strategies and profiles |

- **HTTPS DNS Proxy** uses DNS over HTTPS (DoH). It supports up to six slots and device-to-slot assignments.
- **DNSCrypt Proxy 2** uses one process and a shared set of servers. It supports both DNSCrypt and DoH. You can select a protocol and a selection strategy and manually choose up to six servers. List order alone does not determine priority. For the “No filtering” profile, you can enable automatic selection from the official catalog: DNSCrypt checks servers and selects those available; Moscow servers are excluded.

**How a DNSCrypt Proxy 2 request works**

![DNS request through dnsmasq and DNSCrypt Proxy 2 to the selected server](docs/readme/dnscrypt-flow-en.gif)

The router's DNS receives the request, and DNSCrypt Proxy 2 automatically selects an available server from the set according to the chosen strategy. DNSCrypt or DoH is used between the proxy and the server. Device assignments to separate slots are available with HTTPS DNS Proxy.

In the catalog, you can select a protocol and category, test an individual server or a selected group, and add servers to the set. Group tests can be stopped. The “All DNS” section has a country filter; variants from the same provider are grouped together. The built-in catalog contains entries from various sources, including server operators. When automatic selection is enabled, DNSCrypt uses the [official public resolvers catalog](https://github.com/DNSCrypt/dnscrypt-resolvers/blob/master/v3/public-resolvers.md) and verifies its signature. A catalog entry does not guarantee that a server is reachable on a particular network.

Profiles select available servers by purpose: no filtering, threat protection, privacy, ad blocking, family filtering, DNSSEC or geoblock bypass. The set depends on the selected protocol and test results. DNS Manager works at the DNS level and does not replace a VPN or DPI bypass tools.

## DNS Manager tabs

| Tab | Features |
|---|---|
| **Overview** | System, DNS and component status, version checks and updates. |
| **Secure DNS** | Engine and profile selection, and DNS for Russian and CIS websites. |
| **DNS slots / DNS servers** | Configure individual DoH slots or the shared DNSCrypt set. |
| **Devices** | Assign devices to DoH slots with HTTPS DNS Proxy. |
| **Network** | DNS checks, forced DNS, cache and other network settings. |
| **Time** | Choose system time servers. |
| **DNS catalog** | Categories, server search, tests and manual selection. |
| **Log** | Separate DNS query and error/event sections; domain search and grouping of repeated entries. |

## Checks and regional settings

![DNS checks and automatic replacement in HTTPS DNS Proxy](docs/readme/watchdog-actions-en.gif)

The diagram shows an example of automatic replacement in HTTPS DNS Proxy mode.

In HTTPS DNS Proxy, you can enable periodic slot checks and automatic replacement. In DNSCrypt Proxy 2, DNSCrypt itself selects an available server from the current set; the check reports DNS status and does not change the profile during a general outage. Periodic checks run through cron.

If DNSCrypt hangs, the check can restart the service while retaining the selected profile; a restart is deferred during a general network outage.

For Russian and CIS websites, you can choose the shared secure DNS, Yandex DNS or the ISP's DNS. Changing the profile does not change this selection. Forced DNS directs ordinary device queries to the router's DNS; when using Steer, the result also depends on its rules.

Regional mode covers the `.ru`, `.su`, `.рф`, `.by` and `.kz` zones and selected domains used by Russian services and marketplaces. Yandex DNS and ISP DNS modes send these queries directly, without the secure DNS engine.

Long operations run in the background: leaving the page should not interrupt an operation. Its status can be viewed after returning to LuCI.

## Bootstrap DNS

![Bootstrap DNS, IP address and DoH connection](docs/readme/bootstrap-flow-en.gif)

The diagram shows a DoH connection. Bootstrap DNS helps resolve the secure DNS server's address before connecting to it. For HTTPS DNS Proxy, you can choose preset sets or add your own IP addresses. The initial query to the bootstrap server is not encrypted as DoH.

For DNSCrypt Proxy 2, LuCI also provides protocol and native server selection strategy options, along with network and cache settings. In “DNSCrypt only” mode, DNSCrypt protocol servers are used; DoH servers can be viewed in the catalog but cannot be added to that set.

## Forced DNS

Forced DNS directs ordinary device DNS queries to the router's DNS. The bypass restriction setting also blocks outgoing DoT on port 853, but does not guarantee that arbitrary DoH over HTTPS is blocked. A separate setting can suggest that supporting browsers and devices use the router's DNS.

When used with Steer, the DNS route depends on its rules and selected mode. If Steer intercepts device queries before DNS Manager's rules, device assignments to separate DoH slots may not apply. DNS encryption does not mean requests automatically pass through a VPN.

## Recovery and removal

![Applying and checking the configuration](docs/readme/apply-flow-en.gif)

The diagram illustrates the general application process; recovery actions depend on the selected operation.

Buttons for restoring standard DNS and removing DNS Manager are available in the interface. Read the warnings carefully when switching engines or resetting: selected profiles and assignments may be removed.

## Diagnostics

In **Log**, DNS query logging is enabled separately. Search and grouping use the last 10,000 available entries and show up to 160 results; older entries may be missing because log size is limited. The temporary DNSCrypt log is cleared after a reboot.

```sh
nslookup example.com 127.0.0.1
logread -e dns-manager
```

In DNSCrypt mode, the local proxy uses port `5053`, while devices use `dnsmasq` on port `53`.

---

## License and security

**License:** [Apache License 2.0](LICENSE) · Author: **PoTuStoronu222** · [Attribution notice](NOTICE). Third-party components are distributed under their own licenses.

**Security:** [report a vulnerability privately through GitHub](https://github.com/PoTuStoronu222/DNS-Manager/security/advisories) by selecting **Report a vulnerability**. See the [security policy](SECURITY.md) for details.

<div align="center">
  <sub>DNS Manager · OpenWrt · LuCI</sub>
</div>
