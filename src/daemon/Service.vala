/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

/* com.oculusdesktop.AppServices and com.oculusdesktop.AppFeatures on the system bus. Who is asking is always read from the connection: an app's service
 * is known by the unit its process is in, a person by their uid. */
namespace AppServices {
    [DBus (name = "com.oculusdesktop.AppServices.Error")]
    public errordomain ServiceError {
        NOT_ALLOWED,
        FAILED
    }

    /* What the host does for an app itself, under a name of its own: Flatpak gives no sandbox the name of the service
     * that manages what is allowed, and lets this one through to an app that declares it. */
    [DBus (name = "com.oculusdesktop.AppFeatures")]
    public class Features : Object {
        private Executor executor;

        public Features (Executor executor) {
            this.executor = executor;
        }

        /* For an app allowed to identify other apps: which one the process `process` (a pidfd) is. Both are empty when
         * that can't be told, or it is another account's. */
        public async void identify_caller (UnixInputStream process, BusName sender, out string app_id,
                                           out string name) throws Error {
            yield executor.identify_caller (process, sender, out app_id, out name);
        }

        /* For an app allowed to: whether the person at the computer gave their password or PIN just now */
        public async bool verify_user (BusName sender) throws Error {
            return yield executor.verify_user (sender);
        }

        /* For an app allowed to keep its data locked: writes its 32-byte key at `address` of the memory of the
         * process `process` (a pidfd), which is the caller's own. "ok", "unavailable" (no TPM), "denied", or
         * "locked" when the person would have to confirm and `may_prompt` is false. */
        public async string get_vault_key (UnixInputStream process, uint64 address, bool may_prompt, BusName sender)
        throws Error {
            return yield executor.get_vault_key (process, address, may_prompt, sender);
        }
    }

    [DBus (name = "com.oculusdesktop.AppServices")]
    public class Executor : Object {
        private DBusConnection bus;
        private Manager manager;

        public Executor (DBusConnection bus, Manager manager) {
            this.bus = bus;
            this.manager = manager;
        }

        /* Something was approved, so the user part has units to start */
        public signal void approvals_changed ();

        /* How far an action's download of the app's extensions has got */
        public signal void progress (string app_id, string action_name, uint percent);

        /* Something ran on its own and had nobody to ask: `uid` is told, to allow it in the app */
        public signal void grant_needed (uint uid, string app_id, string policy);

        /* Folders were mounted or unmounted for a person (`Mount=`), for whatever shows them to look again */
        public signal void mounts_changed (uint uid);

        private async Variant ask_bus (string method, string sender, VariantType type) throws Error {
            return yield bus.call ("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", method,
                                   new Variant ("(s)", sender), type, DBusCallFlags.NONE, -1);
        }

        private async uint uid_of (string sender) throws Error {
            var reply = yield ask_bus ("GetConnectionUnixUser", sender, new VariantType ("(u)"));
            return reply.get_child_value (0).get_uint32 ();
        }

        private async uint pid_of (string sender) throws Error {
            var reply = yield ask_bus ("GetConnectionUnixProcessID", sender, new VariantType ("(u)"));
            return reply.get_child_value (0).get_uint32 ();
        }

        /* The methods below manage what is allowed. No app in a sandbox gets to them, even one an override let through
         * to this name. */
        private async void require_host (string sender) throws Error {
            if (Callers.sandboxed (manager.paths, yield pid_of (sender))) {
                throw new ServiceError.NOT_ALLOWED ("An app may not ask this");
            }
        }

        /* The installed app `sender` is, if this person lets it use `feature` */
        private async string asker (string sender, string feature, out uint uid) throws Error {
            uid = yield uid_of (sender);
            var app_id = Callers.installed_app (manager.paths, yield pid_of (sender));
            var allowed = app_id != null && manager.approvals.allows (app_id, uid, feature);
            var manifest = allowed ? yield manager.settled_manifest (app_id) : null;
            if (manifest == null || !(feature in manifest.features ())) {
                throw new ServiceError.NOT_ALLOWED ("Not allowed to %s", feature_title (feature).down ());
            }
            return app_id;
        }

        [DBus (visible = false)]
        public async void identify_caller (UnixInputStream process, BusName sender, out string app_id,
                                           out string name) throws Error {
            app_id = "";
            name = "";
            uint uid;
            yield asker (sender, IDENTIFY_CALLERS, out uid);
            var pid = Callers.pid_of_handle (manager.paths, process.fd);
            Posix.Stat info;
            if (pid == 0) {
                return;
            }
            if (Posix.stat (Path.build_filename (manager.paths.proc, pid.to_string ()), out info) != 0) {
                return;
            }
            if (info.st_uid != uid) {
                return;
            }
            string found = "", title = "";
            if (Callers.sandboxed (manager.paths, pid)) {
                found = Callers.installed_app (manager.paths, pid) ?? "";
                title = found != "" ? this.app_name (found) : "";
            } else {
                found = Callers.system_program (manager.paths, pid) ?? "";
                title = found != "" ? Callers.program_name (manager.paths, found) : "";
            }
            // Its number may have gone to another process while it was looked at
            if (Callers.pid_of_handle (manager.paths, process.fd) == pid) {
                app_id = found;
                name = title;
            }
        }

        [DBus (visible = false)]
        public async bool verify_user (BusName sender) throws Error {
            uint uid;
            var app_id = yield asker (sender, VERIFY_USER, out uid);
            var details = new HashTable<string, string> (str_hash, str_equal);
            details["polkit.message"] = "Confirm it's you to let %s continue".printf (app_name (app_id))
                .replace ("$(", "$ (");
            return yield authorized (sender, "com.oculusdesktop.appservices.verify-user", details);
        }

