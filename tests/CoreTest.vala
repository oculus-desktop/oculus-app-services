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
        { "Auth=auth_admin", "Auth=sometimes" },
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
        { "CAP_SYS_ADMIN", "CAP_SYS_ADMIN;CAP_CHOWN" },
        { "Write=/var/home;", "Write=/var/home;/etc;" },
        { "Auth=auth_admin\nActions=rollback;", "Auth=auth_admin\nPersist=yes\nActions=rollback;" },
        { "{caller.home};{store}", "-v;{caller.home};{store}" },
        { "Activation=timer", "Activation=timer;dbus" },
        { "Talk=org.freedesktop.FileManager1", "Talk=org.freedesktop.FileManager1;org.example.Other" },
        { "Description=Roll your whole home folder back at restart", "Description=Tidy up" }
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
        { "Write=/var/home;\n", "" },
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

        var wider = parse (changed ("CAP_SYS_ADMIN", "CAP_SYS_ADMIN;CAP_CHOWN"));
        var access = Access.of (wider);
        var missing = Access.beyond (access.machine, before.machine);
        var marked = marked_facts (wider, missing, before, before);
        assert (marked.contains ("\"changed\":\"changed\"") && !marked.contains ("\"new\""));
        assert (Json.from_string (marked).get_object ().get_string_member ("digest") == access.digest ());

        // A policy the account never had is new
        var renamed = parse (changed ("Policies=snapshots;\n", "Policies=snapshots;rollback;\n")
                             .replace ("Actions=rollback;", "Persist=yes\nActions=rollback;"));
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
                   .printf (APP) + "[Policy p]\nName=P\nDescription=Set up\nAuth=auth_admin\nActions=a;\n[Action a]\n";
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

void test_system_grants () {
    var head = "[Manifest]\nApp=%s\n[Service s]\nType=system\nActivation=dbus\nExec=libexec/s\nPolicies=p;\n"
                   .printf (APP) + "[Policy p]\nName=P\nDescription=Set up\nAuth=auth_admin\nCapabilities=CAP_DAC_OVERRIDE;\n"
                   + "Actions=a;\n[Action a]\nHelper=libexec/a\nCapabilities=CAP_DAC_OVERRIDE;\n";
    var manifest = parse (head + "Sysext=example_tool\nOwns=/var/lib/example-tool\nRead={app.extra}\nArguments=x;{app.extra}/setup\n");
    var access = Access.of (manifest);
    assert (access.machine.contains ("action:a:sysext:example_tool"));
    assert (access.machine.contains ("action:a:owns:/var/lib/example-tool"));
    assert (access.machine.contains ("action:a:read:{app.extra}"));
    var said = facts (manifest);
    assert (said.contains ("\"sysexts\":[\"example_tool\"]") && said.contains ("\"owned-folders\":[\"/var/lib/example-tool\"]"));
    // A new grant is a change that asks again
    var before = Access.of (parse (head));
    assert (Access.of (manifest).machine.length > before.machine.length);

    foreach (unowned var bad in new string[] {
            "Sysext=../x\n", "Sysext=Bad-Name\n", "Owns=/var/lib/oculus-services\n", "Owns=/var/lib/flatpak\n",
            "Owns=/var/lib/a/b\n", "Owns=/etc/x\n", "Owns=/var/lib/..\n", "Owns=/var/lib/extensions\n", "Owns=/var/lib/{store}\n",
            "As=caller\nSysext=x\n", "As=caller\nOwns=/var/lib/x\n", "Sysext=x\nWhen=boot\n",
            "Write={app.extra}\n" }) {
        if (!refused (head + bad)) {
            error ("not refused: %s", bad);
        }
    }
    assert (!refused (head + "RootUser=yes\n") && Access.of (parse (head + "RootUser=yes\n")).machine.contains ("action:a:root-user"));
    assert (refused (head + "RootUser=yes\nAs=caller\n"));
    // OnLaunch is for an Auth=yes policy that is not kept, run now as root
    var launch = head.replace ("Auth=auth_admin", "Auth=yes") + "OnLaunch=yes\n";
    assert (!refused (launch) && Access.of (parse (launch)).machine.contains ("action:a:on-launch"));
    assert (refused (head + "OnLaunch=yes\n"));
    assert (refused (launch + "As=caller\n") && refused (launch + "When=boot\n"));
    assert (refused (launch.replace ("Auth=yes", "Auth=yes\nPersist=yes")));
    // An app with nothing but what the host does when it is installed and removed has no service
    var hooks = "[Manifest]\nApp=%s\n[Policy p]\nName=P\nDescription=Set up\nAuth=auth_admin\nCapabilities=CAP_DAC_OVERRIDE;\n".printf (APP)
                + "Actions=a;\n[Action a]\nHelper=libexec/a\nCapabilities=CAP_DAC_OVERRIDE;\nSysext=example_tool\nWhen=install\n";
    assert (!refused (hooks));
    assert (refused (hooks.replace ("When=install", "When=now")));
    assert (refused (hooks + "Mount={caller.home}/x\n"));
    // A fixed placeholder for the app's own extra data is for reading only
    assert (!refused (head + "Read={app.extra}\n"));
}

Platform release (string version, string have) {
    try {
        return Platform.from_list ("version " + version + "\n" + have);
    } catch (Error e) {
        error ("%s", e.message);
    }
}

