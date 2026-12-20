/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

/* com.oculusdesktop.AppServices on the system bus. Who is asking is always read from the connection: an app's service
 * is known by the unit its process is in, a person by their uid. */
namespace AppServices {
    [DBus (name = "com.oculusdesktop.AppServices.Error")]
    public errordomain ServiceError {
        NOT_ALLOWED,
        FAILED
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

        /* The service's name may hold "-", so it is matched against the manifest rather than split blindly */
        private async AppServices.Service caller_service (string sender, out Manifest manifest) throws Error {
            string cgroup;
            var pid = yield pid_of (sender);
            FileUtils.get_contents ("/proc/%u/cgroup".printf (pid), out cgroup);
            var line = cgroup.strip ();
            var caller = yield uid_of (sender);
            var unit = Path.get_basename (line);
            if (unit.has_prefix ("oas-") && unit.has_suffix ("-proxy.service")) {
                var name = unit.substring (4, unit.length - 4 - "-proxy.service".length);
                if (name.has_suffix ("-task")) {
                    name = name.substring (0, name.length - 5);
                }
                for (var dash = name.index_of ("-"); dash > 0; dash = name.index_of ("-", dash + 1)) {
                    var found = manager.manifest (name.substring (0, dash));
                    var service = found != null ? found.service (name.substring (dash + 1)) : null;
                    if (service != null) {
                        // A system service's unit is under system.slice, a user's is not
                        if (service.system != line.contains ("/system.slice/")) {
                            break;
                        }
                        manifest = found;
                        return service;
                    }
                }
            }
            throw new ServiceError.NOT_ALLOWED ("Only an app's service may ask this");
        }

        private async bool authorized (string subject_name, string action_id) throws Error {
            var subject = new VariantBuilder (new VariantType ("a{sv}"));
            subject.add ("{sv}", "name", new Variant.string (subject_name));
            var reply = yield bus.call ("org.freedesktop.PolicyKit1", "/org/freedesktop/PolicyKit1/Authority",
                                        "org.freedesktop.PolicyKit1.Authority", "CheckAuthorization",
                                        new Variant ("((sa{sv})sa{ss}us)", "system-bus-name", subject, action_id,
                                                     null, 1, ""),
                                        new VariantType ("((bba{ss}))"), DBusCallFlags.NONE, int.MAX);
            bool allowed;
            reply.get_child_value (0).get_child (0, "b", out allowed);
            return allowed;
        }

        /* Whether `on_behalf`, a bus name, is the app of the calling system service: its account. */
        private async uint app_caller (AppServices.Service service, Manifest manifest, string on_behalf)
            throws Error {
            var behalf_pid = yield pid_of (on_behalf);
            var info = "/proc/%u/root/.flatpak-info".printf (behalf_pid);
            var key = new KeyFile ();
            key.load_from_file (info, KeyFileFlags.NONE);
            if (!service.system || key.get_string ("Application", "name") != manifest.app_id) {
                throw new ServiceError.NOT_ALLOWED ("Not this app's caller");
            }
            return yield uid_of (on_behalf);
        }

        /* Approval and polkit, for `subject` doing what `policy` guards */
        private async void allow (Manifest manifest, Policy policy, string subject, uint uid) throws Error {
            var access = Access.of (manifest);
            if (manager.approvals.missing_machine (manifest.app_id, access).length > 0
                || (uid >= 1000 && manager.approvals.missing_personal (manifest.app_id, uid, access).length > 0)) {
                throw new ServiceError.NOT_ALLOWED ("Not approved");
            }
            var allowed = yield authorized (subject, "%s.%s".printf (manifest.app_id, policy.name));
            if (!allowed) {
                throw new ServiceError.NOT_ALLOWED ("Not authorized");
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
            var service = yield caller_service (sender, out manifest);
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
            yield allow (manifest, policy, subject, uid);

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

        private async void mounts (string verb, uint uid) throws Error {
            string output;
            if ((yield run ({ manager.paths.mount_program, verb, uid.to_string () }, out output)) != 0) {
                throw new ServiceError.FAILED ("%s", output.strip ());
            }
            mounts_changed (uid);
        }

        /* A person's agent, as their session starts and ends: only ever their own folders */
        public async void mount_all (BusName sender) throws Error {
            yield mounts ("mount", yield uid_of (sender));
        }

        public async void unmount_all (BusName sender) throws Error {
            yield mounts ("unmount", yield uid_of (sender));
        }

        /* For a host service that only sees what is mounted after it started */
        public async void refresh_mounts (uint uid, BusName sender) throws Error {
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
            try {
                var key = new KeyFile ();
                key.load_from_file ("/proc/%u/root/.flatpak-info".printf (pid), KeyFileFlags.NONE);
                return key.get_string ("Application", "name") == manifest.app_id;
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

        /* What the calling person would be approving: the facts as JSON, and what is still missing */
        public async void review (string app_id, BusName sender, out string facts_json, out string[] machine,
                                  out string[] personal) throws Error {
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
            approvals_changed ();
            manager.reconcile.begin ();
        }

        /* For the family service, when a parent has answered: the same approval as `approve`, recorded for the
         * child's account. Only for what `digest` stands for. Root could write the records itself. */
        public async void approve_for (string app_id, string digest, uint user, BusName sender) throws Error {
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
            approvals_changed ();
            manager.reconcile.begin ();
        }

        /* Asked by Flatpak before it deploys a version: may this policy go in? Holding one keeps it for review. */
        public async bool check_deploy (string app_id, string policy, BusName sender) throws Error {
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
        public async string list_schedules (string app_id) throws Error {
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
            changeable (app_id, service, schedule);
            var file = manager.paths.saved_schedules (app_id);
            file.set_boolean (service + "." + schedule, "Removed", true);
            yield save_schedule (app_id, service, file, sender);
        }

        public async void reconcile () throws Error {
            yield manager.reconcile ();
        }
    }
}
