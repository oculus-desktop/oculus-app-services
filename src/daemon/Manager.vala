/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

/* Makes the host match the installed apps: verified copies, generated files, and nothing left of removed apps. */
namespace AppServices {
    public class Manager : Object {
        public Paths paths { get; construct; }
        public Layout layout { get; construct; }
        public Approvals approvals { get; construct; }
        private bool busy = false;
        private bool again = false;

        public Manager (Paths paths, Layout layout) {
            Object (paths: paths, layout: layout, approvals: new Approvals (layout.approvals));
        }

        private FileMonitor? monitor;
        private uint pending_change = 0;

        /* Flatpak touches .changed after every install, update and removal, often several times in a row */
        public void watch () {
            try {
                monitor = File.new_for_path (Path.build_filename (paths.flatpak, ".changed")).monitor_file (
                    FileMonitorFlags.NONE);
                monitor.changed.connect (() => {
                    if (pending_change != 0) {
                        Source.remove (pending_change);
                    }
                    pending_change = Timeout.add_once (1000, () => {
                        pending_change = 0;
                        reconcile.begin ();
                    });
                });
            } catch (Error e) {
                critical ("Cannot watch for app changes: %s", e.message);
            }
        }

        /* The system installation's apps that ship services: app ID -> (files folder, commit) */
        private HashTable<string, string> installed () {
            var found = new HashTable<string, string> (str_hash, str_equal);
            var root = Path.build_filename (paths.flatpak, "app");
            try {
                var dir = Dir.open (root);
                string? id;
                while ((id = dir.read_name ()) != null) {
                    var active = Path.build_filename (root, id, "current", "active");
                    if (FileUtils.test (Path.build_filename (active, "files", "share", "oculus-service", "policy.ini"),
                                        FileTest.IS_REGULAR)) {
                        if (paths.from_trusted_remote (active)) {
                            found[id] = active;
                        } else {
                            warning ("%s: not from the Oculus remote, so its services are not installed", id);
                        }
                    }
                }
            } catch (FileError e) {
                debug ("%s", e.message);
            }
            return found;
        }

        private static string commit_of (string active) {
            // current/active is a link named after the deployed commit
            try {
                return Path.get_basename (FileUtils.read_link (active));
            } catch (FileError e) {
                return "unknown";
            }
        }

        public async void reconcile () {
            if (busy) {
                again = true;
                return;
            }
            busy = true;
            do {
                again = false;
                var apps = installed ();
                foreach (unowned var id in apps.get_keys ()) {
                    try {
                        yield activate (id, apps[id]);
                    } catch (Error e) {
                        warning ("%s: its services are not started: %s", id, e.message);
                        try {
                            yield deactivate (id);
                        } catch (Error removal) {
                            warning ("%s: %s", id, removal.message);
                        }
                    }
                }
                try {
                    var dir = Dir.open (paths.apps ());
                    string? id;
                    string[] gone = {};
                    while ((id = dir.read_name ()) != null) {
                        if (apps[id] == null) {
                            gone += id;
                        }
                    }
                    foreach (unowned var removed in gone) {
                        yield uninstalled (removed);
                    }
                    if (gone.length > 0) {
                        units_changed ();
                    }
                } catch (Error e) {
                    debug ("%s", e.message);
                }
                try {
                    yield remove_accounts ();
                } catch (Error e) {
                    warning ("%s", e.message);
                }
            } while (again);
            busy = false;
        }

        private Manifest? read_manifest (string app_id, string path) {
            try {
                if (FileUtils.test (path, FileTest.EXISTS)) {
                    string text;
                    FileUtils.get_contents (path, out text);
                    return Manifest.parse (app_id, text);
                }
            } catch (Error e) {
                warning ("%s: %s", path, e.message);
            }
            return null;
        }

        private string installed_policy (string app_id) {
            return Path.build_filename (paths.current (app_id), "share", "oculus-service", "policy.ini");
        }

        /* The manifest of the version that is running: what its services may do */
        public Manifest? manifest (string app_id) {
            return read_manifest (app_id, installed_policy (app_id));
        }

