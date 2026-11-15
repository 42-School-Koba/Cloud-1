#!/usr/bin/env bash
# =============================================================================
#  Cloud-1 deploy
#
#  Runs on YOUR machine (the Ansible control node), not on the server:
#    1. Uses the system Ansible (core >= 2.15) or installs it in .venv (uv/pip)
#    2. Asks for the server (IP + domain) if the inventory has none
#    3. Asks for the secrets, writes ansible/vault/secrets.yml and encrypts it
#    4. Runs the playbook: SSH -> install Docker, firewall, stack...
#
#  Usage:
#    ./deploy.sh                      deploy to every server in the inventory
#    ./deploy.sh --add-host           add a server to the inventory, then deploy
#    ./deploy.sh --new-secrets        recreate the secrets file, then deploy
#    ./deploy.sh --edit-secrets       edit the encrypted secrets and exit
#    ./deploy.sh --limit server2      any other option goes to ansible-playbook
# =============================================================================

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ANSIBLE_DIR="$ROOT/ansible"
VENV="$ROOT/.venv"
INVENTORY="$ANSIBLE_DIR/inventory.ini"
SECRETS="$ANSIBLE_DIR/vault/secrets.yml"
PLACEHOLDER_IP="203.0.113."

GREEN='\033[0;32m'; YELLOW='\033[0;33m'; RED='\033[0;31m'; NC='\033[0m'
info()  { printf "${GREEN}==>${NC} %s\n" "$*"; }
warn()  { printf "${YELLOW}==>${NC} %s\n" "$*"; }
die()   { printf "${RED}Error:${NC} %s\n" "$*" >&2; exit 1; }

# ---------------------------------------------------------------- arguments
ADD_HOST=0; NEW_SECRETS=0; EDIT_SECRETS=0; PLAYBOOK_ARGS=()
while [ $# -gt 0 ]; do
	case "$1" in
		--add-host)     ADD_HOST=1 ;;
		--new-secrets)  NEW_SECRETS=1 ;;
		--edit-secrets) EDIT_SECRETS=1 ;;
		-h|--help)      sed -n '2,19p' "$0" | sed 's/^#  \{0,1\}//'; exit 0 ;;
		*)              PLAYBOOK_ARGS+=("$1") ;;
	esac
	shift
done

# ------------------------------------------------------------- 1. Ansible
# The playbook needs ansible-core >= 2.15 (deb822_repository module)
MIN_MINOR=15

# Exit 0 if the ansible-playbook in $1 is >= 2.$MIN_MINOR
ansible_ok() {
	local ver
	ver=$("$1" --version 2>/dev/null | head -1 | grep -oE '[0-9]+\.[0-9]+' | head -1) || return 1
	[ "${ver%%.*}" -gt 2 ] || { [ "${ver%%.*}" -eq 2 ] && [ "${ver#*.}" -ge "$MIN_MINOR" ]; }
}

setup_ansible() {
	local sys
	sys="$(command -v ansible-playbook || true)"

	if [ -n "$sys" ] && ansible_ok "$sys"; then
		info "Using system Ansible: $("$sys" --version | head -1)"
		export PATH="$(dirname "$sys"):$PATH"
	else
		[ -n "$sys" ] && warn "System Ansible is too old ($("$sys" --version | head -1)), using .venv"
		if [ ! -x "$VENV/bin/ansible-playbook" ]; then
			rm -rf "$VENV"    # leftover of a failed install
			if command -v uv >/dev/null; then
				# uv does not need python3-venv (and can fetch Python itself)
				info "Installing Ansible in $VENV (uv)"
				uv venv --quiet "$VENV"
				uv pip install --quiet --python "$VENV/bin/python" "ansible-core>=2.16,<2.22"
			else
				info "Installing Ansible in $VENV (venv + pip)"
				command -v python3 >/dev/null || die "python3 not found"
				python3 -m venv "$VENV" 2>/dev/null || { rm -rf "$VENV"; die \
					"python3-venv missing: install uv, python3-venv or ansible >= 2.$MIN_MINOR"; }
				"$VENV/bin/pip" install --quiet --upgrade pip
				"$VENV/bin/pip" install --quiet "ansible-core>=2.16,<2.22"
			fi
		fi
		export PATH="$VENV/bin:$PATH"
	fi

	# Needed collections (installed in ~/.ansible/collections, no sudo)
	if ! ansible-galaxy collection list community.general 2>/dev/null | grep -q '^community\.general '; then
		info "Installing Ansible collection community.general"
		ansible-galaxy collection install -r "$ANSIBLE_DIR/requirements.yml" >/dev/null
	fi
}

