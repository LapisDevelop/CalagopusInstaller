#!/usr/bin/env bash
# Tests for how install.sh cleans up and checks what the user types.
# Usage: bash tests/test-inputs.sh      Installs nothing and needs no root.
set -uo pipefail

script="$(dirname "${BASH_SOURCE[0]}")/../install.sh"
# Load the functions without starting the installer (the last line runs main).
# shellcheck disable=SC1090
source <(tr -d '\r' < "$script" | sed '/^main "\$@"$/d')
trap - ERR
set +e

passed=0 failed=0

report() {
    if [[ $1 == true ]]; then
        passed=$((passed + 1))
    else
        failed=$((failed + 1))
        printf 'FAIL  %s\n' "$2"
    fi
}

# becomes FUNCTION INPUT EXPECTED
becomes() {
    local actual ok=false
    actual=$("$1" "$2")
    [[ $actual == "$3" ]] && ok=true
    report $ok "$(printf '%s %q gave %q, expected %q' "$1" "$2" "$actual" "$3")"
}

accepts() {
    local check=$1 value ok
    shift
    for value in "$@"; do
        ok=false; "$check" "$value" && ok=true
        report $ok "$(printf '%s should accept %q' "$check" "${value:0:80}")"
    done
}

rejects() {
    local check=$1 value ok
    shift
    for value in "$@"; do
        ok=true; "$check" "$value" && ok=false
        report $ok "$(printf '%s should reject %q' "$check" "${value:0:80}")"
    done
}

# option_error EXPECTED_TEXT OPTIONS...
option_error() {
    local expected=$1 output ok=false
    shift
    output=$( (parse_options "$@") 2>&1) || [[ $output == *"$expected"* ]] && ok=true
    [[ $output == *"$expected"* ]] || ok=false
    report $ok "$(printf 'options %s gave %q, expected an error with %q' "$*" "$output" "$expected")"
}

# option_sets VARIABLE EXPECTED OPTIONS...
option_sets() {
    local variable=$1 expected=$2 actual ok=false
    shift 2
    actual=$(parse_options "$@" 2>&1; printf '%s' "${!variable}")
    [[ $actual == "$expected" ]] && ok=true
    report $ok "$(printf 'options %s set %s to %q, expected %q' "$*" "$variable" "$actual" "$expected")"
}

repeat() { printf "%*s" "$2" '' | tr ' ' "$1"; }

# --- Spaces, quotes and Windows line endings ---
becomes trim '  a b  ' 'a b'
becomes trim $'\t a \r\n' 'a'
becomes trim '   ' ''
becomes clean_input '"x"' 'x'
becomes clean_input "'x'" 'x'
becomes clean_input '<x>' 'x'
becomes clean_input ' " x " ' 'x'
becomes clean_input '"x' '"x'
becomes clean_input "\"x'" "\"x'"
becomes clean_input '"' '"'
becomes clean_input '' ''

# --- Domains: --domain and the domain questions ---
for value in panel.example.com https://panel.example.com http://panel.example.com HTTPS://Panel.Example.COM \
    https://panel.example.com/ https://panel.example.com/admin/nodes panel.example.com/ //panel.example.com \
    panel.example.com:443 https://panel.example.com:8443/a?b=c#d 'panel.example.com?x=1' 'panel.example.com#top' \
    https://user:pass@panel.example.com panel.example.com. panel.example.com.. ' panel.example.com ' \
    $'panel.example.com\r' '"https://panel.example.com"' '<https://panel.example.com>' 'panel.example.com\path' \
    ftp://panel.example.com; do
    becomes normalize_domain "$value" panel.example.com
done
becomes normalize_domain '' ''
becomes normalize_domain 'https://' ''
accepts valid_domain example.com panel.example.com a-b.example.com 1.example.com xn--mnchen-3ya.de panel.xn--e1afmkfd.xn--p1ai "$(repeat a 63).com"
rejects valid_domain '' localhost example 'exa mple.com' -a.example.com a-.example.com example.c example.123 example.xn-- example.xn--a- \
    a..example.com .example.com 203.0.113.10 'a_b.example.com' '*.example.com' "$(repeat a 64).com" \
    "$(repeat a 60).$(repeat a 60).$(repeat a 60).$(repeat a 60).$(repeat a 10).com" $'example.com\nx' 'example.com;id' '$(id).com'

# A mistyped scheme must be refused, not turned into some other domain.
for value in https:/panel.example.com https//panel.example.com http:panel.example.com; do
    rejects valid_domain "$(normalize_domain "$value")"
    rejects valid_panel_url "$(normalize_panel_url "$value")"
done

