/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

/* An app's policy.ini: its services, their default timers, its policies and the actions they allow. Everything here
 * came from the app, so parsing refuses whatever isn't exactly what the generators and the executor expect. */
namespace AppServices {
    public errordomain ManifestError {
        INVALID
    }

    public class Service : Object {
        /* Who may change a system service's schedule */
        public string schedule_auth = "auth_admin";
        public string name;
        public bool system;
        public string[] activation = {};
        public string[] exec = {};
        public string home = "none";
        public bool network;
        public string[] talk = {};
        public string[] system_talk = {};
        public string[] policies = {};
        public string[] listen_stream = {};
        public string[] listen_datagram = {};

        public bool has_activation (string kind) {
            return kind in activation;
        }
    }

    public class TimerDefault : Object {
        public string service;
        public string schedule;
        public string[] on_calendar = {};
        public string[] cron = {};
        public string[] after_start = {};
        public bool persistent;
        public bool enabled;
        public bool user_editable;
    }

    public class Policy : Object {
        public string name;
        public string description;
        /* Untranslated, which is what an approval is tied to */
        public string description_raw;
        /* Language code to text, for whoever reads it later in their own language */
        public HashTable<string, string> translations = new HashTable<string, string> (str_hash, str_equal);
        public string auth = "auth_admin";
        public string[] actions = {};
    }

    public class Action : Object {
        public string name;
        public string[] command = {};
        public string helper = "";
        public string[] arguments = {};
        public string[] capabilities = {};
        public string[] write = {};
        public bool as_caller;
        public bool host_mounts;
        public string when = "now";
        /* Done by the host service itself, so the app's own programs need no privilege for them (src/daemon/Steps.vala):
         * units stopped before and started after, the app's extensions installed and removed, and folders the person
         * chooses mounted at `mount`, seen there as `owner`'s */
        public string[] stops = {};
        public string[] starts = {};
        public string[] extensions = {};
        public string mount = "";
        public string owner = "";

        /* Whether there is a program of the app's, or a host command, to run */
        public bool runs_program () {
            return helper != "" || command.length > 0;
        }

        public bool is_helper () {
            return helper != "";
        }
    }

    public class Manifest : Object {
        public const string[] ACTIVATIONS = { "persistent", "socket", "dbus", "timer" };
        public const string[] AUTHS = { "auth_admin", "auth_self", "auth_self_keep", "yes" };
        public const string[] WHENS = { "now", "boot", "uninstall" };
        public const string[] CAPABILITIES = {
            "CAP_SYS_ADMIN", "CAP_DAC_OVERRIDE", "CAP_DAC_READ_SEARCH", "CAP_FOWNER", "CAP_CHOWN", "CAP_SETUID",
            "CAP_SETGID", "CAP_NET_ADMIN", "CAP_NET_BIND_SERVICE"
        };
        /* Programs that run whatever they are given, which would make a "declared command" mean anything */
        private const string[] RUNNERS = {
            "sh", "bash", "dash", "zsh", "fish", "csh", "tcsh", "ksh", "env", "xargs", "find", "awk", "gawk", "sed",
            "busybox", "perl", "ruby", "node", "lua", "gdb", "nsenter", "unshare", "chroot", "sudo", "su",
            "runuser", "pkexec", "systemd-run", "systemctl", "busctl", "gdbus", "flatpak", "flatpak-spawn", "ssh",
            "script", "setsid", "nohup", "nice", "timeout", "stdbuf", "tar", "rsync"
        };
        /* Talking to these is a way out of any sandbox */
        private const string[] FORBIDDEN_TALK = {
            "org.freedesktop.systemd1", "org.freedesktop.Flatpak", "org.freedesktop.DBus",
            "com.oculusdesktop.AppServices", "org.freedesktop.impl.portal.PermissionStore"
        };

        public string app_id;
        public string os_version = "";
        /* The app the signed policy names, so that one app's signed files are no use to another */
        private string signed_for = "";
        public GenericArray<Service> services = new GenericArray<Service> ();
        public GenericArray<TimerDefault> timers = new GenericArray<TimerDefault> ();
        public GenericArray<Policy> policies = new GenericArray<Policy> ();
        public GenericArray<Action> actions = new GenericArray<Action> ();

        public Service? service (string name) {
            foreach (unowned var s in services.data) {
                if (s.name == name) {
                    return s;
                }
            }
            return null;
        }

        public Policy? policy (string name) {
            foreach (unowned var p in policies.data) {
                if (p.name == name) {
                    return p;
                }
            }
            return null;
        }

