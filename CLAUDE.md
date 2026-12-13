# home-server

Repo de infra: un folder por stack, cada uno con su `docker-compose.yml` para deploy vía Portainer (git stack).

## Workflow

- Se trabaja directo sobre `master`. Sin branches ni PRs.
- Commits siguen Conventional Commits (`feat:`, `fix:`, `chore:`, `refactor:`, `docs:`).

## Docker Compose

- El orden de las keys y el formato de cada service siguen [docs/TEMPLATE.md](docs/TEMPLATE.md).
- Cada service debe declarar un `container_name` explícito.
- Cada service debe conectarse a la network externa `local_network`, excepto los que usan `network_mode: host` y los que se publican a internet, que van solo en `public_network` junto con `cloudflared`.
- Cada service debe tener un healthcheck. Si la imagen ya trae `HEALTHCHECK`, no se repite en el compose; si no, se declara bajo `healthcheck:` con un comando que exista dentro de la imagen.
- Todo service declara `security_opt: [no-new-privileges:true]`.
- Las apps propias, `cloudflared`, `watchtower` y todo service publicado a internet declaran además `cap_drop: [ALL]`. Si la app escucha en un puerto menor a 1024 sin ser root, se agrega el sysctl `net.ipv4.ip_unprivileged_port_start=0` en vez de devolver capabilities.
- Los datos persistentes deben usar named volumes declarados bajo `volumes:` sin `name:`. Prefiere el nombre lógico más corto que siga siendo claro, sin repetir el contexto que Compose ya agrega con el prefijo del stack.
- Cada stack que use variables de entorno debe incluir un `example.env` versionado con valores de ejemplo y un `stack.env` ignorado con los valores reales de deploy.
- Toda variable presente en `stack.env` es obligatoria en el compose: se declara como `${VAR:?VAR is required}`, sin defaults vacíos, para que el deploy falle si falta.

## Publicar una app

Los pasos están en [docs/SETUP.md](docs/SETUP.md): [a internet](docs/SETUP.md#publish-an-app-to-the-internet) y [privada, por LAN y VPN](docs/SETUP.md#publish-a-private-app). Reglas que no se negocian:

- Solo se publica por el Cloudflare Tunnel `home-server`; el router no abre `80` ni `443`.
- Una app pública va solo en `public_network`, junto a `cloudflared`, y tiene su propio login o una policy de Cloudflare Access. Los paneles de administración y automati no se publican.
- Una app privada va en `local_network`, pasa por Nginx Proxy Manager y no se agrega al tunnel.

## API de Portainer

`portainer-api.env`, en la raíz e ignorado por git, tiene `PORTAINER_URL` y `PORTAINER_TOKEN` (header `X-API-KEY`). Sirve para redesplegar stacks sin entrar a la UI, solo cuando se pida. Al redesplegar hay que reenviar las variables actuales del stack o se borran. El token nunca se imprime ni se versiona.
