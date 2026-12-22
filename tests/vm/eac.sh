#!/bin/bash
# In the VM, after setup.sh: the Easy Anti-Cheat service of the Epic Games Launcher (flatpak-remote overlay), installed by the
# host at deploy through Sysext=, Owns=, {app.extra} and When=install. /root/eac-overlay holds policy.ini and eac-install,
# /root/easyanticheat_eos_setup is Epic's real setup program. Throwaway machines only.
export GNUPGHOME=/root/gpg
check() { local name=$1; shift; local out; if out=$("$@" 2>&1); then echo "PASS $name"; else echo "FAIL $name: $(echo "$out" | tail -3 | tr '\n' ' ' | cut -c1-400)"; fi; }
ID=com.epicgames.launcher
S=(busctl call com.oculusdesktop.AppServices /com/oculusdesktop/AppServices com.oculusdesktop.AppServices)
U=(runuser -u spikeu -- env XDG_RUNTIME_DIR=/run/user/1001 DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1001/bus)
loginctl terminate-user newuser 2>/dev/null; loginctl disable-linger newuser 2>/dev/null; sleep 1; userdel -rf newuser 2>/dev/null
rm -rf /var/lib/flatpak/app/$ID /var/lib/extensions/easyanticheat_eos.raw /var/lib/easyanticheat_eos
APP=/var/lib/flatpak/app/$ID; C=$APP/x86_64/master/c1
mkdir -p $C/files/share/oculus-service $C/files/libexec $C/files/extra
ln -s c1 $APP/x86_64/master/active; ln -s x86_64/master $APP/current
cp /root/eac-overlay/policy.ini $C/files/share/oculus-service/
cp /root/eac-overlay/eac-install $C/files/libexec/; chmod 755 $C/files/libexec/eac-install
cp /root/easyanticheat_eos_setup $C/files/extra/; chmod 755 $C/files/extra/easyanticheat_eos_setup
(cd $C/files && sha256sum share/oculus-service/policy.ini libexec/* >share/oculus-service/files.sha256 &&
    gpg -q --batch --yes --detach-sign -o share/oculus-service/files.sig share/oculus-service/files.sha256)
printf '[Application]\nname=%s\n' $ID >$C/metadata
ORIGIN=oculus python3 -c "import os; from gi.repository import GLib; open('$C/deploy','wb').write(GLib.Variant('(ssasta{sv})', (os.environ['ORIGIN'], 'c', [], 0, {})).get_data_as_bytes().get_data())"
touch /var/lib/flatpak/.changed; sleep 6
digest=$("${S[@]}" Review s $ID | grep -o '\\"digest\\":\\"[0-9a-f]*' | grep -o '[0-9a-f]\{64\}')
echo "digest: $digest"
check nothing-before-approval bash -c '! test -e /var/lib/extensions/easyanticheat_eos.raw'
check approve "${U[@]}" "${S[@]}" Approve ss $ID "$digest"
touch /var/lib/flatpak/.changed; sleep 25
journalctl -u oculus-app-servicesd --since -1min --no-pager | tail -15
check sysext-file test -s /var/lib/extensions/easyanticheat_eos.raw
check sysext-root-owned bash -c '[[ $(stat -c %U:%a /var/lib/extensions/easyanticheat_eos.raw) == root:644 ]]'
check state-folder test -d /var/lib/easyanticheat_eos
check sysext-merged bash -c 'systemd-sysext status 2>&1 | grep -q easyanticheat_eos'
check unit-present systemctl cat easyanticheat_eos.socket
check socket-listening bash -c 'systemctl is-active easyanticheat_eos.socket && grep -q "@easyanticheat_eos" /proc/net/unix'
check users-authorized bash -c 'ls /var/lib/easyanticheat_eos/authorizedusers | grep -q 1001'
# A person added after the install is let in when the launcher starts: the settings daemon (stood in for by a copy of busctl at its
# path) asks for the app's OnLaunch action, as that person
id newuser >/dev/null 2>&1 || useradd -m -u 1002 newuser
loginctl enable-linger newuser
D=/usr/bin/com.oculusdesktop.settings-daemon
[ -e $D ] || touch $D; mountpoint -q $D || mount --bind /usr/bin/busctl $D
check not-yet-authorized bash -c '! test -e /var/lib/easyanticheat_eos/authorizedusers/1002'
launch() { runuser -u "$1" -- $D --system call com.oculusdesktop.AppServices /com/oculusdesktop/AppServices com.oculusdesktop.AppServices RunLaunchAction ss $ID "$2"; }
check launch-authorizes bash -c "$(declare -f launch); ID=$ID D=$D; launch newuser authorize | grep -q '^is 0'"
check new-user-authorized test -e /var/lib/easyanticheat_eos/authorizedusers/1002
check only-its-own-action bash -c "$(declare -f launch); ID=$ID D=$D; ! launch newuser install"
check not-from-other-programs bash -c "! runuser -u newuser -- busctl --system call com.oculusdesktop.AppServices /com/oculusdesktop/AppServices com.oculusdesktop.AppServices RunLaunchAction ss $ID authorize"
umount $D
# A game connects as its player; the service (socket-activated) answers and starts
check game-connect runuser -u spikeu -- python3 -c "
import socket; s=socket.socket(socket.AF_UNIX, socket.SOCK_SEQPACKET); s.settimeout(5); s.connect('\0easyanticheat_eos'); print('connected')"
sleep 2
check service-started bash -c 'journalctl -u easyanticheat_eos.service --no-pager | grep -q "Started\|Starting"' 
systemctl status easyanticheat_eos.service --no-pager 2>&1 | head -8
ausearch -m avc -ts recent 2>/dev/null | tail -15
[ -n "${KEEP:-}" ] && exit 0
rm -rf $APP; touch /var/lib/flatpak/.changed; sleep 15
check sysext-gone bash -c '! test -e /var/lib/extensions/easyanticheat_eos.raw'
check state-gone bash -c '! test -e /var/lib/easyanticheat_eos'
check sysext-unmerged bash -c '! systemd-sysext status 2>&1 | grep -q easyanticheat_eos'
