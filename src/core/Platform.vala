/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

/* What a computer can run: its release, and the libraries and programs its image has. A service says what it needs
 * (`MinPlatform=`, `NeedsLibraries=`, `NeedsPrograms=`); this is what it is held against. Requirements are not access,
 * so none of this is part of an approval.
 *
 * Each release publishes the same as a list (`oculus-app-access provides`, run as its image is built), so that signing
 * can check an app against it, and an upgrade can be refused before anything is downloaded. */
namespace AppServices {
    public class Platform : Object {
        /* os-release VERSION_ID */
        public string version = "";
        /* The image's list, or null to look in the running system */
        private GenericSet<string>? listed = null;
        private string root = "/";

        public Platform (string version, string root = "/") {
            this.version = version;
            this.root = root;
        }

        /* A release as published: "version <n>", then "library <soname>", "program <path>" and "bus <name>" lines */
        public static Platform from_list (string text) throws Error {
            var platform = new Platform ("");
            platform.listed = new GenericSet<string> (str_hash, str_equal);
            foreach (unowned var line in text.split ("\n")) {
                if (line.has_prefix ("version ")) {
                    platform.version = line.substring (8);
                } else if (line != "") {
                    platform.listed.add (line);
                }
            }
            if (platform.version == "" || platform.listed.length == 0) {
                throw new IOError.INVALID_DATA ("Not a list of what a release provides");
            }
            return platform;
        }

        /* The list for the system at `root` */
        public string list () throws Error {
            var lines = new GenericArray<string> ();
            foreach (unowned var name in names ("usr/lib64")) {
                if (name.has_suffix (".so") || name.contains (".so.")) {
                    lines.add ("library " + name);
                }
            }
            foreach (unowned var directory in new string[] { "usr/bin", "usr/sbin" }) {
                foreach (unowned var name in names (directory)) {
                    if (has_program ("/%s/%s".printf (directory, name))) {
                        lines.add ("program /%s/%s".printf (directory, name));
                    }
                }
            }
            // An image without the host component offers no buses
            var buses = "usr/share/oculus-app-services/devices.d";
            if (FileUtils.test (Path.build_filename (root, buses), FileTest.IS_DIR)) {
                foreach (unowned var name in names (buses)) {
                    if (name.has_suffix (".ini")) {
                        lines.add ("bus " + name.substring (0, name.length - 4));
                    }
                }
            }
            // What the host component does for apps itself
            foreach (unowned var feature in FEATURES) {
                lines.add ("feature " + feature);
            }
            lines.sort (strcmp);
            var text = new StringBuilder ();
            text.append_printf ("version %s\n", version);
            foreach (unowned var line in lines.data) {
                text.append (line).append_c ('\n');
            }
            return text.str;
        }

        private string[] names (string directory) throws Error {
            string[] result = {};
            var dir = Dir.open (Path.build_filename (root, directory));
            unowned string? name;
            while ((name = dir.read_name ()) != null) {
                result += name;
            }
            return result;
        }

        /* What the service's scripts are run by, which an app need not declare for itself */
        private static string[] interpreters (Manifest manifest, Service service, string files) {
            string[] scripts = { service.exec[0] };
            foreach (unowned var a in manifest.actions.data) {
                if (a.is_helper () && manifest.policy_allowing (service, a.name) != null) {
                    scripts += a.helper;
                }
            }
            string[] result = {};
            foreach (unowned var script in scripts) {
                var stream = FileStream.open (Path.build_filename (files, script), "r");
                if (stream == null) {
                    continue;
                }
                var line = stream.read_line ();
                if (line == null || !line.has_prefix ("#!")) {
                    continue;
                }
                var words = line.substring (2).strip ().split_set (" \t");
                if (words.length == 0) {
                    continue;
                }
                result += words[0].has_prefix ("/bin/") ? "/usr" + words[0] : words[0];
                if (result[result.length - 1] == "/usr/bin/env" && words.length > 1) {
                    result += "/usr/bin/" + words[1];
                }
            }
            return result;
        }