void test_platform () {
    assert (Platform.compare_versions ("27", "27.0") == 0);
    assert (Platform.compare_versions ("27.9", "27.10") < 0);
    assert (Platform.compare_versions ("28.0", "27.4") > 0);

    var text = changed ("Exec=libexec/example-manager\n",
                        "Exec=libexec/example-manager\nMinPlatform=27.1\nNeedsLibraries=libglib-2.0.so.0;\n"
                        + "NeedsPrograms=/usr/bin/python3;\n");
    var manifest = parse (text);
    // The snapshot action's command is needed by both services that may run it
    var have = "library libglib-2.0.so.0\nprogram /usr/bin/python3\nprogram /usr/bin/btrfs\n";
    assert (release ("27.1", have).assess (manifest).length == 0);
    assert (string.joinv (",", release ("27.0", have).assess (manifest)) == "Oculus Desktop 27.1 or later");
    var bare = release ("27.1", "library libother.so\n").assess (manifest);
    assert (string.joinv (",", bare) == "libglib-2.0.so.0,/usr/bin/python3,/usr/bin/btrfs");

    // An optional service is left out rather than refusing the app
    var optional = parse (text.replace ("MinPlatform=27.1\n", "MinPlatform=28.0\nRequired=no\n"));
    assert (release ("27.1", have).assess (optional).length == 0);
    assert (!optional.service ("manager").available && optional.service ("snapshot").available);
    var generator = new Generator (optional, new Layout (), "/copy");
    generator.generate ();
    var all = new StringBuilder ();
    foreach (unowned var path in generator.output.get_keys ()) {
        all.append (path).append_c ('\n');
    }
    assert (!all.str.contains ("_manager.service") && all.str.contains ("_snapshot@.service"));

    // Requirements are not access, and are told to Software
    assert (Access.of (manifest).digest () == Access.of (parse (example ())).digest ());
    assert (facts (manifest).contains ("\"min-platform\":\"27.1\""));

    foreach (unowned var bad in new string[] { "MinPlatform=next", "NeedsLibraries=../x.so", "NeedsLibraries=glib",
                                               "NeedsPrograms=/bin/sh", "NeedsPrograms=/usr/bin/../x",
                                               "Required=maybe" }) {
        assert (refused (changed ("Exec=libexec/example-manager\n", "Exec=libexec/example-manager\n" + bad + "\n")));
    }
    assert (refused (changed ("App=com.example.App\n", "App=com.example.App\nOSVersion=27.0\n")));
}

/* A release lists what it has, and an app's installed files are held against the list of the one to come */
void test_upgrade () {
    try {
        var root = DirUtils.make_tmp ("oas-release-XXXXXX");
        foreach (unowned var directory in new string[] { "usr/lib64", "usr/bin", "usr/sbin",
                                                         "usr/share/oculus-app-services/devices.d" }) {
            assert (DirUtils.create_with_parents (Path.build_filename (root, directory), 0755) == 0);
        }
        foreach (unowned var file in new string[] { "usr/lib64/libglib-2.0.so.0", "usr/lib64/notes.txt",
                                                    "usr/bin/btrfs", "usr/bin/env", "usr/bin/python3", "usr/bin/readme",
                                                    "usr/share/oculus-app-services/devices.d/smbus.ini" }) {
            FileUtils.set_contents (Path.build_filename (root, file), "x");
        }
        assert (FileUtils.chmod (Path.build_filename (root, "usr/bin/btrfs"), 0755) == 0);
        assert (FileUtils.chmod (Path.build_filename (root, "usr/bin/env"), 0755) == 0);
        assert (FileUtils.chmod (Path.build_filename (root, "usr/bin/python3"), 0755) == 0);
        var list = new Platform ("27.0", root).list ();
        assert (list == "version 27.0\nbus smbus\nlibrary libglib-2.0.so.0\nprogram /usr/bin/btrfs\n"
                + "program /usr/bin/env\nprogram /usr/bin/python3\n");

        var apps = Path.build_filename (root, "apps");
        var files = Path.build_filename (apps, "com.example.App", "current");
        assert (DirUtils.create_with_parents (Path.build_filename (files, "share/oculus-service"), 0755) == 0);
        assert (DirUtils.create_with_parents (Path.build_filename (files, "libexec"), 0755) == 0);
        FileUtils.set_contents (Path.build_filename (files, "share/oculus-service/policy.ini"), example ());
        FileUtils.set_contents (Path.build_filename (files, "libexec/example-manager"), "#!/usr/bin/env python3\n");
        assert (Platform.from_list (list).blockers (apps).length == 0);

        // The interpreter goes with the script, declared or not
        var without = Platform.from_list (list.replace ("program /usr/bin/python3\n", ""));
        assert (string.joinv ("|", without.blockers (apps)) == "com.example.App\t/usr/bin/python3");
        assert (Platform.from_list (list).blockers (Path.build_filename (root, "none")).length == 0);
    } catch (Error e) {
        error ("%s", e.message);
    }
    foreach (unowned var bad in new string[] { "", "library libglib-2.0.so.0\n", "version 27.0\n" }) {
        try {
            Platform.from_list (bad);
            assert_not_reached ();
        } catch (Error e) {
        }
    }
}

