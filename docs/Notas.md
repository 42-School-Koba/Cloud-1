# Notas

## Puesta en marcha (desde tu máquina)

```bash
# 1. Ansible y colecciones
sudo apt install -y pipx && pipx install --include-deps ansible
cd ansible
ansible-galaxy collection install -r requirements.yml

# 2. Inventario: IP y subdominio de cada servidor
vim inventory.ini

# 3. Secretos
cp vault/secrets.example.yml vault/secrets.yml
vim vault/secrets.yml
ansible-vault encrypt vault/secrets.yml

# 4. Desplegar
ansible all -m ping
ansible-playbook playbook.yml --ask-vault-pass
```

Re-ejecutar el playbook es seguro: la segunda vez debe salir `changed=0`.

## Arquitectura

```
               Internet (solo 22, 80, 443)
                        │
                   ┌────┴────┐
                   │  Caddy  │  TLS (Let's Encrypt), HTTP→HTTPS
                   └────┬────┘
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
| `common` | paquetes base, swap |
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

Prueba de persistencia: sube una imagen y escribe un post, reinicia el
servidor y comprueba que siguen ahí.

Prueba de portabilidad: crea un VPS nuevo, añádelo al inventario y ejecuta el
playbook con `--limit server2`.

## Cuidado

- Cambiar las contraseñas de la BD en el vault **después** del primer
  despliegue no cambia las de MariaDB (solo se aplican al inicializar el volumen).
- `vault/secrets.yml` está en `.gitignore`: nunca subir secretos.
- Borrar todo en el servidor (incluidos datos):
  `cd /opt/cloud1 && docker compose down -v`
