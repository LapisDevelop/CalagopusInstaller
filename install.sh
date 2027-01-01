#!/usr/bin/env bash

# ==============================================================================
#  Automated Calagopus Installer by Lapis Development
#  Panel, Wings, and All-in-One deployments with optional HTTPS and Heavy images
# ==============================================================================

set -Eeuo pipefail
umask 077

# Work the same on servers set to another language.
export LC_ALL=C.UTF-8
unset LANGUAGE

# `su` without a dash on Debian leaves the sbin directories out of PATH.
export PATH="$PATH:/usr/local/sbin:/usr/sbin:/sbin"

# Installation paths and upstream files.
readonly PANEL_INSTALL_DIR="/opt/calagopus-panel"
readonly WINGS_INSTALL_DIR="/opt/calagopus-wings"
readonly DATABASE_INSTALL_DIR="/opt/calagopus-database"
readonly PANEL_COMPOSE_BASE_URL="https://raw.githubusercontent.com/calagopus/panel/refs/heads/main"
readonly WINGS_COMPOSE_URL="https://raw.githubusercontent.com/calagopus/wings/refs/heads/main/compose.local.yml"

# Keep in sync with compatibility table in README.md (ID:VERSION_ID from /etc/os-release).
readonly TESTED_SYSTEMS="ubuntu:26.10 ubuntu:26.04 ubuntu:24.04 ubuntu:22.04 debian:13 debian:12"
readonly UNTESTED_SYSTEMS=""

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
# Set when these were not given as options, so changing answers resets them.
IP_DETECTED=false
DNS_SKIP_TYPED=false
SWITCH_TO_HEAVY=false
UPDATE=false
CHECK_ONLY=false
# Pairing a standalone Wings node with its Panel. The API key is never saved.
PAIR_ONLY=false
PANEL_URL=""
PANEL_API_KEY="${CALAGOPUS_PANEL_API_KEY:-}"
NODE_NAME=""
NODE_LOCATION=""
# Memory and disk for game servers, in %; 90 if empty.
MEMORY_PERCENT=""
DISK_PERCENT=""
# Ports for game servers ("none" to skip) and the address players see.
GAME_PORTS=""
GAME_ADDRESS=""
# Public SFTP port; 2022 if empty.
SFTP_PORT=""
# Outgoing mail ("none" to skip). The password is never saved.
SMTP_HOST=""
SMTP_PORT=""
SMTP_SECURITY=""
SMTP_USERNAME=""
SMTP_PASSWORD="${CALAGOPUS_SMTP_PASSWORD:-}"
SMTP_FROM=""
# Where game server backups go: "local" or "s3". The secret key is never saved.
BACKUP_STORAGE=""
S3_ENDPOINT=""
S3_REGION=""
S3_BUCKET=""
S3_ACCESS_KEY=""
S3_SECRET_KEY="${CALAGOPUS_S3_SECRET_KEY:-}"
# "yes" if administrators must use two-factor authentication.
REQUIRE_2FA=""
# How often to back up the Panel: 1h to 12h, daily, weekly, monthly or off. Then how many to keep.
BACKUP_SCHEDULE=""
BACKUP_KEEP=""
BACKUP=false
RESTORE_FILE=""
ASSUME_YES=false
# Egg collections to add to the Panel ("none" to skip) and eggs to install from them.
EGG_REPOS=""
EGGS=""
# "yes" to install MariaDB for the databases of game servers.
DATABASE_HOST=""
# "public" if these databases can be reached from the internet, otherwise "local".
DATABASE_ACCESS=""
# Egg of the test server ("none" to skip), its name, its CPU limit in % of one core (0 for none),
# and its memory and disk in MiB.
TEST_SERVER=""
SERVER_NAME=""
SERVER_CPU=""
SERVER_MEMORY=""
SERVER_DISK=""
TEST_SERVER_ADDRESS=""
# Swap in GiB: 0 for none, empty to change nothing.
SWAP_SIZE=""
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
    # Print the error once, not again for every $(...).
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
  sudo bash install.sh --backup
  sudo bash install.sh --restore FILE
  sudo bash install.sh --pair