        [DBus (visible = false)]
        public async string get_vault_key (UnixInputStream process, uint64 address, bool may_prompt, BusName sender)
        throws Error {
            uint uid;
            var app_id = yield asker (sender, KEEP_SECRETS, out uid);
            var paths = manager.paths;
            var pid = Callers.pid_of_handle (paths, process.fd);
            if (pid == 0) {
                throw new ServiceError.NOT_ALLOWED ("No such process");
            }
            // Opened before the process is looked at: it stays that program's memory, whatever is run in its place
            var memory = Posix.open (Path.build_filename (paths.proc, pid.to_string (), "mem"), Posix.O_WRONLY);
            if (memory < 0) {
                throw new ServiceError.FAILED ("Could not reach the process");
            }
            try {
                var info = new KeyFile ();
                if (Vault.runs_as (paths, pid) != uid
                    || Callers.installed_app (paths, pid) != app_id
                    || Callers.pid_of_handle (paths, process.fd) != pid) {
                    throw new ServiceError.NOT_ALLOWED ("Only the app itself gets its key");
                }
                info.load_from_file (Path.build_filename (paths.proc, pid.to_string (), "root", ".flatpak-info"),
                                     KeyFileFlags.NONE);
                if (!(yield Vault.has_tpm (paths))) {
                    return "unavailable";
                }
                var untouched = Vault.is_untouched (paths, pid, info);
                var silent = untouched && Vault.unlocked (paths, uid);
                if (!silent) {
                    if (!may_prompt) {
                        return "locked";
                    }
                    var details = new HashTable<string, string> (str_hash, str_equal);
                    details["polkit.message"] = "Confirm it's you to open the saved data of %s".printf (app_name (app_id))
                        .replace ("$(", "$ (");
                    if (!(yield authorized (sender, "com.oculusdesktop.appservices.unlock-vault", details))) {
                        return "denied";
                    }
                    // As a password sign-in would: untouched programs are not asked again until sign-out. A program
                    // that has drawn its window has code of its own making mapped, so it can't be asked to be one.
                    Vault.unlock (paths, uid);
                }
                Bytes key;
                try {
                    key = yield Vault.key (paths, app_id, uid);
                } catch (IOError.INVALID_DATA e) {
                    // Without this the app stays locked for good, with no way to restore from a backup
                    if (!may_prompt) {
                        return "locked";
                    }
                    var details = new HashTable<string, string> (str_hash, str_equal);
                    details["polkit.message"] = ("The saved data of %s can no longer be unlocked on this computer. "
                        + "Confirm it's you to start over with a new key.").printf (app_name (app_id))
                        .replace ("$(", "$ (");
                    if (!(yield authorized (sender, "com.oculusdesktop.appservices.unlock-vault", details))) {
                        return "denied";
                    }
                    Vault.set_aside (paths, app_id, uid);
                    key = yield Vault.key (paths, app_id, uid);
                }
                if (silent && !Vault.is_untouched (paths, pid, info)) {
                    throw new ServiceError.NOT_ALLOWED ("The process changed");
                }
                Vault.deliver (paths, pid, memory, address, key.get_data ());
                return "ok";
            } finally {
                Posix.close (memory);
            }
        }

        /* Whether the panel may show `app_id`'s indicator for whoever asks, which is the person's own panel */
        public async bool check_panel_indicator (string app_id, BusName sender) throws Error {
            yield require_host (sender);
            var uid = yield uid_of (sender);
            var manifest = GLib.Application.id_is_valid (app_id) ? manager.manifest (app_id) : null;
            return manifest != null && manifest.panel_indicator
                   && manager.approvals.allows (app_id, uid, PANEL_INDICATOR);
        }

        /* JSON: what each installed app declares of the features, and how that stands for `user` */
        public async string list_features (uint user, BusName sender) throws Error {
            yield require_host (sender);
            var builder = new Json.Builder ();
            builder.begin_array ();
            foreach (unowned var app_id in manager.with_features ()) {
                var manifest = manager.manifest (app_id);
                foreach (unowned var feature in manifest.features ()) {
                    builder.begin_object ();
                    builder.set_member_name ("app").add_string_value (app_id);
                    builder.set_member_name ("app-name").add_string_value (app_name (app_id));
                    builder.set_member_name ("feature").add_string_value (feature);
                    builder.set_member_name ("name").add_string_value (feature_title (feature));
                    builder.set_member_name ("description").add_string_value (feature_detail (feature));
                    builder.set_member_name ("allowed").add_boolean_value (
                        manager.approvals.allows (app_id, user, feature));
                    builder.set_member_name ("blocked").add_boolean_value (
                        manager.approvals.blocked (app_id, user, feature));
                    builder.end_object ();
                }
            }
            builder.end_array ();
            return Json.to_string (builder.get_root (), false);
        }

        private void check_feature (string app_id, string feature) throws Error {
            var manifest = GLib.Application.id_is_valid (app_id) ? manager.manifest (app_id) : null;
            if (manifest == null || !(feature in manifest.features ())) {
                throw new ServiceError.FAILED ("%s does not ask for that", app_id);
            }
        }

