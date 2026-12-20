/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

/* The accounts and groups made for apps are all named "oas-…" and declared in a sysusers.d file for as long as
 * something of an installed app runs as them or needs them. One that no file declares has outlived its app. */
namespace AppServices {
    namespace Accounts {
        /* The names declared by the sysusers.d lines in `text` ("u NAME …", "g NAME …") */
        public void declared (string text, GenericSet<string> names) {
            foreach (unowned var line in text.split ("\n")) {
                var fields = line.split (" ");
                if (fields.length >= 2 && (fields[0] == "u" || fields[0] == "g") && fields[1].has_prefix ("oas-")) {
                    names.add (fields[1]);
                }
            }
        }

        /* The accounts, or groups, of `file` (passwd or group) that are ours and not in `keep`: name -> ID */
        public HashTable<string, string> orphaned (string file, GenericSet<string> keep) {
            var found = new HashTable<string, string> (str_hash, str_equal);
            try {
                string text;
                FileUtils.get_contents (file, out text);
                foreach (unowned var line in text.split ("\n")) {
                    var fields = line.split (":");
                    if (fields.length >= 3 && fields[0].has_prefix ("oas-") && !keep.contains (fields[0])) {
                        found[fields[0]] = fields[2];
                    }
                }
            } catch (FileError e) {
                warning ("%s: %s", file, e.message);
            }
            return found;
        }
    }
}
