/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

/* Runs an app's action in a transient unit that holds only what the action listed */
namespace AppServices {
    namespace Runner {
        /* {store}: root's folder for one app and one person, outside every home */
        private string store (Paths paths, string app_id, uint uid) throws Error {
            var path = Path.build_filename (paths.store, app_id, uid.to_string ());
            if (DirUtils.create_with_parents (path, 0700) != 0) {
                throw new IOError.FAILED ("Could not create %s", path);
            }
            return path;
        }

        public CallerContext caller (Paths paths, string app_id, uint uid) throws Error {
            unowned var entry = Posix.getpwuid ((Posix.uid_t) uid);
            if (entry == null) {
                throw new IOError.NOT_FOUND ("No account %u", uid);
            }
            return new CallerContext () {
                uid = uid, user = entry.pw_name, home = entry.pw_dir, store = store (paths, app_id, uid)
            };
        }

        private string real (string path, CallerContext caller) throws Error {
            var result = path == "{store}" ? caller.store : (path == "{caller.home}" ? caller.home : path);
            // systemd would read these as more than one path
            if (result.contains (":") || result.contains (" ")) {
                throw new IOError.FAILED ("%s cannot be given to an action", result);
            }
            return result;
        }

        /* The account the app's actions run as, which the person's folder in the store then belongs to */
        private string own_store (Paths paths, string app_id, CallerContext caller) throws Error {
            var name = action_account (app_id);
            unowned var entry = Posix.getpwnam (name);
            if (entry == null) {
                throw new IOError.NOT_FOUND ("No account %s", name);
            }
            if (Posix.chown (caller.store, entry.pw_uid, entry.pw_gid) != 0) {
                throw new IOError.FAILED ("Could not give %s to %s", caller.store, name);
            }
            return name;
        }

        /* The command line of the transient unit for one action */
        public string[] command (Paths paths, Manifest manifest, Action action, CallerContext caller,
                                 HashTable<string, string> values) throws Error {
            string[] argv = { "systemd-run", "--quiet", "--wait", "--collect", "--service-type=oneshot",
                              "--expand-environment=no" };
            argv += "--setenv=OCULUS_CALLER_UID=%u".printf (caller.uid);
            argv += "--setenv=OCULUS_CALLER_USER=" + caller.user;
            argv += "--setenv=OCULUS_CALLER_HOME=" + caller.home;
            argv += "--setenv=OCULUS_STORE=" + caller.store;
            if (action.as_caller) {
                argv += "--property=User=%u".printf (caller.uid);
            } else {
                argv += "--property=User=" + own_store (paths, manifest.app_id, caller);
            }
            foreach (unowned var line in hardening (action.capabilities, action.host_mounts)) {
                argv += "--property=" + line;
            }
            // Nothing else may be had run with more than this unit holds (data/oculus-action.cil)
            argv += "--property=SELinuxContext=system_u:system_r:oculus_action_t:s0";
            // A root of its own gives the unit its own mounts, which nothing outside would see
            if (!action.host_mounts) {
                string[] read = { Path.get_dirname (paths.current (manifest.app_id)) };
                string[] write = {};
                foreach (unowned var path in action.read) {
                    read += real (path, caller);
                }
                foreach (unowned var path in action.write) {
                    write += real (path, caller);
                }
                foreach (unowned var line in empty_root (read, write)) {
                    argv += "--property=" + line;
                }
            }
            argv += "--";
            if (action.is_helper ()) {
                argv += Path.build_filename (paths.current (manifest.app_id), action.helper);
                foreach (var argument in Parameters.fill (action.arguments, caller, values)) {
                    argv += argument;
                }
            } else {
                foreach (var argument in Parameters.fill (action.command, caller, values)) {
                    argv += argument;
                }
            }
            return argv;
        }

        /* A boot action is written down now and run before anyone's home is in use */
        public void queue (Paths paths, string app_id, string action, uint uid, HashTable<string, string> values)
            throws Error {
            var builder = new Json.Builder ();
            builder.begin_object ();
            builder.set_member_name ("app").add_string_value (app_id);
            builder.set_member_name ("action").add_string_value (action);
            builder.set_member_name ("uid").add_int_value (uid);
            builder.set_member_name ("parameters").begin_object ();
            values.foreach ((key, value) => builder.set_member_name (key).add_string_value (value));
            builder.end_object ().end_object ();
            DirUtils.create_with_parents (paths.boot_queue (), 0700);
            var path = Path.build_filename (paths.boot_queue (), "%s,%u,%s".printf (app_id, uid, action));
            FileUtils.set_contents_full (path, Json.to_string (builder.get_root (), false), -1,
                                         FileSetContentsFlags.CONSISTENT | FileSetContentsFlags.DURABLE, 0600);
        }