const string LIGHTS = """
[Manifest]
App=com.example.App

[Devices lights]
Description=Control the lights of your keyboard
Hid=1532:0084;0018:0cf2:5130;
Usb=046d:c336;
Buses=smbus;

[Service server]
Type=system
Activation=persistent
Exec=libexec/server
Devices=lights;
""";

const string INPUT = """
[Manifest]
App=io.github.wivrn.wivrn

[Devices input]
Description=Create a virtual keyboard
Buses=uinput

[Service input]
Type=system
Activation=dbus
Exec=libexec/input
Devices=input
Policies=input;
Required=no

[Policy input]
Name=Headset Input
Description=Let a headset type on this computer
Auth=yes
Active=yes
""";

/* A bus kept to one app gives another nothing: no rules, no module and no node */
void test_app_bus () {
    var buses = Environment.get_variable ("BUSES");
    var rules = "/etc/udev/rules.d/70-oas-%s.rules";
    foreach (unowned var app in new string[] { "io.github.wivrn.wivrn", APP }) {
        Manifest manifest;
        try {
            manifest = Manifest.parse (app, INPUT.replace ("io.github.wivrn.wivrn", app));
        } catch (ManifestError e) {
            error ("%s", e.message);
        }
        var generator = new Generator (manifest, new Layout () { buses = buses }, "/copy");
        generator.generate ();
        var all = new StringBuilder ();
        foreach (unowned var text in generator.output.get_values ()) {
            all.append (text);
        }
        if (app == APP) {
            assert_false (all.str.contains ("uinput"));
        } else {
            assert_true (generator.output[rules.printf (app)].contains ("KERNEL==\"uinput\""));
            assert_true (all.str.contains ("DeviceAllow=/dev/uinput rw"));
        }
    }
}

/* The same is true of a bus asked about by name: on this release a kept bus exists for its app alone */
void test_has_bus () {
    var buses = Environment.get_variable ("BUSES");
    assert_nonnull (NamedBus.load (buses, "uinput", "io.github.wivrn.wivrn"));
    assert_null (NamedBus.load (buses, "uinput", APP));
    assert_nonnull (NamedBus.load (buses, "smbus", APP));
    assert_null (NamedBus.load (buses, "none", APP));

    try {
        var root = DirUtils.make_tmp ("oas-bus-XXXXXX");
        var directory = Path.build_filename (root, "usr/share/oculus-app-services/devices.d");
        assert_cmpint (DirUtils.create_with_parents (directory, 0755), CompareOperator.EQ, 0);
        foreach (unowned var name in new string[] { "uinput.ini", "smbus.ini" }) {
            string text;
            FileUtils.get_contents (Path.build_filename (buses, name), out text);
            FileUtils.set_contents (Path.build_filename (directory, name), text);
        }
        var here = new Platform ("27.0", root);
        assert_true (here.has_bus ("uinput", "io.github.wivrn.wivrn"));
        assert_false (here.has_bus ("uinput", APP));
        assert_true (here.has_bus ("smbus", APP));

        // A published list holds only names, so whose it is waits until the services are installed
        var listed = Platform.from_list ("version 27.0\nbus uinput\n");
        assert_true (listed.has_bus ("uinput", APP));
        assert_false (listed.has_bus ("smbus", APP));
    } catch (Error e) {
        error ("%s", e.message);
    }
}

void test_devices () {
    var buses = Environment.get_variable ("BUSES");
    var manifest = parse (LIGHTS);
    var layout = new Layout () { buses = buses };
    var generator = new Generator (manifest, layout, "/copy");
    generator.generate ();
    var group = device_group (APP, "lights");
    assert (group.length == 28);
    var rules = generator.output["/etc/udev/rules.d/70-oas-com.example.App.rules"];
    assert (rules.contains ("KERNELS==\"*:1532:0084.*\"") && rules.contains ("KERNELS==\"0018:0CF2:5130.*\""));
    assert (rules.contains ("ATTR{idVendor}==\"046d\"") && rules.contains ("SUBSYSTEM==\"i2c-dev\""));
    assert (rules.contains ("g:" + group + ":rw"));
    // No line hands a node over without ruling out security keys, except a whole bus
    foreach (unowned var line in rules.split ("\n")) {
        assert (line == "" || line.contains ("ID_FIDO_TOKEN") || line.contains ("i2c-dev"));
    }
    var unit = generator.output["/etc/systemd/system/oas-com.example.App_server.service"];
    assert (unit.contains ("DevicePolicy=closed\nDeviceAllow=char-hidraw rw\nDeviceAllow=char-i2c rw\n"
                           + "DeviceAllow=char-usb_device rw\nSupplementaryGroups=" + group + "\n"));
    assert (!unit.contains ("PrivateDevices") && unit.contains ("AF_NETLINK"));
    assert (generator.output["/etc/modules-load.d/70-oas-com.example.App.conf"] == "i2c-dev\n");
    assert (generator.output["/etc/sysusers.d/oas-devices-com.example.App.conf"] == "g %s -\n".printf (group));

    var access = Access.of (manifest);
    assert (access.machine.contains ("devices:lights:hid") && access.machine.contains ("devices:lights:bus:smbus"));
    // A new ID is a new question
    var more = Access.of (parse (LIGHTS.replace ("1532:0084;", "1532:0084;1532:0085;")));
    assert (more.digest () != access.digest () && Access.beyond (more.machine, access.machine).length == 1);
    assert (facts (manifest).contains ("\"buses\":[\"smbus\"]"));
    assert (release ("27", "library libother.so\n").assess (manifest)[0] == "the smbus bus");

    foreach (unowned var bad in new string[] { "Hid=1532:*", "Hid=1532", "Hid=1532:0000", "Hid=1532:00AB",
                                               "Usb=0018:0cf2:5130", "Buses=../x" }) {
        assert (refused (LIGHTS.replace ("Hid=1532:0084;0018:0cf2:5130;\nUsb=046d:c336;\nBuses=smbus;\n",
                                         bad + "\n")));
    }
    assert (refused (LIGHTS.replace ("Type=system", "Type=user")));
    assert (refused (LIGHTS.replace ("Devices=lights;", "Devices=other;")));
}