        /* As `manifest`, waiting for a version Flatpak just installed to be set up: an app started in that moment would
         * otherwise be told it may do nothing it was allowed. Null if that does not happen in `seconds`. */
        public async Manifest? settled_manifest (string app_id, uint seconds = 30) {
            var declared = Path.build_filename (paths.flatpak, "app", app_id, "current", "active", "files", "share",
                                                "oculus-service", "policy.ini");
            var found = manifest (app_id);
            for (uint tries = seconds * 10; found == null && tries > 0 && FileUtils.test (declared, FileTest.EXISTS);
                 tries--) {
                Timeout.add (100, settled_manifest.callback);
                yield;
                found = manifest (app_id);
            }
            return found;
        }

        /* What a person is asked to approve: a version held back, else the one that is installed */
        public Manifest? offered (string app_id) {
            return read_manifest (app_id, paths.pending (app_id)) ?? manifest (app_id);
        }

        /* Takes off the record what the version Flatpak has now no longer asks for, once for each deploy. The deploy
         * gate and approvals call this first, so neither answers from a record `reconcile` has not reached yet. Never
         * twice for one deploy: an approval given since for a newer version has to stay. */
        public void settle (string app_id) throws Error {
            var marker = Path.build_filename (paths.state, "settled", app_id);
            var active = Path.build_filename (paths.flatpak, "app", app_id, "current", "active");
            var settled = "";
            if (FileUtils.test (marker, FileTest.EXISTS)) {
                FileUtils.get_contents (marker, out settled);
            }
            if (!FileUtils.test (active, FileTest.IS_DIR)) {
                // Removed: installing it again asks again
                if (settled != "") {
                    approvals.forget (app_id);
                    FileUtils.unlink (paths.pending (app_id));
                    FileUtils.unlink (marker);
                }
                return;
            }
            var commit = commit_of (active);
            if (commit == settled) {
                return;
            }
            var policy = Path.build_filename (active, "files", "share", "oculus-service", "policy.ini");
            var access = new Access ();
            if (FileUtils.test (policy, FileTest.IS_REGULAR) && !FileUtils.test (policy, FileTest.IS_SYMLINK)) {
                try {
                    string text;
                    FileUtils.get_contents (policy, out text);
                    access = Access.of (Manifest.parse (app_id, text));
                } catch (Error e) {
                    warning ("%s: %s", app_id, e.message);
                }
            }
            approvals.narrow (app_id, access);
            DirUtils.create_with_parents (Path.get_dirname (marker), 0755);
            FileUtils.set_contents (marker, commit);
        }

        /* The running apps that declare a feature */
        public string[] with_features () {
            string[] result = {};
            try {
                var dir = Dir.open (paths.apps ());
                string? id;
                while ((id = dir.read_name ()) != null) {
                    var found = manifest (id);
                    if (found != null && found.features ().length > 0) {
                        result += id;
                    }
                }
            } catch (FileError e) {
                debug ("%s", e.message);
            }
            return result;
        }

        /* Brings the marks of who may run the installed version up to date */
        public void stamp (string app_id) throws Error {
            var running = manifest (app_id);
            if (running != null) {
                approvals.activate (app_id, Access.of (running));
            }
        }