        public Action? action (string name) {
            foreach (unowned var a in actions.data) {
                if (a.name == name) {
                    return a;
                }
            }
            return null;
        }

        /* The policy that allows `service` to run `action`, if one does */
        public Policy? policy_allowing (Service service, string action) {
            foreach (unowned var name in service.policies) {
                var p = policy (name);
                if (p != null && action in p.actions) {
                    return p;
                }
            }
            return null;
        }

        public string bus_name (Service service) {
            return "com.oculusdesktop.Services.%s.%s".printf (app_id, service.name);
        }

        /* Every file of the app the services and actions run */
        public string[] programs () {
            var found = new GenericSet<string> (str_hash, str_equal);
            string[] result = {};
            foreach (unowned var s in services.data) {
                if (found.add (s.exec[0])) {
                    result += s.exec[0];
                }
            }
            foreach (unowned var a in actions.data) {
                if (a.is_helper () && found.add (a.helper)) {
                    result += a.helper;
                }
            }
            return result;
        }

        public static Manifest parse (string app_id, string data) throws ManifestError {
            if (!GLib.Application.id_is_valid (app_id) || app_id.contains ("..")) {
                throw new ManifestError.INVALID ("Not an app ID: %s", app_id);
            }
            var file = new KeyFile ();
            try {
                file.load_from_data (data, data.length, KeyFileFlags.KEEP_TRANSLATIONS);
                var manifest = new Manifest ();
                manifest.app_id = app_id;
                foreach (unowned var group in file.get_groups ()) {
                    var parts = group.split (" ");
                    if (group == "Manifest") {
                        check_keys (file, group, { "App", "OSVersion" });
                        manifest.signed_for = optional (file, group, "App");
                        manifest.os_version = optional (file, group, "OSVersion");
                    } else if (parts.length != 2) {
                        throw new ManifestError.INVALID ("Unknown group [%s]", group);
                    } else if (parts[0] == "Service") {
                        manifest.services.add (read_service (file, group, parts[1]));
                    } else if (parts[0] == "Timer") {
                        manifest.timers.add (read_timer (file, group, parts[1]));
                    } else if (parts[0] == "Policy") {
                        manifest.policies.add (read_policy (file, group, parts[1]));
                    } else if (parts[0] == "Action") {
                        manifest.actions.add (read_action (file, group, parts[1], app_id));
                    } else {
                        throw new ManifestError.INVALID ("Unknown group [%s]", group);
                    }
                }
                if (manifest.signed_for != app_id) {
                    throw new ManifestError.INVALID ("[Manifest] App must be %s", app_id);
                }
                manifest.check ();
                return manifest;
            } catch (KeyFileError e) {
                throw new ManifestError.INVALID ("%s", e.message);
            }
        }

        private void check () throws ManifestError {
            if (services.length == 0) {
                throw new ManifestError.INVALID ("No services");
            }
            foreach (unowned var s in services.data) {
                foreach (unowned var name in s.policies) {
                    if (policy (name) == null) {
                        throw new ManifestError.INVALID ("Service %s lists unknown policy %s", s.name, name);
                    }
                }
            }
            foreach (unowned var p in policies.data) {
                foreach (unowned var name in p.actions) {
                    if (action (name) == null) {
                        throw new ManifestError.INVALID ("Policy %s lists unknown action %s", p.name, name);
                    }
                }
            }
            foreach (unowned var a in actions.data) {
                var used = false;
                foreach (unowned var p in policies.data) {
                    used = used || a.name in p.actions;
                }
                if (!used) {
                    throw new ManifestError.INVALID ("Action %s is in no policy, so nothing guards it", a.name);
                }
            }
            foreach (unowned var t in timers.data) {
                var s = service (t.service);
                if (s == null || !s.has_activation ("timer")) {
                    throw new ManifestError.INVALID ("Timer %s.%s has no timer activated service", t.service,
                                                     t.schedule);
                }
            }
        }