# --- IPv4 addresses: --public-ip ---
becomes normalize_ipv4 203.0.113.10 203.0.113.10
becomes normalize_ipv4 http://203.0.113.10:8000/ 203.0.113.10
becomes normalize_ipv4 ' 203.0.113.10 ' 203.0.113.10
becomes normalize_ipv4 010.000.008.009 10.0.8.9
becomes normalize_ipv4 203.0.113.10/24 203.0.113.10
accepts validate_ipv4 0.0.0.0 203.0.113.10 255.255.255.255
rejects validate_ipv4 '' 256.1.1.1 1.2.3 1.2.3.4.5 1.2.3.x 1.2.3.-4 '1.2.3.4 ' 1.2.3.1000 ::1 example.com
accepts is_private_ipv4 10.0.0.1 127.0.0.1 172.16.0.1 172.31.255.1 192.168.1.1 169.254.1.1
rejects is_private_ipv4 172.15.0.1 172.32.0.1 192.169.1.1 11.0.0.1 203.0.113.10

# --- Panel address for pairing: --panel-url. ---
for value in panel.example.com https://panel.example.com HTTPS://Panel.Example.com https://panel.example.com/ \
    https://panel.example.com/admin/nodes 'panel.example.com/?a=b#c' ' "https://panel.example.com" ' \
    '<https://panel.example.com>' https://user:pass@panel.example.com //panel.example.com \
    panel.example.com. https://panel.example.com./ $'https://panel.example.com\r'; do
    becomes normalize_panel_url "$value" https://panel.example.com
done
becomes normalize_panel_url http://panel.example.com http://panel.example.com
becomes normalize_panel_url HTTP://203.0.113.10:8000/admin http://203.0.113.10:8000
becomes normalize_panel_url panel.example.com:8443 https://panel.example.com:8443
becomes normalize_panel_url panel.example.com.:8443 https://panel.example.com:8443
becomes normalize_panel_url '' https://
accepts valid_panel_url https://panel.example.com http://203.0.113.10:8000 https://a.example.com:1 https://a.example.com:65535
rejects valid_panel_url '' https:// http://localhost https://a.example.com:0 https://a.example.com:65536 https://a.example.com:x \
    https://a.example.com: https://256.1.1.1 'https://a b.example.com' https://a.example.com/x panel.example.com 'https://a.example.com"'

# --- Deployment mode: --mode ---
for value in aio AIO all-in-one AllInOne all ' "aio" '; do becomes normalize_mode "$value" aio; done
for value in panel PANEL panel-only; do becomes normalize_mode "$value" panel; done
for value in wings Wings wings-only node; do becomes normalize_mode "$value" wings; done
becomes normalize_mode other other

# --- Administrator ---
becomes normalize_admin_username ' @admin ' admin
becomes normalize_admin_username Admin Admin
accepts valid_admin_username abc admin_1 "$(repeat a 15)"
rejects valid_admin_username '' ab "$(repeat a 16)" 'a b' a-b a.b 'admin;'
becomes normalize_admin_email ' Admin@Example.COM ' Admin@example.com
becomes normalize_admin_email mailto:admin@example.com admin@example.com
becomes normalize_admin_email 'MAILTO: admin@example.com.' admin@example.com
becomes normalize_admin_email '<admin@example.com>' admin@example.com
becomes normalize_admin_email admin admin
accepts valid_admin_email a@example.com first.last+tag@example.com "o'neil@example.com" "$(repeat a 64)@example.com"
rejects valid_admin_email '' admin admin@ @example.com a@b@example.com 'a b@example.com' a@-example.com a@example..com "$(repeat a 65)@example.com"
accepts valid_admin_name '' "Anne-Marie O'Neil" "$(repeat a 255)"
rejects valid_admin_name "$(repeat a 256)" $'a\nb'
accepts valid_admin_password 12345678 'spaces and $ymbols "ok"' "$(repeat a 512)"
rejects valid_admin_password '' 1234567 "$(repeat a 513)"

# --- Node name, location and limits ---
accepts valid_panel_name abc 'Frankfurt 1' "$(repeat a 255)"
rejects valid_panel_name '' ab "$(repeat a 256)" $'abc\ndef'
for value in 80 80% '80 %' ' 80 ' '"80%"'; do becomes normalize_percent "$value" 80; done
accepts valid_percent 1 9 10 90 99 100
rejects valid_percent '' 0 101 999 1000 -5 08 5.5 abc '80%%' '8 0'

# --- Swap size ---
for value in 2 2G 2gb '2 GB' '2 GiB' ' "2" '; do becomes normalize_swap_size "$value" 2; done
accepts valid_swap_size 0 1 2 10 64
rejects valid_swap_size '' 65 100 -1 02 1.5 abc '2 2' 512M

# --- Game ports and address ---
becomes normalize_game_ports ' 25565 - 25600, 30000 ' 25565-25600,30000
becomes normalize_game_ports '25565 25566;25567,' 25565,25566,25567
becomes normalize_game_ports '25565–25600' 25565-25600
for value in - none None no ' "-" '; do becomes normalize_game_ports "$value" none; done
accepts valid_game_ports none 1024 65535 25565-25600 25565-25565 25565-25600,30000 2020-2021 8001-8079
rejects valid_game_ports '' 0 80 1023 65536 99999 25600-25565 25565- -25565 25565,,25566 25565-25566-25567 \
    2019 2022 8000 8080 2000-3000 7000-9000 25565,8080 025565 abc '25565;id' $'25565\n1'
