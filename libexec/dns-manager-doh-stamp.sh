#!/bin/sh
# Convert an HTTPS DoH endpoint or validate a DNSCrypt stamp.
# This helper does not change DNS settings or start any service.
set -eu
LC_ALL=C
export LC_ALL

fail() { printf '%s\n' "Unsupported DoH URL: $1" >&2; exit 1; }
check_ipv6_authority() (
    case "$1" in \[*\]*) ;; *) return 1;; esac
    literal=${1#\[}; literal=${literal%%\]*}
    suffix=${1#*\]}
    case "$suffix" in
        '') ;;
        :*) port=${suffix#:}
            case "$port" in ''|*[!0-9]*) return 1;; esac
            [ "${#port}" -le 5 ] && [ "$port" -gt 0 ] && [ "$port" -le 65535 ] || return 1 ;;
        *) return 1 ;;
    esac
    case "$literal" in ''|*[!0-9a-fA-F:.]*) return 1;; esac
    printf '%s\n' "$literal" | awk '
# Normalize IPv6, including compressed and IPv4-mapped notation, without extra tools.
          function ipv4(s, a,i,n,out) {
            n=split(s,a,/[.]/)
            if (n!=4) return ""
            for (i=1;i<=4;i++) {
              if (a[i]!~/^[0-9][0-9]?[0-9]?$/ || a[i]+0>255) return ""
              out=out (i>1?".":"") (a[i]+0)
            }
            return out
          }
          function ip_key(v, pos,value4,part,n,pair,left,right,l,r,i,j,out) {
            if (length(v)>45 || v=="") return ""
            if (index(v,":")==0) {
              value4=ipv4(v)
              return value4==""?"":"4/" value4
            }
            if (v~/[.]/) {
              match(v,/[^:]+$/); pos=RSTART
              if (!pos) return ""
              value4=ipv4(substr(v,pos))
              if (value4=="") return ""
              split(value4,pair,/[.]/)
              v=substr(v,1,pos-1) sprintf("%x:%x",pair[1]*256+pair[2],pair[3]*256+pair[4])
            }
            if (v!~/^[0-9a-f:]+$/) return ""
            pos=index(v,"::")
            if (pos) {
              left=substr(v,1,pos-1); right=substr(v,pos+2)
              if (index(right,"::") || substr(left,length(left),1)==":" || substr(right,1,1)==":") return ""
              l=left==""?0:split(left,part,":")
              r=right==""?0:split(right,pair,":")
              if (l+r>=8) return ""
            } else {
              l=split(v,part,":"); r=0
              if (l!=8) return ""
            }
            out="6/"
            for (i=1;i<=8;i++) {
              j=i-(8-r)
              n=i<=l?part[i]:j>0?pair[j]:"0"
              if (n!~/^[0-9a-f]+$/ || length(n)>4) return ""
              sub(/^0+/,"",n)
              out=out (i>1?":":"") (n==""?"0":n)
            }
            return out
          }
          { key=ip_key(tolower($0)); if (key !~ /^6\// || key=="6/0:0:0:0:0:0:0:0") exit 1 }
    '
)
if [ "$#" -eq 2 ] && [ "$1" = --ipv6-authority ]; then
    check_ipv6_authority "$2"
    exit $?
fi
[ "$#" -eq 1 ] || fail 'expected one URL'
case "$1" in
    sdns://*)
        stamp=${1#sdns://}
        case "$stamp" in ''|*[!A-Za-z0-9_-]*) fail 'invalid stamp encoding' ;; esac
        [ "${#stamp}" -le 1024 ] || fail 'stamp too long'
        case $((${#stamp} % 4)) in 0) padding= ;; 2) padding='==' ;; 3) padding='=' ;; *) fail 'invalid stamp encoding' ;; esac
        if printf 'test' | base64 >/dev/null 2>&1; then
            decode() { base64 -d; }
        elif command -v ucode >/dev/null 2>&1; then
            decode() { ucode -e 'import { stdin } from "fs"; print(b64dec(stdin.read("all")));'; }
        else
            fail 'neither base64 nor ucode is available'
        fi
        if command -v hexdump >/dev/null 2>&1; then
            decimal_bytes() { hexdump -v -e '1/1 "%u "'; }
        elif command -v od >/dev/null 2>&1; then
            decimal_bytes() { od -An -v -tu1; }
        else
            fail 'neither hexdump nor od is available'
        fi
        bytes=$(printf '%s%s' "$stamp" "$padding" | tr '_-' '/+' | decode | decimal_bytes) || fail 'invalid stamp encoding'
        printf '%s\n' "$bytes" | awk '
            { for (i = 1; i <= NF; i++) b[++n] = $i }
            END {
                if (n < 44 || b[1] != 1) exit 1
                p = 10; addr = b[p]; p += addr + 1
                if (addr < 1 || p > n || b[p] != 32) exit 1
                p += 33
                if (p > n || b[p] < 1 || p + b[p] != n) exit 1
            }
        ' || fail 'invalid DNSCrypt stamp'
        printf '%s\n' "$1"
        exit 0
        ;;
esac
case "$1" in https://*) rest=${1#https://} ;; *) fail 'HTTPS is required' ;; esac
case "$rest" in *'?'*|*'#'*|*'@'*|*[![:graph:]]*) fail 'query, fragment, credentials or whitespace' ;; esac
case "$rest" in */*) host=${rest%%/*}; path=/${rest#*/} ;; *) host=$rest; path=/ ;; esac
[ -n "$host" ] || fail 'missing hostname'
case "$host" in
    \[*) check_ipv6_authority "$host" || fail 'invalid IPv6 address or port' ;;
    *)
        case "$host" in *[!a-zA-Z0-9.:-]*|.*|*..*|*:|:*|*:*:*) fail 'invalid hostname or port' ;; esac
        case "$host" in
            *:*) port=${host##*:}
                case "$port" in ''|*[!0-9]*) fail 'invalid port' ;; esac
                [ "${#port}" -le 5 ] && [ "$port" -gt 0 ] && [ "$port" -le 65535 ] || fail 'invalid port' ;;
        esac ;;
esac
case "$path" in *[!a-zA-Z0-9._~/%!\$\&\'\(\)\*\+,\;=:@-]*) fail 'unsupported path character' ;; esac
[ "${#host}" -le 255 ] && [ "${#path}" -le 255 ] || fail 'hostname or path too long'

lp() {
    length=${#1}
    octal=$(printf '%03o' "$length")
    printf "\\$octal%s" "$1"
}

# DNS-over-HTTPS, zero properties, no fixed IP or certificate pin.
# With no pin dnscrypt-proxy uses its normal TLS certificate validation.
if printf 'test' | base64 >/dev/null 2>&1; then
    encode() { base64; }
elif command -v ucode >/dev/null 2>&1; then
    encode() { ucode -e 'import { stdin } from "fs"; print(b64enc(stdin.read("all")));'; }
else
    fail 'neither base64 nor ucode is available'
fi
encoded=$({
    printf '\002\000\000\000\000\000\000\000\000\000\000'
    lp "$host"
    lp "$path"
} | encode) || fail 'base64 encoding failed'
[ -n "$encoded" ] || fail 'base64 encoding failed'
encoded=$(printf '%s' "$encoded" | tr -d '\n=' | tr '/+' '_-')
printf 'sdns://%s\n' "$encoded"
