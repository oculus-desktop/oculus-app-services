/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

/* The unit, bus and polkit files for an app, from fixed templates. Nothing the app wrote is copied into them without
 * having passed Manifest's checks. */
namespace AppServices {
    public class Layout : Object {
        public string system_units = "/etc/systemd/system";
        public string user_units = "/etc/systemd/user";
        public string system_bus_policy = "/etc/dbus-1/system.d";
        public string system_bus_services = "/etc/dbus-1/oculus-system-services";
        public string session_bus_services = "/etc/dbus-1/oculus-session-services";
        public string polkit_actions = "/etc/polkit-1/actions";
        public string polkit_rules = "/etc/polkit-1/rules.d";
        public string sysusers = "/etc/sysusers.d";
        public string udev_rules = "/etc/udev/rules.d";
        public string modules_load = "/etc/modules-load.d";
        /* The buses the OS names */
        public string buses = "/usr/share/oculus-app-services/devices.d";
        public string approvals = "/var/lib/oculus-services/approvals";
        public string libexec = "/usr/libexec/oculus-app-services";
    }

    public const string EXECUTOR = "com.oculusdesktop.AppServices";

    public class Generator : Object {
        private Manifest manifest;
        private Layout layout;
        /* What was set over the system services' default schedules */
        public KeyFile overrides = new KeyFile ();
        /* The verified copy of the app's files that everything runs from */
        private string files;
        public HashTable<string, string> output = new HashTable<string, string> (str_hash, str_equal);

        public Generator (Manifest manifest, Layout layout, string files) {
            this.manifest = manifest;
            this.layout = layout;
            this.files = files;
        }

        public string unit_name (Service service) {
            return "oas-%s-%s".printf (manifest.app_id, service.name);
        }

        /* Account names are short, so the app ID is hashed into it */
        public string account (Service service) {
            var hash = Checksum.compute_for_string (ChecksumType.SHA256, manifest.app_id + "/" + service.name);
            var name = service.name.length > 16 ? service.name.substring (0, 16) : service.name;
            return "oas-%s-%s".printf (name, hash.substring (0, 8));
        }

        public void generate () {
            foreach (unowned var s in manifest.services.data) {
                if (!s.available) {
                    continue;
                }
                if (s.system) {
                    output[Path.build_filename (layout.sysusers, unit_name (s) + ".conf")] =
                        "u %s - \"%s %s\" /nonexistent\n".printf (account (s), manifest.app_id, s.name);
                }
                if (s.has_activation ("persistent") || s.has_activation ("dbus") || s.has_activation ("socket")) {
                    main_units (s);
                }
                if (s.has_activation ("timer")) {
                    task_units (s);
                }
            }
            polkit ();
            devices ();
        }

        /* Rules, groups and modules for the blocks that services here use */
        private void devices () {
            shared_groups ();
            var rules = new StringBuilder ();
            var groups = new StringBuilder ();
            var modules = new StringBuilder ();
            var loaded = new GenericSet<string> (str_hash, str_equal);
            foreach (unowned var d in manifest.devices.data) {
                var used = false;
                foreach (unowned var s in manifest.services.data) {
                    used = used || (s.available && d.name in s.devices);
                }
                if (!used) {
                    continue;
                }
                rules.append (device_rules (manifest.app_id, d, layout.buses));
                groups.append_printf ("g %s -\n", device_group (manifest.app_id, d.name));
                foreach (unowned var name in d.buses) {
                    var bus = NamedBus.load (layout.buses, name);
                    if (bus != null && bus.module != "" && loaded.add (bus.module)) {
                        modules.append_printf ("%s\n", bus.module);
                    }
                }
            }
            if (rules.len == 0) {
                return;
            }
            var file = "70-oas-%s".printf (manifest.app_id);
            output[Path.build_filename (layout.udev_rules, file + ".rules")] = rules.str;
            output[Path.build_filename (layout.sysusers, "oas-devices-%s.conf".printf (manifest.app_id))] = groups.str;
            if (modules.len > 0) {
                output[Path.build_filename (layout.modules_load, file + ".conf")] = modules.str;
            }
        }