becomes normalize_game_address ' https://Play.Example.com:25565/ ' play.example.com
becomes normalize_game_address 203.0.113.010 203.0.113.10
accepts valid_game_address 203.0.113.10 play.example.com
rejects valid_game_address '' localhost 256.1.1.1 'a b.example.com'

# --- SFTP port ---
accepts valid_sftp_port 1024 2022 2222 65535
rejects valid_sftp_port '' 0 22 1023 2019 8000 8080 65536 02222 -1 abc '22 22' 2222x $'2222\n1'
SFTP_PORT=2222
accepts valid_game_ports 2022 2000-2018
rejects valid_game_ports 2222 2200-2300
SFTP_PORT=""

# --- Mail ---
for value in smtp.example.com smtps://Smtp.Example.com:465 ' "smtp.example.com" ' smtp.example.com:587; do
    becomes normalize_smtp_host "$value" smtp.example.com
done
for value in - none No; do becomes normalize_smtp_host "$value" none; done
accepts valid_smtp_host none smtp.example.com 203.0.113.10
rejects valid_smtp_host '' localhost 256.1.1.1 'a b.example.com' 'smtp.example.com;id'
becomes smtp_host_port smtp.example.com ''
becomes smtp_host_port ' smtps://smtp.example.com:465/ ' 465
becomes smtp_host_port smtp.example.com:99999 ''
accepts valid_port 1 25 465 587 65535
rejects valid_port '' 0 65536 99999 0587 -1 abc '5 87'
for value in 1 '1)' STARTTLS start_tls; do becomes normalize_smtp_security "$value" starttls; done
for value in 2 tls SSL 'SSL/TLS'; do becomes normalize_smtp_security "$value" tls; done
for value in 3 none - no; do becomes normalize_smtp_security "$value" none; done
accepts valid_smtp_security starttls tls none
rejects valid_smtp_security '' 4 plain
accepts valid_smtp_username user user@example.com 'a:b "c"' "$(repeat a 255)"
rejects valid_smtp_username '' "$(repeat a 256)" $'a\nb'
becomes default_smtp_security 465 tls
becomes default_smtp_security 587 starttls
# sender USERNAME DOMAIN EXPECTED
sender() {
    SMTP_USERNAME=$1 DOMAIN=$2 ADMIN_EMAIL=admin@example.com
    becomes default_smtp_from '' "$3"
    SMTP_USERNAME="" DOMAIN="" ADMIN_EMAIL=""
}
sender mail@example.com panel.example.com mail@example.com
sender apikey panel.example.com noreply@panel.example.com
sender '' '' admin@example.com

SMTP_HOST=nonesuch.example.com; remember_smtp
[[ ${PREVIOUS[smtp_host]} == nonesuch.example.com ]] && ok=true || ok=false
report $ok 'a mail server starting with "none" should be kept'
SMTP_HOST=none; remember_smtp
[[ ${PREVIOUS[smtp_host]} == - ]] && ok=true || ok=false
report $ok 'no mail server should be kept as -'
PREVIOUS=()

# --- Saved settings of an unfinished or finished installation ---
# loads STATE SAVED_SETTINGS VARIABLE EXPECTED OPTIONS...
loads() {
    local state=$1 saved=$2 variable=$3 expected=$4 actual ok=false directory
    shift 4
    directory=$(mktemp -d)
    printf '%s\n' "$state" > "$directory/state"
    printf 'DEPLOYMENT_MODE=aio\nIMAGE_VARIANT=basic\nACCESS_MODE=ip\nPUBLIC_IP=203.0.113.10\n%s\n' "$saved" > "$directory/conf"
    touch "$directory/compose.yml"
    actual=$(
        set_install_paths() { INSTALL_DIR=$directory CONFIG_FILE=$directory/conf STATE_FILE=$directory/state; }
        set_install_paths
        parse_options "$@"
        load_config 2>&1
        printf '%s' "${!variable}"
    )
    [[ $actual == *"$expected" && ( -n $expected || -z $actual ) ]] && ok=true
    report $ok "$(printf 'loading %q with %s gave %q, expected %q' "$saved" "$*" "$actual" "$expected")"
    rm -rf "$directory"
}
loads published '' SFTP_PORT ''
loads published 'SFTP_PORT=2222' SFTP_PORT 2222
loads published '' SFTP_PORT 'only to new installations' --sftp-port 3000
loads published 'SFTP_PORT=2222' SFTP_PORT 'only to new installations' --sftp-port 2022
loads published 'REQUIRE_2FA=no' REQUIRE_2FA $'Admin > Settings\nno' --require-2fa
loads published '' REQUIRE_2FA $'Admin > Settings' --require-2fa
loads private 'REQUIRE_2FA=no' REQUIRE_2FA yes --require-2fa
loads private $'SMTP_PORT=587\nSMTP_SECURITY=starttls' SMTP_SECURITY '' --smtp-port 465
loads private $'SMTP_PORT=587\nSMTP_SECURITY=starttls' SMTP_SECURITY starttls
loads private 'SFTP_PORT=2222' GAME_PORTS 'without 2019, 2222, 8000 and 8080, e.g., 25565-25600,30000' --game-ports 2222