const string PAIR = """
[Manifest]
App=com.example.App

[Service server]
Type=system
Activation=persistent
Exec=libexec/server;--socket;unix:{runtime}/s.sock;--config={state}

[Service daemon]
Type=system
Activation=persistent;dbus
Exec=libexec/daemon;{runtime}/s.sock
Uses=server
Policies=control;

[Service audio]
Type=user
Activation=persistent
Exec=libexec/audio
Session=audio

[Policy control]
Name=Control
Description=Change the lights
Auth=yes
Active=yes
""";

void test_host_access () {
    var manifest = parse (PAIR);
    var generator = new Generator (manifest, new Layout (), "/copy");
    generator.generate ();
    var server = generator.output["/etc/systemd/system/oas-com.example.App_server.service"];
    assert (server.contains ("unix:%t/oas-com.example.App_server_shared/s.sock"));
    assert (server.contains ("--config=%S/oculus-services/com.example.App/server\n"));
    assert (server.contains ("RuntimeDirectory=oas-com.example.App_server_shared\nRuntimeDirectoryMode=0750"));
    var daemon = generator.output["/etc/systemd/system/oas-com.example.App_daemon.service"];
    assert (daemon.contains ("Requires=oas-com.example.App_server.service") && daemon.contains ("SupplementaryGroups=oas-use-"));
    assert (!daemon.contains ("SELinuxContext"));
    var audio = generator.output["/etc/systemd/user/oas-com.example.App_audio.service"];
    assert (audio.contains ("BindReadOnlyPaths=-%t/pipewire-0"));
    var polkit = generator.output["/etc/polkit-1/actions/com.example.App.policy"];
    assert (polkit.contains ("<allow_any>no</allow_any><allow_inactive>no</allow_inactive><allow_active>yes"));

    var contained = parse (PAIR.replace ("Uses=server", "Uses=server\nPaths=/var/lib/x:rw;/etc/x:ro;\n"
                                         + "Capabilities=CAP_NET_ADMIN"));
    var other = new Generator (contained, new Layout (), "/copy");
    other.generate ();
    var held = other.output["/etc/systemd/system/oas-com.example.App_daemon.service"];
    // With capabilities it has a root of its own, holding what it listed
    assert (held.contains ("BindPaths=/var/lib/x\n") && held.contains ("BindReadOnlyPaths=/etc/x\n"));
    assert (held.contains ("RootDirectory=/run/oculus-app-services/root\n"));
    assert (held.contains ("AmbientCapabilities=CAP_NET_ADMIN") && held.contains ("SELinuxContext="));
    var access = Access.of (contained);
    assert (Access.beyond (access.machine, Access.of (manifest).machine).length > 0);
    assert (Access.beyond (Access.of (manifest).machine, access.machine).length == 0);

    foreach (unowned var bad in new string[] { "/etc/x:rw", "/usr/lib:rw", "/var/lib/oculus-services:rw",
                                               "/var/lib/flatpak/app:rw", "/var/home/a:ro", "/var/lib/../etc:rw",
                                               "/proc:ro", "/:ro", "relative:ro", "/var/lib/x" }) {
        assert (refused (PAIR.replace ("Uses=server", "Uses=server\nPaths=" + bad + ";")));
    }
    assert (refused (PAIR.replace ("Uses=server", "Uses=server\nPaths=/var/lib/x:rw;/var/lib/x/inner:ro;")));
    assert (refused (PAIR.replace ("Uses=server", "Uses=audio")));
    assert (refused (PAIR.replace ("Uses=server", "Uses=daemon")));
    assert (refused (PAIR.replace ("Session=audio", "Session=audio\nCapabilities=CAP_CHOWN")));
    assert (refused (PAIR.replace ("Uses=server", "Capabilities=CAP_SYS_MODULE")));
    assert (refused (PAIR.replace ("Exec=libexec/audio", "Exec=libexec/audio;{runtime}")));

    // Lifting a limit asks again; adding one doesn't
    var limited = Access.of (manifest);
    var open_ = Access.of (parse (PAIR.replace ("Active=yes\n", "")));
    assert (Access.beyond (open_.machine, limited.machine).length + Access.beyond (open_.personal, limited.personal).length > 0);
    assert (Access.beyond (limited.personal, open_.personal).length == 0);
    // An approval from before there was such a limit stays good
    var before = new Access ();
    open_.personal.foreach ((item) => {
        if (!item.has_suffix (":remote")) {
            before.personal.add (item);
        }
    });
    assert (Access.beyond (open_.personal, before.personal).length == 0);
    try {
        var approvals = new Approvals (DirUtils.make_tmp ("approvals-XXXXXX"));
        approvals.approve_user (APP, 1000, open_);
        approvals.narrow (APP, limited);
        assert (approvals.missing_personal (APP, 1000, limited).length == 0);
        assert (approvals.missing_personal (APP, 1000, open_).length > 0);
    } catch (Error e) {
        error ("%s", e.message);
    }
}

