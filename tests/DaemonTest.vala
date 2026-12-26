/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

/* What the daemon does around an action, against a folder of its own and stand-ins for systemctl and app-mount */

using AppServices;

[CCode (cname = "g_assert_cmpint", cheader_filename = "glib.h")]
extern void assert_cmpint64 (int64 n1, CompareOperator cmp, int64 n2);

const string APP = "com.example.App";

string scratch;
string log;

Paths paths () {
    var p = new Paths ();
    p.flatpak = Path.build_filename (scratch, "flatpak");
    p.state = Path.build_filename (scratch, "state");
    p.store = Path.build_filename (scratch, "store");
    p.units_offered = Path.build_filename (scratch, "units.d");
    p.commands_offered = Path.build_filename (scratch, "commands.d");
    p.mount_program = Path.build_filename (scratch, "bin", "app-mount");
    return p;
}

Manifest manifest (string action_keys) {
    var text = "[Manifest]\nApp=%s\n[Service s]\nType=system\nActivation=dbus\nExec=libexec/s\nPolicies=p;\n".printf (APP)
        + "[Policy p]\nName=P\nDescription=Set up\nAuth=auth_admin\nActions=a;\n[Action a]\n" + action_keys;
    try {
        return Manifest.parse (APP, text);
    } catch (ManifestError e) {
        error ("%s", e.message);
    }
}

CallerContext someone () {
    return new CallerContext () {
        uid = 1234, user = "sam", home = "/home/sam", store = "/store/sam", app_extra = ""
    };
}

HashTable<string, string> values (string[] pairs) {
    var table = new HashTable<string, string> (str_hash, str_equal);
    for (int i = 0; i + 1 < pairs.length; i += 2) {
        table[pairs[i]] = pairs[i + 1];
    }
    return table;
}

/* Steps.run to its end; what it threw, or null */
Error? run_step (Manifest m, HashTable<string, string> parameters, out int status, out string output) {
    var loop = new MainLoop ();
    Error? failure = null;
    int result = -1;
    string printed = "";
    Steps.run.begin (paths (), m, m.action ("a"), someone (), parameters, null, (object, res) => {
        try {
            result = Steps.run.end (res, out printed);
        } catch (Error e) {
            failure = e;
        }
        loop.quit ();
    });
    loop.run ();
    status = result;
    output = printed;
    return failure;
}

string logged () {
    string text = "";
    if (FileUtils.test (log, FileTest.EXISTS)) {
        try {
            FileUtils.get_contents (log, out text);
        } catch (FileError e) {
            error ("%s", e.message);
        }
        FileUtils.unlink (log);
    }
    return text;
}

// The fixture: a folder of its own with stand-ins for systemctl and app-mount, first on PATH
string original_path;

void remove_tree (string path) {
    if (FileUtils.test (path, FileTest.IS_DIR) && !FileUtils.test (path, FileTest.IS_SYMLINK)) {
        try {
            var dir = Dir.open (path);
            unowned string? name;
            while ((name = dir.read_name ()) != null) {
                remove_tree (Path.build_filename (path, name));
            }
        } catch (FileError e) {
            error ("%s", e.message);
        }
    }
    FileUtils.remove (path);
}

void scratch_up () {
    try {
        scratch = DirUtils.make_tmp ("daemon-test-XXXXXX");
    } catch (FileError e) {
        error ("%s", e.message);
    }
    log = Path.build_filename (scratch, "calls");
    DirUtils.create (Path.build_filename (scratch, "bin"), 0700);
    DirUtils.create (Path.build_filename (scratch, "units.d"), 0700);
    write_program ("systemctl", "[ \"$1\" != \"$FAKE_FAIL\" ]");
    write_program ("app-mount", "[ \"$1\" = list ] && echo listed; true");
    Environment.set_variable ("PATH", Path.build_filename (scratch, "bin") + ":" + original_path, true);
}

void scratch_down () {
    Environment.set_variable ("PATH", original_path, true);
    remove_tree (scratch);
}

void add_case (string suite_name, string name, owned TestFixtureFunc test) {
    var suite = new TestSuite (suite_name);
    suite.add (new TestCase (name, scratch_up, (owned) test, scratch_down));
    TestSuite.get_root ().add_suite ((owned) suite);
}

