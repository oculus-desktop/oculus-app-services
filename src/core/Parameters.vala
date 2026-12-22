/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

/* The placeholders in an action's arguments. Each argument stays one argument whatever a caller sends: there is no
 * shell, and a value can neither leave the folder it was put in nor turn into an option. */
namespace AppServices {
    public errordomain ParameterError {
        INVALID
    }

    public class CallerContext : Object {
        public uint uid;
        public string user;
        public string home;
        public string store;
        /* The installed app's own extra data (/var/lib/flatpak/app/<id>/.../files/extra), or empty when there is none */
        public string app_extra = "";
    }

    namespace Parameters {
        private const string ID = "^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$";

        public void check_template (string argument) throws ManifestError {
            var rest = argument;
            try {
                var placeholder = new Regex ("\\{(caller\\.uid|caller\\.user|caller\\.home|app\\.extra|store|id:[a-z][a-z0-9-]*"
                                             + "|path:[a-z][a-z0-9-]*)\\}");
                rest = placeholder.replace_literal (argument, -1, 0, "");
            } catch (RegexError e) {
                throw new ManifestError.INVALID ("%s", e.message);
            }
            if (rest.contains ("{") || rest.contains ("}")) {
                throw new ManifestError.INVALID ("Unknown placeholder in %s", argument);
            }
            // A path a caller chooses only ever sits inside a folder the host chose
            if (argument.contains ("{path:") && !argument.has_prefix ("{caller.home}/")
                && !argument.has_prefix ("{store}/") && !Regex.match_simple ("^\\{path:[a-z][a-z0-9-]*\\}$", argument)) {
                throw new ManifestError.INVALID ("A {path:} is on its own or under {caller.home}/ or {store}/");
            }
            // A value on its own could start with "-", but IDs can't and paths are checked
            if (argument.contains ("..")) {
                throw new ManifestError.INVALID ("No .. in %s", argument);
            }
        }

        public bool valid_path (string path) {
            if (path == "" || path.length > 4096 || path.has_prefix ("/") || path.has_prefix ("-")
                || has_control (path)) {
                return false;
            }
            foreach (unowned var part in path.split ("/")) {
                if (part == "" || part == "." || part == "..") {
                    return false;
                }
            }
            return true;
        }

        public string[] fill (string[] templates, CallerContext caller, HashTable<string, string> values)
            throws ParameterError {
            var used = new GenericSet<string> (str_hash, str_equal);
            string[] result = {};
            foreach (unowned var template in templates) {
                var out = new StringBuilder ();
                var position = 0;
                while (position < template.length) {
                    var open = template.index_of ("{", position);
                    if (open < 0) {
                        out.append (template.substring (position));
                        break;
                    }
                    var close = template.index_of ("}", open);
                    out.append (template.substring (position, open - position));
                    var name = template.substring (open + 1, close - open - 1);
                    position = close + 1;
                    if (name == "caller.uid") {
                        out.append (caller.uid.to_string ());
                    } else if (name == "caller.user") {
                        out.append (caller.user);
                    } else if (name == "caller.home") {
                        out.append (caller.home);
                    } else if (name == "store") {
                        out.append (caller.store);
                    } else if (name == "app.extra") {
                        if (caller.app_extra == "") {
                            throw new ParameterError.INVALID ("The app has no extra data");
                        }
                        out.append (caller.app_extra);
                    } else {
                        var parts = name.split (":");
                        var value = values[parts[1]];
                        if (value == null) {
                            throw new ParameterError.INVALID ("Missing %s".printf (parts[1]));
                        }
                        var ok = parts[0] == "id" ? Regex.match_simple (ID, value) : valid_path (value);
                        if (!ok) {
                            throw new ParameterError.INVALID ("Not a valid %s: %s".printf (parts[0], parts[1]));
                        }
                        used.add (parts[1]);
                        out.append (value);
                    }
                }
                result += out.str;
            }
            foreach (unowned var name in values.get_keys ()) {
                if (!used.contains (name)) {
                    throw new ParameterError.INVALID ("Unknown parameter %s".printf (name));
                }
            }
            return result;
        }
    }
}
