/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

/* com.oculusdesktop.AppSchedules, in each user's session: apps change their own timers, and the person's approved
 * services are switched on. Timers an app sets are user units in the person's configuration, which take the place of
 * the defaults in /etc/systemd/user. */
namespace AppServices {
    [DBus (name = "com.oculusdesktop.AppSchedules.Error")]
    public errordomain AgentError {
        NOT_ALLOWED,
        INVALID
    }

    [DBus (name = "com.oculusdesktop.AppSchedules")]
    public class Agent : Object {
        /* No schedule fires more often than this */

        private DBusConnection bus;
        private Paths paths = new Paths ();
        private Layout layout = new Layout ();
        private Approvals approvals;
        private uint uid = (uint) Posix.getuid ();
        /* What the person has been told about, so that an hourly timer says it once a session */
        private GenericSet<string> told = new GenericSet<string> (str_hash, str_equal);

        public Agent (DBusConnection bus) {
            this.bus = bus;
            approvals = new Approvals (layout.approvals);
        }

        public signal void changed (string app_id);

        /* Kept: the subscription goes with the connection */
        private DBusConnection system_bus;

        /* Approvals given, and units written or removed, by the system service */
        [DBus (visible = false)]
        public async void listen () {
            try {
                system_bus = yield Bus.get (BusType.SYSTEM);
                system_bus.signal_subscribe (
                    "com.oculusdesktop.AppServices", "com.oculusdesktop.AppServices", "ApprovalsChanged",
                    "/com/oculusdesktop/AppServices", null, DBusSignalFlags.NONE,
                    () => Timeout.add_seconds_once (2, () => start_approved.begin ()));
                system_bus.signal_subscribe (
                    "com.oculusdesktop.AppServices", "com.oculusdesktop.AppServices", "GrantNeeded",
                    "/com/oculusdesktop/AppServices", null, DBusSignalFlags.NONE,
                    (connection, sender, path, iface, name, parameters) => {
                        uint32 who;
                        string app_id, policy;
                        parameters.get ("(uss)", out who, out app_id, out policy);
                        if (who == uid && told.add (app_id + "/" + policy)) {
                            tell.begin (app_id, policy);
                        }
                    });
            } catch (IOError e) {
                warning ("%s", e.message);
            }
        }

        /* Something of the app's ran on its own and needed access nobody had given it yet */
        private async void tell (string app_id, string policy_name) {
            var manifest = load (app_id);
            var policy = manifest != null ? manifest.policy (policy_name) : null;
            if (policy == null) {
                return;
            }
            var name = app_id;
            var entry = new DesktopAppInfo (app_id + ".desktop");
            if (entry != null) {
                name = entry.get_name ();
            }
            var hints = new VariantBuilder (new VariantType ("a{sv}"));
            hints.add ("{sv}", "desktop-entry", new Variant.string (app_id));
            string[] actions = {};
            try {
                yield bus.call ("org.freedesktop.Notifications", "/org/freedesktop/Notifications",
                                "org.freedesktop.Notifications", "Notify",
                                new Variant ("(susss^asa{sv}i)", name, 0u, app_id,
                                             "%s needs your permission".printf (name),
                                             "“%s” didn't run. Open %s to allow it.".printf (policy.title, name),
                                             actions, hints, -1),
                                null, DBusCallFlags.NONE, -1);
            } catch (Error e) {
                warning ("%s", e.message);
            }
        }

        /* The app on the other end, and only if this person has approved it */
        private async Manifest caller (string sender) throws Error {
            var reply = yield bus.call ("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus",
                                        "GetConnectionUnixProcessID", new Variant ("(s)", sender),
                                        new VariantType ("(u)"), DBusCallFlags.NONE, -1);
            var key = new KeyFile ();
            string app_id;
            try {
                key.load_from_file ("/proc/%u/root/.flatpak-info".printf (reply.get_child_value (0).get_uint32 ()),
                                    KeyFileFlags.NONE);
                app_id = key.get_string ("Application", "name");
            } catch (Error e) {
                throw new AgentError.NOT_ALLOWED ("Only a Flatpak app may ask this");
            }
            var manifest = load (app_id);
            if (manifest == null || approvals.missing_personal (app_id, uid, Access.of (manifest)).length > 0) {
                throw new AgentError.NOT_ALLOWED ("The app's services are not approved");
            }
            return manifest;
        }