        private void shared_groups () {
            var lines = new StringBuilder ();
            foreach (unowned var s in manifest.services.data) {
                if (s.available && manifest.is_used (s)) {
                    lines.append_printf ("g %s -\n", shared_group (s.name));
                }
            }
            if (lines.len > 0) {
                output[Path.build_filename (layout.sysusers, "oas-shared-%s.conf".printf (manifest.app_id))] =
                    lines.str;
            }
        }

        private string shared_group (string service) {
            var hash = Checksum.compute_for_string (ChecksumType.SHA256, manifest.app_id + "/" + service);
            return "oas-use-" + hash.substring (0, 8);
        }

        private string shared_directory (string service) {
            return "oas-%s-%s-shared".printf (manifest.app_id, service);
        }

        /* System services each have their own account, so where there are several each has its own state folder */
        private string state_directory (Service s) {
            var systems = 0;
            foreach (unowned var other in manifest.services.data) {
                systems += other.system ? 1 : 0;
            }
            var directory = "oculus-services/" + manifest.app_id;
            return s.system && systems > 1 ? directory + "/" + s.name : directory;
        }

        /* What a service was declared to have on the host, beyond the plain sandbox */
        private string host_access (Service s) {
            var text = new StringBuilder ();
            if (manifest.is_used (s)) {
                text.append_printf ("Group=%s\nUMask=0007\nRuntimeDirectory=%s\nRuntimeDirectoryMode=0750\n",
                                    shared_group (s.name), shared_directory (s.name));
            }
            if (s.uses != "") {
                text.append_printf ("SupplementaryGroups=%s\n", shared_group (s.uses));
            }
            if (s.session_audio) {
                text.append ("BindReadOnlyPaths=-%t/pipewire-0\n");
            }
            foreach (unowned var entry in s.paths) {
                var path = entry.substring (0, entry.length - 3);
                text.append_printf ("%s=%s\n", entry.has_suffix (":rw") ? "ReadWritePaths" : "BindReadOnlyPaths", path);
            }
            if (s.capabilities.length > 0) {
                var caps = string.joinv (" ", s.capabilities);
                text.append_printf ("CapabilityBoundingSet=%s\nAmbientCapabilities=%s\n", caps, caps);
            }
            // Held to what a root action is: nothing that would have something else run with more
            if (s.paths.length + s.capabilities.length > 0) {
                text.append ("SELinuxContext=system_u:system_r:oculus_action_t:s0\n");
            }
            return text.str;
        }

        /* A service with devices sees /dev, but may open only the kinds it was given; which nodes of a kind is down to
         * their permissions */
        private string device_access (Service s) {
            var text = new StringBuilder ("DevicePolicy=closed\n");
            var classes = new GenericSet<string> (str_hash, str_equal);
            var groups = new StringBuilder ();
            foreach (unowned var name in s.devices) {
                var d = manifest.device_set (name);
                if (d.hid.length > 0) {
                    classes.add ("char-hidraw");
                }
                if (d.usb.length > 0) {
                    classes.add ("char-usb_device");
                }
                foreach (unowned var bus_name in d.buses) {
                    var bus = NamedBus.load (layout.buses, bus_name);
                    if (bus != null) {
                        classes.add (bus.device_class);
                    }
                }
                groups.append_printf (" %s", device_group (manifest.app_id, name));
            }
            string[] ordered = {};
            classes.foreach ((item) => ordered += item);
            var sorted = new GenericArray<string> ();
            foreach (unowned var item in ordered) {
                sorted.add (item);
            }
            sorted.sort (strcmp);
            foreach (unowned var item in sorted.data) {
                text.append_printf ("DeviceAllow=%s rw\n", item);
            }
            text.append_printf ("SupplementaryGroups=%s\n", groups.str.strip ());
            return text.str;
        }

        private string units (Service s) {
            return s.system ? layout.system_units : layout.user_units;
        }

        /* The proxy runs outside the service's sandbox and hands it two sockets that only reach what it declared */
        private string proxy (Service s, string directory, bool own) {
            var text = new StringBuilder ("[Unit]\nStopWhenUnneeded=yes\n\n[Service]\nType=notify\nNotifyAccess=all\n");
            if (s.system) {
                text.append_printf ("User=%s\nNoNewPrivileges=yes\nCapabilityBoundingSet=\n", account (s));
            }
            text.append_printf ("RuntimeDirectory=%s\nRuntimeDirectoryMode=0700\n", directory);
            text.append_printf ("ExecStart=%s/bus-proxy", layout.libexec);
            if (!s.system) {
                text.append (" --session");
                if (own) {
                    text.append_printf (" --own=%s", manifest.bus_name (s));
                }
                foreach (unowned var name in s.talk) {
                    text.append_printf (" --talk=%s", name);
                }
            }
            text.append (" --system");
            if (s.system && own) {
                text.append_printf (" --own=%s", manifest.bus_name (s));
            }
            text.append_printf (" --talk=%s", EXECUTOR);
            foreach (unowned var name in s.system_talk) {
                text.append_printf (" --talk=%s", name);
            }
            text.append_c ('\n');
            return text.str;
        }

