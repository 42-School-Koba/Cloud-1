# Cloud-1 — Notas del proyecto

## Qué es el proyecto

Despliegue automatizado de un stack WordPress en un VPS de Hetzner usando Ansible y Docker. Basado en Inception pero con un contenedor por proceso y automatización completa.

---

## Stack de contenedores

4 contenedores, uno por proceso:

- **Caddy** — proxy inverso, gestiona TLS automáticamente
- **PHP-FPM** — interpreta el código PHP de WordPress (el proceso real)
- **MariaDB** — base de datos
- **phpMyAdmin** — interfaz web para gestionar la base de datos

Los archivos de WordPress no son un contenedor, son un **volumen compartido** entre Caddy y PHP-FPM. Caddy sirve los estáticos directamente y pasa los `.php` a PHP-FPM.

---

## Dockerfile

Solo hay un Dockerfile, para PHP-FPM. El resto usan imágenes oficiales.

```dockerfile
# Base image - never changes
FROM php:8.2-fpm

# System dependencies - rarely change
RUN apt-get update && apt-get install -y \
    curl \
    mariadb-client

# Install WP-CLI - rarely changes
RUN curl -O https://raw.githubusercontent.com/wp-cli/builds/gh-pages/phar/wp-cli.phar \
    && chmod +x wp-cli.phar \
    && mv wp-cli.phar /usr/local/bin/wp

# PHP extensions - rarely change
RUN docker-php-ext-install mysqli pdo pdo_mysql

# Entrypoint script - changes more often
COPY wordpress.sh /usr/local/bin/wordpress.sh
RUN chmod +x /usr/local/bin/wordpress.sh

ENTRYPOINT ["wordpress.sh"]
```

**Por qué este orden:** Docker cachea capas. Lo que cambia poco va al principio (dependencias del sistema), lo que cambia más frecuentemente al final (el entrypoint). Así no se reinstala todo en cada rebuild.

**mariadb-client:** necesario en el entrypoint para esperar a que MariaDB esté lista antes de ejecutar WP-CLI.

**Extensiones PHP:** necesarias para que el código PHP de WordPress pueda conectarse a MariaDB en runtime. Sin ellas WordPress no funciona aunque MariaDB esté levantada.

---

## wordpress.sh (entrypoint)

El entrypoint hace:
1. Bucle de espera hasta que MariaDB acepta conexiones
2. Comprueba si WordPress ya está instalado
3. Si no está instalado, ejecuta WP-CLI para configurarlo automáticamente
4. Si ya está instalado, no hace nada (idempotencia)

WP-CLI permite instalar y configurar WordPress desde línea de comandos sin pasar por el wizard web.

---

## Volúmenes

- **Datos de WordPress y MariaDB:** volúmenes nombrados de Docker (persistencia entre reinicios)
- **Caddyfile:** bind mount, porque es un archivo de configuración que Ansible copia al servidor

---

## Estructura de Ansible

```
ansible/
├── inventory.ini
├── playbook.yml
├── group_vars/
│   └── all.yml
├── vault/
│   └── secrets.yml
└── roles/
    ├── common/
    │   └── tasks/
    │       └── main.yml
    ├── docker/
    │   └── tasks/
    │       └── main.yml
    ├── firewall/
    │   └── tasks/
    │       └── main.yml
    └── wordpress/
        ├── tasks/
        │   └── main.yml
        ├── templates/
        │   ├── docker-compose.yml.j2
        │   ├── Caddyfile.j2
        │   └── .env.j2
        └── files/
            └── wordpress.sh
```

---

## Archivos de Ansible

### inventory.ini
```ini
[servers]
hetzner ansible_host=IP_DEL_SERVIDOR ansible_user=root ansible_ssh_private_key_file=~/.ssh/id_ed25519
```

### playbook.yml
```yaml
- hosts: servers
  become: true
  roles:
    - common
    - docker
    - firewall
    - wordpress
```

`become: true` hace que todas las tareas se ejecuten como root. El orden de roles importa, wordpress necesita que docker esté instalado.

### group_vars/all.yml
Variables no sensibles:
```yaml
domain: tudominio.com
mysql_database: wordpress
mysql_user: wordpress
wp_admin_user: admin
wp_admin_email: tu@email.com
wordpress_path: /home/kobayashi/wordpress
deploy_user: kobayashi
```

### vault/secrets.yml
Variables sensibles, se cifra con `ansible-vault encrypt vault/secrets.yml`:
```yaml
mysql_root_password: superpassword123
mysql_password: wppassword123
wp_admin_password: adminpassword123
```

Para ejecutar el playbook: `ansible-playbook playbook.yml --ask-vault-pass`

Para editar el vault después: `ansible-vault edit vault/secrets.yml`

### roles/common/tasks/main.yml
```yaml
# Create deploy user
- name: Create user
  user:
    name: "{{ deploy_user }}"
    shell: /bin/bash
    create_home: yes

# Add user to sudo group
- name: Add user to sudo
  user:
    name: "{{ deploy_user }}"
    groups: sudo
    append: yes

# Allow sudo without password
- name: Sudoers nopasswd
  lineinfile:
    path: /etc/sudoers.d/{{ deploy_user }}
    line: "{{ deploy_user }} ALL=(ALL) NOPASSWD:ALL"
    create: yes
```

