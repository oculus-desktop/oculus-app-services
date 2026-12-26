/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

/* What an app asks to be able to do, as a set of small grants. An approval records that set. A new version is within
 * the approval when its grants are a subset of it, so narrower never asks and anything wider always does.
 *
 * "machine" grants (root actions, system services) are approved once by an administrator; "personal" grants (what runs
 * as the user) by each user themselves. */
namespace AppServices {
    private const string ACTIVE_ONLY = ":active-only";
    private const string REMOTE = ":remote";

    public class Access : Object {
        public GenericSet<string> machine = new GenericSet<string> (str_hash, str_equal);
        public GenericSet<string> personal = new GenericSet<string> (str_hash, str_equal);

        public static Access of (Manifest manifest) {
            var access = new Access ();
            var root_actions = new GenericSet<string> (str_hash, str_equal);
            foreach (unowned var a in manifest.actions.data) {
                if (!a.as_caller) {
                    root_actions.add (a.name);
                }
            }

            foreach (unowned var feature in manifest.features ()) {
                access.personal.add ("feature:" + feature);
            }

            foreach (unowned var s in manifest.services.data) {
                unowned var set = s.system ? access.machine : access.personal;
                var id = "service:" + s.name;
                set.add ("%s:%s".printf (id, s.system ? "system" : "user"));
                foreach (unowned var kind in s.activation) {
                    set.add ("%s:activation:%s".printf (id, kind));
                }
                if (s.home != "none") {
                    set.add (id + ":home:read-only");
                    if (s.home == "read-write") {
                        set.add (id + ":home:read-write");
                    }
                }
                // Only what is weaker than the default counts, stronger holding less
                for (var level = 1; s.schedule_auth != Manifest.AUTHS[0] && level < Manifest.AUTHS.length; level++) {
                    set.add ("%s:schedule-auth:%s".printf (id, Manifest.AUTHS[level]));
                    if (Manifest.AUTHS[level] == s.schedule_auth) {
                        break;
                    }
                }
                if (s.network) {
                    set.add (id + ":network");
                }
                foreach (unowned var name in s.talk) {
                    set.add ("%s:talk:%s".printf (id, name));
                }
                foreach (unowned var name in s.system_talk) {
                    set.add ("%s:system-talk:%s".printf (id, name));
                }
                foreach (unowned var address in s.listen_stream) {
                    set.add ("%s:listen:%s".printf (id, address));
                }
                foreach (unowned var address in s.listen_datagram) {
                    set.add ("%s:listen-datagram:%s".printf (id, address));
                }
                foreach (unowned var name in s.policies) {
                    set.add ("%s:policy:%s".printf (id, name));
                }
                foreach (unowned var name in s.devices) {
                    set.add ("%s:devices:%s".printf (id, name));
                }
                if (s.uses != "") {
                    set.add ("%s:uses:%s".printf (id, s.uses));
                }
                if (s.session_audio) {
                    set.add (id + ":session:audio");
                }
                foreach (unowned var entry in s.paths) {
                    var path = entry.substring (0, entry.length - 3);
                    set.add ("%s:path:%s:ro".printf (id, path));
                    if (entry.has_suffix (":rw")) {
                        set.add ("%s:path:%s:rw".printf (id, path));
                    }
                }
                foreach (unowned var cap in s.capabilities) {
                    set.add ("%s:capability:%s".printf (id, cap));
                }
            }

            // Every ID is its own grant: a block of lights must not become a keyboard without asking
            foreach (unowned var d in manifest.devices.data) {
                var id = "devices:" + d.name;
                access.machine.add ("%s:description:%s".printf (id, d.description_raw));
                if (d.hid.length > 0) {
                    access.machine.add (id + ":hid");
                }
                if (d.usb.length > 0) {
                    access.machine.add (id + ":usb");
                }
                foreach (unowned var device in d.hid) {
                    access.machine.add ("%s:hid:%s".printf (id, device));
                }
                foreach (unowned var device in d.usb) {
                    access.machine.add ("%s:usb:%s".printf (id, device));
                }
                foreach (unowned var bus in d.buses) {
                    access.machine.add ("%s:bus:%s".printf (id, bus));
                }
            }

            foreach (unowned var p in manifest.policies.data) {
                var root = false;
                foreach (unowned var name in p.actions) {
                    root = root || root_actions.contains (name);
                }
                unowned var set = root ? access.machine : access.personal;
                var id = "policy:" + p.name;
                set.add ("%s:description:%s".printf (id, p.description_raw));
                // A restriction: see `beyond`
                set.add (id + (p.active_only ? ACTIVE_ONLY : REMOTE));
                // Weaker authentication holds every grant a stronger one does, and more
                for (var level = 0; level < Manifest.AUTHS.length; level++) {
                    set.add ("%s:auth:%s".printf (id, Manifest.AUTHS[level]));
                    if (Manifest.AUTHS[level] == p.auth) {
                        break;
                    }
                }
                foreach (unowned var name in p.actions) {
                    set.add ("%s:action:%s".printf (id, name));
                }
                if (p.title_raw != "") {
                    set.add ("%s:name:%s".printf (id, p.title_raw));
                }
                if (p.persist) {
                    set.add (id + ":persist");
                }
                foreach (unowned var cap in p.capabilities) {
                    set.add ("%s:capability:%s".printf (id, cap));
                }
            }

            foreach (unowned var a in manifest.actions.data) {
                unowned var set = a.as_caller ? access.personal : access.machine;
                var id = "action:" + a.name;
                foreach (unowned var unit in a.stops) {
                    set.add ("%s:stops:%s".printf (id, unit));
                }
                foreach (unowned var unit in a.starts) {
                    set.add ("%s:starts:%s".printf (id, unit));
                }
                foreach (unowned var extension in a.extensions) {
                    set.add ("%s:extension:%s".printf (id, extension));
                }
                if (a.sysext != "") {
                    set.add ("%s:sysext:%s".printf (id, a.sysext));
                }
                if (a.owns != "") {
                    set.add ("%s:owns:%s".printf (id, a.owns));
                }
                if (a.mount != "") {
                    set.add ("%s:mount:%s".printf (id, a.mount));
                    set.add ("%s:owner:%s".printf (id, a.owner));
                }
                if (a.is_helper ()) {
                    set.add ("%s:helper:%s".printf (id, a.helper));
                    set.add ("%s:arguments:%s".printf (id, words (a.arguments)));
                } else if (a.command.length > 0) {
                    set.add ("%s:command:%s".printf (id, words (a.command)));
                }
                foreach (unowned var cap in a.capabilities) {
                    set.add ("%s:capability:%s".printf (id, cap));
                }
                foreach (unowned var path in a.write) {
                    set.add ("%s:write:%s".printf (id, path));
                }
                foreach (unowned var path in a.read) {
                    set.add ("%s:read:%s".printf (id, path));
                }
                foreach (unowned var name in a.then) {
                    set.add ("%s:then:%s".printf (id, name));
                }
                if (a.on_launch) {
                    set.add (id + ":on-launch");
                }
                if (a.root_user) {
                    set.add (id + ":root-user");
                }
                if (!a.as_caller) {
                    set.add (id + ":as-root");
                }
                if (a.host_mounts) {
                    set.add (id + ":host-mounts");
                }
                set.add ("%s:when:%s".printf (id, a.when));
            }
            return access;
        }