        private string sandbox (Service s, string directory) {
            var text = new StringBuilder ();
            text.append ("NoNewPrivileges=yes\nProtectSystem=strict\nPrivateTmp=yes\n");
            text.append (s.devices.length > 0 ? device_access (s) : "PrivateDevices=yes\n");
            // Hotplug events come over netlink
            var netlink = s.devices.length > 0 ? " AF_NETLINK" : "";
            text.append ("ProtectKernelTunables=yes\nProtectControlGroups=yes\nRestrictSUIDSGID=yes\n");
            text.append ("LockPersonality=yes\nSystemCallFilter=@system-service\nSystemCallArchitectures=native\n");
            if (s.system) {
                text.append_printf ("User=%s\nCapabilityBoundingSet=\nProtectHome=yes\n", account (s));
                // The folder, not the socket in it: SELinux lets systemd mount over the one and not the other
                text.append ("InaccessiblePaths=-/run/dbus\n");
            } else {
                text.append ("PrivateUsers=yes\n");
                // ProtectHome also empties /run/user, so the proxy's folder is bound back below
                if (s.home == "none") {
                    text.append ("ProtectHome=tmpfs\n");
                } else if (s.home == "read-only") {
                    text.append ("ProtectHome=read-only\n");
                } else {
                    text.append ("ReadWritePaths=%h\n");
                }
                text.append ("InaccessiblePaths=-%t/bus -%t/systemd -/run/dbus/system_bus_socket\n");
            }
            text.append_printf ("BindReadOnlyPaths=%%t/%s\n", directory);
            text.append_printf ("StateDirectory=%s\n", state_directory (s));
            if (s.system) {
                text.append_printf ("Environment=HOME=%%S/%s\n", state_directory (s));
            }
            text.append (host_access (s));
            if (s.network) {
                text.append_printf ("RestrictAddressFamilies=AF_UNIX AF_INET AF_INET6%s\n", netlink);
            } else {
                text.append_printf ("RestrictAddressFamilies=AF_UNIX%s\nIPAddressDeny=any\n", netlink);
            }
            if (!s.system) {
                text.append_printf ("Environment=DBUS_SESSION_BUS_ADDRESS=unix:path=%%t/%s/session\n", directory);
            }
            text.append_printf ("Environment=DBUS_SYSTEM_BUS_ADDRESS=unix:path=%%t/%s/system\n", directory);
            return text.str;
        }

        /* A person's services do nothing until they have approved them. (System services are only generated once the
         * computer's approval is there.) */
        private string condition (Service s) {
            return s.system ? "" : "ConditionPathExists=%s/users/%%U/%s.json\n".printf (layout.approvals,
                                                                                       manifest.app_id);
        }

        private string exec (Service s) {
            var line = new StringBuilder (Path.build_filename (files, s.exec[0]));
            for (var i = 1; i < s.exec.length; i++) {
                var argument = s.exec[i] == "{schedule}" ? "%i" : s.exec[i];
                argument = argument.replace ("{state}", "%S/" + state_directory (s));
                if (argument.contains ("{runtime}")) {
                    argument = argument.replace ("{runtime}",
                                                 "%t/" + shared_directory (s.uses != "" ? s.uses : s.name));
                }
                line.append_c (' ').append (argument);
            }
            return line.str;
        }