        private Manifest? load (string app_id) {
            var path = Path.build_filename (paths.current (app_id), "share", "oculus-service",
                                            "policy.ini");
            try {
                string text;
                FileUtils.get_contents (path, out text);
                var manifest = Manifest.parse (app_id, text);
                // Services this computer can't run have no units to start
                Platform.current (paths.os_release).assess (manifest);
                return manifest;
            } catch (Error e) {
                return null;
            }
        }

        private static string user_units () {
            return Path.build_filename (Environment.get_user_config_dir (), "systemd", "user");
        }

        private static string saved_path (string app_id) {
            return Path.build_filename (Environment.get_user_config_dir (), "oculus-app-services", app_id + ".ini");
        }

        /* What the person or app set, over the app's defaults. Groups are service.schedule. */
        private KeyFile saved (string app_id) {
            var file = new KeyFile ();
            try {
                file.load_from_file (saved_path (app_id), KeyFileFlags.NONE);
            } catch (Error e) {
                // Nothing changed yet
            }
            return file;
        }

        private void save (string app_id, KeyFile file) throws Error {
            DirUtils.create_with_parents (Path.get_dirname (saved_path (app_id)), 0700);
            file.save_to_file (saved_path (app_id));
        }

        private static string[] strings (KeyFile file, string group, string key) {
            try {
                return file.get_string_list (group, key);
            } catch (KeyFileError e) {
                return {};
            }
        }

        private static AppServices.Service timer_service (Manifest manifest, string service) throws AgentError {
            var s = manifest.service (service);
            if (s == null || s.system || !s.has_activation ("timer")) {
                throw new AgentError.INVALID ("No timer activated user service %s".printf (service));
            }
            return s;
        }

        private static string timer_name (string app_id, string service, string schedule) {
            return "%s_%s.timer".printf (unit_name (app_id, service), schedule);
        }

        /* JSON: every schedule of the calling app */
        public async string list (BusName sender) throws Error {
            var manifest = yield caller (sender);
            var merged = saved (manifest.app_id);
            foreach (unowned var t in manifest.timers.data) {
                var group = t.service + "." + t.schedule;
                if (!merged.has_group (group)) {
                    store (merged, group, t.on_calendar, t.cron, t.after_start, t.enabled);
                }
            }
            var builder = new Json.Builder ();
            builder.begin_array ();
            foreach (unowned var group in merged.get_groups ()) {
                if (merged.has_key (group, "Removed")) {
                    continue;
                }
                var parts = group.split (".");
                builder.begin_object ();
                builder.set_member_name ("service").add_string_value (parts[0]);
                builder.set_member_name ("schedule").add_string_value (parts[1]);
                builder.set_member_name ("enabled").add_boolean_value (merged.get_boolean (group, "Enabled"));
                foreach (var key in new string[] { "OnCalendar", "Cron", "AfterStart" }) {
                    builder.set_member_name (key).begin_array ();
                    foreach (unowned var value in strings (merged, group, key)) {
                        builder.add_string_value (value);
                    }
                    builder.end_array ();
                }
                builder.end_object ();
            }
            var reply = yield system_call ("ListSchedules", new Variant ("(s)", manifest.app_id),
                                           new VariantType ("(s)"));
            foreach (var element in Json.from_string (reply.get_child_value (0).get_string ()).get_array ()
                                                                                          .get_elements ()) {
                builder.add_value (element.copy ());
            }
            builder.end_array ();
            return Json.to_string (builder.get_root (), false);
        }

        private async Variant system_call (string method, Variant parameters, VariantType? reply_type)
            throws Error {
            var system = yield Bus.get (BusType.SYSTEM);
            // As long as it takes someone to type a password
            return yield system.call ("com.oculusdesktop.AppServices", "/com/oculusdesktop/AppServices",
                                      "com.oculusdesktop.AppServices", method, parameters, reply_type,
                                      DBusCallFlags.ALLOW_INTERACTIVE_AUTHORIZATION, int.MAX);
        }

        private static bool is_system_timer (Manifest manifest, string service) {
            var s = manifest.service (service);
            return s != null && s.system && s.has_activation ("timer");
        }

