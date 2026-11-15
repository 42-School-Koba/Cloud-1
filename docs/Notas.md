# Notas

## Puesta en marcha (desde tu máquina)

```bash
./deploy.sh
```

Se ejecuta en tu máquina (nodo de control de Ansible), no en el servidor:

1. Usa el Ansible del sistema si existe y es `ansible-core >= 2.15` (p. ej. en 42).
   Si no, lo instala en un virtualenv local (`.venv/`) sin sudo: con `uv` si
   existe (no necesita `python3-venv`), si no con `python3 -m venv` + `pip`. La colección `community.general` se instala en
   `~/.ansible/collections` si falta.
2. Si el inventario no tiene servidores, pide IP, subdominio, usuario SSH y la
   clave privada (ruta a un `.pem` o pegarla; vacío = tu clave de `~/.ssh`).
   La guarda en `ansible/keys/` (fuera de git) y prueba la conexión SSH.
3. Si no existe `ansible/vault/secrets.yml`, pide los secretos (las contraseñas
   de la BD vacías se generan aleatorias), lo crea y lo cifra con `ansible-vault`.
4. Pide la contraseña del vault y ejecuta el playbook. Este entra por SSH,
   instala Python si falta, Docker, el firewall y levanta el stack.

| Comando | Qué hace |
|---|---|
| `./deploy.sh` | despliega en todos los servidores |
| `./deploy.sh --add-host` | añade un servidor y despliega |
| `./deploy.sh --new-secrets` | vuelve a pedir los secretos |
| `./deploy.sh --edit-secrets` | edita los secretos cifrados |
| `./deploy.sh --list` | lista los servidores del inventario |
| `./deploy.sh --remove-host` | quita uno (número o nombre) con su clave; si no queda ninguno (o `all`) borra también los secretos |
| `./deploy.sh --remove` / `--reset` | quita servidores, claves y secretos (como recién clonado) |
| `./deploy.sh --limit server2` | cualquier otra opción va a `ansible-playbook` |
| `./deploy.sh --check --diff` | simulación sin cambios |

Re-ejecutarlo es seguro: la segunda vez debe salir `changed=0`.

## Arquitectura

```
               Internet (solo 22, 80, 443)
                        │
                   ┌────┴────┐
                   │  Caddy  │  TLS (Let's Encrypt), HTTP→HTTPS
                   └────┬────┘  /inception/* → web estática (app/inception)
           red "web"    │
          ┌─────────────┼──────────────┐
          │ /phpmyadmin/*              │ /*  (php_fastcgi :9000)
   ┌──────┴──────┐              ┌──────┴──────┐
   │ phpMyAdmin  │              │  WordPress  │  PHP-FPM
   └──────┬──────┘              └──────┬──────┘
          │       red "db" (internal)  │
          └─────────────┬──────────────┘
                   ┌────┴────┐
                   │ MariaDB │
                   └─────────┘
```

| Contenedor | Imagen oficial | Proceso | Red |
|---|---|---|---|
| caddy | `caddy` | caddy | web |
| wordpress | `wordpress:*-fpm` | php-fpm | web, db |
| mariadb | `mariadb` | mariadbd | db (interna, sin salida) |
| phpmyadmin | `phpmyadmin:*-apache` | apache | web, db |
| wpcli | `wordpress:cli` | wp (one-shot, perfil `tools`) | db |

- Solo `caddy` publica puertos. Docker se salta `ufw` con los puertos publicados,
  por eso nada más publica nada.
- La red `db` es `internal`: MariaDB no tiene ruta hacia/desde fuera.
- `wpcli` no arranca con `up`: Ansible lo lanza con `docker compose run --rm`
  para instalar WordPress y crear usuarios (idempotente, imprime `CHANGED`).

## Roles

| Rol | Qué hace |
|---|---|
| `common` | paquetes base, swap (solo si RAM < 2 GB) |
| `firewall` | `ufw`: deny entrante salvo 22/80/443 |
| `docker` | Docker Engine + Compose desde el repo oficial, arranque en boot |
| `inception` | plantillas en `/opt/cloud1`, `docker compose up --wait`, bootstrap WP |

## Evaluación: comprobaciones

```bash
# Puertos abiertos desde fuera (solo 22, 80, 443)
nmap -Pn -p- <IP>

# MariaDB no accesible desde internet
nc -zv <IP> 3306

# HTTP redirige a HTTPS
curl -I http://cloud1.tudominio.com

# Reinicio: todo vuelve solo y los datos siguen
ssh root@<IP> reboot
ssh root@<IP> 'docker ps'

# En el servidor
cd /opt/cloud1
docker compose ps
docker compose logs -f caddy
ufw status verbose
```

- Web: `https://<dominio>/`
- Admin: `https://<dominio>/wp-admin/`
- phpMyAdmin: `https://<dominio>/phpmyadmin/` (usuario/clave de la BD)
- Página del proyecto: `https://<dominio>/inception/` (estática, EN/ES)

La página `/inception/` es la web estática de Inception adaptada a Cloud-1
(sin Adminer/Portainer/FTP/Redis). Está en `app/inception/`; Ansible la copia a
`/opt/cloud1/inception` y Caddy la sirve con `file_server` (no hace falta otro
contenedor: Caddy ya es el servidor web). Enrutado por URL: `/` → WordPress,
`/phpmyadmin/` → phpMyAdmin, `/inception/` → estática.

Prueba de persistencia: sube una imagen y escribe un post, reinicia el
servidor y comprueba que siguen ahí.

Prueba de portabilidad: crea un VPS nuevo y ejecuta
`./deploy.sh --add-host --limit server2`.

## Cuidado

- Cambiar las contraseñas de la BD en el vault **después** del primer
  despliegue no cambia las de MariaDB (solo se aplican al inicializar el volumen).
- `vault/secrets.yml` está en `.gitignore`: nunca subir secretos.
- Borrar todo en el servidor (incluidos datos):
  `cd /opt/cloud1 && docker compose down -v`
