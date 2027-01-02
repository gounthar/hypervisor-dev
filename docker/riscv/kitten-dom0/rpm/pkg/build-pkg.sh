#!/bin/bash
# Stage the RISC-V dom0 files from this tree and build their packages.
# Usage: build-pkg.sh OUTDIR [--source]. Needs rpmbuild and systemd-rpm-macros.
# --source only puts the source archive in OUTDIR, for a package builder that
# has the spec; the same tree always gives the same archive.
set -euo pipefail
RD=$(dirname "$(dirname "$(realpath "$0")")"); KD=$(dirname "$RD"); TI=$KD/../trixie/image
OUT=$(realpath "${1:?output directory}")
case ${2:-} in "" | --source) ;; *) echo "unknown option $2" >&2; exit 1 ;; esac
V=$(sed -n 's/^Version: *//p' "$RD/pkg/xcpng-riscv64-dom0.spec")
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
S=$T/xcpng-riscv64-dom0-$V; R=$S/root; L=$R/usr/libexec; U=$R/usr/lib/systemd/system
p() { install -D -m "$1" "$2" "$3"; }
for f in brctl host-setup vncterm-guest firstboot https-cert keep-kernels k3-fan rawfile-changed mgmt-route-guard storage-first-start ntp-defaults; do p 755 "$RD/$f" "$L/xcpng-riscv/$f"; done
p 755 "$KD/dom0term.sh" "$L/xcpng-riscv/dom0term.sh"
p 755 "$TI/xenopsd-stub" "$L/xenopsd-stub"
p 755 "$TI/gen-xensource-inventory" "$L/gen-xensource-inventory"
for f in vif-riscv block-riscv; do p 755 "$TI/$f" "$R/usr/lib/xenopsd/$f"; done
p 755 "$TI/xe-vm-from-cfg" "$R/usr/bin/xe-vm-from-cfg"
p 755 "$RD/rawfileSR" "$R/opt/xensource/sm/rawfileSR"
p 644 "$RD/conf/xapi-riscv.conf" "$R/etc/xapi.conf.d/riscv.conf"
p 644 "$RD/conf/xenopsd-riscv.conf" "$R/etc/xenopsd.conf.d/riscv.conf"
p 644 "$RD/conf/multipath-riscv.conf" "$R/etc/multipath/conf.d/xcpng-riscv.conf"
p 644 "$RD/conf/rsyslog-riscv.conf" "$R/etc/rsyslog.d/xenserver.conf"
p 644 "$RD/conf/syslog.target" "$R/etc/systemd/system/syslog.target"
p 644 "$RD/conf/sysctl-riscv.conf" "$R/usr/lib/sysctl.d/91-xcpng-riscv.conf"
install -d "$R/etc/xcp-networkd.conf.d" "$U" "$R/usr/lib/systemd/system-preset"
echo "brctl=/usr/libexec/xcpng-riscv/brctl" >"$R/etc/xcp-networkd.conf.d/riscv.conf"
cp -r "$RD"/units/* "$U/"
printf 'enable %s\n' xcpng-riscv-host.service xcpng-riscv-firstboot.service clock-stamp.timer \
  >"$R/usr/lib/systemd/system-preset/80-xcpng-riscv.preset"
echo "enable xcpng-k3-fan.service" >"$R/usr/lib/systemd/system-preset/80-xcpng-k3.preset"
for f in k3-eth0 v100-eth0 v100-eth1; do
  p 644 "$RD/conf/10-xcpng-$f.link" "$R/etc/systemd/network/10-xcpng-$f.link"
done
p 644 "$RD/conf/99-xen-nic-no-sg.rules" "$R/etc/udev/rules.d/99-xen-nic-no-sg.rules"
tar -C "$T" --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner --format=gnu \
  -cf - "xcpng-riscv64-dom0-$V" | gzip -9n >"$T/xcpng-riscv64-dom0-$V.tar.gz"
if [ "${2:-}" = --source ]; then
  cp "$T/xcpng-riscv64-dom0-$V.tar.gz" "$OUT/"
  exit 0
fi
rpmbuild -bb --target riscv64 --define "_topdir $T/rb" --define "_sourcedir $T" --define "_rpmdir $OUT" \
  "$RD/pkg/xcpng-riscv64-dom0.spec"