        private static Service read_service (KeyFile file, string group, string name)
            throws ManifestError, KeyFileError {
            check_name (name);
            check_keys (file, group, { "Type", "Activation", "Exec", "Home", "Network", "Talk", "SystemTalk",
                                       "Policies", "ListenStream", "ListenDatagram",
                                       "ScheduleAuth" });
            var s = new Service () { name = name };
            var type = file.get_string (group, "Type");
            if (type != "user" && type != "system") {
                throw new ManifestError.INVALID ("[%s] Type is user or system", group);
            }
            s.system = type == "system";
            s.activation = list (file, group, "Activation");
            if (s.activation.length == 0) {
                throw new ManifestError.INVALID ("[%s] has no Activation", group);
            }
            foreach (unowned var kind in s.activation) {
                if (!(kind in ACTIVATIONS)) {
                    throw new ManifestError.INVALID ("[%s] unknown activation %s", group, kind);
                }
            }
            s.exec = list (file, group, "Exec");
            if (s.exec.length == 0) {
                throw new ManifestError.INVALID ("[%s] has no Exec", group);
            }
            check_program (s.exec[0]);
            for (var i = 1; i < s.exec.length; i++) {
                if (s.exec[i] != "{schedule}" && !Regex.match_simple ("^[A-Za-z0-9_=./-]{1,64}$", s.exec[i])) {
                    throw new ManifestError.INVALID ("[%s] bad argument %s", group, s.exec[i]);
                }
            }
            s.home = optional (file, group, "Home", "none");
            if (!(s.home in new string[] { "none", "read-only", "read-write" })) {
                throw new ManifestError.INVALID ("[%s] Home is none, read-only or read-write", group);
            }
            if (s.system && s.home != "none") {
                throw new ManifestError.INVALID ("[%s] a system service has no home folder access", group);
            }
            s.network = boolean (file, group, "Network", false);
            s.talk = list (file, group, "Talk");
            s.system_talk = list (file, group, "SystemTalk");
            foreach (var names in new string[] { string.joinv (";", s.talk), string.joinv (";", s.system_talk) }) {
                foreach (unowned var bus in names.split (";")) {
                    if (bus != "" && (!DBus.is_name (bus) || bus.has_prefix (":") || bus in FORBIDDEN_TALK)) {
                        throw new ManifestError.INVALID ("[%s] may not talk to %s", group, bus);
                    }
                }
            }
            s.schedule_auth = optional (file, group, "ScheduleAuth", "auth_admin");
            if (!(s.schedule_auth in AUTHS)) {
                throw new ManifestError.INVALID ("[%s] unknown ScheduleAuth %s", group, s.schedule_auth);
            }
            if (file.has_key (group, "ScheduleAuth") && !(s.system && s.has_activation ("timer"))) {
                throw new ManifestError.INVALID ("[%s] ScheduleAuth is for a system service on a timer", group);
            }
            s.policies = list (file, group, "Policies");
            s.listen_stream = list (file, group, "ListenStream");
            s.listen_datagram = list (file, group, "ListenDatagram");
            var sockets = s.listen_stream.length + s.listen_datagram.length;
            if (s.has_activation ("socket") != (sockets > 0)) {
                throw new ManifestError.INVALID ("[%s] socket activation and Listen lines go together", group);
            }
            foreach (var lines in new string[] { string.joinv (";", s.listen_stream),
                                                 string.joinv (";", s.listen_datagram) }) {
                foreach (unowned var address in lines.split (";")) {
                    if (address == "") {
                        continue;
                    }
                    if (Regex.match_simple ("^[0-9]{1,5}$", address)) {
                        var port = int.parse (address);
                        if (!s.network || port < 1024 || port > 65535) {
                            throw new ManifestError.INVALID ("[%s] a port needs Network=yes and is 1024 or above",
                                                             group);
                        }
                    } else if (!Regex.match_simple ("^[a-z0-9][a-z0-9._-]{0,63}$", address)) {
                        // A plain name is a socket in the service's runtime directory
                        throw new ManifestError.INVALID ("[%s] bad socket %s", group, address);
                    }
                }
            }
            return s;
        }

        private static TimerDefault read_timer (KeyFile file, string group, string name)
            throws ManifestError, KeyFileError {
            var parts = name.split (".");
            if (parts.length != 2) {
                throw new ManifestError.INVALID ("[%s] is named service.schedule", group);
            }
            check_name (parts[0]);
            check_name (parts[1]);
            check_keys (file, group, { "OnCalendar", "Cron", "AfterStart", "Persistent", "Enabled", "UserEditable" });
            var t = new TimerDefault () { service = parts[0], schedule = parts[1] };
            t.on_calendar = list (file, group, "OnCalendar");
            t.cron = list (file, group, "Cron");
            t.after_start = list (file, group, "AfterStart");
            t.persistent = boolean (file, group, "Persistent", true);
            t.enabled = boolean (file, group, "Enabled", false);
            t.user_editable = boolean (file, group, "UserEditable", true);
            try {
                Schedule.check (t.on_calendar, t.cron, t.after_start);
            } catch (ScheduleError e) {
                throw new ManifestError.INVALID ("[%s] %s", group, e.message);
            }
            return t;
        }