        /* A person's own switch. Turning off needs no password; turning on asks as approving does, which on a
         * supervised account is a parent's. */
        public async void set_feature (string app_id, string feature, bool allowed, BusName sender) throws Error {
            yield require_host (sender);
            var uid = yield uid_of (sender);
            if (!allowed) {
                if (GLib.Application.id_is_valid (app_id) && feature in FEATURES) {
                    manager.approvals.turn_off (app_id, uid, feature);
                    approvals_changed ();
                }
                return;
            }
            check_feature (app_id, feature);
            if (manager.approvals.blocked (app_id, uid, feature)) {
                throw new ServiceError.NOT_ALLOWED ("An administrator or parent turned this off");
            }
            if (!(yield authorized (sender, "com.oculusdesktop.appservices.approve-personal"))) {
                throw new ServiceError.NOT_ALLOWED ("Not authorized");
            }
            manager.approvals.allow_feature (app_id, uid, feature);
            manager.stamp (app_id);
            approvals_changed ();
        }

        /* The same for another account, by an administrator or parent */
        public async void set_feature_for (uint user, string app_id, string feature, bool allowed, BusName sender)
            throws Error {
            yield require_host (sender);
            check_feature (app_id, feature);
            if (user < 1000) {
                throw new ServiceError.FAILED ("Not a person's account");
            }
            if (!(yield authorized (sender, "com.oculusdesktop.appservices.approve-machine"))) {
                throw new ServiceError.NOT_ALLOWED ("Not authorized");
            }
            manager.approvals.block (app_id, user, feature, !allowed);
            if (allowed) {
                manager.approvals.allow_feature (app_id, user, feature);
                manager.stamp (app_id);
            }
            approvals_changed ();
        }

        /* The service's name may hold "-", so it is matched against the manifest rather than split blindly */
        private async AppServices.Service caller_service (string sender, out Manifest manifest,
                                                          out bool unattended = null) throws Error {
            unattended = false;
            string cgroup;
            var pid = yield pid_of (sender);
            FileUtils.get_contents ("/proc/%u/cgroup".printf (pid), out cgroup);
            string app_id, name;
            bool system;
            if (proxy_of (cgroup, yield uid_of (sender), out app_id, out name, out system)) {
                var found = manager.manifest (app_id);
                var service = found != null ? found.service (name) : null;
                if (service != null && service.system == system) {
                    manifest = found;
                    // A timer started it: there is nobody to ask
                    unattended = cgroup.strip ().has_suffix (".task-proxy.service");
                    return service;
                }
            }
            throw new ServiceError.NOT_ALLOWED ("Only an app's service may ask this");
        }

        private async bool authorized (string subject_name, string action_id,
                                       HashTable<string, string>? details = null, bool ask = true) throws Error {
            var subject = new VariantBuilder (new VariantType ("a{sv}"));
            subject.add ("{sv}", "name", new Variant.string (subject_name));
            var reply = yield bus.call ("org.freedesktop.PolicyKit1", "/org/freedesktop/PolicyKit1/Authority",
                                        "org.freedesktop.PolicyKit1.Authority", "CheckAuthorization",
                                        new Variant ("((sa{sv})s@a{ss}us)", "system-bus-name", subject,
                                                     action_id, strings (details), ask ? 1 : 0, ""),
                                        new VariantType ("((bba{ss}))"), DBusCallFlags.NONE, int.MAX);
            bool allowed;
            reply.get_child_value (0).get_child (0, "b", out allowed);
            return allowed;
        }

        private static Variant strings (HashTable<string, string>? table) {
            var builder = new VariantBuilder (new VariantType ("a{ss}"));
            if (table != null) {
                table.foreach ((key, value) => builder.add ("{ss}", key, value));
            }
            return builder.end ();
        }

        /* The app's name as the launcher shows it */
        private string app_name (string app_id) {
            try {
                var entry = new KeyFile ();
                entry.load_from_file (Path.build_filename (manager.paths.flatpak, "exports", "share", "applications",
                                                           app_id + ".desktop"), KeyFileFlags.NONE);
                return entry.get_locale_string ("Desktop Entry", "Name");
            } catch (Error e) {
                return app_id;
            }
        }

        /* What the prompt shows. Our own agent draws it from the parts, any other shows the message. */
        private HashTable<string, string> prompt_details (Manifest manifest, Policy policy) {
            var name = app_name (manifest.app_id);
            var details = new HashTable<string, string> (str_hash, str_equal);
            details["polkit.message"] = grant_message (name, manifest, policy);
            details["oculus.app"] = manifest.app_id;
            details["oculus.app-name"] = name;
            details["oculus.grant-name"] = policy.title;
            details["oculus.grant-description"] = policy.description;
            string[] capabilities = {};
            foreach (unowned var cap in policy.capabilities) {
                capabilities += cap + "\t" + capability_words (cap);
            }
            details["oculus.capabilities"] = string.joinv ("\n", capabilities);
            details["oculus.keeps"] = policy.persist ? "yes" : "no";
            return details;
        }

        /* Whether `on_behalf`, a bus name, is the app of the calling system service: its account. */
        private async uint app_caller (AppServices.Service service, Manifest manifest, string on_behalf)
            throws Error {
            var behalf_pid = yield pid_of (on_behalf);
            if (!service.system || !runs_app (behalf_pid, manifest.app_id)) {
                throw new ServiceError.NOT_ALLOWED ("Not this app's caller");
            }
            return yield uid_of (on_behalf);
        }

