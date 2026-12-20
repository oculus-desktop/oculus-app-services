#!/bin/bash
# In the VM, after setup.sh: devices, a socket between two services, host folders, capabilities, the sound server,
# CheckCaller and requirements. Needs devices-uhid.py and devices-probe.py beside it, and a VM with an SMBus (q35),
# `-device qemu-xhci -device usb-kbd -chardev file,id=c1,path=usbserial.log -device usb-serial,chardev=c1`
# (with a null chardev the serial adapter never appears).
here=$(dirname "$(readlink -f "$0")")
check() { local name=$1; shift; local out; if out=$("$@" 2>&1); then echo "PASS $name"; else echo "FAIL $name: $(echo "$out" | tail -3 | tr '\n' ' ' | cut -c1-600)"; fi; }
export GNUPGHOME=/root/gpg
semodule -i /usr/share/oculus/selinux/oculus-action.cil
U=(runuser -u spikeu -- env XDG_RUNTIME_DIR=/run/user/1001 DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1001/bus)
S=(busctl call com.oculusdesktop.AppServices /com/oculusdesktop/AppServices com.oculusdesktop.AppServices)
APP=/var/lib/flatpak/app/com.example.App
svc=com.oculusdesktop.Services.com.example.App
mkdir -p /var/lib/oas-test /etc/oas-test; chmod 1777 /var/lib/oas-test /etc/oas-test; echo from-etc >/etc/oas-test/file
rm -f /var/lib/oas-test/x

modprobe uhid
systemctl reset-failed oas-test-uhid 2>/dev/null
systemctl stop oas-test-uhid 2>/dev/null
systemd-run --quiet --unit=oas-test-uhid /usr/bin/python3 "$here/devices-uhid.py"
udevadm settle

