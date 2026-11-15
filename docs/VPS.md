# VPS

Guía para crear el servidor y el subdominio donde se despliega `Cloud-1`.

## 1. Crear el servidor

| Opción | Valor recomendado | Mínimo |
|---|---|---|
| Sistema | **Ubuntu 22.04 LTS** (x86_64) | Ubuntu 22.04 / Debian 12 |
| vCPU | **2** | 1 |
| RAM | **2 GB** | 1 GB (el playbook añade 2 GB de swap) |
| Disco | **20-40 GB SSD** | 15 GB |
| IPv4 pública | **Sí** | Sí |
| Acceso | **Clave SSH** (usuario `root`) | — |

El stack consume unos ~600 MB de RAM en reposo (MariaDB ~150 MB, PHP-FPM ~100 MB,
phpMyAdmin/Apache ~80 MB, Caddy ~30 MB, Docker ~150 MB). Con 1 GB funciona gracias
al swap, pero 2 GB va holgado. Más recursos solo gastan créditos.

Al crearlo:

1. Elige la imagen `Ubuntu 22.04 LTS`.
2. Añade tu clave pública SSH (`~/.ssh/id_ed25519.pub`). Si no tienes una:
   ```bash
   ssh-keygen -t ed25519
   ```
3. Si el proveedor tiene firewall propio (Security Groups en AWS, Cloud Firewall
   en Hetzner/DigitalOcean...), abre solo **TCP 22, 80 y 443**. El playbook
   configura además `ufw` dentro del servidor.
4. Comprueba que entras:
   ```bash
   ssh root@<IP>
   ```
   Si la imagen usa otro usuario (`ubuntu` en AWS), pon `ansible_user=ubuntu`
   en el inventario: el playbook usa `become` (sudo).

> Recuerda apagar/borrar el servidor cuando no lo uses: se paga mientras exista.

## 2. Subdominio

En el panel DNS de tu dominio crea un registro **A**:

| Tipo | Nombre | Valor | TTL |
|---|---|---|---|
| A | `cloud1` | `<IP pública del VPS>` | 300 |

Resultado: `cloud1.tudominio.com` → IP del VPS.

- No crees un registro `AAAA` salvo que el VPS tenga IPv6 bien configurada:
  Let's Encrypt lo prefiere y fallaría la validación.
- Si usas Cloudflare, deja el registro en **DNS only** (nube gris), si no
  Caddy no puede obtener el certificado por HTTP-01.
- Comprueba la propagación antes de desplegar:
  ```bash
  dig +short cloud1.tudominio.com
  ```

Sin dominio también funciona: deja `domain=` vacío en el inventario y la web se
sirve en `https://<IP>` con un certificado autofirmado (aviso en el navegador).

## 3. Varios servidores

Cada servidor es una línea en `ansible/inventory.ini` con su propio subdominio:

```ini
[cloud1]
server1 ansible_host=203.0.113.10 domain=cloud1.tudominio.com
server2 ansible_host=203.0.113.11 domain=cloud1-b.tudominio.com
```

El playbook se ejecuta en paralelo en todos.
