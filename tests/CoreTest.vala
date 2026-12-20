/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

using AppServices;

const string APP = "com.example.App";

string example () {
    string text;
    try {
        FileUtils.get_contents (Environment.get_variable ("EXAMPLE"), out text);
    } catch (FileError e) {
        error ("%s", e.message);
    }
    return text;
}

Manifest parse (string text) {
    try {
        return Manifest.parse (APP, text);
    } catch (ManifestError e) {
        error ("%s", e.message);
    }
}

bool refused (string text) {
    try {
        Manifest.parse (APP, text);
        return false;
    } catch (ManifestError e) {
        return true;
    }
}

/* The example with one thing changed, which must still parse */
string changed (string from, string to) {
    var text = example ();
    assert (text.contains (from));
    return text.replace (from, to);
}

void test_parse () {
    var manifest = parse (example ());
    assert (manifest.services.length == 2 && manifest.actions.length == 2 && manifest.timers.length == 1);
    assert (manifest.bus_name (manifest.service ("manager")) == "com.oculusdesktop.Services.com.example.App.manager");
    assert (manifest.policy_allowing (manifest.service ("snapshot"), "create-auto") != null);
    assert (manifest.policy_allowing (manifest.service ("snapshot"), "rollback") == null);
    assert (string.joinv (" ", manifest.programs ())
            == "libexec/example-manager libexec/example-snapshot libexec/example-rollback");
}

void test_refusals () {
    // Signed for one app, so no use to another
    try {
        Manifest.parse ("com.example.Other", example ());
        assert_not_reached ();
    } catch (ManifestError e) {
    }
    assert (refused (changed ("App=com.example.App\n", "")));
    var bad = new string[,] {
        { "Command=/usr/bin/btrfs;", "Command=/usr/bin/bash;" },
        { "Command=/usr/bin/btrfs;", "Command=/usr/bin/python3.14;" },
        { "Command=/usr/bin/btrfs;", "Command=/var/tmp/btrfs;" },
        { "Command=/usr/bin/btrfs;", "Command=/usr/bin/../bin/btrfs;" },
        { "{store}/auto-{id:time}", "{store}/../{id:time}" },
        { "{store}/auto-{id:time}", "{everything}" },
        { "{store}/auto-{id:time}", "/etc/{path:p}" },
        { "CAP_SYS_ADMIN;CAP_DAC_OVERRIDE", "CAP_SYS_MODULE" },
        { "Write=/var/home;", "Write=/;" },
        { "Exec=libexec/example-manager", "Exec=../../bin/sh" },
        { "Exec=libexec/example-manager", "Exec=/bin/sh" },
        { "Talk=org.freedesktop.FileManager1", "Talk=org.freedesktop.systemd1" },
        { "Talk=org.freedesktop.FileManager1", "Talk=org.freedesktop.Flatpak" },
        { "Auth=yes", "Auth=sometimes" },
        { "Actions=rollback;", "Actions=missing;" },
        { "Activation=dbus", "Activation=whenever" },
        { "Activation=dbus", "Activation=socket" },
        { "OnCalendar=hourly", "OnCalendar=hourly\\nExecStart=/bin/sh" },
        { "OnCalendar=hourly", "Cron=61 * * * *" },
        { "When=boot", "When=boot\nExecStartPre=/bin/sh" }
    };
    for (var i = 0; i < bad.length[0]; i++) {
        if (!refused (changed (bad[i, 0], bad[i, 1]))) {
            error ("accepted: %s", bad[i, 1]);
        }
    }
    assert (refused (""));
    try {
        Manifest.parse ("../x", example ());
        assert_not_reached ();
    } catch (ManifestError e) {
    }
}