        private static void store (KeyFile file, string group, string[] on_calendar, string[] cron,
                                   string[] after_start, bool enabled) {
            file.set_string_list (group, "OnCalendar", on_calendar);
            file.set_string_list (group, "Cron", cron);
            file.set_string_list (group, "AfterStart", after_start);
            file.set_boolean (group, "Enabled", enabled);
        }

        public new async void set (string service, string schedule, string[] on_calendar, string[] cron,
                                   string[] after_start, bool enabled, BusName sender) throws Error {
            var manifest = yield caller (sender);
            if (is_system_timer (manifest, service)) {
                yield system_call ("SetSchedule", new Variant ("(sss^as^as^asb)", manifest.app_id, service, schedule,
                                   on_calendar, cron, after_start, enabled), null);
                changed (manifest.app_id);
                return;
            }
            timer_service (manifest, service);
            if (!Regex.match_simple ("^[a-z][a-z0-9-]{0,31}$", schedule)) {
                throw new AgentError.INVALID ("Bad schedule name");
            }
            foreach (unowned var t in manifest.timers.data) {
                if (t.service == service && t.schedule == schedule && !t.user_editable) {
                    throw new AgentError.NOT_ALLOWED ("This schedule cannot be changed");
                }
            }
            Schedule.check (on_calendar, cron, after_start);
            yield AppServices.check_frequency (on_calendar, cron);
            if (enabled && on_calendar.length + cron.length + after_start.length == 0) {
                throw new AgentError.INVALID ("A schedule that is on needs a time");
            }

            var file = saved (manifest.app_id);
            var group = service + "." + schedule;
            if (!file.has_group (group) && file.get_groups ().length >= Schedule.MAX_SCHEDULES) {
                throw new AgentError.INVALID ("Too many schedules");
            }
            store (file, group, on_calendar, cron, after_start, enabled);
            if (file.has_key (group, "Removed")) {
                file.remove_key (group, "Removed");
            }
            save (manifest.app_id, file);
            yield apply (manifest);
            changed (manifest.app_id);
        }

        public async void remove (string service, string schedule, BusName sender) throws Error {
            var manifest = yield caller (sender);
            if (is_system_timer (manifest, service)) {
                yield system_call ("RemoveSchedule",
                                   new Variant ("(sss)", manifest.app_id, service, schedule), null);
                changed (manifest.app_id);
                return;
            }
            timer_service (manifest, service);
            if (!Regex.match_simple ("^[a-z][a-z0-9-]{0,31}$", schedule)) {
                throw new AgentError.INVALID ("Bad schedule name");
            }
            var file = saved (manifest.app_id);
            var group = service + "." + schedule;
            // Kept as a mark, so a default the person removed does not come back
            store (file, group, {}, {}, {}, false);
            file.set_boolean (group, "Removed", true);
            save (manifest.app_id, file);
            yield apply (manifest);
            changed (manifest.app_id);
        }

        /* JSON: {"service.schedule": when it fires next, in seconds since 1970} for those that are on */
        public async string get_next_runs (BusName sender) throws Error {
            var manifest = yield caller (sender);
            var prefix = "oas-%s_".printf (manifest.app_id);
            var builder = new Json.Builder ();
            builder.begin_object ();
            foreach (var scope in new string[] { "--user", "--system" }) {
                string output;
                yield run ({ "systemctl", scope, "list-timers", "--all", "--output=json",
                             "oas-%s_*".printf (manifest.app_id) }, out output);
                foreach (var element in Json.from_string (output).get_array ().get_elements ()) {
                    var timer = element.get_object ();
                    var unit = timer.get_string_member ("unit");
                    if (unit.has_prefix (prefix) && !timer.get_null_member ("next")) {
                        var name = unit.substring (prefix.length, unit.length - prefix.length - ".timer".length);
                        var dash = name.last_index_of ("_");
                        builder.set_member_name (name.substring (0, dash) + "." + name.substring (dash + 1));
                        builder.add_int_value (timer.get_int_member ("next") / 1000000);
                    }
                }
            }
            builder.end_object ();
            return Json.to_string (builder.get_root (), false);
        }

