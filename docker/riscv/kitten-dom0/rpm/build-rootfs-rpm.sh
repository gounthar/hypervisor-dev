#!/bin/bash
# Build an AlmaLinux Kitten dom0 image from the meta-xcpng toolstack RPMs,
# started by their own systemd units. The RISC-V pieces the RPM set does
# not have (our hotplug scripts, the QEMU keymap vncterm reads,
# the domU kernel and initrd) come from the dom0 payload, by a
# fixed list; the rest of the payload is not used.
#
# Runs as root in a riscv64 AlmaLinux Kitten container, with this
# directory's parent at /kd, and /in holding dom0-payload.tar.gz, the
# toolstack RPMs in /in/rpms and extra library RPMs (*.riscv64.rpm), and
# optionally /in/overlay, a tree copied as is onto the root last (site
# files: ssh keys, lab helpers, locally built tools):
#   docker run --rm --platform linux/riscv64 -v <kitten-dom0>:/kd:ro \
#     -v <in>:/in:ro -v <out>:/out quay.io/almalinuxorg/almalinux:10-kitten \
#     /kd/rpm/build-rootfs-rpm.sh
# SSH_PUBKEY=<file under /in> installs that public key (one or more
# lines) as root's authorized_keys. Without it the image has no key.
# Kitten's sshd refuses root passwords, so ssh is then closed and the
# serial console says how to add a key, unless the toolstack RPMs hold
# xcp-ng-config: it sets PermitRootLogin yes, as XCP-ng does on x86.
# ROOT_PW_HASH=<file under /in> sets root's password from the crypt hash
# on that file's first line (openssl passwd -6, or mkpasswd). It is
# required: without it, or with an empty file, the build stops at once.
# ROOT_PW_PUBLIC=1 builds without it, and root keeps the password of the
# dom0 payload, a public default: test images only, since xcp-ng-config
# lets SSH take root passwords.
set -euo pipefail

IN=${IN:-/in}
OUT=${OUT:-/out}
KD=$(cd "$(dirname "$0")/.." && pwd)
RD=$KD/rpm
R=${ROOT:-/rootfs}
IMG=$OUT/${IMG_NAME:-kitten-dom0-rpm.img}
# The local SR keeps its VDIs inside this filesystem: a Debian guest
# disk is 8 GiB, so 3 GiB was only ever enough for the dom0 itself
SIZE=${IMG_SIZE:-12G}
PAYLOAD=$IN/dom0-payload.tar.gz
SSH_PUBKEY=${SSH_PUBKEY:-}
ROOT_PW_HASH=${ROOT_PW_HASH:-}
ROOT_PW_PUBLIC=${ROOT_PW_PUBLIC:-}
log() { echo "== $*"; }

for f in "$PAYLOAD" "$IN"/rpms/xapi-core-*.rpm; do
  [ -f "$f" ] || {
    echo "Error: $f not found" >&2
    exit 1
  }
done
# xcp-ng-base is the repo file xcp-ng-config puts in the root. dnf reads it
# from there once the toolstack is in, but looks for its key in this
# container and fails. The image takes its XCP-ng packages from /in only.
DNF=(dnf -y -q --installroot="$R" --releasever=10 --setopt=install_weak_deps=False
  --setopt=tsflags=nodocs --disablerepo=xcp-ng-base)

# A plain password passed by mistake would land in /etc/shadow as it is:
# no login would match it, and the image would carry it in clear. Only a
# SHA-512 or yescrypt crypt string is accepted. Checked before
# anything is installed: it needs only head and grep.
# The hash is read once, here, and that checked value is what root gets.
roothash=
if [ -n "$ROOT_PW_HASH" ]; then
  roothash=$(head -n 1 "$ROOT_PW_HASH" 2>/dev/null || true)
  # shellcheck disable=SC2016 # a literal regex, $ is not a variable here
  if ! printf '%s\n' "$roothash" | grep -qE '^\$(6|y)\$[./A-Za-z0-9$=]+$'; then
    echo "Error: ROOT_PW_HASH $ROOT_PW_HASH does not start with a \$6\$ or \$y\$ crypt hash" >&2
    exit 1
  fi