        /* Approval and polkit, for `subject` doing what `policy` guards. A `Persist=yes` policy is asked about once;
         * with `unattended` nothing is asked at all. */
        private async void allow (Manifest manifest, Policy policy, string subject, uint uid,
                                  bool unattended = false) throws Error {
            var access = Access.of (manifest);
            if (manager.approvals.missing_machine (manifest.app_id, access).length > 0
                || (uid >= 1000 && manager.approvals.missing_personal (manifest.app_id, uid, access).length > 0)) {
                throw new ServiceError.NOT_ALLOWED ("Not approved");
            }
            if (policy.active_only && (yield from_elsewhere (subject))) {
                throw new ServiceError.NOT_ALLOWED ("Not authorized: only from a session at the computer");
            }
            var uses = policy.persist ? Access.of_policy (manifest, policy) : new string[0];
            if (policy.persist && manager.approvals.granted (manifest.app_id, uid, policy.name, uses)) {
                return;
            }
            var allowed = yield authorized (subject, "%s.%s".printf (manifest.app_id, policy.name),
                                            prompt_details (manifest, policy), !unattended);
            if (!allowed) {
                if (unattended) {
                    grant_needed (uid, manifest.app_id, policy.name);
                }
                throw new ServiceError.NOT_ALLOWED ("Not authorized");
            }
            if (policy.persist) {
                manager.approvals.grant (manifest.app_id, uid, policy.name, uses);
            }
        }

        /* The app chose the folder, so the person is shown which, and says yes, each time */
        private async void confirm_folder (Manifest manifest, string folder, string subject, bool unattended)
            throws Error {
            if (!Manifest.shareable (folder)) {
                throw new ServiceError.NOT_ALLOWED ("Hidden folders can't be shared");
            }
            var name = app_name (manifest.app_id);
            var details = new HashTable<string, string> (str_hash, str_equal);
            details["polkit.message"] = "Share the folder %s with %s? It will be able to read and change what is in it."
                .printf (folder, name).replace ("$(", "$ (");
            details["oculus.app"] = manifest.app_id;
            details["oculus.app-name"] = name;
            details["oculus.folder"] = folder;
            if (!(yield authorized (subject, "com.oculusdesktop.appservices.share-folder", details, !unattended))) {
                throw new ServiceError.NOT_ALLOWED ("Not authorized");
            }
        }

        /* polkit takes a person's services for being at the computer whenever that person is. What the app itself
         * runs in a login session says which one: a remote one is not. */
        private async bool from_elsewhere (string subject) {
            try {
                var reply = yield bus.call ("org.freedesktop.login1", "/org/freedesktop/login1",
                                            "org.freedesktop.login1.Manager", "GetSessionByPID",
                                            new Variant ("(u)", yield pid_of (subject)), new VariantType ("(o)"),
                                            DBusCallFlags.NONE, -1);
                string session;
                reply.get ("(o)", out session);
                var remote = yield bus.call ("org.freedesktop.login1", session, "org.freedesktop.DBus.Properties",
                                             "Get", new Variant ("(ss)", "org.freedesktop.login1.Session", "Remote"),
                                             new VariantType ("(v)"), DBusCallFlags.NONE, -1);
                return remote.get_child_value (0).get_variant ().get_boolean ();
            } catch (Error e) {
                // Not part of any login session: a user service, or the desktop's own apps
                return false;
            }
        }

        /* For a system service that does something itself at the request of its app: whether `on_behalf` is the app,
         * its account approved it, and `policy_name` lets it. Returns the account. */
        public async uint check_caller (string on_behalf, string policy_name, BusName sender) throws Error {
            Manifest manifest;
            var service = yield caller_service (sender, out manifest);
            var policy = policy_name in service.policies ? manifest.policy (policy_name) : null;
            if (policy == null) {
                throw new ServiceError.NOT_ALLOWED ("%s has no policy %s", service.name, policy_name);
            }
            var uid = yield app_caller (service, manifest, on_behalf);
            yield allow (manifest, policy, on_behalf, uid);
            return uid;
        }

        /* Runs one of the calling service's actions. `on_behalf` is for a system service: the bus name of the app
         * that asked it, which is checked here and is who polkit asks. */
        public async void run_action (string action_name, HashTable<string, string> parameters, string on_behalf,
                                      BusName sender, out int status, out string output) throws Error {
            Manifest manifest;
            bool unattended;
            var service = yield caller_service (sender, out manifest, out unattended);
            var action = manifest.action (action_name);
            var policy = action != null ? manifest.policy_allowing (service, action_name) : null;
            if (policy == null) {
                throw new ServiceError.NOT_ALLOWED ("%s may not run %s", service.name, action_name);
            }

            var subject = (string) sender;
            var uid = yield uid_of (sender);
            if (on_behalf != "") {
                uid = yield app_caller (service, manifest, on_behalf);
                subject = on_behalf;
            }
            yield allow (manifest, policy, subject, uid, unattended);
            if (action.mount != "" && parameters["verb"] == "add") {
                yield confirm_folder (manifest, parameters["folder"] ?? "", subject, unattended);
            }

            var context = Runner.caller (manager.paths, manifest.app_id, uid);
            if (action.when == "boot") {
                Runner.queue (manager.paths, manifest.app_id, action.name, uid, parameters);
                status = 0;
                output = "";
                return;
            }
            var app_id = manifest.app_id;
            status = yield Steps.run (manager.paths, manifest, action, context, parameters,
                                      (percent) => progress (app_id, action.name, percent), out output);
            if (action.mount != "" && status == 0) {
                mounts_changed (uid);
            }
        }

