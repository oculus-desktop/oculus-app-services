/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

/* For the build that signs apps, so that it checks a policy with the same parser the host uses:
 *   oculus-app-access facts <app-id> <app files>       the access, as JSON
 *   oculus-app-access programs <app-id> <app files>    every program the signature has to cover
 * for the image build, and for the check made before the computer upgrades:
 *   oculus-app-access provides [<root>]                what this release has for apps' services
 *   oculus-app-access upgrade-check [<apps>]           the installed apps a release (its list on stdin) can't run
 * and for a person whose install or update Flatpak held back:
 *   oculus-app-access approve <app-id>                 show what the app asks for, then allow it */
const string NAME = "com.oculusdesktop.AppServices";
const string OBJECT = "/com/oculusdesktop/AppServices";

/* Says what the access is in plain words, the same facts Software shows */
/* A policy's description in the reader's language, where the app has one */
string description (Json.Object policy) {
    if (policy.has_member ("translations")) {
        var translations = policy.get_object_member ("translations");
        foreach (unowned var language in Intl.get_language_names ()) {
            if (translations.has_member (language)) {
                return translations.get_string_member (language);
            }
        }
    }
    return policy.get_string_member ("description");
}

/* {store} and {caller.home}, as people know them */
string folder (string path) {
    return path == "{store}" ? "its own stored files" : (path == "{caller.home}" ? "your home folder" : path);
}

string[] strings (Json.Object object, string member) {
    string[] result = {};
    foreach (var node in object.get_array_member (member).get_elements ()) {
        result += node.get_string ();
    }
    return result;
}

void describe (Json.Object facts) {
    if (facts.get_boolean_member ("root-helper")) {
        print ("  ! Runs its own program with more access than an app has\n");
    }
    foreach (unowned var cap in strings (facts, "action-capabilities")) {
        print ("  ! Its programs can: %s (%s)\n", AppServices.capability_words (cap), cap);
    }
    foreach (unowned var path in strings (facts, "writable")) {
        print ("  ! Changes %s\n", folder (path));
    }
    foreach (unowned var path in strings (facts, "readable")) {
        print ("  ! Reads %s\n", folder (path));
    }
    foreach (unowned var line in strings (facts, "caller-actions")) {
        print ("  ! Runs as you, outside the app's sandbox: %s\n", line);
    }
    if (facts.get_boolean_member ("host-mounts")) {
        print ("  ! Attaches folders and disks that other apps see\n");
    }
    foreach (unowned var unit in strings (facts, "units")) {
        print ("  ! Turns the system service %s on and off\n", unit);
    }
    if (strings (facts, "extensions").length > 0) {
        print ("  - Downloads optional parts of the app\n");
    }
    if (facts.get_boolean_member ("shares-folders")) {
        print ("  ! Makes folders you choose available to the app\n");
    }
    foreach (var node in facts.get_array_member ("commands").get_elements ()) {
        print ("  ! Runs as administrator: %s\n", node.get_string ());
    }
    if (facts.has_member ("units") && facts.get_array_member ("units").get_length () > 0) {
        string[] units = {};
        foreach (var node in facts.get_array_member ("units").get_elements ()) {
            units += node.get_string ();
        }
        print ("  ! Turns system services on and off: %s\n", string.joinv (", ", units));
    }
    if (facts.has_member ("extensions") && facts.get_array_member ("extensions").get_length () > 0) {
        print ("  - Downloads optional parts of the app\n");
    }
    if (facts.has_member ("shares-folders") && facts.get_boolean_member ("shares-folders")) {
        print ("  - Makes folders you choose available to the app\n");
    }
    foreach (var node in facts.get_array_member ("policies").get_elements ()) {
        var policy = node.get_object ();
        print ("  - %s: %s\n", policy.get_string_member ("name"), description (policy));
        foreach (unowned var cap in strings (policy, "capabilities")) {
            print ("    %s (%s)\n", AppServices.capability_words (cap), cap);
        }
        if (policy.get_boolean_member ("persist")) {
            print ("    Once allowed, the app keeps this until you remove it in Security & Privacy.\n");
        }
    }
    foreach (var node in facts.get_array_member ("devices").get_elements ()) {
        var devices = node.get_object ();
        print ("  ! Uses hardware: %s\n", description (devices));
        if (devices.get_array_member ("hid").get_length () > 0) {
            print ("    It can read what a listed keyboard or mouse sends, including what you type.\n");
        }
        foreach (var bus in devices.get_array_member ("buses").get_elements ()) {
            print ("    All of the %s bus, not only the devices meant.\n", bus.get_string ());
        }
    }
    foreach (var node in facts.get_array_member ("services").get_elements ()) {
        var service = node.get_object ();
        string[] when = {};
        foreach (var kind in service.get_array_member ("activation").get_elements ()) {
            when += kind.get_string ();
        }
        print ("  - Background service %s (%s), started by: %s%s\n", service.get_string_member ("name"),
               service.get_boolean_member ("system") ? "its own account" : "as you", string.joinv (", ", when),
               service.get_boolean_member ("network") ? ", with network access" : "");
        var home = service.get_string_member ("home");
        if (home != "none") {
            print ("  ! %s your files\n", home == "read-only" ? "Reads" : "Reads and changes (full control of)");
        }
        foreach (unowned var name in strings (service, "talk")) {
            print ("  ! Talks to %s in your session\n", name);
        }
        foreach (unowned var name in strings (service, "system-talk")) {
            print ("  ! Talks to the system service %s\n", name);
        }
        foreach (unowned var address in strings (service, "listen")) {
            print ("    Accepts connections on %s\n", address);
        }
        if (service.get_string_member ("uses") != "") {
            print ("    Uses the sockets and group of %s\n", service.get_string_member ("uses"));
        }
        foreach (unowned var name in strings (service, "devices")) {
            print ("  ! Uses the hardware listed as %s\n", name);
        }
        if (service.get_boolean_member ("session-audio")) {
            print ("    It can play sound and listen to your microphones.\n");
        }
        foreach (var path in service.get_array_member ("paths").get_elements ()) {
            var entry = path.get_string ();
            print ("  ! %s %s\n", entry.has_suffix (":rw") ? "Changes files in" : "Reads",
                   entry.substring (0, entry.length - 3));
        }
        foreach (var cap in service.get_array_member ("capabilities").get_elements ()) {
            print ("  ! Has the administrator power %s\n", cap.get_string ());
        }
    }
}

