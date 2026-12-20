/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

/* For the build that signs apps, so that it checks a policy with the same parser the host uses:
 *   oculus-app-access facts <app-id> <app files>       the access, as JSON
 *   oculus-app-access programs <app-id> <app files>    every program the signature has to cover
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

void describe (Json.Object facts) {
    if (facts.get_boolean_member ("root-helper")) {
        print ("  ! Runs its own program as administrator\n");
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
        print ("  - %s\n", description (node.get_object ()));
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

int main (string[] args) {
    Intl.setlocale (LocaleCategory.ALL, "");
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
        printerr ("usage: %s facts|programs <app-id> <app files>\n       %s approve <app-id>\n", args[0], args[0]);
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
