#!/bin/bash
# In the VM: (re)write the dummy app's files and sign them. $1 is extra text for the capability line.
set -eu
export GNUPGHOME=/root/gpg
APP=/var/lib/flatpak/app/com.example.App
rm -rf $APP; C=$APP/x86_64/master/c${2:-1}; mkdir -p $C/files/share/oculus-service $C/files/libexec
ln -s c${2:-1} $APP/x86_64/master/active; ln -s x86_64/master $APP/current
cd $C/files
cat > share/oculus-service/policy.ini <<P
[Manifest]
App=com.example.App

[Service manager]
Type=user
Activation=dbus
Exec=libexec/manager
Policies=snapshots;rollback;

[Service snapshot]
Type=user
Activation=timer
Exec=libexec/snapshot;{schedule}
Policies=snapshots;

[Timer snapshot.hourly]
OnCalendar=hourly
Enabled=yes

[Policy snapshots]
Name=Snapshots
Description=Take snapshots of your home folder
Capabilities=CAP_SYS_ADMIN;CAP_DAC_OVERRIDE;CAP_FOWNER;CAP_DAC_READ_SEARCH${1:-}
Auth=auth_admin
Persist=yes
Actions=create;list;

[Policy rollback]
Name=Rollback
Description=Roll your home folder back at restart
Capabilities=CAP_SYS_ADMIN
Auth=auth_admin
Actions=rollback;

[Action create]
Command=/usr/bin/btrfs;subvolume;snapshot;-r;{caller.home};{store}/{id:name}
Capabilities=CAP_SYS_ADMIN;CAP_DAC_OVERRIDE;CAP_FOWNER${1:-}
Read={caller.home};
Write={store};

[Action list]
Command=/usr/bin/ls;{store}
Capabilities=CAP_DAC_READ_SEARCH
Read={store};

[Action rollback]
Helper=libexec/rollback
Arguments={store}/{id:name}
Capabilities=CAP_SYS_ADMIN
Write=/var/home;
When=boot
P
cat > libexec/manager <<'P'
#!/usr/bin/python3
import sys
from gi.repository import Gio, GLib
name = 'com.oculusdesktop.Services.com.example.App.manager'
xml = '''<node><interface name="t.I"><method name="Run"><arg type="s" direction="in"/><arg type="s" direction="in"/>
<arg type="s" direction="out"/></method></interface></node>'''
def call(c, sender, path, iface, method, params, inv):
    action, value = params.unpack()
    system = Gio.bus_get_sync(Gio.BusType.SYSTEM)
    try:
        values = dict([value.split('=', 1)]) if '=' in value else ({'name': value} if value else {})
        status, output = system.call_sync('com.oculusdesktop.AppServices', '/com/oculusdesktop/AppServices',
            'com.oculusdesktop.AppServices', 'RunAction', GLib.Variant('(sa{ss}s)', (action, values, '')),
            None, 0, 60000, None).unpack()
        inv.return_value(GLib.Variant('(s)', (f'{status} {output.strip()}',)))
    except GLib.Error as e:
        inv.return_value(GLib.Variant('(s)', ('error ' + e.message,)))
c = Gio.bus_get_sync(Gio.BusType.SESSION)
c.register_object('/t', Gio.DBusNodeInfo.new_for_xml(xml).interfaces[0], call)
Gio.bus_own_name_on_connection(c, name, 0, None, lambda *a: sys.exit(1))
GLib.MainLoop().run()
P
printf '#!/bin/sh\necho scheduled $1\n' > libexec/snapshot
printf '#!/bin/sh\necho rollback $1\n' > libexec/rollback
chmod 755 libexec/*
sha256sum share/oculus-service/policy.ini libexec/* > share/oculus-service/files.sha256
gpg -q --batch --yes --detach-sign -o share/oculus-service/files.sig share/oculus-service/files.sha256
# The record Flatpak keeps of where a version came from
ORIGIN=${ORIGIN:-oculus} python3 -c "import os; from gi.repository import GLib; open('deploy','wb').write(GLib.Variant('(ssasta{sv})', (os.environ['ORIGIN'], 'c', [], 0, {})).get_data_as_bytes().get_data())"
mv deploy ../deploy
