# home-server

Repo de infra: un folder por stack, cada uno con su `docker-compose.yml` para deploy vía Portainer (git stack).

## Workflow

- Se trabaja directo sobre `master`. Sin branches ni PRs.
- Commits siguen Conventional Commits (`feat:`, `fix:`, `chore:`, `refactor:`, `docs:`).

## Docker Compose

Antes de crear o editar un `docker-compose.yml`, lee [docs/TEMPLATE.md](docs/TEMPLATE.md): ahí están el formato y todas las reglas.

## Publicar una app

Los pasos están en [docs/SETUP.md](docs/SETUP.md): [a internet](docs/SETUP.md#publish-an-app-to-the-internet) y [privada, por LAN y VPN](docs/SETUP.md#publish-a-private-app). Reglas que no se negocian:

- Solo se publica por el Cloudflare Tunnel `home-server`; el router no abre `80` ni `443`.
- Una app pública va solo en `public_network`, junto a `cloudflared`, y tiene su propio login o una policy de Cloudflare Access. Los paneles de administración y automati no se publican.
- Una app privada va en `local_network`, pasa por Nginx Proxy Manager y no se agrega al tunnel.

## API de Portainer

`portainer-api.env`, en la raíz e ignorado por git, tiene `PORTAINER_URL` y `PORTAINER_TOKEN` (header `X-API-KEY`). Sirve para redesplegar stacks sin entrar a la UI, solo cuando se pida. Al redesplegar hay que reenviar las variables actuales del stack o se borran. El token nunca se imprime ni se versiona.