        private async void activate (string app_id, string active) throws Error {
            var base_dir = Path.build_filename (paths.apps (), app_id);
            var copy = Path.build_filename (base_dir, commit_of (active));
            var manifest = yield Bundle.install (paths, app_id, Path.build_filename (active, "files"), copy);
            var access = Access.of (manifest);
            var refused = paths.unoffered (manifest);
            if (refused.length > 0) {
                throw new BundleError.UNTRUSTED ("This computer doesn't offer %s", string.joinv (", ", refused));
            }

            // The gate keeps an unapproved version from being deployed; this is the second check
            var missing = approvals.missing_machine (app_id, access);
            if (missing.length > 0) {
                // Kept where Software and `Review` find it
                string policy;
                FileUtils.get_contents (Path.build_filename (copy, "share", "oculus-service", "policy.ini"), out policy);
                DirUtils.create_with_parents (Path.get_dirname (paths.pending (app_id)), 0755);
                FileUtils.set_contents (paths.pending (app_id), policy);
                throw new BundleError.UNTRUSTED ("Not approved for this computer: %s", string.joinv (", ", missing));
            }
            // While a newer version waits to be installed, the record may already hold what it was approved for
            var held = FileUtils.test (paths.pending (app_id), FileTest.EXISTS);
            if (held) {
                string waiting, running;
                FileUtils.get_contents (paths.pending (app_id), out waiting);
                FileUtils.get_contents (Path.build_filename (copy, "share", "oculus-service", "policy.ini"),
                                        out running);
                held = waiting != running;
            }
            settle (app_id);
            if (!held) {
                FileUtils.unlink (paths.pending (app_id));
            }

            var link = paths.current (app_id);
            var appeared = !FileUtils.test (link, FileTest.EXISTS);
            FileUtils.unlink (link);
            if (FileUtils.symlink (copy, link) != 0) {
                throw new IOError.FAILED ("Could not link %s", link);
            }
            approvals.activate (app_id, access);
            var generator = new Generator (manifest, layout, Path.build_filename (link));
            generator.overrides = paths.saved_schedules (app_id);
            generator.generate ();
            yield replace_files (app_id, generator.output);
            record_accounts (app_id, generator.output);

            foreach (unowned var s in manifest.services.data) {
                if (!s.system || !s.available) {
                    continue;
                }
                var name = generator.unit_name (s);
                string output;
                if (s.has_activation ("persistent")) {
                    yield run ({ "systemctl", "enable", "--now", name + ".service" }, out output);
                    yield run ({ "systemctl", "try-restart", name + ".service" }, out output);
                }
                if (s.has_activation ("socket")) {
                    yield run ({ "systemctl", "enable", "--now", name + ".socket" }, out output);
                }
                foreach (unowned var t in timings (manifest, generator.overrides, true)) {
                    if (t.service != s.name) {
                        continue;
                    }
                    var timer = "%s_%s.timer".printf (name, t.schedule);
                    if (t.enabled) {
                        yield run ({ "systemctl", "enable", timer }, out output);
                        yield run ({ "systemctl", "restart", timer }, out output);
                    } else {
                        yield run ({ "systemctl", "disable", "--now", timer }, out output);
                    }
                }
            }
            foreach (unowned var action in manifest.actions.data) {
                if (action.when == "install") {
                    yield Runner.run_at_install (paths, manifest, action);
                }
            }
            // Old copies go once nothing points at them
            var dir = Dir.open (base_dir);
            string? entry;
            string[] stale = {};
            while ((entry = dir.read_name ()) != null) {
                if (entry != "current" && entry != Path.get_basename (copy)) {
                    stale += entry;
                }
            }
            foreach (unowned var name in stale) {
                remove_tree (File.new_for_path (Path.build_filename (base_dir, name)));
            }
            // What was allowed before the app was there takes effect now, even with no unit of its own
            if (appeared && manifest.features ().length > 0) {
                units_changed ();
            }
        }

        /* What was made for an app, kept while it is installed, so that one whose services can't be started for now
         * keeps its accounts and their files */
        private string accounts_path (string app_id) {
            return Path.build_filename (paths.state, "accounts", app_id);
        }

        private void record_accounts (string app_id, HashTable<string, string> files) throws Error {
            var names = new GenericSet<string> (str_hash, str_equal);
            foreach (unowned var path in files.get_keys ()) {
                if (path.has_prefix (layout.sysusers + "/")) {
                    Accounts.declared (files[path], names);
                }
            }
            var text = new StringBuilder ();
            names.foreach ((name) => text.append_printf ("u %s\n", name));
            DirUtils.create_with_parents (Path.get_dirname (accounts_path (app_id)), 0755);
            FileUtils.set_contents (accounts_path (app_id), text.str);
        }

