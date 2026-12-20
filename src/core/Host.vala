/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

/* Where things are, and running host programs */
namespace AppServices {
    public class Paths : Object {
        public string flatpak = "/var/lib/flatpak";
        public string state = "/var/lib/oculus-services";
        public string store = "/var/home/.oculus-store";
        public string key = "/usr/share/oculus/keys/oculus-services.gpg";
        public string os_release = "/etc/os-release";
        /* Units an image package lets apps turn on and off (`Stops=`, `Starts=`) */
        public string units_offered = "/usr/share/oculus-app-services/units.d";
        public string mount_program = "/usr/libexec/oculus-app-services/app-mount";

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
            try {
                var dir = Dir.open (units_offered);
                string? name;
                while ((name = dir.read_name ()) != null) {
                    var file = new KeyFile ();
                    file.load_from_file (Path.build_filename (units_offered, name), KeyFileFlags.NONE);
                    if (file.has_group (unit) && (!file.has_key (unit, "App") || file.get_string (unit, "App") == app_id)) {
                        return true;
                    }
                }
            } catch (Error e) {
                debug ("%s", e.message);
            }
            return false;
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
