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
#    ./deploy.sh --list               list the servers in the inventory
#    ./deploy.sh --remove-host        remove one server (and its key); removing
#                                     the last one (or all) also removes secrets
#    ./deploy.sh --remove | --reset   remove all servers, keys and secrets
#    ./deploy.sh --limit server2      any other option goes to ansible-playbook
#
#  Removing a server only touches local files: delete the machine itself
#  in your cloud provider.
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
ADD_HOST=0; NEW_SECRETS=0; EDIT_SECRETS=0; ACTION=""; PLAYBOOK_ARGS=()
while [ $# -gt 0 ]; do
	case "$1" in
		--add-host)     ADD_HOST=1 ;;
		--new-secrets)  NEW_SECRETS=1 ;;
		--edit-secrets) EDIT_SECRETS=1 ;;
		--list)         ACTION=list ;;
		--remove-host)  ACTION=remove ;;
		--reset|--remove) ACTION=reset ;;
		-h|--help)      sed -n '3,/^# =====/p' "$0" | sed '$d; s/^# \{0,2\}//'; exit 0 ;;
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

# Read one line into the given variable. If input is closed (Ctrl+D, pipe)
# stop instead of asking again forever.
rd()  { IFS= read -r "$@" || { echo; die "input closed"; }; }
# Report a wrong answer; the caller asks again
bad() { printf "  ${RED}x${NC} %s, try again\n" "$*"; }

IP_RE='^[0-9]{1,3}(\.[0-9]{1,3}){3}$'
DOMAIN_RE='^([A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?\.)+[A-Za-z]{2,}$'

# resolve_ip NAME: IPv4 of NAME. With dig it asks the domain's authoritative
# DNS (e.g. Namecheap's), which has the current value; public resolvers may
# keep returning an old IP for up to the TTL after a change.
# Sets RESOLVED_IP and RESOLVED_FROM (where the answer came from).
RESOLVED_IP=""; RESOLVED_FROM=""
resolve_ip() {
	local name="$1" zone ns="" ip=""
	if command -v dig >/dev/null; then
		zone="$name"
		while [[ "$zone" == *.* ]]; do
			ns="$(dig +short +time=3 +tries=1 NS "$zone" 2>/dev/null | head -1 || true)"
			[ -n "$ns" ] && break
			zone="${zone#*.}"
		done
		if [ -n "$ns" ]; then
			ip="$(dig +short +time=3 +tries=1 @"$ns" "$name" A 2>/dev/null \
				| grep -E "$IP_RE" | tail -1 || true)"
		fi
		if [ -n "$ip" ]; then
			RESOLVED_IP="$ip"; RESOLVED_FROM="authoritative DNS ${ns%.}"
			return
		fi
	fi
	RESOLVED_IP="$(getent ahostsv4 "$name" 2>/dev/null | awk 'NR==1 {print $1}' || true)"
	RESOLVED_FROM="system DNS, may be an old cached value"
}

# ask_ssh_key DEST: copy or paste a private key (.pem) into DEST (mode 600).
# Returns 1 when the user wants the default key from ~/.ssh.
ask_ssh_key() {
	local dest="$1" src line
	echo "  SSH private key (.pem):"
	echo "    - paste the key here (-----BEGIN ... -----END ... KEY-----)"
	echo "    - or the path to the file (e.g. ~/Downloads/cloud1.pem)"
	echo "    - empty = use your default key in ~/.ssh"
	mkdir -p "$(dirname "$dest")"
	while true; do
		rd -p "  Key: " src
		src="${src%$'\r'}"
		[ -z "$src" ] && { rm -f "$dest"; return 1; }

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
			if [ ! -f "$src" ]; then bad "file not found: $src"; continue; fi
			tr -d '\r' < "$src" > "$dest"
		fi
		chmod 600 "$dest"

		if grep -q -- '-----BEGIN .*PRIVATE KEY-----' "$dest" \
			&& grep -q -- '-----END .*PRIVATE KEY-----' "$dest"; then
			return 0
		fi
		bad "that does not look like a private key"
	done
}