### roles/docker/tasks/main.yml
```yaml
# Install dependencies
- name: Install required packages
  apt:
    name:
      - ca-certificates
      - curl
      - gnupg
    state: present
    update_cache: yes

# Add Docker GPG key
- name: Add Docker GPG key
  apt_key:
    url: https://download.docker.com/linux/ubuntu/gpg
    state: present

# Add Docker repository
- name: Add Docker repository
  apt_repository:
    repo: "deb [arch=amd64] https://download.docker.com/linux/ubuntu jammy stable"
    state: present

# Install Docker
- name: Install Docker
  apt:
    name:
      - docker-ce
      - docker-ce-cli
      - containerd.io
      - docker-compose-plugin
    state: present

# Add user to docker group
- name: Add user to docker group
  user:
    name: "{{ deploy_user }}"
    groups: docker
    append: yes

# Enable Docker service
- name: Enable Docker
  service:
    name: docker
    enabled: yes
    state: started
```

### roles/firewall/tasks/main.yml
```yaml
# Install ufw
- name: Install ufw
  apt:
    name: ufw
    state: present

# Deny all incoming by default
- name: Default deny incoming
  ufw:
    default: deny
    direction: incoming

# Allow SSH
- name: Allow SSH
  ufw:
    rule: allow
    port: "22"

# Allow HTTP
- name: Allow HTTP
  ufw:
    rule: allow
    port: "80"

# Allow HTTPS
- name: Allow HTTPS
  ufw:
    rule: allow
    port: "443"

# Enable ufw
- name: Enable ufw
  ufw:
    state: enabled
```

### roles/wordpress/tasks/main.yml
```yaml
# Create working directory
- name: Create wordpress directory
  file:
    path: "{{ wordpress_path }}"
    state: directory
    owner: "{{ deploy_user }}"
    mode: "0755"

# Copy docker-compose
- name: Copy docker-compose
  template:
    src: docker-compose.yml.j2
    dest: "{{ wordpress_path }}/docker-compose.yml"
    owner: "{{ deploy_user }}"

# Copy Caddyfile
- name: Copy Caddyfile
  template:
    src: Caddyfile.j2
    dest: "{{ wordpress_path }}/Caddyfile"
    owner: "{{ deploy_user }}"

# Generate .env
- name: Generate .env
  template:
    src: .env.j2
    dest: "{{ wordpress_path }}/.env"
    owner: "{{ deploy_user }}"
    mode: "0600"

# Copy wordpress entrypoint
- name: Copy entrypoint script
  copy:
    src: wordpress.sh
    dest: "{{ wordpress_path }}/wordpress.sh"
    owner: "{{ deploy_user }}"
    mode: "0755"

# Launch containers
- name: Docker compose up
  become_user: "{{ deploy_user }}"
  community.docker.docker_compose_v2:
    project_src: "{{ wordpress_path }}"
    state: present
```

### templates/Caddyfile.j2
```
{{ domain }} {
    reverse_proxy /phpmyadmin* phpmyadmin:80
    reverse_proxy * wordpress:9000
}
```

### templates/.env.j2
```
MYSQL_ROOT_PASSWORD={{ mysql_root_password }}
MYSQL_DATABASE={{ mysql_database }}
MYSQL_USER={{ mysql_user }}
MYSQL_PASSWORD={{ mysql_password }}

WP_ADMIN_USER={{ wp_admin_user }}
WP_ADMIN_PASSWORD={{ wp_admin_password }}
WP_ADMIN_EMAIL={{ wp_admin_email }}
WP_URL={{ domain }}
```

---

## SSH y claves

- En Hetzner se mete la **clave pública** al crear el VPS
- Ansible usa la **clave privada** para conectarse
- El usuario `kobayashi` existe solo para ejecutar Docker con `become_user`, no necesita acceso SSH propio

---

## Idempotencia

Punto crítico de la evaluación. Ejecutar Ansible varias veces debe producir siempre el mismo resultado sin errores.

- Los módulos de Ansible (`apt`, `user`, `ufw`) son idempotentes por naturaleza
- El entrypoint de WordPress debe comprobar si ya está instalado antes de ejecutar WP-CLI
- Si ya está instalado, no hace nada

---

## Evaluación — resumen de lo que comprueban

**Overview**
- WordPress funciona y el contenido persiste entre recargas

**Web security**
- Solo puertos 80 y 443 accesibles desde fuera (ufw)
- Base de datos solo accesible en red interna de Docker, nunca expuesta al exterior

**Infrastructure as code**
- El script despliega correctamente en un servidor nuevo limpio
- Es idempotente (se puede ejecutar varias veces)
- Código organizado en roles relevantes
- Sin secretos hardcodeados en ningún archivo del repositorio

**Containers**
- Dockerfile optimizado para caché (dependencias al principio, cambios al final)
- Un contenedor por servicio, comunicación entre ellos
- Datos en volúmenes inspeccionables con comandos docker
- Se pueden lanzar todos a la vez y reiniciar individualmente con `docker compose`

---

## Flujo de evaluación

1. Demostrar el sitio funcionando en el VPS de Hetzner
2. Hacer **rebuild** del servidor desde el panel de Hetzner (resetea el SO, mantiene la misma IP y por tanto el dominio sigue funcionando)
3. Ejecutar Ansible desde cero
4. Demostrar que el sitio vuelve a funcionar

---

## Notas importantes

- No subir el `.env` ni ningún archivo con credenciales en texto plano a GitHub
- `vault/secrets.yml` sí puede subirse porque está cifrado
- Apagar el VPS cuando no se use para no gastar créditos
- No sobredimensionar el servidor (el más pequeño de Hetzner es suficiente)