        /* Removes the accounts and groups no installed app has any more. What they own is kept, and given to root, so
         * that an account made later with the same number gets none of it. */
        private async void remove_accounts () throws Error {
            var keep = new GenericSet<string> (str_hash, str_equal);
            foreach (unowned var folder in new string[] { layout.sysusers, Path.get_dirname (accounts_path ("x")) }) {
                if (!FileUtils.test (folder, FileTest.IS_DIR)) {
                    continue;
                }
                var dir = Dir.open (folder);
                string? name;
                while ((name = dir.read_name ()) != null) {
                    string text;
                    FileUtils.get_contents (Path.build_filename (folder, name), out text);
                    Accounts.declared (text, keep);
                }
            }
            string[] trees = {};
            foreach (unowned var tree in new string[] { paths.store, paths.state }) {
                if (FileUtils.test (tree, FileTest.IS_DIR)) {
                    trees += tree;
                }
            }
            string output;
            var users = Accounts.orphaned ("/etc/passwd", keep);
            foreach (unowned var name in users.get_keys ()) {
                yield run ({ "pkill", "-KILL", "-U", users[name] }, out output);
                yield give_back (trees, "-uid", users[name]);
                if ((yield run ({ "userdel", name }, out output)) != 0) {
                    warning ("Could not remove %s: %s", name, output.strip ());
                }
            }
            var groups = Accounts.orphaned ("/etc/group", keep);
            foreach (unowned var name in groups.get_keys ()) {
                yield give_back (trees, "-gid", groups[name]);
                if ((yield run ({ "groupdel", name }, out output)) != 0) {
                    warning ("Could not remove %s: %s", name, output.strip ());
                }
            }
        }

        private async void give_back (string[] trees, string test, string id) throws Error {
            if (trees.length == 0) {
                return;
            }
            string[] argv = { "find" };
            foreach (unowned var tree in trees) {
                argv += tree;
            }
            // -xdev keeps out of subvolumes: a snapshot is read only, and owned by the person anyway
            foreach (unowned var argument in new string[] { "-xdev", test, id, "-exec", "chown", "-h", "root:root",
                                                            "{}", "+" }) {
                argv += argument;
            }
            string output;
            if ((yield run (argv, out output)) != 0) {
                warning ("%s", output.strip ());
            }
        }

        private string record_path (string app_id) {
            return Path.build_filename (paths.state, "generated", app_id);
        }

        /* Writes the app's generated files and removes the ones it no longer has */
        private async void replace_files (string app_id, HashTable<string, string> files) throws Error {
            var old = new GenericSet<string> (str_hash, str_equal);
            if (FileUtils.test (record_path (app_id), FileTest.EXISTS)) {
                string text;
                FileUtils.get_contents (record_path (app_id), out text);
                foreach (unowned var line in text.split ("\n")) {
                    if (line != "") {
                        old.add (line);
                    }
                }
            }
            var record = new StringBuilder ();
            var changed = false;
            // Device rules that are changing, and the groups they gave nodes to
            var rules_changed = false;
            var groups = new GenericSet<string> (str_hash, str_equal);
            foreach (unowned var path in files.get_keys ()) {
                record.append (path).append_c ('\n');
                old.remove (path);
                string? present = null;
                if (FileUtils.test (path, FileTest.EXISTS)) {
                    FileUtils.get_contents (path, out present);
                }
                if (present != files[path]) {
                    if (path.has_prefix (layout.udev_rules + "/")) {
                        rules_changed = true;
                        if (present != null) {
                            rule_groups (present, groups);
                        }
                    }
                    DirUtils.create_with_parents (Path.get_dirname (path), 0755);
                    FileUtils.set_contents_full (path, files[path], -1, FileSetContentsFlags.CONSISTENT, 0644);
                    changed = true;
                }
            }
            string[] dropped = {};
            old.foreach ((path) => dropped += path);
            foreach (unowned var path in dropped) {
                string output;
                var name = Path.get_basename (path);
                if (name.has_suffix (".service") && !name.contains ("@") || name.has_suffix (".timer")
                    || name.has_suffix (".socket")) {
                    yield run ({ "systemctl", "disable", "--now", name }, out output);
                }
                if (path.has_prefix (layout.udev_rules + "/") && FileUtils.test (path, FileTest.EXISTS)) {
                    string text;
                    FileUtils.get_contents (path, out text);
                    rule_groups (text, groups);
                    rules_changed = true;
                }
                FileUtils.unlink (path);
                changed = true;
            }
            DirUtils.create_with_parents (Path.get_dirname (record_path (app_id)), 0755);
            FileUtils.set_contents (record_path (app_id), record.str);
            if (changed) {
                yield reload ();
            }
            if (rules_changed) {
                yield apply_devices (files, groups);
            }
        }

        private static void rule_groups (string rules, GenericSet<string> groups) {
            foreach (unowned var line in rules.split ("\n")) {
                var at = line.index_of ("g:oas-dev-");
                if (at >= 0) {
                    groups.add (line.substring (at + 2, 28));
                }
            }
        }