/* Every key a service may have either widens what is approved and is told to the person, or is listed here as
 * giving nothing */
void test_every_key_told () {
    var base_text = "[Manifest]\nApp=%s\n[Devices d]\nDescription=D\nBuses=smbus;\n".printf (APP)
                    + "[Policy p]\nName=P\nDescription=P\nAuth=yes\n"
                    + "[Service other]\nType=system\nActivation=persistent\nExec=libexec/o\n"
                    + "[Service s]\nType=system\nActivation=timer\nExec=libexec/s\n";
    var granting = new HashTable<string, string> (str_hash, str_equal);
    granting["Network"] = "Network=yes";
    granting["Talk"] = "Talk=org.example.A";
    granting["SystemTalk"] = "SystemTalk=org.example.A";
    granting["Policies"] = "Policies=p;";
    granting["ScheduleAuth"] = "ScheduleAuth=yes";
    granting["Devices"] = "Devices=d;";
    granting["Uses"] = "Uses=other";
    granting["Paths"] = "Paths=/var/lib/x:ro;";
    granting["Capabilities"] = "Capabilities=CAP_CHOWN";
    var before = parse (base_text);
    foreach (unowned var key in granting.get_keys ()) {
        var after = parse (base_text + granting[key] + "\n");
        if (Access.of (after).digest () == Access.of (before).digest ()) {
            error ("%s grants nothing", key);
        }
        if (facts (after) == facts (before)) {
            error ("%s is not told", key);
        }
    }
    // These need another kind of service, and are covered by the tests of their own
    string[] elsewhere = { "Type", "Activation", "Home", "Session", "ListenStream", "ListenDatagram" };
    string[] no_access = { "Exec", "MinPlatform", "NeedsLibraries", "NeedsPrograms", "Required" };
    foreach (unowned var key in Manifest.SERVICE_KEYS) {
        assert (granting.contains (key) || key in elsewhere || key in no_access);
    }
}

/* Who a caller is comes from where systemd put it, not from what a unit or a slice is called */
bool has (string[] lines, string line) {
    return line in lines;
}

/* What a root action gets for each capability, and nothing without one */
void test_confinement () {
    var plain = hardening ({}, false);
    foreach (unowned var line in new string[] { "NoNewPrivileges=yes", "CapabilityBoundingSet=", "PrivateNetwork=yes",
                                                "PrivateDevices=yes", "RestrictNamespaces=yes",
                                                "RestrictAddressFamilies=AF_UNIX",
                                                "SystemCallFilter=@system-service" }) {
        assert (has (plain, line));
    }
    var admin = hardening ({ "CAP_SYS_ADMIN" }, false);
    assert (has (admin, "SystemCallFilter=@system-service @mount") && !has (admin, "RestrictNamespaces=yes"));
    assert (has (admin, "AmbientCapabilities=CAP_SYS_ADMIN") && has (admin, "PrivateNetwork=yes"));
    var network = hardening ({ "CAP_NET_ADMIN" }, false);
    assert (!has (network, "PrivateNetwork=yes")
            && has (network, "RestrictAddressFamilies=AF_UNIX AF_INET AF_INET6 AF_NETLINK"));
    // Mounts meant for the computer: nothing that would give the unit mounts of its own
    foreach (unowned var line in hardening ({ "CAP_SYS_ADMIN" }, true)) {
        assert (!line.has_prefix ("Private") && !line.has_prefix ("Protect"));
    }
    var root = empty_root ({ "/a" }, { "/b" });
    assert (has (root, "BindReadOnlyPaths=-/a") && has (root, "BindPaths=-/b") && has (root, "BindReadOnlyPaths=/usr"));
    assert (action_account ("com.example.App").length <= 31
            && action_account ("com.example.App") != action_account ("com.example.Other"));
}

