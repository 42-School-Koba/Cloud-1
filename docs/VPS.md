# VPS

Guía para crear el servidor y el subdominio donde se despliega `Cloud-1`.

## 1. Crear el servidor

Coge **el plan más pequeño** del proveedor que cumpla esto:

| Opción | Valor |
|---|---|
| Sistema | **Ubuntu 22.04 LTS** (x86_64) |
| vCPU | **1** (2 si el plan barato ya los trae) |
| RAM | **1-2 GB** |
| Disco | **10 GB** basta (vale el mínimo del plan, suelen ser 20-25 GB) |
| IPv4 pública | **Sí** |
| Acceso | **Clave SSH** (usuario `root`) |

Consumo real aproximado:

- **RAM:** ~600 MB en reposo (MariaDB ~150 MB, PHP-FPM ~100 MB, phpMyAdmin ~80 MB,
  Caddy ~30 MB, Docker ~150 MB). Con 1 GB funciona: el playbook crea 1 GB de swap
  solo si la máquina tiene menos de 2 GB.
- **Disco:** Ubuntu ~2.5 GB + imágenes Docker ~2 GB + swap 1 GB + datos de
  WordPress/MariaDB (MBs). Unos 6 GB en total.

Más recursos solo gastan créditos.

Al crearlo:

1. Elige la imagen `Ubuntu 22.04 LTS`.
2. Clave SSH, una de dos:
   - Deja que el proveedor genere un par de claves y descarga el `.pem`.
     `./deploy.sh` te pedirá la ruta del fichero o que pegues su contenido
     (se guarda en `ansible/keys/serverN.pem`, fuera de git, con permisos 600).
   - O añade tu clave pública (`~/.ssh/id_ed25519.pub`) y deja la clave vacía
     cuando el script la pida. Si no tienes una: `ssh-keygen -t ed25519`.

   Si el proveedor solo da usuario y contraseña: `ssh-copy-id root@<IP>` una vez.
3. Si el proveedor tiene firewall propio (Security Groups en AWS, Cloud Firewall
   en Hetzner/DigitalOcean...), abre solo **TCP 22, 80 y 443**. El playbook
   configura además `ufw` dentro del servidor.
4. Comprueba que entras:
   ```bash
   ssh root@<IP>
   ```
   Si la imagen usa otro usuario (`ubuntu` en AWS), indícalo cuando
   `./deploy.sh` pregunte el usuario SSH: el playbook usa `become` (sudo).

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

`./deploy.sh --add-host` añade un servidor al inventario (`ansible/inventory.ini`),
cada uno con su propio subdominio:

```ini
[cloud1]
server1 ansible_host=203.0.113.10 domain=cloud1.tudominio.com
server2 ansible_host=203.0.113.11 domain=cloud1-b.tudominio.com
```

El playbook se ejecuta en paralelo en todos.