        private static Policy read_policy (KeyFile file, string group, string name)
            throws ManifestError, KeyFileError {
            check_name (name);
            check_keys (file, group, { "Description", "Auth", "Actions" });
            var p = new Policy () { name = name };
            p.description_raw = file.get_string (group, "Description").strip ();
            p.description = file.get_locale_string (group, "Description").strip ();
            foreach (unowned var key in file.get_keys (group)) {
                if (key.has_prefix ("Description[") && key.has_suffix ("]")) {
                    p.translations[key.substring (12, key.length - 13)] = file.get_string (group, key).strip ();
                }
            }
            string[] texts = { p.description_raw, p.description };
            foreach (unowned var text in p.translations.get_values ()) {
                texts += text;
            }
            foreach (unowned var text in texts) {
                if (text == "" || text.char_count () > 200 || has_control (text)) {
                    throw new ManifestError.INVALID ("[%s] needs a one line description of up to 200 characters",
                                                     group);
                }
            }
            p.auth = file.get_string (group, "Auth");
            if (!(p.auth in AUTHS)) {
                throw new ManifestError.INVALID ("[%s] unknown Auth %s", group, p.auth);
            }
            p.actions = list (file, group, "Actions");
            if (p.actions.length == 0) {
                throw new ManifestError.INVALID ("[%s] has no Actions", group);
            }
            return p;
        }

        private static Action read_action (KeyFile file, string group, string name, string app_id)
            throws ManifestError, KeyFileError {
            check_name (name);
            check_keys (file, group, { "Command", "Helper", "Arguments", "Capabilities", "Write", "As", "HostMounts",
                                       "When", "Stops", "Starts", "Extensions", "Mount", "Owner" });
            var a = new Action () { name = name };
            a.command = list (file, group, "Command");
            a.helper = optional (file, group, "Helper");
            a.arguments = list (file, group, "Arguments");
            a.capabilities = list (file, group, "Capabilities");
            a.write = list (file, group, "Write");
            var as = optional (file, group, "As", "root");
            if (as != "root" && as != "caller") {
                throw new ManifestError.INVALID ("[%s] As is root or caller", group);
            }
            a.as_caller = as == "caller";
            a.host_mounts = boolean (file, group, "HostMounts", false);
            a.when = optional (file, group, "When", "now");
            if (!(a.when in WHENS)) {
                throw new ManifestError.INVALID ("[%s] When is now, boot or uninstall", group);
            }
            read_steps (file, group, app_id, a);
            var steps = a.stops.length + a.starts.length + a.extensions.length > 0;
            if (a.command.length > 0 && a.helper != "") {
                throw new ManifestError.INVALID ("[%s] has a Command or a Helper", group);
            }
            if (!a.runs_program () && !steps && a.mount == "") {
                throw new ManifestError.INVALID ("[%s] has a Command or a Helper", group);
            }
            if (a.mount != "" && (a.runs_program () || steps || a.capabilities.length > 0 || a.write.length > 0)) {
                throw new ManifestError.INVALID ("[%s] a Mount action does nothing else", group);
            }
            if (a.helper != "") {
                check_program (a.helper);
            } else if (a.command.length > 0) {
                var program = a.command[0];
                var base_name = Path.get_basename (program);
                if (!(program.has_prefix ("/usr/bin/") || program.has_prefix ("/usr/sbin/"))
                    || program != "/usr/%s/%s".printf (program.split ("/")[2], base_name)
                    || base_name in RUNNERS || base_name.has_prefix ("python") || base_name.has_prefix ("ld-")) {
                    throw new ManifestError.INVALID ("[%s] %s is not an allowed command", group, program);
                }
                if (a.arguments.length > 0) {
                    throw new ManifestError.INVALID ("[%s] a Command has its arguments on its own line", group);
                }
            }
            foreach (var argument in a.helper != "" ? a.arguments : a.command) {
                Parameters.check_template (argument);
            }
            foreach (unowned var cap in a.capabilities) {
                if (!(cap in CAPABILITIES)) {
                    throw new ManifestError.INVALID ("[%s] capability %s is not allowed", group, cap);
                }
            }
            if (a.as_caller && (a.capabilities.length > 0 || a.host_mounts)) {
                throw new ManifestError.INVALID ("[%s] an action run as the caller has no capabilities", group);
            }
            foreach (unowned var path in a.write) {
                var plain = path.has_prefix ("/") && !path.contains ("..") && !path.contains ("{")
                    && !path.contains (" ") && !has_control (path) && path != "/";
                if (!plain && path != "{store}" && path != "{caller.home}") {
                    throw new ManifestError.INVALID ("[%s] cannot list %s as writable", group, path);
                }
            }
            return a;
        }

