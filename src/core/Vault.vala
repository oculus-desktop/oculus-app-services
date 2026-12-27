/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

/* A key for an app's saved data (`KeepSecrets=yes`), sealed to the computer's TPM and root-only on disk. Signing in
 * with a password opens it: the sign-in hook leaves a mark for the person, and takes it away at sign-out. With the
 * mark, the app's own process is handed its key without a prompt; otherwise the person confirms first.
 *
 * The key is never sent in a reply, which anything that shares the app's connection could read. It is written into the
 * memory of the process that was looked at, so only that program gets it. */
namespace AppServices {
    public const string KEEP_SECRETS = "keep-secrets";

    namespace Vault {
        public const int KEY_LENGTH = 32;

        public string mark (Paths paths, uint uid) {
            return Path.build_filename (paths.unlocked, uid.to_string ());
        }

        private bool has_line (string text, string line) {
            return line in text.split ("\n");
        }

        /* The mark names a logind session, and counts while that session lives */
        public bool unlocked (Paths paths, uint uid) {
            var session = read (mark (paths, uid));
            if (session == null || !Regex.match_simple ("^[A-Za-z0-9]+$", session.strip ())) {
                return false;
            }
            var record = read (Path.build_filename (paths.logind, "sessions", session.strip ()));
            return record != null && has_line (record, "UID=%u".printf (uid)) && !has_line (record, "STATE=closing");
        }

        /* Until the end of the person's desktop session; with none to tie it to, the next start asks again */
        public void unlock (Paths paths, uint uid) throws Error {
            var user = read (Path.build_filename (paths.logind, "users", uid.to_string ()));
            var session = "";
            foreach (unowned var line in (user ?? "").split ("\n")) {
                if (line.has_prefix ("DISPLAY=")) {
                    session = line.substring (8);
                }
            }
            if (session == "") {
                return;
            }
            if (DirUtils.create_with_parents (paths.unlocked, 0700) != 0) {
                throw new IOError.FAILED ("Could not create %s", paths.unlocked);
            }
            FileUtils.set_contents_full (mark (paths, uid), session, -1, FileSetContentsFlags.NONE, 0600);
        }

        private string process_file (Paths paths, uint pid, string name) {
            return Path.build_filename (paths.proc, pid.to_string (), name);
        }

        private string? read (string path) {
            string text;
            try {
                FileUtils.get_contents (path, out text);
            } catch (FileError e) {
                return null;
            }
            return text;
        }

        private bool owned_by (string path, uint uid) {
            Posix.Stat info;
            return Posix.stat (path, out info) == 0 && info.st_uid == uid;
        }

        /* The app's own program, as its deployment names it */
        private bool runs_its_command (Paths paths, uint pid, KeyFile info) {
            string app_path, command;
            try {
                app_path = info.get_string ("Instance", "app-path");
                var metadata = new KeyFile ();
                metadata.load_from_file (Path.build_filename (Path.get_dirname (app_path), "metadata"),
                                         KeyFileFlags.NONE);
                command = metadata.get_string ("Application", "command");
            } catch (Error e) {
                return false;
            }
            var program = command.has_prefix ("/app/") ? Path.build_filename (app_path, command.substring (5))
                : Path.build_filename (app_path, "bin", command);
            Posix.Stat running, installed;
            if (Posix.stat (process_file (paths, pid, "exe"), out running) != 0) {
                return false;
            }
            if (Posix.stat (program, out installed) != 0) {
                return false;
            }
            return running.st_dev == installed.st_dev && running.st_ino == installed.st_ino
                && installed.st_uid == paths.trusted_uid;
        }

        /* Every file it runs code from is one only the system can write: nothing preloaded or plugged in */
        private bool runs_only_system_code (Paths paths, uint pid) {
            var maps = read (process_file (paths, pid, "maps"));
            if (maps == null) {
                return false;
            }
            foreach (unowned var line in maps.split ("\n")) {
                var fields = line.split (" ", 6);
                if (fields.length < 5 || !fields[1].contains ("x") || fields[4] == "0") {
                    continue;
                }
                // map_files names the range without the zeros that maps pads it with
                var ends = fields[0].split ("-");
                uint64 start = 0, end = 0;
                if (ends.length != 2 || !uint64.try_parse (ends[0], out start, null, 16)
                    || !uint64.try_parse (ends[1], out end, null, 16)) {
                    return false;
                }
                var range = ("%" + uint64.FORMAT_MODIFIER + "x-%" + uint64.FORMAT_MODIFIER + "x").printf (start, end);
                var mapped = Path.build_filename (process_file (paths, pid, "map_files"), range);
                if (!owned_by (mapped, paths.trusted_uid)) {
                    return false;
                }
            }
            return true;
        }

