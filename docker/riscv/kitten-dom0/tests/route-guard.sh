#!/usr/bin/env bash
# route-guard.sh: exercise mgmt-route-guard against stub `xe`, `ip` and
# `logger`. The stubs answer from env vars and record the routes added and the
# lines logged. Addresses are from the documentation ranges.
set -u

here=$(dirname "$(readlink -f "$0")")
guard="$here/../rpm/mgmt-route-guard"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

printf "%s\n" "CONTROL_DOMAIN_UUID='dom-1'" "INSTALLATION_UUID='host-1'" \
  "OLD_INSTALLATION_UUID='host-9'" >"$work/inventory"
cat >"$work/ip" <<'EOF'
#!/usr/bin/env bash
case "$*" in
  "-4 route show default") printf '%s' "${STUB_DEFAULT:-}" ;;
  "-4 -o addr show scope global") printf '%s' "${STUB_ADDR-an address}" ;;
  "-4 -o addr show dev xenbr0") printf '%s' "${STUB_BRIDGE_ADDR-an address}" ;;
  "-4 route add "*) echo "$*" >>"$STUB_CALLS"; exit "${STUB_ADD_RC:-0}" ;;
  *) echo "unexpected ip $*" >>"$STUB_CALLS"; exit 2 ;;
esac
EOF
cat >"$work/xe" <<'EOF'
#!/usr/bin/env bash
echo x >>"$STUB_ASKED"
[ -n "${STUB_XE_DOWN:-}" ] && exit 1
case "$*" in
  "pif-list host-uuid=host-1 management=true params=uuid --minimal") printf '%s' "${STUB_PIF-pif-1}" ;;
  "pif-list host-uuid=host-1 other-config:defaultroute=true params=uuid --minimal")
    printf '%s' "${STUB_OTHER:-}"; exit "${STUB_OTHER_RC:-0}" ;;
  "pif-param-get uuid=pif-1 param-name=gateway") printf '%s' "${STUB_GW-192.0.2.1}" ;;
  "pif-param-get uuid=pif-1 param-name=network-uuid") printf '%s' net-1 ;;
  "network-param-get uuid=net-1 param-name=bridge") printf '%s' "${STUB_BRIDGE-xenbr0}" ;;
  *) echo "unexpected xe $*" >>"$STUB_CALLS"; exit 2 ;;
esac
EOF
cat >"$work/logger" <<'EOF'
#!/usr/bin/env bash
echo "$*" >>"$STUB_LOG"
EOF
chmod +x "$work/ip" "$work/xe" "$work/logger"

pass=0 fail=0
# run [VAR=value ...]: the guard once; the files with calls and log lines grow
run() {
  env -i PATH="$work:$PATH" XE="$work/xe" IP="$work/ip" LAST="$work/last" \
    INVENTORY="$work/inventory" STUB_CALLS="$work/calls" STUB_LOG="$work/log" \
    STUB_ASKED="$work/asked" \
    "$@" bash "$guard"
}
fresh() { rm -f "$work/last"; : >"$work/calls"; : >"$work/log"; : >"$work/asked"; }
# expect NAME WANTED_CALLS WANTED_LOG_LINES RC
expect() {
  local calls lines
  calls=$(cat "$work/calls") lines=$(wc -l <"$work/log")
  if [ "$4" = 0 ] && [ "$calls" = "$2" ] && [ "$lines" = "$3" ]; then
    pass=$((pass + 1)); echo "ok   $1"
  else
    fail=$((fail + 1)); echo "FAIL $1: rc=$4 calls='$calls' log lines=$lines"
  fi
}
# check NAME WANTED_CALLS WANTED_LOG_LINES [VAR=value ...]
check() {
  local name=$1 want=$2 lines=$3
  shift 3
  fresh; run "$@"; expect "$name" "$want" "$lines" $?
}

add='-4 route add default via 192.0.2.1 dev xenbr0'
check "address, no default route: add it" "$add" 1
check "a default route is there: nothing" "" 0 STUB_DEFAULT='default via 198.51.100.1 dev xenapi'
check "no address at all: nothing" "" 0 STUB_ADDR=
if [ -s "$work/asked" ]; then
  fail=$((fail + 1)); echo "FAIL no address at all: xapi was asked"
fi
check "no address on the bridge: nothing" "" 0 STUB_BRIDGE_ADDR=
check "xapi down: nothing" "" 1 STUB_XE_DOWN=1
check "no management interface: nothing" "" 1 STUB_PIF=
check "no gateway recorded: nothing" "" 1 STUB_GW=
check "another interface carries the route: nothing" "" 1 STUB_OTHER=pif-2
check "the management interface carries it: add it" "$add" 1 STUB_OTHER=pif-1
check "the management interface and another one: nothing" "" 1 STUB_OTHER=pif-1,pif-2
check "two management interfaces: the first one" "$add" 1 STUB_PIF=pif-1,pif-9
check "no bridge name: nothing" "" 1 STUB_BRIDGE=
check "no answer about other interfaces: nothing" "" 1 STUB_OTHER_RC=1
check "no host UUID: nothing" "" 1 INVENTORY=/nonexistent
check "adding the route fails: exit 0" "$add" 1 STUB_ADD_RC=2

fresh; run STUB_GW=; run STUB_GW=
expect "the same reason twice: logged once" "" 1 $?
fresh; run STUB_PIF=; run STUB_GW=
expect "two different reasons: both logged" "" 2 $?
fresh; run STUB_ADD_RC=2; run STUB_ADD_RC=2
expect "adding fails twice: tried twice, logged once" "$add
$add" 1 $?
fresh; run STUB_GW=; run; run STUB_GW=
expect "the same reason after a repair: logged again" "$add" 3 $?
fresh; run STUB_GW=; run STUB_DEFAULT=x; run STUB_GW=
expect "the same reason after the route came back: logged again" "" 2 $?

echo "$pass passed, $fail failed"
[ "$fail" = 0 ]
