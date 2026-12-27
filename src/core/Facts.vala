/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

/* What a person is told before approving. The descriptions are the app's; every other line is worked out here from
 * what the policy actually allows, so an app cannot word it away. Goes into the AppStream data, Software and the
 * parent's request as JSON; they turn it into translated text. */
namespace AppServices {
    /* What a capability lets whoever holds it do, in the computer's words rather than the app's */
    public string capability_words (string capability) {
        switch (capability) {
        case "CAP_SYS_ADMIN":
            return "Do anything an administrator can";
        case "CAP_SETUID":
        case "CAP_SETGID":
            return "Act as any account, including the administrator";
        case "CAP_DAC_OVERRIDE":
            return "Change files in its folders, whoever they belong to";
        case "CAP_DAC_READ_SEARCH":
            return "Read files in its folders, whoever they belong to";
        case "CAP_CHOWN":
            return "Change who owns files in its folders";
        case "CAP_FOWNER":
            return "Change the permissions of files in its folders";
        case "CAP_NET_ADMIN":
            return "Change how the computer connects to networks";
        case "CAP_NET_BIND_SERVICE":
            return "Offer services on the network";
        default:
            return "Use a system capability";
        }
    }

    /* What a password prompt says before something runs under `policy`, for agents that show only text */
    public string grant_message (string app_name, Manifest manifest, Policy policy) {
        var text = new StringBuilder ();
        text.append_printf ("%s asks for access.\n\nThe app says: %s. %s", app_name,
                            policy.title != "" ? policy.title : policy.name, policy.description);
        if (policy.capabilities.length > 0) {
            text.append ("\n\nIt will be able to:");
            foreach (unowned var cap in policy.capabilities) {
                text.append_printf ("\n• %s (%s)", capability_words (cap), cap);
            }
        }
        foreach (unowned var name in policy.actions) {
            var a = manifest.action (name);
            if (a == null) {
                continue;
            }
            foreach (unowned var path in a.write) {
                var line = "\n• Change " + folder_words (path);
                if (!text.str.contains (line)) {
                    text.append (line);
                }
            }
            foreach (unowned var path in a.read) {
                var line = "\n• Read " + folder_words (path);
                if (!text.str.contains (line)) {
                    text.append (line);
                }
            }
        }
        if (policy.persist) {
            text.append ("\n\nThis app will keep this access and won't ask again until you remove it in "
                         + "Security & Privacy.");
        }
        // polkit would fill in $(…) from the details
        return text.str.replace ("$(", "$ (");
    }

    private string folder_words (string path) {
        switch (path) {
        case "{store}":
            return "its own stored files";
        case "{caller.home}":
            return "your home folder";
        default:
            return path;
        }
    }