        /* The part of an app's access that running under one policy uses */
        public static string[] of_policy (Manifest manifest, Policy policy) {
            var all = of (manifest);
            string[] prefixes = { "policy:%s:".printf (policy.name) };
            foreach (unowned var name in policy.actions) {
                prefixes += "action:%s:".printf (name);
            }
            string[] result = {};
            foreach (var list in new GenericSet<string>[] { all.machine, all.personal }) {
                list.foreach ((item) => {
                    foreach (unowned var prefix in prefixes) {
                        if (item.has_prefix (prefix)) {
                            result += item;
                        }
                    }
                });
            }
            return result;
        }

        /* A space inside one is marked, so that different lists never make the same grant */
        private static string words (string[] list) {
            string[] escaped = {};
            foreach (unowned var word in list) {
                escaped += word.replace ("\\", "\\\\").replace (" ", "\\ ");
            }
            return string.joinv (" ", escaped);
        }

        private static string[] sorted (GenericSet<string> set) {
            var items = new GenericArray<string> ();
            set.foreach ((item) => items.add (item));
            items.sort (strcmp);
            string[] result = {};
            foreach (unowned var item in items.data) {
                result += item;
            }
            return result;
        }

        public string[] machine_grants () {
            return sorted (machine);
        }

        public string[] personal_grants () {
            return sorted (personal);
        }

        /* What `wanted` holds that `approved` doesn't */
        public static string[] beyond (GenericSet<string> wanted, GenericSet<string> approved) {
            string[] result = {};
            foreach (unowned var item in sorted (wanted)) {
                if (item.has_suffix (ACTIVE_ONLY)) {
                    // Asks for less
                    continue;
                }
                // Use over the network only counts against an approval that ruled it out, so that approvals given
                // before there was such a limit stay good
                if (item.has_suffix (REMOTE)
                    && !approved.contains (item.substring (0, item.length - REMOTE.length) + ACTIVE_ONLY)) {
                    continue;
                }
                if (!approved.contains (item)) {
                    result += item;
                }
            }
            return result;
        }

        /* Ties an approval to exactly what was shown */
        public string digest () {
            var text = new StringBuilder ();
            foreach (unowned var item in machine_grants ()) {
                text.append_printf ("machine %s\n", item);
            }
            foreach (unowned var item in personal_grants ()) {
                text.append_printf ("personal %s\n", item);
            }
            return Checksum.compute_for_string (ChecksumType.SHA256, text.str);
        }

        public string to_record () {
            var builder = new Json.Builder ();
            builder.begin_object ();
            builder.set_member_name ("machine").begin_array ();
            foreach (unowned var item in machine_grants ()) {
                builder.add_string_value (item);
            }
            builder.end_array ();
            builder.set_member_name ("personal").begin_array ();
            foreach (unowned var item in personal_grants ()) {
                builder.add_string_value (item);
            }
            builder.end_array ().end_object ();
            return Json.to_string (builder.get_root (), false);
        }

        public static Access from_record (string text) throws Error {
            var root = Json.from_string (text).get_object ();
            var access = new Access ();
            foreach (var element in root.get_array_member ("machine").get_elements ()) {
                access.machine.add (element.get_string ());
            }
            foreach (var element in root.get_array_member ("personal").get_elements ()) {
                access.personal.add (element.get_string ());
            }
            return access;
        }
    }
}