        private void main_units (Service s) {
            var name = unit_name (s);
            output[Path.build_filename (units (s), name + "-proxy.service")] = proxy (s, name, true);

            var text = new StringBuilder ();
            text.append_printf ("[Unit]\nDescription=%s %s\n%s", manifest.app_id, s.name, condition (s));
            text.append_printf ("Requires=%s-proxy.service\nAfter=%s-proxy.service\n", name, name);
            if (s.uses != "") {
                var used = unit_name (manifest.service (s.uses));
                text.append_printf ("Requires=%s.service\nAfter=%s.service\n", used, used);
            }
            text.append_printf ("\n[Service]\nType=dbus\nBusName=%s\nExecStart=%s\n", manifest.bus_name (s), exec (s));
            if (s.has_activation ("persistent")) {
                text.append ("Restart=on-failure\nRestartSec=5s\n");
            }
            text.append (sandbox (s, name));
            if (s.has_activation ("persistent")) {
                text.append_printf ("\n[Install]\nWantedBy=%s\n", s.system ? "multi-user.target" : "default.target");
            }
            output[Path.build_filename (units (s), name + ".service")] = text.str;

            if (s.has_activation ("socket")) {
                var socket = new StringBuilder ();
                socket.append_printf ("[Unit]\nDescription=%s %s socket\n%s\n[Socket]\n", manifest.app_id, s.name,
                                      condition (s));
                foreach (unowned var address in s.listen_stream) {
                    socket.append_printf ("ListenStream=%s\n", listen (name, address));
                }
                foreach (unowned var address in s.listen_datagram) {
                    socket.append_printf ("ListenDatagram=%s\n", listen (name, address));
                }
                socket.append_printf ("Service=%s.service\n\n[Install]\nWantedBy=sockets.target\n", name);
                output[Path.build_filename (units (s), name + ".socket")] = socket.str;
            }

            if (s.has_activation ("dbus")) {
                var service = new StringBuilder ();
                service.append_printf ("[D-BUS Service]\nName=%s\nExec=/bin/false\nSystemdService=%s.service\n",
                                       manifest.bus_name (s), name);
                if (s.system) {
                    service.append_printf ("User=%s\n", account (s));
                }
                var directory = s.system ? layout.system_bus_services : layout.session_bus_services;
                output[Path.build_filename (directory, manifest.bus_name (s) + ".service")] = service.str;
            }
            if (s.system) {
                output[Path.build_filename (layout.system_bus_policy, name + ".conf")] =
                    """<!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-BUS Bus Configuration 1.0//EN" "http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">
<busconfig>
  <policy user="%s"><allow own="%s"/></policy>
  <policy context="default"><allow send_destination="%s"/></policy>
</busconfig>
""".printf (account (s), manifest.bus_name (s), manifest.bus_name (s));
            }
        }

        private static string listen (string unit, string address) {
            return Regex.match_simple ("^[0-9]+$", address) ? address : "%t/" + unit + ".sockets/" + address;
        }

        private void task_units (Service s) {
            var name = unit_name (s);
            var directory = name + "-task";
            output[Path.build_filename (units (s), name + "-task-proxy.service")] = proxy (s, directory, false);

            var text = new StringBuilder ();
            text.append_printf ("[Unit]\nDescription=%s %s (%%i)\n%s", manifest.app_id, s.name, condition (s));
            text.append_printf ("Requires=%s-task-proxy.service\nAfter=%s-task-proxy.service\n", name, name);
            text.append_printf ("\n[Service]\nType=oneshot\nExecStart=%s\n", exec (s));
            text.append (sandbox (s, directory));
            output[Path.build_filename (units (s), name + "@.service")] = text.str;

            foreach (unowned var t in timings (manifest, overrides, s.system)) {
                if (t.service != s.name || t.on_calendar.length + t.cron.length + t.after_start.length == 0) {
                    continue;
                }
                try {
                    output[Path.build_filename (units (s), "%s-%s.timer".printf (name, t.schedule))] =
                        timer_unit (manifest.app_id, s.name, t.schedule, t.on_calendar, t.cron, t.after_start,
                                    t.persistent, s.system);
                } catch (ScheduleError e) {
                    // Checked when the manifest was read, and again before anything was saved
                    warning ("%s: %s", manifest.app_id, e.message);
                }
            }
        }

