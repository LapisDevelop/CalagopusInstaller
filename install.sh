#!/usr/bin/env bash

# ==============================================================================
#  Automated Calagopus Installer by Lapis Development
#  Panel, Wings, and All-in-One deployments with optional HTTPS and Heavy images
# ==============================================================================

set -Eeuo pipefail
umask 077

# `su` without a dash on Debian leaves the sbin directories out of PATH.
export PATH="$PATH:/usr/local/sbin:/usr/sbin:/sbin"

# Installation paths and upstream files.
readonly PANEL_INSTALL_DIR="/opt/calagopus-panel"
readonly WINGS_INSTALL_DIR="/opt/calagopus-wings"
readonly PANEL_COMPOSE_BASE_URL="https://raw.githubusercontent.com/calagopus/panel/refs/heads/main"
readonly WINGS_COMPOSE_URL="https://raw.githubusercontent.com/calagopus/wings/refs/heads/main/compose.local.yml"

# Keep in sync with compatibility table in README.md (ID:VERSION_ID from /etc/os-release).
readonly TESTED_SYSTEMS="ubuntu:26.10 ubuntu:26.04  ubuntu:24.04 ubuntu:22.04 debian:13"
readonly UNTESTED_SYSTEMS="debian:11 debian:12"

DOCKER_REPO_OS=""
DOCKER_REPO_SUITE=""

INSTALL_DIR=""
CONFIG_FILE=""
STATE_FILE=""

DOMAIN=""
PUBLIC_IP=""
ACCESS_MODE=""
WINGS_ACCESS_MODE=""
DEPLOYMENT_MODE=""
IMAGE_VARIANT=""
ADMIN_USERNAME=""
ADMIN_EMAIL=""
ADMIN_FIRST_NAME=""
ADMIN_LAST_NAME=""
ADMIN_PASSWORD="${CALAGOPUS_ADMIN_PASSWORD:-}"
ADMIN_NAMES_COLLECTED=false
FINISH_ONLY=false
SKIP_DNS_CHECK=false
SWITCH_TO_HEAVY=false
UPDATE=false
CHECK_ONLY=false
ASKED_INTERACTIVELY=false
# When the user chooses to change their answers, the earlier ones become the defaults.
EDITING=false
declare -A PREVIOUS=()

# ------------------------------------------------------------------------------
# Output and error handling
# ------------------------------------------------------------------------------

if [[ -t 1 ]]; then
    readonly BOLD=$'\033[1m'
    readonly BLUE=$'\033[34m'
    readonly GREEN=$'\033[32m'
    readonly YELLOW=$'\033[33m'
    readonly RED=$'\033[31m'
    readonly RESET=$'\033[0m'
else
    readonly BOLD=""
    readonly BLUE=""
    readonly GREEN=""
    readonly YELLOW=""
    readonly RED=""
    readonly RESET=""
fi

info() { printf '%s==>%s %s\n' "$BLUE" "$RESET" "$*"; }
success() { printf '%s==>%s %s\n' "$GREEN" "$RESET" "$*"; }
warn() { printf '%sWarning:%s %s\n' "$YELLOW" "$RESET" "$*" >&2; }
die() { printf '%sError:%s %s\n' "$RED" "$RESET" "$*" >&2; exit 1; }
cancel() { printf '%s==>%s Installation cancelled; nothing was changed.\n' "$YELLOW" "$RESET"; exit 0; }
# /dev/tty can exist with open permissions but still fail to open without a controlling terminal.
has_terminal() { { true < /dev/tty > /dev/tty; } 2>/dev/null; }
read_terminal() {
    ASKED_INTERACTIVELY=true
    read "$@" < /dev/tty || die "could not read from the terminal"
}

print_banner() {
    cat <<EOF

${BLUE}${BOLD}============================================================
               Automated Calagopus Installer
                    by Lapis Development
============================================================${RESET}

EOF
}

confirm_default_yes() {
    local prompt=$1 answer=""

    while true; do
        read_terminal -r -p "$prompt [Y/n] " answer
        answer=$(clean_input "$answer")
        case "${answer,,}" in
            ""|y|yes) return 0 ;;
            n|no) return 1 ;;
            *) printf 'Please answer y or n.\n' > /dev/tty ;;
        esac
    done
}

confirm_default_no() {
    local prompt=$1 answer=""

    while true; do
        read_terminal -r -p "$prompt [y/N] " answer
        answer=$(clean_input "$answer")
        case "${answer,,}" in
            y|yes) return 0 ;;
            ""|n|no) return 1 ;;
            *) printf 'Please answer y or n.\n' > /dev/tty ;;
        esac
    done
}

# Ask a yes/no question whose default (on Enter) is "yes" or "no".
confirm_default() {
    if [[ $2 == "yes" ]]; then
        confirm_default_yes "$1"
    else
        confirm_default_no "$1"
    fi
}

# Show password length without showing the password itself.
read_password_masked() {
    local prompt=$1 target=$2 character value=""

    ASKED_INTERACTIVELY=true
    printf '%s' "$prompt" > /dev/tty
    while IFS= read -r -s -n 1 character; do
        [[ -n $character ]] || break
        case "$character" in
            $'\177'|$'\b')
                if [[ -n $value ]]; then
                    value=${value%?}
                    printf '\b \b' > /dev/tty
                fi
                ;;
            *)
                value+=$character
                printf '*' > /dev/tty
                ;;
        esac
    done < /dev/tty
    printf '\n' > /dev/tty
    printf -v "$target" '%s' "$value"
}

on_error() {
    local exit_code=$?
    # A failure inside $(...) would otherwise print this error more than once; only print it from the main script.
    ((BASH_SUBSHELL == 0)) || exit "$exit_code"
    printf '%sError:%s installation stopped at line %s (exit %s).\n' "$RED" "$RESET" "$1" "$exit_code" >&2
    printf 'Failed command: %s\n' "$2" >&2
    if [[ -n $INSTALL_DIR && -f "${INSTALL_DIR}/compose.yml" ]]; then
        printf 'Inspect the stack with: cd %s && docker compose ps && docker compose logs --tail 100\n' "$INSTALL_DIR" >&2
    fi
    exit "$exit_code"
}
trap 'on_error "$LINENO" "$BASH_COMMAND"' ERR

# ------------------------------------------------------------------------------
# Command-line options
# ------------------------------------------------------------------------------

usage() {
    cat <<'EOF'
Install Calagopus AIO, a standalone Panel, or a standalone Wings node.

Usage:
  sudo bash install.sh [options]
  sudo bash install.sh --finish
  sudo bash install.sh --switch-to-heavy
  sudo bash install.sh --update
  sudo bash install.sh --check

Options:
  --mode MODE             Deployment mode: aio, panel, or wings
  --aio                   Alias for --mode aio (Panel + integrated Wings)
  --panel-only            Alias for --mode panel
  --wings-only            Alias for --mode wings
  --heavy                 Install a Panel image with extension support
  --basic                 Install a smaller Panel image without extension builds
  --switch-to-heavy       Convert an existing basic Panel/AIO installation
  --domain HOSTNAME       Serve the Panel or Wings through Caddy with HTTPS
  --no-domain             Serve the Panel at http://PUBLIC_IP:8000 (Panel/AIO only)
  --wings-proxy-mode      Use Panel Wings Proxy Mode instead of public Wings HTTPS
  --public-ip IPV4        Panel public/DNS IPv4 or Wings address reachable by Panel
  --admin-username USER   Initial administrator username (3-15 letters/numbers/_)
  --admin-email EMAIL     Initial administrator email address
  --admin-first-name NAME Optional administrator first name
  --admin-last-name NAME  Optional administrator last name
  --finish                Resume an interrupted install (and Panel publish step)
  --update                Update an installed Panel or Wings; rolls back on failure
  --check                 Check the health of an installed Panel or Wings
  --skip-dns-check        Do not require the domain's A record to match --public-ip
  -h, --help              Show this help

For unattended setup, set the CALAGOPUS_ADMIN_PASSWORD environment variable.
It is never saved by the installer.
EOF
}

parse_options() {
    while (($#)); do
        case "$1" in
            --domain)
                (($# >= 2)) || die "--domain requires a hostname"
                [[ -z $ACCESS_MODE || $ACCESS_MODE == "domain" ]] || die "--domain and --no-domain cannot be used together"
                ACCESS_MODE="domain"; DOMAIN=$(normalize_domain "$2"); shift 2 ;;
            --mode)
                (($# >= 2)) || die "--mode requires aio, panel, or wings"
                [[ -z $DEPLOYMENT_MODE || $DEPLOYMENT_MODE == "$(normalize_mode "$2")" ]] || die "deployment mode was specified more than once"
                DEPLOYMENT_MODE=$(normalize_mode "$2"); shift 2 ;;
            --aio)
                [[ -z $DEPLOYMENT_MODE || $DEPLOYMENT_MODE == "aio" ]] || die "deployment mode was specified more than once"
                DEPLOYMENT_MODE="aio"; shift ;;
            --panel-only)
                [[ -z $DEPLOYMENT_MODE || $DEPLOYMENT_MODE == "panel" ]] || die "deployment mode was specified more than once"
                DEPLOYMENT_MODE="panel"; shift ;;
            --wings-only)
                [[ -z $DEPLOYMENT_MODE || $DEPLOYMENT_MODE == "wings" ]] || die "deployment mode was specified more than once"
                DEPLOYMENT_MODE="wings"; shift ;;
            --heavy)
                [[ -z $IMAGE_VARIANT || $IMAGE_VARIANT == "heavy" ]] || die "--heavy and --basic cannot be used together"
                IMAGE_VARIANT="heavy"; shift ;;
            --basic)
                [[ -z $IMAGE_VARIANT || $IMAGE_VARIANT == "basic" ]] || die "--heavy and --basic cannot be used together"
                IMAGE_VARIANT="basic"; shift ;;
            --switch-to-heavy) SWITCH_TO_HEAVY=true; shift ;;
            --no-domain)
                [[ -z $ACCESS_MODE || $ACCESS_MODE == "ip" ]] || die "--domain and --no-domain cannot be used together"
                ACCESS_MODE="ip"; shift ;;
            --wings-proxy-mode)
                [[ -z $WINGS_ACCESS_MODE || $WINGS_ACCESS_MODE == "proxy" ]] || die "Wings access mode was specified more than once"
                WINGS_ACCESS_MODE="proxy"; shift ;;
            --public-ip)
                (($# >= 2)) || die "--public-ip requires an IPv4 address"
                PUBLIC_IP=$(normalize_ipv4 "$2"); shift 2 ;;
            --admin-username)
                (($# >= 2)) || die "--admin-username requires a username"
                ADMIN_USERNAME=$(normalize_admin_username "$2"); shift 2 ;;
            --admin-email)
                (($# >= 2)) || die "--admin-email requires an email address"
                ADMIN_EMAIL=$(normalize_admin_email "$2"); shift 2 ;;
            --admin-first-name)
                (($# >= 2)) || die "--admin-first-name requires a value"
                ADMIN_FIRST_NAME=$(clean_input "$2"); shift 2 ;;
            --admin-last-name)
                (($# >= 2)) || die "--admin-last-name requires a value"
                ADMIN_LAST_NAME=$(clean_input "$2"); shift 2 ;;
            --finish) FINISH_ONLY=true; shift ;;
            --update) UPDATE=true; shift ;;
            --check) CHECK_ONLY=true; shift ;;
            --skip-dns-check) SKIP_DNS_CHECK=true; shift ;;
            -h|--help) usage; exit 0 ;;
            *) die "unknown option: $1" ;;
        esac
    done
}

# ------------------------------------------------------------------------------
# Input normalization
# ------------------------------------------------------------------------------