# ------------------------------------------------------------ 2. Inventory
has_hosts() {
	sed -n '/^\[cloud1\]/,/^\[/p' "$INVENTORY" \
		| grep -vE '^\s*(#|\[|$)' | grep -vq "$PLACEHOLDER_IP"
}

# Rebuild a pasted PEM key: header, base64 body in 64-char lines, footer.
# Fixes keys pasted in a single line or with spaces/blank lines.
normalize_pem() {
	python3 -I - "$1" <<'PY'
import re, sys
path = sys.argv[1]
text = open(path).read()
m = re.search(r"(-----BEGIN [A-Z ]*PRIVATE KEY-----)(.*?)(-----END [A-Z ]*PRIVATE KEY-----)", text, re.S)
if m:
    body = re.sub(r"[^A-Za-z0-9+/=]", "", m.group(2))
    lines = [body[i:i + 64] for i in range(0, len(body), 64)]
    open(path, "w").write("\n".join([m.group(1), *lines, m.group(3)]) + "\n")
PY
}

# ask_ssh_key DEST: copy or paste a private key (.pem) into DEST (mode 600).
# Returns 1 when the user wants the default key from ~/.ssh.
ask_ssh_key() {
	local dest="$1" src line
	echo "  SSH private key (.pem):"
	echo "    - paste the key here (-----BEGIN ... -----END ... KEY-----)"
	echo "    - or the path to the file (e.g. ~/Downloads/cloud1.pem)"
	echo "    - empty = use your default key in ~/.ssh"
	read -rp "  Key: " src
	src="${src%$'\r'}"
	[ -z "$src" ] && return 1

	mkdir -p "$(dirname "$dest")"
	( umask 077; : > "$dest" )
	if [ "$src" = "p" ] || [[ "$src" == -----BEGIN* ]]; then
		# Pasted key: the first line may already be in $src
		if [ "$src" = "p" ]; then
			echo "  Paste the key (from -----BEGIN to -----END ... KEY-----):"
		else
			printf '%s\n' "$src" >> "$dest"
		fi
		# Read until the END line (unless everything came in a single line)
		if [[ "$src" != *-----END*KEY----- ]]; then
			while IFS= read -rs line; do
				line="${line%$'\r'}"
				printf '%s\n' "$line" >> "$dest"
				[[ "$line" == *-----END*KEY----- ]] && break
			done
		fi
		normalize_pem "$dest"
		echo "  (key received)"
	else
		src="${src/#\~/$HOME}"
		[ -f "$src" ] || { rm -f "$dest"; die "key file not found: $src"; }
		tr -d '\r' < "$src" > "$dest"
	fi
	chmod 600 "$dest"

	grep -q -- '-----BEGIN .*PRIVATE KEY-----' "$dest" \
		&& grep -q -- '-----END .*PRIVATE KEY-----' "$dest" \
		|| { rm -f "$dest"; die "that does not look like a private key"; }
}