elif [ "$ROOT_PW_PUBLIC" != 1 ]; then
  echo "Error: set ROOT_PW_HASH to a file under /in holding root's crypt hash," >&2
  echo "  made with: (umask 077; openssl passwd -6 >root-pw.hash)" >&2
  echo "or ROOT_PW_PUBLIC=1 to keep the payload's public default password" >&2
  echo "(test images only: SSH accepts root passwords with xcp-ng-config)" >&2
  exit 1
else
  echo "Warning: ROOT_PW_PUBLIC=1, root keeps the payload's public default password" >&2
fi

log "tools for the build"
dnf -y -q install binutils e2fsprogs shadow-utils cpio openssh >/dev/null
# Checked now, not after the hours of the build: a missing file, or a
# private key passed by mistake (it would end up readable in the image)
if [ -n "$SSH_PUBKEY" ]; then
  if grep -q 'PRIVATE KEY' "$SSH_PUBKEY" 2>/dev/null ||
    ! ssh-keygen -l -f "$SSH_PUBKEY"; then
    echo "Error: SSH_PUBKEY $SSH_PUBKEY is not an OpenSSH public key file" >&2
    exit 1
  fi
fi

log "Kitten base"
rm -rf "$R"
# As in build-rootfs.sh, plus what the toolstack's units and scripts use
# and check for at start-up (zstd for xenopsd, ethtool for xcp-networkd;
# sshd for xapi, which configures the SSH service at start-up and dies
# when systemctl cannot; chrony because a board without an RTC dom0 can
# reach boots with the build-time clock, and rpm then rejects every
# signature made after it; linux-firmware for NICs off the SoC, such as
# the Intel E810's DDP package, without which ice runs in safe mode;
# tcpdump to debug a bridge; and iptables, which xapi runs through
# nbd-firewall-config.sh on every network change: plain iptables
# commands, so the nft backend serves, the one Kitten ships;
# iscsi-initiator-utils for set-iscsi-initiator, which gives the host the
# iSCSI name xapi has for it)
"${DNF[@]}" install systemd systemd-udev bash python3 dnf iproute util-linux \
  kmod procps-ng coreutils findutils gawk sed grep tar gzip wget openssl \
  stunnel pam passwd shadow-utils hostname less vim-minimal e2fsprogs libnl3 \
  ncurses iputils json-c zstd ethtool openssh-server \
  openssh-clients chrony linux-firmware tcpdump iptables-nft \
  iscsi-initiator-utils
# /usr/sbin/iptables is an alternatives link made by iptables-nft's
# scriptlet: check that it points at the nft binary. Not by running
# iptables -V: that opens an nf_tables socket, which qemu-user (and a
# kernel without nf_tables) refuses with "Protocol not supported".
if [ "$(readlink "$R/etc/alternatives/iptables")" != /usr/sbin/iptables-nft ] ||
  [ ! -x "$R/usr/sbin/iptables-nft" ]; then
  echo "Error: no iptables alternative in the root" >&2
  exit 1
fi
shopt -s nullglob
extra=("$IN"/*.riscv64.rpm)
if [ ${#extra[@]} -gt 0 ]; then
  log "local library RPMs: ${extra[*]##*/}"
  "${DNF[@]}" install "${extra[@]}"
fi

