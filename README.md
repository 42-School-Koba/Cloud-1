<div align="center">

![Ansible](https://img.shields.io/badge/Ansible-Automation-brown?style=for-the-badge)
![WordPress](https://img.shields.io/badge/WordPress-php--fpm-blue?style=for-the-badge)
![MariaDB](https://img.shields.io/badge/MariaDB-Database-orange?style=for-the-badge)

*Automated Inception deployment on a cloud instance with Ansible and Docker*

</div>

<div align="center">
	<img src="/images/Cloud-1.jpg">
</div>

# Cloud-1

[README en Español](README_es.md)

`Cloud-1` is a `42 school` project focused on automated deployment of a `WordPress` stack
on a remote cloud server. The infrastructure is fully provisioned with `Ansible`, one container
per process, and `Caddy` as the reverse proxy.

- `Caddy` for HTTPS termination and routing
- `PHP-FPM` for `WordPress` execution
- `MariaDB` for persistence
- `phpMyAdmin` for database administration

## Goals

- Fully automated provisioning on a fresh `Ubuntu 22.04` server with `SSH` and `Python`
- One container per service (Caddy, PHP-FPM, MariaDB, phpMyAdmin)
- Data persistence for `WordPress` and `MariaDB`
- `TLS` enabled via `Caddy` once DNS points to the server
- Only ports `22`, `80`, and `443` open to the public
- `Idempotent` runs (re-running `Ansible` is safe)

## How it works

- `WordPress` files live in a shared volume between `Caddy` and `PHP-FPM`
- `Caddy` serves static assets and forwards `PHP` requests to `PHP-FPM`
- `phpMyAdmin` is routed under a dedicated path
- `MariaDB` is only reachable on the `Docker` network

## Usage

1. Create a cloud server with `Ubuntu 22.04` and add your `SSH` public key
2. Point your `domain` DNS to the cloud server public IP so `Caddy` can issue `TLS` certs
3. Run the deploy script from your machine

```bash
./deploy.sh
```

The script uses the system `Ansible` (or installs it in a local virtualenv), asks for the server (IP, domain)
and the secrets, stores them in an encrypted `ansible-vault` file and runs the playbook.

- WordPress: `https://<domain>/`
- phpMyAdmin: `https://<domain>/phpmyadmin/`
- Project page: `https://<domain>/inception/` (static site in `app/inception`)

See [docs/Evaluacion.md](docs/Evaluacion.md) (evaluation day checklist), [docs/VPS.md](docs/VPS.md) (server and DNS setup) and [docs/Notas.md](docs/Notas.md) (architecture and evaluation checks).

## Security notes

- `Firewall` allows only `SSH`, `HTTP`, and `HTTPS` from the internet
- Database is never exposed publicly
- Secrets are stored in an encrypted `Ansible` vault

## Idempotency

- All `Ansible` tasks are repeatable
- `WordPress` bootstrap only runs when it is not already installed

## License

This project is licensed under the WTFPL - [Do What the Fuck You Want to Public License](http://www.wtfpl.net/about/).

---

<div align="center">

**☁️ Developed as part of the 42 School curriculum ☁️**

*"If you can rebuild it, you really own it"*

</div>