# Remove leading and trailing whitespace, including the \r a Windows paste leaves behind.
trim() {
    local value=$1
    while [[ $value == [[:space:]]* ]]; do
        value=${value#?}
    done
    while [[ $value == *[[:space:]] ]]; do
        value=${value%?}
    done
    printf '%s' "$value"
}

# Trim the input and remove one pair of wrapping quotes or brackets: "x", 'x' or <x>.
clean_input() {
    local value first last
    value=$(trim "$1")
    first=${value:0:1}
    last=${value: -1}
    if [[ ${#value} -ge 2 && ( "$first$last" == '""' || "$first$last" == "''" || "$first$last" == "<>" ) ]]; then
        value=$(trim "${value:1:${#value}-2}")
    fi
    printf '%s' "$value"
}

# Reduce a pasted URL such as "HTTPS://user@Panel.Example.com:443/path?x#y" to its hostname.
normalize_host() {
    local value
    value=$(clean_input "$1")
    value=${value,,}                # lowercase
    value=${value#*://}             # drop "https://" or any other scheme
    while [[ $value == /* ]]; do    # drop stray leading slashes, as in "//host"
        value=${value#/}
    done
    value=${value%%[/?#\\]*}        # drop any path, query or #fragment
    value=${value##*@}              # drop "user:password@"
    value=${value%%:*}              # drop ":port"
    while [[ $value == *. ]]; do    # drop trailing dots
        value=${value%.}
    done
    printf '%s' "$value"
}

normalize_domain() {
    normalize_host "$1"
}

# Also drop leading zeros so "010.0.0.1" matches DNS answers.
normalize_ipv4() {
    local value a b c d
    value=$(normalize_host "$1")
    if [[ $value =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then
        IFS=. read -r a b c d <<< "$value"
        value="$((10#$a)).$((10#$b)).$((10#$c)).$((10#$d))"
    fi
    printf '%s' "$value"
}

normalize_mode() {
    local value
    value=$(clean_input "$1")
    value=${value,,}
    case "$value" in
        all-in-one|allinone|all) value="aio" ;;
        panel-only) value="panel" ;;
        wings-only|node) value="wings" ;;
    esac
    printf '%s' "$value"
}

normalize_admin_username() {
    local value
    value=$(clean_input "$1")
    printf '%s' "${value#@}"
}

# Strip "mailto:" and lowercase the domain part; the local part keeps its case.
normalize_admin_email() {
    local value
    value=$(clean_input "$1")
    [[ ${value,,} == mailto:* ]] && value=$(clean_input "${value:7}")
    if [[ $value == *@* ]]; then
        local domain_part=${value##*@}
        domain_part=${domain_part,,}
        while [[ $domain_part == *. ]]; do domain_part=${domain_part%.}; done
        value="${value%@*}@${domain_part}"
    fi
    printf '%s' "$value"
}

# ------------------------------------------------------------------------------
# Input validation
# ------------------------------------------------------------------------------

validate_ipv4() {
    local ip=$1 octet
    [[ $ip =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || return 1
    IFS=. read -r -a octets <<< "$ip"
    for octet in "${octets[@]}"; do
        ((10#$octet <= 255)) || return 1
    done
}

valid_domain() {
    [[ ${#1} -le 253 && $1 =~ ^([a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?\.)+[a-zA-Z]{2,63}$ ]]
}

valid_admin_username() {
    [[ $1 =~ ^[a-zA-Z0-9_]{3,15}$ ]]
}

valid_admin_email() {
    local email=$1 user_part domain_part
    local user_pattern=$'^[a-zA-Z0-9.!#$%&\'*+/=?^_`{|}~-]+$'
    local domain_pattern='^[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?(\.[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?)*$'

    [[ $email == *@* && $email != *@*@* && $email != *[[:space:]]* ]] || return 1
    user_part=${email%@*}
    domain_part=${email#*@}
    ((${#user_part} >= 1 && ${#user_part} <= 64 && ${#domain_part} >= 1 && ${#domain_part} <= 255)) || return 1
    [[ $user_part =~ $user_pattern && $domain_part =~ $domain_pattern ]]
}

valid_admin_name() {
    [[ $1 != *$'\n'* && ${#1} -le 255 ]]
}

valid_admin_password() {
    ((${#1} >= 8 && ${#1} <= 512))
}

validate_admin_inputs() {
    valid_admin_username "$ADMIN_USERNAME" \
        || die "administrator username must contain 3-15 letters, numbers, or underscores"
    valid_admin_email "$ADMIN_EMAIL" \
        || die "invalid administrator email address"
    valid_admin_name "$ADMIN_FIRST_NAME" \
        || die "administrator first name must be at most 255 characters on one line"
    valid_admin_name "$ADMIN_LAST_NAME" \
        || die "administrator last name must be at most 255 characters on one line"
    valid_admin_password "$ADMIN_PASSWORD" \
        || die "administrator password must contain 8-512 characters"
}

panel_url() {
    if [[ $ACCESS_MODE == "domain" ]]; then
        printf 'https://%s' "$DOMAIN"
    else
        printf 'http://%s:8000' "$PUBLIC_IP"
    fi
}

# ------------------------------------------------------------------------------
# Installation choices and saved state
# ------------------------------------------------------------------------------

set_install_paths() {
    case "$DEPLOYMENT_MODE" in
        aio|panel) INSTALL_DIR=$PANEL_INSTALL_DIR ;;
        wings) INSTALL_DIR=$WINGS_INSTALL_DIR ;;
        *) die "invalid deployment mode: $DEPLOYMENT_MODE" ;;
    esac
    CONFIG_FILE="${INSTALL_DIR}/.installer.conf"
    STATE_FILE="${INSTALL_DIR}/.installer-state"
}

# Ask which parts of Calagopus should be installed.
select_deployment() {
    local answer default
    if [[ -z $DEPLOYMENT_MODE ]]; then
        has_terminal || die "without an interactive terminal, provide --mode aio, --mode panel, or --mode wings"
        case "${PREVIOUS[mode]:-}" in
            panel) default=2 ;;
            wings) default=3 ;;
            *) default=1 ;;
        esac
        while true; do
            cat <<'EOF'
Choose what to install:
  1) All-in-One
  2) Panel only
  3) Wings only
EOF
            $EDITING || printf '  4) Switch an existing Panel/AIO installation to Heavy\n'
            read_terminal -r -p "Selection [$default]: " answer
            answer=$(clean_input "$answer")
            answer=${answer%[.)]}
            case "${answer:-$default}" in
                1) DEPLOYMENT_MODE="aio"; break ;;
                2) DEPLOYMENT_MODE="panel"; break ;;
                3) DEPLOYMENT_MODE="wings"; break ;;
                4)
                    if $EDITING; then
                        warn "Choose 1, 2, or 3."
                        continue
                    fi
                    DEPLOYMENT_MODE="panel"; IMAGE_VARIANT="heavy"; SWITCH_TO_HEAVY=true; break
                    ;;
                *) warn "Choose 1, 2, 3, or 4." ;;
            esac
        done
    fi
    [[ $DEPLOYMENT_MODE == "aio" || $DEPLOYMENT_MODE == "panel" || $DEPLOYMENT_MODE == "wings" ]] \
        || die "--mode must be aio, panel, or wings"

    if [[ $DEPLOYMENT_MODE == "wings" ]]; then
        [[ -z $IMAGE_VARIANT || $IMAGE_VARIANT == "basic" ]] || die "Wings has no heavy image; --heavy applies only to Panel and AIO"
        [[ -z $ADMIN_USERNAME && -z $ADMIN_EMAIL && -z $ADMIN_FIRST_NAME && -z $ADMIN_LAST_NAME ]] \
            || die "administrator options apply only to Panel and AIO installations"
        [[ $ACCESS_MODE != "ip" ]] || die "--no-domain applies only to Panel and AIO; use --wings-proxy-mode when Wings has no domain"

        if [[ -n $DOMAIN ]]; then
            [[ -z $WINGS_ACCESS_MODE ]] || die "--domain and --wings-proxy-mode cannot be used together"
            WINGS_ACCESS_MODE="caddy"
            ACCESS_MODE="domain"
        elif [[ -z $WINGS_ACCESS_MODE ]]; then
            has_terminal || die "for unattended Wings installation, provide --domain HOSTNAME or --wings-proxy-mode"
            [[ ${PREVIOUS[wings_access]:-} == "proxy" ]] && default=2 || default=1
            while true; do
                cat <<'EOF'
How should Wings be securely reached?
  1) Caddy with automatic HTTPS (recommended)
  2) Panel Wings Proxy Mode
EOF
                read_terminal -r -p "Selection [$default]: " answer
                answer=$(clean_input "$answer")
                answer=${answer%[.)]}
                case "${answer:-$default}" in
                    1) WINGS_ACCESS_MODE="caddy"; ACCESS_MODE="domain"; break ;;
                    2) WINGS_ACCESS_MODE="proxy"; break ;;
                    *) warn "Choose 1 or 2." ;;
                esac
            done
        fi
        IMAGE_VARIANT="basic"
    else
        [[ -z $WINGS_ACCESS_MODE ]] || die "--wings-proxy-mode applies only to Wings installations"
    fi

    if [[ $DEPLOYMENT_MODE != "wings" && -z $IMAGE_VARIANT ]]; then
        if ! has_terminal; then
            IMAGE_VARIANT="heavy"
        else
            default="yes"
            if [[ ${PREVIOUS[image]:-} == "basic" && ${PREVIOUS[mode]:-} != "wings" ]]; then
                default="no"
            fi
            if confirm_default "Enable extension installation with the larger Heavy image?" "$default"; then
                IMAGE_VARIANT="heavy"
            else
                IMAGE_VARIANT="basic"
            fi
        fi
    fi
    set_install_paths
}

validate_inputs() {
    [[ $DEPLOYMENT_MODE == "aio" || $DEPLOYMENT_MODE == "panel" || $DEPLOYMENT_MODE == "wings" ]] \
        || die "invalid deployment mode: $DEPLOYMENT_MODE"
    [[ $IMAGE_VARIANT == "basic" || $IMAGE_VARIANT == "heavy" ]] || die "invalid image variant: $IMAGE_VARIANT"
    validate_ipv4 "$PUBLIC_IP" || die "invalid VPS IPv4 address: $PUBLIC_IP"
    if [[ $DEPLOYMENT_MODE == "wings" ]]; then
        [[ $IMAGE_VARIANT == "basic" ]] || die "Wings does not have a heavy image"
        [[ $WINGS_ACCESS_MODE == "caddy" || $WINGS_ACCESS_MODE == "proxy" ]] || die "invalid Wings access mode"
        if [[ $WINGS_ACCESS_MODE == "caddy" ]]; then
            valid_domain "$DOMAIN" || die "invalid Wings domain name: $DOMAIN"
        else
            [[ -z $DOMAIN ]] || die "Wings Proxy Mode cannot be combined with --domain"
        fi
        return
    fi
    [[ $ACCESS_MODE == "domain" || $ACCESS_MODE == "ip" ]] || die "choose --domain HOSTNAME or --no-domain"
    if [[ $ACCESS_MODE == "domain" ]]; then
        valid_domain "$DOMAIN" || die "invalid domain name: $DOMAIN"
    fi
}

# Detect the address that Panel or Wings should advertise.
is_private_ipv4() {
    local ip=$1 first second
    IFS=. read -r first second _ <<< "$ip"
    ((first == 10)) \
        || ((first == 127)) \
        || ((first == 169 && second == 254)) \
        || ((first == 172 && second >= 16 && second <= 31)) \
        || ((first == 192 && second == 168))
}

route_source_ipv4() {
    local destination=$1
    command -v ip >/dev/null || return 1
    ip -4 route get "$destination" 2>/dev/null \
        | awk '{for (i = 1; i <= NF; i++) if ($i == "src") {print $(i + 1); exit}}'
}

detect_host_address() {
    local candidate=""

    # Ask Linux which local address it uses for normal outbound traffic.
    if [[ -z $PUBLIC_IP && ( $ACCESS_MODE == "ip" || $WINGS_ACCESS_MODE == "proxy" ) ]]; then
        candidate=$(route_source_ipv4 1.1.1.1 || true)
        if validate_ipv4 "$candidate" 2>/dev/null; then
            PUBLIC_IP=$candidate
        fi
    fi

    # Fall back to public IP lookup.
    if [[ -z $PUBLIC_IP ]] && command -v curl >/dev/null; then
        candidate=$(curl -4fsS --connect-timeout 3 --max-time 5 https://api.ipify.org 2>/dev/null || true)
        if validate_ipv4 "$candidate" 2>/dev/null; then
            PUBLIC_IP=$candidate
        fi
    fi
}

# Show the address the domain's DNS record must point at before asking for it.
show_dns_hint() {
    if [[ -n $PUBLIC_IP ]]; then
        info "This server's IPv4 address is $PUBLIC_IP"
        info "Create a DNS A record for your domain pointing to $PUBLIC_IP (and no AAAA record) before continuing"
    else
        warn "Could not detect this server's IPv4 address; point your domain's A record at the server's public IP"
    fi
}

warn_invalid_domain() {
    if validate_ipv4 "$DOMAIN"; then
        warn "That is an IP address. HTTPS needs a domain name, e.g., $1."
    else
        warn "Enter a valid domain name, e.g., $1."
    fi
}

# Collect network and administrator details.
prompt_inputs() {
    if [[ $DEPLOYMENT_MODE == "wings" ]]; then
        detect_host_address
        if [[ $WINGS_ACCESS_MODE == "caddy" && -z $DOMAIN ]]; then
            has_terminal || die "--domain requires a hostname"
            show_dns_hint
            while true; do
                read_terminal -r -p "Wings domain (for example node.example.com)${PREVIOUS[domain]:+ [${PREVIOUS[domain]}]}: " DOMAIN
                DOMAIN=$(normalize_domain "$DOMAIN")
                DOMAIN=${DOMAIN:-${PREVIOUS[domain]:-}}
                valid_domain "$DOMAIN" && break
                warn_invalid_domain "node.example.com"
                DOMAIN=""
            done
        fi
        [[ -n $PUBLIC_IP ]] \
            || die "could not automatically detect the Wings host address; provide --public-ip IPV4"
        validate_inputs
        if [[ $WINGS_ACCESS_MODE == "caddy" ]]; then
            info "Installing Wings at https://${DOMAIN}"
        else
            info "Installing Wings for Panel Wings Proxy Mode on $PUBLIC_IP"
        fi
        is_private_ipv4 "$PUBLIC_IP" && warn "$PUBLIC_IP is private; the Panel must be able to reach this LAN/VPN address"
        if [[ $WINGS_ACCESS_MODE == "caddy" ]]; then
            preflight_dns
        fi
        return
    fi
    if [[ -z $ACCESS_MODE ]]; then
        has_terminal || die "without an interactive terminal, provide --domain HOSTNAME or --no-domain"
        local default="yes"
        [[ ${PREVIOUS[access]:-} == "ip" ]] && default="no"
        if confirm_default "Use a domain with automatic HTTPS?" "$default"; then
            ACCESS_MODE="domain"
        else
            ACCESS_MODE="ip"
        fi
    fi
    detect_host_address

    if [[ $ACCESS_MODE == "domain" && -z $DOMAIN ]]; then
        has_terminal || die "--domain requires a hostname"
        show_dns_hint
        while true; do
            read_terminal -r -p "Panel domain (for example panel.example.com)${PREVIOUS[domain]:+ [${PREVIOUS[domain]}]}: " DOMAIN
            DOMAIN=$(normalize_domain "$DOMAIN")
            DOMAIN=${DOMAIN:-${PREVIOUS[domain]:-}}
            valid_domain "$DOMAIN" && break
            warn_invalid_domain "panel.example.com"
            DOMAIN=""
        done
    fi

    [[ -n $PUBLIC_IP ]] \
        || die "could not automatically detect the VPS IPv4 address; provide --public-ip IPV4"
    validate_inputs

    if is_private_ipv4 "$PUBLIC_IP"; then
        warn "$PUBLIC_IP is a private address; the panel will only be reachable over that LAN/VPN unless you configure NAT or port forwarding"
    fi
    if [[ $ACCESS_MODE == "domain" ]]; then
        preflight_dns
    fi
}

prompt_admin_inputs() {
    local password_confirmation password_prompt default_username=${PREVIOUS[username]:-admin}
    [[ $DEPLOYMENT_MODE != "wings" ]] || return

    if [[ -z $ADMIN_USERNAME ]]; then
        has_terminal || die "provide --admin-username for an unattended Panel install"
        while true; do
            read_terminal -r -p "Initial administrator username (3-15 letters, numbers, or underscores) [$default_username]: " ADMIN_USERNAME
            ADMIN_USERNAME=$(normalize_admin_username "$ADMIN_USERNAME")
            ADMIN_USERNAME=${ADMIN_USERNAME:-$default_username}
            valid_admin_username "$ADMIN_USERNAME" && break
            warn "Username must contain 3-15 letters, numbers, or underscores."
            ADMIN_USERNAME=""
        done
    fi
    if [[ -z $ADMIN_EMAIL ]]; then
        has_terminal || die "provide --admin-email for an unattended Panel install"
        while true; do
            read_terminal -r -p "Initial administrator email${PREVIOUS[email]:+ [${PREVIOUS[email]}]}: " ADMIN_EMAIL
            ADMIN_EMAIL=$(normalize_admin_email "$ADMIN_EMAIL")
            ADMIN_EMAIL=${ADMIN_EMAIL:-${PREVIOUS[email]:-}}
            valid_admin_email "$ADMIN_EMAIL" && break
            warn "Enter a valid email address, e.g., admin@example.com."
            ADMIN_EMAIL=""
        done
    fi
    if [[ $ADMIN_NAMES_COLLECTED == false && -z $ADMIN_FIRST_NAME ]] && has_terminal; then
        while true; do
            read_terminal -r -p "Administrator first name (optional, up to 255 characters)${PREVIOUS[first_name]:+ [${PREVIOUS[first_name]}, - to clear]}: " ADMIN_FIRST_NAME
            ADMIN_FIRST_NAME=$(clean_input "$ADMIN_FIRST_NAME")
            case "$ADMIN_FIRST_NAME" in
                "") ADMIN_FIRST_NAME=${PREVIOUS[first_name]:-} ;;
                -) ADMIN_FIRST_NAME="" ;;
            esac
            valid_admin_name "$ADMIN_FIRST_NAME" && break
            warn "First name must be no more than 255 characters on one line."
            ADMIN_FIRST_NAME=""
        done
    fi
    if [[ $ADMIN_NAMES_COLLECTED == false && -z $ADMIN_LAST_NAME ]] && has_terminal; then
        while true; do
            read_terminal -r -p "Administrator last name (optional, up to 255 characters)${PREVIOUS[last_name]:+ [${PREVIOUS[last_name]}, - to clear]}: " ADMIN_LAST_NAME
            ADMIN_LAST_NAME=$(clean_input "$ADMIN_LAST_NAME")
            case "$ADMIN_LAST_NAME" in
                "") ADMIN_LAST_NAME=${PREVIOUS[last_name]:-} ;;
                -) ADMIN_LAST_NAME="" ;;
            esac
            valid_admin_name "$ADMIN_LAST_NAME" && break
            warn "Last name must be no more than 255 characters on one line."
            ADMIN_LAST_NAME=""
        done
    fi
    ADMIN_NAMES_COLLECTED=true
    if [[ -z $ADMIN_PASSWORD ]]; then
        has_terminal || die "set CALAGOPUS_ADMIN_PASSWORD for an unattended Panel install"
        password_prompt="Initial administrator password (8-512 characters): "
        if [[ -n ${PREVIOUS[password]:-} ]]; then
            password_prompt="Initial administrator password (press Enter to keep the current one): "
        fi
        while true; do
            read_password_masked "$password_prompt" ADMIN_PASSWORD
            ADMIN_PASSWORD=$(clean_input "$ADMIN_PASSWORD")
            if [[ -z $ADMIN_PASSWORD && -n ${PREVIOUS[password]:-} ]]; then
                ADMIN_PASSWORD=${PREVIOUS[password]}
                break
            fi
            if ! valid_admin_password "$ADMIN_PASSWORD"; then
                warn "Password must contain 8-512 characters."
                ADMIN_PASSWORD=""
                continue
            fi
            read_password_masked "Confirm administrator password: " password_confirmation
            [[ $ADMIN_PASSWORD == "$password_confirmation" ]] && break
            warn "Administrator passwords do not match."
            ADMIN_PASSWORD=""
        done
        unset password_confirmation
    fi
    validate_admin_inputs
}

# Save only the details needed to resume safely.
write_config() {
    {
        printf 'DEPLOYMENT_MODE=%q\n' "$DEPLOYMENT_MODE"
        printf 'IMAGE_VARIANT=%q\n' "$IMAGE_VARIANT"
        printf 'ACCESS_MODE=%q\n' "$ACCESS_MODE"
        printf 'WINGS_ACCESS_MODE=%q\n' "$WINGS_ACCESS_MODE"
        printf 'DOMAIN=%q\n' "$DOMAIN"
        printf 'PUBLIC_IP=%q\n' "$PUBLIC_IP"
        if $SKIP_DNS_CHECK; then
            printf 'SKIP_DNS_CHECK=true\n'
        fi
        if [[ $DEPLOYMENT_MODE != "wings" ]]; then
            printf 'ADMIN_USERNAME=%q\n' "$ADMIN_USERNAME"
            printf 'ADMIN_EMAIL=%q\n' "$ADMIN_EMAIL"
            printf 'ADMIN_FIRST_NAME=%q\n' "$ADMIN_FIRST_NAME"
            printf 'ADMIN_LAST_NAME=%q\n' "$ADMIN_LAST_NAME"
        fi
    } > "$CONFIG_FILE"
    chmod 600 "$CONFIG_FILE"
}

load_config() {
    [[ -f $CONFIG_FILE ]] || die "installer configuration is missing; run the initial install first"
    # Values are validated before this root-only file is written.
    # shellcheck disable=SC1090
    source "$CONFIG_FILE"
    DEPLOYMENT_MODE=${DEPLOYMENT_MODE:-aio}
    IMAGE_VARIANT=${IMAGE_VARIANT:-basic}
    if [[ $DEPLOYMENT_MODE == "wings" && -z $WINGS_ACCESS_MODE ]]; then
        WINGS_ACCESS_MODE="proxy"
    fi
    [[ $DEPLOYMENT_MODE == "wings" ]] || ADMIN_NAMES_COLLECTED=true
    set_install_paths
    validate_inputs
}

# ------------------------------------------------------------------------------
# Host preparation
# ------------------------------------------------------------------------------

# Use Docker's repository for the distribution itself or the one it is based on.
detect_os_family() {
    if [[ ${ID:-} == "ubuntu" || -n ${UBUNTU_CODENAME:-} ]]; then
        DOCKER_REPO_OS="ubuntu"
        DOCKER_REPO_SUITE=${UBUNTU_CODENAME:-${VERSION_CODENAME:-}}
    elif [[ ${ID:-} == "debian" || " ${ID_LIKE:-} " == *" debian "* ]]; then
        DOCKER_REPO_OS="debian"
        DOCKER_REPO_SUITE=${DEBIAN_CODENAME:-${VERSION_CODENAME:-}}
    fi
}

check_os_support() {
    local system="${ID:-unknown}:${VERSION_ID:-}"
    system=${system,,}
    local listed=false
    # The user already accepted this system before choosing to change their answers.
    if $EDITING; then
        return 0
    fi
    [[ " $TESTED_SYSTEMS " != *" $system "* ]] || return 0
    [[ " $UNTESTED_SYSTEMS " == *" $system "* ]] && listed=true

    if $listed; then
        warn "${PRETTY_NAME:-This system} is supported but has not been fully tested with this installer yet."
    else
        warn "${PRETTY_NAME:-This system} is not on the installer's compatibility list. It is ${DOCKER_REPO_OS^}-based, so the installation will likely work, but it is untested."
    fi
    # Resumes, updates and Heavy conversions run on a system the user already accepted.
    if $FINISH_ONLY || $SWITCH_TO_HEAVY || $UPDATE || ! has_terminal; then
        return 0
    fi
    if $listed; then
        confirm_default_yes "Continue on ${PRETTY_NAME:-this system}?" || cancel
    else
        confirm_default_no "Continue on ${PRETTY_NAME:-this system} anyway?" || cancel
    fi
}

check_host() {
    [[ -r /etc/os-release ]] || die "cannot identify this operating system"
    # shellcheck disable=SC1091
    source /etc/os-release
    detect_os_family
    [[ -n $DOCKER_REPO_OS ]] && command -v apt-get >/dev/null && command -v dpkg >/dev/null \
        || die "this installer is only tested on Ubuntu & Debian-based systems with apt; detected ${PRETTY_NAME:-unknown}"
    check_os_support

    local memory_mb disk_mb install_disk_mb docker_disk_mb architecture
    local install_storage_path="/" docker_storage_path="/var/lib" docker_root=""
    architecture=$(dpkg --print-architecture)
    [[ $architecture == "amd64" || $architecture == "arm64" ]] \
        || die "this installer supports amd64 and arm64 hosts; detected $architecture"
    memory_mb=$(awk '/MemTotal/ {print int($2 / 1024)}' /proc/meminfo)
    [[ -d /opt ]] && install_storage_path="/opt"
    if command -v docker >/dev/null; then
        docker_root=$(docker info --format '{{.DockerRootDir}}' 2>/dev/null || true)
        [[ -n $docker_root && -d $docker_root ]] && docker_storage_path=$docker_root
    fi
    install_disk_mb=$(df -Pm -- "$install_storage_path" | awk 'NR == 2 {print $4}' || true)
    docker_disk_mb=$(df -Pm -- "$docker_storage_path" | awk 'NR == 2 {print $4}' || true)
    [[ $install_disk_mb =~ ^[0-9]+$ && $docker_disk_mb =~ ^[0-9]+$ ]] \
        || die "could not determine available disk space"
    disk_mb=$install_disk_mb
    ((docker_disk_mb < disk_mb)) && disk_mb=$docker_disk_mb
    # Thresholds follow the official requirements: https://calagopus.com/docs/panel/overview#minimum-requirements
    ((disk_mb >= 1024)) || die "Calagopus needs at least 1 GiB of free disk space; only ${disk_mb} MiB is available."
    ((memory_mb >= 1024)) || warn "Only ${memory_mb} MiB RAM detected. Calagopus recommends at least 1 GiB."
    if [[ $IMAGE_VARIANT == "heavy" ]]; then
        ((memory_mb >= 2048)) \
            || warn "At least 2 GiB of RAM is recommended for the Heavy image; only ${memory_mb} MiB detected. Adding swap helps if a build runs out of memory."
        ((disk_mb >= 10240)) \
            || warn "At least 10 GiB of free disk space is recommended for the Heavy image; only $((disk_mb / 1024)) GiB is available. Extension builds may fail without more space."
    fi
}

check_install_target() {
    if [[ -e $INSTALL_DIR && ! -d $INSTALL_DIR ]]; then
        die "$INSTALL_DIR exists and is not a directory"
    fi
    if [[ -d $INSTALL_DIR ]] && find "$INSTALL_DIR" -mindepth 1 -maxdepth 1 -print -quit | grep -q .; then
        die "$INSTALL_DIR is not empty; refusing to overwrite an existing or partial installation"
    fi
}

# Host ports this installation binds, publicly or on localhost.
required_ports() {
    if [[ $DEPLOYMENT_MODE == "wings" ]]; then
        if [[ $WINGS_ACCESS_MODE == "caddy" ]]; then
            printf '%s\n' 80 443 8080 2022
        else
            printf '%s\n' 8080 2022
        fi
    elif [[ $ACCESS_MODE == "domain" ]]; then
        printf '%s\n' 80 443 8000
    else
        printf '%s\n' 8000
    fi
    # All-in-One includes Wings, which uses port 2022 for SFTP.
    if [[ $DEPLOYMENT_MODE == "aio" ]]; then
        printf '%s\n' 2022
    fi
}

check_ports_free() {
    command -v ss >/dev/null || return 0
    local port listener program
    local -a busy=() programs=()
    for port in $(required_ports); do
        listener=$(ss -Htlnp "sport = :$port" 2>/dev/null | awk 'NR == 1' || true)
        [[ -n $listener ]] || continue
        # ss names the owner like users:(("nginx",pid=812,fd=4)); keep just "nginx".
        program=$(grep -o 'users:(("[^"]*"' <<< "$listener" | cut -d '"' -f 2 || true)
        # install_caddy takes over a Caddy that a previous run of this installer configured.
        if [[ $program == "caddy" && ( $port == 80 || $port == 443 ) ]] \
            && grep -Eqs 'Managed by the Calagopus (AIO )?installer' /etc/caddy/Caddyfile; then
            continue
        fi
        busy+=("$port (${program:-unknown program})")
        [[ -n $program && " ${programs[*]} " != *" $program "* ]] && programs+=("$program")
    done
    ((${#busy[@]} == 0)) && return
    warn "These ports are needed by Calagopus but already in use: ${busy[*]}"
    for program in "${programs[@]}"; do
        if systemctl list-unit-files "${program}.service" >/dev/null 2>&1; then
            warn "To free them, stop the existing service: systemctl disable --now ${program}"
        fi
    done
    die "free the ports above and rerun the installer"
}

# Show what will be installed when any answer came from a prompt.
# Returns 1 when the user wants to change their answers.
confirm_install() {
    $ASKED_INTERACTIVELY && has_terminal || return 0
    local mode_name address
    case "$DEPLOYMENT_MODE" in
        aio) mode_name="All-in-One (Panel + Wings)" ;;
        panel) mode_name="Panel only" ;;
        wings) mode_name="Wings only" ;;
    esac
    if [[ $DEPLOYMENT_MODE != "wings" ]]; then
        address=$(panel_url)
    elif [[ $WINGS_ACCESS_MODE == "caddy" ]]; then
        address="https://${DOMAIN}"
    else
        address="Panel Wings Proxy Mode via ${PUBLIC_IP}"
    fi

    if [[ $DEPLOYMENT_MODE == "wings" ]]; then
        cat <<EOF

${BOLD}Review your choices:${RESET}
  Install:      ${mode_name}
  Address:      ${address}
  Server IPv4:  ${PUBLIC_IP}
  Install dir:  ${INSTALL_DIR}

EOF
    else
        cat <<EOF

${BOLD}Review your choices:${RESET}
  Install:      ${mode_name}
  Image:        ${IMAGE_VARIANT^}
  Address:      ${address}
  Server IPv4:  ${PUBLIC_IP}
  Admin:        ${ADMIN_USERNAME} <${ADMIN_EMAIL}>
  Install dir:  ${INSTALL_DIR}

EOF
    fi
    confirm_default_yes "Start the installation? (Ctrl+C to quit)"
}

# Keep the current answers as defaults and ask every question again.
start_editing() {
    PREVIOUS[mode]=$DEPLOYMENT_MODE
    # Answers that do not apply to the chosen mode are kept from earlier rounds.
    if [[ -n $DOMAIN ]]; then
        PREVIOUS[domain]=$DOMAIN
    fi
    if [[ $DEPLOYMENT_MODE == "wings" ]]; then
        PREVIOUS[wings_access]=$WINGS_ACCESS_MODE
    else
        PREVIOUS[image]=$IMAGE_VARIANT
        PREVIOUS[access]=$ACCESS_MODE
        PREVIOUS[username]=$ADMIN_USERNAME
        PREVIOUS[email]=$ADMIN_EMAIL
        PREVIOUS[first_name]=$ADMIN_FIRST_NAME
        PREVIOUS[last_name]=$ADMIN_LAST_NAME
        PREVIOUS[password]=$ADMIN_PASSWORD
    fi
    DEPLOYMENT_MODE="" IMAGE_VARIANT="" ACCESS_MODE="" WINGS_ACCESS_MODE="" DOMAIN=""
    ADMIN_USERNAME="" ADMIN_EMAIL="" ADMIN_FIRST_NAME="" ADMIN_LAST_NAME="" ADMIN_PASSWORD=""
    ADMIN_NAMES_COLLECTED=false
    EDITING=true
    printf '\n'
    info "Change any answer, or press Enter to keep the current one shown in [brackets]"
}

# Make sure the clock is synchronized.
clock_is_synchronized() {
    [[ $(timedatectl show --property=NTPSynchronized --value 2>/dev/null || true) == "yes" ]]
}

ensure_system_clock() {
    command -v timedatectl >/dev/null && command -v systemctl >/dev/null || return
    clock_is_synchronized && return

    info "Synchronizing the system clock before installing Calagopus; this may take a few seconds"
    timedatectl set-ntp true >/dev/null 2>&1 || true

    if command -v chronyc >/dev/null; then
        systemctl restart chrony >/dev/null 2>&1 || true
        chronyc -a makestep >/dev/null 2>&1 || true
    elif systemctl list-unit-files systemd-timesyncd.service >/dev/null 2>&1; then
        systemctl restart systemd-timesyncd >/dev/null 2>&1 || true
    fi

    local attempt
    for attempt in {1..30}; do
        clock_is_synchronized && return
        sleep 1
    done

    warn "The system clock did not report NTP synchronization."
}

# Install host packages and Docker.
install_docker() {
    if command -v docker >/dev/null && docker info >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; then
        info "Docker Engine and Compose are already available"
        return
    fi

    local repo_url="https://download.docker.com/linux/${DOCKER_REPO_OS}"
    if [[ -n $DOCKER_REPO_SUITE ]] && curl -fsSL -o /dev/null "${repo_url}/dists/${DOCKER_REPO_SUITE}/Release"; then
        info "Installing Docker Engine and Compose from Docker's official APT repository"
        install -m 0755 -d /etc/apt/keyrings
        curl -fsSL "${repo_url}/gpg" -o /etc/apt/keyrings/docker.asc
        chmod a+r /etc/apt/keyrings/docker.asc
        local architecture
        architecture=$(dpkg --print-architecture)
        {
            printf 'Types: deb\n'
            printf 'URIs: %s\n' "$repo_url"
            printf 'Suites: %s\n' "$DOCKER_REPO_SUITE"
            printf 'Components: stable\n'
            printf 'Architectures: %s\n' "$architecture"
            printf 'Signed-By: /etc/apt/keyrings/docker.asc\n'
        } > /etc/apt/sources.list.d/docker.sources
        apt-get update
        DEBIAN_FRONTEND=noninteractive apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
    else
        warn "Docker's repository has no packages for ${PRETTY_NAME:-this system} yet; installing Docker from the system's own packages instead"
        install_distro_docker
    fi
    systemctl enable --now docker
    docker info >/dev/null
    docker compose version >/dev/null 2>&1 \
        || die "Docker Compose v2 is unavailable; install the Docker Compose plugin and rerun the installer"
    docker compose version
}

install_distro_docker() {
    local candidate compose_package=""
    for candidate in docker-compose-v2 docker-compose-plugin docker-compose; do
        if apt-cache show "$candidate" >/dev/null 2>&1; then
            compose_package=$candidate
            break
        fi
    done
    DEBIAN_FRONTEND=noninteractive apt-get install -y docker.io ${compose_package:+"$compose_package"}
}

install_prerequisites() {
    local -a host_tools=(ca-certificates curl)
    if [[ $DEPLOYMENT_MODE != "wings" ]]; then
        host_tools+=(openssl jq)
    fi
    [[ $ACCESS_MODE == "domain" ]] && host_tools+=(dnsutils)

    ensure_system_clock
    info "Installing required host tools"
    apt-get update
    DEBIAN_FRONTEND=noninteractive apt-get install -y "${host_tools[@]}"
    install_docker
}

# ------------------------------------------------------------------------------
# Compose stacks and health checks
# ------------------------------------------------------------------------------

prepare_panel_stack() {
    [[ ! -e "${INSTALL_DIR}/compose.yml" ]] || die "${INSTALL_DIR}/compose.yml already exists; will not replace encryption key"
    local compose_name expected_tag deployment_label
    if [[ $DEPLOYMENT_MODE == "aio" && $IMAGE_VARIANT == "heavy" ]]; then
        compose_name="compose.heavy.aio.yml"; expected_tag="heavy-aio"; deployment_label="Heavy AIO"
    elif [[ $DEPLOYMENT_MODE == "aio" ]]; then
        compose_name="compose.aio.yml"; expected_tag="aio"; deployment_label="Basic AIO"
    elif [[ $IMAGE_VARIANT == "heavy" ]]; then
        compose_name="compose.heavy.yml"; expected_tag="heavy"; deployment_label="Heavy standalone Panel"
    else
        compose_name="compose.yml"; expected_tag="latest"; deployment_label="Basic standalone Panel"
    fi

    info "Preparing the Calagopus $deployment_label stack in $INSTALL_DIR"
    install -d -m 700 "$INSTALL_DIR"
    if [[ $DEPLOYMENT_MODE == "aio" ]]; then
        printf 'app_name: Calagopus\n' > "${INSTALL_DIR}/wings-config.yml"
        chmod 600 "${INSTALL_DIR}/wings-config.yml"
    fi

    local downloaded panel_key database_password timezone
    downloaded=$(mktemp "${INSTALL_DIR}/compose.yml.download.XXXXXX")
    curl -fL --retry 3 --proto '=https' --tlsv1.2 "${PANEL_COMPOSE_BASE_URL}/${compose_name}" -o "$downloaded"
    # Calagopus publishes identical images on Docker Hub (no prefix) and ghcr.io; accept either name.
    grep -Eq "^[[:space:]]*image: (ghcr\.io/)?calagopus/panel:${expected_tag}[[:space:]]*$" "$downloaded" \
        || die "downloaded file is not the expected $deployment_label compose stack"
    if [[ $IMAGE_VARIANT == "heavy" ]]; then
        [[ $(grep -c '^[[:space:]]*- ./build/' "$downloaded") -eq 4 ]] \
            || die "the Heavy compose stack does not contain all four required build mounts"
    fi
    [[ $(grep -c 'CHANGEME' "$downloaded") -eq 1 ]] || die "unexpected APP_ENCRYPTION_KEY placeholder count in downloaded compose file"
    grep -Eq '^[[:space:]]*- 8000:8000([[:space:]]|$)' "$downloaded" || die "expected panel port mapping was not found"
    [[ $(grep -c '^  web:$' "$downloaded") -eq 1 \
        && $(grep -c '^  db:$' "$downloaded") -eq 1 \
        && $(grep -c '^  cache:$' "$downloaded") -eq 1 ]] \
        || die "downloaded Panel compose stack has unexpected service names"
    ! grep -q '^[[:space:]]*container_name:' "$downloaded" \
        || die "downloaded Panel compose stack already defines container names"

    panel_key=$(openssl rand -hex 16)
    database_password=$(openssl rand -hex 24)
    timezone=$(cat /etc/timezone 2>/dev/null || printf 'UTC')
    sed -i \
        -e "s/CHANGEME/${panel_key}/" \
        -e "s#panel:panel@db#panel:${database_password}@db#" \
        -e "s/POSTGRES_PASSWORD=panel/POSTGRES_PASSWORD=${database_password}/" \
        -e "s#TZ=Europe/Berlin#TZ=${timezone}#g" \
        -e '/^  web:$/a\    container_name: panel' \
        -e '/^  db:$/a\    container_name: panel-db' \
        -e '/^  cache:$/a\    container_name: panel-cache' \
        -e 's/^[[:space:]]*- 8000:8000[[:space:]]*$/      - 127.0.0.1:8000:8000/' \
        "$downloaded"
    mv "$downloaded" "${INSTALL_DIR}/compose.yml"
    chmod 600 "${INSTALL_DIR}/compose.yml"
    unset panel_key database_password

    printf 'private\n' > "$STATE_FILE"
    chmod 600 "$STATE_FILE"
    (
        cd "$INSTALL_DIR"
        docker compose config --quiet
        docker compose up -d
    )
}

prepare_wings_stack() {
    [[ ! -e "${INSTALL_DIR}/compose.yml" ]] || die "${INSTALL_DIR}/compose.yml already exists; refusing to overwrite it"
    info "Preparing the standalone Calagopus Wings stack in $INSTALL_DIR"
    install -d -m 700 "$INSTALL_DIR" "${INSTALL_DIR}/config" "${INSTALL_DIR}/logs"
    install -d -m 755 /etc/ssl/certs/wings

    local downloaded timezone
    downloaded=$(mktemp "${INSTALL_DIR}/compose.yml.download.XXXXXX")
    curl -fL --retry 3 --proto '=https' --tlsv1.2 "$WINGS_COMPOSE_URL" -o "$downloaded"
    grep -Eq '^[[:space:]]*image: (ghcr\.io/)?calagopus/wings:latest[[:space:]]*$' "$downloaded" \
        || die "downloaded file is not the expected Wings compose stack"
    grep -Eq '^[[:space:]]*- 8080:8080([[:space:]]|$)' "$downloaded" \
        || die "expected Wings API port mapping was not found"
    grep -Eq '^[[:space:]]*- 2022:2022([[:space:]]|$)' "$downloaded" \
        || die "expected Wings SFTP port mapping was not found"
    [[ $(grep -c '^  wings:$' "$downloaded") -eq 1 ]] \
        || die "downloaded Wings compose stack has an unexpected service name"
    ! grep -q '^[[:space:]]*container_name:' "$downloaded" \
        || die "downloaded Wings compose stack already defines a container name"
    timezone=$(cat /etc/timezone 2>/dev/null || printf 'UTC')
    sed -i \
        -e "s#TZ: \"Europe/Berlin\"#TZ: \"${timezone}\"#" \
        -e '/^  wings:$/a\    container_name: wings' \
        "$downloaded"
    if [[ $WINGS_ACCESS_MODE == "caddy" ]]; then
        sed -i 's/^[[:space:]]*- 8080:8080[[:space:]]*$/      - 127.0.0.1:8080:8080/' "$downloaded"
    fi
    mv "$downloaded" "${INSTALL_DIR}/compose.yml"
    chmod 600 "${INSTALL_DIR}/compose.yml"

    printf 'running\n' > "$STATE_FILE"
    chmod 600 "$STATE_FILE"
    (
        cd "$INSTALL_DIR"
        docker compose config --quiet
        docker compose up -d
    )
}

# Wait until the containers are actually ready.
wait_for_wings() {
    info "Waiting for Wings to enter running or pairing mode"
    local attempt container_id status
    for ((attempt = 1; attempt <= 60; attempt++)); do
        container_id=$(cd "$INSTALL_DIR" && docker compose ps -q wings)
        if [[ -n $container_id ]]; then
            status=$(docker inspect -f '{{.State.Status}}' "$container_id")
            [[ $status == "running" ]] && { success "Wings is running"; return; }
        fi
        sleep 2
    done
    (cd "$INSTALL_DIR" && docker compose ps && docker compose logs --tail 100 wings) >&2
    die "Wings did not remain running within 2 minutes"
}

panel_responds() {
    local attempts=${1:-90} attempt status
    for ((attempt = 1; attempt <= attempts; attempt++)); do
        status=$(curl -sS -o /dev/null -w '%{http_code}' --max-time 3 http://127.0.0.1:8000 2>/dev/null || true)
        if [[ $status =~ ^(200|301|302|303|307|308)$ ]]; then
            # The 0 is required: during a rollback after Ctrl+C, a plain "return" would report failure.
            return 0
        fi
        sleep 2
    done
    return 1
}

wait_for_panel() {
    info "Waiting for the private panel endpoint"
    if panel_responds 90; then
        success "Panel is responding"
        return
    fi
    (
        cd "$INSTALL_DIR"
        docker compose ps
        docker compose logs --tail 80 web db
    ) >&2
    die "the panel did not become ready within 3 minutes"
}

# ------------------------------------------------------------------------------
# Administrator bootstrap
# ------------------------------------------------------------------------------

admin_database_status() {
    local result
    result=$(
        printf '%s\n' \
            "SELECT COALESCE((SELECT CASE WHEN admin THEN 'admin' ELSE 'non-admin' END FROM users WHERE lower(email) = lower(:'admin_email') AND lower(username) = lower(:'admin_username') LIMIT 1), 'missing') || '|' || (SELECT count(*)::text FROM users);" \
            | (cd "$INSTALL_DIR" && docker compose exec -T db psql \
                -U panel -d panel -At \
                -v "admin_email=$ADMIN_EMAIL" \
                -v "admin_username=$ADMIN_USERNAME")
    )
    printf '%s' "${result//$'\r'/}"
}

admin_registration_json() {
    printf '%s\0%s\0%s\0%s\0%s\0' \
        "$ADMIN_USERNAME" "$ADMIN_EMAIL" "$ADMIN_FIRST_NAME" "$ADMIN_LAST_NAME" "$ADMIN_PASSWORD" \
        | jq -Rs '
            split("\u0000") as $value |
            {
                username: $value[0],
                email: $value[1],
                name_first: (if $value[2] == "" then null else $value[2] end),
                name_last: (if $value[3] == "" then null else $value[3] end),
                password: $value[4],
                captcha: ""
            }
        '
}

admin_login_json() {
    printf '%s\0%s\0' "$ADMIN_USERNAME" "$ADMIN_PASSWORD" \
        | jq -Rs 'split("\u0000") as $value | {user: $value[0], password: $value[1], captcha: ""}'
}

bootstrap_admin() {
    local state status account_status user_count payload http_status cookie_jar response_file settings_payload
    state=$(cat "$STATE_FILE" 2>/dev/null || true)
    [[ $state != "published" && $state != "admin-created" ]] || return

    prompt_admin_inputs
    command -v jq >/dev/null || {
        info "Installing jq for secure administrator bootstrap"
        apt-get update
        DEBIAN_FRONTEND=noninteractive apt-get install -y jq
    }

    status=$(admin_database_status)
    account_status=${status%%|*}
    user_count=${status#*|}
    [[ $user_count =~ ^[0-9]+$ ]] || die "could not determine whether Panel users already exist"
    case "$account_status" in
        admin) info "The requested administrator already exists; verifying its password" ;;
        non-admin) die "the requested account exists but is not an administrator" ;;
        missing)
            ((user_count == 0)) || die "Panel users already exist, but none match the requested administrator; refusing unsafe bootstrap"
            ;;
        *) die "unexpected administrator database status: $account_status" ;;
    esac

    cookie_jar=$(mktemp /run/calagopus-admin-cookie.XXXXXX)
    response_file=$(mktemp /run/calagopus-admin-response.XXXXXX)
    trap 'rm -f -- "${cookie_jar:-}" "${response_file:-}"' RETURN EXIT

    if [[ $account_status == "missing" ]]; then
        info "Creating the initial administrator through the private Panel endpoint"
        payload=$(admin_registration_json)
        http_status=$(printf '%s' "$payload" | curl -sS \
            -o "$response_file" -c "$cookie_jar" -w '%{http_code}' \
            -H 'Content-Type: application/json' \
            --data-binary @- http://127.0.0.1:8000/api/auth/register || true)
        unset payload
        if [[ $http_status != "200" ]] || ! jq -e '.user.admin == true' "$response_file" >/dev/null; then
            warn "Panel rejected automatic administrator creation (HTTP $http_status): $(jq -c . "$response_file" 2>/dev/null || printf 'unreadable response')"
            die "the initial administrator could not be created"
        fi
    else
        payload=$(admin_login_json)
        http_status=$(printf '%s' "$payload" | curl -sS \
            -o "$response_file" -c "$cookie_jar" -w '%{http_code}' \
            -H 'Content-Type: application/json' \
            --data-binary @- http://127.0.0.1:8000/api/auth/login || true)
        unset payload
        if [[ $http_status != "200" ]] || ! jq -e '.type == "completed" and .user.admin == true' "$response_file" >/dev/null; then
            die "the existing administrator password could not be verified"
        fi
    fi

    settings_payload=$(printf '%s\0' "$(panel_url)" \
        | jq -Rs 'split("\u0000") as $value | {oobe_step: "configuration", app: {url: $value[0], registration_enabled: false}}')
    http_status=$(printf '%s' "$settings_payload" | curl -sS \
        -o "$response_file" -b "$cookie_jar" -w '%{http_code}' \
        -X PUT -H 'Content-Type: application/json' \
        --data-binary @- http://127.0.0.1:8000/api/admin/settings || true)
    unset settings_payload ADMIN_PASSWORD
    [[ $http_status == "200" ]] \
        || die "administrator was created, but the Panel rejected its secure initial settings (HTTP $http_status)"

    status=$(admin_database_status)
    [[ ${status%%|*} == "admin" ]] || die "the initial account was not stored as an administrator"
    printf 'admin-created\n' > "$STATE_FILE"
    chmod 600 "$STATE_FILE"
    rm -f -- "$cookie_jar" "$response_file"
    trap - RETURN EXIT
    success "Initial administrator $ADMIN_USERNAME created; public registration is disabled"
}

# ------------------------------------------------------------------------------
# Public access
# ------------------------------------------------------------------------------

# Ask public DNS, as Let's Encrypt will, instead of a local cache or /etc/hosts.
lookup_dns() {
    local type=$1 pattern response
    [[ $type == "A" ]] && pattern='^[0-9.]+$' || pattern='^[0-9a-fA-F:]+$'
    if command -v curl >/dev/null \
        && response=$(curl -fsS --max-time 5 -H 'accept: application/dns-json' \
            "https://cloudflare-dns.com/dns-query?name=${DOMAIN}&type=${type}" 2>/dev/null); then
        # Each answer looks like "data":"203.0.113.10"; the address is the 4th quote-separated field.
        grep -o '"data": *"[^"]*"' <<< "$response" | cut -d '"' -f 4 | grep -E "$pattern" | sort -u || true
    elif command -v dig >/dev/null; then
        dig +short "$type" "$DOMAIN" | grep -E "$pattern" | sort -u || true
    elif [[ $type == "A" ]]; then
        getent ahostsv4 "$DOMAIN" | awk '{print $1}' | grep -v '^127\.' | sort -u || true
    else
        getent ahosts "$DOMAIN" | awk '$1 ~ /:/ {print $1}' | sort -u || true
    fi
}

# Proxied ("orange cloud") Cloudflare records resolve to these ranges.
is_cloudflare_ipv4() {
    case "$1" in
        104.1[6-9].*|104.2[0-7].*) return 0 ;;                           # 104.16.0.0 - 104.27.255.255
        172.6[4-9].*|172.7[01].*) return 0 ;;                            # 172.64.0.0 - 172.71.255.255
        188.114.9[6-9].*|188.114.10[0-9].*|188.114.11[01].*) return 0 ;; # 188.114.96.0 - 188.114.111.255
        162.15[89].*) return 0 ;;                                        # 162.158.0.0 - 162.159.255.255
        *) return 1 ;;
    esac
}

# Print why DOMAIN is not ready for HTTPS, or nothing when it is.
dns_problem() {
    local a_records aaaa_records record
    a_records=$(lookup_dns A)
    aaaa_records=$(lookup_dns AAAA)
    if [[ -z $a_records ]]; then
        printf '%s has no A record yet. Create one pointing to %s.' "$DOMAIN" "$PUBLIC_IP"
    elif ! grep -Fxq "$PUBLIC_IP" <<< "$a_records"; then
        for record in $a_records; do
            if is_cloudflare_ipv4 "$record"; then
                printf '%s is proxied through Cloudflare (orange cloud). Set the record to "DNS only" (grey cloud) so it points directly to %s.' "$DOMAIN" "$PUBLIC_IP"
                return
            fi
        done
        printf '%s points to %s, not this server (%s). Update its A record.' "$DOMAIN" "${a_records//$'\n'/, }" "$PUBLIC_IP"
    elif [[ -n $aaaa_records ]]; then
        printf '%s also has an IPv6 (AAAA) record (%s). Remove it; this installer only sets up IPv4.' "$DOMAIN" "${aaaa_records//$'\n'/, }"
    fi
}

# Verify DNS before anything is installed, letting the user fix it and retry.
preflight_dns() {
    local problem answer
    $SKIP_DNS_CHECK && return
    while true; do
        info "Checking DNS for $DOMAIN"
        problem=$(dns_problem)
        if [[ -z $problem ]]; then
            success "$DOMAIN points to this server"
            return
        fi
        warn "$problem"
        has_terminal || die "fix DNS before installing, or add --skip-dns-check"
        read_terminal -r -p "Press Enter to check again, type 'skip' to continue anyway, or 'quit' to exit: " answer
        answer=$(clean_input "$answer")
        case "${answer,,}" in
            s|skip)
                SKIP_DNS_CHECK=true
                warn "Continuing without DNS verification; HTTPS will not work until DNS is fixed"
                return
                ;;
            q|quit|exit) cancel ;;
        esac
    done
}

check_dns() {
    local problem
    $SKIP_DNS_CHECK && { warn "DNS verification was skipped"; return; }
    info "Checking DNS for $DOMAIN"
    problem=$(dns_problem)
    [[ -z $problem ]] || die "$problem Then rerun with --finish (or add --skip-dns-check)."
}

add_trusted_proxy() {
    local web_id gateway
    web_id=$(cd "$INSTALL_DIR" && docker compose ps -q web)
    [[ -n $web_id ]] || die "the web container is not running"
    gateway=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{println .Gateway}}{{end}}' "$web_id" | awk 'NF {print; exit}')
    validate_ipv4 "$gateway" || die "could not determine the Docker gateway to trust"

    if grep -q 'APP_TRUSTED_PROXIES=' "${INSTALL_DIR}/compose.yml"; then
        sed -i "s/APP_TRUSTED_PROXIES=.*/APP_TRUSTED_PROXIES=${gateway}/" "${INSTALL_DIR}/compose.yml"
    elif grep -q 'AIO_BASE_WINGS_CONFIGURATION=' "${INSTALL_DIR}/compose.yml"; then
        sed -i "/AIO_BASE_WINGS_CONFIGURATION=/a\\      - APP_TRUSTED_PROXIES=${gateway}" "${INSTALL_DIR}/compose.yml"
    else
        sed -i "/PORT=8000/a\\      - APP_TRUSTED_PROXIES=${gateway}" "${INSTALL_DIR}/compose.yml"
    fi
    chmod 600 "${INSTALL_DIR}/compose.yml"
    (cd "$INSTALL_DIR" && docker compose config --quiet && docker compose up -d)
}

add_wings_trusted_proxy() {
    local wings_id gateway
    wings_id=$(cd "$INSTALL_DIR" && docker compose ps -q wings)
    [[ -n $wings_id ]] || die "the Wings container is not running"
    gateway=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{println .Gateway}}{{end}}' "$wings_id" | awk 'NF {print; exit}')
    validate_ipv4 "$gateway" || die "could not determine the Docker gateway Wings should trust"

    if grep -q 'CALAGOPUS_API_TRUSTED_PROXIES:' "${INSTALL_DIR}/compose.yml"; then
        sed -i "s#CALAGOPUS_API_TRUSTED_PROXIES:.*#CALAGOPUS_API_TRUSTED_PROXIES: '[\"${gateway}\"]'#" "${INSTALL_DIR}/compose.yml"
    else
        sed -i "/WINGS_USERNAME:/a\      CALAGOPUS_API_TRUSTED_PROXIES: '[\"${gateway}\"]'" "${INSTALL_DIR}/compose.yml"
    fi
    chmod 600 "${INSTALL_DIR}/compose.yml"
    (cd "$INSTALL_DIR" && docker compose config --quiet && docker compose up -d)
}

install_caddy() {
    local upstream=${1:-127.0.0.1:8000} had_caddy=false
    command -v caddy >/dev/null && had_caddy=true
    if $had_caddy && [[ -s /etc/caddy/Caddyfile ]] \
        && [[ ! -f "${INSTALL_DIR}/.installer-caddy-owned" ]] \
        && ! grep -Eq 'Managed by the Calagopus (AIO )?installer' /etc/caddy/Caddyfile; then
        die "Caddy already has a configuration; refusing to overwrite /etc/caddy/Caddyfile"
    fi

    info "Installing and configuring Caddy"
    : > "${INSTALL_DIR}/.installer-caddy-owned"
    chmod 600 "${INSTALL_DIR}/.installer-caddy-owned"
    if ! DEBIAN_FRONTEND=noninteractive apt-get install -y caddy; then
        info "Caddy is not in this system's repositories; adding Caddy's official APT repository"
        install -m 0755 -d /etc/apt/keyrings
        curl -fsSL https://dl.cloudsmith.io/public/caddy/stable/gpg.key -o /etc/apt/keyrings/caddy.asc
        chmod a+r /etc/apt/keyrings/caddy.asc
        {
            printf 'Types: deb\n'
            printf 'URIs: https://dl.cloudsmith.io/public/caddy/stable/deb/debian\n'
            printf 'Suites: any-version\n'
            printf 'Components: main\n'
            printf 'Signed-By: /etc/apt/keyrings/caddy.asc\n'
        } > /etc/apt/sources.list.d/caddy-stable.sources
        apt-get update
        DEBIAN_FRONTEND=noninteractive apt-get install -y caddy
    fi
    {
        printf '# Managed by the Calagopus installer\n'
        # An ACME email lets Caddy fall back to ZeroSSL if Let's Encrypt fails.
        if [[ $ADMIN_EMAIL =~ ^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+$ ]]; then
            printf '{\n    email %s\n}\n\n' "$ADMIN_EMAIL"
        fi
        printf '%s {\n' "$DOMAIN"
        printf '    reverse_proxy %s\n' "$upstream"
        printf '}\n'
    } > /etc/caddy/Caddyfile
    # Files created by this script are readable only by root, but Caddy runs as its own user and must read this one.
    chmod 644 /etc/caddy/Caddyfile
    caddy validate --config /etc/caddy/Caddyfile
    systemctl enable --now caddy
    systemctl reload caddy
}

configure_ufw() {
    command -v ufw >/dev/null || return 0
    # Read the full ufw output first; piping it into grep -q can wrongly report UFW as inactive.
    grep -q '^Status: active' <<< "$(ufw status)" || return 0
    info "Adding required rules to the active UFW firewall"
    if [[ $DEPLOYMENT_MODE == "wings" ]]; then
        ufw allow 2022/tcp
        if [[ $WINGS_ACCESS_MODE == "caddy" ]]; then
            ufw allow 80/tcp
            ufw allow 443/tcp
        else
            ufw allow 8080/tcp
        fi
    elif [[ $ACCESS_MODE == "domain" ]]; then
        ufw allow 80/tcp
        ufw allow 443/tcp
    else
        ufw allow 8000/tcp
    fi
    if [[ $DEPLOYMENT_MODE == "aio" ]]; then
        ufw allow 2022/tcp
    fi
}

publish_wings() {
    [[ $(cat "$STATE_FILE" 2>/dev/null || true) != "published" ]] || return
    if [[ $WINGS_ACCESS_MODE == "caddy" ]]; then
        check_dns
        add_wings_trusted_proxy
        wait_for_wings
        install_caddy "127.0.0.1:8080"
    fi
    configure_ufw
    printf 'published\n' > "$STATE_FILE"
}

publish_panel() {
    [[ -f "${INSTALL_DIR}/compose.yml" ]] || die "compose.yml is missing"
    [[ $(cat "$STATE_FILE" 2>/dev/null || true) != "published" ]] || { success "The panel is already published"; return; }
    [[ $(cat "$STATE_FILE" 2>/dev/null || true) == "admin-created" ]] \
        || die "refusing to publish the Panel before an administrator exists"

    if [[ $ACCESS_MODE == "domain" ]]; then
        check_dns
        add_trusted_proxy
        install_caddy
    else
        info "Publishing the panel on TCP port 8000"
        sed -i 's/127\.0\.0\.1:8000:8000/8000:8000/' "${INSTALL_DIR}/compose.yml"
        chmod 600 "${INSTALL_DIR}/compose.yml"
        (cd "$INSTALL_DIR" && docker compose config --quiet && docker compose up -d)
    fi
    configure_ufw
    printf 'published\n' > "$STATE_FILE"
}

# ------------------------------------------------------------------------------
# Health checks
# ------------------------------------------------------------------------------

FAILED_CHECKS=0

# Log file for Docker Compose messages during a rollback; empty at any other time.
# While it is set, compose() also detaches Docker Compose from the terminal, so that
# pressing Ctrl+C or losing the SSH connection cannot stop a rollback halfway.
ROLLBACK_LOG=""

compose() {
    if [[ -n $ROLLBACK_LOG ]]; then
        (cd "$INSTALL_DIR" && setsid -w docker compose "$@" 2>>"$ROLLBACK_LOG")
    else
        (cd "$INSTALL_DIR" && docker compose "$@")
    fi
}

check_failed() {
    FAILED_CHECKS=$((FAILED_CHECKS + 1))
    warn "$1"
}

# Find the existing installation and load its saved settings. Used by --update and --check.
load_installation() {
    if [[ -z $DEPLOYMENT_MODE ]]; then
        if [[ -f "${PANEL_INSTALL_DIR}/compose.yml" && -f "${WINGS_INSTALL_DIR}/compose.yml" ]]; then
            die "both Panel and Wings are installed; add --panel-only or --wings-only to choose one (when updating, update the Panel first)"
        elif [[ -f "${WINGS_INSTALL_DIR}/compose.yml" ]]; then
            DEPLOYMENT_MODE="wings"
        else
            DEPLOYMENT_MODE="panel"
        fi
    fi
    set_install_paths
    [[ -f "${INSTALL_DIR}/compose.yml" ]] || die "no Calagopus installation found in $INSTALL_DIR"
    [[ -f $CONFIG_FILE ]] || die "the installation in $INSTALL_DIR was not created by this installer"
    load_config
    [[ $(cat "$STATE_FILE" 2>/dev/null || true) == "published" ]] \
        || die "the installation in $INSTALL_DIR is not complete; run the installer with --finish first"
    if ! command -v docker >/dev/null || ! docker info >/dev/null 2>&1; then
        die "Docker is not running"
    fi
}

# Wings is running if it answers at all, over HTTP or HTTPS and with any status code.
wings_responds() {
    local attempts=$1 attempt
    for ((attempt = 1; attempt <= attempts; attempt++)); do
        if curl -sk -o /dev/null --max-time 3 http://127.0.0.1:8080/ \
            || curl -sk -o /dev/null --max-time 3 https://127.0.0.1:8080/; then
            return 0
        fi
        ((attempt == attempts)) || sleep 2
    done
    return 1
}

# Until it is paired with a Panel, Wings shows "waiting to be paired" on its web page.
wings_awaits_pairing() {
    grep -q 'waiting to be paired' <<< "$(curl -s --max-time 3 http://127.0.0.1:8080/ 2>/dev/null || true)"
}

# An open port is not enough: Docker accepts connections even if SFTP inside the container is down.
# A working SFTP server always starts by sending text that begins with "SSH-".
sftp_responds() {
    local attempts=$1 attempt greeting
    for ((attempt = 1; attempt <= attempts; attempt++)); do
        greeting=$(timeout 5 bash -c 'exec 3<>/dev/tcp/127.0.0.1/2022 && head -c 4 <&3' 2>/dev/null || true)
        [[ $greeting != "SSH-" ]] || return 0
        ((attempt == attempts)) || sleep 2
    done
    return 1
}

check_containers() {
    local service container_id status
    for service in $(compose config --services); do
        container_id=$(compose ps -aq "$service" | head -n 1)
        status="missing"
        if [[ -n $container_id ]]; then
            status=$(docker inspect -f '{{.State.Status}}' "$container_id")
        fi
        if [[ $status == "running" ]]; then
            success "Container $service is running"
        else
            check_failed "Container $service is $status; see: cd $INSTALL_DIR && docker compose logs --tail 100 $service"
        fi
    done
}

# Request the domain from Caddy on this server (127.0.0.1) instead of through the internet,
# because on some networks a server cannot connect to its own public IP address.
check_https() {
    local attempts=$1 attempt problem="" result=""
    if ! $SKIP_DNS_CHECK; then
        problem=$(dns_problem)
    fi
    for ((attempt = 1; attempt <= attempts; attempt++)); do
        # result becomes the HTTP status code, or curl's error message (for example, an invalid certificate).
        result=$(curl -sS -o /dev/null -w '%{http_code}' --max-time 5 \
            --resolve "${DOMAIN}:443:127.0.0.1" "https://${DOMAIN}/" 2>&1 || true)
        if [[ $result =~ ^[234][0-9][0-9]$ ]]; then
            success "HTTPS works for $DOMAIN"
            # HTTPS works, so the DNS difference may be intentional (for example, Cloudflare); only warn.
            [[ -z $problem ]] || warn "$problem"
            return 0
        fi
        ((attempt == attempts)) || sleep 5
    done
    [[ -z $problem ]] || warn "$problem"
    check_failed "HTTPS does not work for $DOMAIN (${result//$'\n'/ }); see: journalctl -u caddy --no-pager -n 50"
}

check_panel() {
    local attempts=$1 address
    if panel_responds "$attempts"; then
        success "Panel is responding"
    else
        check_failed "Panel is not responding on http://127.0.0.1:8000"
    fi
    if [[ $ACCESS_MODE == "domain" ]]; then
        check_https "$attempts"
        return 0
    fi
    # On some networks a server cannot connect to its own public IP address, so use its local address.
    address=$(route_source_ipv4 1.1.1.1 || true)
    address=${address:-$PUBLIC_IP}
    if curl -s -o /dev/null --max-time 5 "http://${address}:8000/"; then
        success "Panel is reachable on http://${address}:8000"
    else
        check_failed "Panel is not reachable on http://${address}:8000"
    fi
}

check_sftp() {
    if sftp_responds "$1"; then
        success "SFTP is responding on port 2022"
    else
        check_failed "SFTP is not responding on port 2022"
    fi
}

check_wings() {
    local attempts=$1 panel_address
    if wings_responds "$attempts"; then
        success "Wings is responding"
    else
        check_failed "Wings is not responding on port 8080"
    fi
    if [[ $WINGS_ACCESS_MODE == "caddy" ]]; then
        check_https "$attempts"
    fi
    if wings_awaits_pairing; then
        info "Wings is not paired with a Panel yet; SFTP starts after pairing"
        return 0
    fi
    check_sftp "$attempts"
    panel_address=$(sed -n "s/^remote:[[:space:]]*//p" "${INSTALL_DIR}/config/config.yml" 2>/dev/null | tr -d "\"'\r" || true)
    if [[ -z $panel_address ]]; then
        check_failed "Could not find the Panel address in ${INSTALL_DIR}/config/config.yml"
    elif curl -s -o /dev/null --max-time 5 "$panel_address"; then
        success "Wings can reach the Panel at $panel_address"
    else
        check_failed "Wings cannot reach the Panel at $panel_address"
    fi
}

# Run every check, even after one fails, so all problems are shown at once. Returns 1 if any failed.
run_checks() {
    local attempts=${1:-1}
    FAILED_CHECKS=0
    info "Checking the installation"
    check_containers
    if [[ $DEPLOYMENT_MODE == "wings" ]]; then
        check_wings "$attempts"
    else
        check_panel "$attempts"
        if [[ $DEPLOYMENT_MODE == "aio" ]]; then
            check_sftp "$attempts"
        fi
    fi
    if ((FAILED_CHECKS > 0)); then
        warn "Checks failed: $FAILED_CHECKS"
        return 1
    fi
    success "All checks passed"
}

# Calagopus is already installed at this point, so a failed check is a warning, not an error.
# Checks are retried because a new HTTPS certificate can take up to a minute.
run_post_install_checks() {
    run_checks 12 || warn "Calagopus is installed, but some checks failed. Fix the problems above, then run the installer with --check to test again"
}

# ------------------------------------------------------------------------------
# Updates
# ------------------------------------------------------------------------------

readonly ROLLBACK_IMAGE="calagopus-installer-rollback"
UPDATE_BACKUP=""
UPDATE_HAD_SFTP=false
declare -A UPDATE_IMAGES=()

installed_version() {
    local service="web" program="panel-rs" version
    if [[ $DEPLOYMENT_MODE == "wings" ]]; then
        service="wings" program="calagopus-wings"
    fi
    version=$(compose exec -T "$service" "$program" version </dev/null 2>/dev/null \
        | grep -Eo '[0-9]+\.[0-9]+\.[0-9]+[^ ]*' | head -n 1 || true)
    printf '%s' "${version:-unknown}"
}

wings_config_file() {
    if [[ $DEPLOYMENT_MODE == "wings" ]]; then
        printf '%s/config/config.yml' "$INSTALL_DIR"
    else
        printf '%s/wings-config.yml' "$INSTALL_DIR"
    fi
}

# Make the image names in compose.yml refer to the previous versions again.
restore_images() {
    local service
    for service in "${!UPDATE_IMAGES[@]}"; do
        # Skip images set to one exact version (name@sha256:...); they never change and cannot be tagged.
        [[ ${UPDATE_IMAGES[$service]} != *@* ]] || continue
        docker tag "${ROLLBACK_IMAGE}:${service}" "${UPDATE_IMAGES[$service]}" || return 1
    done
}

forget_rollback_images() {
    local service
    for service in "${!UPDATE_IMAGES[@]}"; do
        docker image rm "${ROLLBACK_IMAGE}:${service}" >/dev/null 2>&1 || true
    done
}

# Bash ignores "set -e" in functions called from an "if", as the ones below are, so each step
# must handle its own failure with "&&" or "|| return 1".
backup_before_update() {
    local config partial="${UPDATE_BACKUP}.partial"
    config=$(wings_config_file)
    install -d -m 700 "${INSTALL_DIR}/backups" "$partial" \
        && cp -p "${INSTALL_DIR}/compose.yml" "$CONFIG_FILE" "$partial/" \
        || return 1
    if [[ -f $config ]]; then
        cp -p "$config" "${partial}/wings-config.yml" || return 1
    fi
    if [[ $DEPLOYMENT_MODE != "wings" ]]; then
        # A newer cache version may save this file in a format that the old version cannot read.
        if [[ -f "${INSTALL_DIR}/cache/dump.rdb" ]]; then
            cp -p "${INSTALL_DIR}/cache/dump.rdb" "$partial/" || return 1
        fi
        compose exec -T db pg_dump -U panel panel </dev/null | gzip > "${partial}/database.sql.gz" || return 1
    fi
    # Rename the folder only when the backup is complete, so an incomplete one is never restored.
    mv "$partial" "$UPDATE_BACKUP"
}

# Restore into a separate database, then swap the two. If restoring fails, the current one is untouched.
restore_database() {
    local attempt
    compose up -d --pull never db || return 1
    for attempt in {1..30}; do
        compose exec -T db pg_isready -q -U panel -d postgres </dev/null && break
        ((attempt < 30)) || return 1
        sleep 2
    done
    compose exec -T db psql -q -U panel -d postgres -v ON_ERROR_STOP=1 \
        -c 'DROP DATABASE IF EXISTS panel_restore' -c 'CREATE DATABASE panel_restore' </dev/null \
        && gzip -dc "${UPDATE_BACKUP}/database.sql.gz" \
            | compose exec -T db psql -q -U panel -d panel_restore -v ON_ERROR_STOP=1 --single-transaction >/dev/null \
        && compose exec -T db psql -q -U panel -d postgres -v ON_ERROR_STOP=1 \
            -c 'DROP DATABASE IF EXISTS panel_old' \
            -c "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = 'panel'" </dev/null >/dev/null \
        && compose exec -T db psql -q -U panel -d postgres -v ON_ERROR_STOP=1 --single-transaction \
            -c 'ALTER DATABASE panel RENAME TO panel_old' -c 'ALTER DATABASE panel_restore RENAME TO panel' </dev/null \
        && compose exec -T db psql -q -U panel -d postgres -c 'DROP DATABASE panel_old' </dev/null
}

# Restore the files and database that the new version may have changed.
restore_backup() {
    if [[ -f "${UPDATE_BACKUP}/wings-config.yml" ]]; then
        cp -p "${UPDATE_BACKUP}/wings-config.yml" "$(wings_config_file)" || return 1
    fi
    if [[ $DEPLOYMENT_MODE != "wings" ]]; then
        rm -f -- "${INSTALL_DIR}/cache/dump.rdb"
        if [[ -f "${UPDATE_BACKUP}/dump.rdb" ]]; then
            cp -p "${UPDATE_BACKUP}/dump.rdb" "${INSTALL_DIR}/cache/" || return 1
        fi
        restore_database || return 1
    fi
}

updated_service_works() {
    local service
    if [[ $DEPLOYMENT_MODE == "wings" ]]; then
        wings_responds 60 || return 1
    else
        panel_responds 90 || return 1
    fi
    if $UPDATE_HAD_SFTP; then
        sftp_responds 30 || return 1
    fi
    for service in $(compose config --services); do
        [[ -n $(compose ps -q --status running "$service") ]] || return 1
    done
}

rollback_update() {
    local backup_note="your data was not changed"
    # The rollback must always run to the end, so ignore Ctrl+C, a closed terminal and failed commands.
    trap '' INT TERM HUP PIPE
    trap - ERR
    set +e
    ROLLBACK_LOG="${UPDATE_BACKUP}.rollback.log"
    warn "Rolling back to the previous version; this can take a few minutes"
    compose stop
    if [[ -d $UPDATE_BACKUP ]]; then
        backup_note="backup kept in $UPDATE_BACKUP"
    fi
    if restore_images \
        && { [[ ! -d $UPDATE_BACKUP ]] || restore_backup; } \
        && compose up -d --pull never \
        && updated_service_works; then
        forget_rollback_images
        rm -rf -- "${UPDATE_BACKUP}.partial"
        die "$1; the previous version was restored ($backup_note)"
    fi
    die "$1, and the rollback did not succeed ($backup_note). See $ROLLBACK_LOG; the previous images are kept as $ROLLBACK_IMAGE"
}

update_installation() {
    local service="web" name container_id old_version new_version changed=false
    if [[ $DEPLOYMENT_MODE == "wings" ]]; then
        service="wings"
    fi
    compose config --quiet
    if [[ $DEPLOYMENT_MODE == "wings" ]]; then
        wings_responds 5 || die "Wings is not responding; fix this before updating. To start it: cd $INSTALL_DIR && docker compose up -d. To find problems, run the installer with --check"
    else
        panel_responds 5 || die "the Panel is not responding; fix this before updating. To start it: cd $INSTALL_DIR && docker compose up -d. To find problems, run the installer with --check"
    fi
    if sftp_responds 1; then
        UPDATE_HAD_SFTP=true
    fi
    old_version=$(installed_version)
    info "Installed version: $old_version"

    # Give the running images an extra name, so Docker keeps them for a rollback.
    for name in $(compose config --services); do
        container_id=$(compose ps -q "$name")
        [[ -n $container_id ]] || die "the $name container is not running; start it before updating with: cd $INSTALL_DIR && docker compose up -d"
        docker tag "$(docker inspect -f '{{.Image}}' "$container_id")" "${ROLLBACK_IMAGE}:${name}"
        UPDATE_IMAGES[$name]=$(docker inspect -f '{{.Config.Image}}' "$container_id")
        grep -Fxq "${UPDATE_IMAGES[$name]}" <<< "$(compose config --images)" \
            || die "compose.yml was changed after the $name container started; apply the change before updating with: cd $INSTALL_DIR && docker compose up -d"
    done

    info "Downloading the latest images"
    if ! compose pull; then
        restore_images
        forget_rollback_images
        die "could not download the new images; nothing was changed"
    fi
    for name in "${!UPDATE_IMAGES[@]}"; do
        if [[ $(docker image inspect -f '{{.Id}}' "${UPDATE_IMAGES[$name]}") \
            != $(docker image inspect -f '{{.Id}}' "${ROLLBACK_IMAGE}:${name}") ]]; then
            changed=true
        fi
    done
    if ! $changed; then
        forget_rollback_images
        success "Already up to date"
        return 0
    fi

    UPDATE_BACKUP="${INSTALL_DIR}/backups/update-$(date -u +%Y%m%dT%H%M%SZ)"
    trap 'rollback_update "the update was interrupted"' INT TERM HUP
    info "Stopping ${service} and backing up to $UPDATE_BACKUP"
    if ! compose stop "$service" || ! backup_before_update; then
        rollback_update "the backup failed, so the update was not started"
    fi

    info "Starting the new version"
    if ! compose up -d || ! updated_service_works; then
        compose logs --no-color --tail 50 "$service" >&2 || true
        rollback_update "the new version did not start correctly"
    fi
    trap - INT TERM HUP
    forget_rollback_images

    new_version=$(installed_version)
    success "Updated from $old_version to $new_version; backup kept in $UPDATE_BACKUP"
    if [[ $IMAGE_VARIANT == "heavy" && $new_version == "$old_version" ]]; then
        info "The Panel still shows the old version because the Heavy image must rebuild itself first; follow the progress under Admin > Extensions in the Panel"
    fi
}

# ------------------------------------------------------------------------------
# Completion summaries
# ------------------------------------------------------------------------------

print_panel_summary() {
    local panel_url deployment_name variant_name
    if [[ $ACCESS_MODE == "domain" ]]; then
        panel_url="https://${DOMAIN}"
    else
        panel_url="http://${PUBLIC_IP}:8000"
    fi
    [[ $DEPLOYMENT_MODE == "aio" ]] && deployment_name="All-in-One Panel + Wings" || deployment_name="standalone Panel"
    [[ $IMAGE_VARIANT == "heavy" ]] && variant_name="Heavy (extensions enabled)" || variant_name="Basic (no extension builds)"

    cat <<EOF

${BLUE}${BOLD}================================================================${RESET}
${GREEN}${BOLD}Calagopus - ${deployment_name}, has finished installing.${RESET}

${GREEN}Panel:${RESET}        ${panel_url}
${GREEN}Install dir:${RESET}  ${INSTALL_DIR}
${GREEN}Image:${RESET}        ${variant_name}

${GREEN}Useful commands:${RESET}
  cd ${INSTALL_DIR} && docker compose ps
  cd ${INSTALL_DIR} && docker compose logs --tail 100 web db cache
${BLUE}${BOLD}================================================================${RESET}

EOF
}

print_wings_summary() {
    local pairing_code node_address access_note
    pairing_code=$(cd "$INSTALL_DIR" && docker compose logs --no-color --tail 100 wings 2>/dev/null \
        | sed -n 's/.*pairing code: //p' | tail -n 1 || true)
    pairing_code=${pairing_code:-"not available yet; check the Wings logs"}
    if [[ $WINGS_ACCESS_MODE == "caddy" ]]; then
        node_address="https://${DOMAIN}"
        access_note="Direct HTTPS through Caddy"
    else
        node_address="http://${PUBLIC_IP}:8080"
        access_note="Panel Wings Proxy Mode (enable APP_ENABLE_WINGS_PROXY on the Panel)"
    fi

    cat <<EOF

${BLUE}${BOLD}================================================================${RESET}
${GREEN}${BOLD}Calagopus - Standalone Wings, has finished installing.${RESET}

${GREEN}Panel node URL:${RESET}  ${node_address}
${GREEN}Public access:${RESET}   ${access_note}
${GREEN}Pairing code:${RESET}    ${pairing_code}
${GREEN}Install dir:${RESET}     ${INSTALL_DIR}

${GREEN}Useful commands:${RESET}
  cd ${INSTALL_DIR} && docker compose ps
  cd ${INSTALL_DIR} && docker compose logs --tail 100 wings
${BLUE}${BOLD}================================================================${RESET}

EOF
}

# ------------------------------------------------------------------------------
# Heavy image conversion
# ------------------------------------------------------------------------------

switch_to_heavy() {
    DEPLOYMENT_MODE="panel"
    IMAGE_VARIANT="heavy"
    set_install_paths
    [[ -f "${INSTALL_DIR}/compose.yml" ]] || die "no Panel compose file found at ${INSTALL_DIR}/compose.yml"
    command -v docker >/dev/null || die "Docker is required"
    docker compose version >/dev/null

    local image current_tag heavy_tag backup temporary timestamp mount
    image=$(grep -E '^[[:space:]]*image:[[:space:]]*(ghcr\.io/)?calagopus/panel:' "${INSTALL_DIR}/compose.yml" \
        | head -n 1 | awk '{print $2}' || true)
    [[ -n $image ]] || die "could not identify the Calagopus Panel image in compose.yml"
    current_tag=${image##*:}
    case "$current_tag" in
        heavy|heavy-aio|nightly-heavy|nightly-heavy-aio|heavy-pre)
            success "Panel already uses the heavy image ($current_tag)"
            return ;;
        latest) heavy_tag="heavy" ;;
        aio) heavy_tag="heavy-aio" ;;
        nightly) heavy_tag="nightly-heavy" ;;
        nightly-aio) heavy_tag="nightly-heavy-aio" ;;
        latest-pre) heavy_tag="heavy-pre" ;;
        *) die "unsupported Panel image tag for automatic conversion: $current_tag" ;;
    esac
    ! grep -q 'APP_ENCRYPTION_KEY=CHANGEME' "${INSTALL_DIR}/compose.yml" \
        || die "refusing to switch while APP_ENCRYPTION_KEY still contains CHANGEME"
    [[ $(grep -c 'APP_ENCRYPTION_KEY=' "${INSTALL_DIR}/compose.yml") -eq 1 ]] \
        || die "expected exactly one APP_ENCRYPTION_KEY entry"

    timestamp=$(date -u +%Y%m%dT%H%M%SZ)
    backup="${INSTALL_DIR}/compose.yml.before-heavy-${timestamp}.bak"
    temporary=$(mktemp "${INSTALL_DIR}/compose.yml.heavy.XXXXXX")
    cp -p "${INSTALL_DIR}/compose.yml" "$backup"
    cp -p "${INSTALL_DIR}/compose.yml" "$temporary"
    chmod 600 "$backup" "$temporary"
    sed -i "s#image:[[:space:]]*${image}#image: ${image%:*}:${heavy_tag}#" "$temporary"

    for mount in \
        './build/binaries:/app/binaries' \
        './build/translations:/app/translations' \
        './build/extensions:/app/extensions' \
        './build/extension-migrations:/app/repo/database/extension-migrations'; do
        if ! grep -Fq -- "$mount" "$temporary"; then
            sed -i "/\.\/logs:\/var\/log\/calagopus/a\\      - ${mount}" "$temporary"
        fi
    done
    for mount in binaries translations extensions extension-migrations; do
        grep -q "./build/${mount}:" "$temporary" || die "failed to add the heavy-image $mount mount"
    done

    docker compose -f "$temporary" config --quiet
    info "Pulling ${image%:*}:$heavy_tag before the brief restart"
    docker compose -f "$temporary" pull web
    (cd "$INSTALL_DIR" && docker compose down)
    mv "$temporary" "${INSTALL_DIR}/compose.yml"
    chmod 600 "${INSTALL_DIR}/compose.yml"
    if ! (cd "$INSTALL_DIR" && docker compose up -d && panel_responds 90); then
        warn "Heavy image failed to start; restoring the previous Compose file"
        cp -p "$backup" "${INSTALL_DIR}/compose.yml"
        (cd "$INSTALL_DIR" && docker compose up -d)
        die "heavy-image conversion failed and was rolled back"
    fi

    if [[ -f "${INSTALL_DIR}/.installer.conf" ]]; then
        if grep -q '^IMAGE_VARIANT=' "${INSTALL_DIR}/.installer.conf"; then
            sed -i 's/^IMAGE_VARIANT=.*/IMAGE_VARIANT=heavy/' "${INSTALL_DIR}/.installer.conf"
        else
            printf 'IMAGE_VARIANT=heavy\n' >> "${INSTALL_DIR}/.installer.conf"
        fi
        chmod 600 "${INSTALL_DIR}/.installer.conf"
    fi
    success "Switched $current_tag to $heavy_tag; backup saved at $backup"
    (cd "$INSTALL_DIR" && docker compose ps)
}

