#!/bin/sh
set -eu
tmp=$(mktemp -d)
trap 'rm -f "$tmp/functions"; rmdir "$tmp"' EXIT
awk '/^local_record_name\(\)/{take=1} /^local_record_change_json\(\)/{exit} take' dns-manager-luci.sh > "$tmp/functions"
. "$tmp/functions"
[ "$(local_record_name 'NAS.LAN.')" = nas.lan ]
[ "$(local_record_name 'NAS')" = nas.lan ]
[ -z "$(local_record_name 'outside.example')" ]
[ -z "$(local_record_name 'x;reload')" ]
host_id="dm_host_$(printf internal-target.lan | sha256sum | cut -c1-16)_4"
alias_id="dm_host_$(printf internal-alias.lan | sha256sum | cut -c1-16)_c"
uci() {
  case "$*" in
    "-q show dhcp")
      printf "dhcp.%s=domain\ndhcp.%s.name='internal-target.lan'\ndhcp.%s.dm_local='1'\n" "$host_id" "$host_id" "$host_id"
      printf "dhcp.%s=cname\ndhcp.%s.cname='internal-alias.lan'\ndhcp.%s.dm_local='1'\n" "$alias_id" "$alias_id" "$alias_id";;
    "-q get dhcp.$host_id") printf 'domain\n';;
    "-q get dhcp.$host_id.dm_local"|"-q get dhcp.$alias_id.dm_local") printf '1\n';;
    "-q get dhcp.$host_id.name"|"-q get dhcp.$alias_id.target") printf 'internal-target.lan\n';;
    *) return 1;;
  esac
}
local_record_alias_target_exists internal-target.lan
! local_record_alias_target_exists internal-target.lan "$host_id"
! local_record_alias_target_exists internal-alias.lan
local_record_has_alias internal-target.lan
! local_record_has_alias internal-alias.lan
local_record_existing_conflict internal-target.lan c
! local_record_existing_conflict internal-target.lan 6
local_record_existing_conflict internal-alias.lan 4
local_record_existing_conflict internal-alias.lan c
dig() {
  [ "$*" = '@127.0.0.1 +short +time=1 +tries=1 internal-alias.lan CNAME' ] || return 9
  case "$reply" in present) printf 'Internal-Target.Lan.\n';; timeout) return 9;; esac
}
reply=present
local_record_lookup_matches internal-alias.lan c/internal-target.lan
! local_record_lookup_matches internal-alias.lan c/other-target.lan
reply=absent; rc=0; local_record_lookup_matches internal-alias.lan c/internal-target.lan || rc=$?
[ "$rc" = 1 ]
reply=timeout; rc=0; local_record_lookup_matches internal-alias.lan c/internal-target.lan || rc=$?
[ "$rc" = 2 ]
echo 'Local CNAME: normalize names, reject alias targets/conflicts, distinguish absence and DNS failure'