        private void polkit () {
            var scheduled = new GenericArray<Service> ();
            foreach (unowned var s in manifest.services.data) {
                if (s.system && s.has_activation ("timer")) {
                    scheduled.add (s);
                }
            }
            if (manifest.policies.length == 0 && scheduled.length == 0) {
                return;
            }
            var xml = new StringBuilder ("""<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE policyconfig PUBLIC "-//freedesktop//DTD PolicyKit Policy Configuration 1.0//EN" "http://www.freedesktop.org/standards/PolicyKit/1.0/policyconfig.dtd">
<policyconfig>
""");
            foreach (unowned var p in manifest.policies.data) {
                xml.append_printf ("  <action id=\"%s.%s\">\n", manifest.app_id, p.name);
                var description = Markup.escape_text (p.description_raw);
                xml.append_printf ("    <description>%s</description>\n    <message>%s</message>\n", description,
                                   description);
                // polkit picks the one for whoever is being asked
                p.translations.foreach ((language, text) => {
                    var lang = Markup.escape_text (language);
                    var translated = Markup.escape_text (text);
                    xml.append_printf ("    <description xml:lang=\"%s\">%s</description>\n", lang, translated);
                    xml.append_printf ("    <message xml:lang=\"%s\">%s</message>\n", lang, translated);
                });
                var elsewhere = p.active_only ? "no" : p.auth;
                xml.append_printf ("    <defaults><allow_any>%s</allow_any><allow_inactive>%s</allow_inactive>"
                                   + "<allow_active>%s</allow_active></defaults>\n  </action>\n",
                                   elsewhere, elsewhere, p.auth);
            }
            // Changing when a system service runs. Policy names hold no dot, so this cannot be one of them.
            foreach (unowned var s in scheduled.data) {
                var text = Markup.escape_text ("Change when the %s service of %s runs".printf (s.name, manifest.app_id));
                xml.append_printf ("  <action id=\"%s.schedule.%s\">\n", manifest.app_id, s.name);
                xml.append_printf ("    <description>%s</description>\n    <message>%s</message>\n", text, text);
                xml.append_printf ("    <defaults><allow_any>%s</allow_any><allow_inactive>%s</allow_inactive>"
                                   + "<allow_active>%s</allow_active></defaults>\n  </action>\n",
                                   s.schedule_auth, s.schedule_auth, s.schedule_auth);
            }
            xml.append ("</policyconfig>\n");
            output[Path.build_filename (layout.polkit_actions, manifest.app_id + ".policy")] = xml.str;

            // A system service's account may do on its own only what needs no password, and nothing it didn't list
            var rules = new StringBuilder ();
            foreach (unowned var s in manifest.services.data) {
                if (!s.system) {
                    continue;
                }
                string[] allowed = {};
                foreach (unowned var name in s.policies) {
                    if (manifest.policy (name).auth == "yes") {
                        allowed += "\"%s.%s\"".printf (manifest.app_id, name);
                    }
                }
                rules.append_printf ("polkit.addRule(function(action, subject) {\n"
                                     + "  if (subject.user == \"%s\" && action.id.indexOf(\"%s.\") == 0)\n"
                                     + "    return [%s].indexOf(action.id) >= 0 ? polkit.Result.YES : "
                                     + "polkit.Result.NO;\n});\n",
                                     account (s), manifest.app_id, string.joinv (", ", allowed));
            }
            if (rules.len > 0) {
                output[Path.build_filename (layout.polkit_rules, "40-oas-%s.rules".printf (manifest.app_id))] =
                    rules.str;
            }
        }
    }

    /* A timer, for a default from the manifest or for one the app set later */
    public string timer_unit (string app_id, string service, string schedule, string[] on_calendar, string[] cron,
                              string[] after_start, bool persistent, bool system) throws ScheduleError {
        Schedule.check (on_calendar, cron, after_start);
        var text = new StringBuilder ();
        text.append_printf ("[Unit]\nDescription=%s %s schedule %s\n\n[Timer]\n", app_id, service, schedule);
        foreach (unowned var expression in on_calendar) {
            text.append_printf ("OnCalendar=%s\n", expression);
        }
        foreach (unowned var line in cron) {
            foreach (unowned var expression in Schedule.from_cron (line)) {
                text.append_printf ("OnCalendar=%s\n", expression);
            }
        }
        foreach (unowned var delay in after_start) {
            text.append_printf ("%s=%s\n", system ? "OnBootSec" : "OnStartupSec", delay);
        }
        if (persistent) {
            text.append ("Persistent=yes\n");
        }
        text.append_printf ("Unit=oas-%s-%s@%s.service\n\n[Install]\nWantedBy=timers.target\n", app_id, service,
                            schedule);
        return text.str;
    }
}
