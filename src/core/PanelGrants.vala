/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

/* An app whose panel indicator a person allows (`PanelIndicator=yes`) draws it on a layer surface of its own, which the
 * compositor only gives a sandboxed app named in a grant file that the person's session wrote. */
namespace AppServices {
    namespace PanelGrants {
        private const string MARK = "X-Oculus-App-Services=true";

        /* Leaves a grant in `directory` for each of `apps` and for no other. Only files written here are ever replaced
         * or removed: others have their grants there too. */
        public void sync (string directory, string[] apps) throws Error {
            var wanted = new GenericSet<string> (str_hash, str_equal);
            foreach (unowned var app_id in apps) {
                wanted.add (app_id + ".desktop");
            }
            if (FileUtils.test (directory, FileTest.IS_DIR)) {
                var dir = Dir.open (directory);
                string? name;
                while ((name = dir.read_name ()) != null) {
                    var path = Path.build_filename (directory, name);
                    if (name.has_suffix (".desktop") && !wanted.contains (name) && ours (path)) {
                        FileUtils.unlink (path);
                    }
                }
            }
            foreach (unowned var app_id in apps) {
                var path = Path.build_filename (directory, app_id + ".desktop");
                if (FileUtils.test (path, FileTest.EXISTS)) {
                    continue;
                }
                if (DirUtils.create_with_parents (directory, 0700) != 0) {
                    throw new IOError.FAILED ("Could not create %s", directory);
                }
                FileUtils.set_contents (path, "[Desktop Entry]\nType=Application\nName=%s\nNoDisplay=true\n".printf (app_id)
                                        + "X-KDE-Wayland-Interfaces=zwlr_layer_shell_v1;oculus_panel_attach_v1;\n"
                                        + MARK + "\n");
            }
        }

        private bool ours (string path) {
            try {
                string text;
                FileUtils.get_contents (path, out text);
                return MARK in text.split ("\n");
            } catch (FileError e) {
                return false;
            }
        }
    }
}