add_host() {
	local ip domain user n name key="" resolved
	echo
	info "New server"
	while true; do
		rd -p "  Public IP or domain (e.g. 51.15.1.2 or cloud1.example.com): " ip
		ip="${ip//[[:space:]]/}"
		if [[ "$ip" =~ $IP_RE ]]; then
			while true; do
				rd -p "  Domain (e.g. cloud1.example.com, empty = use the IP): " domain
				domain="${domain//[[:space:]]/}"
				[ -z "$domain" ] || [[ "$domain" =~ $DOMAIN_RE ]] && break
				bad "invalid domain: $domain"
			done
			break
		elif [[ "$ip" =~ $DOMAIN_RE ]]; then
			# A domain: it is the site domain. For SSH we store the IP, because
			# right after a DNS change resolvers may still return the old one.
			domain="$ip"
			resolve_ip "$domain"
			resolved="$RESOLVED_IP"
			if [ -n "$resolved" ]; then
				info "$domain -> $resolved ($RESOLVED_FROM)"
			else
				warn "$domain does not resolve yet (DNS not propagated?)"
			fi
			while true; do
				if [ -n "$resolved" ]; then
					rd -p "  Server IP (check it in your provider panel) [$resolved]: " ip
					ip="${ip//[[:space:]]/}"; ip="${ip:-$resolved}"
				else
					rd -p "  Server IP (from your provider panel): " ip
					ip="${ip//[[:space:]]/}"
				fi
				[[ "$ip" =~ $IP_RE ]] && break
				bad "invalid IP: '$ip'"
			done
			break
		fi
		bad "invalid IP or domain: '$ip'"
	done
	rd -p "  SSH user (root, ubuntu on AWS...) [root]: " user
	user="${user//[[:space:]]/}"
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

	# Append the new host after the last one of [cloud1] (or after the header)
	local at
	at="$(awk '/^\[/ { in_g = ($0 == "[cloud1]"); if (in_g) last = NR; next }
		in_g && /^server[0-9]+ / { last = NR } END { print last }' "$INVENTORY")"
	sed -i "${at}a $line" "$INVENTORY"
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

# Host lines of the [cloud1] group
list_hosts() {
	sed -n '/^\[cloud1\]/,/^\[/p' "$INVENTORY" | grep -E '^server[0-9]+ ' || true
}

# "server1  cloud1.example.com  (key: keys/server1.pem)"
show_hosts() {
	local i=0 line
	while IFS= read -r line; do
		i=$((i + 1))
		printf "  %d) %s\n" "$i" "$(awk '{
			name=$1; host=""; key=""
			for (f = 2; f <= NF; f++) {
				if ($f ~ /^ansible_host=/) host = substr($f, 14)
				if ($f ~ /^ansible_ssh_private_key_file=/) key = "  (key: " substr($f, 30) ")"
			}
			printf "%-9s %s%s", name, host, key
		}' <<< "$line")"
	done < <(list_hosts)
	[ "$i" -gt 0 ] || echo "  (no servers)"
}

delete_host() {
	sed -i "/^$1 /d" "$INVENTORY"
	rm -f "$ANSIBLE_DIR/keys/$1.pem"
	info "Removed $1"
}

remove_hosts() {
	local choice names=() hosts=()
	mapfile -t hosts < <(list_hosts | awk '{print $1}')
	[ "${#hosts[@]}" -gt 0 ] || { info "No servers in the inventory"; return; }
	info "Servers:"
	show_hosts
	while true; do
		rd -p "  Remove which? (number, name, all; empty = cancel): " choice
		choice="${choice//[[:space:]]/}"
		[ -z "$choice" ] && { info "Nothing removed"; return; }
		if [ "$choice" = "all" ]; then
			names=("${hosts[@]}"); break
		elif [[ "$choice" =~ ^[0-9]+$ ]] && [ "$choice" -ge 1 ] && [ "$choice" -le "${#hosts[@]}" ]; then
			names=("${hosts[$((choice - 1))]}"); break
		elif printf '%s\n' "${hosts[@]}" | grep -qx -- "$choice"; then
			names=("$choice"); break
		fi
		bad "no server '$choice'"
	done
	for choice in "${names[@]}"; do delete_host "$choice"; done
	# No servers left: the secrets and keys are not needed any more
	if [ -z "$(list_hosts)" ]; then
		rm -rf "$ANSIBLE_DIR/keys"
		if [ -f "$SECRETS" ]; then rm -f "$SECRETS"; info "Secrets removed (no servers left)"; fi
	fi
	echo "  Remember to delete the machine(s) in your cloud provider."
}

reset_all() {
	local ok
	warn "This removes every server from the inventory, ansible/keys/ and the secrets."
	rd -p "  Are you sure? [y/N]: " ok
	[[ "$ok" =~ ^[yYsS]$ ]] || { info "Nothing removed"; return; }
	local name
	for name in $(list_hosts | awk '{print $1}'); do delete_host "$name"; done
	rm -rf "$ANSIBLE_DIR/keys"
	rm -f "$SECRETS"
	info "Secrets removed"
	echo "  Remember to delete the machine(s) in your cloud provider."
}

# -------------------------------------------------------------- 3. Secrets
VAULT_PASS_FILE=""
cleanup() { if [ -n "$VAULT_PASS_FILE" ]; then rm -f "$VAULT_PASS_FILE"; fi; }
trap cleanup EXIT