        /* The installed apps this release could not run, one "<app-id>\t<what is missing>" each. `apps` is where the
         * host keeps their verified files. An app whose policy can't be read is one nothing is known about. */
        public string[] blockers (string apps) throws Error {
            string[] result = {};
            if (!FileUtils.test (apps, FileTest.IS_DIR)) {
                return result;
            }
            var ids = new GenericArray<string> ();
            var dir = Dir.open (apps);
            unowned string? id;
            while ((id = dir.read_name ()) != null) {
                ids.add (id);
            }
            ids.sort (strcmp);
            foreach (unowned var app_id in ids.data) {
                var files = Path.build_filename (apps, app_id, "current");
                var policy = Path.build_filename (files, "share", "oculus-service", "policy.ini");
                if (!FileUtils.test (policy, FileTest.IS_REGULAR)) {
                    continue;
                }
                string text;
                FileUtils.get_contents (policy, out text);
                var manifest = Manifest.parse (app_id, text, false);
                var missing = assess (manifest);
                foreach (unowned var s in manifest.services.data) {
                    if (!s.required) {
                        continue;
                    }
                    foreach (var program in interpreters (manifest, s, files)) {
                        if (!has_program (program) && !(program in missing)) {
                            missing += program;
                        }
                    }
                }
                if (missing.length > 0) {
                    result += "%s\t%s".printf (app_id, string.joinv (", ", missing));
                }
            }
            return result;
        }

        public static Platform current (string os_release, string root = "/") throws Error {
            string text;
            FileUtils.get_contents (os_release, out text);
            var version = "";
            foreach (unowned var line in text.split ("\n")) {
                if (line.has_prefix ("VERSION_ID=")) {
                    version = line.substring (11).replace ("\"", "");
                }
            }
            return new Platform (version, root);
        }

        /* Dotted numbers, so that 27.10 is after 27.9 and 27 is 27.0 */
        public static int compare_versions (string a, string b) {
            var left = a.split (".");
            var right = b.split (".");
            for (var i = 0; i < int.max (left.length, right.length); i++) {
                var x = i < left.length ? int.parse (left[i]) : 0;
                var y = i < right.length ? int.parse (right[i]) : 0;
                if (x != y) {
                    return x < y ? -1 : 1;
                }
            }
            return 0;
        }

        public bool has_library (string soname) {
            if (listed != null) {
                return listed.contains ("library " + soname);
            }
            return FileUtils.test (Path.build_filename (root, "usr/lib64", soname), FileTest.EXISTS)
                   || FileUtils.test (Path.build_filename (root, "usr/lib", soname), FileTest.EXISTS);
        }

        public bool has_program (string path) {
            if (listed != null) {
                return listed.contains ("program " + path);
            }
            return FileUtils.test (Path.build_filename (root, path), FileTest.IS_EXECUTABLE);
        }

        /* Whether there is such a bus for `app_id`. A list of a release holds only the names: a bus kept to another app is
         * refused when the app's services are installed */
        public bool has_bus (string name, string app_id) {
            if (listed != null) {
                return listed.contains ("bus " + name);
            }
            var directory = Path.build_filename (root, "usr/share/oculus-app-services/devices.d");
            return NamedBus.load (directory, name, app_id) != null;
        }

        /* A running system has what this component has */
        public bool has_feature (string feature) {
            return listed == null || listed.contains ("feature " + feature);
        }

        /* Why `service` can't run here, or nothing if it can */
        public string[] missing (Manifest manifest, Service service) {
            string[] reasons = {};
            if (service.min_platform != "" && compare_versions (version, service.min_platform) < 0) {
                reasons += "Oculus Desktop %s or later".printf (service.min_platform);
            }
            foreach (unowned var soname in service.needs_libraries) {
                if (!has_library (soname)) {
                    reasons += soname;
                }
            }
            foreach (unowned var name in service.devices) {
                foreach (unowned var bus in manifest.device_set (name).buses) {
                    if (!has_bus (bus, manifest.app_id)) {
                        reasons += "the %s bus".printf (bus);
                    }
                }
            }
            foreach (unowned var program in manifest.programs_needed (service)) {
                if (!has_program (program)) {
                    reasons += program;
                }
            }
            return reasons;
        }

        /* Marks the services that can't run here. Returns why the app can't be installed at all: what its required
         * services are missing. An optional one is only left out. */
        public string[] assess (Manifest manifest) {
            var found = new GenericSet<string> (str_hash, str_equal);
            string[] result = {};
            foreach (unowned var feature in manifest.features ()) {
                if (!has_feature (feature)) {
                    result += "\"%s\"".printf (feature_title (feature));
                }
            }
            foreach (unowned var s in manifest.services.data) {
                var reasons = missing (manifest, s);
                // A service is no use without the one it uses
                if (s.uses != "") {
                    foreach (unowned var reason in missing (manifest, manifest.service (s.uses))) {
                        reasons += reason;
                    }
                }
                s.available = reasons.length == 0;
                if (!s.required) {
                    continue;
                }
                foreach (unowned var reason in reasons) {
                    if (found.add (reason)) {
                        result += reason;
                    }
                }
            }
            return result;
        }
    }
}
