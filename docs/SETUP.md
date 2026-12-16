# Setup

How to rebuild the server from scratch on a clean Ubuntu Server 24.04. Everything that lives in a `docker-compose.yml` is deployed by Portainer; this doc covers the rest. It rebuilds the setup, not the data: nothing here restores the contents of the Docker volumes.

Run the steps in order. Each section explains what the block does, then gives the commands.

0. [Adapting to your network](#adapting-to-your-network)
1. [Static IP](#static-ip)
2. [Docker](#docker)
3. [Docker log rotation](#docker-log-rotation)
4. [Portainer and stacks](#portainer-and-stacks)
5. [Configure the apps](#configure-the-apps)
6. [Firewall](#firewall)
7. [Key-only SSH](#key-only-ssh)
8. [Disabled services](#disabled-services)
9. [journald size cap](#journald-size-cap)
10. [Scheduled tasks and backups](#scheduled-tasks-and-backups)
11. [Router](#router)
12. [Public apps](#public-apps)

## Adapting to your network

The repo describes one specific home network. To replicate it, fork the repo and replace these values with yours:

| Value here | What it is | Where it's used |
|---|---|---|
| `192.168.78.0/24`, `192.168.78.1` | LAN subnet and router | `infra/docker-compose.yml`, this doc |
| `192.168.78.250` | Server static IP | This doc, the README, DNS records |
| `192.168.78.251` | Pi-hole's own IP on the LAN | `infra/docker-compose.yml`, this doc |
| `192.168.78.2`, `.3`, `.4`, `.25` | Reserved IPs of the devices automati controls | The router |
| `enp1s0` | Server network interface | `infra/docker-compose.yml`, this doc |
| `America/Bogota` | Timezone | `infra` and `watchtower` compose files, `backup/home-backup.sh`, [SCHEDULE.md](SCHEDULE.md) |
| `nufi.com.co` | Domain, managed in Cloudflare | Proxy hosts, tunnel routes, the docs |
| `juanhdzma` | Server user and GitHub account | SSH commands, repository URL |

The `ghcr.io/juanhdzma` images are public, so they can be used as they are.

## Static IP

`/etc/netplan/00-installer-config.yaml`, with `systemd-networkd` as renderer (the Ubuntu Server default). The `infra` stack also uses the interface name `enp1s0` as the parent of its macvlan network.

```yaml
network:
  version: 2
  ethernets:
    enp1s0:
      dhcp4: false
      addresses:
        - 192.168.78.250/24
      routes:
        - to: default
          via: 192.168.78.1
      nameservers:
        addresses:
          - 1.1.1.1
          - 9.9.9.9
```

```sh
sudo netplan apply
```

## Docker

From the Ubuntu repositories.

```sh
sudo apt update
sudo apt install docker.io docker-compose-v2 git
sudo usermod -aG docker $USER
```

Log out and back in so the `docker` group applies.

## Docker log rotation

Without `daemon.json`, the `json-file` driver never rotates container logs. This caps each container at three files of 50 MB.

```sh
sudo tee /etc/docker/daemon.json <<'JSON'
{
  "log-driver": "json-file",
  "log-opts": { "max-size": "50m", "max-file": "3" }
}
JSON
sudo systemctl restart docker
```

It only applies to containers created afterwards, so it goes before Portainer and the stacks.

## Portainer and stacks

Portainer is the only container that isn't deployed as a Portainer stack. Its compose file is [`portainer/docker-compose.yml`](../portainer/docker-compose.yml), and on the server it lives in `~/infra/portainer/`. The folder must be named `portainer` so Compose names the volume `portainer_data`.

```sh
git clone https://github.com/juanhdzma/home-server
cd home-server
docker network create --subnet 172.21.0.0/16 local_network
mkdir -p ~/infra/portainer
cp portainer/docker-compose.yml ~/infra/portainer/
docker compose -f ~/infra/portainer/docker-compose.yml up -d
```

- **`local_network` is created by hand** because Portainer needs it before any stack exists. Every private stack, `infra` included, declares it as external; public apps use `public_network` instead. The `local_network` subnet is fixed because `moni` trusts the proxy headers of that range.
- **The image uses the `alpine` tag** because the default one has no shell or `wget` for the healthcheck.
- **Nginx Proxy Manager reaches it by name** (`portainer:9000`). Only `9443` is published, as direct access that doesn't depend on the proxy.

Then deploy every other folder as a stack, one by one. Start with `infra`: it creates the `vpn_wg` network that `vpn` uses as external, and the `public_network` that public apps use.

### Deploy a stack

1. If the folder has an `example.env`, copy it to `stack.env` in the same folder and fill in the real values. `stack.env` is gitignored, so it stays on your machine. Every variable is required and the deploy fails if one is missing. The `monitoring` keys come from its own hub: see [beszel](#beszel).
2. In Portainer: **Stacks → Add stack → Repository**, and fill in:

   | Field | Value |
   |---|---|
   | Name | The folder name, e.g. `fondi` |
   | Repository URL | `https://github.com/juanhdzma/home-server` |
   | Repository reference | `refs/heads/master` |
   | Compose path | `<folder>/docker-compose.yml`, e.g. `fondi/docker-compose.yml` |
   | Authentication | Off: the repo is public |
   | GitOps updates | Off: stacks are redeployed by hand after a push |
   | Environment variables | **Load variables from .env file** and pick that folder's `stack.env` |

3. **Deploy the stack.** Images come from Docker Hub and GitHub Container Registry, and all of them are public, so no registry credentials are needed.
4. If it needs a domain, publish it as described in [Configure the apps](#configure-the-apps) or [Public apps](#public-apps).

To change a stack later, push the change and use **Pull and redeploy** in Portainer. Its environment variables stay as they were.

The Nginx Proxy Manager admin panel listens only on the server's loopback. It's normally reached at `https://proxy.nufi.com.co`; for the first access on a new server, or if that proxy host breaks, open a tunnel from your machine and go to `http://localhost:8181`:

```sh
ssh -L 8181:localhost:81 juanhdzma@192.168.78.250
```

## Configure the apps

Portainer, Nginx Proxy Manager, wg-easy and beszel create their admin user from the web UI on first access. Do it right after deploying each one, before anyone else on the network can. Pi-hole, libredb and fondi take their password from `ADMIN_PASSWORD` in `stack.env`, and moni takes the hash of its password from `MONI_PASSWORD_HASH`.

### Proxy hosts

Each private web UI gets a proxy host in Nginx Proxy Manager, created as in [Publish a private app](#publish-a-private-app). Containers on `local_network` are reached by name.

| Domain (`.nufi.com.co`) | Scheme | Forward host | Port |
|---|---|---|---|
| `proxy` | `http` | `127.0.0.1` | `81` |
| `portainer` | `http` | `portainer` | `9000` |
| `dns` | `https` | `dns` | `443` |
| `router` | `https` | `192.168.78.1` | `443` |
| `vpn` | `http` | `wg-easy` | `51821` |
| `monitoring` | `http` | `beszel` | `8090` |
| `watchtower` | `http` | `watchtower` | `8080` |
| `dbms` | `http` | `libredb` | `3000` |
| `automati` | `http` | `automati` | `8000` |
| `fondi` | `http` | `fondi` | `8000` |
| `moni` | `http` | `moni` | `80` |

Certificates use a DNS challenge with a Cloudflare API token limited to the domain's zone, with `Zone:Read` and `DNS:Edit` (the **Edit zone DNS** template).

Nginx Proxy Manager trusts `X-Real-IP` from any private address, so a client could pick the IP that the login limits of the apps see. Run this once, after the `infra` stack is up:

```sh
sudo docker exec nginx-proxy-manager sh -c 'mkdir -p /data/nginx/custom && echo "set_real_ip_from 127.0.0.1;" > /data/nginx/custom/server_proxy.conf && nginx -s reload'
```

### Publish a private app

Private apps go through Nginx Proxy Manager and are not added to the tunnel.

1. Deploy the stack and connect it to `local_network`. It needs no `ports:`.
2. In Cloudflare, in the DNS of `nufi.com.co`, create a record:

   | Field | Value |
   |---|---|
   | Type | `A` |
   | Name | The app's name |
   | IPv4 address | `192.168.78.250` |
   | Proxy status | DNS only |

3. In Nginx Proxy Manager, **Add Proxy Host**:

   | Field | Value |
   |---|---|
   | Domain Names | `<app>.nufi.com.co` |
   | Scheme | `http` |
   | Forward Hostname / IP | `<container_name>` |
   | Forward Port | The internal port |

4. On the **SSL** tab, request a new certificate with **Use a DNS Challenge**, the Cloudflare provider and the API token. Every proxy host always has **Force SSL**, **HTTP/2 Support** and **HSTS Enabled** on; **HSTS Sub-domains** stays off.
5. Test the domain from the LAN or the VPN.

### wg-easy

The host has to load the IPv6 firewall modules at boot: the container can't load them, and without them it restarts in a loop.

```sh
printf 'ip6table_filter\nip6table_nat\n' | sudo tee /etc/modules-load.d/wg-easy.conf
sudo modprobe -a ip6table_filter ip6table_nat
```

In its first-run setup and settings:

- **Host:** the home network's public IP, or a hostname that resolves to it. **Port:** `51820`.
- **Client DNS:** `10.42.42.53`, which is Pi-hole, so VPN clients resolve and block like the LAN.
- **Allowed IPs:** `0.0.0.0/0, ::/0`, so all client traffic goes through home.

### beszel

The `monitoring` stack is first deployed with the example values. In the beszel UI, add a system and copy its public key and token into `BESZEL_AGENT_KEY` and `BESZEL_AGENT_TOKEN`, then update the stack's variables and redeploy.

### automati

The TV has to be paired once, as described in [TV pairing](https://github.com/juanhdzma/automati/blob/master/docs/DEPLOYMENT.md#tv-pairing).

## Firewall

UFW denies incoming traffic by default. Only services reached directly on the host from the network need a rule, and today that's just SSH. `beszel-agent` also runs on the host network, but it connects out to the hub over loopback, so it needs none.

```sh
sudo ufw default deny incoming
sudo ufw default allow outgoing
sudo ufw allow 22/tcp
sudo ufw enable
sudo ufw logging off
```

- **Logging is off** because LAN multicast produces about 140 `UFW BLOCK` lines an hour and eats the journald cap.
- **Ports published by Docker skip UFW**, and so does Pi-hole's macvlan DNS, when traffic comes from the LAN, the VPN or another Docker network. That's why `80`, `443`, `9443` and the rest need no rule.
- **The exception is a container calling the host IP** on a port published by another container on its same network: Docker doesn't apply the DNAT and the packet reaches UFW, where it's dropped. Containers on `local_network` call each other by `container_name` instead.

## Key-only SSH

Password login is disabled and only public keys remain. The file uses the `10-` prefix because sshd keeps the first value it reads, and the installer leaves a `50-cloud-init.conf` with `PasswordAuthentication yes`.

First copy the key from every machine that needs access: `ssh-copy-id juanhdzma@192.168.78.250`.

```sh
printf 'PasswordAuthentication no\n' | sudo tee /etc/ssh/sshd_config.d/10-no-password.conf
sudo sshd -t && sudo systemctl reload ssh
```

## Disabled services

They ship enabled in Ubuntu Server and don't apply to a bare metal box with one SATA disk, no Wi-Fi and no modem. They're disabled instead of purged because `apt purge` drags the `ubuntu-server` metapackage with it.

```sh
sudo systemctl disable --now ModemManager multipathd.socket multipathd iscsid.socket open-iscsi open-vm-tools vgauth wpa_supplicant gpu-manager apport ubuntu-fan
sudo touch /etc/cloud/cloud-init.disabled
```

The network is handled by `systemd-networkd` through netplan, so `wpa_supplicant` and `ModemManager` aren't needed.

To revert: `sudo systemctl enable --now <unit>` and delete `/etc/cloud/cloud-init.disabled`.

## journald size cap

Without a cap, system logs grow forever. With `SystemMaxUse`, journald deletes the oldest entries when it reaches the limit.

```sh
sudo mkdir -p /etc/systemd/journald.conf.d
printf '[Journal]\nSystemMaxUse=200M\n' | sudo tee /etc/systemd/journald.conf.d/size.conf
sudo systemctl restart systemd-journald
```

## Scheduled tasks and backups

The setup isn't complete until the tasks that run on their own are in place: the nightly backup, the weekly host updates and Watchtower. They are installed and explained in [SCHEDULE.md](SCHEDULE.md), so follow it now, in that order. Install the backup first. If you are rebuilding and want the data back, follow [Restore after a rebuild](SCHEDULE.md#restore-after-a-rebuild) instead of installing the backup from scratch.

## Router

Outside the server, on the router (`192.168.78.1`):

- **Port forward** of `51820/udp` to `192.168.78.250`, for WireGuard. It's the only one: `80` and `443` stay closed.
- **DHCP** handing out `192.168.78.251` (Pi-hole) as the network's DNS, with the pool limited to `192.168.78.2`–`192.168.78.249` so it never hands out the server's or Pi-hole's static IPs.
- **DHCP reservations** for the devices automati controls by IP: fan `192.168.78.2`, curtain `192.168.78.3`, light `192.168.78.4` and TV `192.168.78.25`. A new device needs its own reservation.

Private `*.nufi.com.co` domains resolve in public DNS to `192.168.78.250`, a private IP: they only work from the LAN or the VPN. Their certificates are issued with a Cloudflare DNS challenge, so they need no open port either.

## Public apps

Anything reachable from the internet goes through a Cloudflare Tunnel, run by `cloudflared` in the `infra` stack. It connects outwards, so the router forwards nothing for it. Today only `crewi` is public.

The tunnel is created in Cloudflare under **Networking → Tunnels**, with the `cloudflared` connector. Its token goes in `TUNNEL_TOKEN` of the `infra` stack.

### Block private addresses

After deploying the `infra` stack, which creates `public_network`, install the rule from [`firewall/`](../firewall). It's applied again every time Docker starts:

```sh
sudo install -m 755 firewall/public-isolation.sh /usr/local/bin/public-isolation
sudo install -m 644 firewall/public-isolation.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now public-isolation.service
```

If `public_network` is ever deleted and created again, run `sudo systemctl restart public-isolation`. Containers there resolve names through the server's DNS servers, so those have to be public ones.

### Publish an app to the internet

Public apps live isolated in `public_network`, which the `infra` stack creates. `cloudflared` is only there, so a compromised public app can't reach the containers on `local_network` by name (admin panels, automati, private apps). A host firewall rule also stops them from opening connections to private addresses, so they can't reach the LAN, the server itself or its published ports either; public apps do see each other.

1. Deploy the stack and connect it only to `public_network`, declared as external. It needs no `ports:`, no proxy host in Nginx Proxy Manager and no certificate.
2. The app must have its own login or a Cloudflare Access policy: the route is open to anyone. Admin panels and automati are never published. The only app without either is `crewi`: party games with no accounts, started only to play, with `mem_limit` capping what a stranger can use.
3. If the hostname already has a DNS record in Cloudflare, delete it.
4. In Cloudflare: **Networking > Tunnels > home-server > Routes > Add route > Published application**.

   | Field | Value |
   |---|---|
   | Subdomain | The app's name, a single level |
   | Domain | `nufi.com.co` |
   | Path | Empty |
   | Service URL | `http://<container_name>:<internal port>` |

5. Test the hostname from mobile data, without the VPN.

`infra` doesn't need a redeploy. To take an app off the internet, delete its route.