        /* Where libraries and plugins are looked for, as variables a start can set. Each must stay on folders the system
         * or the app itself installed: plugins load after the key was handed out. */
        private const string[] SEARCH_PATHS = {
            "LD_LIBRARY_PATH", "GIO_MODULE_DIR", "GIO_EXTRA_MODULES", "GTK_PATH", "GTK_EXE_PREFIX",
            "GTK_IM_MODULE_FILE", "GDK_PIXBUF_MODULE_FILE", "GDK_PIXBUF_MODULEDIR", "GST_PLUGIN_PATH",
            "GST_PLUGIN_SYSTEM_PATH", "LIBGL_DRIVERS_PATH", "GBM_BACKENDS_PATH", "LIBVA_DRIVERS_PATH",
            "VK_ICD_FILENAMES", "VK_DRIVER_FILES", "VK_ADD_DRIVER_FILES", "VK_LAYER_PATH", "VK_ADD_LAYER_PATH",
            "__EGL_VENDOR_LIBRARY_DIRS", "__EGL_VENDOR_LIBRARY_FILENAMES", "WEBKIT_EXEC_PATH",
            "WEBKIT_INJECTED_BUNDLE_PATH", "SPA_PLUGIN_DIR", "PIPEWIRE_MODULE_DIR", "OPENSSL_CONF", "OPENSSL_MODULES"
        };

        private bool starts_from_system_paths (Paths paths, uint pid) {
            uint8[] environment;
            try {
                FileUtils.get_data (process_file (paths, pid, "environ"), out environment);
            } catch (FileError e) {
                return false;
            }
            var start = 0;
            for (var i = 0; i < environment.length; i++) {
                if (environment[i] != 0) {
                    continue;
                }
                var pair = ((string) ((uint8*) environment + start)).split ("=", 2);
                start = i + 1;
                if (pair.length != 2 || pair[1] == "") {
                    continue;
                }
                if (pair[0] == "LD_PRELOAD" || pair[0] == "LD_AUDIT") {
                    return false;
                }
                if (!(pair[0] in SEARCH_PATHS)) {
                    continue;
                }
                foreach (unowned var folder in pair[1].split (":")) {
                    if (folder != "" && (!(folder.has_prefix ("/app/") || folder.has_prefix ("/usr/"))
                                         || folder.contains ("/.."))) {
                        return false;
                    }
                }
            }
            return true;
        }

        private string? status_of (Paths paths, uint pid, string field) {
            var status = read (process_file (paths, pid, "status"));
            foreach (unowned var line in (status ?? "").split ("\n")) {
                if (line.has_prefix (field + ":")) {
                    return line.substring (field.length + 1).strip ();
                }
            }
            return null;
        }

        /* The account a process runs as. Its folder's owner can't say: that is root's once it is closed. */
        public uint runs_as (Paths paths, uint pid) {
            var ids = status_of (paths, pid, "Uid");
            uint64 uid = 0;
            if (ids == null || !uint64.try_parse (ids.split ("\t")[0], out uid)) {
                return uint.MAX;
            }
            return (uint) uid;
        }

        private bool traced (Paths paths, uint pid) {
            return status_of (paths, pid, "TracerPid") != "0";
        }

        /* Whether the process is the installed app and nothing else: its own program, only system code, nobody
         * attached to it, nothing pointing it at other code, and closed to the person's other programs (which root
         * owning its files shows) */
        public bool is_untouched (Paths paths, uint pid, KeyFile info) {
            return runs_its_command (paths, pid, info)
                && runs_only_system_code (paths, pid)
                && !traced (paths, pid)
                && starts_from_system_paths (paths, pid)
                && owned_by (process_file (paths, pid, "environ"), paths.private_uid);
        }