void test_units () {
    var m = manifest ("Stops=x.service;\nStarts=x.service;\n");
    int status;
    string output;

    // Not offered by the image: refused before systemctl is touched
    var failure = run_step (m, values ({}), out status, out output);
    assert_true (failure is ServiceError.NOT_ALLOWED);
    assert_cmpstr (logged (), CompareOperator.EQ, "");

    try {
        FileUtils.set_contents (Path.build_filename (scratch, "units.d", "image.conf"),
                                "[x.service]\nApp=%s\n".printf (APP));
    } catch (Error e) {
        error ("%s", e.message);
    }
    failure = run_step (m, values ({}), out status, out output);
    assert_no_error (failure);
    assert_cmpint (status, CompareOperator.EQ, 0);
    assert_cmpstr (logged (), CompareOperator.EQ, "systemctl disable --now x.service\nsystemctl enable --now x.service\n");

    // A step that fails stops the ones after it
    Environment.set_variable ("FAKE_FAIL", "disable", true);
    failure = run_step (m, values ({}), out status, out output);
    Environment.unset_variable ("FAKE_FAIL");
    assert_true (failure is IOError.FAILED);
    assert_cmpstr (logged (), CompareOperator.EQ, "systemctl disable --now x.service\n");
}

void test_extension_not_listed () {
    var m = manifest ("Extensions=%s.Images.One;\n".printf (APP));
    int status;
    string output;
    foreach (unowned var verb in new string[] { "install", "remove" }) {
        var failure = run_step (m, values ({ verb, "org.other.Thing" }), out status, out output);
        assert_true (failure is ServiceError.NOT_ALLOWED);
    }
}

void test_mount () {
    var m = manifest ("Mount={caller.home}/.local/share/x/Shared\nOwner=1023:1023\n");
    int status;
    string output;

    var failure = run_step (m, values ({ "verb", "add", "folder", "/home/sam/Games" }), out status, out output);
    assert_no_error (failure);
    assert_cmpint (status, CompareOperator.EQ, 0);
    assert_cmpstr (logged (), CompareOperator.EQ, "app-mount add %s 1234 .local/share/x/Shared 1023:1023 /home/sam/Games\n".printf (APP));

    assert_no_error (run_step (m, values ({ "verb", "remove", "name", "Games" }), out status, out output));
    assert_cmpstr (logged (), CompareOperator.EQ, "app-mount remove %s 1234 Games\n".printf (APP));

    assert_no_error (run_step (m, values ({ "verb", "list" }), out status, out output));
    assert_cmpstr (logged (), CompareOperator.EQ, "app-mount list %s 1234\n".printf (APP));
    assert_cmpstr (output, CompareOperator.EQ, "listed\n");

    failure = run_step (m, values ({ "verb", "chown" }), out status, out output);
    assert_true (failure is ServiceError.FAILED);
    assert_cmpstr (logged (), CompareOperator.EQ, "");
}

void test_command_line () {
    var m = manifest ("Helper=libexec/a\nArguments=apply;\nAs=caller\nRead={store};\n");
    try {
        var argv = Runner.command (paths (), m, m.action ("a"), someone (), values ({}));
        var line = string.joinv (" ", argv);
        assert_cmpstr (argv[0], CompareOperator.EQ, "systemd-run");
        assert_true ("--property=User=1234" in argv);
        assert_true ("--setenv=OCULUS_CALLER_HOME=/home/sam" in argv);
        assert_true ("SELinuxContext=system_u:system_r:oculus_action_t:s0" in line);
        assert_true ("/store/sam" in line);
        assert_true (line.has_suffix ("-- %s apply".printf (Path.build_filename (paths ().current (APP), "libexec/a"))));
    } catch (Error e) {
        error ("%s", e.message);
    }

    // A path systemd would read as two is refused
    var spaced = someone ();
    spaced.store = "/store/a b";
    try {
        Runner.command (paths (), m, m.action ("a"), spaced, values ({}));
        assert_not_reached ();
    } catch (Error e) {
        assert_true (e is IOError.FAILED);
    }
}