void test_access () {
    var base_access = Access.of (parse (example ()));
    assert (base_access.machine.length > 0 && base_access.personal.length > 0);

    var wider = new string[,] {
        { "Capabilities=CAP_SYS_ADMIN\n", "Capabilities=CAP_SYS_ADMIN;CAP_CHOWN\n" },
        { "Write=/var/home;", "Write=/var/home;/etc;" },
        { "Auth=auth_self", "Auth=yes" },
        { "{caller.home};{store}", "-v;{caller.home};{store}" },
        { "Activation=dbus", "Activation=dbus;persistent" },
        { "Talk=org.freedesktop.FileManager1", "Talk=org.freedesktop.FileManager1;org.example.Other" },
        { "Description=Roll your whole home folder back at restart", "Description=Tidy up" },
        { "Policies=snapshots;\n", "Policies=snapshots;rollback;\n" }
    };
    for (var i = 0; i < wider.length[0]; i++) {
        var next = Access.of (parse (changed (wider[i, 0], wider[i, 1])));
        if (Access.beyond (next.machine, base_access.machine).length
            + Access.beyond (next.personal, base_access.personal).length == 0) {
            error ("not seen as wider: %s", wider[i, 1]);
        }
        assert (next.digest () != base_access.digest ());
    }

    var narrower = new string[,] {
        { "Capabilities=CAP_SYS_ADMIN\n", "Capabilities=\n" },
        { "Auth=auth_self", "Auth=auth_admin" },
        { "Talk=org.freedesktop.FileManager1\n", "" }
    };
    for (var i = 0; i < narrower.length[0]; i++) {
        var next = Access.of (parse (changed (narrower[i, 0], narrower[i, 1])));
        assert (Access.beyond (next.machine, base_access.machine).length == 0);
        assert (Access.beyond (next.personal, base_access.personal).length == 0);
    }

    // A translation changing is not a new approval
    var translated = Access.of (parse (changed ("Schnappschüsse deines", "Kopien deines")));
    assert (translated.digest () == base_access.digest ());

    try {
        assert (Access.from_record (base_access.to_record ()).digest () == base_access.digest ());
    } catch (Error e) {
        error ("%s", e.message);
    }
}

void test_personal_only () {
    var text = """
[Manifest]
App=com.example.App

[Service sync]
Type=user
Activation=persistent
Exec=libexec/sync
Network=yes
""";
    var access = Access.of (parse (text));
    assert (access.machine.length == 0 && access.personal.length > 0);
    assert (facts (parse (text)).contains ("\"needs-administrator\":false"));
    var system = Access.of (parse (text.replace ("Type=user", "Type=system")));
    assert (system.machine.length > 0 && system.personal.length == 0);
}

void test_facts () {
    var json = facts (parse (example ()));
    assert (json.contains ("\"root-helper\":true") && json.contains ("\"root-commands\":true"));
    assert (json.contains ("/usr/bin/btrfs subvolume snapshot"));
}

void test_marked_facts () {
    var before = Access.of (parse (example ()));
    var none = new Access ();
    try {
        // Nothing allowed yet: a first install marks nothing
        var first = marked_facts (parse (example ()), {}, none, none);
        assert (!first.contains ("\"changed\""));

        // The same version again marks no line
        var same = marked_facts (parse (example ()), {}, before, before);
        assert (!same.contains ("\"changed\":\"") && !same.contains (":\"new\""));

        var wider = parse (changed ("Capabilities=CAP_SYS_ADMIN\n", "Capabilities=CAP_SYS_ADMIN;CAP_CHOWN\n"));
        var access = Access.of (wider);
        var missing = Access.beyond (access.machine, before.machine);
        var marked = marked_facts (wider, missing, before, before);
        assert (marked.contains ("\"changed\":\"changed\"") && !marked.contains ("\"new\""));
        assert (Json.from_string (marked).get_object ().get_string_member ("digest") == access.digest ());

        // A policy the account never had is new
        var renamed = parse (changed ("Policies=snapshots;\n", "Policies=snapshots;rollback;\n"));
        var fewer = new Access ();
        before.machine.foreach ((item) => {
            if (!item.has_prefix ("policy:rollback:")) {
                fewer.machine.add (item);
            }
        });
        before.personal.foreach ((item) => fewer.personal.add (item));
        assert (marked_facts (renamed, { "policy:rollback:auth:auth_admin" }, fewer, fewer)
                .contains ("\"changed\":\"new\""));
    } catch (Error e) {
        error ("%s", e.message);
    }
}