# $1: the [Devices lights] Hid line, $2: extra services, $3: the commit
app() {
    rm -rf $APP; local C=$APP/x86_64/master/c$3; mkdir -p $C/files/share/oculus-service $C/files/libexec
    ln -s c$3 $APP/x86_64/master/active; ln -s x86_64/master $APP/current
    ( cd $C/files
    cp "$here/devices-probe.py" libexec/probe; chmod 755 libexec/probe
    cat >share/oculus-service/policy.ini <<P
[Manifest]
App=com.example.App

[Devices lights]
Description=Control the test lights
Hid=$1
Usb=0403:6001;0627:0001;
Buses=smbus;

[Service server]
Type=system
Activation=persistent
Exec=libexec/probe;server;{runtime}/s.sock
Devices=lights;
NeedsPrograms=/usr/bin/python3;

[Service daemon]
Type=system
Activation=persistent;dbus;
Exec=libexec/probe;daemon;{runtime}/s.sock
Uses=server
Policies=control;peek;

[Service host]
Type=system
Activation=persistent
Exec=libexec/probe;host
Paths=/var/lib/oas-test:rw;/etc/oas-test:ro;
Capabilities=CAP_NET_BIND_SERVICE;

[Service audio]
Type=user
Activation=persistent
Exec=libexec/probe;audio
Session=audio

[Policy control]
Name=Control
Description=Change the lights
Auth=yes
Active=yes

[Policy peek]
Name=Peek
Description=Read the lights
Auth=yes
$2
P
    sha256sum share/oculus-service/policy.ini libexec/* >share/oculus-service/files.sha256
    gpg -q --batch --yes --detach-sign -o share/oculus-service/files.sig share/oculus-service/files.sha256 )
    python3 -c "from gi.repository import GLib; open('$C/deploy','wb').write(GLib.Variant('(ssasta{sv})', ('oculus', 'c', [], 0, {})).get_data_as_bytes().get_data())"
    touch /var/lib/flatpak/.changed
}
approve() {
    local digest; digest=$("${S[@]}" Review s com.example.App | grep -o '\\"digest\\":\\"[0-9a-f]*' | grep -o '[0-9a-f]\{64\}')
    "${U[@]}" "${S[@]}" Approve ss com.example.App "$digest"
}
# A service answers its own app alone: a stand-in for the app is a process whose root holds the app's .flatpak-info
printf '[Application]\nname=com.example.App\n[Instance]\napp-path=/var/lib/flatpak/app/com.example.App/x86_64/master/c/files\n' >/var/tmp/flatpak-info; chmod 644 /var/tmp/flatpak-info
inapp=(bwrap --ro-bind /usr /usr --symlink usr/bin /bin --symlink usr/lib64 /lib64 --ro-bind /etc /etc --proc /proc --dev /dev
       --ro-bind /run /run --ro-bind /var/tmp /var/tmp --ro-bind /var/tmp/flatpak-info /.flatpak-info)
report() {  # system service, then a Python expression over the report `r`
    "${inapp[@]}" busctl --timeout=30 --json=short call $svc.$1 /t t.P Report | python3 -c 'import json,sys
r = json.loads(json.load(sys.stdin)["data"][0])
if not eval(sys.argv[1]): sys.exit(json.dumps(r))' "$2"
}
acl() { getfacl -cp /dev/hidraw* /dev/i2c-* /dev/bus/usb/*/* 2>/dev/null | grep -c 'group:oas-dev-'; }

app '1209:0001;1209:0003;' '' 1; sleep 5
approve >/dev/null; sleep 8
"${U[@]}" systemctl --user restart oculus-app-services-agent >/dev/null 2>&1; sleep 5
for s in server daemon host; do check "$s-running" systemctl is-active oas-com.example.App_$s.service; done

check listed-hid-opens report server 'r["devices"].get("hid 1209:0001") == "yes"'
check unlisted-hid-refused report server 'r["devices"].get("hid 1209:0002") not in (None, "yes")'
check security-key-refused report server 'r["devices"].get("hid 1209:0003") not in (None, "yes")'
check smbus-opens report server 'r["devices"].get("i2c") == "yes"'
check listed-usb-opens report server 'r["devices"].get("usb 0403:6001") == "yes"'
check keyboard-usb-refused report server 'r["devices"].get("usb 0627:0001") not in (None, "yes")'
check disk-refused report server 'r["devices"]["disk"] != "yes"'
check other-service-no-devices report daemon '"yes" not in r["devices"].values()'
check used-socket-reached report daemon 'r["server-socket"] == "yes"'
check stranger-no-acl bash -c '! runuser -u nobody -- sh -c "for n in /dev/hidraw* /dev/i2c-*; do test -w \$n && exit 0; done; exit 1"'

check host-in-action-domain report host '"oculus_action_t" in r["context"]'
check host-writes-shared report host 'r["write-shared"] == "yes"'
check host-reads-ro report host 'r["read-ro"] == "from-etc"'
check host-ro-refused report host 'r["write-ro"] != "yes"'
check host-etc-refused report host 'r["write-etc"] != "yes"'
check host-capability report host 'int(r["caps"], 16) == 1 << 10'

sleep 2
audio=$("${U[@]}" "${inapp[@]}" busctl --user --timeout=30 call $svc.audio /t t.P Report 2>&1)
check audio-reaches-pipewire bash -c '[[ $1 == *"pipewire\\\": \\\"yes"* ]]' _ "$audio"
check audio-no-session-bus bash -c '[[ $1 != *"session-bus-socket\\\": \\\"yes"* && $1 == *session-bus-socket* ]]' _ "$audio"

# CheckCaller
cat >/var/tmp/ask.py <<'P'
import sys
from gi.repository import Gio, GLib
print(Gio.bus_get_sync(Gio.BusType.SYSTEM).call_sync('com.oculusdesktop.Services.com.example.App.daemon', '/t', 't.P',
      'Ask', GLib.Variant('(s)', (sys.argv[1],)), None, 0, 30000, None).unpack()[0])
P
chmod 644 /var/tmp/ask.py
boxed() { "${U[@]}" "${inapp[@]}" python3 /var/tmp/ask.py "$1"; }
check caller-is-app bash -c '[[ $1 == "allowed 1001" ]] || { echo "$1"; false; }' _ "$(boxed peek 2>&1)"
check caller-not-at-computer bash -c '[[ $1 == refused*"Not authorized"* ]] || { echo "$1"; false; }' _ "$(boxed control 2>&1)"
check caller-unknown-policy bash -c '[[ $1 == refused* ]] || { echo "$1"; false; }' _ "$(boxed nothing 2>&1)"
check host-caller-refused bash -c '[[ $1 == *AccessDenied* ]] || { echo "$1"; false; }' _ "$("${U[@]}" python3 /var/tmp/ask.py peek 2>&1)"
# A person a parent has blocked the app for is refused too, and let in again when the block is lifted
cat >/var/tmp/block.py <<'P'
import sys, gi
gi.require_version('Malcontent', '0')
from gi.repository import Malcontent, Gio
b = Malcontent.AppFilterBuilder.new()
if sys.argv[1] == 'on':
    b.blocklist_flatpak_ref('app/com.example.App/x86_64/master')
Malcontent.Manager.new(Gio.bus_get_sync(Gio.BusType.SYSTEM)).set_app_filter(1001, b.end(), Malcontent.ManagerSetValueFlags.NONE, None)
P
python3 /var/tmp/block.py on
check blocked-app-refused bash -c '[[ $1 == *AccessDenied* ]] || { echo "$1"; false; }' _ "$(boxed peek 2>&1)"
python3 /var/tmp/block.py off
check unblocked-app-admitted bash -c '[[ $1 == "allowed 1001" ]] || { echo "$1"; false; }' _ "$(boxed peek 2>&1)"

# Taking an ID away takes its access back, without asking again
app '1209:0002;' '' 2; sleep 4; approve >/dev/null; sleep 12  # a new ID is a new question
check dropped-id-closed report server 'r["devices"].get("hid 1209:0001") != "yes"'
check added-id-opens report server 'r["devices"].get("hid 1209:0002") == "yes"'

# Requirements: an optional service that can't run is left out; a required one holds the app back
app '1209:0002;' '
[Service later]
Type=system
Activation=persistent
Exec=libexec/probe;later
MinPlatform=99.0
Required=no' 3; sleep 4; approve >/dev/null; sleep 10
check optional-left-out test ! -e /etc/systemd/system/oas-com.example.App_later.service
check rest-installed systemctl is-active oas-com.example.App_server.service
app '1209:0002;' '
[Service later]
Type=system
Activation=persistent
Exec=libexec/probe;later
NeedsLibraries=libnotthere.so.1;' 4; sleep 10
check required-refused test ! -e /etc/systemd/system/oas-com.example.App_server.service
check refused-acl-gone bash -c "[ $(acl) = 0 ]"

app '1209:0001;' '' 5; sleep 4; approve >/dev/null; sleep 12
check back-again bash -c "[ $(acl) -gt 0 ]"
rm -rf $APP; touch /var/lib/flatpak/.changed; sleep 8
check removed-acl-gone bash -c "[ $(acl) = 0 ]"
check removed-files-gone bash -c '[ -z "$(ls /etc/udev/rules.d/70-oas-* /etc/modules-load.d/70-oas-* /etc/systemd/system/oas-com.example.* 2>/dev/null)" ]'

systemctl stop oas-test-uhid
echo "--- daemon log"; journalctl -u oculus-app-servicesd --since -5min -o cat --no-pager | grep -iE "warn|error|critical|not started" | sort | uniq -c | head -12 | cut -c1-240
echo "--- AVC"; journalctl -b --since -5min --no-pager | grep -E "avc: +denied" | sed "s/.*avc: *//" | sed "s/pid=[0-9]*//" | cut -c1-220 | sort -u | head -20