log "toolstack RPMs"
# dnf resolves the whole set against Kitten. Scriptlets are off: they
# assume an XCP-ng host; the units are enabled below instead.
toolstack=()
for r in "$IN"/rpms/*.rpm; do
  case "$(rpm -qp --qf '%{NAME}' "$r")" in
  *-devel | *-doc | *-tests | *simulator* | *debuginfo | *debugsource | \
    xapi-storage-ocaml-plugin-runtime | xapi-sdk | busybox-petitboot) ;;
  *) toolstack+=("$r") ;;
  esac
done
rpm --root "$R" -qa --qf '%{NAME}\n' | sort >/tmp/with-scripts
dnf -y -q --installroot="$R" --releasever=10 --setopt=install_weak_deps=False \
  --setopt=tsflags=nodocs,noscripts install "${toolstack[@]}"
rpm --root "$R" -qa --qf '%{NAME}\n' | sort | comm -13 /tmp/with-scripts - >/tmp/noscripts
echo "installed ${#toolstack[@]} toolstack RPMs"
# xapi refuses to start without this helper of the sm packages
[ -x "$R/opt/xensource/libexec/set-iscsi-initiator" ] || {
  echo "Error: no set-iscsi-initiator in the image, are the sm RPMs in $IN/rpms?" >&2
  exit 1
}

# XCP-ng's firewall rules: a trigger of xcp-ng-release-config patches them
# into the stock /etc/sysconfig/iptables when the iptables service package
# is installed, and the line above runs no trigger. Install that package
# again with scriptlets on, so that the trigger writes the rules; it loads
# nothing here, since systemd does not run in this root. The package's own
# scriptlet applies XCP-ng's preset (enable iptables.service) only on a
# first install, so do that here.
# Without this xapi saves its one port 80 rule as the whole rule set, and
# dom0 accepts everything. Older rounds do not pull the package in.
if rpm --root "$R" -q iptables-nft-services >/dev/null 2>&1; then
  log "firewall rules"
  "${DNF[@]}" reinstall iptables-nft-services
  chroot "$R" systemctl preset iptables.service
  if ! grep -q '^-A RH-Firewall-1-INPUT -j REJECT' "$R/etc/sysconfig/iptables" ||
    [ ! -L "$R/etc/systemd/system/multi-user.target.wants/iptables.service" ]; then
    echo "Error: the XCP-ng firewall rules are not in the image" >&2
    exit 1
  fi
else
  echo "Warning: no iptables-nft-services in this round: dom0 will accept every connection" >&2
fi

log "RISC-V extras from the payload"
extras=(
  ./usr/lib/xenopsd/vif-riscv ./usr/lib/xenopsd/block-riscv
  ./usr/libexec/xenopsd-stub
  ./usr/libexec/gen-xensource-inventory ./usr/bin/xe-vm-from-cfg
  ./usr/share/qemu/keymaps/en-us ./domu
)
tar -C "$R" -xzf "$PAYLOAD" "${extras[@]}"
# Accounts vncterm needs (its RPM makes them in %pre, and scriptlets are
# off), from the payload, and root's password
tar -xzOf "$PAYLOAD" ./etc/passwd | while IFS=: read -r name _ uid gid _ home shell; do
  [ "$name" = root ] && continue
  grep -q "^$name:" "$R/etc/passwd" && continue
  chroot "$R" groupadd -g "$gid" "$name" 2>/dev/null || true
  chroot "$R" useradd -u "$uid" -g "$gid" -d "$home" -s "$shell" -M "$name"
done
# Same for the accounts of xenopsd (qemu, qemu_base, swtpm_base) and xcp-rrdd
# (group rrdmetrics): replay their %pre, so the uids stay the packages' own.
# pygrub-wrapper drops to qemu_base's uid and crashes without it.
for p in xenopsd xcp-rrdd; do
  pre=$(rpm --root "$R" -q --qf '%{PREIN}' "$p")
  chroot "$R" /bin/sh -c "$pre"
done
for a in "passwd qemu" "passwd qemu_base" "passwd swtpm_base" "group rrdmetrics"; do
  # shellcheck disable=SC2086 # two words on purpose: database and name
  chroot "$R" getent $a >/dev/null || { echo "missing account: $a" >&2; exit 1; }
done
# The kernel package runs depmod in %post. Without that index no module loads
# on demand: iptables finds no nf_tables and xapi does not come up.
for m in "$R"/usr/lib/modules/*/kernel; do
  [ -d "$m" ] || continue
  kver=$(basename "$(dirname "$m")")
  chroot "$R" depmod "$kver"
  [ -s "$R/usr/lib/modules/$kver/modules.dep" ] || { echo "no module index for $kver" >&2; exit 1; }