    public string facts (Manifest manifest) {
        var access = Access.of (manifest);
        var builder = new Json.Builder ();
        builder.begin_object ();
        builder.set_member_name ("digest").add_string_value (access.digest ());
        builder.set_member_name ("needs-administrator").add_boolean_value (access.machine.length > 0);

        var helper = false;
        var command = false;
        var commands = new GenericArray<string> ();
        var writes = new GenericSet<string> (str_hash, str_equal);
        var reads = new GenericSet<string> (str_hash, str_equal);
        var mounts = false;
        var units = new GenericSet<string> (str_hash, str_equal);
        var extensions = new GenericSet<string> (str_hash, str_equal);
        var sysexts = new GenericSet<string> (str_hash, str_equal);
        var owned_folders = new GenericSet<string> (str_hash, str_equal);
        var shares = false;
        // What root actions hold, and what runs as the person outside the app's sandbox
        var held = new GenericSet<string> (str_hash, str_equal);
        var as_caller = new GenericArray<string> ();
        foreach (unowned var a in manifest.actions.data) {
            foreach (unowned var path in a.write) {
                writes.add (path);
            }
            foreach (unowned var path in a.read) {
                reads.add (path);
            }
            if (a.as_caller) {
                if (a.runs_program ()) {
                    as_caller.add (a.is_helper () ? a.helper : string.joinv (" ", a.command));
                }
                continue;
            }
            foreach (unowned var cap in a.capabilities) {
                held.add (cap);
            }
            shares = shares || a.mount != "";
            foreach (unowned var unit in a.stops) {
                units.add (unit);
            }
            foreach (unowned var unit in a.starts) {
                units.add (unit);
            }
            foreach (unowned var extension in a.extensions) {
                extensions.add (extension);
            }
            if (a.sysext != "") {
                sysexts.add (a.sysext);
            }
            if (a.owns != "") {
                owned_folders.add (a.owns);
            }
            if (a.is_helper ()) {
                helper = true;
            } else if (a.command.length > 0) {
                command = true;
                commands.add (string.joinv (" ", a.command));
            }
            mounts = mounts || a.host_mounts;
            foreach (unowned var name in a.then) {
                command = true;
                commands.add (name);
            }
        }
        builder.set_member_name ("root-helper").add_boolean_value (helper);
        builder.set_member_name ("root-commands").add_boolean_value (command);
        builder.set_member_name ("commands").begin_array ();
        foreach (unowned var line in commands.data) {
            builder.add_string_value (line);
        }
        builder.end_array ();
        builder.set_member_name ("action-capabilities").begin_array ();
        held.foreach ((cap) => builder.add_string_value (cap));
        builder.end_array ();
        builder.set_member_name ("caller-actions").begin_array ();
        foreach (unowned var line in as_caller.data) {
            builder.add_string_value (line);
        }
        builder.end_array ();
        builder.set_member_name ("writable").begin_array ();
        writes.foreach ((path) => builder.add_string_value (path));
        builder.end_array ();
        builder.set_member_name ("readable").begin_array ();
        reads.foreach ((path) => builder.add_string_value (path));
        builder.end_array ();
        builder.set_member_name ("host-mounts").add_boolean_value (mounts);
        builder.set_member_name ("units").begin_array ();
        units.foreach ((unit) => builder.add_string_value (unit));
        builder.end_array ();
        builder.set_member_name ("extensions").begin_array ();
        extensions.foreach ((extension) => builder.add_string_value (extension));
        builder.end_array ();
        // Software added to the computer for everyone (system extensions), and the folders in /var/lib only this app writes
        builder.set_member_name ("sysexts").begin_array ();
        sysexts.foreach ((name) => builder.add_string_value (name));
        builder.end_array ();
        builder.set_member_name ("owned-folders").begin_array ();
        owned_folders.foreach ((path) => builder.add_string_value (path));
        builder.end_array ();
        builder.set_member_name ("shares-folders").add_boolean_value (shares);
        builder.set_member_name ("identify-callers").add_boolean_value (manifest.identify_callers);
        builder.set_member_name ("verify-user").add_boolean_value (manifest.verify_user);
        builder.set_member_name ("keep-secrets").add_boolean_value (manifest.keep_secrets);
        builder.set_member_name ("panel-indicator").add_boolean_value (manifest.panel_indicator);

        builder.set_member_name ("policies").begin_array ();
        foreach (unowned var p in manifest.policies.data) {
            builder.begin_object ();
            builder.set_member_name ("description").add_string_value (p.description_raw);
            builder.set_member_name ("auth").add_string_value (p.auth);
            builder.set_member_name ("name").add_string_value (p.title_raw);
            builder.set_member_name ("persist").add_boolean_value (p.persist);
            builder.set_member_name ("administrator").add_boolean_value (manifest.is_admin (p));
            builder.set_member_name ("capabilities").begin_array ();
            foreach (unowned var cap in p.capabilities) {
                builder.add_string_value (cap);
            }
            builder.end_array ();
            builder.set_member_name ("active-only").add_boolean_value (p.active_only);
            add_translations (builder, p.translations);
            builder.end_object ();
        }
        builder.end_array ();

        builder.set_member_name ("devices").begin_array ();
        foreach (unowned var d in manifest.devices.data) {
            builder.begin_object ();
            builder.set_member_name ("name").add_string_value (d.name);
            builder.set_member_name ("description").add_string_value (d.description_raw);
            add_translations (builder, d.translations);
            foreach (var entry in new string[] { "hid", "usb", "buses" }) {
                builder.set_member_name (entry).begin_array ();
                string[] items = entry == "hid" ? d.hid : (entry == "usb" ? d.usb : d.buses);
                foreach (unowned var item in items) {
                    builder.add_string_value (item);
                }
                builder.end_array ();
            }
            builder.end_object ();
        }
        builder.end_array ();

        builder.set_member_name ("services").begin_array ();
        foreach (unowned var s in manifest.services.data) {
            builder.begin_object ();
            builder.set_member_name ("name").add_string_value (s.name);
            builder.set_member_name ("system").add_boolean_value (s.system);
            builder.set_member_name ("home").add_string_value (s.home);
            builder.set_member_name ("network").add_boolean_value (s.network);
            builder.set_member_name ("open-schedule").add_boolean_value (s.schedule_auth != Manifest.AUTHS[0]);
            foreach (var entry in new string[] { "activation", "talk", "system-talk", "listen" }) {
                builder.set_member_name (entry).begin_array ();
                string[] items = s.activation;
                if (entry == "talk") {
                    items = s.talk;
                } else if (entry == "system-talk") {
                    items = s.system_talk;
                } else if (entry == "listen") {
                    items = s.listen_stream;
                    foreach (unowned var address in s.listen_datagram) {
                        items += address;
                    }
                }
                foreach (unowned var item in items) {
                    builder.add_string_value (item);
                }
                builder.end_array ();
            }
            builder.set_member_name ("uses").add_string_value (s.uses);
            builder.set_member_name ("session-audio").add_boolean_value (s.session_audio);
            foreach (var entry in new string[] { "devices", "paths", "capabilities" }) {
                builder.set_member_name (entry).begin_array ();
                string[] items = entry == "devices" ? s.devices : (entry == "paths" ? s.paths : s.capabilities);
                foreach (unowned var item in items) {
                    builder.add_string_value (item);
                }
                builder.end_array ();
            }
            builder.set_member_name ("required").add_boolean_value (s.required);
            builder.set_member_name ("min-platform").add_string_value (s.min_platform);
            builder.set_member_name ("needs-libraries").begin_array ();
            foreach (unowned var item in s.needs_libraries) {
                builder.add_string_value (item);
            }
            builder.end_array ();
            builder.set_member_name ("needs-programs").begin_array ();
            foreach (unowned var item in manifest.programs_needed (s)) {
                builder.add_string_value (item);
            }
            builder.end_array ();
            builder.end_object ();
        }
        builder.end_array ().end_object ();
        return Json.to_string (builder.get_root (), false);
    }