add_host() {
	local ip domain user n name key=""
	echo
	info "New server"
	read -rp "  Public IP or domain (e.g. 51.15.1.2 or cloud1.example.com): " ip
	if [[ "$ip" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]]; then
		read -rp "  Domain (e.g. cloud1.example.com, empty = use the IP): " domain
	elif [[ "$ip" =~ ^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)+$ ]]; then
		# A domain: SSH goes through DNS and it is also the site domain
		domain="$ip"
		local resolved
		resolved="$(getent ahostsv4 "$domain" 2>/dev/null | awk 'NR==1 {print $1}' || true)"
		if [ -n "$resolved" ]; then
			info "$domain -> $resolved"
		else
			warn "$domain does not resolve yet (DNS not propagated?)"
		fi
	else
		die "invalid IP or domain: $ip"
	fi
	read -rp "  SSH user (root, ubuntu on AWS...) [root]: " user
	user="${user:-root}"

	# Comment out the example host, then pick the first free serverN name
	sed -i -E "s/^(server[0-9]+ ansible_host=${PLACEHOLDER_IP//./\\.})/# \1/" "$INVENTORY"
	n=1
	while grep -qE "^server$n " "$INVENTORY"; do n=$((n + 1)); done
	name="server$n"

	# Keys live in ansible/keys/ (git-ignored); the path is relative to ansible/
	ask_ssh_key "$ANSIBLE_DIR/keys/$name.pem" && key="keys/$name.pem"

	local line="$name ansible_host=$ip domain=$domain"
	[ "$user" != "root" ] && line="$line ansible_user=$user"
	[ -n "$key" ] && line="$line ansible_ssh_private_key_file=$key"

	# Append the new host to [cloud1]
	sed -i "/^\[cloud1\]/a $line" "$INVENTORY"
	info "Added: $line"

	# Quick SSH check (only a warning: the server may still be booting)
	if ssh -o BatchMode=yes -o ConnectTimeout=10 -o StrictHostKeyChecking=no \
		-o UserKnownHostsFile=/dev/null -o LogLevel=ERROR \
		${key:+-i "$ANSIBLE_DIR/$key"} "$user@$ip" true 2>/dev/null; then
		info "SSH to $user@$ip OK"
	else
		warn "Cannot SSH to $user@$ip yet (still booting? wrong user/key?)"
	fi
}

# -------------------------------------------------------------- 3. Secrets
VAULT_PASS_FILE=""
cleanup() { [ -n "$VAULT_PASS_FILE" ] && rm -f "$VAULT_PASS_FILE"; }
trap cleanup EXIT

# ask_vault_password CONFIRM(0/1) [DEFAULT]
ask_vault_password() {
	local confirm="${1:-0}" def="${2:-}" p1 p2
	if [ -n "$def" ]; then
		read -rsp "Vault password (Enter = default password): " p1; echo
		p1="${p1:-$def}"
	else
		read -rsp "Vault password: " p1; echo
		[ -n "$p1" ] || die "empty vault password"
		if [ "$confirm" = 1 ]; then
			read -rsp "Repeat vault password: " p2; echo
			[ "$p1" = "$p2" ] || die "passwords do not match"
		fi
	fi
	VAULT_PASS_FILE="$(mktemp)"
	chmod 600 "$VAULT_PASS_FILE"
	printf '%s\n' "$p1" > "$VAULT_PASS_FILE"
}

# ask VAR "Prompt" [default] [optional(0/1)]
ask() {
	local __var="$1" prompt="$2" def="${3:-}" optional="${4:-0}" val
	if [ -n "$def" ]; then read -rp "  $prompt [$def]: " val; val="${val:-$def}"
	else read -rp "  $prompt: " val; fi
	[ -n "$val" ] || [ "$optional" = 1 ] || die "$prompt cannot be empty"
	printf -v "$__var" '%s' "$val"
}

check_password() {
	[ "${#2}" -ge 8 ] || die "$1: at least 8 characters"
	[[ "$2" != *"'"* ]] || die "$1: the ' character is not allowed"
}

# ask_password VAR "Prompt" [default]: Enter = default, typed = asked twice
ask_password() {
	local __var="$1" prompt="$2" def="${3:-}" p1 p2
	if [ -n "$def" ]; then
		read -rsp "  $prompt (Enter = default): " p1; echo
		[ -z "$p1" ] && { printf -v "$__var" '%s' "$def"; return; }
	else
		read -rsp "  $prompt: " p1; echo
	fi
	check_password "$prompt" "$p1"
	read -rsp "  Repeat: " p2; echo
	[ "$p1" = "$p2" ] || die "passwords do not match"
	printf -v "$__var" '%s' "$p1"
}

