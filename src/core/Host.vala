/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

/* Where things are, and running host programs */
namespace AppServices {
    public class Paths : Object {
        public string flatpak = "/var/lib/flatpak";
        /* Where processes are described, and the root of the image they are compared with */
        public string proc = "/proc";
        public string root = "/";
        /* Where a handle on a process says which it is */
        public string fdinfo = "/proc/self/fdinfo";
        public string state = "/var/lib/oculus-services";
        public string store = "/var/home/.oculus-store";
        public string key = "/usr/share/oculus/keys/oculus-services.gpg";
        public string os_release = "/etc/os-release";
        /* Units an image package lets apps turn on and off (`Stops=`, `Starts=`) */
        public string units_offered = "/usr/share/oculus-app-services/units.d";
        /* Likewise the host programs a `Command=` may run, the folders a `Write=` may name beyond the app's own, and
         * the bus names a service may talk to */
        public string commands_offered = "/usr/share/oculus-app-services/commands.d";
        public string writable_offered = "/usr/share/oculus-app-services/writable.d";
        public string readable_offered = "/usr/share/oculus-app-services/readable.d";
        public string talk_offered = "/usr/share/oculus-app-services/talk.d";
        public string mount_program = "/usr/libexec/oculus-app-services/app-mount";
        /* Who has signed in with a password and not out again, for their apps' vaults */
        public string unlocked = "/run/oculus-vault";
        // logind's records of sessions and people
        public string logind = "/run/systemd";
        public string[] creds = { "/usr/bin/systemd-creds" };
        public string[] tpm_check = { "/usr/bin/systemd-analyze", "has-tpm2", "--quiet" };
        /* Who owns what only the system can write, and what a process closed to other programs shows of itself */
        public uint trusted_uid = 0;
        public uint private_uid = 0;

        /* Every /usr this process has seen, held open. A program started before system extensions were merged again runs
         * from one that is no longer in the tree, and while it is held its device number can't go to another filesystem. */
        private int[] held_usr = {};

        public void remember_usr () {
            Posix.Stat present, held;
            var usr = Path.build_filename (root, "usr");
            if (Posix.stat (usr, out present) != 0) {
                return;
            }
            foreach (var fd in held_usr) {
                if (Posix.fstat (fd, out held) == 0 && held.st_dev == present.st_dev) {
                    return;
                }
            }
            var opened = Posix.open (usr, Posix.O_RDONLY | Posix.O_CLOEXEC);
            if (opened >= 0) {
                held_usr += opened;
            }
        }

        /* Where the file at `running` was, when it is the very file at `exe` of a /usr held: the kernel names a file of a
         * replaced /usr from that /usr, as /libexec/tool */
        public string? earlier_program (string exe, string running) {
            Posix.Stat file, held;
            if (Posix.stat (running, out file) != 0) {
                return null;
            }
            foreach (var fd in held_usr) {
                if (Posix.stat (Path.build_filename ("/proc/self/fd/%d".printf (fd), exe), out held) == 0
                    && held.st_dev == file.st_dev && held.st_ino == file.st_ino) {
                    return Path.build_filename ("/usr", exe);
                }
            }
            return null;
        }

        /* Whether the system extension `name` is merged from `image` as it is now: merging it again would leave every
         * program that is running on a /usr that is gone */
        public bool extension_merged (string name, string image) {
            var merged = Path.build_filename (root, "usr/lib/extension-release.d", "extension-release." + name);
            if (!FileUtils.test (merged, FileTest.EXISTS)) {
                return false;
            }
            try {
                string recorded;
                FileUtils.get_contents (extension_record (name), out recorded);
                return recorded == checksum (image);
            } catch (FileError e) {
                return false;
            }
        }

