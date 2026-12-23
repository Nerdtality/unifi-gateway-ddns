# Cloudflare DDNS for UniFi gateways

Keep Cloudflare DNS records pointed at your UniFi gateway: IPv4, IPv6 or both, on any WAN. Useful for reaching a VPN server, such as WireGuard, that runs on the gateway.

It runs [timothymiller/cloudflare-ddns](https://github.com/timothymiller/cloudflare-ddns) directly on the gateway as a normal service, with no containers.

- Checks your addresses every 5 minutes
- Can give each WAN its own hostname
- Updates the program every week unless you say no, and keeps the current version if the new one fails its test
- Runs the program as a limited user, not `root`

> Unofficial, and not supported by Ubiquiti. Use it at your own risk.

## Install

**1. Create a Cloudflare API token.** Go to **My Profile > API Tokens > Create Token > Create Custom Token**. Under **Zone Resources**, include only your domain, and add these permissions:

- **Zone > DNS > Edit**
- **Zone > Zone > Read**

**2. Turn off anything else that updates the same hostname,** including its entry in UniFi's Dynamic DNS settings. Otherwise they will overwrite each other.

**3. Connect to the gateway over SSH as `root` and run:**

```sh
curl -fsSL https://raw.githubusercontent.com/Nerdtality/unifi-gateway-ddns/main/unifi-ddns.sh | bash -s install
```

**4. Answer the questions:**

| Question | Answer |
|---|---|
| Cloudflare API token | Paste it. Nothing shows as you paste. |
| Hostname | The name to update, such as `vpn.example.com` |
| Which addresses | IPv4 and IPv6, IPv4 only, or IPv6 only |
| Which WAN | Only asked if more than one is connected. Otherwise it shows the one it found. See [More than one WAN](#more-than-one-wan). |
| Add another hostname | `y` to add more, or Enter to finish |
| Weekly updates | Press Enter to check for program updates every week and install them automatically, or `n` to do it yourself |

It tests your answers and installs only if the test finds the right addresses. It worked if it ends with `INSTALLED`.

The script manages all records of the chosen type for each hostname and removes duplicates. Records are set to **DNS only**, because Cloudflare's normal proxy does not carry WireGuard.

## Commands

The script saves itself on the gateway, so after installing you can run:

| Command | What it does |
|---|---|
| `/data/unifi-ddns.sh status` | Shows the service, settings and recent log |
| `/data/unifi-ddns.sh config` | Changes the hostnames, IPv4/IPv6, WAN or token |
| `/data/unifi-ddns.sh update` | Installs a new version of the program if there is one |
| `/data/unifi-ddns.sh auto-update off` | Stops the weekly updates. `on` starts them again. |
| `/data/unifi-ddns.sh install` | Repairs the installation, using your saved settings |
| `/data/unifi-ddns.sh uninstall` | Removes everything, including the saved token |

You can also uninstall with one line:

```sh
curl -fsSL https://raw.githubusercontent.com/Nerdtality/unifi-gateway-ddns/main/unifi-ddns.sh | bash -s uninstall
```

Uninstalling leaves your DNS records as they are. Delete the API token in Cloudflare if nothing else uses it.

## After a UniFi firmware update

An update may remove the service. If `status` does not show `active`, run:

```sh
/data/unifi-ddns.sh install
```

If that file is gone too, use the one-line install again.

## More than one WAN

The script lists the WAN connections it finds, with their addresses.

- **Press Enter** to follow whichever WAN is active. After a failover, the hostname moves to the other WAN at the next check. Use this for a single hostname.
- **Type a WAN's name,** such as `eth8`, to always use that one.
- **For a hostname on each WAN,** choose the first WAN, answer `y` to add another hostname, then choose the second WAN.

One hostname cannot hold the addresses of two WANs at once.

> Choosing between WANs has only been tested with a simulated gateway, not with two real connections.

A WAN must be connected while you set it up. Your ISP must also give it a public address. Behind CGNAT, the record is updated but incoming connections still won't reach you over IPv4.

## Supported devices

It needs a UniFi gateway with an arm64 processor, UniFi OS 4 or later, and SSH.

| Device | Status |
|---|---|
| Dream Machine Pro | Tested on UniFi OS firmware 6.1.12 |
| Other UniFi OS gateways, such as Dream Machine SE and Pro Max, Dream Router and Cloud Gateway | Should work, not tested |
| Cloud Key, UNVR and other devices that are not your gateway | Don't use. Their IPv6 address is not your gateway's. |
| Older USG models | Not supported |

If you try it on another gateway, please open an issue and say how it went.

## Using it with WireGuard

- Use the hostname as the client's endpoint, for example `vpn.example.com:51820`.
- For IPv6, check that UniFi's **Allow WireGuard VPNs** firewall rule has **IP Version** set to **Both**.
- A client uses one address at a time and may choose IPv4 even when IPv6 is available. To make a client use IPv6, give it a hostname set to **IPv6 only**. It won't connect from networks without IPv6.
- To see which one a client chose, run `wg show` on the gateway and look at `endpoint`. An address in `[brackets]` is IPv6.

## Security

- The token is stored in `/data/cloudflare-ddns.env`, which only `root` can read. Limit it to one domain.
- Weekly updates install whatever the cloudflare-ddns project publishes, without anyone reviewing it first. The limited user reduces the risk but does not remove it: a bad version could still misuse your token. The project recommends choosing versions yourself, which you can do by answering `n` during setup, or later with `auto-update off`.
- Weekly updates never change this script. To update it, run the one-line install again.

## Why not UniFi's built-in Dynamic DNS?

UniFi's updater sent its requests over IPv4 in our testing, so the IPv6 record was not updated. Running a DDNS tool on another device doesn't work for IPv6 either, because every device has its own IPv6 address.

## Tests

`bash test.sh` runs every command on any computer, using real downloads and a simulated gateway.

## Credits

The DDNS program is [cloudflare-ddns](https://github.com/timothymiller/cloudflare-ddns) by [Timothy Miller](https://github.com/timothymiller) and its contributors. It does the real work of finding your addresses and updating Cloudflare. This project only installs it on UniFi gateways and keeps it updated, and is not affiliated with it.

## License

This installer is licensed under [MIT](LICENSE). cloudflare-ddns is a separate project under its own license (GPL-3.0).