string cron (string expression) {
    try {
        return string.joinv (" | ", Schedule.from_cron (expression));
    } catch (ScheduleError e) {
        return "refused";
    }
}

void test_host_steps () {
    var head = "[Manifest]\nApp=%s\n[Service s]\nType=system\nActivation=dbus\nExec=libexec/s\nPolicies=p;\n"
                   .printf (APP) + "[Policy p]\nDescription=Set up\nAuth=auth_admin\nActions=a;\n[Action a]\n";
    var manifest = parse (head + "Stops=x.service;\nStarts=x.service;\nExtensions=%s.Images.One;\n".printf (APP));
    assert (!manifest.action ("a").runs_program () && manifest.programs ().length == 1);
    var access = Access.of (manifest);
    assert (access.machine.contains ("action:a:stops:x.service"));
    assert (access.machine.contains ("action:a:extension:%s.Images.One".printf (APP)));
    var said = facts (manifest);
    assert (said.contains ("x.service") && said.contains ("Images.One") && said.contains ("\"root-commands\":false"));

    manifest = parse (head + "Mount={caller.home}/.local/share/x/Shared\nOwner=1023:1023\n");
    assert (Access.of (manifest).machine.contains ("action:a:owner:1023:1023"));
    assert (facts (manifest).contains ("\"shares-folders\":true"));

    foreach (unowned var bad in new string[] {
            "Stops=x.timer;\n", "Stops=../x.service;\n", "Extensions=org.other.Thing;\n", "Mount=/etc\n",
            "Mount={caller.home}/../x\n", "Mount={store}/x\n", "Owner=1023:1023\nStops=x.service;\n",
            "Mount={caller.home}/x\nStops=x.service;\n", "Stops=x.service;\nAs=caller\n",
            "Stops=x.service;\nWhen=boot\n", "Extensions=%s.X;\nWhen=uninstall\n".printf (APP), "" }) {
        assert (refused (head + bad));
    }
}

void test_cron () {
    assert_cmpstr (cron ("@hourly"), CompareOperator.EQ, "*-*-* *:00:00");
    assert_cmpstr (cron ("30 9 * * 1-5"), CompareOperator.EQ, "Mon,Tue,Wed,Thu,Fri *-*-* 09:30:00");
    assert_cmpstr (cron ("*/15 */6 * * *"), CompareOperator.EQ, "*-*-* 00,06,12,18:00,15,30,45:00");
    assert_cmpstr (cron ("0 0 1,15 * fri"), CompareOperator.EQ, "*-*-01,15 00:00:00 | Fri *-*-* 00:00:00");
    assert_cmpstr (cron ("0 12 * jan sun"), CompareOperator.EQ, "Sun *-01-* 12:00:00");
    assert_cmpstr (cron ("0 12 * * 7"), CompareOperator.EQ, "Sun *-*-* 12:00:00");
    assert_cmpstr (cron ("5 4 */2 * *"), CompareOperator.EQ,
                   "*-*-01,03,05,07,09,11,13,15,17,19,21,23,25,27,29,31 04:05:00");
    foreach (unowned var bad in new string[] { "", "* * * *", "60 * * * *", "* 24 * * *", "* * 0 * *",
                                               "a * * * *", "*/0 * * * *", "5-1 * * * *", "@reboot" }) {
        assert_cmpstr (cron (bad), CompareOperator.EQ, "refused");
    }
}

