/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

/* What an action has the host do itself, around the app's own program: the app is given no privilege for any of it. In
 * order: units stopped, extensions installed, the program run, units started, extensions removed. A `Mount=` action
 * is only the mount. */
namespace AppServices {
    public delegate void ProgressFunc (uint percent);

    namespace Steps {
        [CCode (cname = "oas_bytes_received")]
        private extern static uint64 bytes_received ();

        public async int run (Paths paths, Manifest manifest, Action action, CallerContext context,
                              HashTable<string, string> parameters, ProgressFunc? progress, out string output)
            throws Error {
            output = "";
            if (action.mount != "") {
                return yield mount (paths, manifest, action, context, parameters, out output);
            }
            // Refused before anything is touched
            var install = chosen (action, parameters["install"]);
            var remove = chosen (action, parameters["remove"]);
            foreach (var names in new string[] { string.joinv (";", action.stops), string.joinv (";", action.starts) }) {
                foreach (unowned var unit in names.split (";")) {
                    if (unit != "" && !paths.unit_offered (unit, manifest.app_id)) {
                        throw new ServiceError.NOT_ALLOWED ("%s is not offered to %s", unit, manifest.app_id);
                    }
                }
            }
            foreach (unowned var unit in action.stops) {
                yield must_run ({ "systemctl", "disable", "--now", unit });
            }
            if (install.length > 0) {
                yield transact (paths, manifest.app_id, install, true, progress);
            }
            var status = 0;
            if (action.runs_program ()) {
                // What chose the extensions is the host's to use, not an argument of the program
                var values = new HashTable<string, string> (str_hash, str_equal);
                parameters.foreach ((key, value) => {
                    if (action.extensions.length == 0 || !(key in new string[] { "install", "remove" })) {
                        values[key] = value;
                    }
                });
                var argv = Runner.command (paths, manifest, action, context, values);
                status = yield Runner.execute (argv, out output);
            }
            if (status != 0) {
                return status;
            }
            // What insists on being root is the image's to run, never the app's program
            foreach (unowned var name in action.then) {
                var command = paths.host_command (name, manifest.app_id);
                if (command == null) {
                    throw new ServiceError.NOT_ALLOWED ("%s is not offered to %s", name, manifest.app_id);
                }
                yield must_run (command);
            }
            foreach (unowned var unit in action.starts) {
                yield must_run ({ "systemctl", "enable", "--now", unit });
            }
            if (remove.length > 0) {
                try {
                    yield transact (paths, manifest.app_id, remove, false, null);
                } catch (Error e) {
                    // Done all the same; the extension only takes space
                    warning ("%s: %s", manifest.app_id, e.message);
                }
            }
            return 0;
        }

        /* The extensions a caller named, each one the action lists */
        private string[] chosen (Action action, string? names) throws Error {
            string[] result = {};
            foreach (unowned var name in (names ?? "").split (";")) {
                if (name == "") {
                    continue;
                }
                if (!(name in action.extensions)) {
                    throw new ServiceError.NOT_ALLOWED ("%s is not an extension of this action", name);
                }
                result += name;
            }
            return result;
        }

        /* The version of `extension` the installed app declares, which is all that may be installed */
        private string extension_ref (Paths paths, string app_id, string extension) throws Error {
            var metadata = new KeyFile ();
            metadata.load_from_file (Path.build_filename (paths.flatpak, "app", app_id, "current", "active", "metadata"),
                                     KeyFileFlags.NONE);
            var group = "Extension " + extension;
            if (!metadata.has_group (group)) {
                throw new ServiceError.NOT_ALLOWED ("%s does not declare %s", app_id, extension);
            }
            return "runtime/%s/%s/%s".printf (extension, Flatpak.get_default_arch (),
                                              metadata.get_string (group, "version"));
        }

        /* Flatpak's calls block, so they run beside the main loop */
        private async void transact (Paths paths, string app_id, string[] extensions, bool install,
                                     ProgressFunc? progress) throws Error {
            string[] refs = {};
            foreach (unowned var extension in extensions) {
                refs += extension_ref (paths, app_id, extension);
            }
            Error? failure = null;
            uint64 expected = 0;
            var before = bytes_received ();
            uint last = 0;
            var watch = progress == null ? 0 : Timeout.add_seconds (1, () => {
                var now = bytes_received ();
                if (expected > 0 && now > before) {
                    // Never 100 until Flatpak has checked and unpacked it
                    var percent = (uint) uint64.min (99, (now - before) * 100 / expected);
                    if (percent > last) {
                        last = percent;
                        progress (percent);
                    }
                }
                return Source.CONTINUE;
            });
            SourceFunc resume = transact.callback;
            var thread = new Thread<void> ("extensions", () => {
                try {
                    var installation = new Flatpak.Installation.system ();
                    for (var attempt = 1; ; attempt++) {
                        var transaction = new Flatpak.Transaction.for_installation (installation);
                        transaction.set_no_interaction (true);
                        foreach (unowned var reference in refs) {
                            var parts = reference.split ("/");
                            var present = false;
                            foreach (var installed in installation.list_installed_refs ()) {
                                present = present || installed.format_ref () == reference;
                            }
                            if (install && !present) {
                                transaction.add_install (Paths.TRUSTED_REMOTE, reference, null);
                            } else if (!install && present) {
                                transaction.add_uninstall (reference);
                            }
                        }
                        transaction.ready.connect (() => {
                            foreach (var operation in transaction.get_operations ()) {
                                expected += operation.get_download_size () + Downloads.extra_data_size (operation.get_metadata ());
                            }
                            return true;
                        });
                        if (transaction.is_empty ()) {
                            break;
                        }
                        try {
                            transaction.run ();
                            break;
                        } catch (Error e) {
                            if (!install || attempt > 1 || !Recovery.is_damaged_download (e)) {
                                throw e;
                            }
                            warning ("%s: a saved download is damaged, so it is downloaded again: %s", app_id, e.message);
                            Recovery.forget_downloads (installation, Paths.TRUSTED_REMOTE, refs);
                            expected = 0;
                        }
                    }
                } catch (Error e) {
                    failure = e;
                }
                Idle.add ((owned) resume);
            });
            yield;
            thread.join ();
            if (watch != 0) {
                Source.remove (watch);
            }
            if (failure != null) {
                // The caller is told too, but what it shows is soon gone
                warning ("%s: %s %s: %s", app_id, install ? "installing" : "removing", string.joinv (" ", refs),
                         failure.message);
                throw failure;
            }
        }

        /* Parameters: verb = add (with folder), remove (with name), list or forget */
        private async int mount (Paths paths, Manifest manifest, Action action, CallerContext context,
                                 HashTable<string, string> parameters, out string output) throws Error {
            var verb = parameters["verb"] ?? "";
            var uid = context.uid.to_string ();
            string[] argv = { paths.mount_program, verb, manifest.app_id, uid };
            if (verb == "add") {
                argv += action.mount.substring ("{caller.home}/".length);
                argv += action.owner;
                argv += parameters["folder"] ?? "";
            } else if (verb == "remove") {
                argv += parameters["name"] ?? "";
            } else if (!(verb in new string[] { "list", "forget" })) {
                throw new ServiceError.FAILED ("Unknown request");
            }
            return yield AppServices.run (argv, out output);
        }
    }
}
