# Compose template

The shape every `docker-compose.yml` in this repo follows. The rules behind it are in [CLAUDE.md](../CLAUDE.md#docker-compose); this file fixes the order and the format so any two stacks read the same.

## Service

Keys go in this order. Leave out the ones the service doesn't need.

```yaml
services:
  app:
    image: ghcr.io/juanhdzma/app:latest
    container_name: app
    restart: unless-stopped
    security_opt:
      - no-new-privileges:true
    cap_drop:
      - ALL
    cap_add:
      - NET_ADMIN
    sysctls:
      - net.ipv4.ip_unprivileged_port_start=0
    network_mode: host
    command: serve
    environment:
      APP_PASSWORD: ${APP_PASSWORD:?APP_PASSWORD is required}
    ports:
      - "127.0.0.1:8080:8080"
    volumes:
      - data:/data
    networks:
      - local_network
    healthcheck:
      test: ["CMD", "app", "health"]
      interval: 30s
      timeout: 5s
      retries: 3
      start_period: 10s

networks:
  local_network:
    external: true

volumes:
  data:
```

## Conventions

- **Order:** `image`, `container_name`, `restart`, security keys, `network_mode`, `command`, `environment`, `ports`, `volumes`, `networks`, `healthcheck`. At the top level: `services`, `networks`, `volumes`.
- **Service name** matches `container_name`.
- **`restart`:** `unless-stopped`. Portainer is the exception (`always`), because it is applied by hand.
- **`environment`** is a map (`KEY: value`), not a list. Variables from `stack.env` use `${VAR:?VAR is required}`.
- **Security:** every service sets `no-new-privileges:true`. Own apps, `cloudflared`, `watchtower` and anything public add `cap_drop: [ALL]`. `cap_add` and `sysctls` only when the service can't work without them.
- **`ports`:** only when something outside Docker has to reach the service. Admin UIs bind `127.0.0.1`. Apps behind Nginx Proxy Manager publish none.
- **`volumes`:** named volumes with the shortest logical name, declared without `name:`. Compose already adds the stack as a prefix.
- **`networks`:** `local_network` for private services, `public_network` alone for public ones.
- **`healthcheck`:** only if the image doesn't ship one. Use a command that exists inside the image.
- **Comments:** only for the non-obvious reason behind a workaround, like the `wg-easy` pin.
