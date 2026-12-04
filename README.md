<div align="center">

# ☁️ Cloud-1

**Inception desplegado en la nube con un solo comando.**

Ansible prepara un servidor Ubuntu desde cero y levanta WordPress con un contenedor por servicio,<br>
HTTPS automático y solo los puertos 22, 80 y 443 abiertos.

Proyecto de 42 School · Servidor

**Español** · [English](README.en.md)

![Cloud-1](images/Cloud-1.jpg)

</div>

## Qué hace

- **Provisionado automático** de un Ubuntu 22.04 al que solo se le pide SSH y Python: Docker, cortafuegos y la pila completa.
- **Un contenedor por servicio**: Caddy (HTTPS y proxy inverso), PHP-FPM con WordPress, MariaDB y phpMyAdmin.
- **Datos persistentes** de WordPress y MariaDB, que sobreviven a reinicios y redespliegues.
- **TLS automático** con Caddy en cuanto el DNS del dominio apunta al servidor.
- **Idempotente**: volver a ejecutarlo es seguro, y WordPress solo se instala si no lo estaba.
- **Varios servidores** desde el mismo inventario.

## Uso

1. Crea un servidor con Ubuntu 22.04 y tu clave SSH.
2. Apunta el DNS del dominio a su IP pública.
3. Desde tu máquina:

```sh
./deploy.sh
```

Usa el Ansible del sistema (o lo instala en un entorno local), pide el servidor (IP y dominio) y los secretos, los guarda cifrados con `ansible-vault` y ejecuta el playbook.

| Orden | Qué hace |
| --- | --- |
| `./deploy.sh` | Despliega en todos los servidores del inventario |
| `./deploy.sh --add-host` | Añade un servidor y despliega |
| `./deploy.sh --new-secrets` · `--edit-secrets` | Rehace o edita los secretos cifrados |
| `./deploy.sh --list` · `--remove-host` · `--reset` | Lista, quita un servidor o lo borra todo (solo los ficheros locales) |

Una vez desplegado:

- WordPress: `https://<dominio>/`
- phpMyAdmin: `https://<dominio>/phpmyadmin/`
- Página del proyecto: `https://<dominio>/inception/`

## Seguridad

- Cortafuegos con solo SSH, HTTP y HTTPS abiertos.
- MariaDB solo se alcanza desde dentro de la red de Docker.
- Los secretos van en un vault cifrado de Ansible.

## Estructura

| Carpeta | Contenido |
| --- | --- |
| `deploy.sh` | El script que se lanza desde tu máquina |
| `ansible/` | Playbook, inventario y roles: `common`, `docker`, `firewall`, `inception` |
| `app/inception/` | La web estática del proyecto |
| `docs/` | El enunciado, [pasos para la evaluación](docs/Evaluacion.md), [servidor y DNS](docs/VPS.md) y [notas de arquitectura](docs/Notas.md) |

## Licencia

[WTFPL](http://www.wtfpl.net/about/).
