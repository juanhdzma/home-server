# Public apps

Step 12 of [SETUP](SETUP.md): publishing apps to the internet through the Cloudflare Tunnel.

Anything reachable from the internet goes through a Cloudflare Tunnel, run by `cloudflared` in the `infra` stack. It connects outwards, so the router forwards nothing for it. Today `crewi`, `nufi-page` and `publi` are public.

The tunnel is created in Cloudflare under **Networking → Tunnels**, with the `cloudflared` connector. Its token goes in `TUNNEL_TOKEN` of the `infra` stack.

## Block private addresses

Right after deploying the `infra` stack, which creates `public_network`, and before any public app, install the rule from [`firewall/`](../firewall). It's applied again every time Docker starts and every 15 minutes:

```sh
sudo install -m 755 firewall/public-isolation.sh /usr/local/bin/public-isolation
sudo install -m 644 firewall/public-isolation.service firewall/public-isolation.timer /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now public-isolation.service public-isolation.timer
```

The rule also blocks the home's public IP, because the router answers its admin there too. That IP changes, so the timer runs the script again every 15 minutes; if the lookup fails, the previous public IP rule stays, and the nightly backup alerts if that rule is missing. After a reboot the public apps start with Docker a fraction of a second before the rule loads; that window is accepted. To update the rule after editing `firewall/`, run `bash backup/sync.sh`.

The `public_network` subnet is fixed in `infra/docker-compose.yml` because the rule is built from it, so recreating the network keeps the rule valid. If you change the subnet, run `sudo systemctl restart public-isolation`. Containers there resolve names through the server's DNS servers, so those have to be public ones.

## Publish an app to the internet

Public apps live isolated in `public_network`, which the `infra` stack creates. `cloudflared` is only there, so a compromised public app can't reach the containers on `local_network` by name (admin panels, automati, private apps). A host firewall rule also stops them from opening connections to private addresses, so they can't reach the LAN, the server itself or its published ports either; public apps do see each other.

1. Deploy the stack and connect it only to `public_network`, declared as external. It needs no `ports:`, no proxy host in Nginx Proxy Manager and no certificate.
2. The app must have its own login or a Cloudflare Access policy: the route is open to anyone. Admin panels and automati are never published. The only apps without either are `crewi`, party games with no accounts, started only to play, with `mem_limit` capping what a stranger can use, and `nufi-page` and `publi`, static sites with no state or admin.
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