        /* Notes what was merged; a null `image` for one that was taken away */
        public void record_extension (string name, string? image) throws FileError {
            if (image == null) {
                FileUtils.unlink (extension_record (name));
                return;
            }
            DirUtils.create_with_parents (Path.get_dirname (extension_record (name)), 0755);
            FileUtils.set_contents (extension_record (name), checksum (image));
        }

        private string extension_record (string name) {
            return Path.build_filename (state, "sysext-merged", name);
        }

        private static string checksum (string path) throws FileError {
            var file = new MappedFile (path, false);
            return Checksum.compute_for_bytes (ChecksumType.SHA256, file.get_bytes ());
        }

        /* The one source whose apps may install services: Oculus's own remote. Its name and its address are both
         * required, since a bundle file makes a remote of its own and may give it any address. */
        public const string TRUSTED_REMOTE = "oculus";
        public const string TRUSTED_URL = "oci+https://flatpakrepo.oculusdesktop.com";

        /* Whether the version deployed in `deploy` came from there */
        public bool from_trusted_remote (string deploy) {
            try {
                uint8[] data;
                FileUtils.get_data (Path.build_filename (deploy, "deploy"), out data);
                var record = new Variant.from_bytes (new VariantType ("(ssasta{sv})"), new Bytes (data), false);
                if (record.get_child_value (0).get_string () != TRUSTED_REMOTE) {
                    return false;
                }
                var config = new KeyFile ();
                config.load_from_file (Path.build_filename (flatpak, "repo", "config"), KeyFileFlags.NONE);
                var url = config.get_string ("remote \"%s\"".printf (TRUSTED_REMOTE), "url");
                return url == TRUSTED_URL || url == TRUSTED_URL + "/";
            } catch (Error e) {
                return false;
            }
        }

        public string apps () {
            return Path.build_filename (state, "apps");
        }

        public string current (string app_id) {
            return Path.build_filename (state, "apps", app_id, "current");
        }

        public string pending (string app_id) {
            return Path.build_filename (state, "pending", app_id + ".ini");
        }

        /* What was set for an app's system timers */
        public string schedules (string app_id) {
            return Path.build_filename (state, "schedules", app_id + ".ini");
        }

        public KeyFile saved_schedules (string app_id) {
            var file = new KeyFile ();
            try {
                file.load_from_file (schedules (app_id), KeyFileFlags.NONE);
            } catch (Error e) {
                // Nothing changed yet
            }
            return file;
        }

        /* Whether an image package offered `unit` to `app_id`: a [unit] group in units.d, naming the app or anyone */
        public bool unit_offered (string unit, string app_id) {
            return offered (units_offered, unit, app_id);
        }

        /* Whether a file in `directory` has a [entry] group for `app_id` (or for anyone), whose `key` is `value` */
        private static bool offered (string directory, string entry, string app_id, string key = "",
                                     string value = "") {
            try {
                var dir = Dir.open (directory);
                string? name;
                while ((name = dir.read_name ()) != null) {
                    var file = new KeyFile ();
                    file.load_from_file (Path.build_filename (directory, name), KeyFileFlags.NONE);
                    if (file.has_group (entry)
                        && (!file.has_key (entry, "App") || file.get_string (entry, "App") == app_id)
                        && (key == "" || !file.has_key (entry, key) || file.get_string (entry, key) == value)) {
                        return true;
                    }
                }
            } catch (Error e) {
                debug ("%s", e.message);
            }
            return false;
        }

        /* Whether a process's /.flatpak-info is of this app as installed for everyone, which is how an app with
         * services comes: a copy of one person's, from anywhere, can't be taken for it */
        public bool is_app (KeyFile info, string app_id) {
            try {
                return info.get_string ("Application", "name") == app_id
                    && info.get_string ("Instance", "app-path")
                        .has_prefix (Path.build_filename (flatpak, "app", app_id) + "/");
            } catch (Error e) {
                return false;
            }
        }