create_secrets() {
	local def_user def_pass mail_domain acme db_user db_pass db_root \
		wp_admin wp_admin_pass wp_admin_mail wp_user wp_user_pass wp_user_mail tmp

	# Emails default to <user>@<first domain in the inventory>
	mail_domain="$(grep -oE '^server[0-9]+ .*domain=[^ ]+' "$INVENTORY" \
		| grep -oE 'domain=[^ ]+' | head -1 | cut -d= -f2)"
	mail_domain="${mail_domain:-example.com}"

	echo
	info "Secrets (stored encrypted in ansible/vault/secrets.yml)"
	echo "  Defaults: every user/password below takes them when you press Enter."
	ask           def_user      "Default user"
	ask_password  def_pass      "Default password"
	[[ "$def_user" =~ ^[A-Za-z0-9_.-]+$ ]] || die "user: only letters, digits, _ . -"

	echo
	ask           wp_admin      "WordPress admin user" "$def_user"
	ask_password  wp_admin_pass "WordPress admin password" "$def_pass"
	ask           wp_admin_mail "WordPress admin email" "$wp_admin@$mail_domain"
	ask           wp_user       "WordPress second user (author)" "${def_user}2"
	ask_password  wp_user_pass  "WordPress second user password" "$def_pass"
	ask           wp_user_mail  "WordPress second user email" "$wp_user@$mail_domain"
	ask           db_user       "Database user" "$def_user"
	ask_password  db_pass       "Database password" "$def_pass"
	ask_password  db_root       "Database root password" "$def_pass"
	ask           acme          "Let's Encrypt email (optional, Enter = none)" "" 1
	[ "$wp_admin" != "$wp_user" ] || die "both WordPress users have the same name"
	[ "$wp_admin_mail" != "$wp_user_mail" ] || die "both WordPress users have the same email"

	echo
	info "Vault password (you will need it on every deploy)"
	ask_vault_password 1 "$def_pass"

	tmp="$(mktemp)"
	chmod 600 "$tmp"
	# Values go through the environment (not argv, visible in ps).
	# json.dumps gives valid, safely quoted YAML scalars.
	acme_email="$acme" db_user="$db_user" db_password="$db_pass" \
	db_root_password="$db_root" wp_admin_user="$wp_admin" \
	wp_admin_password="$wp_admin_pass" wp_admin_email="$wp_admin_mail" \
	wp_user="$wp_user" wp_user_password="$wp_user_pass" wp_user_email="$wp_user_mail" \
	python3 -I -c '
import json, os, sys
keys = ["acme_email", "db_user", "db_password", "db_root_password",
        "wp_admin_user", "wp_admin_password", "wp_admin_email",
        "wp_user", "wp_user_password", "wp_user_email"]
with open(sys.argv[1], "w") as f:
    f.write("---\n")
    for k in keys:
        f.write("vault_%s: %s\n" % (k, json.dumps(os.environ[k])))
' "$tmp"
	ansible-vault encrypt --vault-password-file "$VAULT_PASS_FILE" \
		--output "$SECRETS" "$tmp" >/dev/null
	rm -f "$tmp"
	info "Secrets encrypted. See/edit them with: ./deploy.sh --edit-secrets"
}

# ----------------------------------------------------------------- main
setup_ansible
cd "$ANSIBLE_DIR"

if [ "$EDIT_SECRETS" = 1 ]; then
	[ -f "$SECRETS" ] || die "no secrets file yet, run ./deploy.sh first"
	exec ansible-vault edit "$SECRETS"
fi

[ "$ADD_HOST" = 1 ] && add_host
has_hosts || { warn "No servers in ansible/inventory.ini"; add_host; }

if [ "$NEW_SECRETS" = 1 ] || [ ! -f "$SECRETS" ]; then
	[ -f "$SECRETS" ] && warn "Overwriting the existing secrets file"
	create_secrets
else
	ask_vault_password 0
fi

ls ~/.ssh/id_* >/dev/null 2>&1 || warn "No SSH key in ~/.ssh: create one with ssh-keygen -t ed25519"

echo
info "Deploying to: $(sed -n '/^\[cloud1\]/,/^\[/p' "$INVENTORY" | grep -oE '^server[0-9]+' | xargs)"
ansible-playbook playbook.yml --vault-password-file "$VAULT_PASS_FILE" "${PLAYBOOK_ARGS[@]}"