# ------------------------------------------------------------------------------
# Main installer flow
# ------------------------------------------------------------------------------

main() {
    parse_options "$@"
    [[ $EUID -eq 0 ]] || die "run this installer as root (for example: sudo bash install.sh)"
    print_banner

    if $UPDATE || $CHECK_ONLY; then
        if $FINISH_ONLY || $SWITCH_TO_HEAVY || { $UPDATE && $CHECK_ONLY; }; then
            die "use only one of --update, --check, --finish and --switch-to-heavy"
        fi
        load_installation
        if $UPDATE; then
            check_host
            update_installation
            run_checks 12 || die "the update was installed, but some checks failed; see the warnings above"
        else
            # Retry for a few seconds, in case a container has only just restarted.
            run_checks 3 || exit 1
        fi
        return
    fi

    if $SWITCH_TO_HEAVY; then
        [[ $FINISH_ONLY == false ]] || die "--switch-to-heavy and --finish cannot be combined"
        [[ -z $WINGS_ACCESS_MODE ]] || die "--wings-proxy-mode cannot be combined with --switch-to-heavy"
        [[ -z $DEPLOYMENT_MODE || $DEPLOYMENT_MODE == "aio" || $DEPLOYMENT_MODE == "panel" ]] \
            || die "Wings has no heavy image"
        [[ -z $IMAGE_VARIANT || $IMAGE_VARIANT == "heavy" ]] \
            || die "--switch-to-heavy cannot be combined with --basic"
        DEPLOYMENT_MODE="panel"
        IMAGE_VARIANT="heavy"
        set_install_paths
        check_host
        switch_to_heavy
        return
    fi

    if $FINISH_ONLY; then
        if [[ -z $DEPLOYMENT_MODE ]]; then
            if [[ -f "${PANEL_INSTALL_DIR}/.installer.conf" && -f "${WINGS_INSTALL_DIR}/.installer.conf" ]]; then
                die "both Panel and Wings installer states exist; add --mode panel or --mode wings to --finish"
            elif [[ -f "${WINGS_INSTALL_DIR}/.installer.conf" ]]; then
                DEPLOYMENT_MODE="wings"
            else
                DEPLOYMENT_MODE="aio"
            fi
        fi
        set_install_paths
        load_config
        check_host
        if [[ $DEPLOYMENT_MODE == "wings" ]]; then
            if [[ ! -f "${INSTALL_DIR}/compose.yml" ]]; then
                install_prerequisites
                prepare_wings_stack
            else
                command -v docker >/dev/null || die "Docker is unavailable; rerun the initial installer"
                (cd "$INSTALL_DIR" && docker compose config --quiet && docker compose up -d)
            fi
            wait_for_wings
            publish_wings
            run_post_install_checks
            print_wings_summary
            return
        fi
        if [[ ! -f "${INSTALL_DIR}/compose.yml" ]]; then
            install_prerequisites
            prepare_panel_stack
        else
            command -v docker >/dev/null || die "Docker is unavailable; rerun the initial installer"
            (cd "$INSTALL_DIR" && docker compose config --quiet && docker compose up -d)
        fi
        wait_for_panel
        bootstrap_admin
        publish_panel
        run_post_install_checks
        print_panel_summary
        return
    fi

    while true; do
        select_deployment
        if $SWITCH_TO_HEAVY; then
            check_host
            switch_to_heavy
            return
        fi
        check_host
        [[ ! -e $CONFIG_FILE ]] || die "an installation is already staged; use --finish instead"
        prompt_inputs
        [[ $DEPLOYMENT_MODE == "wings" ]] || prompt_admin_inputs
        check_install_target
        check_ports_free
        confirm_install && break
        start_editing
    done
    install_prerequisites
    install -d -m 700 "$INSTALL_DIR"
    write_config
    if [[ $DEPLOYMENT_MODE == "wings" ]]; then
        prepare_wings_stack
        wait_for_wings
        publish_wings
        run_post_install_checks
        print_wings_summary
        return
    fi

    prepare_panel_stack
    wait_for_panel
    bootstrap_admin
    publish_panel
    run_post_install_checks
    print_panel_summary
}

main "$@"