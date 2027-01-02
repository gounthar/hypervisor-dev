#!/bin/bash
# storage-first-start.sh: exercise rpm/storage-first-start against a stub `xe`.
# The stub answers from env vars, fails for the commands that match FAIL (with
# the status FAILRC, 124 is no answer in time), and
# records the calls that change something.
set -u
D=$(dirname "$(realpath "$0")"); T=$(mktemp -d); bad=0 n=0
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/data" "$T/bin"
echo "INSTALLATION_UUID='host1'" >"$T/inventory"
# The script under test (or SCRIPT=), with its paths moved here
sed -e "s#^data=.*#data=$T/data#; s#^mark=.*#mark=$T/mark#; s#^xapi=.*#xapi=$T/xapi.conf#; s#^skip=.*#skip=$T/skip#; s#/etc/xensource-inventory#$T/inventory#" \
    -e "s#^export PATH=.*#export PATH=$T/bin:\$PATH#" "${SCRIPT:-$D/../rpm/storage-first-start}" >"$T/script"
cat >"$T/bin/xe" <<'X'
#!/bin/bash
[ -n "${LIMITED:-}" ] || { echo "xe without a time limit: $*" >&2; exit 3; }
[ -z "$FAIL" ] || [[ "$*" != $FAIL ]] || exit "${FAILRC:-1}"
case "$*" in
"host-list --minimal") [ -z "$AWAY" ] || [ ! -s "$TRIES" ] || exit 1; echo "$HOSTS" ;;
"sr-list name-label=Local storage type=rawfile --minimal") echo "$SRS" ;;
"sr-list uuid="*) u=${2#uuid=}; [[ ",$SRS,$OTHER," != *",$u,"* ]] || echo "$u" ;;
"pbd-list sr-uuid="*currently-attached=true*) u=${2#sr-uuid=sr}; [[ ",$WORKS," != *",pbd$u,"* ]] || echo "pbd$u" ;;
"pbd-list sr-uuid="*" device-config:device=$DISKS --minimal") [ "$PBDS" != none ] || exit 0; [ "$OURS" = none ] && exit 0; [ -n "$PBDS" ] && echo "$PBDS" || echo "pbd${2#sr-uuid=sr}" ;;
"pbd-list sr-uuid="*device-config*) ;;
"pbd-list sr-uuid="*) [ "$PBDS" != none ] || exit 0; [ -n "$PBDS" ] && echo "$PBDS" || echo "pbd${2#sr-uuid=sr}" ;;
"vdi-list sr-uuid="*) echo "$VDIS" ;;
"pbd-plug uuid="*) echo x >>"$TRIES"; [ "$(wc -l <"$TRIES")" -ge "$READY" ] && [[ ",$WORKS," == *",${2#uuid=},"* ]] ;;
"pool-list --minimal") echo pool1 ;;
"pool-param-get uuid=pool1 param-name=default-SR") echo "$DEFAULT" ;;
"host-param-get uuid=host1 param-name=crash-dump-sr-uuid") echo "$CRASH" ;;
"host-param-get uuid=host1 param-name=suspend-image-sr-uuid") echo "$SUSPEND" ;;
"pbd-destroy "* | "sr-forget "* | "pool-param-set "* | "host-param-set "* | pool-sync-database) echo "$*" >>"$LOG" ;;
*) echo "unexpected xe $*" >&2; exit 2 ;;
esac
X
# shellcheck disable=SC2016
{
printf '#!/bin/bash\necho "$1" >>"$SLEPT"\n' >"$T/bin/sleep"
printf '#!/bin/bash\n[ "$1" != 60 ] || export LIMITED=1; shift; exec "$@"\n' >"$T/bin/timeout"
}
chmod 755 "$T/bin/xe" "$T/bin/sleep" "$T/bin/timeout"
export LOG=$T/log TRIES=$T/tries SLEPT=$T/slept AWAY=""
# run NAME before|after WANTED: the changing calls, in order, "|" between them.
# RC= is the exit status it must have, 0 if not given, SAYS= a word in the error.
# MARK= is whether our mark is there at the end: 1 or 0, any if not given.
# A failure must say why, and nothing but a failed question may be in the errors
run() {
    : >"$LOG"; : >"$TRIES"; : >"$SLEPT"; n=$((n + 1))
    bash "$T/script" "$2" >/dev/null 2>"$T/err"; rc=$?
    got=$(paste -sd'|' "$LOG"); { echo; cat "$T/err"; } >"$T/err.all"
    [ "$got" = "$3" ] && [ $rc = "${RC:-0}" ] && grep -q "${SAYS:-}" "$T/err.all" && ! grep -qvE "^xe [a-z-]+ ended with status [0-9]+$|${SAYS:-^$}" "$T/err" &&
        { [ "${RC:-0}" = 0 ] || [ -s "$T/err" ]; } && { [ -z "${MARK:-}" ] || [ "$MARK" = "$([ -e "$T/mark" ] && echo 1 || echo 0)" ]; } && return
    echo "BAD  $1: rc $rc, got '$got', mark $([ -e "$T/mark" ] && echo 1 || echo 0)"; cat "$T/err"; bad=$((bad + 1))
}
disk=$(find /dev -maxdepth 1 -type b | head -1)
[ -n "$disk" ] || { echo "no block device to name"; exit 2; }
conf() { DISKS=${1// /,}; export DISKS; echo "TYPE='rawfile' PARTITIONS='$1'" >"$T/data/default-storage.conf"; }
conf "$disk"
none="<not in database>"
forget1="sr-forget uuid=sr1"
d="pool-param-set uuid=pool1 default-SR" c="host-param-set uuid=host1 crash-dump-sr-uuid" s="host-param-set uuid=host1 suspend-image-sr-uuid"
all="$d=sr1|$c=sr1|$s=sr1|pool-sync-database"
export OURS="" HOSTS=host1 SRS=sr1 OTHER="" PBDS="" VDIS="" WORKS=pbd1 READY=1 FAIL="" DEFAULT=$none CRASH=$none SUSPEND=$none

# before
SRS="" run "nothing recorded yet" before ""
run "storage works" before ""
READY=4 run "driver ready at the fourth try" before ""
READY=5 run "driver ready at the fifth try" before ""
n=$((n + 1)); [ "$(paste -sd, "$SLEPT")" = 5,5,5,5 ] || { echo "BAD  waits between the tries: $(paste -sd, "$SLEPT")"; bad=$((bad + 1)); }
WORKS="" run "never worked" before "$forget1"
WORKS="" AWAY=1 RC=1 SAYS="xe host-list" run "xapi goes away while pbd-plug runs" before ""
WORKS="" VDIS=vdi1 run "doesn't work, has a disk" before ""
WORKS="" HOSTS=host1,host2 run "doesn't work, pool" before ""
WORKS="" HOSTS=host2 run "doesn't work, another host" before ""
SRS=sr1,sr2 run "two, the second never worked" before ""
WORKS="" SRS=sr1,sr2 run "two, none worked" before ""
WORKS=pbd1 PBDS=pbd1,pbd9 run "two connections, the first works" before ""
WORKS=pbd9 PBDS=pbd1,pbd9 run "two connections, the second works" before ""
WORKS="" PBDS=pbd1,pbd9 run "two connections, none works" before "$forget1"
for f in "host-list*" "sr-list*" "pbd-list*" "vdi-list*" "sr-forget*"; do WORKS="" RC=1 FAIL=$f run "never worked, $f fails" before ""; done
WORKS="" PBDS=none run "cut in the middle of the forget: no connection left" before "$forget1"
WORKS="" FAIL="pbd-plug*" run "never worked, pbd-plug fails" before "$forget1"
for r in 124 127 137; do WORKS="" FAIL="pbd-plug*" FAILRC=$r RC=1 run "pbd-plug ends with $r" before ""; done
WORKS="" PBDS=pbd1,pbd9 FAIL="pbd-plug uuid=pbd9" FAILRC=124 RC=1 run "no answer from the second pbd-plug" before ""
conf "$T/nothing"; WORKS="" RC=1 SAYS=missing run "disk is missing" before ""
VDIS=vdi1 WORKS="" run "disk has another name, storage has a disk of a VM" before ""
run "disk has another name, storage works" before ""
conf "$T/script"; WORKS="" RC=1 SAYS=missing run "disk is a plain file" before ""
conf "$disk,$T/nothing"; WORKS="" RC=1 SAYS=missing run "second disk is missing" before ""
conf "$disk,$disk"; WORKS="" run "two disks with a comma, never worked" before "$forget1"
# As host-installer writes them
conf "$disk $disk"; WORKS="" run "two disks with a space, never worked" before "$forget1"
conf "$disk"
# Somebody else's storage with the same name, on another disk that is away now
WORKS="" OURS=none MARK=0 SAYS="leaving it alone" run "on another disk" before ""
OURS=none MARK=1 run "on another disk, works" before ""
WORKS="" OURS=none VDIS=vdi1 MARK=1 run "on another disk, has a disk of a VM" before ""
WORKS="" FAIL="pbd-list*device-config*" RC=1 run "never worked, no answer about its disk" before ""
SRS="" MARK=1 run "the very first start leaves our mark" before ""
WORKS="" MARK=1 run "never worked, our mark" before "$forget1"
WORKS="" HOSTS=host1,host2 MARK=0 run "pool, our mark goes" before ""

# after
mark() { : >"$T/mark"; }
mark; MARK=0 run "nothing set, then done" after "$all"
mark; DEFAULT=sr1 CRASH=sr1 SUSPEND=sr1 MARK=0 run "all set: written down, done" after "pool-sync-database"
mark; DEFAULT=sr1 CRASH=sr1 SUSPEND=sr1 FAIL="pool-sync-database" MARK=1 run "all set, still not written down: again" after ""
n=$((n + 1)); [ ! -s "$T/mark" ] || { echo "BAD  noted before it was written down"; bad=$((bad + 1)); }
for f in "sr-list*" "pbd-list*" "pool-list*" "pool-param-get*" "host-param-get*suspend*"; do
    rc=0; [ "$f" != "sr-list*" ] || rc=1
    mark; RC=$rc FAIL=$f MARK=1 run "$f fails: again at the next start" after ""
done
mark; FAIL="pool-param-set*" MARK=1 run "the default fails: again" after "$c=sr1|$s=sr1|pool-sync-database"
mark; FAIL="host-param-set*suspend*" MARK=1 run "the last one fails: again" after "$d=sr1|$c=sr1|pool-sync-database"
mark; FAIL="pool-sync-database" MARK=1 run "not written down: again" after "$d=sr1|$c=sr1|$s=sr1"
echo default >"$T/mark"; CRASH=sr1 MARK=0 run "cleared since it was made: stays cleared" after "$s=sr1|pool-sync-database"
printf 'default\ncrash\n' >"$T/mark"; FAIL="host-param-set*suspend*" MARK=1 run "two cleared, the third fails: again" after "pool-sync-database"
mark; FAIL="host-param-set*suspend*" MARK=1 run "two made, both written in the mark" after "$d=sr1|$c=sr1|pool-sync-database"
n=$((n + 1)); [ "$(cat "$T/mark")" = "default
crash" ] || { echo "BAD  the mark's text"; bad=$((bad + 1)); }
mark; DEFAULT=sr1 FAIL="host-param-set*crash*" MARK=1 run "storage-init made the first, the second fails" after "$s=sr1|pool-sync-database"
n=$((n + 1)); [ "$(sort "$T/mark" | paste -sd, )" = default,suspend ] || { echo "BAD  the mark after storage-init's own default: $(paste -sd, "$T/mark")"; bad=$((bad + 1)); }
SUSPEND=sr1 MARK=0 run "then the default is cleared: stays cleared" after "$c=sr1|pool-sync-database"
mark; OTHER=nfs DEFAULT=nfs MARK=0 run "another default by now: done, no change" after ""
mark; WORKS="" MARK=1 run "storage doesn't work: again" after ""
mark; HOSTS=host1,host2 MARK=0 run "in a pool now: done" after ""
mark; SRS="" MARK=0 run "no local storage: done" after ""
rm -f "$T/mark"
run "nothing set" after "$all"
DEFAULT="" CRASH="" SUSPEND="" run "nothing set, empty" after "$all"
DEFAULT=gone CRASH=gone SUSPEND=gone run "set to storages that don't exist" after "$all"
DEFAULT=sr1 CRASH=sr1 SUSPEND=sr1 run "all set" after ""
OTHER=nfs DEFAULT=nfs CRASH=nfs SUSPEND=nfs run "all set to another storage" after ""
DEFAULT=sr1 run "cut after the default" after "$c=sr1|$s=sr1|pool-sync-database"
DEFAULT=sr1 CRASH=sr1 run "cut after the crash dumps" after "$s=sr1|pool-sync-database"
CRASH=sr1 SUSPEND=sr1 run "only the default missing" after "$d=sr1|pool-sync-database"
SRS="" run "no local storage" after ""
WORKS="" run "local storage doesn't work" after ""
SRS=sr1,sr2 WORKS=pbd1,pbd2 run "two that work" after ""
HOSTS=host1,host2 run "nothing set, pool" after ""
for f in "host-list*" "sr-list name*"; do RC=1 FAIL=$f run "nothing set, $f fails" after ""; done
for f in "sr-list uuid*" "pbd-list*" "pool-list*" "pool-param-get*" "host-param-get*crash*" "host-param-get*suspend*"; do FAIL=$f run "nothing set, $f fails" after ""; done

OTHER=there DEFAULT=there FAIL="sr-list uuid=there*" run "the first question fails: no change" after ""
OTHER=there CRASH=there FAIL="sr-list uuid=there*" run "one question of three fails: no change" after ""
SUSPEND=there OTHER=there FAIL="sr-list uuid=there*" run "the last question fails: no change" after ""

# both
echo UPGRADE=true >"$T/data/host.conf"
WORKS="" run "never worked, upgrade" before ""
run "nothing set, upgrade" after ""
echo UPGRADE=false >"$T/data/host.conf"
WORKS="" run "never worked, host.conf without upgrade" before "$forget1"
rm "$T/data/host.conf" "$T/data/default-storage.conf"
WORKS="" run "no local storage wanted" before ""
run "no local storage wanted" after ""
RC=0 run "no local storage wanted, no word" "" ""
conf "$disk"; RC=2 SAYS=usage run "no word" "" ""

# The udev driver: storage-init is told to skip its storages without it. The last
# file counts, and "after" doesn't touch the answer
mkdir "$T/xapi.conf.d"
udev() {
    n=$((n + 1)); bash "$T/script" "${3:-before}" >/dev/null 2>&1
    [ "$(cat "$T/skip" 2>/dev/null)" = "$2" ] || { echo "BAD  udev, $1: '$(cat "$T/skip" 2>/dev/null)'"; bad=$((bad + 1)); }
}
no=CC_PREPARATIONS=true
rm -f "$T/skip"; udev "no configuration, after" "" after
udev "no configuration" "$no"
echo "sm-plugins = ext udev nfs" >"$T/xapi.conf"; udev "xapi.conf only" ""
echo "sm-plugins=rawfile iso file ext" >"$T/xapi.conf.d/riscv.conf"; udev "edited file without it" "$no"
echo "sm-plugins=rawfile udevil" >"$T/xapi.conf.d/riscv.conf"; udev "another word" "$no"
cp "$D/../rpm/conf/xapi-riscv.conf" "$T/xapi.conf.d/riscv.conf"; udev "our file" ""
echo "sm-plugins=rawfile iso file ext" >"$T/xapi.conf.d/riscv.conf"
cp "$D/../rpm/conf/xapi-riscv.conf" "$T/xapi.conf.d/riscv.conf.rpmnew"; udev "edited file, and ours as .rpmnew" ""
u=$D/../rpm/units/storage-init.service.d/riscv.conf; n=$((n + 1))
grep -qx "EnvironmentFile=-$(sed -n 's/^skip=//p' "$D/../rpm/storage-first-start")" "$u" || { echo "BAD  the unit doesn't read the answer"; bad=$((bad + 1)); }

# The unit: a failed "before" must stop storage-init, a failed "after" must not
u=$D/../rpm/units/storage-init.service.d/riscv.conf; n=$((n + 1)); x=/usr/libexec/xcpng-riscv/storage-first-start
[ "$(grep ^Exec "$u")" = "ExecStartPre=$x before
ExecStartPost=-$x after" ] || { echo "BAD  the unit file"; bad=$((bad + 1)); }
# The unit for the later starts: only with our mark, and after storage-init
u=$D/../rpm/units/xcpng-riscv-storage-defaults.service; n=$((n + 1))
{ grep -qx "ConditionPathExists=$(sed -n 's/^mark=//p' "$D/../rpm/storage-first-start")" "$u" &&
    grep -qx "ConditionPathExists=/var/lib/misc/ran-storage-init" "$u" && grep -q "^After=.*storage-init.service" "$u" &&
    grep -qx "ExecStart=$x after" "$u"; } || { echo "BAD  the second unit file"; bad=$((bad + 1)); }
echo "$((n - bad)) of $n cases right"
[ $bad = 0 ]