/* What a password prompt and the list of kept grants rest on */
void test_grants () {
    var manifest = parse (example ());
    var snapshots = manifest.policy ("snapshots");
    assert (manifest.is_admin (snapshots) && snapshots.persist && snapshots.title == "Snapshots");
    var message = grant_message ("Example", manifest, snapshots);
    assert (message.contains ("CAP_SYS_ADMIN") && message.contains ("Do anything an administrator can")
            && message.contains ("will keep this access"));
    assert (!grant_message ("Example", manifest, manifest.policy ("rollback")).contains ("will keep"));
    // Nothing to fill in from the app's words
    var tricky = parse (changed ("Name=Snapshots", "Name=$(user)"));
    assert (!grant_message ("Example", tricky, tricky.policy ("snapshots")).contains ("$("));

    // An administrator's access is never given for nothing, nor held beyond what the policy lists
    foreach (var edit in new string[] { "Auth=yes", "Auth=auth_self", "Auth=auth_admin_keep" }) {
        assert (refused (changed ("Auth=auth_admin\nPersist=yes", edit + "\nPersist=yes")));
    }
    assert (refused (changed ("Capabilities=CAP_SYS_ADMIN;CAP_DAC_OVERRIDE;CAP_FOWNER;\n", "")));
    assert (refused (changed ("Name=Snapshots\n", "")));
    // A timer has nobody to ask
    assert (refused (changed ("Persist=yes\n", "")));
    try {
        // An app from before these rules still says what it needs
        Manifest.parse (APP, changed ("Name=Snapshots\n", ""), false);
    } catch (ManifestError e) {
        error ("%s", e.message);
    }

    try {
        var approvals = new Approvals (DirUtils.make_tmp ("grants-XXXXXX"));
        var uses = Access.of_policy (manifest, snapshots);
        assert (uses.length > 0 && !approvals.granted (APP, 1000, "snapshots", uses));
        approvals.grant (APP, 1000, "snapshots", uses);
        assert (approvals.granted (APP, 1000, "snapshots", uses));
        assert (!approvals.granted (APP, 1001, "snapshots", uses));
        // Asking for more is asked about again
        var wider = parse (changed ("CAP_SYS_ADMIN", "CAP_SYS_ADMIN;CAP_CHOWN"));
        assert (!approvals.granted (APP, 1000, "snapshots", Access.of_policy (wider, wider.policy ("snapshots"))));
        assert (approvals.revoke (APP, 1000, "snapshots") && !approvals.granted (APP, 1000, "snapshots", uses));
        approvals.grant (APP, 1000, "snapshots", uses);
        approvals.forget (APP);
        assert (!approvals.granted (APP, 1000, "snapshots", uses));
    } catch (Error e) {
        error ("%s", e.message);
    }
}

void test_accounts () {
    var keep = new GenericSet<string> (str_hash, str_equal);
    Accounts.declared ("u oas-act-1 - \"x actions\" /nonexistent\ng oas-dev-2 -\nu other - - -\n", keep);
    assert (keep.length == 2 && keep.contains ("oas-act-1") && keep.contains ("oas-dev-2"));
    try {
        var file = DirUtils.make_tmp ("accounts-XXXXXX") + "/passwd";
        FileUtils.set_contents (file, "root:x:0:0\noas-act-1:x:900:900\noas-old-3:x:901:901\n");
        var gone = Accounts.orphaned (file, keep);
        assert (gone.length == 1 && gone["oas-old-3"] == "901");
    } catch (Error e) {
        error ("%s", e.message);
    }
}

/* Every kind of access an approval is tied to has to reach the approval screens: what changes a grant changes what
 * they are given to show */
void test_every_grant_is_shown () {
    var shown = new Regex ("\"digest\":\"[0-9a-f]*\"");
    var more = new string[,] {
        { "Exec=libexec/example-manager\n", "Exec=libexec/example-manager\nHome=read-only\n" },
        { "Exec=libexec/example-manager\n", "Exec=libexec/example-manager\nNetwork=yes\n" },
        { "Exec=libexec/example-manager\n", "Exec=libexec/example-manager\nSession=audio\n" },
        { "Talk=org.freedesktop.FileManager1", "Talk=org.freedesktop.FileManager1;org.example.Other" },
        { "Exec=libexec/example-manager\n", "Exec=libexec/example-manager\nSystemTalk=org.example.System\n" },
        { "Activation=timer", "Activation=timer;dbus" },
        { "Write={store};", "Write={store};{caller.home};" },
        { "Write={store};", "Write={store};\nRead={caller.home};" },
        { "Write=/var/home;", "Write=/var/home;\nThen=relabel;" },
        { "Write={store};", "Write={store};\nStops=x.service;" },
        { "Write={store};", "Write={store};\nStarts=x.service;" },
        { "Arguments={store}/{id:snapshot}", "Arguments={store}/{id:snapshot}\nHostMounts=yes" },
        { "Command=/usr/bin/btrfs;", "Command=/usr/bin/id;" },
        { "CAP_SYS_ADMIN", "CAP_SYS_ADMIN;CAP_CHOWN" },
        { "Name=Snapshots", "Name=Everything" },
        { "Description=Take snapshots of your home folder", "Description=Other" },
        { "Auth=auth_admin\nActions=rollback;", "Auth=auth_admin\nPersist=yes\nActions=rollback;" }
    };
    try {
        var before = shown.replace (facts (parse (example ())), -1, 0, "");
        for (var i = 0; i < more.length[0]; i++) {
            var next = parse (changed (more[i, 0], more[i, 1]));
            if (shown.replace (facts (next), -1, 0, "") == before) {
                error ("not shown: %s", more[i, 1]);
            }
        }
        // An action run as the person is theirs to know about too
        var caller = parse (example ().replace ("Capabilities=CAP_SYS_ADMIN;CAP_DAC_OVERRIDE;CAP_FOWNER\n",
                                                "As=caller\n"));
        assert (facts (caller).contains ("\"caller-actions\":[\"/usr/bin/btrfs"));
    } catch (RegexError e) {
        error ("%s", e.message);
    }
}

void test_shareable () {
    assert (Manifest.shareable ("/var/home/a/Pictures") && Manifest.shareable ("Pictures"));
    foreach (unowned var bad in new string[] { "", "/var/home/a/.ssh", ".config", "Pictures/../.ssh", "a/.b/c" }) {
        assert (!Manifest.shareable (bad));
    }
}