/* Never answered by a flag: it takes a person at a terminal, and then their password */
int approve (string app_id) throws Error {
    var bus = Bus.get_sync (BusType.SYSTEM);
    var reply = bus.call_sync (NAME, OBJECT, NAME, "Review", new Variant ("(s)", app_id),
                               new VariantType ("(sasas)"), DBusCallFlags.NONE, -1);
    var parser = new Json.Parser ();
    parser.load_from_data (reply.get_child_value (0).get_string ());
    var facts = parser.get_root ().get_object ();
    if (reply.get_child_value (1).n_children () == 0 && reply.get_child_value (2).n_children () == 0) {
        print ("Nothing is waiting for approval.\n");
        return 0;
    }
    print ("%s asks to:\n", app_id);
    describe (facts);
    if (!Posix.isatty (0)) {
        printerr ("Run this in a terminal to answer.\n");
        return 1;
    }
    print ("Allow this? [y/N] ");
    var answer = stdin.read_line ();
    if (answer == null || answer.strip ().down () != "y") {
        return 1;
    }
    bus.call_sync (NAME, OBJECT, NAME, "Approve", new Variant ("(ss)", app_id, facts.get_string_member ("digest")),
                   null, DBusCallFlags.ALLOW_INTERACTIVE_AUTHORIZATION, int.MAX);
    print ("Allowed. Run the install or update again.\n");
    return 0;
}

int provides (string root) throws Error {
    var platform = AppServices.Platform.current (Path.build_filename (root, "usr/lib/os-release"), root);
    print ("%s", platform.list ());
    return 0;
}

/* 0 when every installed app would still run, 1 with the ones that wouldn't, 2 when that can't be told */
int upgrade_check (string apps) {
    try {
        var text = new StringBuilder ();
        var buffer = new uint8[65536];
        size_t length;
        while ((length = stdin.read (buffer)) > 0) {
            text.append_len ((string) buffer, (ssize_t) length);
        }
        var blockers = AppServices.Platform.from_list (text.str).blockers (apps);
        foreach (unowned var line in blockers) {
            print ("%s\n", line);
        }
        return blockers.length > 0 ? 1 : 0;
    } catch (Error e) {
        printerr ("%s\n", e.message);
        return 2;
    }
}

int main (string[] args) {
    Intl.setlocale (LocaleCategory.ALL, "");
    if ((args.length == 2 || args.length == 3) && args[1] == "provides") {
        try {
            return provides (args.length == 3 ? args[2] : "/");
        } catch (Error e) {
            printerr ("%s\n", e.message);
            return 1;
        }
    }
    if ((args.length == 2 || args.length == 3) && args[1] == "upgrade-check") {
        return upgrade_check (args.length == 3 ? args[2] : "/var/lib/oculus-services/apps");
    }
    if (args.length == 3 && args[1] == "approve") {
        try {
            return approve (args[2]);
        } catch (Error e) {
            DBusError.strip_remote_error (e);
            printerr ("%s\n", e.message);
            return 1;
        }
    }
    if (args.length != 4 || (args[1] != "facts" && args[1] != "programs")) {
        printerr ("usage: %s facts|programs <app-id> <app files>\n       %s approve <app-id>\n"
                  + "       %s provides [<root>]\n       %s upgrade-check [<apps>]\n", args[0], args[0], args[0], args[0]);
        return 2;
    }
    try {
        string text;
        FileUtils.get_contents (Path.build_filename (args[3], "share/oculus-service/policy.ini"), out text);
        var manifest = AppServices.Manifest.parse (args[2], text);
        foreach (unowned var program in manifest.programs ()) {
            var path = Path.build_filename (args[3], program);
            if (!FileUtils.test (path, FileTest.IS_REGULAR) || FileUtils.test (path, FileTest.IS_SYMLINK)) {
                printerr ("%s: not a file\n", program);
                return 1;
            }
            if (args[1] == "programs") {
                print ("%s\n", program);
            }
        }
        if (args[1] == "facts") {
            print ("%s\n", AppServices.facts (manifest));
        }
    } catch (Error e) {
        printerr ("%s\n", e.message);
        return 1;
    }
    return 0;
}
