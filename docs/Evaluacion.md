# Evaluación

Lista de pasos para el día de la evaluación: crear la máquina, desplegar,
demostrar y borrar.

## 0. Antes de empezar

- [ ] Acceso a la cuenta del proveedor cloud (hay que entrar **delante del
      evaluador** con tu email/login; si no, se considera trampa).
- [ ] Acceso al panel DNS del dominio (para el subdominio).
- [ ] El repo clonado en la máquina desde la que despliegas.
- [ ] `uv`, `python3-venv` o Ansible >= 2.15 disponible (en 42 hay `uv`).

## 1. Crear la máquina virtual

| Opción | Valor |
|---|---|
| Imagen | **Ubuntu 22.04 o 24.04 LTS** (x86_64) |
| vCPU | **2** |
| RAM | **4 GB** |
| Disco | **20 GB** |
| IP pública | **IPv4** |
| Clave SSH | **Generar par de claves y descargar el `.pem`** |
| Firewall del proveedor | Entrada solo **TCP 22, 80, 443** |

El subject pide "Ubuntu 22.04 LTS-like": la 24.04 LTS vale (es la que ofrece
el proveedor). El playbook no depende de la versión: el repo de Docker usa el
codename del servidor (`jammy` / `noble`).

Con 4 GB de RAM el playbook no crea swap. El stack usa ~600 MB de RAM.

Disco: con 10 GB no basta en clouding.io. Su imagen "Ubuntu Server 24.04"
ya ocupa ~7 GB (snaps de Firefox/GNOME, firmware, librerías gráficas) y las
imágenes Docker ocupan ~2.5 GB. Con 20 GB va holgado.

Anota:

- IP pública: `________________`
- Usuario SSH: `root` (en AWS es `ubuntu`)
- Ruta del `.pem`: `________________`

## 2. Subdominio

En el panel DNS, registro **A**:

| Tipo | Nombre | Valor | TTL |
|---|---|---|---|
| A | `cloud1` | IP de la máquina | 300 |

- Sin registro `AAAA`.
- En Cloudflare: **DNS only** (nube gris).
- Comprobar que ya resuelve: `dig +short cloud1.tudominio.com`

## 3. Desplegar

```bash
cd Cloud-1
./deploy.sh
```

Responde:

1. IP pública **o** directamente el subdominio (`cloud.kobayashi82.net`).
   Con el subdominio no pregunta el dominio aparte y muestra a qué IP resuelve
   (debe ser la de la máquina; si no resuelve aún, espera a que propague el DNS).
2. Si pusiste una IP: el subdominio
3. Usuario SSH (`root` / `ubuntu`)
4. Clave: **pégala tal cual** (desde `-----BEGIN` hasta `-----END ... KEY-----`) o escribe la ruta al `.pem`
5. Secretos (solo la primera vez):
   - **Usuario por defecto** (p. ej. `alex`) y **contraseña por defecto**
     (mín. 8 caracteres, dos veces)
   - Después **Enter en todo**: admin de WordPress = `alex`, segundo usuario =
     `alex2`, usuario de la BD = `alex`, todas las contraseñas = la por defecto,
     emails = `alex@<dominio>`, sin email de Let's Encrypt
   - Si escribes algo en una pregunta, ese valor sustituye al por defecto
6. Contraseña del vault: Enter = la contraseña por defecto. En los siguientes
   `./deploy.sh` es lo único que pide.

Tarda unos 3-5 minutos. Al final muestra las URLs.

> Si ya hay un servidor en el inventario: `./deploy.sh --add-host`.

## 4. Demostrar al evaluador

```bash
# Web con HTTPS válido y redirección desde HTTP
curl -I http://cloud1.tudominio.com
```

- `https://cloud1.tudominio.com` → WordPress
- `https://cloud1.tudominio.com/wp-admin/` → login admin
- `https://cloud1.tudominio.com/phpmyadmin/` → login con usuario/clave de la BD

```bash
# Solo 22, 80 y 443 abiertos; MariaDB inaccesible desde fuera
nmap -Pn -p 1-10000 <IP>
nc -zv -w 3 <IP> 3306

# Idempotencia: la segunda ejecución da changed=0
./deploy.sh

# Persistencia: crear un post con imagen, reiniciar y comprobar que sigue
ssh -i ansible/keys/server1.pem root@<IP> reboot
# (esperar ~1 min y recargar la web)

# Dentro del servidor
ssh -i ansible/keys/server1.pem root@<IP>
cd /opt/cloud1 && docker compose ps     # 1 proceso = 1 contenedor
ufw status verbose
```

**Despliegue en otra máquina** (portabilidad / varios servidores): crear una
segunda VM igual y

```bash
./deploy.sh --add-host --limit server2
```

Puntos a explicar: roles de Ansible (`common`, `firewall`, `docker`,
`inception`), por qué solo Caddy publica puertos (Docker se salta `ufw`), red
`db` interna, secretos cifrados con `ansible-vault`, TLS automático con Caddy.
Detalles en [Notas.md](Notas.md).

## 5. Después: borrarlo todo

- [ ] **Eliminar la(s) máquina(s)** en el proveedor (y sus discos/volúmenes y
      la IP pública si queda reservada: se cobran aparte).
- [ ] Eliminar el par de claves en el proveedor.
- [ ] Borrar el registro DNS `cloud1`.
- [ ] En local: `./deploy.sh --reset` (quita servidores, claves y secretos).
      Para quitar solo uno: `./deploy.sh --remove-host`.
- [ ] Revisar la facturación del proveedor al día siguiente.
