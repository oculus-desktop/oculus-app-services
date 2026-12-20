#!/usr/bin/python3
"""The dummy app's services in devices.sh: each says what it can reach from inside its own sandbox."""
import errno
import glob
import json
import os
import socket
import sys
import threading

from gi.repository import Gio, GLib

role = sys.argv[1]
argument = sys.argv[2] if len(sys.argv) > 2 else ''


def opens(path, flags=os.O_RDWR):
    try:
        os.close(os.open(path, flags | os.O_NONBLOCK))
        return 'yes'
    except OSError as e:
        return errno.errorcode.get(e.errno, str(e.errno))


def read(path):
    try:
        with open(path) as f:
            return f.read().strip()
    except OSError:
        return ''


def connects(path):
    with socket.socket(socket.AF_UNIX) as s:
        try:
            s.connect(path)
            return 'yes'
        except OSError as e:
            return errno.errorcode.get(e.errno, str(e.errno))


def devices():
    found = {}
    for node in glob.glob('/dev/hidraw*'):
        uevent = read('/sys/class/hidraw/%s/device/uevent' % os.path.basename(node))
        ids = [line[7:] for line in uevent.splitlines() if line.startswith('HID_ID=')]
        if ids:
            parts = ids[0].lower().split(':')
            found['hid %s:%s' % (parts[1][-4:], parts[2][-4:])] = opens(node)
    for node in glob.glob('/dev/i2c-*'):
        found['i2c'] = opens(node)
    for device in glob.glob('/sys/bus/usb/devices/*'):
        vendor, product = read(device + '/idVendor'), read(device + '/idProduct')
        if vendor:
            node = '/dev/bus/usb/%03d/%03d' % (int(read(device + '/busnum')), int(read(device + '/devnum')))
            found['usb %s:%s' % (vendor, product)] = opens(node)
    found['disk'] = opens('/dev/vda', os.O_RDONLY)
    return found


def report():
    result = {'context': read('/proc/self/attr/current').strip('\0'), 'uid': os.getuid()}
    status = read('/proc/self/status')
    result['caps'] = [line.split()[1] for line in status.splitlines() if line.startswith('CapEff')][0]
    if role == 'server':
        result['devices'] = devices()
    if role == 'daemon':
        result['server-socket'] = connects(argument)
        result['devices'] = devices()
    if role == 'host':
        for name, path in (('write-shared', '/var/lib/oas-test/x'), ('write-ro', '/etc/oas-test/x'),
                           ('write-etc', '/etc/oas-probe')):
            try:
                with open(path, 'w') as f:
                    f.write('x')
                result[name] = 'yes'
            except OSError as e:
                result[name] = errno.errorcode.get(e.errno, str(e.errno))
        result['read-ro'] = read('/etc/oas-test/file')
    if role == 'audio':
        runtime = '/run/user/%d' % os.getuid()
        result['pipewire'] = connects(runtime + '/pipewire-0')
        result['session-bus-socket'] = connects(runtime + '/bus')
    return result


if role == 'server':
    listener = socket.socket(socket.AF_UNIX)
    if os.path.exists(argument):
        os.unlink(argument)
    listener.bind(argument)
    listener.listen()

    def accept():
        while True:
            listener.accept()[0].close()

    threading.Thread(target=accept, daemon=True).start()

XML = '''<node><interface name="t.P"><method name="Report"><arg type="s" direction="out"/></method>
<method name="Ask"><arg type="s" direction="in"/><arg type="s" direction="out"/></method></interface></node>'''


def call(connection, sender, path, interface, method, parameters, invocation):
    if method == 'Report':
        invocation.return_value(GLib.Variant('(s)', (json.dumps(report()),)))
        return
    try:
        uid = connection.call_sync('com.oculusdesktop.AppServices', '/com/oculusdesktop/AppServices',
                                   'com.oculusdesktop.AppServices', 'CheckCaller',
                                   GLib.Variant('(ss)', (sender, parameters.unpack()[0])), None, 0, 30000,
                                   None).unpack()[0]
        invocation.return_value(GLib.Variant('(s)', ('allowed %d' % uid,)))
    except GLib.Error as e:
        invocation.return_value(GLib.Variant('(s)', ('refused ' + e.message,)))


bus = Gio.bus_get_sync(Gio.BusType.SESSION if role == 'audio' else Gio.BusType.SYSTEM)
bus.register_object('/t', Gio.DBusNodeInfo.new_for_xml(XML).interfaces[0], call)
loop = GLib.MainLoop()
Gio.bus_own_name_on_connection(bus, 'com.oculusdesktop.Services.com.example.App.' + role, 0, None,
                               lambda *a: sys.exit(1))
loop.run()
