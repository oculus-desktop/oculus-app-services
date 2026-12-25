/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

/* The hardware an app may use. It says which (`[Devices x]` with USB and HID IDs, or a bus the OS names); how that is
 * granted is the host's alone: a group for each app and block, udev rules that give the listed nodes to it, and a unit
 * that may open only that kind of device. */
namespace AppServices {
    public class DeviceSet : Object {
        public string name;
        /* As written (approvals), for the reader, and by language */
        public string description_raw;
        public HashTable<string, string> translations = new HashTable<string, string> (str_hash, str_equal);
        /* "vvvv:pppp" or "bbbb:vvvv:pppp", lower case */
        public string[] hid = {};
        public string[] usb = {};
        public string[] buses = {};
    }

    /* A bus the OS offers by name, from devices.d: what it matches, the module it needs and the kind of device. With `App=`
     * it is offered to that app alone */
    public class NamedBus : Object {
        public string match;
        public string module = "";
        public string device_class;

        /* Nothing where there is no such bus for `app_id` */
        public static NamedBus? load (string directory, string name, string app_id) {
            var file = new KeyFile ();
            try {
                file.load_from_file (Path.build_filename (directory, name + ".ini"), KeyFileFlags.NONE);
                if (file.has_key ("Bus", "App") && file.get_string ("Bus", "App") != app_id) {
                    return null;
                }
                var bus = new NamedBus ();
                bus.match = file.get_string ("Bus", "Match");
                bus.device_class = file.get_string ("Bus", "DeviceClass");
                if (file.has_key ("Bus", "Module")) {
                    bus.module = file.get_string ("Bus", "Module");
                }
                return bus;
            } catch (Error e) {
                return null;
            }
        }
    }

    /* A security key or a smart card is never handed to an app, whatever it lists */
    private const string NOT_A_TOKEN = "ENV{ID_FIDO_TOKEN}!=\"1\", ENV{ID_SECURITY_TOKEN}!=\"1\", "
                                       + "ENV{ID_SMARTCARD}!=\"1\", ENV{ID_SMARTCARD_READER}!=\"1\"";

    public string device_group (string app_id, string block) {
        var hash = Checksum.compute_for_string (ChecksumType.SHA256, app_id + "/" + block);
        return "oas-dev-" + hash.substring (0, 20);
    }

    /* The rules for one block. An ACL entry rather than the node's group, so that two apps naming one device both get
     * it and the node's own permissions stay. */
    public string device_rules (string app_id, DeviceSet set, string bus_directory) {
        var text = new StringBuilder ();
        var grant = "RUN+=\"/usr/bin/setfacl -m g:%s:rw $devnode\"\n".printf (device_group (app_id, set.name));
        foreach (unowned var id in set.hid) {
            var parts = id.up ().split (":");
            // The HID device above a hidraw node is named bus:vendor:product.instance
            var name = parts.length == 3 ? "%s:%s:%s.*".printf (parts[0], parts[1], parts[2])
                                         : "*:%s:%s.*".printf (parts[0], parts[1]);
            text.append_printf ("ACTION!=\"remove\", SUBSYSTEM==\"hidraw\", KERNELS==\"%s\", %s, %s", name,
                                NOT_A_TOKEN, grant);
        }
        foreach (unowned var id in set.usb) {
            var parts = id.split (":");
            // A device with a HID interface goes through Hid=, where security keys can be told apart
            text.append_printf ("ACTION!=\"remove\", SUBSYSTEM==\"usb\", ENV{DEVTYPE}==\"usb_device\", "
                                + "ATTR{idVendor}==\"%s\", ATTR{idProduct}==\"%s\", "
                                + "ENV{ID_USB_INTERFACES}!=\"*:03????:*\", %s, %s",
                                parts[0], parts[1], NOT_A_TOKEN, grant);
        }
        foreach (unowned var name in set.buses) {
            var bus = NamedBus.load (bus_directory, name, app_id);
            if (bus != null) {
                text.append_printf ("ACTION!=\"remove\", %s, %s", bus.match, grant);
            }
        }
        return text.str;
    }
}
