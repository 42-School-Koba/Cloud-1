<div align="center">

![Ansible](https://img.shields.io/badge/Ansible-Automation-brown?style=for-the-badge)
![WordPress](https://img.shields.io/badge/WordPress-php--fpm-blue?style=for-the-badge)
![MariaDB](https://img.shields.io/badge/MariaDB-Database-orange?style=for-the-badge)

*Despliegue automatizado de Inception en la nube con Ansible y Docker*

</div>

<div align="center">
	<img src="/images/Cloud-1.jpg">
</div>

# Cloud-1

[README in English](README.md)

`Cloud-1` es un proyecto de la `escuala 42` centrado en el despliegue automatizado
de un stack `WordPress` en un servidor en la nube. La infraestructura se provisiona con `Ansible`,
un contenedor por proceso, y `Caddy` como proxy inverso.

- `Caddy` para terminacion `HTTPS` y routing
- `PHP-FPM` para ejecutar `WordPress`
- `MariaDB` para persistencia
- `phpMyAdmin` para administracion de la base de datos

## Objetivos

- Provisionado totalmente automatizado en un `Ubuntu 22.04` con `SSH` y `Python`
- Un contenedor por servicio (Caddy, PHP-FPM, MariaDB, phpMyAdmin)
- Persistencia de datos para `WordPress` y `MariaDB`
- `TLS` habilitado por `Caddy` cuando el DNS apunta al servidor
- Solo puertos `22`, `80` y `443` accesibles desde fuera
- Ejecuciones `idempotentes` (re-ejecutar `Ansible` es seguro)

## Como funciona

- Los archivos de `WordPress` viven en un volumen compartido entre `Caddy` y `PHP-FPM`
- `Caddy` sirve estaticos y reenvia las peticiones `PHP` a `PHP-FPM`
- `phpMyAdmin` se expone en una ruta dedicada
- `MariaDB` solo es accesible dentro de la red de `Docker`

## Uso

1. Crea un servidor en la nube con `Ubuntu 22.04` y anade tu clave `SSH`
2. Apunta el DNS del `dominio` a la IP publica para que `Caddy` pueda emitir `TLS`
3. Ejecuta el script de despliegue desde tu maquina

```bash
./deploy.sh
```

El script usa el `Ansible` del sistema (o lo instala en un virtualenv local), pide el servidor (IP, dominio)
y los secretos, los guarda cifrados con `ansible-vault` y ejecuta el playbook.

- WordPress: `https://<dominio>/`
- phpMyAdmin: `https://<dominio>/phpmyadmin/`
- Pagina del proyecto: `https://<dominio>/inception/` (web estatica en `app/inception`)

Mas detalles en [docs/Evaluacion.md](docs/Evaluacion.md) (pasos para la evaluacion), [docs/VPS.md](docs/VPS.md) (servidor y DNS) y [docs/Notas.md](docs/Notas.md) (arquitectura y comprobaciones de evaluacion).

## Seguridad

- `Firewall` con solo `SSH`, `HTTP` y `HTTPS` abiertos
- Base de datos nunca expuesta publicamente
- Secretos en un vault cifrado de `Ansible`

## Idempotencia

- Las tareas de `Ansible` son repetibles
- El bootstrap de `WordPress` solo se ejecuta si no esta instalado

## Licencia

Este proyecto esta licenciado bajo WTFPL - [Do What the Fuck You Want to Public License](http://www.wtfpl.net/about/).

---

<div align="center">

**☁️ Desarrollado como parte del curriculum de 42 ☁️**

*"If you can rebuild it, you really own it"*

</div>