Options:
  --mode MODE             Deployment mode: aio, panel, or wings
  --aio                   Alias for --mode aio (Panel + integrated Wings)
  --panel-only            Alias for --mode panel
  --wings-only            Alias for --mode wings
  --heavy                 Install a Panel image with extension support (default)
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
  --update                Update an installed Panel or Wings, with its MariaDB and Caddy;
                          rolls back on failure
  --check                 Check the health of an installed Panel or Wings
  --pair                  Pair an installed standalone Wings with the Panel
  --panel-url URL         Panel to pair Wings with (Wings only)
  --node-name NAME        Node name in the Panel (default: the Wings domain or hostname)
  --location NAME         Panel location for the node; created if it does not exist
  --memory-percent N      Memory for game servers, in % of the total (default: 90)
  --disk-percent N        Disk for game servers, in % of the total (default: 90)
  --game-ports PORTS      Ports to create for game servers, e.g., 25565-25600,30000
  --game-address ADDRESS  IP or domain shown to players (default: the server's IPv4)
  --sftp-port PORT        Port for SFTP (default: 2022)
  --egg-repos LIST        Egg collections to add, e.g., games,pelican-minecraft, or all;
                          also takes the https address of any Git repository with eggs
  --eggs NAMES            Eggs to install, e.g., "Paper, Velocity", or all
  --database-host         Install MariaDB for the databases of game servers, reachable from
                          the internet (AIO only)
  --private-database      The same, but only reachable from this server
  --test-server EGG       Create a quick test server with one of the --eggs, to check that game
                          servers work on this node (AIO only)
  --server-name NAME      Name of the test server (default: the egg and "test server")
  --server-cpu PERCENT    Its CPU limit, where 100 is one core (default: 0, no limit)
  --server-memory SIZE    Its memory, e.g., 2G or 1536M (default: 4G, or all of a smaller node)
  --server-disk SIZE      Its disk, e.g., 10G (default: 10G, or all of a smaller node)
  --smtp-host HOST        Mail server the Panel sends email through
  --smtp-port PORT        Port of the mail server (default: 587)
  --smtp-security TYPE    starttls, tls or none (default: tls on port 465, else starttls)
  --smtp-username USER    Username for the mail server
  --smtp-from EMAIL       Address the emails come from (default: the username)
  --s3-endpoint URL       Store game server backups in S3 storage instead of on the server
  --s3-region REGION      Region of the S3 storage (default: taken from the endpoint)
  --s3-bucket NAME        Bucket for the backups
  --s3-access-key KEY     Access key of the S3 storage
  --require-2fa           Administrators must use two-factor authentication
  --backup-every TIME     Back up the Panel every 1h, 2h, 3h, 4h, 6h, 8h or 12h, or daily, weekly,
                          monthly or off; used alone, it changes this for an installed Panel
  --backup-keep N         Keep the newest N of these backups (default: 7)
  --backup                Back up an installed Panel now, without stopping it
  --restore FILE          Replace the Panel's data with a backup made by this installer
  --yes                   Do not ask before --restore replaces the data
  --swap-size N           Set the server's swap to N GiB; 0 turns it off
  --skip-dns-check        Do not require the domain's A record to match --public-ip
  -h, --help              Show this help

For unattended setup, set the CALAGOPUS_ADMIN_PASSWORD environment variable.
For unattended pairing, set the CALAGOPUS_PANEL_API_KEY environment variable.
For a mail server with a password, set the CALAGOPUS_SMTP_PASSWORD environment variable.
For S3 storage, set the CALAGOPUS_S3_SECRET_KEY environment variable.
They are never saved by the installer.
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
            --pair) PAIR_ONLY=true; shift ;;
            --panel-url)
                (($# >= 2)) || die "--panel-url requires a URL"
                PANEL_URL=$(normalize_panel_url "$2")
                valid_panel_url "$PANEL_URL" || die "invalid Panel URL: $2"
                shift 2 ;;
            --node-name)
                (($# >= 2)) || die "--node-name requires a name"
                NODE_NAME=$(clean_input "$2")
                valid_panel_name "$NODE_NAME" || die "the node name must contain 3-255 characters on one line"
                shift 2 ;;
            --location)
                (($# >= 2)) || die "--location requires a name"
                NODE_LOCATION=$(clean_input "$2")
                valid_panel_name "$NODE_LOCATION" || die "the location name must contain 3-255 characters on one line"
                shift 2 ;;
            --memory-percent)
                (($# >= 2)) || die "--memory-percent requires a number"
                MEMORY_PERCENT=$(normalize_percent "$2")
                valid_percent "$MEMORY_PERCENT" || die "--memory-percent must be a number from 1 to 100"
                shift 2 ;;
            --disk-percent)
                (($# >= 2)) || die "--disk-percent requires a number"
                DISK_PERCENT=$(normalize_percent "$2")
                valid_percent "$DISK_PERCENT" || die "--disk-percent must be a number from 1 to 100"
                shift 2 ;;
            --game-ports)
                (($# >= 2)) || die "--game-ports requires a port or range"
                GAME_PORTS=$(normalize_game_ports "$2")
                shift 2 ;;
            --game-address)
                (($# >= 2)) || die "--game-address requires an IP or domain"
                GAME_ADDRESS=$(normalize_game_address "$2")
                valid_game_address "$GAME_ADDRESS" || die "invalid game address: $2"
                shift 2 ;;
            --sftp-port)
                (($# >= 2)) || die "--sftp-port requires a port"
                SFTP_PORT=$(clean_input "$2")
                valid_sftp_port "$SFTP_PORT" || die "--sftp-port must be $SFTP_PORT_RULE"
                shift 2 ;;
            --smtp-host)
                (($# >= 2)) || die "--smtp-host requires a mail server"
                SMTP_HOST=$(normalize_smtp_host "$2")
                valid_smtp_host "$SMTP_HOST" || die "invalid mail server: $2"
                SMTP_PORT=${SMTP_PORT:-$(smtp_host_port "$2")}
                shift 2 ;;
            --smtp-port)
                (($# >= 2)) || die "--smtp-port requires a port"
                SMTP_PORT=$(clean_input "$2")
                valid_port "$SMTP_PORT" || die "--smtp-port must be a number from 1 to 65535"
                shift 2 ;;
            --smtp-security)
                (($# >= 2)) || die "--smtp-security requires starttls, tls or none"
                SMTP_SECURITY=$(normalize_smtp_security "$2")
                valid_smtp_security "$SMTP_SECURITY" || die "--smtp-security must be starttls, tls or none"
                shift 2 ;;
            --smtp-username)
                (($# >= 2)) || die "--smtp-username requires a username"
                SMTP_USERNAME=$(clean_input "$2")
                valid_smtp_username "$SMTP_USERNAME" || die "the mail username must contain 1-255 characters on one line"
                shift 2 ;;
            --smtp-from)
                (($# >= 2)) || die "--smtp-from requires an email address"
                SMTP_FROM=$(normalize_admin_email "$2")
                valid_admin_email "$SMTP_FROM" || die "invalid sender address: $2"
                shift 2 ;;
            --s3-endpoint)
                (($# >= 2)) || die "--s3-endpoint requires a URL"
                S3_ENDPOINT=$(normalize_s3_endpoint "$2")
                valid_panel_url "$S3_ENDPOINT" || die "invalid S3 endpoint: $2 (leave out the bucket and any path)"
                BACKUP_STORAGE="s3"; shift 2 ;;
            --s3-region)
                (($# >= 2)) || die "--s3-region requires a region"
                S3_REGION=$(clean_input "$2")
                valid_s3_region "$S3_REGION" || die "invalid S3 region: $2"
                shift 2 ;;
            --s3-bucket)
                (($# >= 2)) || die "--s3-bucket requires a name"
                S3_BUCKET=$(clean_input "$2")
                valid_s3_bucket "$S3_BUCKET" || die "invalid S3 bucket: $2"
                shift 2 ;;
            --s3-access-key)
                (($# >= 2)) || die "--s3-access-key requires a key"
                S3_ACCESS_KEY=$(clean_input "$2")
                valid_s3_key "$S3_ACCESS_KEY" || die "invalid S3 access key"
                shift 2 ;;
            --require-2fa) REQUIRE_2FA="yes"; shift ;;
            --backup-every)
                (($# >= 2)) || die "--backup-every requires a time"
                BACKUP_SCHEDULE=$(normalize_backup_schedule "$2")
                valid_backup_schedule "$BACKUP_SCHEDULE" \
                    || die "--backup-every must be 1h, 2h, 3h, 4h, 6h, 8h, 12h, daily, weekly, monthly or off"
                shift 2 ;;
            --backup-keep)
                (($# >= 2)) || die "--backup-keep requires a number"
                BACKUP_KEEP=$(clean_input "$2")
                valid_backup_keep "$BACKUP_KEEP" || die "--backup-keep must be a number from 1 to 1000"
                shift 2 ;;
            --backup) BACKUP=true; shift ;;
            --restore)
                (($# >= 2)) && [[ -n $2 ]] || die "--restore requires a backup file"
                RESTORE_FILE=$2; shift 2 ;;
            --yes) ASSUME_YES=true; shift ;;
            --egg-repos)
                (($# >= 2)) || die "--egg-repos requires a collection"
                EGG_REPOS=$(normalize_egg_repos "$2")
                valid_egg_repos "$EGG_REPOS" || die "--egg-repos must be $EGG_REPOS_RULE"
                shift 2 ;;
            --eggs)
                (($# >= 2)) || die "--eggs requires egg names"
                EGGS=$(normalize_eggs "$2")
                valid_eggs "$EGGS" || die "--eggs must be egg names separated by commas, all or none"
                shift 2 ;;
            --database-host) DATABASE_HOST="yes"; DATABASE_ACCESS=${DATABASE_ACCESS:-public}; shift ;;
            --private-database) DATABASE_HOST="yes"; DATABASE_ACCESS="local"; shift ;;
            --test-server)
                (($# >= 2)) || die "--test-server requires an egg name"
                TEST_SERVER=$(normalize_eggs "$2")
                valid_test_server "$TEST_SERVER" || die "--test-server must be the name of one egg"
                shift 2 ;;
            --server-name)
                (($# >= 2)) || die "--server-name requires a name"
                SERVER_NAME=$(clean_input "$2")
                valid_panel_name "$SERVER_NAME" || die "the server name must contain 3-255 characters on one line"
                shift 2 ;;
            --server-cpu)
                (($# >= 2)) || die "--server-cpu requires a number"
                SERVER_CPU=$(normalize_percent "$2")
                valid_server_cpu "$SERVER_CPU" || die "--server-cpu must be $SERVER_CPU_RULE"
                shift 2 ;;
            --server-memory)
                (($# >= 2)) || die "--server-memory requires a size"
                SERVER_MEMORY=$(normalize_server_size "$2")
                valid_server_size "$SERVER_MEMORY" || die "--server-memory must be $SERVER_SIZE_RULE"
                shift 2 ;;
            --server-disk)
                (($# >= 2)) || die "--server-disk requires a size"
                SERVER_DISK=$(normalize_server_size "$2")
                valid_server_size "$SERVER_DISK" || die "--server-disk must be $SERVER_SIZE_RULE"
                shift 2 ;;
            --swap-size)
                (($# >= 2)) || die "--swap-size requires a number"
                SWAP_SIZE=$(normalize_swap_size "$2")
                valid_swap_size "$SWAP_SIZE" || die "--swap-size must be a number of GiB from 0 to 64"
                shift 2 ;;
            --skip-dns-check) SKIP_DNS_CHECK=true; shift ;;
            -h|--help) usage; exit 0 ;;
            *) die "unknown option: $1" ;;
        esac
    done
    # Checked last, because --sftp-port may come after --game-ports.
    [[ -z $GAME_PORTS ]] || valid_game_ports "$GAME_PORTS" || die "--game-ports must be $(game_ports_rule)"
    check_backup_options
}

check_backup_options() {
    local other=false
    if $UPDATE || $CHECK_ONLY || $FINISH_ONLY || $PAIR_ONLY || $SWITCH_TO_HEAVY; then other=true; fi
    if $BACKUP || [[ -n $RESTORE_FILE ]]; then
        if $other || { $BACKUP && [[ -n $RESTORE_FILE ]]; }; then
            die "--backup and --restore cannot be combined with each other, --update, --check, --finish, --pair or --switch-to-heavy"
        fi
        [[ $DEPLOYMENT_MODE != "wings" ]] || die "--backup and --restore apply only to Panel and AIO installations"
    fi
    if [[ -n $BACKUP_SCHEDULE$BACKUP_KEEP ]]; then
        if $BACKUP || $CHECK_ONLY || $PAIR_ONLY || $SWITCH_TO_HEAVY || [[ -n $RESTORE_FILE ]]; then
            die "--backup-every and --backup-keep can only be combined with a new installation, --update or --finish"
        fi
        [[ $DEPLOYMENT_MODE != "wings" ]] || die "--backup-every and --backup-keep apply only to Panel and AIO installations"
        [[ $BACKUP_SCHEDULE != "off" || -z $BACKUP_KEEP ]] || die "--backup-keep cannot be used with --backup-every off"
    fi
    ! $ASSUME_YES || [[ -n $RESTORE_FILE ]] || die "--yes applies only to --restore"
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

# Reduce a pasted Panel address to "https://host" or "https://host:port".
normalize_panel_url() {
    local value scheme="https" port=""
    value=$(clean_input "$1")
    value=${value,,}
    [[ $value == http://* ]] && scheme="http"
    value=${value#*://}
    while [[ $value == /* ]]; do
        value=${value#/}
    done
    value=${value%%[/?#\\]*}
    value=${value##*@}
    [[ $value == *:* ]] && port=":${value##*:}"
    printf '%s://%s%s' "$scheme" "$(normalize_host "$value")" "$port"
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

# "80 %" becomes "80".
normalize_percent() {
    local value
    value=$(clean_input "$1")
    trim "${value%\%}"
}

# "2 GB" becomes "2".
normalize_swap_size() {
    local value
    value=$(clean_input "$1")
    value=${value,,}
    value=${value%b}
    value=${value%i}
    trim "${value%g}"
}

# Print a size in MiB: "2", "2G" and "2 GiB" become 2048, and "1536M" becomes 1536.
normalize_server_size() {
    local value
    value=$(clean_input "$1")
    value=${value,,}
    if [[ $value =~ ^([0-9]{1,8}(\.[0-9]{1,3})?)[[:space:]]*((g|m)(i?b)?)?$ ]]; then
        awk -v size="${BASH_REMATCH[1]}" -v unit="${BASH_REMATCH[4]:-g}" \
            'BEGIN {printf "%d", unit == "g" ? size * 1024 : size}'
    else
        printf '%s' "$value"
    fi
}

# "25565 - 25600, 30000" becomes "25565-25600,30000", and "-" becomes "none".
normalize_game_ports() {
    local value
    value=$(clean_input "$1")
    value=$(sed -E 's/[[:space:]]*(-|–)[[:space:]]*/-/g; s/[[:space:],;]+/,/g; s/^,//; s/,$//' <<< "${value,,}")
    [[ $value != "-" && $value != "no" ]] || value="none"
    printf '%s' "$value"
}

normalize_game_address() {
    normalize_ipv4 "$1"
}

# "smtps://Smtp.example.com:465" becomes "smtp.example.com", and "-" becomes "none".
normalize_smtp_host() {
    local value
    value=$(normalize_ipv4 "$1")
    case "$value" in
        -|no|none) value="none" ;;
    esac
    printf '%s' "$value"
}

# Print the port in "smtp.example.com:465", if there is one.
smtp_host_port() {
    local value
    value=$(clean_input "$1")
    [[ $value =~ :([0-9]+)/?$ ]] || return 0
    value=${BASH_REMATCH[1]}
    if valid_port "$value"; then printf '%s' "$value"; fi
}

normalize_smtp_security() {
    local value
    value=$(clean_input "$1")
    value=${value,,}
    case "${value%[.)]}" in
        1|starttls|start_tls) value="starttls" ;;
        2|tls|ssl|ssl/tls|implicit_tls) value="tls" ;;
        3|none|no|-) value="none" ;;
    esac
    printf '%s' "$value"
}

# "1, 3" becomes "games,generic", and "-" becomes "none".
normalize_egg_repos() {
    local value item result=""
    local -a items=()
    value=$(clean_input "$1")
    read -r -a items <<< "${value//[,;]/ }" || true
    for item in ${items[@]+"${items[@]}"}; do
        case "${item,,}" in
            *://*|*.*/*) item=$(normalize_egg_url "$item") ;;
            all) item=${EGG_COLLECTIONS// /,} ;;
            -|no|none) item="none" ;;
            game) item="games" ;;
            app|apps|application) item="applications" ;;
            *)
                item=${item,,}
                item=${item%[.)]}
                if [[ $item =~ ^[1-9][0-9]?$ ]]; then
                    item=$(cut -d ' ' -f "$item" <<< "$EGG_COLLECTIONS")
                    item=${item:-unknown}
                fi
                ;;
        esac
        [[ ",$result," == *",$item,"* ]] || result+="${result:+,}$item"
    done
    # Drop repeated names when "all" was combined with others.
    tr ',' '\n' <<< "$result" | awk '!seen[$0]++' | paste -sd, - | tr -d '\n'
}

# "github.com/owner/eggs/tree/main" becomes "https://github.com/owner/eggs".
normalize_egg_url() {
    local value=$1 host path
    if [[ ${value,,} == http://* || ${value,,} == https://* ]]; then
        host=${value#*://}
    elif [[ $value == *://* ]]; then
        printf '%s' "$value"
        return 0
    else
        host=$value
    fi
    host=${host%%[?#]*}
    path=${host#*/}
    host=${host%%/*}
    host=${host,,}
    while [[ $path == */ ]]; do path=${path%/}; done
    if [[ $host == "github.com" || $host == "www.github.com" ]]; then
        host="github.com"
        path=$(cut -d / -f 1-2 <<< "$path")
        path=${path%.git}
    fi
    printf 'https://%s/%s' "$host" "$path"
}

# " Paper ,, Velocity " becomes "Paper,Velocity", and "-" becomes "none".
normalize_eggs() {
    local value
    value=$(clean_input "${1//\"/}")
    value=$(sed -E 's/[[:space:]]+/ /g; s/ ?[,;][ ,;]*/,/g; s/^,//; s/,$//' <<< "$value")
    case "${value,,}" in
        -|no|none) value="none" ;;
        all|all,*|*,all|*,all,*) value="all" ;;
    esac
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
    [[ ${#1} -le 253 && $1 =~ ^([a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?\.)+([a-zA-Z]{2,63}|xn--[a-zA-Z0-9-]{0,58}[a-zA-Z0-9])$ ]]
}

valid_panel_url() {
    local host port
    [[ $1 =~ ^https?://([a-z0-9.-]+)(:([0-9]{1,5}))?$ ]] || return 1
    host=${BASH_REMATCH[1]} port=${BASH_REMATCH[3]:-443}
    ((10#$port >= 1 && 10#$port <= 65535)) || return 1
    validate_ipv4 "$host" || valid_domain "$host"
}

valid_percent() {
    [[ $1 =~ ^[1-9][0-9]{0,2}$ ]] && (($1 <= 100))
}

valid_swap_size() {
    [[ $1 =~ ^(0|[1-9][0-9]?)$ ]] && (($1 <= 64))
}

readonly SERVER_CPU_RULE="a whole number in %, where 100 is one core and 0 is no limit"

valid_server_cpu() { [[ $1 =~ ^(0|[1-9][0-9]{0,5})$ ]]; }

readonly SERVER_SIZE_RULE="a size from 256M to 16384G, e.g., 2G or 1536M"

valid_server_size() {
    [[ $1 =~ ^[1-9][0-9]{2,7}$ ]] && (($1 >= 256 && $1 <= 16777216))
}

valid_port() {
    [[ $1 =~ ^[1-9][0-9]{0,4}$ ]] && (($1 <= 65535))
}

readonly SFTP_PORT_RULE="a port from 1024 to 65535 other than 2019, 8000 and 8080"

valid_sftp_port() {
    valid_port "$1" && (($1 >= 1024 && $1 != 2019 && $1 != 8000 && $1 != 8080))
}

game_ports_rule() {
    printf 'ports from 1024 to 65535 without 2019, %s, 8000 and 8080, e.g., 25565-25600,30000' "${SFTP_PORT:-2022}"
}

# Calagopus and Caddy use the ports that are refused here.
valid_game_ports() {
    local part first last used
    local -a parts
    [[ $1 != "none" ]] || return 0
    [[ $1 =~ ^[1-9][0-9]{3,4}(-[1-9][0-9]{3,4})?(,[1-9][0-9]{3,4}(-[1-9][0-9]{3,4})?)*$ ]] || return 1
    IFS=, read -r -a parts <<< "$1"
    for part in "${parts[@]}"; do
        first=${part%-*} last=${part#*-}
        ((first >= 1024 && last <= 65535 && first <= last)) || return 1
        for used in 2019 "${SFTP_PORT:-2022}" 8000 8080; do
            ((used < first || used > last)) || return 1
        done
    done
}

valid_game_address() {
    validate_ipv4 "$1" || valid_domain "$1"
}

valid_smtp_host() {
    [[ $1 == "none" ]] || validate_ipv4 "$1" || valid_domain "$1"
}

valid_smtp_security() {
    [[ $1 == "starttls" || $1 == "tls" || $1 == "none" ]]
}

valid_smtp_username() {
    [[ $1 != *$'\n'* && ${#1} -ge 1 && ${#1} -le 255 ]]
}

normalize_backup_schedule() {
    local value
    value=$(clean_input "$1")
    value=${value,,}
    value=${value// /}
    value=${value#every}
    case "$value" in
        hourly|hour|60m) value="1h" ;;
        24h|1d|day) value="daily" ;;
        168h|7d|1w|week) value="weekly" ;;
        month) value="monthly" ;;
        never|none|no|0) value="off" ;;
    esac
    printf '%s' "$value" | sed -E 's/^([0-9]+)hours?$/\1h/'
}

valid_backup_schedule() {
    [[ $1 =~ ^((1|2|3|4|6|8|12)h|daily|weekly|monthly|off)$ ]]
}

valid_backup_keep() {
    [[ $1 =~ ^[1-9][0-9]{0,3}$ ]] && (($1 <= 1000))
}

backup_schedule_text() {
    case "$1" in
        1h) printf 'every hour' ;;
        *h) printf 'every %s hours' "${1%h}" ;;
        daily) printf 'every day' ;;
        weekly) printf 'every week' ;;
        monthly) printf 'every month' ;;
    esac
}

backup_schedule_minutes() {
    case "$1" in
        *h) printf '%s' $((${1%h} * 60)) ;;
        daily) printf '1440' ;;
        weekly) printf '10080' ;;
        monthly) printf '44640' ;;
    esac
}

# Print nothing if the address contains a path or a bucket.
normalize_s3_endpoint() {
    local value
    value=$(clean_input "$1")
    while [[ $value == */ ]]; do value=${value%/}; done
    [[ ${value#*://} == *[/?#]* ]] || normalize_panel_url "$value"
}

valid_s3_region() {
    [[ $1 =~ ^[A-Za-z0-9][A-Za-z0-9_-]{0,62}$ ]]
}

valid_s3_bucket() {
    [[ $1 =~ ^[A-Za-z0-9][A-Za-z0-9._-]{1,61}[A-Za-z0-9]$ ]]
}

# Also used for the secret key.
valid_s3_key() {
    [[ ${#1} -le 255 && $1 =~ ^[[:graph:]]+$ ]]
}

# In the order of the numbers in the question.
readonly EGG_COLLECTIONS="games applications generic pelican-minecraft pelican-games-steamcmd pelican-games-standalone pelican-voice pelican-chatbots pelican-database pelican-software pelican-generic pelican-monitoring pelican-storage"
readonly EGG_REPOS_RULE="all, none, https addresses of Git repositories, or any of: ${EGG_COLLECTIONS// /, }"

valid_egg_repos() {
    local item
    [[ $1 != "none" ]] || return 0
    [[ -n $1 && $1 != *$'\n'* && $1 != ,* && $1 != *, && $1 != *,,* ]] || return 1
    local -a items
    IFS=, read -r -a items <<< "$1"
    for item in "${items[@]}"; do
        [[ " $EGG_COLLECTIONS " == *" $item "* ]] || valid_egg_url "$item" || return 1
    done
}

valid_egg_url() {
    [[ ${#1} -le 200 && $1 =~ ^https://[a-z0-9.-]+\.[a-z0-9-]+(:[0-9]{1,5})?(/[A-Za-z0-9._~-]+)+$ ]] || return 1
    [[ $1 != https://github.com/* || $1 == https://github.com/*/* ]]
}

valid_eggs() {
    [[ -n $1 && $1 != *$'\n'* && ${#1} -le 2000 ]] || return 1
    [[ $1 == "none" || ! ",${1,,}," =~ ,(-|no|none), ]]
}

valid_test_server() {
    [[ $1 == "none" ]] || { valid_eggs "$1" && [[ $1 != "all" && $1 != *,* ]]; }
}

valid_panel_name() {
    [[ $1 != *$'\n'* && ${#1} -ge 3 && ${#1} -le 255 ]]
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
                        warn "Choose one of the numbers above."
                        continue
                    fi
                    DEPLOYMENT_MODE="panel"; IMAGE_VARIANT="heavy"; SWITCH_TO_HEAVY=true; break
                    ;;
                *) warn "Choose one of the numbers above." ;;
            esac
        done
    fi
    [[ $DEPLOYMENT_MODE == "aio" || $DEPLOYMENT_MODE == "panel" || $DEPLOYMENT_MODE == "wings" ]] \
        || die "--mode must be aio, panel, or wings"

    if [[ $DEPLOYMENT_MODE == "wings" ]]; then
        [[ -z $IMAGE_VARIANT || $IMAGE_VARIANT == "basic" ]] || die "Wings has no heavy image; --heavy applies only to Panel and AIO"
        [[ -z $ADMIN_USERNAME && -z $ADMIN_EMAIL && -z $ADMIN_FIRST_NAME && -z $ADMIN_LAST_NAME ]] \
            || die "administrator options apply only to Panel and AIO installations"
        [[ -z $EGG_REPOS && -z $EGGS ]] || die "--egg-repos and --eggs apply only to Panel and AIO installations"
        [[ -z $SMTP_HOST$SMTP_PORT$SMTP_SECURITY$SMTP_USERNAME$SMTP_FROM && -z $REQUIRE_2FA ]] \
            || die "the --smtp options and --require-2fa apply only to Panel and AIO installations"
        [[ -z $BACKUP_SCHEDULE$BACKUP_KEEP ]] || die "--backup-every and --backup-keep apply only to Panel and AIO installations"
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
        [[ -z $PANEL_URL && -z $NODE_NAME && -z $NODE_LOCATION ]] \
            || die "--panel-url, --node-name and --location apply only to Wings installations"
        [[ $DEPLOYMENT_MODE == "aio" || ( -z $MEMORY_PERCENT && -z $DISK_PERCENT ) ]] \
            || die "--memory-percent and --disk-percent do not apply to Panel only, because it has no node"
        [[ $DEPLOYMENT_MODE == "aio" || ( -z $GAME_PORTS && -z $GAME_ADDRESS ) ]] \
            || die "--game-ports and --game-address do not apply to Panel only, because it has no node"
        [[ $DEPLOYMENT_MODE == "aio" || -z $BACKUP_STORAGE$S3_REGION$S3_BUCKET$S3_ACCESS_KEY ]] \
            || die "the --s3 options do not apply to Panel only, because it has no node"
        [[ $DEPLOYMENT_MODE == "aio" || -z $SFTP_PORT ]] \
            || die "--sftp-port does not apply to Panel only, because it has no SFTP"
    fi

    if [[ $DEPLOYMENT_MODE != "wings" && -z $IMAGE_VARIANT ]]; then
        if ! has_terminal; then
            IMAGE_VARIANT="heavy"
        else
            default="yes"
            if [[ ${PREVIOUS[image]:-} == "basic" ]]; then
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
            PUBLIC_IP=$candidate IP_DETECTED=true
        fi
    fi

    # Fall back to public IP lookup.
    if [[ -z $PUBLIC_IP ]] && command -v curl >/dev/null; then
        candidate=$(curl -4fsS --connect-timeout 3 --max-time 5 https://api.ipify.org 2>/dev/null || true)
        if validate_ipv4 "$candidate" 2>/dev/null; then
            PUBLIC_IP=$candidate IP_DETECTED=true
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
    [[ $DEPLOYMENT_MODE != "wings" ]] || return 0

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
    if [[ $ADMIN_NAMES_COLLECTED == false && -z $ADMIN_FIRST_NAME ]] && $ASKED_INTERACTIVELY && has_terminal; then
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
    if [[ $ADMIN_NAMES_COLLECTED == false && -z $ADMIN_LAST_NAME ]] && $ASKED_INTERACTIVELY && has_terminal; then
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

# Ask how to pair Wings with a Panel.
prompt_pairing_inputs() {
    local default="yes"
    if [[ -z $PANEL_URL ]]; then
        # Without --panel-url, an unattended installation leaves Wings waiting to be paired.
        if ! $PAIR_ONLY; then
            if ! $ASKED_INTERACTIVELY || ! has_terminal; then
                [[ -z $NODE_NAME && -z $NODE_LOCATION && -z $PANEL_API_KEY && -z $MEMORY_PERCENT && -z $DISK_PERCENT \
                    && -z $GAME_PORTS && -z $GAME_ADDRESS && -z $BACKUP_STORAGE$S3_REGION$S3_BUCKET$S3_ACCESS_KEY ]] || die "to pair this node, also provide --panel-url"
                return 0
            fi
            [[ ${PREVIOUS[pair]:-} == "no" ]] && default="no"
            confirm_default "Pair this node with your Panel automatically?" "$default" || return 0
        fi
        has_terminal || die "--pair requires --panel-url"
        install_pairing_tools
        while true; do
            read_terminal -r -p "Panel address (for example https://panel.example.com)${PREVIOUS[panel_url]:+ [${PREVIOUS[panel_url]}]}: " PANEL_URL
            PANEL_URL=$(normalize_panel_url "${PANEL_URL:-${PREVIOUS[panel_url]:-}}")
            if ! valid_panel_url "$PANEL_URL"; then
                warn "Enter the address you use to open the Panel, e.g., https://panel.example.com."
            elif panel_answers; then
                break
            else
                warn "Cannot use this address: $(panel_problem)"
                if [[ $PANEL_STATUS == "000" && $PANEL_URL == https://* ]]; then
                    info "If your Panel does not use HTTPS, start the address with http://"
                fi
            fi
            PANEL_URL=""
        done
    else
        install_pairing_tools
        panel_answers || die "cannot pair with the Panel: $(panel_problem); use --panel-url to give the right address"
    fi
    if [[ -z $PANEL_API_KEY ]] && ! has_terminal; then
        die "set CALAGOPUS_PANEL_API_KEY to pair this node with the Panel"
    fi
    ask_panel_api_key
    prompt_node_details || die "cannot pair with the Panel; fix the problem above and try again"
    prompt_node_limits
    prompt_game_ports
    prompt_backup_storage
}

total_memory_mib() { awk '/^MemTotal:/ {print int($2 / 1024)}' /proc/meminfo; }

# Size of the disk that holds the game servers.
total_disk_mib() {
    local path="/var/lib/calagopus-wings"
    [[ -d $path ]] || path="/var/lib"
    df -Pk "$path" | awk 'NR == 2 {print int($2 / 1024)}'
}

node_memory_mib() { printf '%s' "$(($(total_memory_mib) * ${MEMORY_PERCENT:-90} / 100))"; }
node_disk_mib() { printf '%s' "$(($(total_disk_mib) * ${DISK_PERCENT:-90} / 100))"; }

# ask_percent VARIABLE NAME TOTAL_MIB DEFAULT
ask_percent() {
    local answer
    while true; do
        read_terminal -r -p "$2 for game servers, in % of this server's $(awk -v mib="$3" 'BEGIN {printf "%.1f", mib / 1024}') GiB [$4]: " answer
        answer=$(normalize_percent "$answer")
        answer=${answer:-$4}
        valid_percent "$answer" && break
        warn "Enter a number from 1 to 100."
    done
    printf -v "$1" '%s' "$answer"
}

prompt_node_limits() {
    $ASKED_INTERACTIVELY && has_terminal || return 0
    [[ -n $MEMORY_PERCENT ]] || ask_percent MEMORY_PERCENT "Memory" "$(total_memory_mib)" "${PREVIOUS[memory_percent]:-90}"
    [[ -n $DISK_PERCENT ]] || ask_percent DISK_PERCENT "Disk" "$(total_disk_mib)" "${PREVIOUS[disk_percent]:-90}"
}

port_in_use() {
    command -v ss >/dev/null && [[ -n $(ss -Htln "sport = :$1" 2>/dev/null) ]]
}

prompt_sftp_port() {
    local default=${PREVIOUS[sftp_port]:-2022}
    [[ $DEPLOYMENT_MODE != "panel" ]] || return 0
    $ASKED_INTERACTIVELY && has_terminal || return 0
    while [[ -z $SFTP_PORT ]]; do
        read_terminal -r -p "Port for SFTP, used to upload files to game servers [$default]: " SFTP_PORT
        SFTP_PORT=$(clean_input "$SFTP_PORT")
        SFTP_PORT=${SFTP_PORT:-$default}
        if ! valid_sftp_port "$SFTP_PORT"; then
            warn "Enter $SFTP_PORT_RULE."
        elif [[ -n $GAME_PORTS ]] && ! valid_game_ports "$GAME_PORTS"; then
            warn "Port $SFTP_PORT is one of the game ports; choose another one."
        elif port_in_use "$SFTP_PORT"; then
            warn "Port $SFTP_PORT is already in use on this server; choose another one."
        else
            break
        fi
        SFTP_PORT=""
    done
}

prompt_game_ports() {
    local default=${PREVIOUS[game_ports]:-25565-25600}
    if ! { $ASKED_INTERACTIVELY && has_terminal; }; then
        [[ -z $GAME_ADDRESS || -n $GAME_PORTS ]] || die "--game-address also needs --game-ports"
        return 0
    fi
    # Do not offer ports that include the SFTP port.
    valid_game_ports "$default" || default="25565-25600"
    valid_game_ports "$default" || default="25601-25636"
    while [[ -z $GAME_PORTS ]]; do
        read_terminal -r -p "Ports for game servers (- for none) [$default]: " GAME_PORTS
        GAME_PORTS=$(normalize_game_ports "${GAME_PORTS:-$default}")
        valid_game_ports "$GAME_PORTS" && break
        warn "Enter $(game_ports_rule)."
        GAME_PORTS=""
    done
    [[ $GAME_PORTS != "none" ]] || return 0
    default=${PREVIOUS[game_address]:-$PUBLIC_IP}
    while [[ -z $GAME_ADDRESS ]]; do
        read_terminal -r -p "IP or domain shown to players [$default]: " GAME_ADDRESS
        GAME_ADDRESS=$(normalize_game_address "${GAME_ADDRESS:-$default}")
        valid_game_address "$GAME_ADDRESS" && break
        warn "Enter an IPv4 address or a domain, e.g., play.example.com."
        GAME_ADDRESS=""
    done
}

# egg_names URL: print the names of the eggs in a Git repository.
egg_names() {
    local archive names
    archive=$(mktemp)
    curl -fsSL --connect-timeout 5 --max-time 30 -o "$archive" "$1/archive/HEAD.tar.gz" 2>/dev/null \
        || { rm -f -- "$archive"; return 1; }
    names=$(tar -xzOf "$archive" --wildcards --exclude='*/.github' '*.json' '*.yaml' '*.yml' 2>/dev/null \
        | sed -nE 's/^( {2}| {4}|\t)?"name": *"(.*)",?[[:space:]]*$/\2/p; s/^\}?name: *//p' \
        | sed -E "s/^'(.*)'[[:space:]]*\$/\\1/; s/^\"(.*)\"[[:space:]]*\$/\\1/; s/''/'/g; s/\\\\([\"\/\\\\])/\\1/g; s/[[:space:]]+/ /g; s/ \$//" || true)
    rm -f -- "$archive"
    [[ -n $names ]] && printf '%s\n' "$names"
}

# warn_unknown_egg NAME ALL_NAMES
warn_unknown_egg() {
    local similar
    similar=$(grep -iF -- "$1" <<< "$2" | sort -fu | head -n 5 | paste -sd '|' - || true)
    warn "There is no egg named \"$1\"${similar:+; similar ones: ${similar//|/, }}"
}

# Set KNOWN_EGGS to the names in EGGS that exist, and return 1 if some don't.
find_known_eggs() {
    local names="" more collection name nest about url wanted unknown=false
    local -a wanted_eggs
    KNOWN_EGGS=""
    info "Checking the egg names"
    for collection in ${EGG_REPOS//,/ }; do
        describe_egg_repo "$collection"
        # Names that can't be checked now are checked again when installing.
        more=$(egg_names "${url%.git}") || return 0
        names+="${more}"$'\n'
    done
    IFS=, read -r -a wanted_eggs <<< "$EGGS"
    for wanted in "${wanted_eggs[@]}"; do
        if grep -qixF -- "$wanted" <<< "$names"; then
            KNOWN_EGGS+="${KNOWN_EGGS:+,}$wanted"
        else
            warn_unknown_egg "$wanted" "$names"
            unknown=true
        fi
    done
    ! $unknown
}

check_egg_options() {
    [[ -z $EGGS || $EGGS == "none" || ( -n $EGG_REPOS && $EGG_REPOS != "none" ) ]] || die "--eggs also needs --egg-repos"
}

prompt_eggs() {
    local default=${PREVIOUS[egg_repos]:-1}
    if ! { $ASKED_INTERACTIVELY && has_terminal; }; then
        check_egg_options
        return 0
    fi
    if [[ -z $EGG_REPOS ]]; then
        cat <<'EOF'
Eggs tell the Panel how to install each game or app. Choose which collections to add:
  Pterodactyl:  1) Games         2) Applications  3) Generic (Node.js, Python, Java...)
  Pelican:      4) Minecraft     5) Steam games   6) Other games  7) Voice servers
                8) Chat bots     9) Databases    10) Software    11) Generic
               12) Monitoring   13) Storage
You can also paste the address of another Git repository. Eggs run scripts, so only add ones you trust.
EOF
    fi
    while [[ -z $EGG_REPOS ]]; do
        read_terminal -r -p "Collections to add, e.g., 1,4 (or all, - for none) [$default]: " EGG_REPOS
        EGG_REPOS=$(normalize_egg_repos "${EGG_REPOS:-$default}")
        valid_egg_repos "$EGG_REPOS" && break
        warn "Enter numbers from the list, https addresses, all, or - for none."
        EGG_REPOS=""
    done
    if [[ $EGG_REPOS == "none" ]]; then
        EGGS="none"
        return 0
    fi
    default=${PREVIOUS[eggs]:--}
    while [[ -z $EGGS ]]; do
        read_terminal -r -p "Eggs to install now, e.g., Paper, Velocity (or all, - for none) [$default]: " EGGS
        EGGS=$(normalize_eggs "${EGGS:-$default}")
        if ! valid_eggs "$EGGS"; then
            warn "Enter egg names separated by commas, all, or - for none."
        elif [[ $EGGS == "all" || $EGGS == "none" ]] || find_known_eggs; then
            break
        else
            default=${KNOWN_EGGS:--}
        fi
        EGGS=""
    done
}

has_test_server() { [[ -n $TEST_SERVER && $TEST_SERVER != "none" ]]; }

size_text() {
    if (($1 % 1024 == 0)); then printf '%s GiB' "$(($1 / 1024))"; else printf '%s MiB' "$1"; fi
}

cpu_text() { if (($1 == 0)); then printf 'no CPU limit'; else printf '%s%% CPU' "$1"; fi; }

# default_server_size NODE_SIZE USUAL: the usual size, or all of a smaller node.
default_server_size() { if (($1 < $2)); then printf '%s' "$1"; else printf '%s' "$2"; fi; }

set_test_server_defaults() {
    SERVER_NAME=${SERVER_NAME:-"${TEST_SERVER^} test server"}
    SERVER_CPU=${SERVER_CPU:-0}
    SERVER_MEMORY=${SERVER_MEMORY:-$(default_server_size "$(node_memory_mib)" 4096)}
    SERVER_DISK=${SERVER_DISK:-$(default_server_size "$(node_disk_mib)" 10240)}
}

egg_is_chosen() { [[ $EGGS == "all" || ",${EGGS,,}," == *",${1,,},"* ]]; }

check_test_server_options() {
    if ! has_test_server; then
        [[ -z $SERVER_NAME$SERVER_CPU$SERVER_MEMORY$SERVER_DISK ]] || die "the --server options also need --test-server"
        return 0
    fi
    [[ $DEPLOYMENT_MODE == "aio" ]] || die "--test-server applies only to All-in-One"
    [[ -n $GAME_PORTS && $GAME_PORTS != "none" ]] || die "--test-server also needs --game-ports"
    egg_is_chosen "$TEST_SERVER" || die "--test-server must be one of the --eggs"
    set_test_server_defaults
    ((SERVER_CPU <= $(nproc) * 100)) || die "--server-cpu is more than the $(($(nproc) * 100))% of this server's CPU"
    ((SERVER_MEMORY <= $(node_memory_mib))) || die "--server-memory is more than the $(node_memory_mib) MiB for game servers"
    ((SERVER_DISK <= $(node_disk_mib))) || die "--server-disk is more than the $(node_disk_mib) MiB for game servers"
}

# ask_server_size VARIABLE NAME DEFAULT MAXIMUM
ask_server_size() {
    local answer
    while [[ -z ${!1} ]]; do
        read_terminal -r -p "$2 for the test server, e.g., 2G or 1536M [$(size_text "$3")]: " answer
        answer=$(clean_input "$answer")
        answer=$(normalize_server_size "${answer:-$3M}")
        if ! valid_server_size "$answer"; then
            warn "Enter $SERVER_SIZE_RULE."
        elif ((answer > $4)); then
            warn "Game servers can use up to $4 MiB here; enter a smaller size."
        else
            printf -v "$1" '%s' "$answer"
        fi
    done
}

prompt_test_server() {
    local default answer memory disk
    if ! { $ASKED_INTERACTIVELY && has_terminal; } || [[ $DEPLOYMENT_MODE != "aio" ]]; then
        check_test_server_options
        return 0
    fi
    # A game server needs an egg and a port.
    if [[ $EGGS == @(|none) || $GAME_PORTS == @(|none) ]]; then
        ! has_test_server || warn "The test server needs an egg and game ports, so it will not be created"
        TEST_SERVER="none" SERVER_NAME="" SERVER_CPU="" SERVER_MEMORY="" SERVER_DISK=""
        return 0
    fi
    if [[ -z $TEST_SERVER ]]; then
        default="no"
        [[ ${PREVIOUS[test_server]:-none} == "none" ]] || default="yes"
        confirm_default "Create a quick test server, to check that game servers work on this node?" "$default" || { TEST_SERVER="none"; return 0; }
    fi
    if has_test_server && ! egg_is_chosen "$TEST_SERVER"; then
        warn "$TEST_SERVER is not one of the eggs to install."
        TEST_SERVER=""
    fi
    default=${PREVIOUS[test_server]:-}
    if [[ $default == @(|none) ]] || ! egg_is_chosen "$default"; then
        default=""
        [[ $EGGS == "all" ]] || default=${EGGS%%,*}
    fi
    # There is nothing to choose with only one egg.
    if [[ -z $TEST_SERVER && $EGGS != "all" && $EGGS != *,* ]]; then TEST_SERVER=$EGGS; fi
    while [[ -z $TEST_SERVER ]]; do
        read_terminal -r -p "Egg for the test server${default:+ [$default]}: " answer
        TEST_SERVER=$(normalize_eggs "${answer:-$default}")
        if [[ $TEST_SERVER == "none" ]]; then
            return 0
        elif ! valid_test_server "$TEST_SERVER"; then
            warn "Enter the name of one egg."
        elif ! egg_is_chosen "$TEST_SERVER"; then
            warn "Choose one of the eggs to install: ${EGGS//,/, }"
        elif [[ $EGGS != "all" ]] || EGGS=$TEST_SERVER find_known_eggs; then
            break
        fi
        TEST_SERVER=""
    done
    default="${TEST_SERVER^} test server"
    [[ ${PREVIOUS[test_server]:-} != "$TEST_SERVER" ]] || default=${PREVIOUS[server_name]:-$default}
    while [[ -z $SERVER_NAME ]]; do
        read_terminal -r -p "Name of the test server [$default]: " answer
        answer=$(clean_input "$answer")
        SERVER_NAME=${answer:-$default}
        valid_panel_name "$SERVER_NAME" && break
        warn "Enter 3 to 255 characters."
        SERVER_NAME=""
    done
    default=${PREVIOUS[server_cpu]:-0}
    while [[ -z $SERVER_CPU ]]; do
        read_terminal -r -p "CPU limit for the test server in %, where 100 is one core (0 for no limit) [$default]: " answer
        answer=$(normalize_percent "$answer")
        SERVER_CPU=${answer:-$default}
        if ! valid_server_cpu "$SERVER_CPU"; then
            warn "Enter $SERVER_CPU_RULE."
        elif ((SERVER_CPU > $(nproc) * 100)); then
            warn "This server has $(($(nproc) * 100))% CPU; enter a smaller number, or 0 for no limit."
        else
            break
        fi
        SERVER_CPU=""
    done
    memory=$(node_memory_mib) disk=$(node_disk_mib)
    ask_server_size SERVER_MEMORY "Memory" "${PREVIOUS[server_memory]:-$(default_server_size "$memory" 4096)}" "$memory"
    ask_server_size SERVER_DISK "Disk" "${PREVIOUS[server_disk]:-$(default_server_size "$disk" 10240)}" "$disk"
}

prompt_database_host() {
    local answer default=1
    $ASKED_INTERACTIVELY && has_terminal && [[ -z $DATABASE_HOST ]] || return 0
    if confirm_default "Install MariaDB, so game servers can have databases? Some plugins need one" "${PREVIOUS[database_host]:-no}"; then
        DATABASE_HOST="yes"
    else
        DATABASE_HOST="no"
        return 0
    fi
    [[ ${PREVIOUS[database_access]:-} != "local" ]] || default=2
    printf 'Who can connect to these databases?\n  1) Anyone on the internet with the username and password\n  2) Only this server and its game servers\n'
    while true; do
        read_terminal -r -p "Selection [$default]: " answer
        answer=$(clean_input "$answer")
        answer=${answer%[.)]}
        case "${answer:-$default}" in
            1) DATABASE_ACCESS="public"; return 0 ;;
            2) DATABASE_ACCESS="local"; return 0 ;;
            *) warn "Choose 1 or 2." ;;
        esac
    done
}

# Guess the region from the address, e.g., s3.eu-central-1.amazonaws.com.
default_s3_region() {
    case "$1" in
        *.r2.cloudflarestorage.com) printf 'auto' ;;
        *://s3.*.amazonaws.com|*://s3.*.backblazeb2.com|*://s3.*.wasabisys.com)
            sed -E 's#^.*://s3\.([^.]+)\..*#\1#' <<< "$1" | tr -d '\n' ;;
        *) printf 'us-east-1' ;;
    esac
}

hex_sha256() { sha256sum | cut -d ' ' -f 1; }

# hmac_sha256 HEX_KEY TEXT: this keeps the key out of the process list.
hmac_sha256() {
    local key=$1 inner="" outer="" i byte
    while ((${#key} < 128)); do key+="00"; done
    for ((i = 0; i < 128; i += 2)); do
        byte=$((16#${key:i:2}))
        printf -v inner '%s\\x%02x' "$inner" $((byte ^ 0x36))
        printf -v outer '%s\\x%02x' "$outer" $((byte ^ 0x5c))
    done
    inner=$({ printf '%b' "$inner"; printf '%s' "$2"; } | hex_sha256)
    { printf '%b' "$outer"; printf '%b' "$(sed 's/../\\x&/g' <<< "$inner")"; } | hex_sha256
}

# s3_request METHOD: send or delete a small test file, and print the answer and the HTTP status.
s3_request() {
    local method=$1 host=${S3_ENDPOINT#*://} path="/${S3_BUCKET}/calagopus-installer-test" body="" time hash scope key part request
    [[ $method != "PUT" ]] || body="test"
    time=$(date -u +%Y%m%dT%H%M%SZ)
    hash=$(printf '%s' "$body" | hex_sha256)
    scope="${time%T*}/${S3_REGION}/s3/aws4_request"
    # curl leaves the usual port out of the Host header.
    [[ $S3_ENDPOINT != https://*:443 ]] || host=${host%:443}
    [[ $S3_ENDPOINT != http://*:80 ]] || host=${host%:80}
    request=$(printf '%s\n%s\n\nhost:%s\nx-amz-content-sha256:%s\nx-amz-date:%s\n\nhost;x-amz-content-sha256;x-amz-date\n%s' \
        "$method" "$path" "$host" "$hash" "$time" "$hash")
    key=$(printf 'AWS4%s' "$S3_SECRET_KEY" | od -An -v -tx1 | tr -d ' \n')
    # A key over 64 bytes is hashed first.
    ((${#key} <= 128)) || key=$(printf 'AWS4%s' "$S3_SECRET_KEY" | hex_sha256)
    for part in "${time%T*}" "$S3_REGION" s3 aws4_request \
        "$(printf 'AWS4-HMAC-SHA256\n%s\n%s\n%s' "$time" "$scope" "$(printf '%s' "$request" | hex_sha256)")"; do
        key=$(hmac_sha256 "$key" "$part")
    done
    curl -sS --connect-timeout 10 --max-time 20 -X "$method" -w '\n%{http_code}' \
        -H "x-amz-date: $time" -H "x-amz-content-sha256: $hash" \
        -H "Authorization: AWS4-HMAC-SHA256 Credential=${S3_ACCESS_KEY}/${scope}, SignedHeaders=host;x-amz-content-sha256;x-amz-date, Signature=${key}" \
        ${body:+--data-binary "$body"} "${S3_ENDPOINT}${path}" 2>&1
}

# Write and delete a test file, and print the problem, if any.
s3_problem() {
    local answer code
    if ! answer=$(s3_request PUT); then
        answer=${answer%$'\n'000}
        printf 'could not connect to %s (%s)' "$S3_ENDPOINT" "${answer//$'\n'/ }"
        return 0
    fi
    if [[ $answer == *$'\n'2?? ]]; then
        answer=$(s3_request DELETE) || true
        [[ $answer == *$'\n'2?? ]] || printf 'the key can store files, but not delete them'
        return 0
    fi
    code=$(sed -n 's/.*<Code>\([^<]*\)<.*/\1/p' <<< "$answer" | head -n 1)
    case "$code" in
        NoSuchBucket) printf 'there is no bucket named %s' "$S3_BUCKET" ;;
        InvalidAccessKeyId|SignatureDoesNotMatch) printf 'the storage refused the access key or secret key' ;;
        AccessDenied) printf 'the storage refused the keys, or they may not write to this bucket' ;;
        AuthorizationHeaderMalformed) printf 'the region %s is wrong' "$S3_REGION" ;;
        *) printf 'the storage answered with HTTP %s %s' "${answer##*$'\n'}" "$code" ;;
    esac
}

prompt_backup_storage() {
    local answer default=1 problem
    if ! { $ASKED_INTERACTIVELY && has_terminal; }; then
        if [[ $BACKUP_STORAGE != "s3" ]]; then
            [[ -z $S3_REGION$S3_BUCKET$S3_ACCESS_KEY ]] || die "the --s3 options also need --s3-endpoint"
            return 0
        fi
        [[ -n $S3_BUCKET && -n $S3_ACCESS_KEY ]] || die "--s3-endpoint also needs --s3-bucket and --s3-access-key"
        ! has_terminal || ask_s3_secret_key
        [[ -n $S3_SECRET_KEY ]] || die "set CALAGOPUS_S3_SECRET_KEY for the S3 storage"
        valid_s3_key "$S3_SECRET_KEY" || die "CALAGOPUS_S3_SECRET_KEY is not a valid secret key"
        S3_REGION=${S3_REGION:-$(default_s3_region "$S3_ENDPOINT")}
        command -v curl >/dev/null || return 0
        problem=$(s3_problem)
        [[ -z $problem ]] || warn "The backup storage may not work: $problem"
        return 0
    fi
    while true; do
        if [[ -z $BACKUP_STORAGE ]]; then
            [[ ${PREVIOUS[backup_storage]:-} != "s3" ]] || default=2
            printf 'Where should backups of game servers be stored?\n  1) On this server\n  2) S3 storage (AWS, Cloudflare R2, Backblaze B2...)\n'
            while true; do
                read_terminal -r -p "Selection [$default]: " answer
                answer=$(clean_input "$answer")
                answer=${answer%[.)]}
                case "${answer:-$default}" in
                    1) BACKUP_STORAGE="local"; break ;;
                    2) BACKUP_STORAGE="s3"; break ;;
                    *) warn "Choose 1 or 2." ;;
                esac
            done
        fi
        [[ $BACKUP_STORAGE == "s3" ]] || return 0
        while [[ -z $S3_ENDPOINT ]]; do
            read_terminal -r -p "S3 endpoint, e.g., https://s3.eu-central-1.amazonaws.com${PREVIOUS[s3_endpoint]:+ [${PREVIOUS[s3_endpoint]}]}: " answer
            S3_ENDPOINT=$(normalize_s3_endpoint "${answer:-${PREVIOUS[s3_endpoint]:-}}")
            valid_panel_url "$S3_ENDPOINT" && break
            warn "Enter the address your storage provider shows as the S3 endpoint, without the bucket or a path."
            S3_ENDPOINT=""
        done
        ask_s3 S3_REGION "Region" valid_s3_region "$([[ $S3_ENDPOINT == "${PREVIOUS[s3_endpoint]:-}" ]] \
            && printf '%s' "${PREVIOUS[s3_region]:-}" || default_s3_region "$S3_ENDPOINT")"
        ask_s3 S3_BUCKET "Bucket" valid_s3_bucket "${PREVIOUS[s3_bucket]:-}"
        ask_s3 S3_ACCESS_KEY "Access key" valid_s3_key "${PREVIOUS[s3_access_key]:-}"
        ask_s3_secret_key
        command -v curl >/dev/null || return 0
        info "Checking the backup storage"
        problem=$(s3_problem)
        if [[ -z $problem ]]; then
            success "The backup storage works"
            return 0
        fi
        warn "The backup storage may not work: $problem"
        confirm_default_yes "Change the backup storage?" || return 0
        remember_backup_storage
    done
}

# ask_s3 VARIABLE NAME CHECK DEFAULT
ask_s3() {
    local answer=${!1}
    while [[ -z $answer ]]; do
        read_terminal -r -p "$2${4:+ [$4]}: " answer
        answer=$(clean_input "$answer")
        answer=${answer:-$4}
        "$3" "$answer" && break
        warn "That is not valid; copy it from your storage provider."
        answer=""
    done
    printf -v "$1" '%s' "$answer"
}

ask_s3_secret_key() {
    while [[ -z $S3_SECRET_KEY ]]; do
        read_password_masked "Secret key${PREVIOUS[s3_secret_key]:+ (press Enter to keep the current one)}: " S3_SECRET_KEY
        S3_SECRET_KEY=$(clean_input "$S3_SECRET_KEY")
        S3_SECRET_KEY=${S3_SECRET_KEY:-${PREVIOUS[s3_secret_key]:-}}
        valid_s3_key "$S3_SECRET_KEY" && break
        warn "That is not valid; copy it from your storage provider."
        S3_SECRET_KEY=""
    done
}

# Keep the backup storage answers as defaults and ask again.
remember_backup_storage() {
    if [[ -n $BACKUP_STORAGE ]]; then PREVIOUS[backup_storage]=$BACKUP_STORAGE; fi
    if [[ $BACKUP_STORAGE == "s3" ]]; then
        PREVIOUS[s3_endpoint]=$S3_ENDPOINT
        PREVIOUS[s3_region]=$S3_REGION
        PREVIOUS[s3_bucket]=$S3_BUCKET
        PREVIOUS[s3_access_key]=$S3_ACCESS_KEY
        PREVIOUS[s3_secret_key]=$S3_SECRET_KEY
    fi
    BACKUP_STORAGE="" S3_ENDPOINT="" S3_REGION="" S3_BUCKET="" S3_ACCESS_KEY="" S3_SECRET_KEY=""
}

default_smtp_security() {
    [[ $1 == 465 ]] && printf 'tls' || printf 'starttls'
}

# The username if it is an email address, otherwise noreply@ the Panel's domain.
default_smtp_from() {
    if valid_admin_email "$SMTP_USERNAME" && [[ $SMTP_USERNAME == *@*.* ]]; then
        printf '%s' "$SMTP_USERNAME"
    elif [[ -n $DOMAIN ]]; then
        printf 'noreply@%s' "$DOMAIN"
    else
        printf '%s' "$ADMIN_EMAIL"
    fi
}

# Try to log in to the mail server and print the problem, if any.
smtp_problem() {
    local scheme="smtp" status=0 login="" errors
    local -a options=(-sS -o /dev/null --connect-timeout 10 --max-time 20)
    [[ $SMTP_SECURITY != "tls" ]] || scheme="smtps"
    [[ $SMTP_SECURITY != "starttls" ]] || options+=(--ssl-reqd)
    if [[ -n $SMTP_USERNAME ]]; then
        login="${SMTP_USERNAME}:${SMTP_PASSWORD}"
        login=${login//\\/\\\\}
        login=${login//\"/\\\"}
    fi
    errors=$(curl "${options[@]}" --config <([[ -z $login ]] || printf 'user = "%s"\n' "$login") \
        "${scheme}://${SMTP_HOST}:${SMTP_PORT}" 2>&1) || status=$?
    # After logging in, curl sends HELP, which some servers refuse.
    [[ $errors != *"Command failed: 5"* ]] || status=0
    case "$status" in
        6) printf 'could not find %s' "$SMTP_HOST" ;;
        7) printf 'could not connect to %s on port %s' "$SMTP_HOST" "$SMTP_PORT" ;;
        28) printf 'no answer from %s on port %s; check the port and encryption, or your hosting provider may block mail' "$SMTP_HOST" "$SMTP_PORT" ;;
        35|64) printf 'the encryption does not match port %s' "$SMTP_PORT" ;;
        60) printf 'the certificate of %s is not valid' "$SMTP_HOST" ;;
        67) printf 'the mail server refused the username or password' ;;
        0) ;;
        *) printf '%s did not answer like a mail server (%s)' "$SMTP_HOST" "${errors:0:200}" ;;
    esac
}

# Fill in the mail settings that were not given.
finish_smtp_settings() {
    SMTP_PORT=${SMTP_PORT:-587}
    SMTP_SECURITY=${SMTP_SECURITY:-$(default_smtp_security "$SMTP_PORT")}
    SMTP_FROM=${SMTP_FROM:-$(default_smtp_from)}
}

prompt_mail() {
    local answer default problem
    if ! { $ASKED_INTERACTIVELY && has_terminal; }; then
        if [[ -z $SMTP_HOST || $SMTP_HOST == "none" ]]; then
            [[ -z $SMTP_PORT$SMTP_SECURITY$SMTP_USERNAME$SMTP_FROM ]] || die "the --smtp options also need --smtp-host"
            return 0
        fi
        [[ -z $SMTP_USERNAME ]] || ! has_terminal || ask_smtp_password
        [[ -z $SMTP_USERNAME || -n $SMTP_PASSWORD ]] || die "set CALAGOPUS_SMTP_PASSWORD for the mail server"
        finish_smtp_settings
        command -v curl >/dev/null || return 0
        problem=$(smtp_problem)
        [[ -z $problem ]] || warn "Mail may not work: $problem"
        return 0
    fi
    while true; do
        default=${PREVIOUS[smtp_host]:--}
        while [[ -z $SMTP_HOST ]]; do
            read_terminal -r -p "Mail server (SMTP) for the Panel's emails, e.g., smtp.example.com (- for none) [$default]: " SMTP_HOST
            answer=${SMTP_HOST:-$default}
            SMTP_HOST=$(normalize_smtp_host "$answer")
            if valid_smtp_host "$SMTP_HOST"; then
                SMTP_PORT=${SMTP_PORT:-$(smtp_host_port "$answer")}
                break
            fi
            warn "Enter the address of a mail server, or - for none."
            SMTP_HOST=""
        done
        [[ $SMTP_HOST != "none" ]] || return 0
        default=${PREVIOUS[smtp_port]:-587}
        while [[ -z $SMTP_PORT ]]; do
            read_terminal -r -p "Port of the mail server [$default]: " SMTP_PORT
            SMTP_PORT=$(clean_input "$SMTP_PORT")
            SMTP_PORT=${SMTP_PORT:-$default}
            valid_port "$SMTP_PORT" && break
            warn "Enter a number from 1 to 65535."
            SMTP_PORT=""
        done
        if [[ -z $SMTP_SECURITY ]]; then
            default=$(default_smtp_security "$SMTP_PORT")
            [[ $SMTP_PORT != "${PREVIOUS[smtp_port]:-}" ]] || default=${PREVIOUS[smtp_security]:-$default}
            printf 'Encryption:\n  1) STARTTLS (usual for port 587)\n  2) TLS (usual for port 465)\n  3) None\n'
            case "$default" in starttls) default=1 ;; tls) default=2 ;; none) default=3 ;; esac
            while true; do
                read_terminal -r -p "Selection [$default]: " answer
                answer=$(clean_input "$answer")
                SMTP_SECURITY=$(normalize_smtp_security "${answer:-$default}")
                valid_smtp_security "$SMTP_SECURITY" && break
                warn "Choose 1, 2 or 3."
            done
        fi
        if [[ -z $SMTP_USERNAME ]]; then
            default=${PREVIOUS[smtp_username]:--}
            while true; do
                read_terminal -r -p "Username for the mail server (- for none) [$default]: " answer
                SMTP_USERNAME=$(clean_input "$answer")
                SMTP_USERNAME=${SMTP_USERNAME:-$default}
                valid_smtp_username "$SMTP_USERNAME" && break
                warn "The username must contain 1-255 characters."
            done
            [[ $SMTP_USERNAME != "-" ]] || SMTP_USERNAME=""
        fi
        if [[ -n $SMTP_USERNAME ]]; then ask_smtp_password; fi
        default=${PREVIOUS[smtp_from]:-$(default_smtp_from)}
        while [[ -z $SMTP_FROM ]]; do
            read_terminal -r -p "Address the emails come from [$default]: " SMTP_FROM
            SMTP_FROM=$(normalize_admin_email "${SMTP_FROM:-$default}")
            valid_admin_email "$SMTP_FROM" && break
            warn "Enter a valid email address, e.g., noreply@example.com."
            SMTP_FROM=""
        done
        # It is tested again after the installation.
        command -v curl >/dev/null || return 0
        info "Checking the mail server"
        problem=$(smtp_problem)
        if [[ -z $problem ]]; then
            success "The mail server answered"
            return 0
        fi
        warn "Mail may not work: $problem"
        confirm_default_yes "Change the mail settings?" || return 0
        remember_smtp
    done
}

ask_smtp_password() {
    while [[ -z $SMTP_PASSWORD ]]; do
        read_password_masked "Password for the mail server${PREVIOUS[smtp_password]:+ (press Enter to keep the current one)}: " SMTP_PASSWORD
        SMTP_PASSWORD=${SMTP_PASSWORD:-${PREVIOUS[smtp_password]:-}}
        [[ -n $SMTP_PASSWORD ]] || warn "Enter the password."
    done
}

# Keep the mail answers as defaults and ask again.
remember_smtp() {
    if [[ $SMTP_HOST == "none" ]]; then
        PREVIOUS[smtp_host]="-"
    elif [[ -n $SMTP_HOST ]]; then
        PREVIOUS[smtp_host]=$SMTP_HOST
        PREVIOUS[smtp_port]=$SMTP_PORT
        PREVIOUS[smtp_security]=$SMTP_SECURITY
        PREVIOUS[smtp_username]=${SMTP_USERNAME:--}
        PREVIOUS[smtp_password]=$SMTP_PASSWORD
        PREVIOUS[smtp_from]=$SMTP_FROM
    fi
    SMTP_HOST="" SMTP_PORT="" SMTP_SECURITY="" SMTP_USERNAME="" SMTP_PASSWORD="" SMTP_FROM=""
}

prompt_two_factor() {
    $ASKED_INTERACTIVELY && has_terminal && [[ -z $REQUIRE_2FA ]] || return 0
    if confirm_default "Must administrators use two-factor authentication? You set it up at your first login" "${PREVIOUS[require_2fa]:-yes}"; then
        REQUIRE_2FA="yes"
    else
        REQUIRE_2FA="no"
    fi
}

prompt_backup_schedule() {
    local answer default
    local -a schedules=("" 1h 6h 12h daily weekly monthly off)
    if ! { $ASKED_INTERACTIVELY && has_terminal; }; then
        [[ -z $BACKUP_KEEP || -n $BACKUP_SCHEDULE ]] || die "--backup-keep also needs --backup-every"
        [[ -z $BACKUP_SCHEDULE ]] || BACKUP_KEEP=${BACKUP_KEEP:-7}
        return 0
    fi
    if [[ -z $BACKUP_SCHEDULE ]]; then
        default=4
        for answer in "${!schedules[@]}"; do
            [[ -z ${PREVIOUS[backup_schedule]:-} || ${schedules[answer]} != "${PREVIOUS[backup_schedule]}" ]] || default=$answer
        done
        # A typed time, such as 8h, has no number in the list.
        if [[ -n ${PREVIOUS[backup_schedule]:-} && ${schedules[default]} != "${PREVIOUS[backup_schedule]}" ]]; then
            default=${PREVIOUS[backup_schedule]}
        fi
        cat <<'EOF'
How often should the Panel be backed up?
  1) Every hour      2) Every 6 hours   3) Every 12 hours
  4) Every day       5) Every week      6) Every month
  7) Never
You can also type 2h, 3h, 4h or 8h.
EOF
        while true; do
            read_terminal -r -p "Selection [$default]: " answer
            answer=$(clean_input "$answer")
            answer=${answer%[.)]}
            answer=${answer:-$default}
            [[ ! $answer =~ ^[1-7]$ ]] || answer=${schedules[answer]}
            BACKUP_SCHEDULE=$(normalize_backup_schedule "$answer")
            valid_backup_schedule "$BACKUP_SCHEDULE" && break
            warn "Choose a number from the list, or type 2h, 3h, 4h or 8h."
        done
    fi
    if [[ $BACKUP_SCHEDULE == "off" ]]; then
        BACKUP_KEEP=""
        return 0
    fi
    default=${PREVIOUS[backup_keep]:-7}
    while [[ -z $BACKUP_KEEP ]]; do
        read_terminal -r -p "How many of these backups to keep, before the oldest is deleted [$default]: " answer
        answer=$(clean_input "$answer")
        BACKUP_KEEP=${answer:-$default}
        valid_backup_keep "$BACKUP_KEEP" && break
        warn "Enter a number from 1 to 1000."
        BACKUP_KEEP=""
    done
}

# The Panel's request for creating the game ports.
game_ports_json() {
    jq -n --arg ports "$GAME_PORTS" --arg address "${GAME_ADDRESS:-$PUBLIC_IP}" \
        '{ip: "0.0.0.0", ip_alias: $address,
          ports: ($ports | split(",") | map(split("-") | map(tonumber) | range(.[0]; .[-1] + 1)) | unique)}'
}

report_game_ports() {
    success "Game servers can use the ports $GAME_PORTS on ${GAME_ADDRESS:-$PUBLIC_IP}"
    info "If your hosting provider has a firewall, open these ports there too"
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
            printf 'EGG_REPOS=%q\n' "$EGG_REPOS"
            printf 'EGGS=%q\n' "$EGGS"
            if [[ $DATABASE_HOST == "yes" ]]; then
                printf 'DATABASE_HOST=yes\n'
                printf 'DATABASE_ACCESS=%q\n' "${DATABASE_ACCESS:-public}"
            fi
            if has_test_server; then
                printf 'TEST_SERVER=%q\n' "$TEST_SERVER"
                printf 'SERVER_NAME=%q\n' "$SERVER_NAME"
                printf 'SERVER_CPU=%q\n' "$SERVER_CPU"
                printf 'SERVER_MEMORY=%q\n' "$SERVER_MEMORY"
                printf 'SERVER_DISK=%q\n' "$SERVER_DISK"
            fi
            printf 'REQUIRE_2FA=%q\n' "$REQUIRE_2FA"
            printf 'BACKUP_SCHEDULE=%q\n' "$BACKUP_SCHEDULE"
            printf 'BACKUP_KEEP=%q\n' "$BACKUP_KEEP"
            if [[ -n $SMTP_HOST && $SMTP_HOST != "none" ]]; then
                printf 'SMTP_HOST=%q\n' "$SMTP_HOST"
                printf 'SMTP_PORT=%q\n' "$SMTP_PORT"
                printf 'SMTP_SECURITY=%q\n' "$SMTP_SECURITY"
                printf 'SMTP_USERNAME=%q\n' "$SMTP_USERNAME"
                printf 'SMTP_FROM=%q\n' "$SMTP_FROM"
            fi
        elif [[ -n $PANEL_URL ]]; then
            printf 'PANEL_URL=%q\n' "$PANEL_URL"
            printf 'NODE_NAME=%q\n' "$NODE_NAME"
            printf 'NODE_LOCATION=%q\n' "$NODE_LOCATION"
        fi
        if [[ $DEPLOYMENT_MODE != "panel" ]]; then
            printf 'SFTP_PORT=%q\n' "${SFTP_PORT:-2022}"
        fi
        if [[ -n $MEMORY_PERCENT || -n $DISK_PERCENT ]]; then
            printf 'MEMORY_PERCENT=%q\n' "$MEMORY_PERCENT"
            printf 'DISK_PERCENT=%q\n' "$DISK_PERCENT"
        fi
        if [[ $BACKUP_STORAGE == "s3" ]]; then
            printf 'BACKUP_STORAGE=s3\n'
            printf 'S3_ENDPOINT=%q\n' "$S3_ENDPOINT"
            printf 'S3_REGION=%q\n' "$S3_REGION"
            printf 'S3_BUCKET=%q\n' "$S3_BUCKET"
            printf 'S3_ACCESS_KEY=%q\n' "$S3_ACCESS_KEY"
        fi
        if [[ -n $GAME_PORTS ]]; then
            printf 'GAME_PORTS=%q\n' "$GAME_PORTS"
            printf 'GAME_ADDRESS=%q\n' "$GAME_ADDRESS"
        fi
    } > "$CONFIG_FILE"
    chmod 600 "$CONFIG_FILE"
}

# Change one saved setting.
save_setting() {
    sed -i "/^$1=/d" "$CONFIG_FILE"
    printf '%s=%q\n' "$1" "$2" >> "$CONFIG_FILE"
}

load_config() {
    [[ -f $CONFIG_FILE ]] || die "installer configuration is missing; run the initial install first"
    # Node options given now replace the saved ones.
    local new_panel_url=$PANEL_URL new_node_name=$NODE_NAME new_node_location=$NODE_LOCATION
    local new_memory_percent=$MEMORY_PERCENT new_disk_percent=$DISK_PERCENT
    local new_game_ports=$GAME_PORTS new_game_address=$GAME_ADDRESS
    local new_egg_repos=$EGG_REPOS new_eggs=$EGGS new_sftp_port=$SFTP_PORT new_require_2fa=$REQUIRE_2FA
    local new_smtp_host=$SMTP_HOST new_smtp_port=$SMTP_PORT new_smtp_security=$SMTP_SECURITY
    local new_smtp_username=$SMTP_USERNAME new_smtp_from=$SMTP_FROM
    local new_backup_storage=$BACKUP_STORAGE new_s3_endpoint=$S3_ENDPOINT new_s3_region=$S3_REGION
    local new_s3_bucket=$S3_BUCKET new_s3_access_key=$S3_ACCESS_KEY
    local new_backup_schedule=$BACKUP_SCHEDULE new_backup_keep=$BACKUP_KEEP
    [[ -z $DATABASE_HOST$TEST_SERVER$SERVER_NAME$SERVER_CPU$SERVER_MEMORY$SERVER_DISK ]] \
        || die "--database-host, --private-database, --test-server and the --server options apply only to new installations"
    # These can be missing from the file.
    SFTP_PORT="" REQUIRE_2FA="" BACKUP_SCHEDULE="" BACKUP_KEEP="" SMTP_HOST="" SMTP_PORT="" SMTP_SECURITY="" SMTP_USERNAME="" SMTP_FROM=""
    BACKUP_STORAGE="" S3_ENDPOINT="" S3_REGION="" S3_BUCKET="" S3_ACCESS_KEY=""
    # Values are validated before this root-only file is written.
    # shellcheck disable=SC1090
    source "$CONFIG_FILE"
    PANEL_URL=${new_panel_url:-$PANEL_URL}
    NODE_NAME=${new_node_name:-$NODE_NAME}
    NODE_LOCATION=${new_node_location:-$NODE_LOCATION}
    MEMORY_PERCENT=${new_memory_percent:-$MEMORY_PERCENT}
    DISK_PERCENT=${new_disk_percent:-$DISK_PERCENT}
    GAME_PORTS=${new_game_ports:-$GAME_PORTS}
    GAME_ADDRESS=${new_game_address:-$GAME_ADDRESS}
    EGG_REPOS=${new_egg_repos:-$EGG_REPOS}
    EGGS=${new_eggs:-$EGGS}
    BACKUP_SCHEDULE=${new_backup_schedule:-$BACKUP_SCHEDULE}
    BACKUP_KEEP=${new_backup_keep:-${BACKUP_KEEP:-7}}
    if [[ $(cat "$STATE_FILE" 2>/dev/null || true) == @(admin-created|published) ]]; then
        [[ -z $new_require_2fa$new_smtp_host$new_smtp_port$new_smtp_security$new_smtp_username$new_smtp_from ]] \
            || warn "The Panel is already set up; change mail and two-factor authentication there under Admin > Settings"
    else
        # A new port may need another encryption.
        [[ -z $new_smtp_port ]] || SMTP_SECURITY=""
        REQUIRE_2FA=${new_require_2fa:-$REQUIRE_2FA}
        SMTP_HOST=${new_smtp_host:-$SMTP_HOST}
        SMTP_PORT=${new_smtp_port:-$SMTP_PORT}
        SMTP_SECURITY=${new_smtp_security:-$SMTP_SECURITY}
        SMTP_USERNAME=${new_smtp_username:-$SMTP_USERNAME}
        SMTP_FROM=${new_smtp_from:-$SMTP_FROM}
    fi
    DEPLOYMENT_MODE=${DEPLOYMENT_MODE:-aio}
    if [[ -n $new_backup_schedule$new_backup_keep ]]; then
        [[ $DEPLOYMENT_MODE != "wings" ]] || die "--backup-every and --backup-keep apply only to Panel and AIO installations"
        [[ -z $new_backup_keep || $BACKUP_SCHEDULE != @(|off) ]] || die "--backup-keep also needs --backup-every"
    fi
    if [[ -z $new_backup_storage$new_s3_region$new_s3_bucket$new_s3_access_key ]]; then
        :
    elif [[ $DEPLOYMENT_MODE != "wings" && $(cat "$STATE_FILE" 2>/dev/null || true) == @(admin-created|published) ]]; then
        warn "The Panel is already set up; change the backup storage there under Admin > Backup Configurations"
    else
        # The saved region belongs to the saved endpoint.
        [[ -z $new_s3_endpoint || $new_s3_endpoint == "$S3_ENDPOINT" ]] || S3_REGION=""
        BACKUP_STORAGE=${new_backup_storage:-$BACKUP_STORAGE}
        S3_ENDPOINT=${new_s3_endpoint:-$S3_ENDPOINT}
        S3_REGION=${new_s3_region:-$S3_REGION}
        S3_BUCKET=${new_s3_bucket:-$S3_BUCKET}
        S3_ACCESS_KEY=${new_s3_access_key:-$S3_ACCESS_KEY}
        [[ $BACKUP_STORAGE == "s3" && -n $S3_BUCKET && -n $S3_ACCESS_KEY ]] \
            || die "S3 storage needs --s3-endpoint, --s3-bucket and --s3-access-key"
        S3_REGION=${S3_REGION:-$(default_s3_region "$S3_ENDPOINT")}
    fi
    IMAGE_VARIANT=${IMAGE_VARIANT:-basic}
    if [[ $DEPLOYMENT_MODE == "wings" && -z $WINGS_ACCESS_MODE ]]; then
        WINGS_ACCESS_MODE="proxy"
    fi
    if [[ $DEPLOYMENT_MODE != "wings" ]]; then
        ADMIN_NAMES_COLLECTED=true
        check_egg_options
    fi
    set_install_paths
    if [[ -n $new_sftp_port && $new_sftp_port != "${SFTP_PORT:-2022}" ]]; then
        [[ ! -f "${INSTALL_DIR}/compose.yml" ]] || die "--sftp-port applies only to new installations"
        SFTP_PORT=$new_sftp_port
    fi
    [[ -z $GAME_PORTS ]] || valid_game_ports "$GAME_PORTS" || die "--game-ports must be $(game_ports_rule)"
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
    install_disk_mb=$(df -Pk -- "$install_storage_path" | awk 'NR == 2 {print int($4 / 1024)}' || true)
    docker_disk_mb=$(df -Pk -- "$docker_storage_path" | awk 'NR == 2 {print int($4 / 1024)}' || true)
    [[ $install_disk_mb =~ ^[0-9]+$ && $docker_disk_mb =~ ^[0-9]+$ ]] \
        || die "could not determine available disk space"
    disk_mb=$install_disk_mb
    ((docker_disk_mb < disk_mb)) && disk_mb=$docker_disk_mb
    # Thresholds follow the official requirements: https://calagopus.com/docs/panel/overview#minimum-requirements
    ((disk_mb >= 1024)) || die "Calagopus needs at least 1 GiB of free disk space; only ${disk_mb} MiB is available."
    ((memory_mb >= 1024)) || warn "Only ${memory_mb} MiB RAM detected. Calagopus recommends at least 1 GiB."
    if [[ $IMAGE_VARIANT == "heavy" ]]; then
        ((memory_mb >= 2048)) \
            || warn "At least 2 GiB of RAM is recommended for the Heavy image; only ${memory_mb} MiB detected."
        ((disk_mb >= 10240)) \
            || warn "At least 10 GiB of free disk space is recommended for the Heavy image; only $((disk_mb / 1024)) GiB is available. Extension builds may fail without more space."
    fi
}

total_swap_mib() { awk '/^SwapTotal:/ {print int($2 / 1024)}' /proc/meminfo; }

# Is the swap already this many GiB? Linux uses the first 4 KiB of a swap file, so 2 GiB shows as 2047 MiB.
swap_is() {
    local difference=$(($(total_swap_mib) - $1 * 1024))
    ((difference == 0 || ($1 > 0 && difference == -1)))
}

mib_as_gib() { awk -v mib="$1" 'BEGIN {printf "%.1f", mib / 1024}'; }

# Leave at least 3 GiB of disk space for Calagopus.
swap_fits() {
    (($(df -Pk / | awk 'NR == 2 {print int($4 / 1048576)}') >= $1 + 3))
}

ask_swap_size() {
    local default=${PREVIOUS[swap_size]:-2}
    [[ $default != 0 ]] || default=2
    while true; do
        read_terminal -r -p "Swap size in GiB [$default]: " SWAP_SIZE
        SWAP_SIZE=$(normalize_swap_size "${SWAP_SIZE:-$default}")
        if ! valid_swap_size "$SWAP_SIZE" || [[ $SWAP_SIZE == 0 ]]; then
            warn "Enter a number from 1 to 64."
        elif ! swap_fits "$SWAP_SIZE"; then
            warn "There is not enough free disk space for that; choose a smaller size."
        else
            return 0
        fi
    done
}

# An empty SWAP_SIZE changes nothing.
prompt_swap() {
    local answer default low_memory=false
    if [[ -n $SWAP_SIZE ]]; then
        [[ $SWAP_SIZE == 0 ]] || swap_is "$SWAP_SIZE" || swap_fits "$SWAP_SIZE" \
            || die "not enough free disk space for $SWAP_SIZE GiB of swap"
        return 0
    fi
    (($(total_memory_mib) >= 2048)) || low_memory=true
    if (($(total_swap_mib) > 0)); then
        $ASKED_INTERACTIVELY && has_terminal || return 0
        case "${PREVIOUS[swap_size]:-}" in
            "") default=1 ;;
            0) default=3 ;;
            *) default=2 ;;
        esac
        printf 'This server already has %s GiB of swap.\n' "$(mib_as_gib "$(total_swap_mib)")"
        printf '  1) Keep it\n  2) Change its size\n  3) Turn it off%s\n' "$($low_memory && printf ' (not recommended with this little memory)')"
        while true; do
            read_terminal -r -p "Selection [$default]: " answer
            answer=$(clean_input "$answer")
            answer=${answer%[.)]}
            case "${answer:-$default}" in
                1) return 0 ;;
                2) ask_swap_size; return 0 ;;
                3) SWAP_SIZE=0; return 0 ;;
                *) warn "Choose 1, 2 or 3." ;;
            esac
        done
    fi

    default="no"
    if $low_memory; then
        default="yes"
        warn "This server has little memory and no swap, so it may stop responding if memory runs out"
    fi
    if ! { $ASKED_INTERACTIVELY && has_terminal; }; then
        if $low_memory; then info "Add --swap-size 2 to create 2 GiB of swap"; fi
        return 0
    fi
    case "${PREVIOUS[swap_size]:-}" in
        "") ;;
        0) default="no" ;;
        *) default="yes" ;;
    esac
    if confirm_default "Create a swap file?" "$default"; then
        ask_swap_size
    else
        SWAP_SIZE=0
    fi
}