void test_is_app () {
    var paths = new Paths ();
    var mine = "[Application]\nname=com.example.App\n[Instance]\napp-path=";
    string[] yes = { "/var/lib/flatpak/app/com.example.App/x86_64/stable/c/files" };
    string[] no = { "/var/home/a/.local/share/flatpak/app/com.example.App/x86_64/stable/c/files",
                    "/var/lib/flatpak/app/com.example.App.Other/x86_64/stable/c/files", "" };
    try {
        foreach (unowned var path in yes) {
            var key = new KeyFile ();
            key.load_from_data (mine + path, -1, KeyFileFlags.NONE);
            assert (paths.is_app (key, "com.example.App") && !paths.is_app (key, "com.example.Other"));
        }
        foreach (unowned var path in no) {
            var key = new KeyFile ();
            key.load_from_data (mine + path, -1, KeyFileFlags.NONE);
            assert (!paths.is_app (key, "com.example.App"));
        }
    } catch (KeyFileError e) {
        error ("%s", e.message);
    }
}

void test_identity () {
    string app, service;
    bool system;
    assert (proxy_of ("0::/system.slice/oas-com.a.b_c_setup.proxy.service\n", 977, out app, out service, out system));
    assert (app == "com.a.b_c" && service == "setup" && system);
    var own = "0::/user.slice/user-1000.slice/user@1000.service/app.slice/oas-com.a.b_sync.task-proxy.service";
    assert (proxy_of (own, 1000, out app, out service, out system));
    assert (app == "com.a.b" && service == "sync" && !system);
    foreach (unowned var bad in new string[] {
        "0::/user.slice/user-1000.slice/user@1000.service/system.slice/oas-com.a.b_setup.proxy.service",
        "0::/user.slice/user-1000.slice/user@1000.service/app.slice/x.service/oas-com.a.b_setup.proxy.service",
        "0::/system.slice/x.service/oas-com.a.b_setup.proxy.service",
        "0::/user.slice/user-1001.slice/user@1001.service/app.slice/oas-com.a.b_setup.proxy.service",
        "0::/system.slice/oas-com.a.b_setup.service" }) {
        assert (!proxy_of (bad, 1000, out app, out service, out system));
    }
    // Names that would have met when "-" divided them
    assert (unit_name ("com.x.Foo", "bar-x") != unit_name ("com.x.Foo-bar", "x"));
}

void test_escalations () {
    var command = "Command=/usr/bin/btrfs;subvolume;snapshot;-r;{caller.home};{store}/auto-{id:time}";
    foreach (unowned var bad in new string[] { "Command=/usr/bin/{id:program}", "Command=/usr/bin/cat;{path:file}" }) {
        assert (refused (changed (command, bad)));
    }
    foreach (unowned var path in new string[] { "/var/lib/oculus-services", "/var/lib", "/var/lib/flatpak/app" }) {
        assert (refused (changed ("Write={store};", "Write=%s;".printf (path))));
    }
    foreach (unowned var name in new string[] { "com.oculusdesktop.Services.com.x.y.z", "com.oculusdesktop.AppSchedules" }) {
        assert (refused (changed ("Talk=org.freedesktop.FileManager1", "Talk=" + name)));
    }
    foreach (unowned var id in new string[] { "org.freedesktop.login1", "com.oculusdesktop.appservices" }) {
        try {
            Manifest.parse (id, example ().replace (APP, id));
            assert_not_reached ();
        } catch (ManifestError e) {
        }
    }
    // What the image doesn't offer
    try {
        var root = DirUtils.make_tmp ("oas-offer-XXXXXX");
        var paths = new Paths ();
        paths.commands_offered = root;
        paths.writable_offered = root;
        paths.talk_offered = root;
        var manifest = parse (changed ("Write={store};", "Write={store};/var/home;"));
        var missing = string.joinv (",", paths.unoffered (manifest));
        assert (missing.contains ("/usr/bin/btrfs") && missing.contains ("/var/home")
                && missing.contains ("org.freedesktop.FileManager1"));
        FileUtils.set_contents (Path.build_filename (root, "a.ini"),
                                "[/usr/bin/btrfs]\n[org.freedesktop.FileManager1]\nBus=session\n"
                                + "[/var/home]\nApp=%s\nWhen=boot\n".printf (APP));
        // Offered at boot only, and this action runs now
        assert (string.joinv (",", paths.unoffered (manifest)) == "writing to /var/home");
    } catch (Error e) {
        error ("%s", e.message);
    }
}