void test_parameters () {
    var caller = new CallerContext () { uid = 1000, user = "ada", home = "/var/home/ada", store = "/s" };
    var values = new HashTable<string, string> (str_hash, str_equal);
    values["snapshot"] = "auto-1";
    values["file"] = "Documents/a b.txt";
    var templates = new string[] { "--id={id:snapshot}", "{caller.home}/{path:file}", "{caller.uid}" };
    try {
        assert_cmpstr (string.joinv ("|", Parameters.fill (templates, caller, values)), CompareOperator.EQ,
                       "--id=auto-1|/var/home/ada/Documents/a b.txt|1000");
    } catch (ParameterError e) {
        error ("%s", e.message);
    }
    foreach (unowned var bad in new string[] { "../x", "/etc/passwd", "a/../../b", "-rf", "a//b", "", "a\nb" }) {
        values["file"] = bad;
        try {
            Parameters.fill (templates, caller, values);
            error ("accepted path %s", bad);
        } catch (ParameterError e) {
        }
    }
    values["file"] = "ok";
    foreach (unowned var bad in new string[] { "..", "-x", "a/b", "" }) {
        values["snapshot"] = bad;
        try {
            Parameters.fill (templates, caller, values);
            error ("accepted id %s", bad);
        } catch (ParameterError e) {
        }
    }
    values["snapshot"] = "s";
    values["extra"] = "1";
    try {
        Parameters.fill (templates, caller, values);
        assert_not_reached ();
    } catch (ParameterError e) {
    }
}

void test_units () {
    var layout = new Layout ();
    var generator = new Generator (parse (example ()), layout, "/copy");
    generator.generate ();
    var manager = generator.output["/etc/systemd/user/oas-com.example.App-manager.service"];
    assert (manager.contains ("ExecStart=/copy/libexec/example-manager\n"));
    assert (manager.contains ("ConditionPathExists=/var/lib/oculus-services/approvals/users/%U/com.example.App.json"));
    assert (manager.contains ("ProtectHome=tmpfs") && manager.contains ("RestrictAddressFamilies=AF_UNIX\n"));
    var proxy = generator.output["/etc/systemd/user/oas-com.example.App-manager-proxy.service"];
    assert (proxy.contains ("--own=com.oculusdesktop.Services.com.example.App.manager"));
    assert (proxy.contains ("--system --talk=com.oculusdesktop.AppServices"));
    var task = generator.output["/etc/systemd/user/oas-com.example.App-snapshot@.service"];
    assert (task.contains ("ExecStart=/copy/libexec/example-snapshot %i\n"));
    var timer = generator.output["/etc/systemd/user/oas-com.example.App-snapshot-hourly.timer"];
    assert (timer.contains ("OnCalendar=hourly\n") && timer.contains ("Unit=oas-com.example.App-snapshot@hourly.service"));
    assert (generator.output["/etc/polkit-1/actions/com.example.App.policy"].contains ("com.example.App.rollback"));
    assert (generator.output["/etc/dbus-1/oculus-session-services/com.oculusdesktop.Services.com.example.App.manager.service"] != null);
    // No system service: no account, no rules
    foreach (unowned var path in generator.output.get_keys ()) {
        assert (!path.has_prefix ("/etc/sysusers.d") && !path.has_prefix ("/etc/polkit-1/rules.d"));
    }
}

void test_approvals () {
    try {
        var approvals = new Approvals (DirUtils.make_tmp ("approvals-XXXXXX"));
        var access = Access.of (parse (example ()));
        assert (approvals.missing_machine (APP, access).length > 0);
        approvals.approve_machine (APP, access);
        assert (approvals.missing_machine (APP, access).length == 0);
        assert (approvals.missing_personal (APP, 1000, access).length > 0);
        approvals.approve_user (APP, 1000, access);
        assert (approvals.missing_personal (APP, 1000, access).length == 0);
        assert (approvals.missing_personal (APP, 1001, access).length > 0);

        // Narrowing shrinks the record, so going back to the wider version asks again
        var narrow = Access.of (parse (changed ("Capabilities=CAP_SYS_ADMIN\n", "Capabilities=\n")));
        approvals.narrow (APP, narrow);
        assert (approvals.missing_machine (APP, narrow).length == 0);
        assert (approvals.missing_machine (APP, access).length > 0);

        approvals.forget (APP);
        assert (approvals.missing_personal (APP, 1000, access).length > 0);
    } catch (Error e) {
        error ("%s", e.message);
    }
}