# ask_vault_password CONFIRM(0/1) [DEFAULT]
ask_vault_password() {
	local confirm="${1:-0}" def="${2:-}" p1 p2
	while true; do
		if [ -n "$def" ]; then
			rd -sp "Vault password (Enter = default password): " p1; echo
			p1="${p1:-$def}"
			break
		fi
		rd -sp "Vault password: " p1; echo
		[ -n "$p1" ] || { bad "empty password"; continue; }
		if [ "$confirm" = 1 ]; then
			rd -sp "Repeat vault password: " p2; echo
			[ "$p1" = "$p2" ] || { bad "passwords do not match"; continue; }
		fi
		break
	done
	VAULT_PASS_FILE="$(mktemp)"
	chmod 600 "$VAULT_PASS_FILE"
	printf '%s\n' "$p1" > "$VAULT_PASS_FILE"
}

USER_RE='^[A-Za-z0-9_.-]+$'
EMAIL_RE='^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$'

# ask VAR "Prompt" [default] [optional(0/1)] [regex]
ask() {
	local __var="$1" prompt="$2" def="${3:-}" optional="${4:-0}" re="${5:-}" val
	while true; do
		if [ -n "$def" ]; then rd -p "  $prompt [$def]: " val; val="${val:-$def}"
		else rd -p "  $prompt: " val; fi
		val="${val#"${val%%[![:space:]]*}"}"; val="${val%"${val##*[![:space:]]}"}"
		if [ -z "$val" ]; then
			[ "$optional" = 1 ] && break
			bad "it cannot be empty"; continue
		fi
		if [ -n "$re" ] && ! [[ "$val" =~ $re ]]; then
			bad "invalid value '$val'"; continue
		fi
		break
	done
	printf -v "$__var" '%s' "$val"
}

# ask_password VAR "Prompt" [default]: Enter = default, typed = asked twice
ask_password() {
	local __var="$1" prompt="$2" def="${3:-}" p1 p2
	while true; do
		if [ -n "$def" ]; then
			rd -sp "  $prompt (Enter = default): " p1; echo
			[ -z "$p1" ] && { printf -v "$__var" '%s' "$def"; return; }
		else
			rd -sp "  $prompt: " p1; echo
		fi
		[ "${#p1}" -ge 8 ]   || { bad "at least 8 characters"; continue; }
		[[ "$p1" != *"'"* ]] || { bad "the ' character is not allowed"; continue; }
		rd -sp "  Repeat: " p2; echo
		[ "$p1" = "$p2" ]    || { bad "passwords do not match"; continue; }
		printf -v "$__var" '%s' "$p1"
		return
	done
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
	ask           def_user      "Default user" "" 0 "$USER_RE"
	ask_password  def_pass      "Default password (min 8 chars)"

	echo
	ask           wp_admin      "WordPress admin user" "$def_user" 0 "$USER_RE"
	ask_password  wp_admin_pass "WordPress admin password" "$def_pass"
	ask           wp_admin_mail "WordPress admin email" "$wp_admin@$mail_domain" 0 "$EMAIL_RE"
	while true; do
		ask       wp_user       "WordPress second user (author)" "${wp_admin}2" 0 "$USER_RE"
		[ "$wp_user" != "$wp_admin" ] && break
		bad "it must be different from the admin user"
	done
	ask_password  wp_user_pass  "WordPress second user password" "$def_pass"
	while true; do
		ask       wp_user_mail  "WordPress second user email" "$wp_user@$mail_domain" 0 "$EMAIL_RE"
		[ "$wp_user_mail" != "$wp_admin_mail" ] && break
		bad "it must be different from the admin email"
	done
	ask           db_user       "Database user" "$def_user" 0 "$USER_RE"
	ask_password  db_pass       "Database password" "$def_pass"
	ask_password  db_root       "Database root password" "$def_pass"
	ask           acme          "Let's Encrypt email (optional, Enter = none)" "" 1 "$EMAIL_RE"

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
case "$ACTION" in
	list)   info "Servers:"; show_hosts; exit 0 ;;
	remove) remove_hosts; exit 0 ;;
	reset)  reset_all; exit 0 ;;
esac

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
	echo
	info "Using the existing secrets (ansible/vault/secrets.yml)"
	echo "  To enter them again: ./deploy.sh --new-secrets"
	ask_vault_password 0
fi

# Hosts without their own .pem use ~/.ssh
if list_hosts | grep -vq 'ansible_ssh_private_key_file=' && ! ls ~/.ssh/id_* >/dev/null 2>&1; then
	warn "No SSH key in ~/.ssh: create one with ssh-keygen -t ed25519"
fi

echo
info "Deploying to: $(sed -n '/^\[cloud1\]/,/^\[/p' "$INVENTORY" | grep -oE '^server[0-9]+' | xargs)"
ansible-playbook playbook.yml --vault-password-file "$VAULT_PASS_FILE" "${PLAYBOOK_ARGS[@]}"