        public bool cancel (Paths paths, string app_id, string action, uint uid) {
            var path = Path.build_filename (paths.boot_queue (), "%s,%u,%s".printf (app_id, uid, action));
            return FileUtils.unlink (path) == 0;
        }

        public string[] queued (Paths paths) {
            string[] names = {};
            try {
                var dir = Dir.open (paths.boot_queue ());
                string? name;
                while ((name = dir.read_name ()) != null) {
                    names += name;
                }
            } catch (FileError e) {
                // Nothing is waiting
            }
            return names;
        }

        public void forget_queued (Paths paths, string app_id) {
            foreach (unowned var name in queued (paths)) {
                if (name.has_prefix (app_id + ",")) {
                    FileUtils.unlink (Path.build_filename (paths.boot_queue (), name));
                }
            }
        }

        /* Runs the unit and returns what it printed. It writes to a file of ours: systemd refuses a pipe handed to it
         * by a service (systemd-run --pipe). */
        public async int execute (string[] command, out string output) throws Error {
            const string DIRECTORY = "/run/oculus-app-services";
            if (DirUtils.create_with_parents (DIRECTORY, 0700) != 0) {
                throw new IOError.FAILED ("Could not create %s", DIRECTORY);
            }
            var path = Path.build_filename (DIRECTORY, "out-" + Uuid.string_random ());
            string[] argv = { command[0], "--property=StandardOutput=truncate:" + path,
                              "--property=StandardError=inherit" };
            foreach (unowned var argument in command[1:command.length]) {
                argv += argument;
            }
            try {
                string said;
                var status = yield AppServices.run (argv, out said);
                string printed = "";
                if (FileUtils.test (path, FileTest.EXISTS)) {
                    FileUtils.get_contents (path, out printed);
                }
                output = (printed + said).make_valid ();
                return status;
            } finally {
                FileUtils.unlink (path);
            }
        }

        /* At boot. An entry goes only once its action has succeeded, so a power cut runs it again: boot actions must
         * cope with being repeated. */
        public async void run_queued (Paths paths, Manager manager) {
            foreach (unowned var name in queued (paths)) {
                var path = Path.build_filename (paths.boot_queue (), name);
                try {
                    string text;
                    FileUtils.get_contents (path, out text);
                    var entry = Json.from_string (text).get_object ();
                    var app_id = entry.get_string_member ("app");
                    var manifest = manager.manifest (app_id);
                    var action = manifest != null ? manifest.action (entry.get_string_member ("action")) : null;
                    if (action == null || action.when != "boot"
                        || manager.approvals.missing_machine (app_id, Access.of (manifest)).length > 0) {
                        FileUtils.unlink (path);
                        continue;
                    }
                    var values = new HashTable<string, string> (str_hash, str_equal);
                    entry.get_object_member ("parameters").foreach_member ((object, key, node) => {
                        values[key] = node.get_string ();
                    });
                    var context = caller (paths, app_id, (uint) entry.get_int_member ("uid"));
                    string output;
                    var status = yield execute (command (paths, manifest, action, context, values), out output);
                    if (status == 0) {
                        FileUtils.unlink (path);
                    } else {
                        warning ("%s %s failed (%d): %s", app_id, action.name, status, output.strip ());
                    }
                } catch (Error e) {
                    warning ("%s: %s", name, e.message);
                }
            }
        }

        /* An uninstall action, once for each person who has something in the app's store. A root action of an app
         * whose services run as their own account has nobody's store to go by, and runs once for the computer */
        public async void run_for_everyone (Paths paths, Manifest manifest, Action action) {
            var ran = false;
            try {
                var dir = Dir.open (Path.build_filename (paths.store, manifest.app_id));
                string? name;
                while ((name = dir.read_name ()) != null) {
                    uint uid;
                    if (!uint.try_parse (name, out uid) || Posix.getpwuid ((Posix.uid_t) uid) == null) {
                        continue;
                    }
                    ran = true;
                    yield run_once (paths, manifest, action, uid);
                }
            } catch (Error e) {
                debug ("%s", e.message);
            }
            if (!ran && !action.as_caller) {
                yield run_once (paths, manifest, action, 0);
            }
        }

        private async void run_once (Paths paths, Manifest manifest, Action action, uint uid) {
            try {
                var context = caller (paths, manifest.app_id, uid);
                string output;
                var status = yield Steps.run (paths, manifest, action, context,
                                              new HashTable<string, string> (str_hash, str_equal), null, out output);
                if (status != 0) {
                    warning ("%s %s failed: %s", manifest.app_id, action.name, output.strip ());
                }
            } catch (Error e) {
                warning ("%s %s: %s", manifest.app_id, action.name, e.message);
            }
        }
    }
}