        /* Writes the key at `address` of the memory `memory` was opened on, which must be the process's own heap or
         * other private memory with no file behind it */
        public void deliver (Paths paths, uint pid, int memory, uint64 address, uint8[] key) throws Error {
            var maps = read (process_file (paths, pid, "maps"));
            var fits = false;
            foreach (unowned var line in (maps ?? "").split ("\n")) {
                var fields = line.split (" ", 6);
                if (fields.length < 5 || fields[1] != "rw-p" || fields[4] != "0") {
                    continue;
                }
                var ends = fields[0].split ("-");
                uint64 start = 0, end = 0;
                if (ends.length == 2 && uint64.try_parse (ends[0], out start, null, 16)
                    && uint64.try_parse (ends[1], out end, null, 16)
                    && address >= start && address < end && end - address >= key.length) {
                    fits = true;
                    break;
                }
            }
            if (!fits) {
                throw new IOError.INVALID_ARGUMENT ("Not a place in the app's own memory");
            }
            if (Posix.pwrite (memory, key, key.length, (Posix.off_t) address) != key.length) {
                throw new IOError.FAILED ("Could not write the key");
            }
        }

        private async Bytes run (string[] argv, Bytes? input) throws Error {
            var flags = SubprocessFlags.STDOUT_PIPE | (input != null ? SubprocessFlags.STDIN_PIPE : 0);
            var process = new Subprocess.newv (argv, flags);
            Bytes output;
            yield process.communicate_async (input, null, out output, null);
            if (!process.get_successful ()) {
                throw new IOError.FAILED ("%s failed", argv[0]);
            }
            return output;
        }

        public async bool has_tpm (Paths paths) {
            try {
                yield run (paths.tpm_check, null);
                return true;
            } catch (Error e) {
                return false;
            }
        }

        private string key_file (Paths paths, string app_id, uint uid) {
            return Path.build_filename (paths.state, "vault", uid.to_string (), app_id + ".cred");
        }

        /* Keeps a key that can't be opened out of the way, for a new one to be made. Kept, since the fault may be
         * one that passes. */
        public void set_aside (Paths paths, string app_id, uint uid) throws Error {
            var file = key_file (paths, app_id, uid);
            var aside = "%s.unreadable-%lld".printf (file, get_real_time ());
            if (FileUtils.rename (file, aside) != 0) {
                throw new IOError.FAILED ("Could not set %s aside", file);
            }
        }

        /* The app's key for this person, made on first use. IOError.INVALID_DATA when the saved one can't be opened:
         * the TPM was cleared, or the disk is now in another computer. */
        public async Bytes key (Paths paths, string app_id, uint uid) throws Error {
            var file = key_file (paths, app_id, uid);
            var folder = Path.get_dirname (file);
            var name = "--name=vault-%u-%s".printf (uid, app_id);
            if (!FileUtils.test (file, FileTest.EXISTS)) {
                var random = new uint8[KEY_LENGTH];
                var source = File.new_for_path ("/dev/urandom").read ();
                size_t got;
                source.read_all (random, out got);
                if (DirUtils.create_with_parents (folder, 0700) != 0) {
                    throw new IOError.FAILED ("Could not create %s", folder);
                }
                var argv = paths.creds;
                argv += "encrypt";
                argv += "--with-key=host+tpm2";
                argv += name;
                argv += "-";
                argv += "-";
                var sealed = yield run (argv, new Bytes (random));
                Memory.set (random, 0, random.length);
                var temporary = "%s.%u".printf (file, Random.next_int ());
                FileUtils.set_data (temporary, sealed.get_data ());
                FileUtils.chmod (temporary, 0600);
                // Linked into place, so that of two first requests one key wins
                var linked = Posix.link (temporary, file);
                var reason = errno;
                FileUtils.unlink (temporary);
                if (linked != 0 && reason != Posix.EEXIST) {
                    throw new IOError.FAILED ("Could not save %s", file);
                }
            }
            var argv = paths.creds;
            argv += "decrypt";
            argv += name;
            argv += file;
            argv += "-";
            Bytes? key = null;
            try {
                key = yield run (argv, null);
            } catch (IOError.FAILED e) {
                debug ("%s", e.message);
            }
            if (key == null || key.get_size () != KEY_LENGTH) {
                throw new IOError.INVALID_DATA ("The saved key can't be opened");
            }
            return key;
        }
    }
}