# Create the chosen swap remove any old swap after the new one works.
# The installation continues if this fails.
set_up_swap() {
    local file="/swapfile" number=2 old used available
    local -a old_swaps=()
    [[ -n $SWAP_SIZE ]] && ! swap_is "$SWAP_SIZE" || return 0
    mapfile -t old_swaps < <(awk 'NR > 1 {print $1}' /proc/swaps)
    if [[ $SWAP_SIZE != 0 ]]; then
        while [[ -e $file ]]; do file="/swapfile$number" number=$((number + 1)); done
        info "Creating a $SWAP_SIZE GiB swap file"
        if ! { (umask 077 && fallocate -l "${SWAP_SIZE}G" "$file") && mkswap "$file" >/dev/null && swapon "$file"; }; then
            rm -f "$file"
            warn "Could not create swap on this server; continuing without changing it"
            return 0
        fi
    else
        ((${#old_swaps[@]} > 0)) || return 0
        info "Turning swap off"
        read -r used available < <(awk '/^(SwapTotal|SwapFree|MemAvailable):/ {v[$1] = $2} END {print v["SwapTotal:"] - v["SwapFree:"], v["MemAvailable:"]}' /proc/meminfo)
        if ((available < used + 262144)); then
            warn "The swap is in use and there is not enough free memory to turn it off; leaving it on"
            return 0
        fi
    fi
    for old in "${old_swaps[@]}"; do
        if ! swapoff "$old"; then
            warn "Could not turn off the old swap $old"
            continue
        fi
        if [[ $old == /dev/zram* ]] || { [[ -f $old ]] && ! grep -Eq "^${old}[[:space:]]" /etc/fstab; }; then
            warn "$old was set up by another program and may come back after a restart"
        fi
        # Only swap files deleted
        [[ ! -f $old ]] || rm -f "$old"
    done
    if ((${#old_swaps[@]} > 0)); then
        cp -p /etc/fstab /etc/fstab.calagopus-backup
        sed -i -E 's/^([^#[:space:]]+[[:space:]]+[^[:space:]]+[[:space:]]+swap[[:space:]])/#\1/' /etc/fstab
    fi
    if [[ $SWAP_SIZE != 0 ]]; then
        # Turn it on after every restart.
        printf '\n%s none swap sw 0 0\n' "$file" >> /etc/fstab
        success "Swap is on: $(mib_as_gib "$(total_swap_mib)") GiB"
    else
        success "Swap is off"
    fi
}

check_install_target() {
    if [[ -e $INSTALL_DIR && ! -d $INSTALL_DIR ]]; then
        die "$INSTALL_DIR exists and is not a directory"
    fi
    if [[ -d $INSTALL_DIR ]] && find "$INSTALL_DIR" -mindepth 1 -maxdepth 1 -print -quit | grep -q .; then
        die "$INSTALL_DIR is not empty; refusing to overwrite an existing or partial installation"
    fi
    [[ $DEPLOYMENT_MODE != "wings" ]] || check_test_server_options
    if [[ $DATABASE_HOST == "yes" ]]; then
        [[ $DEPLOYMENT_MODE == "aio" ]] || die "--database-host applies only to All-in-One"
        [[ ! -e $DATABASE_INSTALL_DIR ]] || die "$DATABASE_INSTALL_DIR already exists; move it away, or install without a database"
    fi
}

# Host ports this installation binds, publicly or on localhost.
required_ports() {
    if [[ $DEPLOYMENT_MODE == "wings" ]]; then
        if [[ $WINGS_ACCESS_MODE == "caddy" ]]; then
            printf '%s\n' 80 443 8080 "${SFTP_PORT:-2022}"
        else
            printf '%s\n' 8080 "${SFTP_PORT:-2022}"
        fi
    elif [[ $ACCESS_MODE == "domain" ]]; then
        printf '%s\n' 80 443 8000
    else
        printf '%s\n' 8000
    fi
    # All-in-One includes Wings, which also needs the SFTP port.
    if [[ $DEPLOYMENT_MODE == "aio" ]]; then
        printf '%s\n' "${SFTP_PORT:-2022}"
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
    local mode_name address limits=""
    if [[ $DEPLOYMENT_MODE == "aio" || -n $PANEL_URL ]]; then
        if [[ -n $NODE_NAME && -n $NODE_LOCATION ]]; then
            limits=$'\n'"  Node:         ${NODE_NAME} in ${NODE_LOCATION}"
        fi
        limits+=$'\n'"  Node limits:  ${MEMORY_PERCENT:-90}% memory, ${DISK_PERCENT:-90}% disk"
        if [[ -n $GAME_PORTS && $GAME_PORTS != "none" ]]; then
            limits+=$'\n'"  Game ports:   ${GAME_PORTS} on ${GAME_ADDRESS:-$PUBLIC_IP}"
        fi
        if [[ $BACKUP_STORAGE == "s3" ]]; then
            limits+=$'\n'"  Game backups: ${S3_BUCKET} on ${S3_ENDPOINT#*://}"
        fi
    fi
    if [[ -n $EGG_REPOS && $EGG_REPOS != "none" ]]; then
        limits+=$'\n'"  Eggs:         ${EGG_REPOS//,/, } (install: ${EGGS:-none})"
    fi
    if [[ $DATABASE_HOST == "yes" ]]; then
        limits+=$'\n'"  Databases:    MariaDB, $([[ $DATABASE_ACCESS == "public" ]] && printf 'reachable from the internet' || printf 'only reachable from this server')"
    fi
    if has_test_server; then
        limits+=$'\n'"  Test server:  ${SERVER_NAME} (${TEST_SERVER}, $(cpu_text "$SERVER_CPU"), $(size_text "$SERVER_MEMORY") memory, $(size_text "$SERVER_DISK") disk)"
    fi
    if [[ $DEPLOYMENT_MODE != "panel" ]]; then
        limits+=$'\n'"  SFTP port:    ${SFTP_PORT:-2022}"
    fi
    if [[ $DEPLOYMENT_MODE != "wings" ]]; then
        if [[ -n $SMTP_HOST && $SMTP_HOST != "none" ]]; then
            limits+=$'\n'"  Mail:         ${SMTP_FROM} through ${SMTP_HOST}:${SMTP_PORT}"
        fi
        if [[ $REQUIRE_2FA == "yes" ]]; then
            limits+=$'\n'"  Admin 2FA:    required"
        fi
        if [[ $BACKUP_SCHEDULE != @(|off) ]]; then
            limits+=$'\n'"  Panel backup: $(backup_schedule_text "$BACKUP_SCHEDULE"), keeping the newest $BACKUP_KEEP"
        fi
    fi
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

    if [[ -n $SWAP_SIZE ]] && ! swap_is "$SWAP_SIZE"; then
        if [[ $SWAP_SIZE == 0 ]]; then
            limits+=$'\n'"  Swap:         turn off"
        elif (($(total_swap_mib) > 0)); then
            limits+=$'\n'"  Swap:         ${SWAP_SIZE} GiB (instead of $(mib_as_gib "$(total_swap_mib)") GiB)"
        else
            limits+=$'\n'"  Swap:         ${SWAP_SIZE} GiB (new)"
        fi
    fi

    if [[ $DEPLOYMENT_MODE == "wings" ]]; then
        cat <<EOF

${BOLD}Review your choices:${RESET}
  Install:      ${mode_name}
  Address:      ${address}
  Server IPv4:  ${PUBLIC_IP}
  Pair with:    ${PANEL_URL:-nothing yet (pair it by hand later)}${limits}
  Install dir:  ${INSTALL_DIR}

EOF
    else
        cat <<EOF

${BOLD}Review your choices:${RESET}
  Install:      ${mode_name}
  Image:        ${IMAGE_VARIANT^}
  Address:      ${address}
  Server IPv4:  ${PUBLIC_IP}
  Admin:        ${ADMIN_USERNAME} <${ADMIN_EMAIL}>${limits}
  Install dir:  ${INSTALL_DIR}

EOF
    fi
    confirm_default_yes "Start the installation? (n to change your answers, Ctrl+C to quit)"
}

# Keep the current answers as defaults and ask every question again.
start_editing() {
    PREVIOUS[mode]=$DEPLOYMENT_MODE
    if [[ -n $GAME_PORTS ]]; then PREVIOUS[game_ports]=${GAME_PORTS/#none/-}; fi
    # The server's own IP may be detected differently next time.
    if [[ $GAME_ADDRESS == "$PUBLIC_IP" ]]; then unset 'PREVIOUS[game_address]'
    elif [[ -n $GAME_ADDRESS ]]; then PREVIOUS[game_address]=$GAME_ADDRESS; fi
    GAME_PORTS="" GAME_ADDRESS=""
    if [[ -n $EGG_REPOS ]]; then PREVIOUS[egg_repos]=${EGG_REPOS/#none/-}; fi
    if [[ $EGGS == "none" ]]; then PREVIOUS[eggs]="-"; elif [[ -n $EGGS ]]; then PREVIOUS[eggs]=$EGGS; fi
    EGG_REPOS="" EGGS=""
    if [[ -n $DATABASE_HOST ]]; then PREVIOUS[database_host]=$DATABASE_HOST; fi
    if [[ -n $DATABASE_ACCESS ]]; then PREVIOUS[database_access]=$DATABASE_ACCESS; fi
    if [[ -n $TEST_SERVER ]]; then PREVIOUS[test_server]=$TEST_SERVER; fi
    if [[ -n $SERVER_NAME ]]; then PREVIOUS[server_name]=$SERVER_NAME; fi
    if [[ -n $SERVER_CPU ]]; then PREVIOUS[server_cpu]=$SERVER_CPU; fi
    if [[ -n $SERVER_MEMORY ]]; then PREVIOUS[server_memory]=$SERVER_MEMORY; fi
    if [[ -n $SERVER_DISK ]]; then PREVIOUS[server_disk]=$SERVER_DISK; fi
    DATABASE_HOST="" DATABASE_ACCESS="" TEST_SERVER="" SERVER_NAME="" SERVER_CPU="" SERVER_MEMORY="" SERVER_DISK=""
    if [[ -n $SFTP_PORT ]]; then PREVIOUS[sftp_port]=$SFTP_PORT; fi
    if [[ -n $REQUIRE_2FA ]]; then PREVIOUS[require_2fa]=$REQUIRE_2FA; fi
    if [[ -n $BACKUP_SCHEDULE ]]; then PREVIOUS[backup_schedule]=$BACKUP_SCHEDULE; fi
    if [[ -n $BACKUP_KEEP ]]; then PREVIOUS[backup_keep]=$BACKUP_KEEP; fi
    SFTP_PORT="" REQUIRE_2FA="" BACKUP_SCHEDULE="" BACKUP_KEEP=""
    remember_smtp
    remember_backup_storage
    PREVIOUS[swap_size]=$SWAP_SIZE
    SWAP_SIZE=""
    # Answers that do not apply to the chosen mode are kept from earlier rounds.
    if [[ -n $DOMAIN ]]; then
        PREVIOUS[domain]=$DOMAIN
    fi
    if [[ $DEPLOYMENT_MODE == "wings" ]]; then
        PREVIOUS[wings_access]=$WINGS_ACCESS_MODE
        PREVIOUS[pair]="no"
        if [[ -n $PANEL_URL ]]; then
            PREVIOUS[pair]="yes"
            PREVIOUS[panel_url]=$PANEL_URL
        fi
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
    if $IP_DETECTED; then PUBLIC_IP="" IP_DETECTED=false; fi
    if $DNS_SKIP_TYPED; then SKIP_DNS_CHECK=false DNS_SKIP_TYPED=false; fi
    # These can be set without pairing being chosen.
    if [[ -n $PANEL_API_KEY ]]; then PREVIOUS[panel_api_key]=$PANEL_API_KEY; fi
    if [[ -n $NODE_NAME ]]; then PREVIOUS[node_name]=$NODE_NAME; fi
    if [[ -n $NODE_LOCATION ]]; then PREVIOUS[node_location]=$NODE_LOCATION; fi
    if [[ -n $MEMORY_PERCENT ]]; then PREVIOUS[memory_percent]=$MEMORY_PERCENT; fi
    if [[ -n $DISK_PERCENT ]]; then PREVIOUS[disk_percent]=$DISK_PERCENT; fi
    PANEL_URL="" PANEL_API_KEY="" NODE_NAME="" NODE_LOCATION="" MEMORY_PERCENT="" DISK_PERCENT=""
    EDITING=true
    printf '\n'
    info "Change any answer, or press Enter to keep the current one shown in [brackets]"
}

# Run apt-get, waiting if the system's own updates are using it.
apt_get() {
    local errors attempt=0
    errors=$(mktemp)
    until DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=0 "$@" 2>"$errors"; do
        # Give up after about 30 minutes.
        if ((attempt >= 360)) || ! grep -Eq '^E: (Could not get lock|Unable to acquire)' "$errors"; then
            cat "$errors" >&2
            rm -f "$errors"
            return 1
        fi
        ((attempt > 0)) || info "Waiting for the system's own updates to finish; this can take a while" >&2
        attempt=$((attempt + 1))
        sleep 5
    done
    cat "$errors" >&2
    rm -f "$errors"
}

# Make sure the clock is synchronized.
clock_is_synchronized() {
    [[ $(timedatectl show --property=NTPSynchronized --value 2>/dev/null || true) == "yes" ]]
}

ensure_system_clock() {
    command -v timedatectl >/dev/null && command -v systemctl >/dev/null || return 0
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
        chmod 644 /etc/apt/sources.list.d/docker.sources
        apt_get update
        apt_get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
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
    apt_get install -y docker.io ${compose_package:+"$compose_package"}
}

install_prerequisites() {
    local -a host_tools=(ca-certificates curl)
    if [[ $DEPLOYMENT_MODE != "wings" ]]; then
        host_tools+=(openssl jq)
    elif [[ -n $PANEL_URL ]]; then
        host_tools+=(jq)
    fi
    [[ $ACCESS_MODE == "domain" ]] && host_tools+=(dnsutils)

    ensure_system_clock
    info "Installing required host tools"
    apt_get update
    apt_get install -y "${host_tools[@]}"
    install_docker
}

# ------------------------------------------------------------------------------
# Compose stacks and health checks
# ------------------------------------------------------------------------------

# Wings keeps port 2022 inside the container.
set_sftp_port() {
    sed -i -E "s/^([[:space:]]*- )2022:2022([[:space:]]|\$)/\1${SFTP_PORT:-2022}:2022\2/" "$1"
}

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
    # The same images are on Docker Hub and ghcr.io.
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
    if [[ $DEPLOYMENT_MODE == "aio" ]]; then
        grep -Eq '^[[:space:]]*- 2022:2022([[:space:]]|$)' "$downloaded" || die "expected SFTP port mapping was not found"
        set_sftp_port "$downloaded"
    fi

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
    set_sftp_port "$downloaded"
    if [[ ${SFTP_PORT:-2022} != 2022 ]]; then
        # Pairing with the Panel's enroll command would change it inside too.
        sed -i '/WINGS_USERNAME:/a\      CALAGOPUS_SYSTEM_SFTP_BIND_PORT: "2022"' "$downloaded"
    fi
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
            # The 0 is needed during a rollback after Ctrl+C.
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

# Set the limits, SFTP address and ports for the All-in-One's game servers.
set_up_integrated_node() {
    local cookie_jar=$1 api="http://127.0.0.1:8000/api/admin/nodes" uuid memory disk
    memory=$(node_memory_mib)
    disk=$(node_disk_mib)
    uuid=$(curl -sS --max-time 15 -b "$cookie_jar" "$api" \
        | jq -r 'if .nodes.total == 1 then .nodes.data[0].uuid else empty end' || true)
    if [[ -n $uuid ]] && printf '{"memory": %s, "disk": %s, "sftp_host": "%s", "sftp_port": %s}' \
        "$memory" "$disk" "${GAME_ADDRESS:-$PUBLIC_IP}" "${SFTP_PORT:-2022}" \
        | curl -fsS --max-time 15 -o /dev/null -b "$cookie_jar" -X PATCH \
            -H 'Content-Type: application/json' --data-binary @- "${api}/${uuid}"; then
        success "Game servers can use $memory MiB memory and $disk MiB disk"
    else
        warn "Could not set the memory, disk, SFTP address and port; set them in the Panel under Admin > Nodes"
    fi
    if [[ $BACKUP_STORAGE == "s3" && -n $uuid ]]; then
        PANEL_URL="http://127.0.0.1:8000" PANEL_COOKIES=$cookie_jar set_up_backup_storage "$uuid"
    fi
    [[ -n $GAME_PORTS && $GAME_PORTS != "none" ]] || return 0
    if [[ -n $uuid ]] && game_ports_json | curl -fsS --max-time 30 -o /dev/null -b "$cookie_jar" \
        -H 'Content-Type: application/json' --data-binary @- "${api}/${uuid}/allocations"; then
        report_game_ports
    else
        warn "Could not create the game ports; create them in the Panel under Admin > Nodes > Allocations"
    fi
}

# The Panel's request for the mail settings.
mail_json() {
    local mode="start_tls" helo=""
    case "$SMTP_SECURITY" in
        tls) mode="implicit_tls" ;;
        none) mode="none" ;;
    esac
    [[ $ACCESS_MODE != "domain" ]] || helo=$DOMAIN
    printf '%s\0' "$SMTP_HOST" "$SMTP_PORT" "$SMTP_USERNAME" "$SMTP_PASSWORD" "$mode" "$helo" "$SMTP_FROM" \
        | jq -Rs '
            def optional: if . == "" then null else . end;
            split("\u0000") as $value |
            {mail_mode: {
                type: "smtp", host: $value[0], port: ($value[1] | tonumber),
                username: ($value[2] | optional), password: ($value[3] | optional),
                tls_mode: $value[4], skip_cert_validation: false, helo_domain: ($value[5] | optional),
                from_address: $value[6], from_name: "Calagopus"
            }}
        '
}

# settings_api COOKIE_JAR METHOD PATH: send the JSON from stdin, and print the Panel's error if it fails.
settings_api() {
    local output status
    output=$(curl -sS --max-time 25 -b "$1" -X "$2" -w '\n%{http_code}' -H 'Content-Type: application/json' \
        --data-binary @- "http://127.0.0.1:8000/api/admin$3" 2>&1 || true)
    status=${output##*$'\n'}
    [[ $status != "200" ]] || return 0
    output=${output%$'\n'*}
    jq -er '.errors | join(", ")' <<< "$output" 2>/dev/null || printf 'HTTP %s' "$status"
    return 1
}

# Save the mail settings and send a test email. The installation continues if this fails.
set_up_mail() {
    local cookie_jar=$1 problem
    [[ -n $SMTP_HOST && $SMTP_HOST != "none" ]] || return 0
    if [[ -n $SMTP_USERNAME && -z $SMTP_PASSWORD ]]; then
        warn "CALAGOPUS_SMTP_PASSWORD is not set, so mail was not set up; do it in the Panel under Admin > Settings > Mail"
        return 0
    fi
    info "Setting up mail and sending a test email to $ADMIN_EMAIL"
    if ! problem=$(mail_json | settings_api "$cookie_jar" PUT /settings); then
        warn "Could not save the mail settings: $problem"
    elif ! problem=$(jq -n --arg email "$ADMIN_EMAIL" '{email: $email}' | settings_api "$cookie_jar" POST /system/email/test); then
        warn "The mail settings were saved, but the test failed: $problem"
    else
        success "The mail server accepted the test email; check the inbox of $ADMIN_EMAIL"
        return 0
    fi
    warn "Correct the mail settings in the Panel under Admin > Settings > Mail"
}

# This must come last: the Panel then refuses other requests until the administrator has set it up.
require_two_factor() {
    local cookie_jar=$1 problem
    [[ $REQUIRE_2FA == "yes" ]] || return 0
    if problem=$(settings_api "$cookie_jar" PUT /settings <<< '{"app": {"two_factor_requirement": "admins"}}'); then
        success "Administrators must use two-factor authentication; the Panel asks you to set it up at your first login"
    else
        REQUIRE_2FA="no"
        sed -i 's/^REQUIRE_2FA=.*/REQUIRE_2FA=no/' "$CONFIG_FILE"
        warn "Could not require two-factor authentication: $problem"
        warn "Turn it on in the Panel under Admin > Settings > Application"
    fi
}

# egg_api COOKIE_JAR METHOD PATH [JSON]
egg_api() {
    curl -fsS --max-time 180 -b "$1" -X "$2" -H 'Content-Type: application/json' \
        --data-binary @- "http://127.0.0.1:8000/api/admin$3" <<< "${4:-}" 2>/dev/null
}

# Set name, nest, about and url. The Pterodactyl ones match the Panel's setup wizard.
describe_egg_repo() {
    case "$1" in
        games) name="Pterodactyl Game Eggs" nest="Games" url="https://github.com/pterodactyl/game-eggs"
            about="Eggs for games like Minecraft, Terraria, and a lot more." ;;
        applications) name="Pterodactyl Application Eggs" nest="Applications" url="https://github.com/pterodactyl/application-eggs"
            about="Eggs for applications like Grafana, Meilisearch, and various databases." ;;
        generic) name="Pterodactyl Generic Eggs" nest="Generic" url="https://github.com/pterodactyl/generic-eggs"
            about="Eggs for generic application runtimes like Node JS, Java, and Rust." ;;
        pelican-*) nest=${1#pelican-}
            url="https://github.com/pelican-eggs/${nest}"
            nest="Pelican ${nest^}" name="${nest} Eggs" about="Official Pelican eggs." ;;
        *) url=$1 name=${1#https://} nest=${1#https://*/} about="Added by the installer." ;;
    esac
}

# Add a collection to the Panel and print its ID.
add_egg_repo() {
    local cookie_jar=$1 name nest about url nest_uuid uuid
    describe_egg_repo "$2"

    uuid=$(egg_api "$cookie_jar" GET "/egg-repositories?per_page=100" \
        | jq -r --arg url "$url" 'first(.egg_repositories.data[] | select(.git_repository == $url) | .uuid) // empty') || return 1
    if [[ -z $uuid ]]; then
        nest_uuid=$(egg_api "$cookie_jar" GET "/nests?per_page=100" \
            | jq -r --arg name "$nest" 'first(.nests.data[] | select(.name == $name) | .uuid) // empty') || return 1
        if [[ -z $nest_uuid ]]; then
            nest_uuid=$(egg_api "$cookie_jar" POST /nests \
                "$(jq -n --arg author "$ADMIN_EMAIL" --arg name "$nest" '{author: $author, name: $name, description: null}')" \
                | jq -r '.nest.uuid // empty') || return 1
        fi
        uuid=$(egg_api "$cookie_jar" POST /egg-repositories \
            "$(jq -n --arg name "$name" --arg about "$about" --arg url "$url" --arg nest "$nest_uuid" \
                '{name: $name, description: $about, git_repository: $url, default_nest_uuid: $nest, auto_sync: true}')" \
            | jq -r '.egg_repository.uuid // empty') || return 1
    fi
    [[ -n $uuid ]] || return 1
    egg_api "$cookie_jar" POST "/egg-repositories/${uuid}/sync" '{}' | jq -e '.found > 0' >/dev/null || return 1
    printf '%s' "$uuid"
}

# Print the collection ID, egg ID, name and if it is an old copy, for every egg in a collection.
# Pelican has two copies of many eggs, so the older Pterodactyl one is dropped.
list_eggs() {
    local cookie_jar=$1 repo=$2 page=1 eggs all=""
    while true; do
        eggs=$(egg_api "$cookie_jar" GET "/egg-repositories/${repo}/eggs?per_page=100&page=$page" \
            | jq -r --arg repo "$repo" '.egg_repository_eggs.data[]
                | [$repo, .uuid, (.exported_egg.name | gsub("\\s+"; " ")),
                    (.path | split("/")[-1] | test("pterodactyl"; "i"))] | @tsv') || return 1
        [[ -n $eggs ]] || break
        all+="${eggs}"$'\n'
        page=$((page + 1))
    done
    printf '%s' "$all" | sort -s -t $'\t' -k 4,4 | awk -F '\t' '!seen[$3]++'
}

# Pelican's Paper egg has rules the Panel can't read and no User Agent, so correct both and add it.
add_pelican_paper() {
    local cookie_jar=$1 repo=$2 egg nest status="" agent="CalagopusInstaller (https://github.com/LapisDevelop/CalagopusInstaller)"
    if egg=$(curl -fsSL --max-time 30 https://raw.githubusercontent.com/pelican-eggs/minecraft/HEAD/java/paper/egg-paper.yaml 2>/dev/null) \
        && nest=$(egg_api "$cookie_jar" GET "/egg-repositories/${repo}" | jq -er '.egg_repository.default_nest.uuid'); then
        status=$(sed -E "s/^( +rules:) \{ *\}/\1 []/; /env_variable: USER_AGENT/{n;s|''|'${agent}'|}" <<< "$egg" \
            | curl -sS --max-time 30 -o /dev/null -w '%{http_code}' \
            -b "$cookie_jar" -H 'Content-Type: application/yaml' --data-binary @- \
            "http://127.0.0.1:8000/api/admin/nests/${nest}/eggs/import" 2>/dev/null || true)
    fi
    # 409 means it was added before.
    [[ $status == "200" || $status == "409" ]] \
        || warn "Could not add Pelican's newest Paper egg; the older one can't run Minecraft 26.1 or newer"
}

# Install the eggs with these names. $2 is the output of list_eggs.
install_named_eggs() {
    local cookie_jar=$1 list=$2 wanted repo uuid name match
    local -a names installed=()
    local missing=false
    # Skip names that were typed twice.
    mapfile -t names < <(tr ',' '\n' <<< "$EGGS" | awk '!seen[tolower($0)]++')
    for wanted in "${names[@]}"; do
        match=""
        while IFS=$'\t' read -r repo uuid name _; do
            if [[ ${name,,} == "${wanted,,}" ]]; then
                match="/egg-repositories/${repo}/eggs/${uuid}/install"
                break
            fi
        done <<< "$list"
        if [[ -z $match ]]; then
            missing=true
            warn_unknown_egg "$wanted" "$(cut -f 3 <<< "$list")"
        elif egg_api "$cookie_jar" POST "$match" '{}' >/dev/null; then
            installed+=("$name")
        else
            missing=true
            warn "Could not install the egg $name"
        fi
    done
    if ((${#installed[@]} > 0)); then
        printf -v name '%s, ' "${installed[@]}"
        success "Installed eggs: ${name%, }"
    fi
    ! $missing
}

# The installation continues if this fails.
set_up_eggs() {
    local cookie_jar=$1 collection repo eggs list="" problem=false
    [[ -n $EGG_REPOS && $EGG_REPOS != "none" ]] || return 0
    info "Adding egg collections to the Panel"
    for collection in ${EGG_REPOS//,/ }; do
        if ! repo=$(add_egg_repo "$cookie_jar" "$collection") || ! eggs=$(list_eggs "$cookie_jar" "$repo"); then
            warn "Could not load the eggs of $collection; add or sync it in the Panel under Admin > Egg Repositories"
            problem=true
            continue
        fi
        success "Added $collection ($(wc -l <<< "$eggs") eggs)"
        if [[ $collection == "pelican-minecraft" && $eggs == *$'\tPaper\ttrue'* ]] \
            && { [[ $EGGS == "all" ]] || { [[ ,${EGGS,,}, == *,paper,* && $list != *$'\tPaper\t'* ]]; }; }; then
            add_pelican_paper "$cookie_jar" "$repo"
        fi
        list+="${eggs}"$'\n'
        if [[ $EGGS == "all" ]]; then
            jq -Rn '{egg_uuids: [inputs | split("\t")[1]]}' <<< "$eggs" \
                | egg_api "$cookie_jar" POST "/egg-repositories/${repo}/eggs/install" "$(cat)" >/dev/null || problem=true
        fi
    done
    [[ -n $EGGS && $EGGS != "none" ]] || return 0
    if [[ $EGGS != "all" ]]; then
        [[ -z $list ]] || install_named_eggs "$cookie_jar" "$list" || problem=true
    elif ! $problem; then
        success "Installed all eggs from these collections"
    fi
    if $problem; then warn "Install the missing eggs in the Panel under Admin > Egg Library"; fi
}

# The address of this server inside Docker, which can't be reached from the internet.
docker_host_address() { ip -4 -o addr show docker0 2>/dev/null | awk '{sub("/.*", "", $4); print $4; exit}'; }

database_compose() { INSTALL_DIR=$DATABASE_INSTALL_DIR compose "$@"; }

database_is_installed() { [[ $DATABASE_HOST == "yes" && -f "${DATABASE_INSTALL_DIR}/compose.yml" ]]; }

# Run a script in the MariaDB container, which gets the root password.
in_database() { database_compose exec -T database bash -c "export MYSQL_PWD=\$MARIADB_ROOT_PASSWORD; set -eo pipefail; $1"; }

database_setting() { sed -nE "s/^ *- ([0-9.]+):([0-9]+):3306\$/\\$1/p" "${DATABASE_INSTALL_DIR}/compose.yml"; }

is_game_port() {
    local part
    for part in ${GAME_PORTS//,/ }; do
        [[ $part != "none" ]] && (($1 >= ${part%-*} && $1 <= ${part#*-})) && return 0
    done
    return 1
}

database_responds() {
    local attempts=$1 attempt
    for ((attempt = 1; attempt <= attempts; attempt++)); do
        database_compose exec -T database healthcheck.sh --connect --innodb_initialized < /dev/null >/dev/null 2>&1 && return 0
        ((attempt == attempts)) || sleep 2
    done
    return 1
}

# start_database [PORT]: install MariaDB if needed, start it, and set database_address and database_port.
start_database() {
    local root_password bind port
    database_address=$(docker_host_address)
    validate_ipv4 "$database_address" || { warn "Could not find Docker's own address"; return 1; }
    if [[ ! -f "${DATABASE_INSTALL_DIR}/compose.yml" ]]; then
        bind=$database_address
        [[ $DATABASE_ACCESS != "public" ]] || bind="0.0.0.0"
        for port in ${1:-} {3306..3399} ""; do
            [[ -n $port ]] || { warn "The ports 3306 to 3399 are already in use"; return 1; }
            port_in_use "$port" || is_game_port "$port" || break
        done
        root_password=$(openssl rand -hex 24)
        install -d -m 700 "$DATABASE_INSTALL_DIR" || return 1
        cat > "${DATABASE_INSTALL_DIR}/compose.yml" <<EOF || return 1
# Created by the Calagopus installer
services:
  database:
    image: mariadb:12
    container_name: calagopus-database
    restart: unless-stopped
    environment:
      MARIADB_ROOT_PASSWORD: ${root_password}
      MARIADB_ROOT_HOST: localhost
      MARIADB_AUTO_UPGRADE: "1"
    volumes:
      - ./data:/var/lib/mysql
    ports:
      - ${bind}:${port}:3306
    healthcheck:
      test: ["CMD", "healthcheck.sh", "--connect", "--innodb_initialized"]
      interval: 10s
      timeout: 5s
      retries: 6
      start_period: 60s
EOF
        chmod 600 "${DATABASE_INSTALL_DIR}/compose.yml"
    fi
    database_port=$(database_setting 2)
    database_compose up -d || return 1
    database_responds 60 || { warn "MariaDB did not start; see: cd $DATABASE_INSTALL_DIR && docker compose logs --tail 50"; return 1; }
}

# Create the Panel's account and set database_password. Only Docker's private addresses can use it.
create_database_account() {
    local network accounts="" users=""
    database_password=$(openssl rand -hex 24)
    for network in 10.0.0.0/255.0.0.0 172.16.0.0/255.240.0.0 192.168.0.0/255.255.0.0; do
        accounts+="${accounts:+, }'calagopus'@'${network}' IDENTIFIED BY '${database_password}'"
        users+="${users:+, }'calagopus'@'${network}'"
    done
    in_database 'mariadb -u root' <<< "CREATE OR REPLACE USER ${accounts}; GRANT ALL PRIVILEGES ON *.* TO ${users} WITH GRANT OPTION;"
}

# Some networks can't reach their own public address, so try it from a container.
database_reachable_at() {
    docker run --rm --entrypoint timeout mariadb:12 10 bash -c 'exec 3<>"/dev/tcp/$0/$1" && [[ -n $(head -c 5 <&3 | tr -d "\0") ]]' \
        "$1" "$database_port" >/dev/null 2>&1
}

# Empty if users should see the private address.
public_database_address() {
    local address=${GAME_ADDRESS:-$PUBLIC_IP}
    if [[ $DATABASE_ACCESS == "public" ]] && database_reachable_at "$address"; then printf '%s' "$address"; fi
}

# Install MariaDB and add it to the Panel. The installation continues if this fails.
set_up_database_host() {
    local PANEL_URL="http://127.0.0.1:8000" PANEL_COOKIES=$1
    local database_address="" database_port="" database_password="" public_host="" node uuid
    [[ $DATABASE_HOST == "yes" ]] || return 0
    info "Installing MariaDB for the databases of game servers"
    if ! panel_api GET /api/admin/nodes || ! node=$(jq -er '.nodes.data[0].uuid' <<< "$PANEL_RESPONSE") \
        || ! panel_api GET "/api/admin/database-hosts?per_page=100"; then
        warn "Could not check the Panel's database hosts: $(panel_problem)"
    elif ! start_database || ! create_database_account; then
        warn "MariaDB could not be set up"
    # Left from an interrupted installation, with the old password.
    elif uuid=$(jq -r 'first(.database_hosts.data[] | select(.name == "MariaDB") | .uuid) // empty' <<< "$PANEL_RESPONSE") \
        && [[ -n $uuid ]] && ! panel_api DELETE "/api/admin/database-hosts/${uuid}" '{}'; then
        warn "Could not replace the database host: $(panel_problem)"
    elif ! public_host=$(public_database_address) || ! panel_api POST /api/admin/database-hosts "$(jq -n --arg host "$database_address" --argjson port "$database_port" \
        --arg password "$database_password" --arg public "$public_host" '{name: "MariaDB", type: "mysql", deployment_enabled: true, maintenance_enabled: false,
            public_host: (if $public == "" then null else $public end), public_port: (if $public == "" then null else $port end),
            credentials: {type: "details", host: $host, port: $port, username: "calagopus", password: $password}}')" \
        || ! uuid=$(jq -er '.database_host.uuid' <<< "$PANEL_RESPONSE") \
        || ! panel_api POST "/api/admin/nodes/${node}/database-hosts" "{\"database_host_uuid\": \"${uuid}\"}"; then
        warn "Could not add the database host to the Panel: $(panel_problem)"
    elif ! panel_api POST "/api/admin/database-hosts/${uuid}/test" '{}'; then
        warn "The Panel can't connect to MariaDB: $(panel_problem)"
    else
        success "Game servers can have databases, on ${public_host:-$database_address}:${database_port}"
        if [[ $DATABASE_ACCESS == "public" ]]; then
            info "If your hosting provider has a firewall, open port $database_port there too"
            [[ -n $public_host ]] || warn "Game servers can't reach ${GAME_ADDRESS:-$PUBLIC_IP}:${database_port}, so the Panel shows them $database_address; use ${GAME_ADDRESS:-$PUBLIC_IP} from the internet"
        fi
        return 0
    fi
    warn "Game servers can't have databases yet; add a database host in the Panel under Admin > Database Hosts"
}

bootstrap_admin() {
    local state status account_status user_count payload http_status cookie_jar response_file settings_payload
    state=$(cat "$STATE_FILE" 2>/dev/null || true)
    [[ $state != "published" && $state != "admin-created" ]] || return 0

    prompt_admin_inputs
    if [[ -n $SMTP_HOST && $SMTP_HOST != "none" ]]; then
        finish_smtp_settings
        # The password is not saved, so --finish has to ask for it again.
        if [[ -n $SMTP_USERNAME ]] && has_terminal; then ask_smtp_password; fi
    fi
    if [[ $BACKUP_STORAGE == "s3" ]] && has_terminal; then ask_s3_secret_key; fi
    command -v jq >/dev/null || {
        info "Installing jq for secure administrator bootstrap"
        apt_get update
        apt_get install -y jq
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
    unset settings_payload
    # Needed again to create the test server.
    has_test_server || ADMIN_PASSWORD=""
    if [[ $http_status == "403" ]] && grep -q 'two-factor authentication required' "$response_file"; then
        info "The Panel was already set up before the installation was interrupted"
    else
        [[ $http_status == "200" ]] \
            || die "administrator was created, but the Panel rejected its secure initial settings (HTTP $http_status)"
        [[ $DEPLOYMENT_MODE != "aio" ]] || set_up_integrated_node "$cookie_jar"
        set_up_eggs "$cookie_jar"
        set_up_database_host "$cookie_jar"
        set_up_mail "$cookie_jar"
        # The test server is created later, and needs this to still be off.
        has_test_server || require_two_factor "$cookie_jar"
    fi
    SMTP_PASSWORD="" S3_SECRET_KEY=""

    status=$(admin_database_status)
    [[ ${status%%|*} == "admin" ]] || die "the initial account was not stored as an administrator"
    printf 'admin-created\n' > "$STATE_FILE"
    chmod 600 "$STATE_FILE"
    rm -f -- "$cookie_jar" "$response_file"
    trap - RETURN EXIT
    success "Initial administrator $ADMIN_USERNAME created; public registration is disabled"
}

# Print the egg with this name from the Panel.
find_installed_egg() {
    local nest nests search
    search=$(jq -rn --arg name "$1" '$name | @uri')
    panel_api GET "/api/admin/nests?per_page=100" || return 1
    nests=$(jq -r '.nests.data[].uuid' <<< "$PANEL_RESPONSE") || return 1
    for nest in $nests; do
        panel_api GET "/api/admin/nests/${nest}/eggs?per_page=100&search=${search}" || return 1
        jq -ec --arg name "$1" 'first(.eggs.data[]
            | select((.name | gsub("\\s+"; " ") | ascii_downcase) == ($name | ascii_downcase)))' <<< "$PANEL_RESPONSE" && return 0
    done
    return 1
}

# The Panel's request for the test server. Minecraft starts later, because its EULA must be accepted first.
test_server_json() {
    jq -n --arg node "$1" --arg owner "$2" --arg port "$3" --argjson egg "$4" --arg name "$SERVER_NAME" \
        --argjson cpu "$SERVER_CPU" --argjson memory "$SERVER_MEMORY" --argjson disk "$SERVER_DISK" '
        {node_uuid: $node, owner_uuid: $owner, egg_uuid: $egg.uuid, backup_configuration_uuid: null,
         allocation_uuid: $port, allocation_uuids: [], external_id: null, name: $name, description: null,
         start_on_completion: ($egg.features | index("eula") | not), skip_installer: false,
         limits: {cpu: $cpu, memory: $memory, memory_overhead: 0, swap: 0, disk: $disk, io_weight: null},
         pinned_cpus: [], startup: ($egg.startup_commands | .Default // first(.[])), image: ($egg.docker_images | first(.[])),
         timezone: null, hugepages_passthrough_enabled: false, kvm_passthrough_enabled: false,
         feature_limits: {allocations: 5, databases: 5, backups: 5, schedules: 5}, variables: []}
    '
}

# The installation continues if this fails.
create_test_server() {
    local node owner port egg address deadline=$((SECONDS + 60))
    info "Creating the test server $SERVER_NAME"
    if ! panel_api GET /api/admin/servers; then
        warn "Could not create the test server: $(panel_problem)"
        return 0
    elif jq -e '.servers.total > 0' <<< "$PANEL_RESPONSE" >/dev/null; then
        success "The test server was already created"
        return 0
    fi
    if ! egg=$(find_installed_egg "$TEST_SERVER"); then
        warn "Could not create the test server, because the egg $TEST_SERVER is not installed"
    elif ! panel_api GET /api/client/account || ! owner=$(jq -er '.user.uuid' <<< "$PANEL_RESPONSE") \
        || ! panel_api GET /api/admin/nodes || ! node=$(jq -er '.nodes.data[0].uuid' <<< "$PANEL_RESPONSE") \
        || ! panel_api GET "/api/admin/nodes/${node}/allocations/available?per_page=1" \
        || ! port=$(jq -er '.allocations.data[0].uuid' <<< "$PANEL_RESPONSE"); then
        warn "Could not find a free port for the test server"
    else
        address="${GAME_ADDRESS:-$PUBLIC_IP}:$(jq -r '.allocations.data[0].port' <<< "$PANEL_RESPONSE")"
        # Wings can still be starting.
        until panel_api POST /api/admin/servers "$(test_server_json "$node" "$owner" "$port" "$egg")"; do
            if [[ $PANEL_STATUS == 4* ]] || ((SECONDS >= deadline)); then
                warn "Could not create the test server: $(panel_problem)"
                warn "Create it in the Panel under Admin > Servers"
                return 0
            fi
            sleep 2
        done
        TEST_SERVER_ADDRESS=$address
        success "The test server $SERVER_NAME is being installed; its address is $address"
        return 0
    fi
    warn "Create it in the Panel under Admin > Servers"
}

# Runs after the last restart of the Panel, which would interrupt the test server's installation.
set_up_test_server() {
    local PANEL_URL="http://127.0.0.1:8000" PANEL_COOKIES cookie_jar
    has_test_server || return 0
    prompt_admin_inputs
    panel_responds 90 || die "the Panel did not start again after it was published"
    cookie_jar=$(mktemp /run/calagopus-admin-cookie.XXXXXX)
    trap 'rm -f -- "${cookie_jar:-}"' RETURN EXIT
    PANEL_COOKIES=$cookie_jar
    admin_login_json | curl -sS -o /dev/null -c "$cookie_jar" -H 'Content-Type: application/json' \
        --data-binary @- http://127.0.0.1:8000/api/auth/login || true
    ADMIN_PASSWORD=""
    if panel_api GET /api/admin/nodes; then
        create_test_server
        require_two_factor "$cookie_jar"
    elif [[ $PANEL_RESPONSE != *"two-factor authentication required"* ]]; then
        die "could not log in as $ADMIN_USERNAME; run the installer with --finish and the right password"
    fi
    rm -f -- "$cookie_jar"
    trap - RETURN EXIT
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
                SKIP_DNS_CHECK=true DNS_SKIP_TYPED=true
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

check_domain_free() {
    local upstream="127.0.0.1:8000"
    [[ $DEPLOYMENT_MODE != "wings" ]] || upstream="127.0.0.1:8080"
    if [[ -n $DOMAIN ]] && grep -qxF "$DOMAIN {" <<< "$(other_caddy_sites "$upstream")"; then
        die "$DOMAIN is already used on this server; Panel and Wings need different domains"
    fi
}

# Print the sites in the Caddyfile that do not lead to this address.
other_caddy_sites() {
    [[ -f /etc/caddy/Caddyfile ]] || return 0
    awk -v upstream="$1" '
        /^[^ \t#{}].*\{$/ { site = 1; block = ""; ours = 0 }
        site { block = block $0 "\n"; if ($1 == "reverse_proxy" && $2 == upstream) ours = 1 }
        site && /^\}/ { if (!ours) printf "%s\n", block; site = 0 }
    ' /etc/caddy/Caddyfile
}

install_caddy() {
    local upstream=${1:-127.0.0.1:8000} had_caddy=false email=$ADMIN_EMAIL other_sites=""
    command -v caddy >/dev/null && had_caddy=true
    if $had_caddy && [[ -s /etc/caddy/Caddyfile ]] \
        && [[ ! -f "${INSTALL_DIR}/.installer-caddy-owned" ]] \
        && ! grep -Eq 'Managed by the Calagopus (AIO )?installer' /etc/caddy/Caddyfile; then
        die "Caddy already has a configuration; refusing to overwrite /etc/caddy/Caddyfile"
    fi
    # Keep the other site when Panel and Wings share this server.
    if grep -Eqs 'Managed by the Calagopus (AIO )?installer' /etc/caddy/Caddyfile; then
        other_sites=$(other_caddy_sites "$upstream")
        email=${email:-$(sed -n 's/^    email //p' /etc/caddy/Caddyfile)}
    fi

    info "Installing and configuring Caddy"
    : > "${INSTALL_DIR}/.installer-caddy-owned"
    chmod 600 "${INSTALL_DIR}/.installer-caddy-owned"
    if ! apt_get install -y caddy; then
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
        chmod 644 /etc/apt/sources.list.d/caddy-stable.sources
        apt_get update
        apt_get install -y caddy
    fi
    {
        printf '# Managed by the Calagopus installer\n'
        # An ACME email lets Caddy fall back to ZeroSSL if Let's Encrypt fails. Both refuse made-up addresses.
        if [[ $email =~ ^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+$ \
            && ! $email =~ (@example\.(com|net|org)|\.(local|lan|test|internal))$ ]]; then
            printf '{\n    email %s\n}\n\n' "$email"
        fi
        [[ -z $other_sites ]] || printf '%s\n\n' "$other_sites"
        printf '%s {\n' "$DOMAIN"
        printf '    reverse_proxy %s\n' "$upstream"
        printf '}\n'
    } > /etc/caddy/Caddyfile
    # Caddy runs as its own user and must be able to read this.
    chmod 644 /etc/caddy/Caddyfile
    caddy validate --config /etc/caddy/Caddyfile
    systemctl enable --now caddy
    systemctl reload caddy
}

configure_ufw() {
    command -v ufw >/dev/null || return 0
    # Piping ufw straight into grep -q can wrongly report it as inactive.
    grep -q '^Status: active' <<< "$(ufw status)" || return 0
    info "Adding required rules to the active UFW firewall"
    if [[ $DEPLOYMENT_MODE == "wings" ]]; then
        ufw allow "${SFTP_PORT:-2022}/tcp"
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
        ufw allow "${SFTP_PORT:-2022}/tcp"
    fi
}

publish_wings() {
    [[ $(cat "$STATE_FILE" 2>/dev/null || true) != "published" ]] || return 0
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
    set_up_test_server
    printf 'published\n' > "$STATE_FILE"
}

# ------------------------------------------------------------------------------
# Health checks
# ------------------------------------------------------------------------------

FAILED_CHECKS=0

# Log file used during a rollback. While set, Ctrl+C or a lost SSH connection cannot stop Docker Compose.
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

# Find the existing installation and load its saved settings.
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

# Any answer means Wings is running.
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

# Wings says this on its web page until it is paired.
wings_awaits_pairing() {
    grep -q 'waiting to be paired' <<< "$(curl -s --max-time 3 http://127.0.0.1:8080/ 2>/dev/null || true)"
}

wings_is_paired() {
    [[ -s "${INSTALL_DIR}/config/config.yml" ]] && ! wings_awaits_pairing
}

# The Panel address in the Wings configuration.
wings_panel_address() {
    sed -n "s/^remote:[[:space:]]*//p" "${INSTALL_DIR}/config/config.yml" 2>/dev/null | tr -d "\"'\r" || true
}

# Docker keeps the port open even if SFTP is down, so look for its "SSH-" greeting.
sftp_responds() {
    local attempts=$1 attempt greeting
    for ((attempt = 1; attempt <= attempts; attempt++)); do
        greeting=$(timeout 5 bash -c 'exec 3<>"/dev/tcp/127.0.0.1/$1" && head -c 4 <&3' _ "${SFTP_PORT:-2022}" 2>/dev/null || true)
        [[ $greeting != "SSH-" ]] || return 0
        ((attempt == attempts)) || sleep 2
    done
    return 1
}

check_containers() {
    local services service container_id status
    services=$(compose config --services) || { check_failed "compose.yml in $INSTALL_DIR is not valid"; return 0; }
    for service in $services; do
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

# Ask Caddy locally, because some servers cannot reach their own public IP.
check_https() {
    local attempts=$1 attempt problem="" result=""
    if ! $SKIP_DNS_CHECK; then
        problem=$(dns_problem)
    fi
    for ((attempt = 1; attempt <= attempts; attempt++)); do
        # result is the HTTP status code or curl's error.
        result=$(curl -sS -o /dev/null -w '%{http_code}' --max-time 5 \
            --resolve "${DOMAIN}:443:127.0.0.1" "https://${DOMAIN}/" 2>&1 || true)
        if [[ $result =~ ^[234][0-9][0-9]$ ]]; then
            success "HTTPS works for $DOMAIN"
            # HTTPS works, so this may be intentional (for example, Cloudflare).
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
    # Some servers cannot reach their own public IP.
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
        success "SFTP is responding on port ${SFTP_PORT:-2022}"
    else
        check_failed "SFTP is not responding on port ${SFTP_PORT:-2022}"
    fi
}

# Check the SFTP address shown to users.
check_sftp_address() {
    local wrong
    wrong=$(compose exec -T db psql -U panel -d panel -At -c \
        "SELECT count(*) FROM nodes WHERE sftp_host IS NULL AND COALESCE(public_url, url) LIKE 'http://localhost:%'" \
        < /dev/null 2>/dev/null || true)
    [[ ${wrong//$'\r'/} == [1-9]* ]] || return 0
    warn "The Panel shows localhost as the SFTP address; set the node's SFTP host to ${GAME_ADDRESS:-$PUBLIC_IP} under Admin > Nodes"
}

# backup.sh counts too, because its date shows when the schedule was set.
check_backup_schedule() {
    local limit
    [[ $BACKUP_SCHEDULE != @(|off) ]] || return 0
    # Allow one missed backup.
    limit=$(($(backup_schedule_minutes "$BACKUP_SCHEDULE") * 2 + 60))
    if ! systemctl is-active --quiet calagopus-backup.timer; then
        warn "The Panel should be backed up $(backup_schedule_text "$BACKUP_SCHEDULE"), but the timer is not running; run the installer with --backup-every $BACKUP_SCHEDULE to fix this"
    elif [[ -z $(find "$INSTALL_DIR/backup.sh" "$INSTALL_DIR/backups" -maxdepth 1 -mmin "-$limit" \
        \( -name backup.sh -o -name 'scheduled-*.tar.gz' -o -name 'panel-*.tar.gz' \) 2>/dev/null) ]]; then
        warn "The Panel should be backed up $(backup_schedule_text "$BACKUP_SCHEDULE"), but the newest backup is older; see: journalctl -u calagopus-backup --no-pager -n 20"
    else
        success "The Panel is backed up $(backup_schedule_text "$BACKUP_SCHEDULE")"
    fi
}

check_database_host() {
    database_is_installed || return 0
    if database_responds "$1"; then
        success "MariaDB is running"
    else
        check_failed "MariaDB is not running; see: cd $DATABASE_INSTALL_DIR && docker compose logs --tail 50"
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
    panel_address=$(wings_panel_address)
    if [[ -z $panel_address ]]; then
        check_failed "Could not find the Panel address in ${INSTALL_DIR}/config/config.yml"
    elif curl -s -o /dev/null --max-time 5 "$panel_address"; then
        success "Wings can reach the Panel at $panel_address"
    else
        check_failed "Wings cannot reach the Panel at $panel_address"
    fi
}

# Run every check, even after one fails.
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
            check_sftp_address
            check_database_host "$attempts"
        fi
        check_backup_schedule
    fi
    if ((FAILED_CHECKS > 0)); then
        warn "Checks failed: $FAILED_CHECKS"
        return 1
    fi
    success "All checks passed"
}

# Retried because a new HTTPS certificate can take up to a minute.
run_post_install_checks() {
    run_checks 12 || warn "Calagopus is installed, but some checks failed. Fix the problems above, then run the installer with --check to test again"
}

# ------------------------------------------------------------------------------
# Pairing Wings with a Panel
# ------------------------------------------------------------------------------

PANEL_STATUS=""
PANEL_RESPONSE=""
# Set these to log in with cookies instead of an API key, or to wait longer.
PANEL_COOKIES=""
PANEL_TIMEOUT=45

# Needed to read the Panel's nodes and locations.
install_pairing_tools() {
    command -v curl >/dev/null && command -v jq >/dev/null && return 0
    info "Installing curl and jq to talk to the Panel"
    apt_get update -qq
    apt_get install -y -qq ca-certificates curl jq >/dev/null
}

# panel_api METHOD PATH [JSON]
# The key is passed this way to keep it out of the process list.
panel_api() {
    local method=$1 path=$2 body=${3:-} output
    local -a options=(-sS --connect-timeout 10 --max-time "$PANEL_TIMEOUT" -X "$method" -w '\n%{http_code}')
    [[ -z $PANEL_COOKIES ]] || options+=(-b "$PANEL_COOKIES")
    [[ -z $body ]] || options+=(-H 'Content-Type: application/json' --data-binary @-)
    if ! output=$(curl "${options[@]}" \
        --config <([[ -n $PANEL_COOKIES ]] || printf 'header = "Authorization: Bearer %s"\n' "$PANEL_API_KEY") \
        "${PANEL_URL}${path}" <<< "$body" 2>&1); then
        PANEL_STATUS="000"
        PANEL_RESPONSE=${output%$'\n'000}
        PANEL_RESPONSE=${PANEL_RESPONSE//$'\n'/ }
        return 1
    fi
    PANEL_STATUS=${output##*$'\n'}
    PANEL_RESPONSE=${output%$'\n'*}
    [[ $PANEL_STATUS == 2?? ]]
}

# A Calagopus Panel answers 401 to a wrong key.
panel_answers() {
    local PANEL_API_KEY="none"
    panel_api GET /api/admin/locations || true
    [[ $PANEL_STATUS == "401" ]]
}

# Explain why the last panel_api request failed.
panel_problem() {
    case "$PANEL_STATUS" in
        000) printf 'could not connect to %s (%s)' "$PANEL_URL" "$PANEL_RESPONSE" ;;
        30?) printf '%s redirects to another address; use the address shown in your browser' "$PANEL_URL" ;;
        401) printf 'the Panel rejected the API key' ;;
        403) printf 'the Panel refused the request; check the permissions of the API key (%s)' "${PANEL_RESPONSE:0:200}" ;;
        2??|404) printf 'no Calagopus Panel found at %s, or it needs an update' "$PANEL_URL" ;;
        *) printf 'the Panel answered with HTTP %s: %s' "$PANEL_STATUS" "${PANEL_RESPONSE:0:300}" ;;
    esac
}

# Ask for the API key until the Panel accepts it.
ask_panel_api_key() {
    local from_prompt=false
    if [[ $PANEL_URL == http://* ]]; then
        warn "$PANEL_URL does not use HTTPS, so the API key is sent unencrypted"
    fi
    while true; do
        if [[ -z $PANEL_API_KEY ]]; then
            if ! $from_prompt; then
                info "Create an API key in the Panel under Account > API Keys, with these admin permissions:"
                printf '    locations.read, locations.create, nodes.read, nodes.create, nodes.update, nodes.reset-token, nodes.allocations, backup-configurations.create\n'
            fi
            from_prompt=true
            read_password_masked "Panel API key${PREVIOUS[panel_api_key]:+ (press Enter to keep the current one)}: " PANEL_API_KEY
            PANEL_API_KEY=$(clean_input "$PANEL_API_KEY")
            PANEL_API_KEY=${PANEL_API_KEY:-${PREVIOUS[panel_api_key]:-}}
        fi
        if [[ ! $PANEL_API_KEY =~ ^[A-Za-z0-9._-]+$ ]]; then
            $from_prompt || die "CALAGOPUS_PANEL_API_KEY is not a valid API key"
            warn "That is not a valid API key."
        elif panel_api GET '/api/admin/locations?per_page=1' && panel_api GET '/api/admin/nodes?per_page=1'; then
            return 0
        else
            $from_prompt || die "cannot pair with the Panel: $(panel_problem)"
            warn "Cannot use this key: $(panel_problem)"
        fi
        PANEL_API_KEY=""
        unset 'PREVIOUS[panel_api_key]'
    done
}

wings_pairing_code() {
    compose logs --no-color --tail 100 wings 2>/dev/null \
        | sed -n 's/.*pairing code: //p' | tail -n 1 | tr -d '[:space:]' || true
}

wings_node_url() {
    if [[ $WINGS_ACCESS_MODE == "caddy" ]]; then
        printf 'https://%s' "$DOMAIN"
    else
        printf 'http://%s:8080' "$PUBLIC_IP"
    fi
}

# List the Panel's locations, sorted by name.
list_locations() {
    local page=1 total locations="[]"
    while true; do
        panel_api GET "/api/admin/locations?per_page=100&page=$page" \
            || { warn "Could not list locations: $(panel_problem)"; return 1; }
        locations=$(jq -c --argjson earlier "$locations" \
            '$earlier + [.locations.data[] | {uuid, name}]' <<< "$PANEL_RESPONSE") || return 1
        total=$(jq '.locations.total' <<< "$PANEL_RESPONSE") || return 1
        ((page * 100 < total)) || break
        page=$((page + 1))
    done
    jq -c 'sort_by(.name | ascii_downcase)' <<< "$locations"
}

# Ask for a location, or use the only one in an unattended run.
select_location() {
    local locations count answer default=1
    [[ -z $NODE_LOCATION ]] || return 0
    locations=$(list_locations) || return 1
    count=$(jq 'length' <<< "$locations") || return 1
    if ! has_terminal || { ! $ASKED_INTERACTIVELY && ((count <= 1)); }; then
        if ((count > 1)); then
            warn "The Panel has more than one location; choose one with --location: $(jq -r 'map(.name) | join(", ")' <<< "$locations")"
            return 1
        fi
        NODE_LOCATION=$(jq -r '.[0].name // "Default"' <<< "$locations")
        return 0
    fi

    if [[ -n ${PREVIOUS[node_location]:-} ]]; then
        # A new location is not in the list yet, so this becomes "Create".
        default=$(jq --arg name "${PREVIOUS[node_location]}" '(map(.name) | index($name)) // length | . + 1' <<< "$locations")
    fi
    printf 'Choose a location for this node:\n'
    jq -r 'to_entries[] | "  \(.key + 1)) \(.value.name)"' <<< "$locations"
    printf '  %s) Create a new location\n' "$((count + 1))"
    while true; do
        read_terminal -r -p "Selection [$default]: " answer
        answer=$(clean_input "$answer")
        answer=${answer%[.)]}
        answer=${answer:-$default}
        [[ $answer =~ ^[0-9]{1,5}$ ]] && ((10#$answer >= 1 && 10#$answer <= count + 1)) && break
        warn "Choose a number from 1 to $((count + 1))."
    done
    if ((10#$answer <= count)); then
        NODE_LOCATION=$(jq -r --argjson index "$((10#$answer - 1))" '.[$index].name' <<< "$locations")
        return 0
    fi
    while true; do
        read_terminal -r -p "Name of the new location (for example Frankfurt)${PREVIOUS[node_location]:+ [${PREVIOUS[node_location]}]}: " NODE_LOCATION
        NODE_LOCATION=$(clean_input "$NODE_LOCATION")
        NODE_LOCATION=${NODE_LOCATION:-${PREVIOUS[node_location]:-}}
        valid_panel_name "$NODE_LOCATION" && break
        warn "The name must contain 3-255 characters."
    done
}

default_node_name() {
    local name
    name=$(hostname)
    [[ $WINGS_ACCESS_MODE != "caddy" ]] || name=$DOMAIN
    valid_panel_name "$name" || name="Wings $name"
    printf '%s' "$name"
}

# Ask for the node's name and location before installing anything.
prompt_node_details() {
    local uuid default answer
    uuid=$(find_node url "$(wings_node_url)") || return 1
    if [[ -n $uuid ]]; then
        info "The Panel already has a node with the address $(wings_node_url); it will be used again"
        return 0
    fi
    default=${PREVIOUS[node_name]:-$(default_node_name)}
    if [[ -z $NODE_NAME ]] && ! { $ASKED_INTERACTIVELY && has_terminal; }; then
        NODE_NAME=$default
    fi
    while true; do
        if [[ -z $NODE_NAME ]]; then
            read_terminal -r -p "Node name in the Panel [$default]: " answer
            NODE_NAME=$(clean_input "$answer")
            NODE_NAME=${NODE_NAME:-$default}
        fi
        if ! valid_panel_name "$NODE_NAME"; then
            warn "The name must contain 3-255 characters."
        else
            uuid=$(find_node name "$NODE_NAME") || return 1
            [[ -n $uuid ]] || break
            warn "The Panel already has another node named $NODE_NAME; choose a different one (--node-name)"
        fi
        $ASKED_INTERACTIVELY && has_terminal || return 1
        NODE_NAME=""
    done
    select_location
}

# Get the location's UUID, creating the location if needed.
location_uuid() {
    local locations uuid
    locations=$(list_locations) || return 1
    # Prefer an exact match over different upper/lower case.
    uuid=$(jq -r --arg name "$NODE_LOCATION" \
        'first((.[] | select(.name == $name)), (.[] | select((.name | ascii_downcase) == ($name | ascii_downcase))) | .uuid) // empty' \
        <<< "$locations") || return 1
    if [[ -z $uuid ]]; then
        panel_api POST /api/admin/locations "$(jq -n --arg name "$NODE_LOCATION" '{name: $name}')" \
            || { warn "Could not create the location: $(panel_problem)"; return 1; }
        uuid=$(jq -r '.location.uuid // empty' <<< "$PANEL_RESPONSE") || return 1
        info "Created the location $NODE_LOCATION in the Panel" >&2
    fi
    [[ -n $uuid ]] || { warn "The Panel did not return a location"; return 1; }
    printf '%s\n' "$uuid"
}

# find_node url|name VALUE
find_node() {
    local field=$1 value=$2 page=1 total uuid
    while true; do
        panel_api GET "/api/admin/nodes?per_page=100&page=$page" || { warn "Could not list nodes: $(panel_problem)"; return 1; }
        uuid=$(jq -r --arg field "$field" --arg value "$value" \
            'first(.nodes.data[] | select((.[$field] | rtrimstr("/")) == $value) | .uuid) // empty' <<< "$PANEL_RESPONSE") || return 1
        total=$(jq '.nodes.total' <<< "$PANEL_RESPONSE") || return 1
        if [[ -n $uuid ]] || ((page * 100 >= total)); then
            break
        fi
        page=$((page + 1))
    done
    printf '%s' "$uuid"
}

# Reuse the node from an earlier attempt.
reuse_node() {
    local uuid=$1 limits
    info "Using the node that already has the address $(wings_node_url)"
    # Change only the limits that were chosen.
    limits=$(jq -n --arg memory "${MEMORY_PERCENT:+$(node_memory_mib)}" --arg disk "${DISK_PERCENT:+$(node_disk_mib)}" \
        --arg port "${SFTP_PORT:-2022}" '{memory: $memory, disk: $disk, sftp_port: $port} | map_values(select(. != "") | tonumber)') || return 1
    panel_api PATCH "/api/admin/nodes/${uuid}" "$limits" \
        || { warn "Could not update the node: $(panel_problem)"; return 1; }
}

# Create this server's node in the Panel and print its UUID.
create_node() {
    local url=$1 uuid location memory disk node
    location=$(location_uuid) || return 1
    memory=$(node_memory_mib)
    disk=$(node_disk_mib)
    node=$(jq -n --arg location "$location" --arg name "$NODE_NAME" --arg url "$url" \
        --argjson memory "$memory" --argjson disk "$disk" --argjson port "${SFTP_PORT:-2022}" \
        '{location_uuid: $location, name: $name, url: $url, sftp_port: $port, memory: $memory, disk: $disk,
          deployment_enabled: true, maintenance_enabled: false}') || return 1
    if ! panel_api POST /api/admin/nodes "$node"; then
        if [[ $PANEL_STATUS == "409" ]]; then
            warn "The Panel already has another node named $NODE_NAME; choose a different name with --node-name"
        else
            warn "Could not create the node: $(panel_problem)"
        fi
        return 1
    fi
    uuid=$(jq -r '.node.uuid // empty' <<< "$PANEL_RESPONSE") || return 1
    [[ -n $uuid ]] || { warn "The Panel did not return the new node"; return 1; }
    info "Created the node $NODE_NAME in the Panel ($memory MiB memory, $disk MiB disk)" >&2
    printf '%s\n' "$uuid"
}

# Ports that already exist are kept. Pairing continues if this fails.
create_game_ports() {
    local uuid=$1
    [[ -n $GAME_PORTS && $GAME_PORTS != "none" ]] || return 0
    if panel_api POST "/api/admin/nodes/${uuid}/allocations" "$(game_ports_json)"; then
        report_game_ports
    else
        warn "Could not create the game ports: $(panel_problem)"
        warn "Create them in the Panel under Admin > Nodes > Allocations"
    fi
}

# The Panel's request for the S3 storage. $1 is the node, for a test, or empty.
s3_json() {
    printf '%s\0' "$S3_ACCESS_KEY" "$S3_SECRET_KEY" "$S3_BUCKET" "$S3_REGION" "$S3_ENDPOINT" "$1" "$2" \
        | jq -Rs '
            split("\u0000") as $value |
            {backup_disk: "s3", backup_configs: {s3: {
                access_key: $value[0], secret_key: $value[1], bucket: $value[2], region: $value[3], endpoint: $value[4],
                path_style: true, compression_type: "gz", part_size: 1073741824
            }}}
            + if $value[5] != "" then {node_uuid: $value[5]}
              else {name: $value[6], description: null, maintenance_enabled: false, shared: false} end
        '
}

# use_backup_storage NODE NAME JSON: add a backup configuration to the Panel and use it for the node.
use_backup_storage() {
    local uuid
    if ! panel_api POST /api/admin/backup-configurations "$3"; then
        # The name may be left over from an earlier installation.
        [[ $PANEL_STATUS == "409" ]] || return 1
        panel_api POST /api/admin/backup-configurations \
            "$(jq --arg name "$2 $(date -u +%Y-%m-%d\ %H:%M:%S)" '.name = $name' <<< "$3")" || return 1
    fi
    uuid=$(jq -er '.backup_configuration.uuid' <<< "$PANEL_RESPONSE") || return 1
    panel_api PATCH "/api/admin/nodes/$1" "$(jq -n --arg uuid "$uuid" '{backup_configuration_uuid: $uuid}')"
}

# Set where this node's game server backups go. The installation continues if this fails.
set_up_backup_storage() {
    local node=$1 current name problem="" deadline=$((SECONDS + 60))
    if ! panel_api GET "/api/admin/nodes/${node}"; then
        warn "Could not check the backup storage: $(panel_problem)"
        return 0
    fi
    current=$(jq -c '.node | .backup_configuration // .location.backup_configuration // empty' <<< "$PANEL_RESPONSE") || return 0
    name=$(jq -r '.node.name[0:200]' <<< "$PANEL_RESPONSE") || return 0
    if [[ $BACKUP_STORAGE == "s3" && -z $S3_SECRET_KEY ]]; then
        problem="CALAGOPUS_S3_SECRET_KEY is not set"
    elif [[ $BACKUP_STORAGE == "s3" ]]; then
        info "Testing the backup storage"
        until PANEL_TIMEOUT=150 panel_api POST /api/admin/backup-configurations/test "$(s3_json "$node" "")"; do
            # In All-in-One, Wings can still be starting.
            [[ $PANEL_STATUS == 5* ]] && ((SECONDS < deadline)) || break
            sleep 2
        done
        if [[ $PANEL_STATUS != 2* ]]; then
            problem=$(panel_problem)
        elif ! jq -e '.successful' <<< "$PANEL_RESPONSE" >/dev/null; then
            problem=$(jq -r '.error // "the test failed"' <<< "$PANEL_RESPONSE" | tr '\n' ' ' | cut -c 1-300)
        elif use_backup_storage "$node" "S3 backups of $name" "$(s3_json "" "S3 backups of $name")"; then
            success "Backups of game servers are stored in $S3_BUCKET on ${S3_ENDPOINT#*://}"
            return 0
        else
            problem=$(panel_problem)
        fi
    fi
    [[ -z $problem ]] || warn "The S3 storage was not set up: $problem"
    # Without any backup storage, the Panel refuses to make backups.
    if [[ -z $current ]] && ! use_backup_storage "$node" "Backups of $name" \
        "$(jq -n --arg name "Backups of $name" '{name: $name, description: null, maintenance_enabled: false, shared: false,
            backup_disk: "local", backup_configs: {}}')"; then
        warn "Game servers on this node can't make backups yet: $(panel_problem)"
        warn "Add a backup configuration in the Panel and choose it in the node's settings"
    elif [[ -n $problem ]]; then
        warn "Add it in the Panel under Admin > Backup Configurations, then choose it in the node's settings"
    elif [[ -z $current ]]; then
        success "Backups of game servers are stored on this server"
    fi
}

# Without Proxy Mode, the Panel shows its own page at the node's address.
panel_proxy_is_off() {
    local page
    page=$(curl -fsS --max-time 15 "${PANEL_URL}/wings-proxy/$1/" 2>/dev/null) || return 1
    [[ ${page,,} == *"<html"* ]]
}

# Pair Wings with the Panel. Returns 1 if it fails.
pair_node() {
    local url code uuid attempt
    install_pairing_tools || return 1
    for ((attempt = 1; attempt <= 15; attempt++)); do
        wings_awaits_pairing && break
        if [[ -s "${INSTALL_DIR}/config/config.yml" ]]; then
            success "Wings is already paired with a Panel"
            return 0
        fi
        sleep 2
    done
    code=$(wings_pairing_code)
    [[ -n $code ]] || { warn "Could not find the pairing code in the Wings logs"; return 1; }

    url=$(wings_node_url)
    NODE_NAME=${NODE_NAME:-$(default_node_name)}
    info "Pairing Wings with the Panel at $PANEL_URL"
    uuid=$(find_node url "$url") || return 1
    if [[ -n $uuid ]]; then
        reuse_node "$uuid" || return 1
    else
        select_location || return 1
        uuid=$(create_node "$url") || return 1
    fi
    create_game_ports "$uuid"
    if [[ $WINGS_ACCESS_MODE == "proxy" ]]; then
        # Browsers reach this node through the Panel, but SFTP connects directly.
        panel_api PATCH "/api/admin/nodes/${uuid}" \
            "$(jq -n --arg url "${PANEL_URL}/wings-proxy/${uuid}/" --arg sftp "${GAME_ADDRESS:-$PUBLIC_IP}" \
                '{public_url: $url, sftp_host: $sftp}')" \
            || { warn "Could not set the node's public URL: $(panel_problem)"; return 1; }
        if panel_proxy_is_off "$uuid"; then
            warn "Wings Proxy Mode is off on the Panel, so browsers can't reach this node"
            warn "Set APP_ENABLE_WINGS_PROXY to true in the Panel's compose.yml, then run docker compose up -d there"
        fi
    fi
    panel_api POST "/api/admin/nodes/${uuid}/pair" "$(jq -n --arg code "$code" '{pairing_code: $code}')" || {
        warn "Pairing failed: $(panel_problem)"
        [[ $PANEL_STATUS == 40[13] || $PANEL_RESPONSE == *"could not reach the panel"* ]] \
            || warn "The Panel must be able to reach this node at $url"
        return 1
    }
    for ((attempt = 1; attempt <= 15; attempt++)); do
        if [[ -s "${INSTALL_DIR}/config/config.yml" ]] && ! wings_awaits_pairing && wings_responds 1; then
            success "Wings is paired with the Panel"
            set_up_backup_storage "$uuid"
            return 0
        fi
        sleep 2
    done
    warn "The Panel accepted the pairing, but Wings did not start; see: cd $INSTALL_DIR && docker compose logs --tail 100 wings"
    return 1
}

# The Panel needs the node's certificate to work first.
wait_for_node_https() {
    local attempt
    [[ -n $PANEL_URL && $WINGS_ACCESS_MODE == "caddy" ]] || return 0
    info "Waiting for HTTPS on $DOMAIN before pairing"
    for ((attempt = 1; attempt <= 12; attempt++)); do
        curl -s -o /dev/null --max-time 5 --resolve "${DOMAIN}:443:127.0.0.1" "https://${DOMAIN}/" && return 0
        sleep 5
    done
}

# Wings stays installed even if pairing fails.
pair_after_install() {
    [[ -n $PANEL_URL ]] || return 0
    if wings_is_paired; then
        success "Wings is already paired with $(wings_panel_address)"
        return 0
    fi
    if [[ -z $PANEL_API_KEY ]]; then
        # The key is not saved, so --finish has to ask for it again.
        if ! has_terminal; then
            warn "CALAGOPUS_PANEL_API_KEY is not set, so Wings was not paired; run the installer with --pair"
            return 0
        fi
        if ! panel_answers; then
            warn "Wings was not paired: $(panel_problem). Run the installer with --pair and the right --panel-url"
            return 0
        fi
        ask_panel_api_key
    fi
    if [[ $BACKUP_STORAGE == "s3" ]] && has_terminal; then ask_s3_secret_key; fi
    pair_node || warn "Wings is installed but not paired. Fix the problem above, then run the installer with --pair"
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

# Go back to the previous images.
restore_images() {
    local service
    for service in "${!UPDATE_IMAGES[@]}"; do
        # Images pinned with @sha256 cannot be tagged.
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

# "set -e" does not work in functions called from "if", so use "&&" or "|| return 1" below.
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
        # The old cache version may not be able to read a newer file.
        if [[ -f "${INSTALL_DIR}/cache/dump.rdb" ]]; then
            cp -p "${INSTALL_DIR}/cache/dump.rdb" "$partial/" || return 1
        fi
        compose exec -T db pg_dump -U panel panel </dev/null | gzip > "${partial}/database.sql.gz" || return 1
    fi
    # Rename only when complete, so half a backup is never restored.
    mv "$partial" "$UPDATE_BACKUP"
}

# restore_database FILE: restore into a separate database first, then swap the two.
restore_database() {
    local dump=$1 attempt
    compose up -d --pull never db || return 1
    for attempt in {1..30}; do
        compose exec -T db pg_isready -q -U panel -d postgres </dev/null && break
        ((attempt < 30)) || return 1
        sleep 2
    done
    compose exec -T db psql -q -U panel -d postgres -v ON_ERROR_STOP=1 \
        -c 'SET client_min_messages = warning' -c 'DROP DATABASE IF EXISTS panel_restore' -c 'CREATE DATABASE panel_restore' </dev/null \
        && gzip -dc "$dump" \
            | compose exec -T db psql -q -U panel -d panel_restore -v ON_ERROR_STOP=1 --single-transaction >/dev/null \
        && compose exec -T db psql -q -U panel -d postgres -v ON_ERROR_STOP=1 \
            -c 'SET client_min_messages = warning' -c 'DROP DATABASE IF EXISTS panel_old' \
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
        restore_database "${UPDATE_BACKUP}/database.sql.gz" || return 1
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
    # Always finish the rollback, even after Ctrl+C.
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
    local service="web" name container_id old_version new_version changed=false service_changed=false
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

    # Tag the running images so Docker keeps them for a rollback.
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
            [[ $name != "$service" ]] || service_changed=true
        fi
    done
    if ! $changed; then
        forget_rollback_images
        success "Already up to date"
        return 0
    fi

    install -d -m 700 "${INSTALL_DIR}/backups"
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
    if $service_changed && [[ $IMAGE_VARIANT == "heavy" && $new_version == "$old_version" ]]; then
        info "The Panel still shows the old version because the Heavy image must rebuild itself first; follow the progress under Admin > Extensions in the Panel"
    fi
}

DATABASE_COPY="${DATABASE_INSTALL_DIR}/data.before-update"

# Put MariaDB back as it was before the update.
rollback_database() {
    trap '' INT TERM HUP
    warn "$1; putting the previous version of MariaDB back"
    database_compose stop || true
    if [[ -d $DATABASE_COPY ]]; then
        rm -rf -- "${DATABASE_INSTALL_DIR}/data" && mv "$DATABASE_COPY" "${DATABASE_INSTALL_DIR}/data" || return 1
    fi
    rm -rf -- "${DATABASE_COPY}.partial"
    docker tag "${ROLLBACK_IMAGE}:database" "$(database_compose config --images)" \
        && database_compose up -d --pull never && database_responds 60 || return 1
    docker image rm "${ROLLBACK_IMAGE}:database" >/dev/null 2>&1 || true
    success "The previous version of MariaDB works again"
}

database_version() { in_database 'mariadbd --version' < /dev/null 2>/dev/null | grep -Eo '[0-9]+\.[0-9]+\.[0-9]+' | head -n 1 || true; }

# Returns 1 if MariaDB was not updated.
update_database() {
    local container old_version image size free
    database_is_installed || return 0
    info "Checking for a new version of MariaDB"
    if [[ -e $DATABASE_COPY ]]; then
        warn "$DATABASE_COPY is left from an interrupted update; check that the databases work, then delete it"
        return 1
    fi
    database_responds 5 || { warn "MariaDB is not running, so it was not updated; see: cd $DATABASE_INSTALL_DIR && docker compose logs --tail 50"; return 1; }
    container=$(database_compose ps -q database)
    old_version=$(database_version)
    image=$(database_compose config --images)
    docker tag "$(docker inspect -f '{{.Image}}' "$container")" "${ROLLBACK_IMAGE}:database" || return 1
    database_compose pull || { warn "Could not download the new version of MariaDB"; return 1; }
    if [[ $(docker image inspect -f '{{.Id}}' "$image") == $(docker image inspect -f '{{.Id}}' "${ROLLBACK_IMAGE}:database") ]]; then
        docker image rm "${ROLLBACK_IMAGE}:database" >/dev/null 2>&1 || true
        success "MariaDB is already up to date"
        return 0
    fi
    size=$(du -sk "${DATABASE_INSTALL_DIR}/data" | cut -f 1)
    free=$(df -Pk "$DATABASE_INSTALL_DIR" | awk 'NR == 2 {print $4}')
    if ((free < size + 262144)); then
        docker tag "${ROLLBACK_IMAGE}:database" "$image"
        warn "There is not enough disk space to copy the databases first, so MariaDB was not updated"
        return 1
    fi
    trap 'rollback_database "The update was interrupted" || true; exit 1' INT TERM HUP
    info "Updating MariaDB; databases are unavailable for a moment"
    rm -rf -- "${DATABASE_COPY}.partial"
    if ! database_compose stop || ! cp -a "${DATABASE_INSTALL_DIR}/data" "${DATABASE_COPY}.partial" \
        || ! mv "${DATABASE_COPY}.partial" "$DATABASE_COPY" || ! database_compose up -d || ! database_responds 60; then
        rollback_database "The new version of MariaDB did not start" \
            || warn "MariaDB could not be put back; the previous data is in $DATABASE_COPY, and the previous image is ${ROLLBACK_IMAGE}:database"
        trap - INT TERM HUP
        return 1
    fi
    trap - INT TERM HUP
    rm -rf -- "$DATABASE_COPY"
    docker image rm "${ROLLBACK_IMAGE}:database" >/dev/null 2>&1 || true
    success "Updated MariaDB from ${old_version:-unknown} to $(database_version)"
}

# Update Caddy if this installer set it up. An error only shows a warning.
update_caddy() {
    local old_version
    [[ -f "${INSTALL_DIR}/.installer-caddy-owned" ]] && command -v caddy >/dev/null || return 0
    info "Checking for a new version of Caddy"
    old_version=$(dpkg-query -W -f '${Version}' caddy 2>/dev/null || true)
    if ! apt_get update -qq || ! apt_get install -y -qq --only-upgrade -o Dpkg::Options::=--force-confold caddy >/dev/null; then
        warn "Could not update Caddy; try: apt-get update && apt-get install --only-upgrade caddy"
    elif [[ $(dpkg-query -W -f '${Version}' caddy 2>/dev/null || true) == "$old_version" ]]; then
        success "Caddy is already up to date"
    else
        success "Updated Caddy from $old_version to $(dpkg-query -W -f '${Version}' caddy)"
    fi
}

# ------------------------------------------------------------------------------
# Backups
# ------------------------------------------------------------------------------

# Folders replaced by --restore. build/binaries is left out, because the Panel rebuilds it.
readonly BACKUP_FOLDERS="data build/extensions build/extension-migrations build/translations"
readonly BACKUP_UNIT="/etc/systemd/system/calagopus-backup"
RESTORE_WORK=""
RESTORING_DATABASE=false
# Set if the backup has the databases of game servers.
BACKUP_MARIADB_ADDRESS=""
BACKUP_MARIADB_PORT=""
RESTORING_MARIADB=false
MARIADB_ADDED=false
PANEL_WORKED=false

# Create the script used by --backup, --restore and the backup timer.
write_backup_script() {
    local script="${INSTALL_DIR}/backup.sh" new="${INSTALL_DIR}/.backup.sh.new"
    cat > "$new" <<'EOF' || return 1
#!/usr/bin/env bash
# Created by the Calagopus installer
# Usage: backup.sh [panel|before-restore|scheduled KEEP]     Prints the path of the new backup.
set -Eeuo pipefail
umask 077
export LC_ALL=C.UTF-8
cd "$(dirname "$(readlink -f "$0")")"

fail() { printf 'Error: %s\n' "$*" >&2; exit 1; }
in_container() { docker compose exec -T "$@" < /dev/null; }

kind=${1:-panel}
keep=${2:-7}
[[ $kind == @(panel|scheduled|before-restore) ]] || fail "unknown kind of backup: $kind"
[[ $keep =~ ^[1-9][0-9]*$ ]] || fail "the number of backups to keep is not valid: $keep"
[[ $EUID -eq 0 ]] || fail "run this script as root"
install -d -m 700 backups
exec 9> backups/.lock
flock -w 3600 9 || fail "another backup or restore is still running"
# Left behind by an interrupted backup.
rm -rf -- backups/.partial.*
work=$(mktemp -d "$PWD/backups/.partial.XXXXXX")
trap 'rm -rf -- "$work"' EXIT
trap 'exit 1' INT TERM HUP

files=(compose.yml .installer.conf)
for path in .installer-state wings-config.yml data build/extensions build/extension-migrations build/translations; do
    [[ ! -e $path ]] || files+=("$path")
done
system_files=()
for path in calagopus-wings caddy/Caddyfile; do
    [[ ! -e /etc/$path ]] || system_files+=("$path")
done
# tar fails if no file follows -C.
((${#system_files[@]} == 0)) || system_files=(-C /etc "${system_files[@]}")

database_size=$(in_container db psql -U panel -d panel -At -c 'SELECT pg_database_size(current_database()) / 1024' | tr -d '\r') \
    || fail "the database is not running"
files_size=$( (du -sck -- "${files[@]}" 2>/dev/null || true) | awk 'END {print $1}')
free=$(df -Pk backups | awk 'NR == 2 {print $4}')
mariadb=/opt/calagopus-database
mariadb_size=0
if [[ -f $mariadb/compose.yml ]]; then mariadb_size=$(du -sk "$mariadb/data" | cut -f 1); fi
# Keep 256 MiB free.
needed=$((database_size + files_size + mariadb_size + 262144))
((free >= needed)) || fail "not enough disk space for a backup: it needs $((needed / 1024)) MiB, but only $((free / 1024)) MiB is free"

created=$(date -u +%Y%m%dT%H%M%SZ)
version=${PANEL_VERSION:-$(in_container web panel-rs version 2>/dev/null | grep -Eo '[0-9]+\.[0-9]+\.[0-9]+[^ ]*' | head -n 1 || true)}
mode=$(sed -n 's/^DEPLOYMENT_MODE=//p' .installer.conf)
printf 'created=%s\nversion=%s\nmode=%s\ndatabase_size=%s\n' \
    "$created" "${version:-unknown}" "${mode:-aio}" "$database_size" > "$work/backup.info"
in_container db pg_dump -U panel panel | gzip > "$work/database.sql.gz" || fail "could not save the database"
grep -q 'PostgreSQL database dump complete' <<< "$(gzip -dc "$work/database.sql.gz" | tail -n 10)" \
    || fail "the saved database is not complete"

# The databases of game servers, and their users.
extra_files=()
if [[ -f $mariadb/compose.yml ]]; then
    (cd "$mariadb" && in_container database true) 2>/dev/null || fail "MariaDB is not running; start it with: cd $mariadb && docker compose up -d"
    (cd "$mariadb" && docker compose exec -T database bash -s) <<'SCRIPT' | gzip > "$work/databases.sql.gz" || fail "could not save the databases of game servers"
set -eo pipefail
export MYSQL_PWD=$MARIADB_ROOT_PASSWORD
sql() { mariadb -u root -Nre "$1" < /dev/null; }
names=$(sql "SELECT schema_name FROM information_schema.schemata WHERE schema_name NOT IN ('mysql', 'sys', 'information_schema', 'performance_schema')")
if [[ -n $names ]]; then
    mapfile -t names <<< "$names"
    mariadb-dump -u root --single-transaction --routines --events --triggers --add-drop-database --databases "${names[@]}" < /dev/null
fi
users=$(sql "SELECT CONCAT(QUOTE(user), '@', QUOTE(host)) FROM mysql.global_priv WHERE user NOT IN ('', 'root', 'healthcheck', 'mariadb.sys', 'PUBLIC')")
while IFS= read -r user; do
    [[ -n $user ]] || continue
    create=$(sql "SHOW CREATE USER $user")
    grants=$(sql "SHOW GRANTS FOR $user")
    printf '%s;\n' "${create/#CREATE USER/CREATE OR REPLACE USER}"
    sed 's/$/;/' <<< "$grants"
done <<< "$users"
printf -- '-- Calagopus databases complete\n'
SCRIPT
    grep -qx -- '-- Calagopus databases complete' <<< "$(gzip -dc "$work/databases.sql.gz" | tail -n 1)" \
        || fail "the saved databases of game servers are not complete"
    sed -nE 's/^ *- ([0-9.]+):([0-9]+):3306$/mariadb_address=\1\nmariadb_port=\2/p' "$mariadb/compose.yml" >> "$work/backup.info"
    printf 'mariadb_size=%s\n' "$mariadb_size" >> "$work/backup.info"
    extra_files=(databases.sql.gz)
fi

# Status 1 means that a file changed while it was read, which is fine here.
status=0
tar --numeric-owner -czf "$work/backup.tar.gz" -C "$work" backup.info database.sql.gz "${extra_files[@]}" \
    -C "$PWD" "${files[@]}" "${system_files[@]}" || status=$?
((status <= 1)) || fail "could not write the backup"
if ! gzip -t "$work/backup.tar.gz" || ! tar -tzf "$work/backup.tar.gz" > /dev/null; then
    fail "the new backup is damaged"
fi
sync "$work/backup.tar.gz"
mv "$work/backup.tar.gz" "backups/${kind}-${created}.tar.gz"
printf '%s\n' "$PWD/backups/${kind}-${created}.tar.gz"

if [[ $kind == "scheduled" ]]; then
    find backups -maxdepth 1 -type f -name 'scheduled-????????T??????Z.tar.gz' | sort -r | tail -n "+$((keep + 1))" | xargs -r rm -f --
fi
EOF
    chmod 700 "$new" || return 1
    # An unchanged script keeps its date, which --check uses.
    if cmp -s "$new" "$script"; then
        rm -f "$new"
    else
        mv -f "$new" "$script"
    fi
}

set_up_backup_schedule() {
    apply_backup_schedule || warn "Could not set up the scheduled backups; try again with --backup-every $BACKUP_SCHEDULE"
}

# Turn scheduled backups on or off, as chosen. Changes nothing if they were never chosen.
apply_backup_schedule() {
    local calendar=$BACKUP_SCHEDULE delay="30min" timer="${BACKUP_UNIT}.timer" old=""
    if [[ $BACKUP_SCHEDULE != @(|off) ]]; then
        if [[ $BACKUP_SCHEDULE == *h ]]; then
            calendar="*-*-* 00/${BACKUP_SCHEDULE%h}:00:00"
            delay="5min"
        fi
        write_backup_script || return 1
        cat > "${BACKUP_UNIT}.service" <<EOF || return 1
[Unit]
Description=Scheduled backup of the Calagopus Panel
After=docker.service

[Service]
Type=oneshot
Nice=10
ExecStart=${INSTALL_DIR}/backup.sh scheduled ${BACKUP_KEEP}
EOF
        old=$(cat "$timer" 2>/dev/null || true)
        cat > "$timer" <<EOF || return 1
[Unit]
Description=Scheduled backup of the Calagopus Panel

[Timer]
OnCalendar=${calendar}
Persistent=true
RandomizedDelaySec=${delay}

[Install]
WantedBy=timers.target
EOF
        chmod 644 "${BACKUP_UNIT}.service" "$timer" && systemctl daemon-reload || return 1
        if [[ $old != "$(cat "$timer")" ]] || ! systemctl is-active --quiet calagopus-backup.timer; then
            touch "${INSTALL_DIR}/backup.sh"
            systemctl enable --quiet calagopus-backup.timer \
                && systemctl restart calagopus-backup.timer || return 1
        fi
    elif [[ $BACKUP_SCHEDULE == "off" && -f $timer ]]; then
        systemctl disable --quiet --now calagopus-backup.timer || return 1
        rm -f "${BACKUP_UNIT}.service" "$timer"
        systemctl daemon-reload || return 1
    fi
    [[ -n $BACKUP_SCHEDULE ]] || return 0
    save_setting BACKUP_SCHEDULE "$BACKUP_SCHEDULE" && save_setting BACKUP_KEEP "$BACKUP_KEEP"
}

make_backup() {
    local file
    write_backup_script
    info "Backing up the Panel; it keeps running"
    file=$("${INSTALL_DIR}/backup.sh" panel) || die "the backup was not made; see the error above"
    success "Backup saved as $file ($(du -h "$file" | cut -f 1))"
    info "It contains passwords and the encryption key, so keep it private, and copy it to another place"
    if [[ $DEPLOYMENT_MODE == "aio" ]]; then
        info "The files of your game servers are not included; back them up in the Panel"
    fi
}

backup_info() { sed -n "s/^$1=//p" <<< "$2" | head -n 1; }

# "1.10.0" is newer than "1.9.2".
version_is_newer() {
    [[ $1 != "$2" && $(printf '%s\n' "$1" "$2" | sort -V | tail -n 1) == "$1" ]]
}

# Only files and folders that a backup contains, and nothing that points outside of it.
valid_backup_paths() {
    local folders="calagopus-wings|${BACKUP_FOLDERS// /|}"
    ! grep -Eq '(^|/)\.\.(/|$)' <<< "$1" \
        && ! grep -Evq "^(backup\.info|databases?\.sql\.gz|compose\.yml|\.installer\.conf|\.installer-state|wings-config\.yml|caddy/Caddyfile|(${folders})(/.*)?)\$" <<< "$1"
}

encryption_key_line() { grep -E '^[[:space:]]*-[[:space:]]*["'\'']?APP_ENCRYPTION_KEY=' "$1"; }

# Check the backup and ask before replacing anything.
check_backup() {
    local file=$1 paths listing details created version installed mode needed free name mariadb_size=0
    [[ -f $file && -r $file ]] || die "cannot read the backup file: $file"
    info "Checking the backup"
    if ! gzip -t "$file" 2>/dev/null || ! paths=$(tar -tzf "$file" 2>/dev/null) \
        || ! listing=$(tar --numeric-owner -tvzf "$file" 2>/dev/null); then
        die "the backup is damaged or is not a .tar.gz file: $file"
    fi
    for name in backup.info database.sql.gz compose.yml .installer.conf; do
        [[ $(grep -Fxc -- "$name" <<< "$paths") == 1 ]] || die "this is not a complete Panel backup; $name is missing or present twice"
    done
    if (($(grep -Fxc -- databases.sql.gz <<< "$paths" || true) > 1)) || ! valid_backup_paths "$paths" || grep -qv '^[-dlh]' <<< "$listing"; then
        die "the backup contains unexpected files, so it was not used"
    fi
    details=$(tar -xzOf "$file" backup.info)
    created=$(backup_info created "$details")
    version=$(backup_info version "$details")
    mode=$(backup_info mode "$details")
    needed=$(backup_info database_size "$details")
    [[ $created =~ ^[0-9]{8}T[0-9]{6}Z$ && $version =~ ^[0-9A-Za-z.:+_@/-]+$ && $mode == @(aio|panel) && $needed =~ ^[0-9]{1,12}$ ]] \
        || die "the backup's details are not valid"
    if grep -Fxq databases.sql.gz <<< "$paths"; then
        BACKUP_MARIADB_ADDRESS=$(backup_info mariadb_address "$details")
        BACKUP_MARIADB_PORT=$(backup_info mariadb_port "$details")
        mariadb_size=$(backup_info mariadb_size "$details")
        validate_ipv4 "$BACKUP_MARIADB_ADDRESS" && valid_port "$BACKUP_MARIADB_PORT" && [[ $mariadb_size =~ ^[0-9]{1,12}$ ]] \
            || die "the backup's details are not valid"
        needed=$((needed + mariadb_size))
    fi
    [[ $mode == "$DEPLOYMENT_MODE" ]] \
        || die "this is a backup of \"$(mode_name "$mode")\", but \"$(mode_name "$DEPLOYMENT_MODE")\" is installed here"

    installed=$(installed_version)
    if [[ $version == "unknown" || $installed == "unknown" ]]; then
        warn "Could not compare the Panel version of the backup ($version) with the installed one ($installed)"
    elif version_is_newer "$(grep -Eo '^[0-9.]+' <<< "$version")" "$(grep -Eo '^[0-9.]+' <<< "$installed")"; then
        die "this backup is from Panel $version, but $installed is installed; update with --update first"
    fi

    # Room for the unpacked backup, its database and the safety backup, plus 256 MiB.
    needed=$((needed + $(awk '{size += $3} END {printf "%d", size / 1024}' <<< "$listing") + 262144))
    needed=$((needed + $( (cd "$INSTALL_DIR" && du -sck postgres $BACKUP_FOLDERS 2>/dev/null || true) | awk 'END {print $1}')))
    if database_is_installed; then needed=$((needed + $(du -sk "${DATABASE_INSTALL_DIR}/data" | cut -f 1))); fi
    free=$(df -Pk "$INSTALL_DIR" | awk 'NR == 2 {print $4}')
    ((free >= needed)) || die "not enough disk space to restore: it needs $((needed / 1024)) MiB, but only $((free / 1024)) MiB is free"

    info "Backup from ${created:0:4}-${created:4:2}-${created:6:2} ${created:9:2}:${created:11:2} UTC, made with Panel $version"
    if [[ $IMAGE_VARIANT != "heavy" ]] && grep -Eq '^build/extensions/.' <<< "$paths"; then
        warn "The backup has extensions, which need the Heavy image; add it with --switch-to-heavy after restoring"
    fi
    warn "This replaces the Panel's users, servers and settings. Everything added after the backup is removed from the Panel"
    if [[ $DEPLOYMENT_MODE == "aio" ]]; then
        warn "The files of your game servers are not in the backup and stay as they are"
        if [[ -n $BACKUP_MARIADB_PORT ]]; then
            warn "The databases of game servers are replaced too; stop the game servers that use them first"
        elif database_is_installed; then
            warn "The databases of game servers are not in the backup and stay as they are"
        fi
    fi
    if ! $ASSUME_YES; then
        has_terminal || die "add --yes to restore without a terminal"
        confirm_default_no "Restore this backup?" || { info "Nothing was changed"; exit 0; }
    fi
}

mode_name() { if [[ $1 == "aio" ]]; then printf 'All-in-One'; else printf 'Panel only'; fi; }

# Keep this server's compose.yml, but use the backup's encryption key.
restore_encryption_key() {
    local line key_line
    key_line=$(encryption_key_line "${RESTORE_WORK}/new/compose.yml") || return 1
    while IFS= read -r line || [[ -n $line ]]; do
        [[ ! $line =~ ^[[:space:]]*-[[:space:]]*[\"\']?APP_ENCRYPTION_KEY= ]] || line=$key_line
        printf '%s\n' "$line"
    done < "${INSTALL_DIR}/compose.yml" > "${RESTORE_WORK}/compose.yml" || return 1
    cp -p "${INSTALL_DIR}/compose.yml" "${RESTORE_WORK}/old/" \
        && mv -f "${RESTORE_WORK}/compose.yml" "${INSTALL_DIR}/compose.yml" \
        && compose config --quiet
}

# "set -e" does not work here, as in backup_before_update.
# Replace all databases of game servers and their users with those in a backup.
restore_game_databases() {
    # shellcheck disable=SC2016
    gzip -dc "$1" | in_database '{
        mariadb -u root -Nre "SELECT CONCAT(\"DROP DATABASE \`\", REPLACE(schema_name, \"\`\", \"\`\`\"), \"\`;\") FROM information_schema.schemata
            WHERE schema_name NOT IN (\"mysql\", \"sys\", \"information_schema\", \"performance_schema\")" < /dev/null
        mariadb -u root -Nre "SELECT CONCAT(\"DROP USER \", QUOTE(user), \"@\", QUOTE(host), \";\") FROM mysql.global_priv
            WHERE user NOT IN (\"\", \"root\", \"healthcheck\", \"mariadb.sys\", \"PUBLIC\")" < /dev/null
        cat
    } | mariadb -u root'
}

# Install MariaDB first if only the backup has it.
apply_mariadb_backup() {
    local database_address="" database_port=""
    [[ -n $BACKUP_MARIADB_PORT ]] || return 0
    if ! database_is_installed; then
        [[ ! -e $DATABASE_INSTALL_DIR ]] || { warn "$DATABASE_INSTALL_DIR already exists"; return 1; }
        info "Installing MariaDB for the databases in the backup"
        MARIADB_ADDED=true DATABASE_HOST="yes" DATABASE_ACCESS="local"
        [[ $BACKUP_MARIADB_ADDRESS != "0.0.0.0" ]] || DATABASE_ACCESS="public"
    fi
    start_database "$BACKUP_MARIADB_PORT" || return 1
    RESTORING_MARIADB=true
    restore_game_databases "${RESTORE_WORK}/new/databases.sql.gz"
}

apply_backup() {
    local folder
    compose stop || return 1
    apply_mariadb_backup || return 1
    for folder in $BACKUP_FOLDERS; do
        [[ -e "${INSTALL_DIR}/${folder}" || -e "${RESTORE_WORK}/new/${folder}" ]] || continue
        mkdir -p "${INSTALL_DIR}/${folder}" "${RESTORE_WORK}/new/${folder}" "${RESTORE_WORK}/old/build" \
            && mv -T "${INSTALL_DIR}/${folder}" "${RESTORE_WORK}/old/${folder}" \
            && mv -T "${RESTORE_WORK}/new/${folder}" "${INSTALL_DIR}/${folder}" || return 1
    done
    # The cache holds values from the old database.
    rm -f -- "${INSTALL_DIR}/cache/dump.rdb"
    restore_encryption_key || return 1
    RESTORING_DATABASE=true
    restore_database "${RESTORE_WORK}/new/database.sql.gz" \
        && compose up -d --pull never || return 1
    updated_service_works || { compose logs --no-color --tail 50 web >&2; return 1; }
}

rollback_mariadb() {
    if $MARIADB_ADDED; then
        database_compose down; rm -rf -- "$DATABASE_INSTALL_DIR"
    elif $RESTORING_MARIADB; then
        restore_game_databases "${RESTORE_WORK}/old/databases.sql.gz"
    fi
}

rollback_restore() {
    local path
    # Always finish the rollback, even after Ctrl+C.
    trap '' INT TERM HUP PIPE
    trap - ERR
    set +e
    ROLLBACK_LOG="${INSTALL_DIR}/backups/restore.log"
    warn "Putting the Panel back as it was; this can take a few minutes"
    compose stop
    for path in $BACKUP_FOLDERS compose.yml; do
        [[ -e "${RESTORE_WORK}/old/${path}" ]] || continue
        rm -rf -- "${INSTALL_DIR:?}/${path}"
        mv -T "${RESTORE_WORK}/old/${path}" "${INSTALL_DIR}/${path}"
    done
    rm -f -- "${INSTALL_DIR}/cache/dump.rdb"
    if { ! $RESTORING_DATABASE || restore_database "${RESTORE_WORK}/old/database.sql.gz"; } \
        && rollback_mariadb \
        && compose up -d --pull never \
        && { ! $PANEL_WORKED || updated_service_works; }; then
        rm -rf -- "$RESTORE_WORK"
        die "$1; the Panel was put back as it was"
    fi
    die "$1, and the Panel could not be put back as it was. Its data is in $RESTORE_WORK; see $ROLLBACK_LOG"
}

restore_panel() {
    local file safety version url
    file=$(realpath -- "$RESTORE_FILE" 2>/dev/null) || die "cannot read the backup file: $RESTORE_FILE"
    compose config --quiet
    [[ $(encryption_key_line "${INSTALL_DIR}/compose.yml" | wc -l) == 1 ]] \
        || die "expected exactly one APP_ENCRYPTION_KEY entry in compose.yml"
    check_backup "$file"

    install -d -m 700 "${INSTALL_DIR}/backups"
    RESTORE_WORK=$(mktemp -d "${INSTALL_DIR}/backups/restore.XXXXXX")
    trap 'rm -rf -- "$RESTORE_WORK"; die "the restore was interrupted; nothing was changed"' INT TERM HUP
    mkdir "${RESTORE_WORK}/new" "${RESTORE_WORK}/old"
    if ! tar --numeric-owner -xzf "$file" -C "${RESTORE_WORK}/new" || [[ -L "${RESTORE_WORK}/new/data" ]] \
        || [[ $(encryption_key_line "${RESTORE_WORK}/new/compose.yml" | wc -l) != 1 ]] \
        || ! grep -q 'PostgreSQL database dump complete' <<< "$(gzip -dc "${RESTORE_WORK}/new/database.sql.gz" | tail -n 10)" \
        || { [[ -n $BACKUP_MARIADB_PORT ]] && ! grep -qx -- '-- Calagopus databases complete' \
            <<< "$(gzip -dc "${RESTORE_WORK}/new/databases.sql.gz" | tail -n 1)"; }; then
        rm -rf -- "$RESTORE_WORK"
        die "the backup is not complete; nothing was changed"
    fi

    version=$(installed_version)
    if panel_responds 3; then PANEL_WORKED=true; fi
    if sftp_responds 1; then UPDATE_HAD_SFTP=true; fi
    write_backup_script
    trap 'rollback_restore "the restore was interrupted"' INT TERM HUP
    info "Stopping the Panel and backing up its current data"
    if ! compose stop web || ! compose up -d --pull never db \
        || ! safety=$(PANEL_VERSION=$version "${INSTALL_DIR}/backup.sh" before-restore) \
        || ! tar -xzf "$safety" -C "${RESTORE_WORK}/old" database.sql.gz \
        || { database_is_installed && ! tar -xzf "$safety" -C "${RESTORE_WORK}/old" databases.sql.gz; }; then
        rollback_restore "the current data could not be backed up, so nothing was restored"
    fi
    # Keep the scheduled backup waiting until the restore is done.
    exec 9> "${INSTALL_DIR}/backups/.lock"
    flock 9

    info "Restoring the backup"
    if ! apply_backup; then
        rollback_restore "the backup could not be restored"
    fi
    trap - INT TERM HUP
    rm -rf -- "$RESTORE_WORK"
    if $MARIADB_ADDED; then
        save_setting DATABASE_HOST yes
        save_setting DATABASE_ACCESS "$DATABASE_ACCESS"
    fi
    if [[ -n $BACKUP_MARIADB_PORT && $(database_setting 2) != "$BACKUP_MARIADB_PORT" ]]; then
        warn "MariaDB now uses port $(database_setting 2) instead of $BACKUP_MARIADB_PORT; change it in the Panel under Admin > Database Hosts"
    fi
    success "The backup was restored. Log in with an account from the backup"
    info "To undo this, run the installer with --restore $safety"
    url=$(compose exec -T db psql -U panel -d panel -At -c "SELECT value FROM settings WHERE key = 'app::url'" </dev/null 2>/dev/null | tr -d '\r' || true)
    if [[ -n $url && ${url%/} != "$(panel_url)" ]]; then
        warn "The backup was made for $url, but this Panel is at $(panel_url); change the URL under Admin > Settings, and any old addresses under Admin > Nodes and Admin > Database Hosts"
    fi
    run_checks 12 || die "the backup was restored, but some checks failed; see the warnings above"
}

# ------------------------------------------------------------------------------
# Completion summaries
# ------------------------------------------------------------------------------

print_panel_summary() {
    local panel_url deployment_name variant_name notes=""
    if [[ $ACCESS_MODE == "domain" ]]; then
        panel_url="https://${DOMAIN}"
    else
        panel_url="http://${PUBLIC_IP}:8000"
    fi
    [[ $DEPLOYMENT_MODE == "aio" ]] && deployment_name="All-in-One Panel + Wings" || deployment_name="standalone Panel"
    [[ $IMAGE_VARIANT == "heavy" ]] && variant_name="Heavy (extensions enabled)" || variant_name="Basic (no extension builds)"
    [[ $DEPLOYMENT_MODE != "aio" ]] || notes+=$'\n'"${GREEN}SFTP port:${RESET}    ${SFTP_PORT:-2022}"
    [[ $REQUIRE_2FA != "yes" ]] || notes+=$'\n'"${GREEN}First login:${RESET}  Set up two-factor authentication with an authenticator app"
    [[ $BACKUP_SCHEDULE == @(|off) ]] \
        || notes+=$'\n'"${GREEN}Backups:${RESET}      Panel $(backup_schedule_text "$BACKUP_SCHEDULE"), in ${INSTALL_DIR}/backups; copy them to another place too"

    if [[ -n $TEST_SERVER_ADDRESS ]]; then
        notes+=$'\n'"${GREEN}Test server:${RESET}  ${SERVER_NAME}, at ${TEST_SERVER_ADDRESS}; open it in the Panel to follow its installation"
    fi
    [[ $DATABASE_HOST != "yes" ]] || notes+=$'\n'"${GREEN}Databases:${RESET}    MariaDB, in ${DATABASE_INSTALL_DIR}"

    cat <<EOF

${BLUE}${BOLD}================================================================${RESET}
${GREEN}${BOLD}Calagopus - ${deployment_name}, has finished installing.${RESET}

${GREEN}Panel:${RESET}        ${panel_url}
${GREEN}Install dir:${RESET}  ${INSTALL_DIR}
${GREEN}Image:${RESET}        ${variant_name}${notes}

${GREEN}Useful commands:${RESET}
  cd ${INSTALL_DIR} && docker compose ps
  cd ${INSTALL_DIR} && docker compose logs --tail 100 web db cache
${BLUE}${BOLD}================================================================${RESET}

EOF
}

print_wings_summary() {
    local pairing_label="Pairing code:" pairing_value node_address access_note
    if [[ -s "${INSTALL_DIR}/config/config.yml" ]]; then
        pairing_label="Paired with: "
        pairing_value=$(wings_panel_address)
    else
        pairing_value=$(wings_pairing_code)
        pairing_value=${pairing_value:-"not available yet; check the Wings logs"}
    fi
    node_address=$(wings_node_url)
    if [[ $WINGS_ACCESS_MODE == "caddy" ]]; then
        access_note="Direct HTTPS through Caddy"
    else
        access_note="Through the Panel (Wings Proxy Mode)"
    fi

    cat <<EOF

${BLUE}${BOLD}================================================================${RESET}
${GREEN}${BOLD}Calagopus - Standalone Wings, has finished installing.${RESET}

${GREEN}Panel node URL:${RESET}  ${node_address}
${GREEN}Public access:${RESET}   ${access_note}
${GREEN}${pairing_label}${RESET}    ${pairing_value}
${GREEN}SFTP port:${RESET}       ${SFTP_PORT:-2022}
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

save_heavy_variant() {
    [[ ! -f $CONFIG_FILE ]] || save_setting IMAGE_VARIANT heavy
}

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
            # An interrupted switch may have left the Panel stopped.
            if ! (cd "$INSTALL_DIR" && docker compose up -d) || ! panel_responds 90; then
                die "the heavy image did not start; see: cd $INSTALL_DIR && docker compose logs --tail 100 web"
            fi
            save_heavy_variant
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

    save_heavy_variant
    success "Switched $current_tag to $heavy_tag; backup saved at $backup"
    (cd "$INSTALL_DIR" && docker compose ps)
}

# ------------------------------------------------------------------------------
# Menu for a server that already has an installation
# ------------------------------------------------------------------------------

# The options for the chosen action.
MENU_OPTIONS=()

# saved_setting DIRECTORY NAME: an empty setting is saved as two quotes.
saved_setting() { sed -n "s/^$2=//p" "$1/.installer.conf" 2>/dev/null | tail -n 1 | sed "s/^''\$//"; }

is_installed() { [[ -f "$1/.installer.conf" ]]; }

is_published() { [[ -f "$1/compose.yml" && $(cat "$1/.installer-state" 2>/dev/null || true) == "published" ]]; }

show_menu() {
    local panel=false wings=false panel_only="" wings_only="" schedule answer index
    local -a labels=() actions=()
    if is_installed "$PANEL_INSTALL_DIR"; then panel=true; fi
    if is_installed "$WINGS_INSTALL_DIR"; then wings=true; fi
    # With both on one server, most actions need to know which one is meant.
    if $panel && $wings; then panel_only=" --panel-only" wings_only=" --wings-only"; fi

    if $panel && ! is_published "$PANEL_INSTALL_DIR"; then
        labels+=("Finish installing the Panel") actions+=("--finish$panel_only")
    elif $panel; then
        schedule=$(saved_setting "$PANEL_INSTALL_DIR" BACKUP_SCHEDULE)
        labels+=("Update the Panel" "Check the Panel" "Back up the Panel now" "Restore a Panel backup")
        actions+=("--update$panel_only" "--check$panel_only" "--backup" "restore")
        if [[ $schedule == @(|off) ]]; then
            labels+=("Turn on scheduled Panel backups")
        else
            labels+=("Change the scheduled Panel backups (now $(backup_schedule_text "$schedule"))")
        fi
        actions+=("schedule")
        if [[ $(saved_setting "$PANEL_INSTALL_DIR" IMAGE_VARIANT) != "heavy" ]]; then
            labels+=("Switch to the Heavy image, for extensions") actions+=("--switch-to-heavy")
        fi
    fi
    if $wings && ! is_published "$WINGS_INSTALL_DIR"; then
        labels+=("Finish installing Wings") actions+=("--finish$wings_only")
    elif $wings; then
        labels+=("Update Wings" "Check Wings") actions+=("--update$wings_only" "--check$wings_only")
        if ! INSTALL_DIR=$WINGS_INSTALL_DIR wings_is_paired; then
            labels+=("Pair Wings with a Panel") actions+=("--pair")
        fi
    fi
    if ! $panel; then
        labels+=("Install the Panel on this server too") actions+=("--panel-only")
    elif ! $wings && [[ $(saved_setting "$PANEL_INSTALL_DIR" DEPLOYMENT_MODE) == "panel" ]]; then
        labels+=("Install Wings on this server too") actions+=("--wings-only")
    fi
    labels+=("Exit") actions+=("exit")

    while true; do
        printf 'There is already a Calagopus installation here. What do you want to do?\n'
        for index in "${!labels[@]}"; do
            printf ' %2d) %s\n' $((index + 1)) "${labels[index]}"
        done
        while true; do
            read_terminal -r -p "Selection: " answer
            answer=$(clean_input "$answer")
            answer=${answer%[.)]}
            [[ ! $answer =~ ^[1-9][0-9]?$ ]] || ((answer > ${#labels[@]})) || break
            warn "Choose one of the numbers above."
        done
        case "${actions[answer - 1]}" in
            exit) exit 0 ;;
            restore) choose_backup && return 0 ;;
            schedule) choose_backup_schedule; return 0 ;;
            *) read -r -a MENU_OPTIONS <<< "${actions[answer - 1]}"; return 0 ;;
        esac
    done
}

# Status 1 means to go back to the menu.
choose_backup() {
    local answer file name time kind index
    local -a files=()
    # Newest first, by the time in the name.
    mapfile -t files < <(find "${PANEL_INSTALL_DIR}/backups" -maxdepth 1 -type f -regextype posix-extended \
        -regex '.*/(panel|scheduled|before-restore)-[0-9]{8}T[0-9]{6}Z\.tar\.gz' -printf '%f\n' 2>/dev/null \
        | sed -E 's/^(.*)-([0-9]{8}T[0-9]{6}Z)/\2 \1-\2/' | sort -r | head -n 15 | cut -d ' ' -f 2)
    if ((${#files[@]})); then
        printf 'Which backup do you want to restore?\n'
        for index in "${!files[@]}"; do
            name=${files[index]%.tar.gz}
            time=${name##*-}
            case "$name" in
                scheduled-*) kind="scheduled" ;;
                before-restore-*) kind="made before a restore" ;;
                *) kind="made by hand" ;;
            esac
            printf ' %2d) %s-%s-%s %s:%s UTC, %s (%s)\n' $((index + 1)) "${time:0:4}" "${time:4:2}" "${time:6:2}" \
                "${time:9:2}" "${time:11:2}" "$kind" "$(du -h "${PANEL_INSTALL_DIR}/backups/${files[index]}" | cut -f 1)"
        done
        printf 'You can also type the path of another backup file.\n'
    else
        printf 'There are no backups in %s/backups. Type the path of a backup file.\n' "$PANEL_INSTALL_DIR"
    fi
    while true; do
        read_terminal -r -p "Backup (- to go back): " answer
        answer=$(clean_input "$answer")
        [[ $answer != "-" ]] || return 1
        if [[ $answer =~ ^[1-9][0-9]?$ ]] && ((answer <= ${#files[@]})); then
            file="${PANEL_INSTALL_DIR}/backups/${files[answer - 1]}"
        else
            file=${answer/#\~\//${HOME:-/root}/}
        fi
        if [[ -f $file ]]; then
            MENU_OPTIONS=(--restore "$file")
            return 0
        fi
        warn "That file does not exist."
    done
}

choose_backup_schedule() {
    PREVIOUS[backup_schedule]=$(saved_setting "$PANEL_INSTALL_DIR" BACKUP_SCHEDULE)
    [[ ${PREVIOUS[backup_schedule]} != "off" ]] || PREVIOUS[backup_schedule]=""
    PREVIOUS[backup_keep]=$(saved_setting "$PANEL_INSTALL_DIR" BACKUP_KEEP)
    prompt_backup_schedule
    MENU_OPTIONS=(--backup-every "$BACKUP_SCHEDULE")
    [[ $BACKUP_SCHEDULE == "off" ]] || MENU_OPTIONS+=(--backup-keep "$BACKUP_KEEP")
}

# ------------------------------------------------------------------------------
# Main installer flow
# ------------------------------------------------------------------------------

main() {
    local database_updated=true
    parse_options "$@"
    [[ $EUID -eq 0 ]] || die "run this installer as root (for example: sudo bash install.sh)"
    print_banner

    # Run without options on a server that already has an installation.
    if (($# == 0)) && has_terminal && { is_installed "$PANEL_INSTALL_DIR" || is_installed "$WINGS_INSTALL_DIR"; }; then
        show_menu
        set -- "${MENU_OPTIONS[@]}"
        parse_options "$@"
    fi

    if $PAIR_ONLY; then
        if $UPDATE || $CHECK_ONLY || $FINISH_ONLY || $SWITCH_TO_HEAVY; then
            die "--pair cannot be combined with --update, --check, --finish or --switch-to-heavy"
        fi
        [[ -z $DEPLOYMENT_MODE || $DEPLOYMENT_MODE == "wings" ]] \
            || die "--pair applies only to standalone Wings; All-in-One is already paired"
        DEPLOYMENT_MODE="wings"
        load_installation
        if wings_is_paired; then
            success "Wings is already paired with $(wings_panel_address)"
            return
        fi
        prompt_pairing_inputs
        pair_node || exit 1
        run_checks 3 || exit 1
        return
    fi

    if $BACKUP || [[ -n $RESTORE_FILE ]]; then
        DEPLOYMENT_MODE=${DEPLOYMENT_MODE:-panel}
        [[ -f "${PANEL_INSTALL_DIR}/compose.yml" ]] || die "no Panel is installed here; to restore a backup, install the Panel first"
        load_installation
        if $BACKUP; then
            make_backup
        else
            restore_panel
        fi
        return
    fi

    # Used alone with an installed Panel, these options only change this setting.
    if [[ -n $BACKUP_SCHEDULE$BACKUP_KEEP && -f "${PANEL_INSTALL_DIR}/compose.yml" ]] \
        && (($# == (${#BACKUP_SCHEDULE} > 0) * 2 + (${#BACKUP_KEEP} > 0) * 2)); then
        DEPLOYMENT_MODE="panel"
        load_installation
        apply_backup_schedule || die "could not change the scheduled backups"
        if [[ $BACKUP_SCHEDULE == "off" ]]; then
            success "Scheduled backups are off; existing backups were kept"
        else
            success "The Panel is backed up $(backup_schedule_text "$BACKUP_SCHEDULE"); the newest $BACKUP_KEEP are kept in ${INSTALL_DIR}/backups"
        fi
        return
    fi

    if $UPDATE || $CHECK_ONLY; then
        if $FINISH_ONLY || $SWITCH_TO_HEAVY || { $UPDATE && $CHECK_ONLY; }; then
            die "use only one of --update, --check, --finish and --switch-to-heavy"
        fi
        load_installation
        if $UPDATE; then
            check_host
            update_installation
            update_database || database_updated=false
            update_caddy
            set_up_backup_schedule
            run_checks 12 || die "the update finished, but some checks failed; see the warnings above"
            $database_updated || die "everything else was updated, but MariaDB was not; see the warning above"
        else
            # Retry in case a container has just restarted.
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
            wait_for_node_https
            pair_after_install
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
        set_up_backup_schedule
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
        prompt_sftp_port
        if [[ $DEPLOYMENT_MODE == "wings" ]]; then
            prompt_pairing_inputs
        else
            prompt_admin_inputs
            if [[ $DEPLOYMENT_MODE == "aio" ]]; then
                prompt_node_limits
                prompt_game_ports
                prompt_backup_storage
                prompt_database_host
            fi
            prompt_eggs
            prompt_test_server
            prompt_mail
            prompt_two_factor
            prompt_backup_schedule
        fi
        prompt_swap
        check_install_target
        check_ports_free
        check_domain_free
        confirm_install && break
        start_editing
    done
    set_up_swap
    install_prerequisites
    install -d -m 700 "$INSTALL_DIR"
    write_config
    if [[ $DEPLOYMENT_MODE == "wings" ]]; then
        prepare_wings_stack
        wait_for_wings
        publish_wings
        wait_for_node_https
        pair_after_install
        run_post_install_checks
        print_wings_summary
        return
    fi

    prepare_panel_stack
    wait_for_panel
    bootstrap_admin
    publish_panel
    set_up_backup_schedule
    run_post_install_checks
    print_panel_summary
}

main "$@"