        /* Makes the person's units match the saved schedules and defaults */
        private async void apply (Manifest manifest) throws Error {
            var file = saved (manifest.app_id);
            string[] on = {};
            string[] off = {};
            var names = new GenericSet<string> (str_hash, str_equal);
            foreach (unowned var t in manifest.timers.data) {
                names.add (t.service + "." + t.schedule);
            }
            foreach (unowned var group in file.get_groups ()) {
                names.add (group);
            }
            string[] groups = {};
            names.foreach ((name) => groups += name);

            DirUtils.create_with_parents (user_units (), 0700);
            foreach (unowned var group in groups) {
                var parts = group.split (".");
                var service = parts.length == 2 ? manifest.service (parts[0]) : null;
                if (service == null || service.system || !service.has_activation ("timer")) {
                    continue;
                }
                var name = timer_name (manifest.app_id, parts[0], parts[1]);
                var path = Path.build_filename (user_units (), name);
                TimerDefault? fallback = null;
                foreach (unowned var t in manifest.timers.data) {
                    if (t.service == parts[0] && t.schedule == parts[1]) {
                        fallback = t;
                    }
                }
                var enabled = fallback != null && fallback.enabled;
                if (file.has_group (group)) {
                    enabled = file.get_boolean (group, "Enabled");
                    if (file.has_key (group, "Removed")) {
                        FileUtils.unlink (path);
                    } else {
                        FileUtils.set_contents (path, timer_unit (
                            manifest.app_id, parts[0], parts[1], strings (file, group, "OnCalendar"),
                            strings (file, group, "Cron"), strings (file, group, "AfterStart"),
                            fallback == null || fallback.persistent, false));
                    }
                }
                if (enabled) {
                    on += name;
                } else {
                    off += name;
                }
            }
            string output;
            yield run ({ "systemctl", "--user", "daemon-reload" }, out output);
            foreach (unowned var name in off) {
                yield run ({ "systemctl", "--user", "disable", "--now", name }, out output);
            }
            foreach (unowned var name in on) {
                yield run ({ "systemctl", "--user", "enable", name }, out output);
                yield run ({ "systemctl", "--user", "restart", name }, out output);
            }
        }

        private bool starting = false;
        private bool start_again = false;

        private static string[] names_in (string directory) {
            string[] names = {};
            try {
                var dir = Dir.open (directory);
                string? name;
                while ((name = dir.read_name ()) != null) {
                    names += name;
                }
            } catch (FileError e) {
                // Nothing there
            }
            return names;
        }

        /* The compositor's grant for each app whose panel indicator the person allows, and for no other */
        private void sync_panel_grants () {
            string[] apps = {};
            foreach (unowned var id in names_in (paths.apps ())) {
                var manifest = load (id);
                // The system's copy of an app can outlast its uninstall by a moment
                if (installed (id) && manifest != null && manifest.panel_indicator
                    && approvals.allows (id, uid, PANEL_INDICATOR)) {
                    apps += id;
                }
            }
            try {
                PanelGrants.sync (Path.build_filename (Environment.get_user_config_dir (), "oculus-desktop",
                                                       "wayland-grants"), apps);
            } catch (Error e) {
                warning ("%s", e.message);
            }
        }

        /* At sign-in and after an approval: start what the person has approved */
        [DBus (visible = false)]
        public async void start_approved () {
            if (starting) {
                start_again = true;
                return;
            }
            starting = true;
            do {
                start_again = false;
                yield start_once ();
            } while (start_again);
            starting = false;
        }

        private bool installed (string app_id) {
            return FileUtils.test (Path.build_filename (paths.flatpak, "app", app_id), FileTest.IS_DIR);
        }

        /* Uninstalling an app takes the schedules that were changed for it */
        private async void forget_uninstalled () throws Error {
            var directory = Path.get_dirname (saved_path ("x"));
            foreach (unowned var entry in names_in (directory)) {
                if (!entry.has_suffix (".ini")) {
                    continue;
                }
                var app_id = entry.substring (0, entry.length - ".ini".length);
                if (installed (app_id)) {
                    continue;
                }
                foreach (unowned var group in saved (app_id).get_groups ()) {
                    var parts = group.split (".");
                    if (parts.length == 2) {
                        var name = timer_name (app_id, parts[0], parts[1]);
                        string output;
                        yield run ({ "systemctl", "--user", "disable", "--now", name }, out output);
                        FileUtils.unlink (Path.build_filename (user_units (), name));
                    }
                }
                FileUtils.unlink (saved_path (app_id));
            }
        }

