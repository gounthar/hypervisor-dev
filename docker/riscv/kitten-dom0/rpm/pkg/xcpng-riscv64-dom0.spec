# The RISC-V parts of dom0 that no other package has: helper programs,
# settings and units. The dom0 image and the installer both need them.
# build-pkg.sh stages the files; the paths below are the whole contract.
%global debug_package %{nil}
Name:           xcpng-riscv64-dom0
Version:        1.0.0
Release:        16%{?dist}
Summary:        RISC-V helpers and settings for an XCP-ng dom0
License:        GPL-2.0-only
ExclusiveArch:  riscv64
Source0:        %{name}-%{version}.tar.gz
BuildRequires:  systemd-rpm-macros
Requires:       xcp-networkd vncterm
# File and ext storage: an older xapi fails to suspend or move such a VM
Requires:       xapi-core >= 26.4.0-0.riscv64.20261006.58
Requires:       xenopsd-xc >= 26.4.0-0.riscv64.20261006.58
Requires:       blktap
# suspend and migration of guests
Requires:       xcp-emu-manager
Requires:       iproute util-linux e2fsprogs
# New local storage is XFS, for snapshots of running VMs
Requires:       xfsprogs
# rawfile-changed
Requires:       python3
# xapi's remote logging
Requires:       rsyslog
# xe-backup-metadata: old backups of the pool's database
Requires:       logrotate
# %%post runs ntp-defaults: it edits chrony's file, with the servers that
# xapi-core names
Requires(post): chrony xapi-core sed grep
%{?systemd_requires}

%description
Helper programs, settings and systemd units an XCP-ng dom0 needs on
riscv64: Linux bridges without brctl, VIF and VBD scripts, the host
inventory, the first-boot network set-up.

%package -n xcpng-riscv64-board-k3
Summary:        SpacemiT K3 board settings for an XCP-ng dom0
Requires:       %{name} = %{version}-%{release}

%description -n xcpng-riscv64-board-k3
Fan service, network card name and network card settings of the
SpacemiT K3 board.

%package -n xcpng-riscv64-board-v100
Summary:        SpacemiT V100 board settings for an XCP-ng dom0
Requires:       %{name} = %{version}-%{release}

%description -n xcpng-riscv64-board-v100
Network card names (eth0 and eth1) of the SpacemiT V100 board.

%prep
%setup -q

%install
cp -a root/. %{buildroot}/
# The Tools SR (type iso) only plugs once its directory exists, and no
# other package creates it. No riscv64 guest tools ISO goes in it yet.
install -d -m 755 %{buildroot}/opt/xensource/packages/iso
# With this directory, xcp-networkd orders the cards by their eth<N>
# names, so eth0's bridge is xenbr0. Without it networkd calls
# biosdevname, which riscv64 doesn't have, and every bridge is br<dev>.
install -d -m 755 %{buildroot}/etc/sysconfig/network-scripts/interface-rename-data
# The x86 installer makes this one; generate-iscsi-iqn writes there
install -d -m 755 %{buildroot}/etc/firstboot.d/data

%post
%systemd_post xcpng-riscv-host.service xcpng-riscv-firstboot.service clock-stamp.timer
# Open vSwitch isn't built for riscv64. xcp-networkd owns the file, and a
# host's own choice must survive updates: first install only.
if [ $1 -eq 1 ]; then
    echo bridge > /etc/xensource/network.conf
    # chrony-wait can't succeed before xapi brings the management
    # interface up, and xapi waits for it: 120 s lost at every boot
    systemctl mask chrony-wait.service >/dev/null 2>&1 || :
    /usr/libexec/xcpng-riscv/ntp-defaults || :
else
    # Up to release 14 each start switched SSH on. Now only the first one
    # does, and this host has had it.
    touch /var/lib/misc/xcpng-riscv-ssh || :
fi

%posttrans
# Hosts made from our disk images have an older route guard in /etc, which
# would win over the packaged one. Remove only that one.
if grep -qs '^ExecStart=/usr/local/sbin/mgmt-route-guard.sh' /etc/systemd/system/mgmt-route-guard.service; then
    rm -f /etc/systemd/system/mgmt-route-guard.service /etc/systemd/system/mgmt-route-guard.timer \
        /etc/systemd/system/timers.target.wants/mgmt-route-guard.timer /usr/local/sbin/mgmt-route-guard.sh
fi
# Units that an update brings start only at the next boot. The time would then
# not be saved at the shutdown before it, and could go back once.
if [ -d /run/systemd/system ]; then
    systemctl daemon-reload >/dev/null 2>&1 || :
    systemctl start --no-block clock-stamp-shutdown.service mgmt-route-guard.timer >/dev/null 2>&1 || :
    sysctl -q -p /usr/lib/sysctl.d/91-xcpng-riscv.conf >/dev/null 2>&1 || :
fi

%preun
%systemd_preun xcpng-riscv-host.service xcpng-riscv-firstboot.service clock-stamp.timer clock-stamp-shutdown.service mgmt-route-guard.timer