        /* The settings daemon, for a game launcher it has checked, runs the action of that app marked `OnLaunch=` for the person
         * who is starting it. The caller is known by the program it is running, which only the image can change. */
        public async void run_launch_action (string app_id, string action_name, BusName sender, out int status,
                                             out string output) throws Error {
            var pid = yield pid_of (sender);
            var program = Posix.realpath ("/proc/%u/exe".printf (pid));
            // The second knows one that was running before system extensions were merged again
            if (program != "/usr/bin/com.oculusdesktop.settings-daemon"
                && Callers.system_program (manager.paths, pid) != "/usr/bin/com.oculusdesktop.settings-daemon") {
                throw new ServiceError.NOT_ALLOWED ("Only the settings daemon may ask this");
            }
            var uid = yield uid_of (sender);
            var manifest = manager.manifest (app_id);
            var action = manifest != null ? manifest.action (action_name) : null;
            if (uid < 1000 || action == null || !action.on_launch) {
                throw new ServiceError.NOT_ALLOWED ("%s has no such action", app_id);
            }
            Policy? policy = null;
            foreach (unowned var p in manifest.policies.data) {
                if (action_name in p.actions) {
                    policy = p;
                }
            }
            if (policy == null) {
                throw new ServiceError.NOT_ALLOWED ("%s has no such action", app_id);
            }
            yield allow (manifest, policy, (string) sender, uid);
            var context = Runner.caller (manager.paths, app_id, uid);
            status = yield Steps.run (manager.paths, manifest, action, context,
                                      new HashTable<string, string> (str_hash, str_equal), null, out output);
        }

        private async void mounts (string verb, uint uid) throws Error {
            string output;
            if ((yield run ({ manager.paths.mount_program, verb, uid.to_string () }, out output)) != 0) {
                throw new ServiceError.FAILED ("%s", output.strip ());
            }
            mounts_changed (uid);
        }

        /* A person's agent, as their session starts and ends: only ever their own folders */
        public async void mount_all (BusName sender) throws Error {
            yield require_host (sender);
            yield mounts ("mount", yield uid_of (sender));
        }

        public async void unmount_all (BusName sender) throws Error {
            yield require_host (sender);
            yield mounts ("unmount", yield uid_of (sender));
        }

        /* For a host service that only sees what is mounted after it started */
        public async void refresh_mounts (uint uid, BusName sender) throws Error {
            yield require_host (sender);
            if ((yield uid_of (sender)) != 0) {
                throw new ServiceError.NOT_ALLOWED ("Only the computer's own services may ask this");
            }
            yield mounts ("refresh", uid);
        }

        /* Whether the process `pid`, one of the asking person's, is the app this service belongs to. A sandboxed
         * service cannot look into other processes itself, and it serves nothing but its own app. */
        public async bool is_own_app (uint pid, BusName sender) throws Error {
            Manifest manifest;
            yield caller_service (sender, out manifest);
            var uid = yield uid_of (sender);
            Posix.Stat info;
            if (Posix.stat ("/proc/%u".printf (pid), out info) != 0 || info.st_uid != uid) {
                return false;
            }
            return runs_app (pid, manifest.app_id);
        }

        /* For a service's proxy, before it passes on a call: whether the calling process is the service's own app. A
         * system service is called by every person's copy; a person's service by their own. */
        public async bool admits (uint pid, BusName sender) throws Error {
            Manifest manifest;
            var service = yield caller_service (sender, out manifest);
            var uid = yield uid_of (sender);
            Posix.Stat info;
            if (Posix.stat ("/proc/%u".printf (pid), out info) != 0 || (!service.system && info.st_uid != uid)) {
                return false;
            }
            if (!runs_app (pid, manifest.app_id)) {
                return false;
            }
            // A person a parent has blocked the app for may not use its services either
            return !(yield blocked_for ((uint) info.st_uid, manifest.app_id));
        }

        /* Whether a parent's app filter (malcontent) stops the account running the app. No filter means no. */
        private async bool blocked_for (uint uid, string app_id) {
            try {
                var found = yield bus.call ("org.freedesktop.Accounts", "/org/freedesktop/Accounts",
                                            "org.freedesktop.Accounts", "FindUserById", new Variant ("(x)", (int64) uid),
                                            new VariantType ("(o)"), DBusCallFlags.NONE, -1);
                var path = found.get_child_value (0).get_string ();
                var reply = yield bus.call ("org.freedesktop.Accounts", path, "org.freedesktop.DBus.Properties", "Get",
                                            new Variant ("(ss)", "com.endlessm.ParentalControls.AppFilter", "AppFilter"),
                                            new VariantType ("(v)"), DBusCallFlags.NONE, -1);
                var filter = reply.get_child_value (0).get_variant ();
                var allow = filter.get_child_value (0).get_boolean ();
                var prefix = "app/%s/".printf (app_id);
                var listed = false;
                foreach (unowned var entry in filter.get_child_value (1).get_strv ()) {
                    if (entry.has_prefix (prefix)) {
                        listed = true;
                    }
                }
                return allow ? !listed : listed;
            } catch (Error e) {
                debug ("No app filter for %u: %s", uid, e.message);
                return false;
            }
        }

        private bool runs_app (uint pid, string app_id) {
            try {
                var key = new KeyFile ();
                key.load_from_file ("/proc/%u/root/.flatpak-info".printf (pid), KeyFileFlags.NONE);
                return manager.paths.is_app (key, app_id);
            } catch (Error e) {
                return false;
            }
        }

        /* Takes back a boot action that has not run yet */
        public async bool cancel_action (string action_name, BusName sender) throws Error {
            Manifest manifest;
            var service = yield caller_service (sender, out manifest);
            if (manifest.policy_allowing (service, action_name) == null) {
                throw new ServiceError.NOT_ALLOWED ("%s may not cancel %s", service.name, action_name);
            }
            var uid = yield uid_of (sender);
            return Runner.cancel (manager.paths, manifest.app_id, action_name, uid);
        }