# --- Eggs ---
all_eggs=${EGG_COLLECTIONS// /,}
for value in 1 '1)' games Game ' "Games" '; do becomes normalize_egg_repos "$value" games; done
for value in '1,3' '1 3' '1; 3' 'Games, Generic' 'games,generic,games'; do becomes normalize_egg_repos "$value" games,generic; done
for value in all ALL 'all,1' 1,2,3,4,5,6,7,8,9,10,11,12,13; do
    [[ $(normalize_egg_repos "$value" | tr , '\n' | sort) == "$(tr , '\n' <<< "$all_eggs" | sort)" ]] && ok=true || ok=false
    report $ok "normalize_egg_repos $value should give every collection"
done
for value in - no None; do becomes normalize_egg_repos "$value" none; done
becomes normalize_egg_repos '' ''
becomes normalize_egg_repos 13 pelican-storage
for value in https://github.com/Owner/Eggs github.com/Owner/Eggs HTTPS://GitHub.com/Owner/Eggs.git http://www.github.com/Owner/Eggs/ \
    https://github.com/Owner/Eggs/tree/main/games 'https://github.com/Owner/Eggs?tab=readme#top'; do
    becomes normalize_egg_repos "$value" https://github.com/Owner/Eggs
done
becomes normalize_egg_repos '4, https://gitlab.com/a/b/eggs.git' pelican-minecraft,https://gitlab.com/a/b/eggs.git
accepts valid_egg_repos none games generic games,pelican-voice "$all_eggs" https://github.com/a/b games,https://git.example.com:8443/a/b.git
for value in '' 0 14 99 minecraft 'games,none' 'none,games' 'minecraft,all' 'none,all' 'all,none' '*' '?' 'games;id' '$(id)' \
    https://github.com https://github.com/owner ssh://git@github.com/a/b git@github.com:a/b https://user:pass@github.com/a/b \
    ftp://example.com/a 'https://example.com/a$b' 'https://example.com/*' https://localhost/a; do
    rejects valid_egg_repos "$(normalize_egg_repos "$value")"
done
rejects valid_egg_repos games, ,games games,,generic $'games\ngeneric'
becomes normalize_eggs ' Paper ,, Velocity ; ' Paper,Velocity
becomes normalize_eggs '"Paper", "Velocity"' Paper,Velocity
becomes normalize_eggs '"Paper, Valheim  BepINex"' 'Paper,Valheim BepINex'
becomes normalize_eggs "Don't Starve Together" "Don't Starve Together"
for value in all ALL ' "All" ' 'Paper, all' 'all,Paper'; do becomes normalize_eggs "$value" all; done
for value in - no None; do becomes normalize_eggs "$value" none; done
becomes normalize_eggs ' , ' ''
accepts valid_eggs all none Paper nonebot 'Paper,Rust - DepotDownloader' 'Generic C#'
rejects valid_eggs '' none,Paper Paper,None -,Paper $'Paper\nRust' "$(repeat a 2001)"

# Egg names, read from a made-up repository instead of the internet.
egg_test=$(mktemp -d)
mkdir -p "$egg_test/eggs/.github" "$egg_test/eggs/a"
printf '{\n    "name": "Paper",\n    "variables": [\n        {\n            "name": "Nested"\n        }\n    ]\n}' > "$egg_test/eggs/a/egg-paper.json"
printf '{\n  "name": "Say \\"hi\\"  now"\n}\n' > "$egg_test/eggs/a/egg-two.json"
printf "name: 'Don''t Starve'\nvariables:\n  - name: Nested\n" > "$egg_test/eggs/a/egg-three.yaml"
printf 'name: Bug report\n' > "$egg_test/eggs/.github/bug.yml"
tar -czf "$egg_test/eggs.tar.gz" -C "$egg_test" eggs
curl() {
    [[ ${*: -1} != *missing* ]] || return 22
    while [[ $1 != "-o" ]]; do shift; done
    cp "$egg_test/eggs.tar.gz" "$2"
}
sorted_egg_names() { egg_names "$1" | LC_ALL=C sort; }
becomes sorted_egg_names https://github.com/a/b "Don't Starve"$'\nPaper\nSay "hi" now'
rejects egg_names https://github.com/a/missing
# known REPOS EGGS EXPECTED_STATUS EXPECTED_NAMES
known() {
    local ok=false status=0
    EGG_REPOS=$1 EGGS=$2
    find_known_eggs >/dev/null 2>&1 || status=1
    [[ $status == "$3" && $KNOWN_EGGS == "$4" ]] && ok=true
    report $ok "$(printf 'eggs %q in %q gave %q (status %s)' "$2" "$1" "$KNOWN_EGGS" "$status")"
}
known games "paper,don't starve" 0 "paper,don't starve"
known games 'Paper,Rust' 1 Paper
known games Pap 1 ''
known games '.*' 1 ''
known games,https://github.com/a/missing Rust 0 ''
[[ $(warn_unknown_egg pap $'Paper\nOther' 2>&1) == *'similar ones: Paper' ]] && ok=true || ok=false
report $ok 'similar egg names should be suggested'
unset -f curl
rm -rf "$egg_test"
EGG_REPOS="" EGGS=""

# --- Backups ---
for value in 1h hourly 'Every hour' '1 hour' '"1H"'; do becomes normalize_backup_schedule "$value" 1h; done
for value in 6h '6 hours' 'every 6 hours'; do becomes normalize_backup_schedule "$value" 6h; done
for value in daily 24h '1 d' 'Every day'; do becomes normalize_backup_schedule "$value" daily; done
becomes normalize_backup_schedule 7d weekly
becomes normalize_backup_schedule Month monthly
becomes normalize_backup_schedule never off
accepts valid_backup_schedule 1h 2h 3h 4h 6h 8h 12h daily weekly monthly off
rejects valid_backup_schedule '' h 0h 5h 7h 24h 6 yearly '6h;id'
accepts valid_backup_keep 1 7 1000
rejects valid_backup_keep '' 0 07 -1 1001 99999 1.5 all
becomes backup_schedule_text 1h 'every hour'
becomes backup_schedule_text 12h 'every 12 hours'
becomes backup_schedule_minutes 6h 360
loads published '' BACKUP_SCHEDULE ''
loads published 'BACKUP_SCHEDULE=6h' BACKUP_KEEP 7
loads published $'BACKUP_SCHEDULE=6h\nBACKUP_KEEP=20' BACKUP_KEEP 20 --backup-every weekly
loads published $'BACKUP_SCHEDULE=6h\nBACKUP_KEEP=20' BACKUP_SCHEDULE weekly --backup-every weekly
loads published $'BACKUP_SCHEDULE=6h\nBACKUP_KEEP=20' BACKUP_KEEP 3 --backup-keep 3
loads published 'BACKUP_SCHEDULE=off' BACKUP_KEEP 'also needs --backup-every' --backup-keep 3
loads published '' BACKUP_KEEP 'also needs --backup-every' --backup-keep 3
loads published 'DEPLOYMENT_MODE=wings' BACKUP_SCHEDULE 'only to Panel and AIO installations' --backup-every daily
# newer FIRST SECOND: is the first version newer than the second?
newer() { version_is_newer "${1% *}" "${1#* }"; }
accepts newer '1.10.0 1.9.9' '1.2.12 1.2.11' '2.0.0 1.99.99'
rejects newer '1.2.11 1.2.11' '1.9.9 1.10.0' '1.2.10 1.2.11'
backup_paths=$'backup.info\ndatabase.sql.gz\ncompose.yml\n.installer.conf\n.installer-state\nwings-config.yml\ncaddy/Caddyfile\ncalagopus-wings/\ncalagopus-wings/config.yml'
backup_paths+=$'\ndata/\ndata/assets/a b;$x..txt\nbuild/extensions/dev.a.b.c7s.zip\nbuild/extension-migrations/\nbuild/translations/overrides/en.json'
accepts valid_backup_paths "$backup_paths" data/..a data/a../b
for value in /etc/passwd ../x data/../x data/.. .. database build/binaries/x data2/x etc/passwd backupxinfo './data/x' ''; do
    rejects valid_backup_paths "$backup_paths"$'\n'"$value"
done
backup_details=$'created=20261231T085752Z\nversion=1.2.11\nmode=aio'
[[ $(backup_info version "$backup_details") == 1.2.11 && -z $(backup_info size "$backup_details") ]] && ok=true || ok=false
report $ok 'the details of a backup should be read'
key_test=$(mktemp)
printf '      - PORT=8000\n      - APP_ENCRYPTION_KEY=abc # note\n      # - APP_ENCRYPTION_KEY=old\n' > "$key_test"
becomes encryption_key_line "$key_test" '      - APP_ENCRYPTION_KEY=abc # note'
CONFIG_FILE=$key_test
printf 'A=1\nBACKUP_SCHEDULE=off\nB=2\n' > "$key_test"
save_setting BACKUP_SCHEDULE 6h
[[ $(cat "$key_test") == $'A=1\nB=2\nBACKUP_SCHEDULE=6h' ]] && ok=true || ok=false
report $ok 'a saved setting should be replaced'
menu_test=$(mktemp -d)
is_installed "$menu_test" && ok=false || ok=true
report $ok 'an empty folder should not count as an installation'
[[ -z $(saved_setting "$menu_test" BACKUP_SCHEDULE) ]] && ok=true || ok=false
report $ok 'a setting without a file should be empty'
cp "$key_test" "$menu_test/.installer.conf"
[[ $(saved_setting "$menu_test" BACKUP_SCHEDULE) == 6h ]] && is_installed "$menu_test" && ok=true || ok=false
report $ok 'a saved setting should be read'
printf "BACKUP_SCHEDULE=%q\n" '' > "$menu_test/.installer.conf"
[[ -z $(saved_setting "$menu_test" BACKUP_SCHEDULE) ]] && ok=true || ok=false
report $ok 'an empty saved setting should be read as empty'
touch "$menu_test/compose.yml"
echo private > "$menu_test/.installer-state"
is_published "$menu_test" && ok=false || ok=true
report $ok 'an unfinished installation should not count as finished'
echo published > "$menu_test/.installer-state"
is_published "$menu_test" && ok=true || ok=false
report $ok 'a finished installation should be recognized'
rm -rf "$menu_test"
CONFIG_FILE=""
rm -f "$key_test"

# --- S3 storage ---
becomes normalize_s3_endpoint ' "HTTPS://S3.example.com:443/" ' https://s3.example.com:443
becomes normalize_s3_endpoint s3.example.com https://s3.example.com
becomes normalize_s3_endpoint https://s3.example.com/storage/v1 ''
becomes normalize_s3_endpoint https://s3.example.com?x ''
accepts valid_s3_region us-east-1 auto garage eu_1
rejects valid_s3_region '' 'a b' -x 'a/b' 'a;id'
accepts valid_s3_bucket abc my.bucket-1 My_Bucket
rejects valid_s3_bucket '' ab a/b 'a b' -abc abc- 'a?b' "$(repeat a 64)"
accepts valid_s3_key AKIAIOSFODNN7EXAMPLE 'a/b+c="$x' "$(repeat a 255)"
rejects valid_s3_key '' 'a b' $'a\nb' "$(repeat a 256)"
becomes default_s3_region https://s3.eu-central-1.amazonaws.com eu-central-1
becomes default_s3_region https://s3.us-west-004.backblazeb2.com us-west-004
becomes default_s3_region https://abc.r2.cloudflarestorage.com auto
becomes default_s3_region https://minio.example.com:9000 us-east-1
[[ $(hmac_sha256 4a656665 'what do ya want for nothing?') == 5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843 ]] && ok=true || ok=false
report $ok 'hmac_sha256 should match the example of RFC 4231'
s3_saved=$'BACKUP_STORAGE=s3\nS3_ENDPOINT=https://s3.eu-west-1.amazonaws.com\nS3_REGION=custom\nS3_BUCKET=old\nS3_ACCESS_KEY=k'
loads private "$s3_saved" S3_REGION custom
loads private "$s3_saved" S3_REGION custom --s3-bucket new
loads private "$s3_saved" S3_REGION custom --s3-endpoint https://s3.eu-west-1.amazonaws.com
loads private "$s3_saved" S3_REGION eu-north-1 --s3-endpoint https://s3.eu-north-1.amazonaws.com
loads private "$s3_saved" S3_BUCKET new --s3-bucket new
loads private '' BACKUP_STORAGE '--s3-bucket and --s3-access-key' --s3-endpoint https://s3.example.com
loads private '' BACKUP_STORAGE '--s3-bucket and --s3-access-key' --s3-bucket new
loads published "$s3_saved" S3_BUCKET $'Backup Configurations\nold' --s3-bucket new

# --- Options ---
option_sets DOMAIN panel.example.com --domain https://Panel.example.com/
option_sets PANEL_URL https://panel.example.com --panel-url panel.example.com/admin
option_sets PANEL_URL http://203.0.113.10:8000 --panel-url http://203.0.113.10:8000
option_sets PUBLIC_IP 203.0.113.10 --public-ip http://203.0.113.10/
option_sets DEPLOYMENT_MODE aio --mode All-in-One
option_sets MEMORY_PERCENT 80 --memory-percent 80%
option_sets DISK_PERCENT 70 --disk-percent ' 70 '
option_sets GAME_PORTS 25565-25600,30000 --game-ports '25565 - 25600, 30000'
option_sets GAME_ADDRESS play.example.com --game-address Play.Example.com
option_sets SFTP_PORT 2222 --sftp-port ' 2222 '
option_sets GAME_PORTS 2022 --game-ports 2022 --sftp-port 2222
option_sets SMTP_HOST smtp.example.com --smtp-host smtp://smtp.example.com:587
option_sets SMTP_PORT 465 --smtp-port 465
option_sets SMTP_PORT 465 --smtp-host smtp.example.com:465
option_sets SMTP_PORT 2525 --smtp-port 2525 --smtp-host smtp.example.com:465
option_sets SMTP_SECURITY tls --smtp-security SSL
option_sets SMTP_USERNAME user@example.com --smtp-username user@example.com
option_sets SMTP_FROM noreply@example.com --smtp-from '<noreply@Example.com>'
option_sets REQUIRE_2FA yes --require-2fa
option_sets SWAP_SIZE 2 --swap-size 2GB
option_sets EGG_REPOS games,generic --egg-repos 'Games, generic'
option_sets EGGS Paper,Velocity --eggs 'Paper, Velocity'
option_sets ADMIN_EMAIL admin@example.com --admin-email mailto:admin@Example.com
for option in --domain --mode --public-ip --admin-username --admin-email --admin-first-name --admin-last-name \
    --panel-url --node-name --location --memory-percent --disk-percent --game-ports --game-address --swap-size \
    --egg-repos --eggs --sftp-port --smtp-host --smtp-port --smtp-security --smtp-username --smtp-from; do
    option_error "$option requires" "$option"
done
option_error 'unknown option' --nope
option_error 'cannot be used together' --domain a.example.com --no-domain
option_error 'cannot be used together' --no-domain --domain a.example.com
option_error 'cannot be used together' --heavy --basic
option_error 'more than once' --aio --panel-only
option_error 'more than once' --mode wings --aio
option_error 'invalid Panel URL' --panel-url localhost
option_error 'from 1 to 100' --memory-percent 0
option_error 'from 1 to 100' --disk-percent 101
option_error 'from 1024 to 65535' --game-ports 80
option_error 'without 2019, 2022, 8000 and 8080' --game-ports 8000-8100
option_error 'without 2019, 2222' --game-ports 2222 --sftp-port 2222
option_error 'from 1024 to 65535' --sftp-port 22
option_error 'invalid mail server' --smtp-host localhost
option_error 'from 1 to 65535' --smtp-port 0
option_error 'starttls, tls or none' --smtp-security maybe
option_error '1-255 characters' --smtp-username ''
option_error 'invalid sender address' --smtp-from example.com
option_sets S3_ENDPOINT https://s3.example.com --s3-endpoint https://S3.example.com/
option_sets BACKUP_STORAGE s3 --s3-endpoint https://s3.example.com
option_sets S3_REGION eu-1 --s3-region ' eu-1 '
option_sets S3_BUCKET my-bucket --s3-bucket '"my-bucket"'
option_sets S3_ACCESS_KEY abc --s3-access-key abc
option_error 'invalid S3 endpoint' --s3-endpoint 'a b'
option_error 'leave out the bucket' --s3-endpoint https://s3.example.com/bucket
option_error 'invalid S3 region' --s3-region 'a b'
option_error 'invalid S3 bucket' --s3-bucket a/b
option_error 'invalid S3 access key' --s3-access-key ''
for option in --s3-endpoint --s3-region --s3-bucket --s3-access-key; do option_error 'requires' "$option"; done
option_sets BACKUP_SCHEDULE 6h --backup-every "6 hours"
option_sets BACKUP_SCHEDULE off --update --backup-every off
option_sets BACKUP_KEEP 30 --finish --backup-every daily --backup-keep 30
option_sets BACKUP true --backup
option_sets RESTORE_FILE '/tmp/a b.tar.gz' --yes --restore '/tmp/a b.tar.gz'
option_error '--restore requires' --restore
option_error '--restore requires' --restore ''
option_error 'must be 1h' --backup-every 5h
option_error 'from 1 to 1000' --backup-keep 0
option_error 'cannot be used with' --backup-every off --backup-keep 3
for option in --backup-every --backup-keep; do option_error 'requires' "$option"; done
for option in --update --check --finish --pair --switch-to-heavy; do
    option_error 'cannot be combined' --backup "$option"
    option_error 'cannot be combined' "$option" --restore a.tar.gz
done
option_error 'cannot be combined' --backup --restore a.tar.gz
option_error 'only to Panel and AIO' --backup --wings-only
option_error 'only to Panel and AIO' --restore a.tar.gz --wings-only
option_error 'only to Panel and AIO' --backup-every daily --wings-only
for option in --check --pair --switch-to-heavy --backup; do
    option_error 'only be combined with' --backup-every daily "$option"
done
option_error 'only to --restore' --yes
option_error 'invalid game address' --game-address localhost
option_error 'from 0 to 64' --swap-size 65
option_error 'must be all, none' --egg-repos minecraft
option_error 'separated by commas' --eggs ','
option_error '3-255 characters' --node-name ab
option_error '3-255 characters' --location ''

# --- Test server and database host ---
for value in 2 2G 2g '2 GB' 2GiB ' "2" ' 2048M '2048 MiB' 2.0; do becomes normalize_server_size "$value" 2048; done
becomes normalize_server_size 1.5 1536
becomes normalize_server_size 1536m 1536
becomes normalize_server_size 08 8192
becomes normalize_server_size '' ''
becomes normalize_server_size 2T 2t
becomes normalize_server_size -2 -2
accepts valid_server_size 256 2048 16777216
rejects valid_server_size '' 0 255 16777217 99999999 2t -2 1.5 'a[$(id)]'
accepts valid_test_server none Paper 'Forge Minecraft'
rejects valid_test_server '' all Paper,Velocity $'a\nb'
becomes size_text 2048 '2 GiB'
becomes size_text 1536 '1536 MiB'
for value in '860 860' '3432 3432' '4096 4096' '99999 4096'; do
    actual=$(default_server_size "${value% *}" 4096)
    ok=false; [[ $actual == "${value#* }" ]] && ok=true
    report $ok "default_server_size ${value% *} gave $actual, expected ${value#* }"
done
option_sets DATABASE_HOST yes --database-host
option_sets DATABASE_ACCESS public --database-host
option_sets DATABASE_HOST yes --private-database
option_sets DATABASE_ACCESS local --private-database
option_sets DATABASE_ACCESS local --database-host --private-database
option_sets DATABASE_ACCESS local --private-database --database-host
GAME_PORTS=3300-3310,25565
accepts is_game_port 3300 3306 3310 25565
rejects is_game_port 3299 3311 25564
GAME_PORTS=none
rejects is_game_port 3306
GAME_PORTS=""
rejects is_game_port 3306
accepts valid_backup_paths databases.sql.gz database.sql.gz
rejects valid_backup_paths databasesql.gz x/databases.sql.gz databases.sql.gz.sh
option_sets TEST_SERVER Paper --test-server ' "Paper" '
option_sets SERVER_NAME 'My server' --server-name 'My server'
option_sets SERVER_CPU 150 --server-cpu ' 150% '
option_sets SERVER_CPU 0 --server-cpu 0
option_error 'whole number in %' --server-cpu 1.5
option_error 'whole number in %' --server-cpu -1
accepts valid_server_cpu 0 1 100 6400
rejects valid_server_cpu '' 007 -1 1.5 1000000 'a[\$(id)]'
becomes cpu_text 0 'no CPU limit'
becomes cpu_text 150 '150% CPU'
option_sets SERVER_MEMORY 1536 --server-memory 1.5G
option_sets SERVER_DISK 10240 --server-disk 10
option_error 'name of one egg' --test-server all
option_error 'name of one egg' --test-server 'Paper, Velocity'
option_error '3-255 characters' --server-name ab
option_error 'from 256M to 16384G' --server-memory 100M
option_error 'from 256M to 16384G' --server-disk lots
for option in --test-server --server-name --server-cpu --server-memory --server-disk; do option_error 'requires' "$option"; done

# test_server_check EXPECTED_TEXT SETTINGS...: an empty text means that the options are accepted.
test_server_check() {
    local expected=$1 output ok=false
    shift
    output=$(
        node_memory_mib() { printf 4000; }
        node_disk_mib() { printf 20000; }
        nproc() { printf 4; }
        DEPLOYMENT_MODE=aio GAME_PORTS=25565 EGGS=Paper,Velocity TEST_SERVER=Paper
        for setting in "$@"; do printf -v "${setting%%=*}" '%s' "${setting#*=}"; done
        check_test_server_options 2>&1
    )
    if [[ -z $expected ]]; then [[ -z $output ]] && ok=true; else [[ $output == *"$expected"* ]] && ok=true; fi
    report $ok "test server with $* gave \"$output\", expected \"$expected\""
}
test_server_check ''
test_server_check '' TEST_SERVER=velocity
test_server_check '' EGGS=all TEST_SERVER=Terraria
test_server_check '' TEST_SERVER=
test_server_check 'only to All-in-One' DEPLOYMENT_MODE=panel
test_server_check 'only to All-in-One' DEPLOYMENT_MODE=wings
test_server_check 'needs --game-ports' GAME_PORTS=
test_server_check 'needs --game-ports' GAME_PORTS=none
test_server_check 'one of the --eggs' TEST_SERVER=Forge
test_server_check 'one of the --eggs' EGGS=none
test_server_check 'also need --test-server' TEST_SERVER= SERVER_NAME=Test
test_server_check '' SERVER_CPU=400
test_server_check 'more than the 400%' SERVER_CPU=401
test_server_check 'also need --test-server' TEST_SERVER= SERVER_CPU=0
test_server_check 'more than the 4000' SERVER_MEMORY=4001
test_server_check 'more than the 20000' SERVER_DISK=20001

printf '%s passed, %s failed\n' "$passed" "$failed"
((failed == 0))