void test_extra_data_stays_in_the_app () {
    var p = paths ();
    var files = Path.build_filename (p.flatpak, "app", APP, "current", "active", "files");
    assert_cmpstr (Runner.app_extra (p, APP), CompareOperator.EQ, "");
    DirUtils.create_with_parents (Path.build_filename (files, "extra"), 0700);
    assert_true (Runner.app_extra (p, APP).has_suffix ("/files/extra"));
    DirUtils.remove (Path.build_filename (files, "extra"));
    // A link out of the app's folder is no extra data
    assert_cmpint (FileUtils.symlink ("/etc", Path.build_filename (files, "extra")), CompareOperator.EQ, 0);
    assert_cmpstr (Runner.app_extra (p, APP), CompareOperator.EQ, "");
}

void test_boot_queue () {
    var p = paths ();
    assert_cmpint (Runner.queued (p).length, CompareOperator.EQ, 0);
    try {
        Runner.queue (p, APP, "a", 1234, values ({ "name", "x" }));
        Runner.queue (p, "com.example.Other", "a", 1234, values ({}));
        string text;
        FileUtils.get_contents (Path.build_filename (p.boot_queue (), APP + ",1234,a"), out text);
        var entry = Json.from_string (text).get_object ();
        assert_cmpstr (entry.get_string_member ("action"), CompareOperator.EQ, "a");
        assert_cmpint64 (entry.get_int_member ("uid"), CompareOperator.EQ, 1234);
        assert_cmpstr (entry.get_object_member ("parameters").get_string_member ("name"), CompareOperator.EQ, "x");
    } catch (Error e) {
        error ("%s", e.message);
    }
    assert_cmpint (Runner.queued (p).length, CompareOperator.EQ, 2);
    Runner.forget_queued (p, APP);
    assert_cmpstr (string.joinv (" ", Runner.queued (p)), CompareOperator.EQ, "com.example.Other,1234,a");
    assert_true (Runner.cancel (p, "com.example.Other", "a", 1234));
    assert_false (Runner.cancel (p, "com.example.Other", "a", 1234));
}

void test_damaged_download () {
    assert_true (Recovery.is_damaged_download (new IOError.FAILED ("Invalid checksum for extra data")));
    assert_true (Recovery.is_damaged_download (new IOError.FAILED ("Extra Data missing in detached metadata")));
    assert_false (Recovery.is_damaged_download (new IOError.FAILED ("No space left on device")));
}

/* What has its group's access taken back when device rules change: the nodes a bus can open, and no others */
void test_device_nodes () {
    var dev = Path.build_filename (scratch, "dev");
    foreach (unowned var file in new string[] { "hidraw0", "i2c-3", "uinput", "input/event0", "sda", "null",
                                                "bus/usb/001/002", "bus/usb/002/001" }) {
        var path = Path.build_filename (dev, file);
        assert_cmpint (DirUtils.create_with_parents (Path.get_dirname (path), 0700), CompareOperator.EQ, 0);
        try {
            FileUtils.set_contents (path, "");
        } catch (FileError e) {
            error ("%s", e.message);
        }
    }
    var nodes = new GenericArray<string> ();
    Manager.device_nodes (nodes, dev);
    nodes.sort (strcmp);
    var found = new StringBuilder ();
    foreach (unowned var node in nodes.data) {
        found.append (node.substring (dev.length + 1)).append_c (' ');
    }
    assert_cmpstr (found.str, CompareOperator.EQ, "bus/usb/001/002 bus/usb/002/001 hidraw0 i2c-3 uinput ");

    nodes = new GenericArray<string> ();
    Manager.device_nodes (nodes, Path.build_filename (scratch, "none"));
    assert_cmpuint (nodes.length, CompareOperator.EQ, 0);
}

void write_program (string name, string body) {
    var path = Path.build_filename (scratch, "bin", name);
    try {
        FileUtils.set_contents (path, "#!/bin/sh\necho \"%s $*\" >> \"%s\"\n%s\n".printf (name, log, body));
    } catch (Error e) {
        error ("%s", e.message);
    }
    FileUtils.chmod (path, 0700);
}

int main (string[] args) {
    Test.init (ref args);
    original_path = Environment.get_variable ("PATH");

    add_case ("steps", "units", test_units);
    add_case ("devices", "nodes", test_device_nodes);
    add_case ("steps", "extension-not-listed", test_extension_not_listed);
    add_case ("steps", "mount", test_mount);
    add_case ("runner", "command", test_command_line);
    add_case ("runner", "extra-data", test_extra_data_stays_in_the_app);
    add_case ("runner", "boot-queue", test_boot_queue);
    Test.add_func ("/recovery/damaged-download", test_damaged_download);
    return Test.run ();
}