        /* What the calling person, and the computer, let apps keep: JSON, one object each. An empty `policy` is what
         * installing the app for the computer was approved with. */
        public async string list_grants (BusName sender) throws Error {
            yield require_host (sender);
            var uid = yield uid_of (sender);
            var builder = new Json.Builder ();
            builder.begin_array ();
            manager.approvals.each_grant (uid, (app_id, policy_name, time) => {
                var manifest = manager.manifest (app_id);
                var policy = manifest != null ? manifest.policy (policy_name) : null;
                if (policy == null) {
                    return;
                }
                builder.begin_object ();
                builder.set_member_name ("app").add_string_value (app_id);
                builder.set_member_name ("app-name").add_string_value (app_name (app_id));
                builder.set_member_name ("policy").add_string_value (policy_name);
                builder.set_member_name ("computer").add_boolean_value (false);
                builder.set_member_name ("name").add_string_value (policy.title);
                builder.set_member_name ("description").add_string_value (policy.description);
                builder.set_member_name ("time").add_int_value (time);
                add_capabilities (builder, policy.capabilities);
                builder.end_object ();
            });
            foreach (unowned var app_id in manager.approvals.machine_apps ()) {
                var manifest = manager.manifest (app_id);
                if (manifest == null || manager.approvals.machine (app_id).machine.length == 0) {
                    continue;
                }
                var held = new GenericSet<string> (str_hash, str_equal);
                string[] capabilities = {};
                foreach (unowned var s in manifest.services.data) {
                    foreach (unowned var cap in s.capabilities) {
                        if (held.add (cap)) {
                            capabilities += cap;
                        }
                    }
                }
                foreach (unowned var a in manifest.actions.data) {
                    foreach (unowned var cap in a.capabilities) {
                        if (held.add (cap)) {
                            capabilities += cap;
                        }
                    }
                }
                builder.begin_object ();
                builder.set_member_name ("app").add_string_value (app_id);
                builder.set_member_name ("app-name").add_string_value (app_name (app_id));
                builder.set_member_name ("policy").add_string_value ("");
                builder.set_member_name ("computer").add_boolean_value (true);
                builder.set_member_name ("name").add_string_value ("");
                builder.set_member_name ("description").add_string_value ("");
                builder.set_member_name ("time").add_int_value (0);
                add_capabilities (builder, capabilities);
                builder.end_object ();
            }
            foreach (unowned var app_id in manager.with_features ()) {
                foreach (unowned var feature in manager.manifest (app_id).features ()) {
                    if (!manager.approvals.allows (app_id, uid, feature)) {
                        continue;
                    }
                    builder.begin_object ();
                    builder.set_member_name ("app").add_string_value (app_id);
                    builder.set_member_name ("app-name").add_string_value (app_name (app_id));
                    builder.set_member_name ("policy").add_string_value ("feature:" + feature);
                    builder.set_member_name ("computer").add_boolean_value (false);
                    builder.set_member_name ("system").add_boolean_value (true);
                    builder.set_member_name ("name").add_string_value (feature_title (feature));
                    builder.set_member_name ("description").add_string_value (feature_detail (feature));
                    builder.set_member_name ("time").add_int_value (0);
                    add_capabilities (builder, {});
                    builder.end_object ();
                }
            }
            builder.end_array ();
            return Json.to_string (builder.get_root (), false);
        }

        private static void add_capabilities (Json.Builder builder, string[] capabilities) {
            builder.set_member_name ("capabilities").begin_array ();
            foreach (unowned var cap in capabilities) {
                builder.begin_object ();
                builder.set_member_name ("id").add_string_value (cap);
                builder.set_member_name ("words").add_string_value (capability_words (cap));
                builder.end_object ();
            }
            builder.end_array ();
        }

        /* Takes back one of those, so that it is asked about again. One's own needs no password; the computer's needs
         * an administrator. */
        public async void revoke_grant (string app_id, string policy_name, BusName sender) throws Error {
            yield require_host (sender);
            var uid = yield uid_of (sender);
            if (!GLib.Application.id_is_valid (app_id)) {
                throw new ServiceError.FAILED ("No services for %s", app_id);
            }
            var manifest = manager.manifest (app_id);
            if (policy_name == "") {
                if (!(yield authorized (sender, "com.oculusdesktop.appservices.approve-machine"))) {
                    throw new ServiceError.NOT_ALLOWED ("Not authorized");
                }
                manager.approvals.forget (app_id);
                Runner.forget_queued (manager.paths, app_id);
                manager.stamp (app_id);
                yield manager.reconcile ();
                approvals_changed ();
                return;
            }
            if (policy_name.has_prefix ("feature:")) {
                var feature = policy_name.substring ("feature:".length);
                if (feature in FEATURES) {
                    manager.approvals.turn_off (app_id, uid, feature);
                }
                return;
            }
            if (!manager.approvals.revoke (app_id, uid, policy_name)) {
                return;
            }
            var policy = manifest != null ? manifest.policy (policy_name) : null;
            if (policy != null) {
                foreach (unowned var action in policy.actions) {
                    Runner.cancel (manager.paths, app_id, action, uid);
                }
            }
        }

