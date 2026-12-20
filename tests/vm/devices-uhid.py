#!/usr/bin/python3
"""Virtual HID devices for devices.sh: a listed one, an unlisted one and a security key. Runs until killed."""
import os
import select
import struct

# A vendor defined device, and a FIDO security key (usage page 0xF1D0)
PLAIN = bytes.fromhex('0600ff0901a1010902150026ff00750895088102c0')
FIDO = bytes.fromhex('06d0f10901a1010920150026ff007508954081020921150026ff00750895409102c0')

devices = []
for name, vendor, product, descriptor in (('listed', 0x1209, 0x0001, PLAIN), ('unlisted', 0x1209, 0x0002, PLAIN),
                                          ('key', 0x1209, 0x0003, FIDO)):
    fd = os.open('/dev/uhid', os.O_RDWR)
    # UHID_CREATE2
    os.write(fd, struct.pack('<I128s64s64sHHIIII4096s', 11, name.encode(), b'', b'', len(descriptor), 3, vendor,
                             product, 1, 0, descriptor))
    devices.append(fd)
while True:
    for fd in select.select(devices, [], [])[0]:
        os.read(fd, 4380)