void test_translations () {
    var manifest = parse (changed ("Description=Roll your whole home folder back at restart",
        "Description=Roll your whole home folder back at restart\nDescription[de]=Zurücksetzen"));
    var text = facts (manifest);
    assert (text.contains ("\"translations\":{\"de\":\"Zurücksetzen\"}"));
    // A translation is not access: adding one asks nobody again
    assert (Access.of (manifest).digest () == Access.of (parse (example ())).digest ());
    var generator = new Generator (manifest, new Layout (), "/files");
    generator.generate ();
    var found = false;
    foreach (unowned var content in generator.output.get_values ()) {
        found = found || content.contains ("<message xml:lang=\"de\">Zurücksetzen</message>");
    }
    assert (found);
    try {
        Manifest.parse (manifest.app_id, changed ("Auth=auth_self", "Auth=auth_self\nDescription[de]="));
        assert_not_reached ();
    } catch (ManifestError e) {
        assert (e is ManifestError.INVALID);
    }
}

void test_system_schedules () {
    var text = changed ("Type=user\nActivation=timer", "Type=system\nScheduleAuth=yes\nActivation=timer");
    var manifest = parse (text);
    var saved = new KeyFile ();
    // The default, one changed, one added and one removed
    assert (timings (manifest, saved, true).length == 1 && timings (manifest, saved, false).length == 0);
    saved.set_string_list ("snapshot.hourly", "OnCalendar", { "daily" });
    saved.set_boolean ("snapshot.hourly", "Enabled", true);
    saved.set_string_list ("snapshot.extra", "Cron", { "0 1 * * *" });
    saved.set_boolean ("snapshot.extra", "Enabled", false);
    var found = timings (manifest, saved, true);
    assert (found.length == 2 && found[0].enabled && found[0].on_calendar[0] == "daily");
    var generator = new Generator (manifest, new Layout (), "/files");
    generator.overrides = saved;
    generator.generate ();
    var all = new StringBuilder ();
    generator.output.foreach ((path, content) => all.append (path).append (content));
    assert (all.str.contains ("OnCalendar=daily") && all.str.contains ("-snapshot-extra.timer"));
    assert (all.str.contains (".schedule.snapshot\">"));
    saved.set_boolean ("snapshot.hourly", "Removed", true);
    assert (timings (manifest, saved, true).length == 1);

    // Letting more people change it is wider access
    var strict = Access.of (parse (changed ("Type=user\nActivation=timer", "Type=system\nActivation=timer")));
    assert (Access.beyond (Access.of (manifest).machine, strict.machine).length > 0);
    assert (Access.beyond (strict.machine, Access.of (manifest).machine).length == 0);
    try {
        Manifest.parse (manifest.app_id, changed ("Type=user\nActivation=timer",
                                                  "Type=user\nScheduleAuth=yes\nActivation=timer"));
        assert_not_reached ();
    } catch (ManifestError e) {
        assert (e is ManifestError.INVALID);
    }
}

int main (string[] args) {
    Test.init (ref args);
    Test.add_func ("/parse", test_parse);
    Test.add_func ("/refusals", test_refusals);
    Test.add_func ("/access", test_access);
    Test.add_func ("/personal-only", test_personal_only);
    Test.add_func ("/facts", test_facts);
    Test.add_func ("/marked-facts", test_marked_facts);
    Test.add_func ("/translations", test_translations);
    Test.add_func ("/host-steps", test_host_steps);
    Test.add_func ("/cron", test_cron);
    Test.add_func ("/parameters", test_parameters);
    Test.add_func ("/units", test_units);
    Test.add_func ("/system-schedules", test_system_schedules);
    Test.add_func ("/approvals", test_approvals);
    return Test.run ();
}