        /* What the calling person would be approving: the facts as JSON, and what is still missing */
        public async void review (string app_id, BusName sender, out string facts_json, out string[] machine,
                                  out string[] personal) throws Error {
            yield require_host (sender);
            var uid = yield uid_of (sender);
            var manifest = GLib.Application.id_is_valid (app_id) ? manager.offered (app_id) : null;
            if (manifest == null) {
                throw new ServiceError.FAILED ("No services for %s", app_id);
            }
            var access = Access.of (manifest);
            machine = manager.approvals.missing_machine (app_id, access);
            personal = manager.approvals.missing_personal (app_id, uid, access);
            facts_json = marked (manifest, uid);
        }

        /* Lines are marked only for a version being held back, not for someone allowing what is installed */
        private string marked (Manifest manifest, uint uid) throws Error {
            var access = Access.of (manifest);
            var installed = manager.manifest (manifest.app_id);
            if (installed == null || Access.of (installed).digest () == access.digest ()) {
                return facts (manifest);
            }
            string[] missing = {};
            foreach (unowned var grant in manager.approvals.missing_machine (manifest.app_id, access)) {
                missing += grant;
            }
            foreach (unowned var grant in manager.approvals.missing_personal (manifest.app_id, uid, access)) {
                missing += grant;
            }
            return marked_facts (manifest, missing, manager.approvals.machine (manifest.app_id),
                                 manager.approvals.user (manifest.app_id, uid));
        }

        /* For the family service, to show a parent what an update adds for the child's account */
        public async string review_for (string app_id, uint user, BusName sender) throws Error {
            yield require_host (sender);
            if ((yield uid_of (sender)) != 0) {
                throw new ServiceError.NOT_ALLOWED ("Only the family service may ask this");
            }
            var manifest = GLib.Application.id_is_valid (app_id) ? manager.offered (app_id) : null;
            if (manifest == null) {
                throw new ServiceError.FAILED ("No services for %s", app_id);
            }
            return marked (manifest, user);
        }

        /* Approves what `review` showed, and only that. An app with machine access needs an administrator (or a
         * parent, whose password the same prompt asks for on a supervised account). */
        public async void approve (string app_id, string digest, BusName sender) throws Error {
            yield require_host (sender);
            var uid = yield uid_of (sender);
            var manifest = GLib.Application.id_is_valid (app_id) ? manager.offered (app_id) : null;
            if (manifest == null || Access.of (manifest).digest () != digest) {
                throw new ServiceError.FAILED ("The app has changed since this was shown");
            }
            var access = Access.of (manifest);
            var machine = manager.approvals.missing_machine (app_id, access).length > 0;
            var action = machine ? "com.oculusdesktop.appservices.approve-machine"
                                 : "com.oculusdesktop.appservices.approve-personal";
            var allowed = yield authorized (sender, action);
            if (!allowed) {
                throw new ServiceError.NOT_ALLOWED ("Not authorized");
            }
            manager.settle (app_id);
            if (machine) {
                manager.approvals.approve_machine (app_id, access);
            }
            if (uid >= 1000) {
                manager.approvals.approve_user (app_id, uid, access);
            }
            // Saying yes again turns back on what the person had turned off
            foreach (unowned var feature in manifest.features ()) {
                if (uid >= 1000) {
                    manager.approvals.allow_feature (app_id, uid, feature);
                }
            }
            manager.stamp (app_id);
            approvals_changed ();
            manager.reconcile.begin ();
        }

        /* For the family service, when a parent has answered: the same approval as `approve`, recorded for the
         * child's account. Only for what `digest` stands for. Root could write the records itself. */
        public async void approve_for (string app_id, string digest, uint user, BusName sender) throws Error {
            yield require_host (sender);
            if ((yield uid_of (sender)) != 0) {
                throw new ServiceError.NOT_ALLOWED ("Only the family service may ask this");
            }
            var manifest = GLib.Application.id_is_valid (app_id) ? manager.offered (app_id) : null;
            if (manifest == null || Access.of (manifest).digest () != digest) {
                throw new ServiceError.FAILED ("The app has changed since this was shown");
            }
            var access = Access.of (manifest);
            manager.settle (app_id);
            manager.approvals.approve_machine (app_id, access);
            if (user >= 1000) {
                manager.approvals.approve_user (app_id, user, access);
            }
            // A parent's yes lifts what a parent had turned off
            foreach (unowned var feature in manifest.features ()) {
                if (user >= 1000) {
                    manager.approvals.block (app_id, user, feature, false);
                    manager.approvals.allow_feature (app_id, user, feature);
                }
            }
            manager.stamp (app_id);
            approvals_changed ();
            manager.reconcile.begin ();
        }

        /* Asked by Flatpak before it deploys a version: may this policy go in? Holding one keeps it for review. */
        public async bool check_deploy (string app_id, string policy, BusName sender) throws Error {
            yield require_host (sender);
            // Only Flatpak itself: what is held here is what people are then asked to approve
            var uid = yield uid_of (sender);
            var manifest = Manifest.parse (app_id, policy);
            var access = Access.of (manifest);
            // What this computer can't run is not put on it, however it was asked for
            var lacking = Platform.current (manager.paths.os_release).assess (manifest);
            if (lacking.length > 0) {
                throw new ServiceError.FAILED ("%s can't be installed: this computer doesn't have %s", app_id,
                                               string.joinv (", ", lacking));
            }
            var refused = manager.paths.unoffered (manifest);
            if (refused.length > 0) {
                throw new ServiceError.FAILED ("%s can't be installed: this computer doesn't offer %s", app_id,
                                               string.joinv (", ", refused));
            }
            // Flatpak installing for one person runs as them
            if (uid != 0) {
                throw new ServiceError.FAILED ("%s installs services, so it has to be installed for everyone, "
                                               + "from Software", app_id);
            }
            manager.settle (app_id);
            var ok = manager.approvals.missing_machine (app_id, access).length == 0;
            // A wider personal part waits for one of the people who use the app
            if (ok && access.personal.length > 0) {
                var users = 0;
                var covered = false;
                foreach (var other in manager.approvals.users ()) {
                    if (manager.approvals.user (app_id, other).personal.length > 0) {
                        users++;
                        covered = covered || manager.approvals.missing_personal (app_id, other, access).length == 0;
                    }
                }
                ok = covered || (users == 0 && access.machine.length > 0);
            }
            if (ok) {
                FileUtils.unlink (manager.paths.pending (app_id));
            } else {
                DirUtils.create_with_parents (Path.get_dirname (manager.paths.pending (app_id)), 0755);
                FileUtils.set_contents (manager.paths.pending (app_id), policy);
            }
            return ok;
        }

