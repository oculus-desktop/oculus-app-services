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

        /* There while the person's approval covers the version that is running: their units start only then */
        public string active_path (string app_id, uint uid) {
            return Path.build_filename (directory, "active", uid.to_string (), app_id);
        }

        /* Marks who has approved all of `running`, and unmarks everyone else */
        public void activate (string app_id, Access running) throws Error {
            foreach (var uid in users ()) {
                var path = active_path (app_id, uid);
                if (FileUtils.test (user_path (app_id, uid), FileTest.EXISTS)
                    && missing_personal (app_id, uid, running).length == 0) {
                    if (DirUtils.create_with_parents (Path.get_dirname (path), 0755) != 0) {
                        throw new IOError.FAILED ("Could not create %s", Path.get_dirname (path));
                    }
                    FileUtils.set_contents_full (path, "", -1, FileSetContentsFlags.NONE, 0644);
                } else {
                    FileUtils.unlink (path);
                }
            }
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

        /* What a person was asked for once and keeps (`Persist=yes`): grants/<uid>/<app>.json, one member per policy */
        public string grants_path (string app_id, uint uid) {
            return Path.build_filename (directory, "grants", uid.to_string (), app_id + ".json");
        }

        private Json.Object grants (string app_id, uint uid) {
            var path = grants_path (app_id, uid);
            try {
                if (FileUtils.test (path, FileTest.EXISTS)) {
                    var parser = new Json.Parser ();
                    parser.load_from_file (path);
                    return parser.get_root ().get_object ();
                }
            } catch (Error e) {
                // Unreadable is not granted
                warning ("Could not read %s: %s", path, e.message);
            }
            return new Json.Object ();
        }

        private void save_grants (string app_id, uint uid, Json.Object grants) throws Error {
            var path = grants_path (app_id, uid);
            if (grants.get_size () == 0) {
                FileUtils.unlink (path);
                return;
            }
            if (DirUtils.create_with_parents (Path.get_dirname (path), 0755) != 0) {
                throw new IOError.FAILED ("Could not create %s", Path.get_dirname (path));
            }
            var root = new Json.Node (Json.NodeType.OBJECT);
            root.set_object (grants);
            FileUtils.set_contents_full (path, Json.to_string (root, false), -1, FileSetContentsFlags.CONSISTENT, 0644);
        }

        /* Whether what is kept still covers `wanted`: an update that asks for more is asked about again */
        public bool granted (string app_id, uint uid, string policy, string[] wanted) {
            var all = grants (app_id, uid);
            if (!all.has_member (policy)) {
                return false;
            }
            var held = new GenericSet<string> (str_hash, str_equal);
            all.get_object_member (policy).get_array_member ("grants").foreach_element ((array, index, node) => {
                held.add (node.get_string ());
            });
            var asked = new GenericSet<string> (str_hash, str_equal);
            foreach (unowned var item in wanted) {
                asked.add (item);
            }
            return Access.beyond (asked, held).length == 0;
        }

        public void grant (string app_id, uint uid, string policy, string[] access) throws Error {
            var all = grants (app_id, uid);
            var held = new Json.Array ();
            foreach (unowned var item in access) {
                held.add_string_element (item);
            }
            var entry = new Json.Object ();
            entry.set_int_member ("time", new DateTime.now_utc ().to_unix ());
            entry.set_array_member ("grants", held);
            all.set_object_member (policy, entry);
            save_grants (app_id, uid, all);
        }

        public bool revoke (string app_id, uint uid, string policy) throws Error {
            var all = grants (app_id, uid);
            if (!all.has_member (policy)) {
                return false;
            }
            all.remove_member (policy);
            save_grants (app_id, uid, all);
            return true;
        }

        /* What `uid` keeps, as app, policy and when it was allowed */
        public delegate void GrantFunc (string app_id, string policy, int64 time);

        public void each_grant (uint uid, GrantFunc func) {
            try {
                var dir = Dir.open (Path.build_filename (directory, "grants", uid.to_string ()));
                string? name;
                while ((name = dir.read_name ()) != null) {
                    if (!name.has_suffix (".json")) {
                        continue;
                    }
                    var app_id = name.substring (0, name.length - 5);
                    var all = grants (app_id, uid);
                    foreach (unowned var policy in all.get_members ()) {
                        func (app_id, policy, all.get_object_member (policy).get_int_member ("time"));
                    }
                }
            } catch (FileError e) {
                // Nothing was kept
            }
        }

        /* The apps something was approved for on the computer */
        public string[] machine_apps () {
            string[] result = {};
            try {
                var dir = Dir.open (Path.build_filename (directory, "machine"));
                string? name;
                while ((name = dir.read_name ()) != null) {
                    if (name.has_suffix (".json")) {
                        result += name.substring (0, name.length - 5);
                    }
                }
            } catch (FileError e) {
                // Nothing is approved
            }
            return result;
        }

        /* A feature that was allowed and then turned off: by the person (`off`), or by an administrator or parent
         * (`blocked`), which the person cannot undo. One feature a line. */
        private string switch_path (string kind, string app_id, uint uid) {
            return Path.build_filename (directory, kind, uid.to_string (), app_id);
        }

        private bool listed (string kind, string app_id, uint uid, string feature) {
            var path = switch_path (kind, app_id, uid);
            try {
                if (!FileUtils.test (path, FileTest.EXISTS)) {
                    return false;
                }
                string text;
                FileUtils.get_contents (path, out text);
                return feature in text.split ("\n");
            } catch (FileError e) {
                // Unreadable is turned off
                warning ("Could not read %s: %s", path, e.message);
                return true;
            }
        }

        private void list (string kind, string app_id, uint uid, string feature, bool present) throws Error {
            var text = new StringBuilder ();
            foreach (unowned var other in FEATURES) {
                if (other == feature ? present : listed (kind, app_id, uid, other)) {
                    text.append (other).append_c ('\n');
                }
            }
            var path = switch_path (kind, app_id, uid);
            if (text.len == 0) {
                FileUtils.unlink (path);
                return;
            }
            if (DirUtils.create_with_parents (Path.get_dirname (path), 0755) != 0) {
                throw new IOError.FAILED ("Could not create %s", Path.get_dirname (path));
            }
            FileUtils.set_contents_full (path, text.str, -1, FileSetContentsFlags.CONSISTENT, 0644);
        }

        public bool blocked (string app_id, uint uid, string feature) {
            return listed ("blocked", app_id, uid, feature);
        }

        /* Whether the app may use `feature` for this person now */
        public bool allows (string app_id, uint uid, string feature) {
            return user (app_id, uid).personal.contains ("feature:" + feature) && !listed ("off", app_id, uid, feature)
                   && !blocked (app_id, uid, feature);
        }

        public void allow_feature (string app_id, uint uid, string feature) throws Error {
            var record = user (app_id, uid);
            record.personal.add ("feature:" + feature);
            approve_user (app_id, uid, record);
            list ("off", app_id, uid, feature, false);
        }

        public void turn_off (string app_id, uint uid, string feature) throws Error {
            list ("off", app_id, uid, feature, true);
        }

        public void block (string app_id, uint uid, string feature, bool block) throws Error {
            list ("blocked", app_id, uid, feature, block);
        }

        /* The app was removed: installing it again asks again */
        public void forget (string app_id) {
            try {
                var dir = Dir.open (Path.build_filename (directory, "grants"));
                string? name;
                while ((name = dir.read_name ()) != null) {
                    uint uid;
                    if (uint.try_parse (name, out uid)) {
                        FileUtils.unlink (grants_path (app_id, uid));
                    }
                }
            } catch (FileError e) {
                // Nothing was kept
            }
            foreach (unowned var kind in new string[] { "off", "blocked" }) {
                try {
                    var dir = Dir.open (Path.build_filename (directory, kind));
                    string? name;
                    while ((name = dir.read_name ()) != null) {
                        FileUtils.unlink (Path.build_filename (directory, kind, name, app_id));
                    }
                } catch (FileError e) {
                    // Nothing was turned off
                }
            }
            FileUtils.unlink (machine_path (app_id));
            foreach (var uid in users ()) {
                FileUtils.unlink (user_path (app_id, uid));
                FileUtils.unlink (active_path (app_id, uid));
            }
        }
    }
}
