#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT HUP INT TERM
sed -n '/^diagnose_reverse_dns_json() {/,/^}/p; /^diagnose_domain_json() {/,/^}/p; /^local_dns_address_awk() {/,/^}/p; /^local_dns_ip_key() {/,/^}/p' "$ROOT/dns-manager-luci.sh" > "$tmp/function"
cat > "$tmp/run" <<'RUN'
jget() {
    case "$1" in domain) printf '%s' "$TEST_DOMAIN";; qtype) printf '%s' "$TEST_TYPE";; esac
}
json_quote() { python3 -c 'import json,sys; print(json.dumps(sys.argv[1], ensure_ascii=False), end="")' "$1"; }
json_error() { printf '{"ok":false,"error":'; json_quote "$1"; printf '}'; }
cfg_get() { case "$1" in SLOT_1_DOMAINS) printf 'example.com';; SLOT_1) printf 'test-server';; esac; }
catalog_field() { printf 'Test DNS'; }
command() {
    case "$*" in '-v dig') [ "$LOOKUP" = dig ];; '-v nslookup'|'-v steer') return 0;; *) return 1;; esac
}
dig() {
    if [ "$EXPECT_TYPE" = PTR ]; then
        case "$TEST_DOMAIN" in fd00::4) address=fd00:0:0:0:0:0:0:4;; *) address="$TEST_DOMAIN";; esac
        [ "$*" = "+nosearch +norecurse +time=2 +tries=1 +noall +comments +answer @127.0.0.1 -x $address" ] || return 92
        case "$MODE" in
            record) printf ';; ->>HEADER<<- opcode: QUERY, status: NOERROR, id: 1\nlookup. 30 IN PTR nas.lan.\nlookup. 30 IN PTR nas.lan.\nlookup. 30 IN CNAME extra.lan.\n';;
            refused) printf ';; ->>HEADER<<- opcode: QUERY, status: REFUSED, id: 1\n';;
            nodata) printf ';; ->>HEADER<<- opcode: QUERY, status: NOERROR, id: 1\n';;
            timeout) printf ';; connection refused\n'; return 9;;
        esac
        return 0
    fi
    [ "$1 $2 $3 $4 $5 $6 $7 $8 $9" = "+nosearch +time=3 +tries=1 +noall +comments +answer @127.0.0.1 $TEST_DOMAIN $EXPECT_TYPE" ] || return 92
    case "$MODE" in
      record) printf ';; ->>HEADER<<- opcode: QUERY, status: NOERROR, id: 1\n%s. 30 IN %s example-data\n' "$TEST_DOMAIN" "$EXPECT_TYPE";;
      aliases) printf ';; ->>HEADER<<- opcode: QUERY, status: NOERROR, id: 1\n%s. 30 IN CNAME alias.example.\n' "$TEST_DOMAIN";;
      rr65) printf ';; ->>HEADER<<- opcode: QUERY, status: NOERROR, id: 1\n%s. 30 IN TYPE65 example-data\n' "$TEST_DOMAIN";;
      nxdomain) printf ';; ->>HEADER<<- opcode: QUERY, status: NXDOMAIN, id: 1\n';;
      refused) printf ';; ->>HEADER<<- opcode: QUERY, status: REFUSED, id: 1\n';;
      timeout) printf ';; connection refused\n'; return 9;;
    esac
}
nslookup() {
    [ "$*" = "-type=$EXPECT_TYPE -timeout=3 -retry=1 $TEST_DOMAIN 127.0.0.1" ] || return 92
    printf 'Server: 127.0.0.1\nAddress: 127.0.0.1\n\n'
    case "$MODE" in
      ipv4) printf 'Name: %s\nAddress: 192.0.2.45\n' "$TEST_DOMAIN";;
      ipv6) printf 'Name: %s\nAddress: 2001:db8::45\n' "$TEST_DOMAIN";;
      nodata) printf "*** Can't find %s: No answer\n" "$TEST_DOMAIN";;
      nxdomain) printf "** server can't find %s: NXDOMAIN\n" "$TEST_DOMAIN"; return 1;;
      timeout) printf ';; connection timed out; no servers could be reached\n'; return 1;;
      server_only) :;;
      empty_non_authoritative) printf 'Non-authoritative answer:\n';;
      server_error) return 1;;
    esac
}
uci() { printf 'https-dns-proxy'; }
ubus() { printf '{"running": true}'; }
steer() { printf 'diagnostic rule'; }
. "$FUNCTION_FILE"
diagnose_domain_json
RUN
run() {
    TEST_DOMAIN="$1" TEST_TYPE="$2" LOOKUP="$3" MODE="$4" EXPECT_TYPE="$5" FUNCTION_FILE="$tmp/function" sh "$tmp/run"
}
check() {
    outcome="$6"
    run "$1" "$2" "$3" "$4" "$5" | python3 -c '
import json,sys
d=json.load(sys.stdin)
assert d["ok"] and d["qtype"]==sys.argv[1] and d["lookup"]==sys.argv[2] and d["outcome"]==sys.argv[3], d
assert d["steer"]=="diagnostic rule", d
if sys.argv[4] in ("example.com","www.example.com"): assert "DNS 1: Test DNS (example.com)" in d["configured_rules"], d
else: assert "отдельное правило DNS Manager не задано" in d["configured_rules"], d
' "$5" "$3" "$outcome" "$1"
}
check www.example.com '' nslookup ipv4 A record
check notexample.com aaaa nslookup ipv6 AAAA record
check nxdomain.example AAAA nslookup ipv6 AAAA record
check example.com AAAA nslookup nodata AAAA nodata
check example.com A nslookup server_only A nodata
check example.com AAAA nslookup empty_non_authoritative AAAA nodata
check example.com AAAA nslookup server_error AAAA unknown
check example.com AAAA nslookup nxdomain AAAA nxdomain
check example.com A nslookup timeout A timeout
check example.com HTTPS dig record HTTPS record
check example.com SVCB dig record SVCB record
check example.com HTTPS dig rr65 HTTPS record
check example.com HTTPS dig aliases HTTPS nodata
check example.com AAAA dig nxdomain AAAA nxdomain
check example.com SVCB dig refused SVCB dns_error
check example.com SVCB dig timeout SVCB timeout
check example.com CNAME dig record CNAME record
check example.com MX dig record MX record
check example.com TXT dig record TXT record
for args in 'example.com HTTPS nslookup' 'example.com TXT nslookup' 'a..example A dig' '999.1.1.1 PTR dig' 'fe80::a%br-lan PTR dig' 'example.org PTR dig' '192.168.1.1 PTR nslookup'; do
    set -- $args
    run "$1" "$2" "$3" unexpected unused | python3 -c 'import json,sys; d=json.load(sys.stdin); assert not d["ok"] and d["error"], d'
done
for args in '192.168.1.20 record record nas.lan.' 'fd00::4 record record nas.lan.' '10.99.0.1 refused local_miss' '10.99.0.2 nodata local_miss' '10.99.0.3 timeout timeout'; do
    set -- $args
    run "$1" PTR dig "$2" PTR | python3 -c '
import json,sys
d=json.load(sys.stdin)
assert d["ok"] and d["qtype"]=="PTR" and d["scope"]=="local" and d["outcome"]==sys.argv[1] and d["answer"]==sys.argv[2], d
assert "steer" not in d and "configured_rules" not in d, d
' "$3" "${4:-}"
done
printf '%s\n' 'OK: local diagnostics, expanded types, PTR no recursion, BusyBox fallback, routing hints and outcome distinctions'