        /* Takes back what the old rules gave, then has udev give what the new ones do. udev never removes an ACL
         * entry itself. */
        private async void apply_devices (HashTable<string, string> files, GenericSet<string> groups) throws Error {
            string output;
            var nodes = new GenericArray<string> ();
            device_nodes (nodes);
            string[] remove = {};
            groups.foreach ((group) => remove += group);
            foreach (unowned var group in remove) {
                foreach (unowned var node in nodes.data) {
                    yield run ({ "setfacl", "-x", "g:" + group, node }, out output);
                }
            }
            foreach (unowned var path in files.get_keys ()) {
                if (path.has_prefix (layout.modules_load + "/")) {
                    foreach (unowned var module in files[path].split ("\n")) {
                        if (module != "") {
                            yield run ({ "modprobe", module }, out output);
                        }
                    }
                }
            }
            yield must_run ({ "udevadm", "control", "--reload" });
            yield must_run ({ "udevadm", "trigger", "--action=change", "--subsystem-match=hidraw",
                              "--subsystem-match=usb", "--subsystem-match=i2c-dev",
                              "--subsystem-match=misc" });
            // The services started next open these
            yield run ({ "udevadm", "settle", "--timeout=30" }, out output);
        }

        /* The nodes a device rule can have opened to a service's group, below `dev` */
        public static void device_nodes (GenericArray<string> nodes, string dev = "/dev") {
            try {
                var dir = Dir.open (dev);
                string? name;
                while ((name = dir.read_name ()) != null) {
                    if (name.has_prefix ("hidraw") || name.has_prefix ("i2c-") || name == "uinput") {
                        nodes.add (Path.build_filename (dev, name));
                    } else if (name == "bus") {
                        usb_nodes (Path.build_filename (dev, "bus", "usb"), nodes);
                    }
                }
            } catch (FileError e) {
                debug ("%s", e.message);
            }
        }

        /* A directory for each USB bus, and a node in it for each device */
        private static void usb_nodes (string directory, GenericArray<string> nodes) {
            try {
                var buses = Dir.open (directory);
                string? bus;
                while ((bus = buses.read_name ()) != null) {
                    var path = Path.build_filename (directory, bus);
                    var devices = Dir.open (path);
                    string? device;
                    while ((device = devices.read_name ()) != null) {
                        nodes.add (Path.build_filename (path, device));
                    }
                }
            } catch (FileError e) {
                debug ("%s", e.message);
            }
        }

        /* Units were written or removed: people's own service managers have to look again */
        public signal void units_changed ();

        private async void reload () throws Error {
            string output;
            yield run ({ "systemd-sysusers" }, out output);
            yield must_run ({ "systemctl", "daemon-reload" });
            // `systemctl reload dbus-broker` can hang; asking the bus is reliable
            yield must_run ({ "busctl", "call", "org.freedesktop.DBus", "/org/freedesktop/DBus",
                              "org.freedesktop.DBus", "ReloadConfig" });
            units_changed ();
        }

        private async void deactivate (string app_id) throws Error {
            yield replace_files (app_id, new HashTable<string, string> (str_hash, str_equal));
        }

        private async void uninstalled (string app_id) throws Error {
            var manifest = manifest (app_id);
            if (manifest != null) {
                foreach (unowned var action in manifest.actions.data) {
                    if (action.when == "uninstall") {
                        yield Runner.run_for_everyone (paths, manifest, action);
                    }
                }
            }
            yield deactivate (app_id);
            string ignored;
            yield run ({ paths.mount_program, "forget-app", app_id }, out ignored);
            // A boot action still waiting is cancelled with the app
            Runner.forget_queued (paths, app_id);
            settle (app_id);
            // Still installed, without services: nothing is waiting for an answer, and its accounts no longer serve
            if (FileUtils.test (Path.build_filename (paths.flatpak, "app", app_id, "current"), FileTest.EXISTS)) {
                FileUtils.unlink (paths.pending (app_id));
            }
            FileUtils.unlink (accounts_path (app_id));
            FileUtils.unlink (paths.schedules (app_id));
            FileUtils.unlink (record_path (app_id));
            FileUtils.unlink (paths.current (app_id));
            remove_tree (File.new_for_path (Path.build_filename (paths.apps (), app_id)));
        }
    }
}