        private static void read_steps (KeyFile file, string group, string app_id, Action a)
            throws ManifestError, KeyFileError {
            a.stops = list (file, group, "Stops");
            a.starts = list (file, group, "Starts");
            a.extensions = list (file, group, "Extensions");
            a.mount = optional (file, group, "Mount");
            a.owner = optional (file, group, "Owner");
            foreach (var names in new string[] { string.joinv (";", a.stops), string.joinv (";", a.starts) }) {
                foreach (unowned var unit in names.split (";")) {
                    if (unit != "" && !Regex.match_simple ("^[A-Za-z0-9][A-Za-z0-9_.-]{0,80}\\.service$", unit)) {
                        throw new ManifestError.INVALID ("[%s] %s is not a service", group, unit);
                    }
                }
            }
            foreach (unowned var extension in a.extensions) {
                // Only parts of the app itself
                if (!extension.has_prefix (app_id + ".") || !GLib.Application.id_is_valid (extension)) {
                    throw new ManifestError.INVALID ("[%s] %s is not an extension of this app", group, extension);
                }
            }
            if (a.mount != "") {
                var rest = a.mount.has_prefix ("{caller.home}/") ? a.mount.substring ("{caller.home}/".length) : "";
                if (!Parameters.valid_path (rest) || rest.contains ("{")) {
                    throw new ManifestError.INVALID ("[%s] Mount is a folder under {caller.home}/", group);
                }
            }
            if (a.owner != "" && (a.mount == "" || !Regex.match_simple ("^[0-9]{1,6}:[0-9]{1,6}$", a.owner))) {
                throw new ManifestError.INVALID ("[%s] Owner is uid:gid, for a Mount", group);
            }
            var any = a.stops.length + a.starts.length + a.extensions.length > 0 || a.mount != "";
            if (any && (optional (file, group, "As", "root") != "root" || optional (file, group, "When", "now") == "boot")) {
                throw new ManifestError.INVALID ("[%s] the host does these as itself, and not at boot", group);
            }
            if (optional (file, group, "When", "now") == "uninstall" && (a.extensions.length > 0 || a.mount != "")) {
                throw new ManifestError.INVALID ("[%s] extensions and mounts go with the app by themselves", group);
            }
        }

        private static void check_name (string name) throws ManifestError {
            if (!Regex.match_simple ("^[a-z][a-z0-9-]{0,31}$", name)) {
                throw new ManifestError.INVALID ("Bad name: %s", name);
            }
        }

        private static void check_program (string path) throws ManifestError {
            if (!Regex.match_simple ("^(libexec|bin)/[A-Za-z0-9_][A-Za-z0-9._-]{0,63}$", path)) {
                throw new ManifestError.INVALID ("A program is a file in libexec/ or bin/, not %s", path);
            }
        }

        private static void check_keys (KeyFile file, string group, string[] known)
            throws ManifestError, KeyFileError {
            foreach (unowned var key in file.get_keys (group)) {
                var plain = key.split ("[")[0];
                if (!(plain in known)) {
                    throw new ManifestError.INVALID ("[%s] unknown key %s", group, key);
                }
            }
        }

        private static string optional (KeyFile file, string group, string key, string fallback = "")
            throws KeyFileError {
            return file.has_key (group, key) ? file.get_string (group, key).strip () : fallback;
        }

        private static bool boolean (KeyFile file, string group, string key, bool fallback) throws KeyFileError {
            if (!file.has_key (group, key)) {
                return fallback;
            }
            var value = file.get_string (group, key).strip ();
            if (value != "yes" && value != "no") {
                throw new KeyFileError.INVALID_VALUE ("%s is yes or no", key);
            }
            return value == "yes";
        }

        private static string[] list (KeyFile file, string group, string key)
            throws ManifestError, KeyFileError {
            string[] result = {};
            if (!file.has_key (group, key)) {
                return result;
            }
            foreach (unowned var item in file.get_string_list (group, key)) {
                var value = item.strip ();
                if (has_control (value)) {
                    throw new ManifestError.INVALID ("[%s] %s has a control character", group, key);
                }
                if (value != "") {
                    result += value;
                }
            }
            return result;
        }
    }

    public bool has_control (string text) {
        unichar c;
        for (var i = 0; text.get_next_char (ref i, out c);) {
            if (c.iscntrl ()) {
                return true;
            }
        }
        return false;
    }
}
