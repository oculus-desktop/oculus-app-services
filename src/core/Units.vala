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
            text.append ("NoNewPrivileges=yes\nProtectSystem=strict\nPrivateTmp=yes\nPrivateDevices=yes\n");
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
            text.append_printf ("StateDirectory=oculus-services/%s\n", manifest.app_id);
            if (s.network) {
                text.append ("RestrictAddressFamilies=AF_UNIX AF_INET AF_INET6\n");
            } else {
                text.append ("RestrictAddressFamilies=AF_UNIX\nIPAddressDeny=any\n");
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
                line.append_c (' ').append (s.exec[i] == "{schedule}" ? "%i" : s.exec[i]);
            }
            return line.str;
        }

        private void main_units (Service s) {
            var name = unit_name (s);
            output[Path.build_filename (units (s), name + "-proxy.service")] = proxy (s, name, true);

            var text = new StringBuilder ();
            text.append_printf ("[Unit]\nDescription=%s %s\n%s", manifest.app_id, s.name, condition (s));
            text.append_printf ("Requires=%s-proxy.service\nAfter=%s-proxy.service\n", name, name);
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
                xml.append_printf ("    <defaults><allow_any>%s</allow_any><allow_inactive>%s</allow_inactive>"
                                   + "<allow_active>%s</allow_active></defaults>\n  </action>\n",
                                   p.auth, p.auth, p.auth);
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