        /* A unit whose file is gone stays loaded, and running, until it is stopped */
        private async void stop_removed () throws Error {
            string output;
            yield run ({ "systemctl", "--user", "list-units", "--all", "--output=json", "oas-*" }, out output);
            foreach (var element in Json.from_string (output).get_array ().get_elements ()) {
                var unit = element.get_object ();
                if (unit.get_string_member ("load") == "not-found") {
                    var name = unit.get_string_member ("unit");
                    string ignored;
                    yield run ({ "systemctl", "--user", "stop", name }, out ignored);
                    yield run ({ "systemctl", "--user", "disable", name }, out ignored);
                }
            }
        }

        private async void stop_app (Manifest manifest) throws Error {
            foreach (unowned var s in manifest.services.data) {
                if (s.system) {
                    continue;
                }
                var name = unit_name (manifest.app_id, s.name);
                string output;
                yield run ({ "systemctl", "--user", "disable", "--now", name + ".service", name + ".socket" },
                           out output);
                yield run ({ "systemctl", "--user", "stop", name + "@*.service", name + "_*.timer" }, out output);
                foreach (unowned var t in manifest.timers.data) {
                    if (t.service == s.name) {
                        yield run ({ "systemctl", "--user", "disable", "--now", timer_name (manifest.app_id, s.name,
                                                                                             t.schedule) },
                                   out output);
                    }
                }
            }
        }

        private async void start_once () {
            try {
                var ids = names_in (paths.apps ());
                string output;
                sync_panel_grants ();
                yield forget_uninstalled ();
                yield run ({ "systemctl", "--user", "daemon-reload" }, out output);
                yield stop_removed ();
                yield bus.call ("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus",
                                "ReloadConfig", null, null, DBusCallFlags.NONE, -1);
                foreach (unowned var id in ids) {
                    var manifest = load (id);
                    if (manifest == null) {
                        continue;
                    }
                    if (approvals.missing_personal (id, uid, Access.of (manifest)).length > 0) {
                        // Allowed before, perhaps: a wider version must not go on running on the old answer
                        yield stop_app (manifest);
                        continue;
                    }
                    foreach (unowned var s in manifest.services.data) {
                        var name = unit_name (id, s.name);
                        if (!s.system && s.has_activation ("persistent")) {
                            yield run ({ "systemctl", "--user", "enable", "--now", name + ".service" }, out output);
                            yield run ({ "systemctl", "--user", "try-restart", name + ".service" }, out output);
                        }
                        if (!s.system && s.has_activation ("socket")) {
                            yield run ({ "systemctl", "--user", "enable", "--now", name + ".socket" }, out output);
                        }
                    }
                    yield apply (manifest);
                }
            } catch (Error e) {
                debug ("%s", e.message);
            }
        }
    }
}

private async void mounts (string method) {
    try {
        var system = yield Bus.get (BusType.SYSTEM);
        yield system.call ("com.oculusdesktop.AppServices", "/com/oculusdesktop/AppServices",
                           "com.oculusdesktop.AppServices", method, null, null, DBusCallFlags.NONE, 60000);
    } catch (Error e) {
        debug ("%s: %s", method, e.message);
    }
}

int main (string[] args) {
    var loop = new MainLoop ();
    Bus.own_name (BusType.SESSION, "com.oculusdesktop.AppSchedules", BusNameOwnerFlags.NONE, (connection) => {
        var agent = new AppServices.Agent (connection);
        try {
            connection.register_object ("/com/oculusdesktop/AppSchedules", agent);
        } catch (IOError e) {
            warning ("%s", e.message);
            loop.quit ();
            return;
        }
        // The folders this person shares with apps are mounted while they are signed in
        mounts.begin ("MountAll");
        Unix.signal_add (15, () => {
            mounts.begin ("UnmountAll", () => loop.quit ());
            return Source.REMOVE;
        });
        agent.start_approved.begin ();
        agent.listen.begin ();
    }, null, () => loop.quit ());
    loop.run ();
    return 0;
}
