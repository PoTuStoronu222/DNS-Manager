#!/bin/sh
# Experimental config generator. It only prints TOML; it never starts a service.
set -eu
LC_ALL=C
export LC_ALL

fail() { printf '%s\n' "$1" >&2; exit 1; }
[ "$#" -eq 3 ] || fail 'Expected local port, DoH URL and bootstrap IP list'
port=$1
case "$port" in ''|*[!0-9]*) fail 'Invalid local port' ;; esac
[ "${#port}" -le 5 ] && [ "$port" -gt 0 ] && [ "$port" -le 65535 ] || fail 'Invalid local port'
catalog=${DNS_MANAGER_AUTO_CATALOG:-0}
if [ "$catalog" != 1 ]; then
    helper="$(dirname "$0")/dns-manager-doh-stamp.sh"
    stamp=$(sh "$helper" "$2") || fail 'Unable to encode DoH address'
fi

# Same public literal-address rules as bootstrap_normalize_addresses in the
# manager. Formatting is performed only after validating the complete list.
resolvers=$(printf '%s\n' "$3" | awk '
function ipv4(s,a,n,i) {
 n=split(s,a,"."); if(n!=4) return 0
 for(i=1;i<=4;i++) if(a[i] !~ /^[0-9]+$/ || length(a[i])>3 || a[i]+0>255 || (length(a[i])>1 && substr(a[i],1,1)=="0")) return 0
 return a[1]+0>0 && a[1]+0!=127 && a[1]+0<224
}
function ipv6(s,a,n,i,parts,compressed,nonzero) {
 if(s !~ /^[0-9a-fA-F:]+$/ || index(s,":")==0 || s=="::" || s=="::1") return 0
 if(s ~ /^:[^:]/ || s ~ /[^:]:$/ || s ~ /:::/) return 0
 compressed=(index(s,"::")>0)
 if(compressed) { if(index(substr(s,index(s,"::")+2),"::")>0) return 0; sub(/::/,":Z:",s); sub(/^:/,"",s); sub(/:$/,"",s) }
 if(s ~ /^:/ || s ~ /:$/ || s ~ /::/) return 0
 n=split(s,a,":"); parts=0; nonzero=0
 for(i=1;i<=n;i++) { if(a[i]=="Z") continue; if(a[i] !~ /^[0-9a-fA-F]+$/ || length(a[i])>4) return 0; parts++; if(a[i] !~ /^0+$/) nonzero++ }
 if(nonzero==0 || (nonzero==1 && a[n] ~ /^0*1$/)) return 0
 return compressed ? parts<8 : parts==8
}
NR>1 { bad=1; exit }
{
 gsub(/[,[:space:]]+/," "); sub(/^ /,""); sub(/ $/,"")
 n=split($0,a," "); if(n<1 || n>48 || a[1]=="") { bad=1; exit }
 for(i=1;i<=n;i++) {
  ip=tolower(a[i]); if((!ipv4(ip) && !ipv6(ip)) || seen[ip]++) { bad=1; exit }
  addr=index(ip,":") ? "[" ip "]:53" : ip ":53"
  result=result (i==1 ? "" : ", ") "\047" addr "\047"
 }
}
END { if(bad || NR!=1) exit 1; print result }
') || fail 'Invalid bootstrap addresses'
[ -n "$resolvers" ] || fail 'Empty bootstrap list'

if [ "$catalog" = 1 ]; then
    printf 'server_names = []\n'
else
    printf "server_names = ['manager-slot']\n"
fi
strategy=${DNS_MANAGER_LB_STRATEGY:-wp2}
case "$strategy" in wp2|p2|p3|p4|p5|p6|ph|first|random) ;; *) fail 'Invalid load balancing strategy';; esac
protocol=${DNS_MANAGER_PROTOCOL:-mixed}
case "$protocol" in mixed|native) ;; *) fail 'Invalid DNS protocol';; esac
printf "lb_strategy = '%s'\n" "$strategy"
if [ "$protocol" = native ]; then
    printf "dnscrypt_servers = true\ndoh_servers = false\n"
fi
printf "listen_addresses = ['127.0.0.1:%s']\n" "$port"
# Values are Manager-owned and survive regeneration after profile changes.
setting() {
    value=$(uci -q get "dns-manager.global.dc_$1" 2>/dev/null || :)
    case "$value" in 0) printf false;; 1) printf true;; *) printf "%s" "$2";; esac
}
printf "cache = %s\n" "$(setting cache true)"
printf "force_tcp = %s\n" "$(setting force_tcp false)"
printf "block_ipv6 = %s\n" "$(setting block_ipv6 false)"
printf "block_unqualified = %s\n" "$(setting block_unqualified true)"
printf "block_undelegated = %s\n" "$(setting block_undelegated true)"
# Keep existing defaults unless a Manager preset has been selected.
cache_size=$(uci -q get dns-manager.global.dc_cache_size 2>/dev/null || :)
case "$cache_size" in 1000|4096|10000) ;; *) cache_size=4096;; esac
cache_ttl=$(uci -q get dns-manager.global.dc_cache_ttl 2>/dev/null || :)
case "$cache_ttl" in 0|300|900|1800) ;; *) cache_ttl=0;; esac
printf "cache_size = %s\ncache_min_ttl = %s\n" "$cache_size" "$cache_ttl"
printf "cache_neg_min_ttl = 0\n"
if [ "${DNS_MANAGER_QUERY_LOG:-0}" = 1 ]; then
    printf "log_files_max_size = 1\nlog_files_max_backups = 1\n"
fi
printf "bootstrap_resolvers = [%s]\n" "$resolvers"
printf "ignore_system_dns = true\n"
if [ "$catalog" = 1 ]; then
    cache_dir=${DNS_MANAGER_SOURCE_CACHE:?DNSCrypt source cache is required}
    case "$cache_dir" in /*) ;; *) fail 'Source cache must be an absolute path';; esac
    case "$cache_dir" in *[!A-Za-z0-9_./-]*) fail 'Invalid source cache directory';; esac
    mkdir -p "$cache_dir"
    printf "require_nofilter = true\n"
    printf "disabled_server_names = ['dnscry.pt-moscow-ipv4', 'dnscry.pt-moscow-ipv6', 'dnscry.pt-doh-moscow-ipv4', 'dnscry.pt-doh-moscow-ipv6']\n"
    printf "[sources.'public-resolvers']\n"
    printf "urls = ['https://raw.githubusercontent.com/DNSCrypt/dnscrypt-resolvers/master/v3/public-resolvers.md', 'https://download.dnscrypt.info/resolvers-list/v3/public-resolvers.md']\n"
    printf "cache_file = '%s/public-resolvers.md'\n" "$cache_dir"
    printf "minisign_key = 'RWQf6LRCGA9i53mlYecO4IzT51TGPpvWucNSCh1CBM0QTaLn73Y7GFO3'\n"
    if [ "${DNS_MANAGER_QUERY_LOG:-0}" = 1 ]; then
        printf "[query_log]\nfile = '/tmp/dns-manager-dnscrypt-query.log'\nformat = 'ltsv'\n"
    fi
else
    printf "[static.manager-slot]\n"
    printf "stamp = '%s'\n" "$stamp"
fi
