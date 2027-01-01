# Compose template

The shape and the rules every `docker-compose.yml` in this repo follows. It fixes the order and the format so any two stacks read the same. CI enforces most of it (see [Check the compose rules](../README.md#check-the-compose-rules)).

## Service

Keys go in this order. Leave out the ones the service doesn't need.

```yaml
services:
  app:
    image: ghcr.io/juanhdzma/app:latest
    container_name: app
    restart: unless-stopped
    mem_limit: 256m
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

- **Order:** `image`, `container_name`, `restart`, `mem_limit`, security keys, `network_mode`, `command`, `environment`, `ports`, `volumes`, `networks`, `healthcheck`. At the top level: `services`, `networks`, `volumes`.
- **`container_name`** is explicit and equals the service name.
- **`restart`:** `unless-stopped`. Portainer is the exception (`always`), because it is applied by hand.
- **`mem_limit`:** caps the memory of a service that strangers can make grow, like `crewi`.
- **`environment`** is a map (`KEY: value`), not a list.
- **Variables:** a stack that uses them has a versioned `example.env` with sample values and an ignored `stack.env` with the real ones. Every variable in `stack.env` is required in the compose as `${VAR:?VAR is required}`, never with an empty default, so the deploy fails if one is missing.
- **Security:** every service sets `no-new-privileges:true`. Own apps, `cloudflared`, `watchtower` and anything public (published through the tunnel, see [PUBLIC](PUBLIC.md)) add `cap_drop: [ALL]`. `wg-easy` is not public in this sense: the kernel's WireGuard answers `51820/udp`, and its UI is only reached through Nginx Proxy Manager. `cap_add` and `sysctls` only when the service can't work without them. If an app listens on a port below 1024 without being root, add the sysctl `net.ipv4.ip_unprivileged_port_start=0` instead of giving capabilities back. `privileged: true` is never allowed, and a service published to the internet has no bind mounts, not even the Docker socket.
- **`ports`:** only when something outside Docker has to reach the service. Admin UIs bind `127.0.0.1`. Apps behind Nginx Proxy Manager publish none. Portainer is the exception: it publishes `9443` on every interface because the Portainer API and the redeploys use it. Pi-hole is the other one: its admin also answers on its macvlan LAN address, which is accepted because the LAN is trusted and the panel has its own password.
- **`volumes`:** named volumes with the shortest logical name, declared without `name:` or `driver_opts`, which can turn a named volume into a bind mount. Compose already adds the stack as a prefix.
- **`networks`:** every service joins the external `local_network`, except those with `network_mode: host` and those published to the internet, which join only `public_network`, next to `cloudflared`.
- **`healthcheck`:** every service has one. If the image ships a `HEALTHCHECK`, don't repeat it; otherwise declare it under `healthcheck:` with a command that exists inside the image.
- **Comments:** only for the non-obvious reason behind a workaround, like the `wg-easy` pin.
