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

## Publicar una app a internet

Solo se publica por el Cloudflare Tunnel `home-server`; el router no abre `80` ni `443`.

Lo público vive aislado en `public_network`, que crea el stack `infra`. `cloudflared` solo está ahí, así que una app pública comprometida no alcanza por nombre a los containers de `local_network` (paneles de administración, automati, apps privadas). El aislamiento tiene límites: las apps públicas se ven entre sí y pueden llegar a la LAN y a los puertos publicados del server.

1. El stack debe estar desplegado y conectado solo a `public_network`, declarada como externa. No necesita `ports:`, proxy host en Nginx Proxy Manager ni certificado.
2. La app debe tener su propio login o una policy de Cloudflare Access: la ruta queda abierta a cualquiera. Los paneles de administración y automati no se publican.
3. Si el hostname ya tiene un registro DNS en Cloudflare, bórralo.
4. En Cloudflare: **Networking > Tunnels > home-server > Routes > Add route > Published application**.

   | Campo | Valor |
   |---|---|
   | Subdomain | El nombre de la app, de un solo nivel |
   | Domain | `nufi.com.co` |
   | Path | Vacío |
   | Service URL | `http://<container_name>:<puerto interno>` |

5. Prueba el hostname desde datos móviles, sin VPN.

No hace falta redesplegar `infra`. Para quitar una app de internet, borra su ruta.

## Publicar una app privada (LAN y VPN)

Las apps privadas pasan por Nginx Proxy Manager y no se agregan al tunnel.

1. El stack debe estar desplegado y conectado a `local_network`. No necesita `ports:`.
2. En Cloudflare, en el DNS de `nufi.com.co`, crea un registro:

   | Campo | Valor |
   |---|---|
   | Type | `A` |
   | Name | El nombre de la app |
   | IPv4 address | `192.168.78.250` |
   | Proxy status | DNS only |

3. En Nginx Proxy Manager, **Add Proxy Host**:

   | Campo | Valor |
   |---|---|
   | Domain Names | `<app>.nufi.com.co` |
   | Scheme | `http` |
   | Forward Hostname / IP | `<container_name>` |
   | Forward Port | El puerto interno |

4. En la pestaña **SSL**, pide un certificado nuevo con **Use a DNS Challenge**, proveedor Cloudflare y el API token. En todo proxy host van siempre activados **Force SSL**, **HTTP/2 Support** y **HSTS Enabled**; **HSTS Sub-domains** va apagado.
5. Prueba el dominio desde la LAN o la VPN.

## API de Portainer

`portainer-api.env`, en la raíz e ignorado por git, tiene `PORTAINER_URL` y `PORTAINER_TOKEN` (header `X-API-KEY`). Sirve para redesplegar stacks sin entrar a la UI, solo cuando se pida. Al redesplegar hay que reenviar las variables actuales del stack o se borran. El token nunca se imprime ni se versiona.