        /* JSON: the schedules of an app's system services. When things run is no secret. */
        public async string list_schedules (string app_id, BusName sender) throws Error {
            yield require_host (sender);
            var manifest = GLib.Application.id_is_valid (app_id) ? manager.manifest (app_id) : null;
            if (manifest == null) {
                throw new ServiceError.FAILED ("No services for %s", app_id);
            }
            var builder = new Json.Builder ();
            builder.begin_array ();
            foreach (unowned var t in timings (manifest, manager.paths.saved_schedules (app_id), true)) {
                builder.begin_object ();
                builder.set_member_name ("service").add_string_value (t.service);
                builder.set_member_name ("schedule").add_string_value (t.schedule);
                builder.set_member_name ("enabled").add_boolean_value (t.enabled);
                builder.set_member_name ("system").add_boolean_value (true);
                builder.set_member_name ("OnCalendar").begin_array ();
                foreach (unowned var value in t.on_calendar) {
                    builder.add_string_value (value);
                }
                builder.end_array ().set_member_name ("Cron").begin_array ();
                foreach (unowned var value in t.cron) {
                    builder.add_string_value (value);
                }
                builder.end_array ().set_member_name ("AfterStart").begin_array ();
                foreach (unowned var value in t.after_start) {
                    builder.add_string_value (value);
                }
                builder.end_array ().end_object ();
            }
            builder.end_array ();
            return Json.to_string (builder.get_root (), false);
        }

        /* The system timer service `name` of an approved app, and a schedule of it that may be changed */
        private Manifest changeable (string app_id, string name, string schedule) throws Error {
            var manifest = GLib.Application.id_is_valid (app_id) ? manager.manifest (app_id) : null;
            var service = manifest != null ? manifest.service (name) : null;
            if (service == null || !service.system || !service.has_activation ("timer")) {
                throw new ServiceError.FAILED ("No timer activated system service %s", name);
            }
            if (manager.approvals.missing_machine (app_id, Access.of (manifest)).length > 0) {
                throw new ServiceError.NOT_ALLOWED ("Not approved");
            }
            if (!Regex.match_simple ("^[a-z][a-z0-9-]{0,31}$", schedule)) {
                throw new ServiceError.FAILED ("Bad schedule name");
            }
            foreach (unowned var t in manifest.timers.data) {
                if (t.service == name && t.schedule == schedule && !t.user_editable) {
                    throw new ServiceError.NOT_ALLOWED ("This schedule cannot be changed");
                }
            }
            return manifest;
        }

        private async void save_schedule (string app_id, string service, KeyFile file, string sender)
            throws Error {
            if (!yield authorized (sender, "%s.schedule.%s".printf (app_id, service))) {
                throw new ServiceError.NOT_ALLOWED ("Not authorized");
            }
            DirUtils.create_with_parents (Path.get_dirname (manager.paths.schedules (app_id)), 0755);
            file.save_to_file (manager.paths.schedules (app_id));
            yield manager.reconcile ();
        }

        /* A system timer is for the whole computer, so polkit asks as the service's ScheduleAuth says */
        public async void set_schedule (string app_id, string service, string schedule, string[] on_calendar,
                                        string[] cron, string[] after_start, bool enabled, BusName sender)
            throws Error {
            yield require_host (sender);
            changeable (app_id, service, schedule);
            Schedule.check (on_calendar, cron, after_start);
            yield check_frequency (on_calendar, cron);
            if (enabled && on_calendar.length + cron.length + after_start.length == 0) {
                throw new ServiceError.FAILED ("A schedule that is on needs a time");
            }
            var file = manager.paths.saved_schedules (app_id);
            var group = service + "." + schedule;
            if (!file.has_group (group) && file.get_groups ().length >= Schedule.MAX_SCHEDULES) {
                throw new ServiceError.FAILED ("Too many schedules");
            }
            file.set_string_list (group, "OnCalendar", on_calendar);
            file.set_string_list (group, "Cron", cron);
            file.set_string_list (group, "AfterStart", after_start);
            file.set_boolean (group, "Enabled", enabled);
            if (file.has_key (group, "Removed")) {
                file.remove_key (group, "Removed");
            }
            yield save_schedule (app_id, service, file, sender);
        }

        public async void remove_schedule (string app_id, string service, string schedule, BusName sender)
            throws Error {
            yield require_host (sender);
            changeable (app_id, service, schedule);
            var file = manager.paths.saved_schedules (app_id);
            file.set_boolean (service + "." + schedule, "Removed", true);
            yield save_schedule (app_id, service, file, sender);
        }

        public async void reconcile (BusName sender) throws Error {
            yield require_host (sender);
            yield manager.reconcile ();
        }
    }
}
