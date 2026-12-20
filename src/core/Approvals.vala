/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

/* What has been approved: machine/<app>.json for the whole computer, users/<uid>/<app>.json for one person. The
 * folder is root's; everyone may read it, only the host component writes it. */
namespace AppServices {
    public class Approvals : Object {
        public string directory { get; construct; }

        public Approvals (string directory) {
            Object (directory: directory);
        }

        public string machine_path (string app_id) {
            return Path.build_filename (directory, "machine", app_id + ".json");
        }

        public string user_path (string app_id, uint uid) {
            return Path.build_filename (directory, "users", uid.to_string (), app_id + ".json");
        }

        private static Access read (string path) {
            try {
                if (FileUtils.test (path, FileTest.EXISTS)) {
                    string contents;
                    FileUtils.get_contents (path, out contents);
                    return Access.from_record (contents);
                }
            } catch (Error e) {
                // Unreadable is unapproved
                warning ("Could not read %s: %s", path, e.message);
            }
            return new Access ();
        }

        public Access machine (string app_id) {
            return read (machine_path (app_id));
        }

        public Access user (string app_id, uint uid) {
            return read (user_path (app_id, uid));
        }

        /* The grants that still need an administrator or parent */
        public string[] missing_machine (string app_id, Access wanted) {
            return Access.beyond (wanted.machine, machine (app_id).machine);
        }

        /* The grants that still need this person (or their parent) */
        public string[] missing_personal (string app_id, uint uid, Access wanted) {
            return Access.beyond (wanted.personal, user (app_id, uid).personal);
        }

        private static void write (string path, Access access) throws Error {
            if (DirUtils.create_with_parents (Path.get_dirname (path), 0755) != 0) {
                throw new IOError.FAILED ("Could not create %s", Path.get_dirname (path));
            }
            FileUtils.set_contents_full (path, access.to_record (), -1, FileSetContentsFlags.CONSISTENT, 0644);
        }

        public void approve_machine (string app_id, Access access) throws Error {
            var record = new Access ();
            record.machine = access.machine;
            write (machine_path (app_id), record);
        }

        public void approve_user (string app_id, uint uid, Access access) throws Error {
            var record = new Access ();
            record.personal = access.personal;
            write (user_path (app_id, uid), record);
        }

        /* A narrower version was installed: forget what it no longer asks for, so wanting it again asks again */
        public void narrow (string app_id, Access wanted) throws Error {
            shrink (machine_path (app_id), wanted);
            foreach (var uid in users ()) {
                shrink (user_path (app_id, uid), wanted);
            }
        }

        private static void shrink (string path, Access wanted) throws Error {
            if (!FileUtils.test (path, FileTest.EXISTS)) {
                return;
            }
            var record = read (path);
            var kept = new Access ();
            var changed = false;
            foreach (unowned var item in record.machine_grants ()) {
                if (item in wanted.machine) {
                    kept.machine.add (item);
                } else {
                    changed = true;
                }
            }
            foreach (unowned var item in record.personal_grants ()) {
                if (item in wanted.personal) {
                    kept.personal.add (item);
                } else {
                    changed = true;
                }
            }
            // A version that limits more is remembered as such, so lifting the limit asks again
            keep_limits (record.machine, wanted.machine, kept.machine, ref changed);
            keep_limits (record.personal, wanted.personal, kept.personal, ref changed);
            if (changed) {
                write (path, kept);
            }
        }

        private static void keep_limits (GenericSet<string> record, GenericSet<string> wanted,
                                         GenericSet<string> kept, ref bool changed) {
            string[] limits = {};
            wanted.foreach ((item) => {
                if (item.has_suffix (":active-only") && !record.contains (item)
                    && record.contains (item.replace (":active-only", ":remote"))) {
                    limits += item;
                }
            });
            foreach (unowned var item in limits) {
                kept.add (item);
                changed = true;
            }
        }

        public uint[] users () {
            uint[] result = {};
            try {
                var dir = Dir.open (Path.build_filename (directory, "users"));
                string? name;
                while ((name = dir.read_name ()) != null) {
                    uint uid;
                    if (uint.try_parse (name, out uid)) {
                        result += uid;
                    }
                }
            } catch (FileError e) {
                // Nobody has approved anything
            }
            return result;
        }

        /* The app was removed: installing it again asks again */
        public void forget (string app_id) {
            FileUtils.unlink (machine_path (app_id));
            foreach (var uid in users ()) {
                FileUtils.unlink (user_path (app_id, uid));
            }
        }
    }
}
