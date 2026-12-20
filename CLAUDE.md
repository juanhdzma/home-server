# home-server

Infra repo: one folder per stack, each with its own `docker-compose.yml` deployed through Portainer (git stack).

## Workflow

- Work directly on `master`. No branches or PRs.
- Commits follow Conventional Commits (`feat:`, `fix:`, `chore:`, `refactor:`, `docs:`).

## Docker Compose

Before creating or editing a `docker-compose.yml`, read [docs/TEMPLATE.md](docs/TEMPLATE.md): it has the format and all the rules.

## Publishing an app

The steps are in [docs/PUBLIC.md](docs/PUBLIC.md#publish-an-app-to-the-internet) (to the internet) and [docs/SETUP.md](docs/SETUP.md#publish-a-private-app) (private, over LAN and VPN). Rules that are not negotiable:

- Only publish through the `home-server` Cloudflare Tunnel; the router never opens `80` or `443`.
- A public app goes only in `public_network`, next to `cloudflared`, and has its own login or a Cloudflare Access policy. Admin panels and automati are never published. The only exceptions are crewi, nufi-page and publi, explained in [docs/PUBLIC.md](docs/PUBLIC.md#publish-an-app-to-the-internet).
- A private app goes in `local_network`, passes through Nginx Proxy Manager and is not added to the tunnel.

## Portainer API

`portainer-api.env`, in the repo root and ignored by git, has `PORTAINER_URL` and `PORTAINER_TOKEN` (header `X-API-KEY`). Use it to redeploy stacks without the UI, only when asked. A redeploy must resend the stack's current variables or they are wiped. Never print or commit the token.