/* A person's units start only while their approval covers the version that runs */
void test_active () {
    try {
        var approvals = new Approvals (DirUtils.make_tmp ("oas-active-XXXXXX"));
        var narrow = Access.of (parse (example ()));
        var wide = Access.of (parse (changed ("Exec=libexec/example-manager\n",
                                              "Exec=libexec/example-manager\nHome=read-write\n")));
        approvals.approve_user (APP, 1000, narrow);
        approvals.approve_user (APP, 1001, wide);
        approvals.activate (APP, wide);
        assert (!FileUtils.test (approvals.active_path (APP, 1000), FileTest.EXISTS));
        assert (FileUtils.test (approvals.active_path (APP, 1001), FileTest.EXISTS));
        approvals.activate (APP, narrow);
        assert (FileUtils.test (approvals.active_path (APP, 1000), FileTest.EXISTS));
    } catch (Error e) {
        error ("%s", e.message);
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
    var manager = generator.output["/etc/systemd/user/oas-com.example.App_manager.service"];
    assert (manager.contains ("ExecStart=/copy/libexec/example-manager\n"));
    assert (manager.contains ("ConditionPathExists=/var/lib/oculus-services/approvals/active/%U/com.example.App\n"));
    assert (manager.contains ("ProtectHome=tmpfs") && manager.contains ("RestrictAddressFamilies=AF_UNIX\n"));
    assert (manager.contains ("PrivateNetwork=yes\n"));
    foreach (unowned var home in new string[] { "read-only", "read-write" }) {
        var wider = new Generator (parse (changed ("Exec=libexec/example-manager\n",
                                                   "Exec=libexec/example-manager\nHome=" + home + "\n")),
                                   layout, "/copy");
        wider.generate ();
        var unit = wider.output["/etc/systemd/user/oas-com.example.App_manager.service"];
        assert (unit.contains ("TemporaryFileSystem=%t:ro\n"));
        assert (unit.contains ("-%h/.config/systemd") == (home == "read-write"));
    }
    var proxy = generator.output["/etc/systemd/user/oas-com.example.App_manager.proxy.service"];
    assert (proxy.contains ("--own=com.oculusdesktop.Services.com.example.App.manager"));
    assert (proxy.contains ("--system --talk=com.oculusdesktop.AppServices"));
    var task = generator.output["/etc/systemd/user/oas-com.example.App_snapshot@.service"];
    assert (task.contains ("ExecStart=/copy/libexec/example-snapshot %i\n"));
    var timer = generator.output["/etc/systemd/user/oas-com.example.App_snapshot_hourly.timer"];
    assert (timer.contains ("OnCalendar=hourly\n") && timer.contains ("Unit=oas-com.example.App_snapshot@hourly.service"));
    assert (generator.output["/etc/polkit-1/actions/com.example.App.policy"].contains ("com.example.App.rollback"));
    assert (generator.output["/etc/dbus-1/oculus-session-services/com.oculusdesktop.Services.com.example.App.manager.service"] != null);
    // No system service: no account but the one its root actions run as, and no rules
    var accounts = generator.output["/etc/sysusers.d/oas-action-com.example.App.conf"];
    assert (accounts.has_prefix ("u " + action_account ("com.example.App") + " "));
    foreach (unowned var path in generator.output.get_keys ()) {
        assert (!path.has_prefix ("/etc/sysusers.d") || path.has_prefix ("/etc/sysusers.d/oas-action-"));
        assert (!path.has_prefix ("/etc/polkit-1/rules.d"));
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
        Manifest.parse (manifest.app_id, changed ("Actions=rollback;", "Actions=rollback;\nDescription[de]="));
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
    assert (all.str.contains ("OnCalendar=daily") && all.str.contains ("_snapshot_extra.timer"));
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

/* The metadata of the Android images, whose own download Flatpak puts at a few hundred bytes */
void test_extra_data_size () {
    try {
        var one = new KeyFile ();
        one.load_from_data ("[Runtime]\nname=a\n\n[Extra Data]\nname=image.zip\nchecksum=00\nsize=1191198089\n"
                            + "uri=https://example.invalid/size\n", -1, KeyFileFlags.NONE);
        assert (AppServices.Downloads.extra_data_size (one) == 1191198089);
        var several = new KeyFile ();
        several.load_from_data ("[Extra Data]\nname=a\nsize=10\nname1=b\nsize1=200\nsize2=3000\n", -1,
                                KeyFileFlags.NONE);
        assert (AppServices.Downloads.extra_data_size (several) == 3210);
        var none = new KeyFile ();
        none.load_from_data ("[Runtime]\nname=a\n", -1, KeyFileFlags.NONE);
        assert (AppServices.Downloads.extra_data_size (none) == 0);
        assert (AppServices.Downloads.extra_data_size (null) == 0);
    } catch (Error e) {
        Test.fail_printf ("%s", e.message);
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
    Test.add_func ("/platform", test_platform);
    Test.add_func ("/upgrade", test_upgrade);
    Test.add_func ("/devices", test_devices);
    Test.add_func ("/app-bus", test_app_bus);
    Test.add_func ("/has-bus", test_has_bus);
    Test.add_func ("/host-access", test_host_access);
    Test.add_func ("/every-key-told", test_every_key_told);
    Test.add_func ("/accounts", test_accounts);
    Test.add_func ("/identity", test_identity);
    Test.add_func ("/is-app", test_is_app);
    Test.add_func ("/shareable", test_shareable);
    Test.add_func ("/every-grant-is-shown", test_every_grant_is_shown);
    Test.add_func ("/grants", test_grants);
    Test.add_func ("/confinement", test_confinement);
    Test.add_func ("/escalations", test_escalations);
    Test.add_func ("/active", test_active);
    Test.add_func ("/cron", test_cron);
    Test.add_func ("/parameters", test_parameters);
    Test.add_func ("/units", test_units);
    Test.add_func ("/system-schedules", test_system_schedules);
    Test.add_func ("/approvals", test_approvals);
    Test.add_func ("/extra-data-size", test_extra_data_size);
    Test.add_func ("/system-grants", test_system_grants);
    return Test.run ();
}