done
if [ -n "$ROOT_PW_HASH" ]; then
  echo "root password from ROOT_PW_HASH"
else
  roothash=$(tar -xzOf "$PAYLOAD" ./etc/shadow | awk -F: '$1 == "root" { print $2 }')
  echo "root password from the payload (ROOT_PW_PUBLIC=1: public default)"
fi
[ -n "$roothash" ] && chroot "$R" usermod -p "$roothash" root

log "RISC-V configuration"
install -D -m 644 "$RD/conf/xapi-riscv.conf" "$R/etc/xapi.conf.d/riscv.conf"
# The Tools SR (type iso) only plugs once its directory exists; no package
# creates it, and no riscv64 guest tools ISO goes in it yet.
install -d -m 755 "$R/opt/xensource/packages/iso"
install -D -m 644 "$RD/conf/xenopsd-riscv.conf" "$R/etc/xenopsd.conf.d/riscv.conf"
# Linux bridges, not Open vSwitch (not built for riscv64)
install -D -m 644 "$RD/conf/network.conf" "$R/etc/xensource/network.conf"
# networkd bridges with brctl, which Kitten lacks: an ip link shim (it
# has no conf.d)
install -D -m 755 "$RD/brctl" "$R/usr/libexec/xcpng-riscv/brctl"
echo "brctl=/usr/libexec/xcpng-riscv/brctl" >>"$R/etc/xcp-networkd.conf"
# The K3's onboard NIC is eth0, as on an XCP-ng host (udev applies the
# .link before anything configures the port). With interface-rename-data
# present, xcp-networkd takes the device order from the eth<N> names, as
# after XCP-ng's own interface-rename, so eth0's bridge is xenbr0, not
# breth0. Without it networkd sorts with biosdevname, which riscv64 does
# not have: the sort fails at every start, and every bridge is br<dev>.
install -D -m 644 "$RD/conf/10-xcpng-k3-eth0.link" \
  "$R/etc/systemd/network/10-xcpng-k3-eth0.link"
install -d -m 755 "$R/etc/sysconfig/network-scripts/interface-rename-data"
# Scatter-gather off on the K3's GMACs: guest TX through them is corrupt
# without it (no SWIOTLB_XEN on RISC-V; the rule says why)
install -D -m 644 "$RD/conf/99-xen-nic-no-sg.rules" \
  "$R/etc/udev/rules.d/99-xen-nic-no-sg.rules"
# The raw-file SR driver. From here, not from the payload: a payload is
# often reused, and an old one brought back a driver without vdi_clone.
for op in vdi_clone vdi_snapshot vdi_update; do
  grep -qE "^([a-z_]+ \| )*$op( \||\))" "$RD/rawfileSR" || { echo "rawfileSR has no $op" >&2; exit 1; }
done
install -D -m 755 "$RD/rawfileSR" "$R/opt/xensource/sm/rawfileSR"
install -D -m 755 "$RD/host-setup" "$R/usr/libexec/xcpng-riscv/host-setup"
install -D -m 755 "$RD/vncterm-guest" "$R/usr/libexec/xcpng-riscv/vncterm-guest"
install -D -m 755 "$RD/firstboot" "$R/usr/libexec/xcpng-riscv/firstboot"
install -D -m 755 "$RD/k3-fan" "$R/usr/libexec/xcpng-riscv/k3-fan"
# xapi's firewall-port plugin saves rules with the init script of
# iptables-nft-services: without it the save exits 127 and xapi fails its
# first start of every boot. Rounds that do not pull that package in get
# a stand-in that only saves.
[ -e "$R/usr/libexec/iptables/iptables.init" ] ||
  install -D -m 755 "$RD/iptables.init" "$R/usr/libexec/iptables/iptables.init"