%postun
%systemd_postun xcpng-riscv-host.service xcpng-riscv-firstboot.service clock-stamp.timer clock-stamp-shutdown.service mgmt-route-guard.timer
if [ $1 -eq 0 ]; then systemctl unmask chrony-wait.service >/dev/null 2>&1 || :; fi

%post -n xcpng-riscv64-board-k3
%systemd_post xcpng-k3-fan.service

%preun -n xcpng-riscv64-board-k3
%systemd_preun xcpng-k3-fan.service

%files
%dir /usr/libexec/xcpng-riscv
/usr/libexec/xcpng-riscv/brctl
/usr/libexec/xcpng-riscv/host-setup
/usr/libexec/xcpng-riscv/firstboot
/usr/libexec/xcpng-riscv/https-cert
/usr/libexec/xcpng-riscv/keep-kernels
/usr/libexec/xcpng-riscv/vncterm-guest
/usr/libexec/xcpng-riscv/dom0term.sh
/usr/libexec/xcpng-riscv/rawfile-changed
/usr/libexec/xcpng-riscv/mgmt-route-guard
/usr/libexec/xcpng-riscv/storage-first-start
/usr/libexec/xcpng-riscv/ntp-defaults
/usr/libexec/xenopsd-stub
/usr/libexec/gen-xensource-inventory
/usr/lib/xenopsd/vif-riscv
/usr/lib/xenopsd/block-riscv
/usr/bin/xe-vm-from-cfg
/opt/xensource/sm/rawfileSR
%config(noreplace) /etc/xapi.conf.d/riscv.conf
%config(noreplace) /etc/xenopsd.conf.d/riscv.conf
%config(noreplace) /etc/multipath/conf.d/xcpng-riscv.conf
%config(noreplace) /etc/rsyslog.d/xenserver.conf
/etc/systemd/system/syslog.target
%dir /etc/xcp-networkd.conf.d
%config(noreplace) /etc/xcp-networkd.conf.d/riscv.conf
/usr/lib/systemd/system-preset/80-xcpng-riscv.preset
/usr/lib/sysctl.d/91-xcpng-riscv.conf
/usr/lib/systemd/system/xcpng-riscv-host.service
/usr/lib/systemd/system/xcpng-riscv-firstboot.service
/usr/lib/systemd/system/xcpng-riscv-https-cert.service
/usr/lib/systemd/system/xcpng-riscv-keep-kernels.service
/usr/lib/systemd/system/xcpng-riscv-smbios.service
# A link in the package: presets don't enable a new unit on an update
/usr/lib/systemd/system/multi-user.target.wants/xcpng-riscv-keep-kernels.service
/usr/lib/systemd/system/multi-user.target.wants/xcpng-riscv-https-cert.service
/usr/lib/systemd/system/multi-user.target.wants/xcpng-riscv-smbios.service
/usr/lib/systemd/system/xcpng-riscv-storage-defaults.service
/usr/lib/systemd/system/multi-user.target.wants/xcpng-riscv-storage-defaults.service
/usr/lib/systemd/system/clock-stamp.service
/usr/lib/systemd/system/clock-stamp.timer
/usr/lib/systemd/system/clock-stamp-shutdown.service
/usr/lib/systemd/system/multi-user.target.wants/clock-stamp-shutdown.service
/usr/lib/systemd/system/mgmt-route-guard.service
/usr/lib/systemd/system/mgmt-route-guard.timer
/usr/lib/systemd/system/timers.target.wants/mgmt-route-guard.timer
/usr/lib/systemd/system/*.service.d/riscv.conf
%dir /opt/xensource/packages/iso
%dir /etc/sysconfig/network-scripts/interface-rename-data
%dir /etc/firstboot.d/data

%files -n xcpng-riscv64-board-k3
/usr/libexec/xcpng-riscv/k3-fan
/usr/lib/systemd/system/xcpng-k3-fan.service
/usr/lib/systemd/system-preset/80-xcpng-k3.preset
/etc/systemd/network/10-xcpng-k3-eth0.link
/etc/udev/rules.d/99-xen-nic-no-sg.rules

%files -n xcpng-riscv64-board-v100
/etc/systemd/network/10-xcpng-v100-eth0.link
/etc/systemd/network/10-xcpng-v100-eth1.link

%changelog
* Sat Jan 02 2027 Bruno Verachten <gounthar@gmail.com> - 1.0.0-16
- Don't let other services wait for rsyslog, which waits for the network: with
  package 15, systemd could leave out xcp-networkd, and a new host then had no
  network and no storage

* Sat Jan 02 2027 Bruno Verachten <gounthar@gmail.com> - 1.0.0-15
- SSH stays off when it was switched off in the console menu or in Xen
  Orchestra, or by the installer's answer file: until now each start switched
  it on again
- Emergency Network Reset: wait until xapi has finished it. The first-boot
  service could fail, or replace the address that was asked for
- New hosts: use XAPI's default time servers instead of AlmaLinux's, so that the
  console menu no longer says that NTP is off
- Sending the logs to another machine works. Nothing did it before: if a log
  server was already set, set it again
- New hosts get the "Removable storage" and "DVD drives" storages, as on x86.
  The console menu can then save a bug report on a USB stick
- Metadata backup: remove old copies of the pool's database

* Fri Jan 01 2027 Bruno Verachten <gounthar@gmail.com> - 1.0.0-14
- Save the SMBIOS tables that xen-efi-loader 1.0.0-10 puts in the device tree,
  so that XAPI and xsconsole can show the BIOS and the system's name
- New hosts: if the default storage couldn't be set in the first start, each
  later start tries again until it has worked. An admin's own storage on
  another disk that is also called Local storage is not forgotten

* Thu Dec 31 2026 Bruno Verachten <gounthar@gmail.com> - 1.0.0-13
- A power cut during the first start could leave a new host without a default
  storage, or with a local storage that never works. In most cases the next
  start now finishes the job. This is for new hosts. On one that already has
  no default storage, set it once by hand, and the one for suspended VMs too

* Thu Dec 31 2026 Bruno Verachten <gounthar@gmail.com> - 1.0.0-12
- New storage types file and ext: a running VM whose disks are on them can move
  to another host with its disks (experimental). rawfile stays as it is
- Restart the host or run xe-toolstack-restart after the update: xapi reads the
  list of storage types at its start. If you changed
  /etc/xapi.conf.d/riscv.conf, add "file ext" to sm-plugins there yourself.
  After going back to an older release, restart the host
- A disk that can't be removed from xapi's list after its file is deleted is no
  longer an error

* Wed Dec 30 2026 Bruno Verachten <gounthar@gmail.com> - 1.0.0-11
- A timer puts the default route back when the management network has an
  address and no route. Until now such a host could not be reached. To run a
  host without a default route: systemctl mask --now mgmt-route-guard.timer
- The time is saved at shutdown too: without a clock chip, a restart could
  take the date back by almost a day
- The host restarts 10 seconds after a panic of a running dom0. Until now it
  stayed dead until someone reset it
- What VMs print on their consoles is no longer logged in dom0, as on XCP-ng for
  x86: nothing limited these files. Old ones in /var/log/xen/console can be
  deleted

* Tue Dec 29 2026 Bruno Verachten <gounthar@gmail.com> - 1.0.0-10
- multipath: no friendly names, as on XCP-ng 8.3 for x86. With them, an iSCSI
  storage could not be created on the Arm port
- https-cert: the host makes its own HTTPS certificate once it has an address.
  Until now, every installed host kept the pool's one, which doesn't name it

* Tue Dec 29 2026 Bruno Verachten <gounthar@gmail.com> - 1.0.0-9
- rawfileSR: changed block tracking on XFS storage, so that a delta backup
  over NBD reads and sends only what changed.
  VDI.data_destroy keeps the data of a snapshot on the disk: only
  VDI.destroy deletes it
- rawfileSR: the size of a new or grown disk is a multiple of 2 MiB. The
  backup of a disk with data past the last whole 2 MiB could not be restored

* Mon Dec 28 2026 Bruno Verachten <gounthar@gmail.com> - 1.0.0-8
- rawfileSR: new storage on a partition is XFS, so that a snapshot of a
  running VM works and takes no extra space at first. Existing ext4 storage
  stays as it is, and there a VM must still be halted for a snapshot
- rawfileSR: make the disk of a halted VM bigger
- rawfileSR: a power cut or a lost answer of xapi no longer leaves a disk
  record without its file

* Sat Dec 26 2026 Bruno Verachten <gounthar@gmail.com> - 1.0.0-7
- Use the real emu-manager, so that guests can be suspended and migrated
  (gounthar/xcpng-riscv64-stack#516)

* Fri Dec 25 2026 Bruno Verachten <gounthar@gmail.com> - 1.0.0-6
- An SR scan finds the disk files that XAPI doesn't know, e.g. after a new
  installation (gounthar/xcpng-riscv64-stack#495)
- Say so when the file of a deleted disk can't be removed

* Thu Dec 24 2026 Bruno Verachten <gounthar@gmail.com> - 1.0.0-5
- Keep the older kernels when dnf autoremove runs
  (gounthar/xcpng-riscv64-stack#474)
- Reserve at least 16 MB for urgent allocations in a small dom0
  (gounthar/xcpng-riscv64-stack#481)

* Wed Dec 23 2026 Bruno Verachten <gounthar@gmail.com> - 1.0.0-4
- Add xcpng-riscv64-board-v100: names of the onboard network ports
  (gounthar/xcpng-riscv64-stack#443)

* Wed Dec 23 2026 Bruno Verachten <gounthar@gmail.com> - 1.0.0-3
- rawfileSR: refuse an empty path or device, instead of making the SR in RAM
  (gounthar/xcpng-riscv64-stack#451)

* Wed Dec 23 2026 Bruno Verachten <gounthar@gmail.com> - 1.0.0-2
- rawfileSR: take snapshots, and keep the disks on a partition, so that an
  installed host has local storage (gounthar/xcpng-riscv64-stack#451)

* Wed Dec 23 2026 Bruno Verachten <gounthar@gmail.com> - 1.0.0-1
- First package: the files build-rootfs-rpm.sh put in the dom0 image