        /* The command line a `Then=` name stands for, or null where the image doesn't offer it to this app */
        public string[]? host_command (string name, string app_id) {
            try {
                var dir = Dir.open (commands_offered);
                string? entry;
                while ((entry = dir.read_name ()) != null) {
                    var file = new KeyFile ();
                    file.load_from_file (Path.build_filename (commands_offered, entry), KeyFileFlags.NONE);
                    if (file.has_group (name) && file.has_key (name, "Exec") && file.has_key (name, "App")
                        && file.get_string (name, "App") == app_id) {
                        return file.get_string_list (name, "Exec");
                    }
                }
            } catch (Error e) {
                debug ("%s", e.message);
            }
            return null;
        }

        /* What the policy asks for that this computer offers to no one, or not to this app */
        public string[] unoffered (Manifest manifest) {
            string[] result = {};
            var id = manifest.app_id;
            foreach (unowned var a in manifest.actions.data) {
                if (a.command.length > 0 && !offered (commands_offered, a.command[0], id)) {
                    result += "the command %s".printf (a.command[0]);
                }
                foreach (unowned var path in a.write) {
                    if (path != "{store}" && path != "{caller.home}"
                        && !offered (writable_offered, path, id, "When", a.when)) {
                        result += "writing to %s".printf (path);
                    }
                }
                // What may be written may be read
                foreach (unowned var path in a.read) {
                    if (path != "{store}" && path != "{caller.home}" && path != "{app.extra}"
                        && !offered (writable_offered, path, id, "When", a.when)
                        && !offered (readable_offered, path, id)) {
                        result += "reading %s".printf (path);
                    }
                }
                // A folder only this app owns may not be one that the image offers to anyone, or that is anyone's own
                if (a.owns != "" && offered (writable_offered, a.owns, id)) {
                    result += "owning %s, which the image offers".printf (a.owns);
                }
                foreach (unowned var name in a.then) {
                    if (host_command (name, id) == null) {
                        result += "the command %s".printf (name);
                    }
                }
            }
            foreach (unowned var s in manifest.services.data) {
                foreach (unowned var entry in s.paths) {
                    var path = entry.substring (0, entry.length - 3);
                    if (entry.has_suffix (":rw") && !offered (writable_offered, path, id, "When", "now")) {
                        result += "writing to %s".printf (path);
                    }
                }
                foreach (unowned var name in s.talk) {
                    if (!offered (talk_offered, name, id, "Bus", "session")) {
                        result += "talking to %s".printf (name);
                    }
                }
                foreach (unowned var name in s.system_talk) {
                    if (!offered (talk_offered, name, id, "Bus", "system")) {
                        result += "talking to %s".printf (name);
                    }
                }
            }
            return result;
        }

        public string boot_queue () {
            return Path.build_filename (state, "boot-queue");
        }
    }

    /* Runs a program, never a shell, and gives back its status and what it printed */
    public async int run (string[] argv, out string output) throws Error {
        var process = new Subprocess.newv (argv, SubprocessFlags.STDOUT_PIPE | SubprocessFlags.STDERR_MERGE);
        string? text;
        yield process.communicate_utf8_async (null, null, out text, null);
        output = text ?? "";
        return process.get_if_exited () ? process.get_exit_status () : -1;
    }

    public async void must_run (string[] argv) throws Error {
        string output;
        var status = yield run (argv, out output);
        if (status != 0) {
            throw new IOError.FAILED ("%s failed: %s", string.joinv (" ", argv), output.strip ());
        }
    }

    public void remove_tree (File file) throws Error {
        if (file.query_file_type (FileQueryInfoFlags.NOFOLLOW_SYMLINKS) == FileType.DIRECTORY) {
            var children = file.enumerate_children ("standard::name", FileQueryInfoFlags.NOFOLLOW_SYMLINKS);
            FileInfo? info;
            while ((info = children.next_file ()) != null) {
                remove_tree (file.get_child (info.get_name ()));
            }
        }
        file.delete ();
    }
}
