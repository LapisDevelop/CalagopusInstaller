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
option_sets SWAP_SIZE 2 --swap-size 2GB
option_sets EGG_REPOS games,generic --egg-repos 'Games, generic'
option_sets EGGS Paper,Velocity --eggs 'Paper, Velocity'
option_sets ADMIN_EMAIL admin@example.com --admin-email mailto:admin@Example.com
for option in --domain --mode --public-ip --admin-username --admin-email --admin-first-name --admin-last-name \
    --panel-url --node-name --location --memory-percent --disk-percent --game-ports --game-address --swap-size \
    --egg-repos --eggs; do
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
option_error 'invalid game address' --game-address localhost
option_error 'from 0 to 64' --swap-size 65
option_error 'must be all, none' --egg-repos minecraft
option_error 'separated by commas' --eggs ','
option_error '3-255 characters' --node-name ab
option_error '3-255 characters' --location ''

printf '%s passed, %s failed\n' "$passed" "$failed"
((failed == 0))
