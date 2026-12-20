#!/bin/bash
# In the VM, after setup.sh: the domain apps' root actions run in (data/oculus-action.cil) does ordinary work and
# refuses every way of having something else run with more.
check() { local name=$1; shift; local out; if out=$("$@" 2>&1); then echo "PASS $name"; else echo "FAIL $name: $(echo "$out" | tail -2 | tr '\n' ' ' | cut -c1-200)"; fi; }
semodule -i /usr/share/oculus/selinux/oculus-action.cil
A() { systemd-run --quiet --wait --collect --pipe -p SELinuxContext=system_u:system_r:oculus_action_t:s0 \
          -p NoNewPrivileges=yes "$@"; }
refused() { ! A /usr/bin/sh -c "$1"; }

check in-the-domain bash -c '[[ $1 == *oculus_action_t* ]]' _ "$(A /usr/bin/id -Z | cat)"
check writes-files A /usr/bin/sh -c 'mkdir -p /var/lib/oas-contain && echo > /var/lib/oas-contain/x'
check mounts A /usr/bin/sh -c 'mount -t tmpfs none /mnt && umount /mnt'
check systemd-run refused 'systemd-run --wait /usr/bin/true'
check systemctl refused 'systemctl daemon-reload'
check system-bus refused 'busctl call org.freedesktop.systemd1 /org/freedesktop/systemd1 org.freedesktop.systemd1.Manager Reload'
check other-context refused 'runcon -t unconfined_service_t /usr/bin/true'
for f in /etc/systemd/system/oas-x.service /etc/udev/rules.d/oas-x /etc/polkit-1/rules.d/oas-x.rules \
         /etc/dbus-1/system.d/oas-x /etc/ld.so.preload /etc/profile.d/oas-x.sh /etc/oas-x; do
    check "write $f" refused "echo > $f"
    rm -f "$f"
done
check core-pattern refused 'cat /proc/sys/kernel/core_pattern > /proc/sys/kernel/core_pattern'
check raw-disk refused "exec 3>>$(lsblk -dnpo NAME,TYPE | awk '$2 == "disk" { print $1; exit }')"
rm -rf /var/lib/oas-contain
