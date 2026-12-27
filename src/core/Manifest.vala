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
        /* The [Devices] blocks it may use */
        public string[] devices = {};
        /* A system service of the app whose sockets this one may use */
        public string uses = "";
        /* A person's service that reaches their sound server */
        public bool session_audio = false;
        /* Host folders of a system service, "/path:ro" or "/path:rw" */
        public string[] paths = {};
        public string[] capabilities = {};
        public string[] listen_stream = {};
        public string[] listen_datagram = {};
        /* The oldest release it runs on, and what it needs from the image (Platform.vala) */
        public string min_platform = "";
        public string[] needs_libraries = {};
        public string[] needs_programs = {};
        /* Whether the app is of no use without it */
        public bool required = true;
        /* Whether this computer can run it; set by Platform.assess */
        public bool available = true;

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
        /* Only from a session at the computer, not over the network */
        public bool active_only = false;
        /* The app's short name for the access, shown with its description wherever it is asked for or listed */
        public string title = "";
        public string title_raw = "";
        public HashTable<string, string> title_translations = new HashTable<string, string> (str_hash, str_equal);
        /* All that anything run under this policy may hold */
        public string[] capabilities = {};
        /* An administrator's password once, kept until it is removed */
        public bool persist = false;
        public string[] actions = {};
    }

    public class Action : Object {
        public string name;
        public string[] command = {};
        public string helper = "";
        public string[] arguments = {};
        public string[] capabilities = {};
        public string[] write = {};
        /* What it may see beside what it may write: it has nothing of the computer's it doesn't list */
        public string[] read = {};
        /* Commands the image offers, run by the host once the app's program has succeeded (commands.d) */
        public string[] then = {};
        public bool as_caller;
        /* Run as uid 0 of its own sandbox rather than as the app's account, for a program that refuses anyone else. It holds
         * only the capabilities listed, in the same empty root, so it is no more than the account with them (and with
         * /root being a folder of the person's store). */
        public bool root_user;
        /* The settings daemon may run it for the person who starts the app (an action of a policy with Auth=yes), for something
         * that has to be done again for each person the first time they use the app: it adds nothing else the app can do */
        public bool on_launch;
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
        /* A system extension (/var/lib/extensions/<name>.raw) the program makes, which the host then merges. Adds software to
         * the computer for everyone, so it is a grant of its own */
        public string sysext = "";
        /* A folder directly under /var/lib that only this app writes: the one place its program may keep files there */
        public string owns = "";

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
        public const string[] WHENS = { "now", "boot", "install", "uninstall" };
        public const string[] CAPABILITIES = {
            "CAP_SYS_ADMIN", "CAP_DAC_OVERRIDE", "CAP_DAC_READ_SEARCH", "CAP_FOWNER", "CAP_CHOWN", "CAP_SETUID",
            "CAP_SETGID", "CAP_NET_ADMIN", "CAP_NET_BIND_SERVICE"
        };
        public const string[] SERVICE_KEYS = {
            "Type", "Activation", "Exec", "Home", "Network", "Talk", "SystemTalk", "Policies", "ListenStream",
            "ListenDatagram", "ScheduleAuth", "Devices", "Uses", "Session", "Paths", "Capabilities", "MinPlatform",
            "NeedsLibraries", "NeedsPrograms", "Required"
        };
        /* Where a system service may be given write access: data, and nothing that is later run or read to decide
         * what may happen */
        private const string[] WRITABLE = { "/var/lib/", "/var/opt/", "/var/cache/", "/var/log/", "/srv/" };
        private const string[] NEVER_WRITABLE = {
            "/var/lib/oculus", "/var/lib/flatpak", "/var/lib/selinux", "/var/lib/systemd", "/var/lib/polkit-1",
            "/var/lib/AccountsService", "/var/lib/extensions", "/var/lib/confexts", "/var/lib/portables",
            "/var/lib/containers", "/var/lib/machines", "/var/lib/sddm", "/var/lib/gdm", "/var/lib/lightdm"
        };
        /* Programs that run whatever they are given, which would make a "declared command" mean anything */
        internal const string[] RUNNERS = {
            "sh", "bash", "dash", "zsh", "fish", "csh", "tcsh", "ksh", "env", "xargs", "find", "awk", "gawk", "sed",
            "busybox", "perl", "ruby", "node", "lua", "gdb", "nsenter", "unshare", "chroot", "sudo", "su",
            "runuser", "pkexec", "systemd-run", "systemctl", "busctl", "gdbus", "flatpak", "flatpak-spawn", "ssh",
            "script", "setsid", "nohup", "nice", "timeout", "stdbuf", "tar", "rsync"
        };
        private const string[] RESERVED_IDS = { "org.freedesktop", "com.oculusdesktop.appservices" };
        /* Never to be written by an app's action, whatever an image offers: what is approved and what is run */
        private const string[] NEVER_READ = {
            "/var/lib/oculus-services", "/etc", "/proc", "/sys", "/dev", "/run"
        };
        private const string[] NEVER_WRITE = {
            "/var/lib/oculus-services", "/var/lib/flatpak", "/usr", "/boot", "/proc",
            "/sys", "/dev", "/run"
        };
        /* Talking to these is a way out of any sandbox. What may be talked to at all is the image's (talk.d). */
        private const string[] FORBIDDEN_TALK = {
            "org.freedesktop.systemd1", "org.freedesktop.Flatpak", "org.freedesktop.DBus",
            "com.oculusdesktop.AppServices", "com.oculusdesktop.AppFeatures",
            "org.freedesktop.impl.portal.PermissionStore"
        };

        public string app_id;
        /* The app the signed policy names, so that one app's signed files are no use to another */
        private string signed_for = "";
        public GenericArray<Service> services = new GenericArray<Service> ();
        public GenericArray<TimerDefault> timers = new GenericArray<TimerDefault> ();
        public GenericArray<Policy> policies = new GenericArray<Policy> ();
        public GenericArray<Action> actions = new GenericArray<Action> ();
        public GenericArray<DeviceSet> devices = new GenericArray<DeviceSet> ();
        /* `[Manifest] IdentifyCallers=yes`, `VerifyUser=yes`, `KeepSecrets=yes` and `PanelIndicator=yes`: what the host does for
         * the app itself when it asks. Each person allows them, and may take them back. */
        public bool identify_callers = false;
        public bool verify_user = false;
        public bool keep_secrets = false;
        public bool panel_indicator = false;

        /* Those the app declares */
        public string[] features () {
            string[] result = {};
            if (identify_callers) {
                result += IDENTIFY_CALLERS;
            }
            if (verify_user) {
                result += VERIFY_USER;
            }
            if (keep_secrets) {
                result += KEEP_SECRETS;
            }
            if (panel_indicator) {
                result += PANEL_INDICATOR;
            }
            return result;
        }

        public Service? service (string name) {
            foreach (unowned var s in services.data) {
                if (s.name == name) {
                    return s;
                }
            }
            return null;
        }

        public DeviceSet? device_set (string name) {
            foreach (unowned var d in devices.data) {
                if (d.name == name) {
                    return d;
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

        /* Capabilities that make whoever holds them the computer's administrator */
        private const string[] ADMINISTRATOR = { "CAP_SYS_ADMIN", "CAP_SETUID", "CAP_SETGID" };

        /* Whether what this policy guards can do anything an administrator can */
        public bool is_admin (Policy policy) {
            foreach (unowned var cap in policy.capabilities) {
                if (cap in ADMINISTRATOR) {
                    return true;
                }
            }
            foreach (unowned var name in policy.actions) {
                var a = action (name);
                if (a != null && a.host_mounts) {
                    return true;
                }
            }
            return false;
        }

        /* What has to hold for consent to mean something. An installed app from before these rules is still read
         * without them where only its requirements matter (`strict` off). */
        private void check_grants () throws ManifestError {
            foreach (unowned var p in policies.data) {
                if (p.title == "") {
                    throw new ManifestError.INVALID ("[Policy %s] needs a Name", p.name);
                }
                foreach (unowned var name in p.actions) {
                    var a = action (name);
                    if (a == null) {
                        continue;
                    }
                    if (a.on_launch && (p.auth != "yes" || p.persist || a.as_caller || a.when != "now")) {
                        throw new ManifestError.INVALID ("[Policy %s] %s runs when the app starts, so the policy is Auth=yes, not Persist, and the "
                                                         + "action is run now as root", p.name, name);
                    }
                    foreach (unowned var cap in a.capabilities) {
                        if (!(cap in p.capabilities)) {
                            throw new ManifestError.INVALID ("[Policy %s] does not list %s, which %s holds", p.name,
                                                             cap, name);
                        }
                    }
                }
                if (is_admin (p) && p.auth != "auth_admin") {
                    throw new ManifestError.INVALID ("[Policy %s] gives an administrator's access, so Auth is "
                                                     + "auth_admin", p.name);
                }
                if (p.persist && p.auth == "yes") {
                    throw new ManifestError.INVALID ("[Policy %s] Persist keeps what was asked for, and Auth=yes "
                                                     + "asks nothing", p.name);
                }
            }
            // What runs on its own has nobody to ask
            foreach (unowned var s in services.data) {
                if (!s.has_activation ("timer") && !s.has_activation ("persistent")) {
                    continue;
                }
                foreach (unowned var name in s.policies) {
                    var p = policy (name);
                    if (p != null && is_admin (p) && !p.persist) {
                        throw new ManifestError.INVALID ("[Service %s] runs on its own, so [Policy %s] has to be "
                                                         + "Persist=yes", s.name, name);
                    }
                }
            }
        }

        public static Manifest parse (string app_id, string data, bool strict = true) throws ManifestError {
            if (!GLib.Application.id_is_valid (app_id) || app_id.contains ("..")) {
                throw new ManifestError.INVALID ("Not an app ID: %s", app_id);
            }
            // The app's polkit actions are named after it, so it can't be named after the host's own
            foreach (unowned var reserved in RESERVED_IDS) {
                if (app_id == reserved || app_id.has_prefix (reserved + ".")) {
                    throw new ManifestError.INVALID ("%s is a name of the system's own", app_id);
                }
            }
            var file = new KeyFile ();
            try {
                file.load_from_data (data, data.length, KeyFileFlags.KEEP_TRANSLATIONS);
                var manifest = new Manifest ();
                manifest.app_id = app_id;
                foreach (unowned var group in file.get_groups ()) {
                    var parts = group.split (" ");
                    if (group == "Manifest") {
                        check_keys (file, group, { "App", "IdentifyCallers", "VerifyUser", "KeepSecrets", "PanelIndicator" });
                        manifest.identify_callers = boolean (file, group, "IdentifyCallers", false);
                        manifest.verify_user = boolean (file, group, "VerifyUser", false);
                        manifest.keep_secrets = boolean (file, group, "KeepSecrets", false);
                        manifest.panel_indicator = boolean (file, group, "PanelIndicator", false);
                        manifest.signed_for = optional (file, group, "App");
                    } else if (parts.length != 2) {
                        throw new ManifestError.INVALID ("Unknown group [%s]", group);
                    } else if (parts[0] == "Service") {
                        manifest.services.add (read_service (file, group, parts[1]));
                    } else if (parts[0] == "Timer") {
                        manifest.timers.add (read_timer (file, group, parts[1]));
                    } else if (parts[0] == "Policy") {
                        manifest.policies.add (read_policy (file, group, parts[1]));
                    } else if (parts[0] == "Devices") {
                        manifest.devices.add (read_devices (file, group, parts[1]));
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
                if (strict) {
                    manifest.check_grants ();
                }
                return manifest;
            } catch (KeyFileError e) {
                throw new ManifestError.INVALID ("%s", e.message);
            }
        }

        private void check () throws ManifestError {
            // An app may have only what the host does for it when it is installed and removed (When=install, When=uninstall)
            var hooks = false;
            foreach (unowned var a in actions.data) {
                hooks = hooks || a.when == "install" || a.when == "uninstall";
            }
            if (services.length == 0 && !hooks && features ().length == 0) {
                throw new ManifestError.INVALID ("No services");
            }
            foreach (unowned var s in services.data) {
                foreach (unowned var name in s.policies) {
                    if (policy (name) == null) {
                        throw new ManifestError.INVALID ("Service %s lists unknown policy %s", s.name, name);
                    }
                }
            }
            foreach (unowned var s in services.data) {
                foreach (unowned var name in s.devices) {
                    if (device_set (name) == null) {
                        throw new ManifestError.INVALID ("Service %s lists unknown devices %s", s.name, name);
                    }
                }
                if (s.uses != "") {
                    var used = service (s.uses);
                    if (used == null || used == s || !s.system || !used.system || used.uses != ""
                        || !used.has_activation ("persistent")) {
                        throw new ManifestError.INVALID ("Service %s: Uses names another system service of the app, "
                                                         + "which is persistent and uses none", s.name);
                    }
                }
                if (s.uses == "" && !is_used (s)) {
                    foreach (unowned var argument in s.exec) {
                        if (argument.contains ("{runtime}")) {
                            throw new ManifestError.INVALID ("Service %s: {runtime} goes with Uses", s.name);
                        }
                    }
                }
                // What a service may write it may also fill with links, so nothing else is mounted from inside it
                foreach (unowned var entry in s.paths) {
                    foreach (unowned var other in services.data) {
                        foreach (unowned var outer in other.paths) {
                            if (outer.has_suffix (":rw")
                                && entry.has_prefix (outer.substring (0, outer.length - 3) + "/")) {
                                throw new ManifestError.INVALID ("Service %s: %s is inside a folder that can be "
                                                                 + "written", s.name, entry);
                            }
                        }
                    }
                }
                // Another program of the person's would have the access too, were it theirs
                if (s.devices.length > 0 && !s.system) {
                    throw new ManifestError.INVALID ("Service %s: only a system service has devices", s.name);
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
            check_keys (file, group, SERVICE_KEYS);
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
                var plain = s.exec[i].replace ("{runtime}", "r").replace ("{state}", "s");
                if (s.exec[i] != "{schedule}" && !Regex.match_simple ("^[A-Za-z0-9_=:./-]{1,64}$", plain)) {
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
                    if (bus != "" && (!DBus.is_name (bus) || bus.has_prefix (":") || bus in FORBIDDEN_TALK
                                      || bus.has_prefix ("com.oculusdesktop.Services.")
                                      || bus == "com.oculusdesktop.AppSchedules")) {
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
            s.devices = list (file, group, "Devices");
            read_host_access (file, group, s);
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
            read_requirements (file, group, s);
            return s;
        }

        private static void read_host_access (KeyFile file, string group, Service s)
            throws ManifestError, KeyFileError {
            s.uses = optional (file, group, "Uses");
            var session = optional (file, group, "Session");
            if (session != "" && (session != "audio" || s.system)) {
                throw new ManifestError.INVALID ("[%s] Session=audio is for a user service", group);
            }
            s.session_audio = session != "";
            s.paths = list (file, group, "Paths");
            s.capabilities = list (file, group, "Capabilities");
            if (!s.system && s.paths.length + s.capabilities.length > 0) {
                throw new ManifestError.INVALID ("[%s] Paths and Capabilities are for a system service", group);
            }
            foreach (unowned var cap in s.capabilities) {
                if (!(cap in CAPABILITIES)) {
                    throw new ManifestError.INVALID ("[%s] capability %s is not available", group, cap);
                }
            }
            foreach (unowned var entry in s.paths) {
                if (!is_allowed_path (entry)) {
                    throw new ManifestError.INVALID ("[%s] %s may not be given to a service", group, entry);
                }
            }
        }

        private static bool is_allowed_path (string entry) {
            if (!Regex.match_simple ("^(/[A-Za-z0-9_@+.-]+)+:(ro|rw)$", entry)) {
                return false;
            }
            var path = entry.substring (0, entry.length - 3);
            foreach (unowned var part in path.substring (1).split ("/")) {
                if (part == "." || part == "..") {
                    return false;
                }
            }
            if (entry.has_suffix (":rw")) {
                var allowed = false;
                foreach (unowned var prefix in WRITABLE) {
                    allowed = allowed || path.has_prefix (prefix);
                }
                foreach (unowned var prefix in NEVER_WRITABLE) {
                    allowed = allowed && !path.has_prefix (prefix);
                }
                return allowed;
            }
            // Its own view of these stays; people's folders are no system service's
            foreach (unowned var root in new string[] { "/proc", "/sys", "/dev", "/run", "/var/run", "/home",
                                                        "/var/home", "/root", "/var/roothome" }) {
                if (path == root || path.has_prefix (root + "/")) {
                    return false;
                }
            }
            return true;
        }

        /* Whether a folder an app asks to have shared may be offered to the person at all: nothing hidden, where keys,
         * sign-ins and settings live, and no way round */
        public static bool shareable (string folder) {
            if (folder == "" || has_control (folder)) {
                return false;
            }
            foreach (unowned var part in folder.split ("/")) {
                if (part.has_prefix (".")) {
                    return false;
                }
            }
            return true;
        }

        /* Whether another service of the app uses this one's sockets */
        public bool is_used (Service service) {
            foreach (unowned var s in services.data) {
                if (s.uses == service.name) {
                    return true;
                }
            }
            return false;
        }

        private static void read_requirements (KeyFile file, string group, Service s)
            throws ManifestError, KeyFileError {
            s.min_platform = optional (file, group, "MinPlatform");
            if (s.min_platform != "" && !Regex.match_simple ("^[0-9]{1,4}(\\.[0-9]{1,4}){0,2}$", s.min_platform)) {
                throw new ManifestError.INVALID ("[%s] MinPlatform is a release, such as 27.0", group);
            }
            s.needs_libraries = list (file, group, "NeedsLibraries");
            foreach (unowned var soname in s.needs_libraries) {
                if (!Regex.match_simple ("^[A-Za-z0-9_+-][A-Za-z0-9_+.-]{0,80}\\.so(\\.[0-9]+)*$", soname)) {
                    throw new ManifestError.INVALID ("[%s] %s is not a library's name", group, soname);
                }
            }
            s.needs_programs = list (file, group, "NeedsPrograms");
            foreach (unowned var program in s.needs_programs) {
                if (!is_host_program (program)) {
                    throw new ManifestError.INVALID ("[%s] %s is not a program in /usr/bin or /usr/sbin", group,
                                                     program);
                }
            }
            s.required = boolean (file, group, "Required", true);
        }

        private static bool is_host_program (string path) {
            var base_name = Path.get_basename (path);
            return path == "/usr/bin/" + base_name || path == "/usr/sbin/" + base_name;
        }

        /* The host programs `service` cannot do without: those it names, and those its actions run */
        public string[] programs_needed (Service service) {
            var found = new GenericSet<string> (str_hash, str_equal);
            string[] result = {};
            foreach (unowned var program in service.needs_programs) {
                if (found.add (program)) {
                    result += program;
                }
            }
            foreach (unowned var a in actions.data) {
                if (a.command.length > 0 && policy_allowing (service, a.name) != null && found.add (a.command[0])) {
                    result += a.command[0];
                }
            }
            return result;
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

        private static void read_description (KeyFile file, string group, out string raw, out string localized,
                                              HashTable<string, string> translations)
            throws ManifestError, KeyFileError {
            read_text (file, group, "Description", 200, out raw, out localized, translations);
        }

        private static void read_text (KeyFile file, string group, string entry, int most, out string raw,
                                       out string localized, HashTable<string, string> translations)
            throws ManifestError, KeyFileError {
            raw = file.get_string (group, entry).strip ();
            localized = file.get_locale_string (group, entry).strip ();
            foreach (unowned var key in file.get_keys (group)) {
                if (key.has_prefix (entry + "[") && key.has_suffix ("]")) {
                    var from = entry.length + 1;
                    translations[key.substring (from, key.length - from - 1)] = file.get_string (group, key).strip ();
                }
            }
            string[] texts = { raw, localized };
            foreach (unowned var text in translations.get_values ()) {
                texts += text;
            }
            foreach (unowned var text in texts) {
                if (text == "" || text.char_count () > most || has_control (text)) {
                    throw new ManifestError.INVALID ("[%s] %s is one line of up to %d characters", group, entry,
                                                     most);
                }
            }
        }

        private static DeviceSet read_devices (KeyFile file, string group, string name)
            throws ManifestError, KeyFileError {
            check_name (name);
            check_keys (file, group, { "Description", "Hid", "Usb", "Buses" });
            var d = new DeviceSet () { name = name };
            string localized;
            read_description (file, group, out d.description_raw, out localized, d.translations);
            d.hid = list (file, group, "Hid");
            d.usb = list (file, group, "Usb");
            d.buses = list (file, group, "Buses");
            if (d.hid.length + d.usb.length + d.buses.length == 0) {
                throw new ManifestError.INVALID ("[%s] names no devices", group);
            }
            if (d.hid.length + d.usb.length > 2048) {
                throw new ManifestError.INVALID ("[%s] lists too many devices", group);
            }
            // Every ID in full: there is no wildcard, and no bus, vendor or product 0 to stand for one
            foreach (unowned var id in d.hid) {
                check_device_id (group, id, "^([0-9a-f]{4}:)?[0-9a-f]{4}:[0-9a-f]{4}$");
            }
            foreach (unowned var id in d.usb) {
                check_device_id (group, id, "^[0-9a-f]{4}:[0-9a-f]{4}$");
            }
            foreach (unowned var bus in d.buses) {
                check_name (bus);
            }
            return d;
        }

        private static void check_device_id (string group, string id, string pattern) throws ManifestError {
            if (!Regex.match_simple (pattern, id) || "0000" in id.split (":")) {
                throw new ManifestError.INVALID ("[%s] bad device %s: IDs are four lower case hex digits", group, id);
            }
        }

        private static Policy read_policy (KeyFile file, string group, string name)
            throws ManifestError, KeyFileError {
            check_name (name);
            check_keys (file, group, { "Name", "Description", "Auth", "Actions", "Active", "Capabilities",
                                       "Persist" });
            var p = new Policy () { name = name };
            read_description (file, group, out p.description_raw, out p.description, p.translations);
            p.auth = file.get_string (group, "Auth");
            if (!(p.auth in AUTHS)) {
                throw new ManifestError.INVALID ("[%s] unknown Auth %s", group, p.auth);
            }
            p.active_only = boolean (file, group, "Active", false);
            if (file.has_key (group, "Name")) {
                read_text (file, group, "Name", 60, out p.title_raw, out p.title, p.title_translations);
            }
            p.capabilities = list (file, group, "Capabilities");
            foreach (unowned var cap in p.capabilities) {
                if (!(cap in CAPABILITIES)) {
                    throw new ManifestError.INVALID ("[%s] capability %s is not allowed", group, cap);
                }
            }
            p.persist = boolean (file, group, "Persist", false);
            p.actions = list (file, group, "Actions");
            return p;
        }

        /* {store}, {caller.home}, or a plain path that neither is nor holds one of `never` */
        private static bool listable (string path, string[] never) {
            if (path == "{store}" || path == "{caller.home}" || path == "{app.extra}") {
                return true;
            }
            var plain = path.has_prefix ("/") && !path.contains ("..") && !path.contains ("{") && !path.contains (" ")
                && !path.contains (":") && !has_control (path) && path != "/";
            foreach (unowned var other in never) {
                plain = plain && path != other && !path.has_prefix (other + "/") && !other.has_prefix (path + "/");
            }
            return plain;
        }

        private static Action read_action (KeyFile file, string group, string name, string app_id)
            throws ManifestError, KeyFileError {
            check_name (name);
            check_keys (file, group, { "Command", "Helper", "Arguments", "Capabilities", "Write", "Read", "Then", "As",
                                       "HostMounts", "RootUser", "OnLaunch",
                                       "When", "Stops", "Starts", "Extensions", "Mount", "Owner", "Sysext", "Owns" });
            var a = new Action () { name = name };
            a.command = list (file, group, "Command");
            a.helper = optional (file, group, "Helper");
            a.arguments = list (file, group, "Arguments");
            a.capabilities = list (file, group, "Capabilities");
            a.write = list (file, group, "Write");
            a.read = list (file, group, "Read");
            a.then = list (file, group, "Then");
            var as = optional (file, group, "As", "root");
            if (as != "root" && as != "caller") {
                throw new ManifestError.INVALID ("[%s] As is root or caller", group);
            }
            a.as_caller = as == "caller";
            a.host_mounts = boolean (file, group, "HostMounts", false);
            a.root_user = boolean (file, group, "RootUser", false);
            a.on_launch = boolean (file, group, "OnLaunch", false);
            if (a.root_user && (a.as_caller || a.host_mounts || a.mount != "")) {
                throw new ManifestError.INVALID ("[%s] RootUser is for the app's own program, not as the caller or with mounts", group);
            }
            a.when = optional (file, group, "When", "now");
            if (!(a.when in WHENS)) {
                throw new ManifestError.INVALID ("[%s] When is now, boot, install or uninstall", group);
            }
            read_steps (file, group, app_id, a);
            read_system_grants (file, group, a);
            var steps = a.stops.length + a.starts.length + a.extensions.length > 0;
            if (a.command.length > 0 && a.helper != "") {
                throw new ManifestError.INVALID ("[%s] has a Command or a Helper", group);
            }
            if (!a.runs_program () && !steps && a.mount == "") {
                throw new ManifestError.INVALID ("[%s] has a Command or a Helper", group);
            }
            if (a.then.length > 0 && (!a.runs_program () || a.as_caller)) {
                throw new ManifestError.INVALID ("[%s] Then follows a program run as root", group);
            }
            foreach (unowned var command in a.then) {
                check_name (command);
            }
            if (a.mount != "" && (a.runs_program () || steps || a.capabilities.length > 0 || a.write.length > 0
                                  || a.read.length > 0 || a.sysext != "" || a.owns != "")) {
                throw new ManifestError.INVALID ("[%s] a Mount action does nothing else", group);
            }
            if (a.helper != "") {
                check_program (a.helper);
            } else if (a.command.length > 0) {
                var program = a.command[0];
                var base_name = Path.get_basename (program);
                // A placeholder would leave the choice of program to whoever calls
                if (program.contains ("{")
                    || !(program.has_prefix ("/usr/bin/") || program.has_prefix ("/usr/sbin/"))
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
                // A host command has no code to hold a path the caller chose to a folder
                if (a.helper == "" && Regex.match_simple ("^\\{path:[a-z][a-z0-9-]*\\}$", argument)) {
                    throw new ManifestError.INVALID ("[%s] a Command's {path:} goes under {caller.home}/ or {store}/",
                                                     group);
                }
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
                if (path == "{app.extra}" || !listable (path, NEVER_WRITE)) {
                    throw new ManifestError.INVALID ("[%s] cannot list %s as writable", group, path);
                }
            }
            foreach (unowned var path in a.read) {
                if (!listable (path, NEVER_READ)) {
                    throw new ManifestError.INVALID ("[%s] cannot list %s as readable", group, path);
                }
            }
            return a;
        }

        /* Sysext= and Owns=: what a program of the app may leave on the computer beyond its own folder */
        private static void read_system_grants (KeyFile file, string group, Action a) throws ManifestError, KeyFileError {
            a.sysext = optional (file, group, "Sysext");
            a.owns = optional (file, group, "Owns");
            if (a.sysext != "") {
                if (!Regex.match_simple ("^[a-z][a-z0-9_]{0,39}$", a.sysext)) {
                    throw new ManifestError.INVALID ("[%s] Sysext is the name of a system extension, such as example_tool", group);
                }
                if (a.as_caller || !a.runs_program () || a.when == "boot") {
                    throw new ManifestError.INVALID ("[%s] Sysext follows a program run as root, now, at install or at uninstall", group);
                }
            }
            if (a.owns != "") {
                if (!Regex.match_simple ("^/var/lib/[a-z][a-z0-9_.-]{0,63}$", a.owns)) {
                    throw new ManifestError.INVALID ("[%s] Owns is a folder directly under /var/lib/, not %s", group, a.owns);
                }
                // Nothing of the computer's own (oculus*, flatpak, systemd*, ...) and no name that could be mistaken for one
                foreach (unowned var never in NEVER_WRITABLE) {
                    if (a.owns == never || a.owns.has_prefix (never + "/") || a.owns.has_prefix (never + "-")) {
                        throw new ManifestError.INVALID ("[%s] %s is not a folder an app may own", group, a.owns);
                    }
                }
                if (a.as_caller || !a.runs_program ()) {
                    throw new ManifestError.INVALID ("[%s] Owns follows a program run as root", group);
                }
            }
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
            if (optional (file, group, "When", "now") == "install" && (a.as_caller || a.mount != "" || a.extensions.length > 0)) {
                throw new ManifestError.INVALID ("[%s] an action at install is the app's own, as root", group);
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