install -D -m 755 "$KD/dom0term.sh" "$R/usr/libexec/xcpng-riscv/dom0term.sh"
echo xcp-ng-riscv64 >"$R/etc/hostname"
printf '/dev/vda / ext4 defaults 0 1\n' >"$R/etc/fstab"

log "units"
cp -r "$RD"/units/* "$R/etc/systemd/system/"
# Xen's own units come with xen-tools; xenconsoled's log settings are in
# the xenconsoled.service.d drop-in copied above
# dbus: the release package's preset disables everything it doesn't name, and
# dbus.socket and systemd-logind then fail at boot (no dbus.service alias)
for u in dbus-broker.service dbus.socket \
  proc-xen.mount xenstored.service xenconsoled.service xen-init-dom0.service \
  xcpng-riscv-host.service xcpng-riscv-firstboot.service dom0term.service \
  v6d.service gencert.service wsproxy.socket toolstack.target chronyd.service \
  xcpng-k3-fan.service clock-stamp.timer; do
  chroot "$R" systemctl enable "$u"
done
# The packages installed with noscripts never applied their presets, which
# start storage, multipath and first-boot setup among others. enable-only:
# what the loop above enables on purpose stays, whatever a preset says.
# Masked units (links to /dev/null) have no preset to apply.
mapfile -t units < <(xargs rpm --root "$R" -ql </tmp/noscripts |
  grep -E '^/(usr/lib|etc)/systemd/system/[^/@]+\.(service|socket|timer|path|target|slice)$' |
  while read -r u; do [ "$(readlink "$R$u")" = /dev/null ] || echo "${u##*/}"; done | sort -u)
