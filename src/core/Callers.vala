/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

/* Which app a process is, for an app that was allowed to ask (`IdentifyCallers=yes`). An installed app is told by its
 * sandbox, a program of the system by its place on the read-only image. Anything else is nobody: whatever the answer is
 * trusted with, it must not be able to choose it.
 *
 * As with the portals, this holds against what is in a sandbox. A program the person runs outside one can start an
 * installed app with arguments of its own, and so act as that app. */
namespace AppServices {
    public const string IDENTIFY_CALLERS = "identify-callers";
    public const string VERIFY_USER = "verify-user";
    public const string PANEL_INDICATOR = "panel-indicator";
    public const string[] FEATURES = { IDENTIFY_CALLERS, VERIFY_USER, KEEP_SECRETS, PANEL_INDICATOR };

    public string feature_title (string feature) {
        if (feature == KEEP_SECRETS) {
            return "Keep its data locked to you";
        }
        if (feature == PANEL_INDICATOR) {
            return "Add an indicator to the panel";
        }
        return feature == IDENTIFY_CALLERS ? "Identify other apps" : "Ask you to confirm it's you";
    }

    public string feature_detail (string feature) {
        if (feature == KEEP_SECRETS) {
            return "Keeps the key to its saved data in the security chip, opened when you sign in.";
        }
        if (feature == PANEL_INDICATOR) {
            // What the grant really allows, which is more than the indicator
            return "Shows its own icon and menu at the top of the screen. It can also draw over other apps and read the "
                   + "keyboard while it does.";
        }
        return feature == IDENTIFY_CALLERS ? "Learns which app is asking it for something."
            : "Asks for your password or PIN before it does something for you.";
    }

    namespace Callers {
        /* These run whatever they are handed, so that they are on the image says nothing about what is running */
        private const string[] INTERPRETERS = {
            "gjs", "gjs-console", "java", "mono", "dotnet", "electron", "wine", "wine64", "pwsh", "php", "tclsh", "wish",
            "guile", "R", "julia", "pypy3",
            // Send whatever message they are told to
            "dbus-send", "qdbus", "qdbus6", "qdbus-qt5", "qdbus-qt6"
        };

        /* The process a handle (pidfd) stands for, or 0 once it has ended */
        public uint pid_of_handle (Paths paths, int fd) {
            string text;
            try {
                FileUtils.get_contents (Path.build_filename (paths.fdinfo, fd.to_string ()), out text);
            } catch (FileError e) {
                return 0;
            }
            foreach (unowned var line in text.split ("\n")) {
                if (line.has_prefix ("Pid:")) {
                    var pid = int.parse (line.substring (4).strip ());
                    return pid > 0 ? (uint) pid : 0;
                }
            }
            return 0;
        }

        public bool sandboxed (Paths paths, uint pid) {
            return FileUtils.test (Path.build_filename (paths.proc, pid.to_string (), "root", ".flatpak-info"),
                                   FileTest.EXISTS);
        }

        /* The app ID of an installed app's process, else null */
        public string? installed_app (Paths paths, uint pid) {
            try {
                var info = new KeyFile ();
                info.load_from_file (Path.build_filename (paths.proc, pid.to_string (), "root", ".flatpak-info"),
                                     KeyFileFlags.NONE);
                var app_id = info.get_string ("Application", "name");
                return GLib.Application.id_is_valid (app_id) && paths.is_app (info, app_id) ? app_id : null;
            } catch (Error e) {
                return null;
            }
        }

        private bool same_file (string a, string b) {
            Posix.Stat first, second;
            if (Posix.stat (a, out first) != 0) {
                return false;
            }
            if (Posix.stat (b, out second) != 0) {
                return false;
            }
            return first.st_dev == second.st_dev && first.st_ino == second.st_ino;
        }

        /* The program of the image a process runs, as its path there, else null */
        public string? system_program (Paths paths, uint pid) {
            var process = Path.build_filename (paths.proc, pid.to_string ());
            paths.remember_usr ();
            // A container, or anything else with a /usr of its own, is not the image
            if (sandboxed (paths, pid) || !same_file (Path.build_filename (process, "root"), paths.root)) {
                return null;
            }
            string exe;
            try {
                exe = FileUtils.read_link (Path.build_filename (process, "exe"));
            } catch (FileError e) {
                return null;
            }
            var program = exe;
            if (paths.root != "/" && program.has_prefix (paths.root + "/")) {
                program = program.substring (paths.root.length);
            }
            var earlier = false;
            if (!program.has_prefix ("/usr/")) {
                var found = paths.earlier_program (program, Path.build_filename (process, "exe"));
                if (found != null) {
                    program = found;
                    earlier = true;
                }
            }
            var name = Path.get_basename (program);
            // /usr/local is the computer's own, not the image's
            if (!program.has_prefix ("/usr/") || program.has_prefix ("/usr/local/") || program.contains ("/../")
                || name in Manifest.RUNNERS || name in INTERPRETERS || name.has_prefix ("python")
                || name.has_prefix ("ld-")
                || (!earlier
                    && !same_file (Path.build_filename (process, "exe"), Path.build_filename (paths.root, program)))) {
                return null;
            }
            return program;
        }

        /* What the system calls a program: the name of its application, else its file's */
        public string program_name (Paths paths, string program) {
            var folder = Path.build_filename (paths.root, "usr/share/applications");
            var wanted = Path.get_basename (program);
            try {
                var dir = Dir.open (folder);
                string? file;
                while ((file = dir.read_name ()) != null) {
                    var entry = new KeyFile ();
                    try {
                        entry.load_from_file (Path.build_filename (folder, file), KeyFileFlags.NONE);
                        var command = entry.get_string ("Desktop Entry", "Exec").split (" ")[0];
                        if ((command == program || command == wanted)
                            && !(entry.has_key ("Desktop Entry", "NoDisplay")
                                 && entry.get_boolean ("Desktop Entry", "NoDisplay"))) {
                            return entry.get_locale_string ("Desktop Entry", "Name");
                        }
                    } catch (Error e) {
                        continue;
                    }
                }
            } catch (FileError e) {
                debug ("%s", e.message);
            }
            return wanted;
        }
    }
}