    private void add_translations (Json.Builder builder, HashTable<string, string> translations) {
        if (translations.length == 0) {
            return;
        }
        var languages = new GenericArray<string> ();
        translations.foreach ((language, text) => languages.add (language));
        languages.sort (strcmp);
        builder.set_member_name ("translations").begin_object ();
        foreach (unowned var language in languages.data) {
            builder.set_member_name (language).add_string_value (translations[language]);
        }
        builder.end_object ();
    }

    private bool any (GenericSet<string> set, string prefix, string suffix = "") {
        var found = false;
        set.foreach ((item) => found = found || (item.has_prefix (prefix) && item.has_suffix (suffix)));
        return found;
    }

    /* "new" for a part nothing was allowed of before, "changed" for one that asks for more, else "" */
    private string mark (GenericSet<string> approved, string[] missing, string[] prefixes) {
        if (!any (approved, prefixes[0])) {
            return "new";
        }
        foreach (unowned var grant in missing) {
            foreach (unowned var prefix in prefixes) {
                if (grant.has_prefix (prefix)) {
                    return "changed";
                }
            }
        }
        return "";
    }

    /* `facts` for an update, with what goes beyond what was allowed marked: "changed" on each policy and service,
     * and a "changed" object for the lines that come from the actions. Nothing is marked for a first install. */
    public string marked_facts (Manifest manifest, string[] missing, Access machine, Access personal) throws Error {
        var approved = new GenericSet<string> (str_hash, str_equal);
        foreach (unowned var set in new GenericSet<string>[] { machine.machine, personal.personal }) {
            set.foreach ((item) => approved.add (item));
        }
        if (approved.length == 0) {
            return facts (manifest);
        }
        var root = Json.from_string (facts (manifest));
        var object = root.get_object ();

        var policies = object.get_array_member ("policies");
        for (var i = 0; i < manifest.policies.length; i++) {
            unowned var p = manifest.policies[i];
            string[] prefixes = { "policy:%s:".printf (p.name) };
            foreach (unowned var name in p.actions) {
                prefixes += "action:%s:".printf (name);
            }
            var changed = mark (approved, missing, prefixes);
            if (changed != "") {
                policies.get_object_element (i).set_string_member ("changed", changed);
            }
        }
        var devices = object.get_array_member ("devices");
        for (var i = 0; i < manifest.devices.length; i++) {
            var changed = mark (approved, missing, { "devices:%s:".printf (manifest.devices[i].name) });
            if (changed != "") {
                devices.get_object_element (i).set_string_member ("changed", changed);
            }
        }
        var services = object.get_array_member ("services");
        for (var i = 0; i < manifest.services.length; i++) {
            var changed = mark (approved, missing, { "service:%s:".printf (manifest.services[i].name) });
            if (changed != "") {
                services.get_object_element (i).set_string_member ("changed", changed);
            }
        }

        var lines = new Json.Object ();
        if (object.get_boolean_member ("root-helper") && !any (approved, "action:", ":as-root")) {
            lines.set_string_member ("root-helper", "new");
        }
        if (object.get_boolean_member ("host-mounts") && !any (approved, "action:", ":host-mounts")) {
            lines.set_string_member ("host-mounts", "new");
        }
        foreach (unowned var feature in manifest.features ()) {
            if (!approved.contains ("feature:" + feature)) {
                lines.set_string_member (feature, "new");
            }
        }
        foreach (unowned var grant in missing) {
            if (grant.has_prefix ("action:") && grant.contains (":command:")) {
                lines.set_string_member ("commands", "changed");
            }
        }
        foreach (unowned var grant in missing) {
            if (grant.has_prefix ("action:")) {
                if (grant.contains (":stops:") || grant.contains (":starts:")) {
                    lines.set_string_member ("units", "changed");
                } else if (grant.contains (":extension:")) {
                    lines.set_string_member ("extensions", "changed");
                } else if (grant.contains (":sysext:")) {
                    lines.set_string_member ("sysexts", "changed");
                } else if (grant.contains (":owns:")) {
                    lines.set_string_member ("owned-folders", "changed");
                } else if (grant.contains (":mount:") || grant.contains (":owner:")) {
                    lines.set_string_member ("shares-folders", "changed");
                } else if (grant.contains (":write:")) {
                    lines.set_string_member ("writable", "changed");
                } else if (grant.contains (":read:")) {
                    lines.set_string_member ("readable", "changed");
                } else if (grant.contains (":capability:")) {
                    lines.set_string_member ("action-capabilities", "changed");
                }
            }
        }
        object.set_object_member ("changed", lines);
        return Json.to_string (root, false);
    }
}