[ ${#units[@]} -gt 0 ] || { echo "no units in the toolstack packages" >&2; exit 1; }
chroot "$R" systemctl preset --preset-mode=enable-only "${units[@]}"
# sm's install script enables this one by hand, no preset names it
[ ! -e "$R/usr/lib/systemd/system/sr_health_check.timer" ] ||
  chroot "$R" systemctl enable sr_health_check.timer
# The installer makes this directory on x86; generate-iscsi-iqn writes there
install -d -m 755 "$R/etc/firstboot.d/data"
# chrony-wait holds time-sync.target until NTP answers, xapi starts after
# that target, and xapi is what brings the management interface up: the
# wait cannot succeed and always runs to its 120 s timeout
chroot "$R" systemctl mask chrony-wait.service
chroot "$R" systemctl set-default multi-user.target
ldconfig -r "$R"

log "shared libraries the dom0 binaries need"
# Every NEEDED soname of every ELF the toolstack RPMs and the extras
# brought: install what Kitten provides, report what it does not
missing=()
while read -r so; do
  found=
  for d in /usr/lib64 /usr/lib /lib64 /lib; do
    [ -e "$R$d/$so" ] && found=1 && break
  done
  [ -n "$found" ] && continue
  if "${DNF[@]}" install "$so()(64bit)" >/dev/null 2>&1; then
    echo "installed for $so"
  else
    missing+=("$so")
  fi
done < <({
  # Regular files only: a package may own a directory it shares with
  # others (xcp-ng-config owns /usr/lib/systemd), and the find below would
  # scan everybody's files in it. The extras are directories on purpose.
  for r in "${toolstack[@]}"; do
    rpm -qp --qf '[%{FILEMODES:perms} %{FILENAMES}\n]' "$r"
  done | sed -n 's/^-[^ ]* //p'
  printf '%s\n' "${extras[@]#.}"
} | sort -u | while read -r f; do
  # Not every file is ELF: readelf fails on those, and under pipefail
  # and errexit that would end the scan silently at the first one
  if [ -d "$R$f" ]; then
    find "$R$f" -type f
  elif [ -f "$R$f" ] && [ ! -L "$R$f" ]; then
    echo "$R$f"
  fi
done | while read -r p; do
  { readelf -d "$p" 2>/dev/null || true; } | sed -n 's/.*(NEEDED).*\[\(.*\)\]/\1/p'
done | sort -u | tee "$OUT/rpm-dom0-sonames.txt")
ldconfig -r "$R"
[ -s "$OUT/rpm-dom0-sonames.txt" ] || {
  echo "Error: no NEEDED entries found" >&2
  exit 1
}
echo "checked $(wc -l <"$OUT/rpm-dom0-sonames.txt") sonames"
if [ ${#missing[@]} -gt 0 ]; then
  echo "NOT RESOLVED: ${missing[*]}"
  exit 3
fi

# Keep a later dnf update on dom0 from replacing what the toolstack RPMs
# were built against (json-c, lzo and OCaml, all from Kitten), or
# installing a Kitten kernel dom0 never boots. yajl is not listed: only our
# own repository has it, so an exclude would block nothing but our updates.
# Written only now: dnf reads the installroot's dnf.conf first, and an
# exclude also hides command-line RPMs, so earlier it would have stopped
# this build installing json-c. Before the overlay, so a site dnf.conf
# still wins.
log "dnf exclusions"
grep -q '^\[main\]' "$R/etc/dnf/dnf.conf" || {
  echo "Error: no [main] section in $R/etc/dnf/dnf.conf" >&2
  exit 1
}
sed -i '/^\[main\]/a excludepkgs=ocaml* json-c lzo kernel-core' "$R/etc/dnf/dnf.conf"

# root's SSH key, before the overlay so a site authorized_keys there still
# wins. No SELinux policy is installed in this root, so no labels to set.
if [ -n "$SSH_PUBKEY" ]; then
  log "root SSH key"
  install -d -m 700 -o 0 -g 0 "$R/root/.ssh"
  install -m 600 -o 0 -g 0 "$SSH_PUBKEY" "$R/root/.ssh/authorized_keys"
elif ! grep -qsiE '^[[:space:]]*PermitRootLogin[[:space:]]+yes' \
  "$R"/etc/ssh/sshd_config.d/*.conf; then
  # agetty shows /etc/issue.d above the console login prompt; host-setup
  # deletes the file once root has a key. Short lines: the serial
  # console drops characters on long ones.
  install -d -m 755 "$R/etc/issue.d"
  cat >"$R/etc/issue.d/xcpng-ssh-key.issue" <<'ISSUE'
No SSH key in this image: ssh as root is closed.
Log in here as root, then add your public key:
  mkdir -m 700 -p /root/.ssh
  vi /root/.ssh/authorized_keys
  chmod 600 /root/.ssh/authorized_keys
Or rebuild with SSH_PUBKEY=<key.pub>.

ISSUE
fi

if [ -d "$IN/overlay" ]; then
  log "site overlay"
  # Owned by root whoever built the overlay, modes kept (helpers stay
  # executable); existing directories such as /root keep their own owner
  # and mode. cp -a copied the builder's uid and /root's 0775 too, and
  # sshd's StrictModes then refused /root/.ssh/authorized_keys.
  tar -C "$IN/overlay" --owner=0 --group=0 -cf - . |
    tar -C "$R" --no-overwrite-dir -xf -
  # An overlay /etc/shadow would replace the password set above
  if [ -n "$ROOT_PW_HASH" ] && [ -e "$IN/overlay/etc/shadow" ]; then
    chroot "$R" usermod -p "$roothash" root
    echo "overlay has /etc/shadow: root password set again from ROOT_PW_HASH"
  fi
fi

log "image"
"${DNF[@]}" clean all >/dev/null 2>&1 || true
du -sh "$R"
rm -f "$IMG.tmp"
truncate -s "$SIZE" "$IMG.tmp"
mkfs.ext4 -q -L kitten-dom0 -d "$R" "$IMG.tmp"
mv -f "$IMG.tmp" "$IMG"
ls -la "$IMG"
