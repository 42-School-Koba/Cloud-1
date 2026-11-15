# VPS

Guía para crear el servidor y el subdominio donde se despliega `Cloud-1`.
Para el día de la evaluación, paso a paso: [Evaluacion.md](Evaluacion.md).

## 1. Crear el servidor

| Opción | Elegido | Mínimo |
|---|---|---|
| Sistema | **Ubuntu 24.04 LTS** (x86_64) | Ubuntu 22.04 / 24.04 |
| vCPU | **2** | 1 |
| RAM | **4 GB** | 1 GB |
| Disco | **20 GB** | según la imagen (ver abajo) |
| IPv4 pública | **Sí** | Sí |
| Acceso | **Clave SSH** (`.pem`) | — |

Consumo real aproximado:

- **RAM:** ~600 MB en reposo (MariaDB ~150 MB, PHP-FPM ~100 MB, phpMyAdmin ~80 MB,
  Caddy ~30 MB, Docker ~150 MB). Con 1 GB funciona: el playbook crea 1 GB de swap
  solo si la máquina tiene menos de 2 GB.
- **Disco:** sistema + imágenes Docker (~2.5 GB) + datos (MBs). El sistema
  depende del proveedor: una imagen mínima son ~2.5 GB, pero la de clouding.io
  trae snaps y paquetes de escritorio y ocupa ~7 GB, así que 10 GB se quedan
  cortos. **20 GB** va holgado. El playbook limpia la caché de apt y comprueba
  que queda espacio antes de arrancar los contenedores.

Más recursos solo gastan créditos.

Al crearlo:

1. Elige la imagen `Ubuntu 24.04 LTS` (o 22.04 si la ofrece).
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
