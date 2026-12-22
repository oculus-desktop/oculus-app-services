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

/* ---- The features, asked for over a private bus, with a polkit of our own ---- */

[CCode (cname = "syscall", cheader_filename = "unistd.h,sys/syscall.h")]
extern long pidfd_call (long number, long pid, long flags);
[CCode (cname = "SYS_pidfd_open", cheader_filename = "sys/syscall.h")]
extern const long PIDFD_OPEN;

const string VAULT = "com.example.Vault";

[DBus (name = "org.freedesktop.PolicyKit1.Authority")]
public class FakePolkit : Object {
    [DBus (visible = false)]
    public bool allow = true;
    [DBus (visible = false)]
    public string asked = "";

    [DBus (signature = "(bba{ss})")]
    public Variant check_authorization (
        [DBus (signature = "(sa{sv})")] Variant subject, string action_id,
        [DBus (signature = "a{ss}")] Variant details, uint flags, string cancellation_id) throws Error {
        asked = action_id;
        return new Variant.tuple ({ new Variant.boolean (allow), new Variant.boolean (false),
                                    new Variant.parsed ("@a{ss} {}") });
    }
}

delegate void Call () throws Error;

/* Runs the loop until the call is answered */
Variant? call (DBusConnection bus, string method, Variant? parameters, out Error? failure, UnixFDList? fds = null) {
    var loop = new MainLoop ();
    Variant? result = null;
    Error? error = null;
    // What the host does for an app is asked under a name of its own
    var name = method == "IdentifyCaller" || method == "VerifyUser" || method == "GetVaultKey"
        ? "AppFeatures" : "AppServices";
    bus.call_with_unix_fd_list.begin (bus.unique_name, "/com/oculusdesktop/" + name, "com.oculusdesktop." + name,
                                      method, parameters, null, DBusCallFlags.NONE, -1, fds, null, (object, res) => {
        try {
            UnixFDList passed;
            result = bus.call_with_unix_fd_list.end (res, out passed);
        } catch (Error e) {
            error = e;
        }
        loop.quit ();
    });
    loop.run ();
    failure = error;
    return result;
}

void put (string path, string text) throws Error {
    DirUtils.create_with_parents (Path.get_dirname (path), 0755);
    FileUtils.set_contents (path, text);
}

/* What the test's process looks like to the daemon: an installed app's, or (null) a program outside a sandbox */
void look_like (Paths p, string? app_id) throws Error {
    var info = Path.build_filename (p.proc, ((int) Posix.getpid ()).to_string (), "root", ".flatpak-info");
    if (app_id == null) {
        FileUtils.unlink (info);
    } else {
        put (info, "[Application]\nname=%s\n[Instance]\napp-path=%s/app/%s/x/files\n".printf (app_id, p.flatpak, app_id));
    }
}

/* A process as the daemon sees it: the installed vault app, running its own program, or changed as `bad` says */
void vault_process (Paths p, uint pid, string bad) throws Error {
    var folder = Path.build_filename (p.proc, pid.to_string ());
    var deploy = Path.build_filename (p.flatpak, "app", VAULT, "x");
    var program = Path.build_filename (deploy, "files", "bin", "vault");
    put (program, "the program");
    put (Path.build_filename (deploy, "metadata"), "[Application]\nname=%s\ncommand=vault\n".printf (VAULT));
    put (Path.build_filename (folder, "root", ".flatpak-info"),
         "[Application]\nname=%s\n[Instance]\napp-path=%s/files\n".printf (VAULT, deploy));
    FileUtils.unlink (Path.build_filename (folder, "exe"));
    var other = Path.build_filename (scratch, "other-program");
    put (other, "another");
    assert_cmpint (FileUtils.symlink (bad == "command" ? other : program,
                                      Path.build_filename (folder, "exe")), CompareOperator.EQ, 0);
    put (Path.build_filename (folder, "maps"),
         "1000-2000 rw-p 00000000 00:00 0 [heap]\n00003000-00004000 r-xp 00000000 08:01 7 /app/bin/vault\n"
         + (bad == "preload" ? "5000-6000 r-xp 00000000 08:01 8 /var/home/sam/evil.so\n" : ""));
    DirUtils.create_with_parents (Path.build_filename (folder, "map_files"), 0755);
    put (Path.build_filename (folder, "map_files", "3000-4000"), "");
    // A mapping of a file that is not there stands for one the system did not write
    FileUtils.unlink (Path.build_filename (folder, "map_files", "5000-6000"));
    var uid = (uint) Posix.getuid () + (bad == "account" ? 1 : 0);
    put (Path.build_filename (folder, "status"), "Name:\tvault\nTracerPid:\t%s\nUid:\t%u\t%u\t%u\t%u\n"
         .printf (bad == "traced" ? "9" : "0", uid, uid, uid, uid));
    var environment = "LD_LIBRARY_PATH=/app/lib\nHOME=/var/home/sam\n"
        + (bad == "modules" ? "GIO_EXTRA_MODULES=/usr/lib64/gio:/var/home/sam/modules\n" : "")
        + (bad == "loader" ? "LD_PRELOAD=/usr/lib64/any.so\n" : "");
    // As the kernel gives them, each ended by a zero byte
    var bytes = environment.data.copy ();
    for (var i = 0; i < bytes.length; i++) {
        if (bytes[i] == '\n') {
            bytes[i] = 0;
        }
    }
    FileUtils.set_data (Path.build_filename (folder, "environ"), bytes);
    var zeros = new uint8[8192];
    FileUtils.set_data (Path.build_filename (folder, "mem"), zeros);
}

uint8[] written (Paths p, uint pid) throws Error {
    uint8[] memory;
    FileUtils.get_data (Path.build_filename (p.proc, pid.to_string (), "mem"), out memory);
    return memory[0x1000:0x1020];
}

void test_vault () {
    var test_bus = new TestDBus (TestDBusFlags.NONE);
    test_bus.up ();
    try {
        var p = paths ();
        p.proc = Path.build_filename (scratch, "proc");
        p.unlocked = Path.build_filename (scratch, "unlocked");
        p.logind = Path.build_filename (scratch, "logind");
        var me = "%u".printf ((uint) Posix.getuid ());
        put (Path.build_filename (p.logind, "users", me), "NAME=sam\nDISPLAY=7\n");
        put (Path.build_filename (p.logind, "sessions", "7"), "UID=%s\nSTATE=active\n".printf (me));
        p.trusted_uid = (uint) Posix.getuid ();
        p.private_uid = (uint) Posix.getuid ();
        // Stands in for systemd-creds: "sealing" keeps the bytes as they are
        var creds = Path.build_filename (scratch, "creds.sh");
        put (creds, "if [ \"$1\" = encrypt ]; then cat; else cat \"$3\"; fi\n");
        p.creds = { "/bin/sh", creds };
        p.tpm_check = { "true" };
        var layout = new Layout ();
        layout.approvals = Path.build_filename (scratch, "approvals");
        var manager = new Manager (p, layout);
        put (Path.build_filename (p.current (VAULT), "share", "oculus-service", "policy.ini"),
             "[Manifest]\nApp=com.example.Vault\nKeepSecrets=yes\n");

        var bus = new DBusConnection.for_address_sync (
            test_bus.get_bus_address (),
            DBusConnectionFlags.AUTHENTICATION_CLIENT | DBusConnectionFlags.MESSAGE_BUS_CONNECTION);
        var polkit = new FakePolkit ();
        bus.register_object ("/org/freedesktop/PolicyKit1/Authority", polkit);
        var named = new MainLoop ();
        Bus.own_name_on_connection (bus, "org.freedesktop.PolicyKit1", BusNameOwnerFlags.NONE, () => named.quit ());
        named.run ();
        var executor = new Executor (bus, manager);
        bus.register_object ("/com/oculusdesktop/AppServices", executor);
        bus.register_object ("/com/oculusdesktop/AppFeatures", new Features (executor));

        var pid = (uint) Posix.getpid ();
        var handles = new UnixFDList ();
        handles.append ((int) pidfd_call (PIDFD_OPEN, pid, 0));
        var ask = new Variant ("(htb)", 0, (uint64) 0x1000, true);
        var quietly = new Variant ("(htb)", 0, (uint64) 0x1000, false);
        var none = new uint8[32];
        Error? failure;

        vault_process (p, pid, "");
        call (bus, "GetVaultKey", ask, out failure, handles);
        assert_true (failure.message.contains ("NotAllowed"));
        look_like (p, null);
        call (bus, "SetFeature", new Variant ("(ssb)", VAULT, "keep-secrets", true), out failure);
        assert_no_error (failure);
        vault_process (p, pid, "");

        // Not signed in with a password: asked quietly, it says so and prompts nobody
        polkit.asked = "";
        var quiet = call (bus, "GetVaultKey", quietly, out failure, handles);
        assert_cmpstr (quiet.get_child_value (0).get_string (), CompareOperator.EQ, "locked");
        assert_cmpstr (polkit.asked, CompareOperator.EQ, "");

        // Prompted, the person says no
        polkit.allow = false;
        var reply = call (bus, "GetVaultKey", ask, out failure, handles);
        assert_no_error (failure);
        assert_cmpstr (reply.get_child_value (0).get_string (), CompareOperator.EQ, "denied");
        assert_cmpint (Memory.cmp (written (p, pid), none, 32), CompareOperator.EQ, 0);

        // Yes: the key is written into the process, and the vault stays open without asking again
        polkit.allow = true;
        reply = call (bus, "GetVaultKey", ask, out failure, handles);
        assert_cmpstr (reply.get_child_value (0).get_string (), CompareOperator.EQ, "ok");
        assert_cmpstr (polkit.asked, CompareOperator.EQ, "com.oculusdesktop.appservices.unlock-vault");
        var first = written (p, pid);
        assert_cmpint (Memory.cmp (first, none, 32), CompareOperator.NE, 0);
        polkit.asked = "";
        vault_process (p, pid, "");
        reply = call (bus, "GetVaultKey", ask, out failure, handles);
        assert_cmpstr (reply.get_child_value (0).get_string (), CompareOperator.EQ, "ok");
        assert_cmpstr (polkit.asked, CompareOperator.EQ, "");
        assert_cmpint (Memory.cmp (written (p, pid), first, 32), CompareOperator.EQ, 0);

        // Open, so a quiet request is answered
        vault_process (p, pid, "");
        quiet = call (bus, "GetVaultKey", quietly, out failure, handles);
        assert_cmpstr (quiet.get_child_value (0).get_string (), CompareOperator.EQ, "ok");

        // Confirming for one that is no longer untouched opens the session too, as a password sign-in would
        FileUtils.unlink (Path.build_filename (p.unlocked, "%u".printf ((uint) Posix.getuid ())));
        vault_process (p, pid, "preload");
        reply = call (bus, "GetVaultKey", ask, out failure, handles);
        assert_cmpstr (reply.get_child_value (0).get_string (), CompareOperator.EQ, "ok");
        vault_process (p, pid, "");
        quiet = call (bus, "GetVaultKey", quietly, out failure, handles);
        assert_cmpstr (quiet.get_child_value (0).get_string (), CompareOperator.EQ, "ok");

        // The session the mark names has ended, or is on its way out: nobody is signed in by it
        var session = Path.build_filename (p.logind, "sessions", "7");
        polkit.allow = false;
        put (session, "UID=%s\nSTATE=closing\n".printf (me));
        vault_process (p, pid, "");
        quiet = call (bus, "GetVaultKey", quietly, out failure, handles);
        assert_cmpstr (quiet.get_child_value (0).get_string (), CompareOperator.EQ, "locked");
        FileUtils.unlink (session);
        quiet = call (bus, "GetVaultKey", quietly, out failure, handles);
        assert_cmpstr (quiet.get_child_value (0).get_string (), CompareOperator.EQ, "locked");
        put (session, "UID=%s\nSTATE=active\n".printf (me));

        // With no desktop session to tie it to, a confirmation opens nothing for later
        polkit.allow = true;
        FileUtils.unlink (Path.build_filename (p.unlocked, me));
        put (Path.build_filename (p.logind, "users", me), "NAME=sam\n");
        reply = call (bus, "GetVaultKey", ask, out failure, handles);
        assert_cmpstr (reply.get_child_value (0).get_string (), CompareOperator.EQ, "ok");
        quiet = call (bus, "GetVaultKey", quietly, out failure, handles);
        assert_cmpstr (quiet.get_child_value (0).get_string (), CompareOperator.EQ, "locked");
        put (Path.build_filename (p.logind, "users", me), "NAME=sam\nDISPLAY=7\n");
        reply = call (bus, "GetVaultKey", ask, out failure, handles);
        polkit.allow = false;

        // A process that was changed is asked about, open vault or not
        polkit.allow = false;
        foreach (var bad in new string[] { "command", "preload", "traced", "modules", "loader" }) {
            vault_process (p, pid, bad);
            quiet = call (bus, "GetVaultKey", quietly, out failure, handles);
            assert_cmpstr (quiet.get_child_value (0).get_string (), CompareOperator.EQ, "locked");
            polkit.asked = "";
            reply = call (bus, "GetVaultKey", ask, out failure, handles);
            assert_cmpstr (reply.get_child_value (0).get_string (), CompareOperator.EQ, "denied");
            assert_cmpstr (polkit.asked, CompareOperator.EQ, "com.oculusdesktop.appservices.unlock-vault");
        }

        // Another account's process is never given this one's key
        vault_process (p, pid, "account");
        call (bus, "GetVaultKey", ask, out failure, handles);
        assert_true (failure != null);

        // Only private memory without a file behind it is written
        vault_process (p, pid, "");
        call (bus, "GetVaultKey", new Variant ("(htb)", 0, (uint64) 0x3000, true), out failure, handles);
        assert_true (failure != null);
        call (bus, "GetVaultKey", new Variant ("(htb)", 0, (uint64) 0x1ff0, true), out failure, handles);
        assert_true (failure != null);

        // A saved key that can't be opened any more is replaced only once the person confirms, and is kept
        var cred = Path.build_filename (p.state, "vault", me, "com.example.Vault.cred");
        FileUtils.set_contents (cred, "not a key");
        vault_process (p, pid, "");
        polkit.allow = true;
        call (bus, "GetVaultKey", ask, out failure, handles);
        polkit.allow = false;
        vault_process (p, pid, "");
        quiet = call (bus, "GetVaultKey", quietly, out failure, handles);
        assert_cmpstr (quiet.get_child_value (0).get_string (), CompareOperator.EQ, "ok");
        var good = written (p, pid);
        FileUtils.set_contents (cred, "not a key");
        vault_process (p, pid, "");
        quiet = call (bus, "GetVaultKey", quietly, out failure, handles);
        assert_cmpstr (quiet.get_child_value (0).get_string (), CompareOperator.EQ, "locked");
        reply = call (bus, "GetVaultKey", ask, out failure, handles);
        assert_cmpstr (reply.get_child_value (0).get_string (), CompareOperator.EQ, "denied");
        string left;
        FileUtils.get_contents (cred, out left);
        assert_cmpstr (left, CompareOperator.EQ, "not a key");
        polkit.allow = true;
        reply = call (bus, "GetVaultKey", ask, out failure, handles);
        assert_cmpstr (reply.get_child_value (0).get_string (), CompareOperator.EQ, "ok");
        assert_cmpint (Memory.cmp (written (p, pid), good, 32), CompareOperator.NE, 0);
        var kept = 0;
        var folder = Dir.open (Path.get_dirname (cred));
        string? name;
        while ((name = folder.read_name ()) != null) {
            if (name.has_prefix ("com.example.Vault.cred.unreadable-")) {
                kept++;
            }
        }
        assert_cmpint (kept, CompareOperator.GE, 1);

        p.tpm_check = { "false" };
        reply = call (bus, "GetVaultKey", ask, out failure, handles);
        assert_cmpstr (reply.get_child_value (0).get_string (), CompareOperator.EQ, "unavailable");
    } catch (Error e) {
        assert_no_error (e);
    }
    test_bus.down ();
}

/* The panel asks before it shows an app's indicator: only for an installed app that asks, allowed by this person */
void test_panel_indicator () {
    var test_bus = new TestDBus (TestDBusFlags.NONE);
    test_bus.up ();
    try {
        var p = paths ();
        p.proc = Path.build_filename (scratch, "proc");
        var layout = new Layout ();
        layout.approvals = Path.build_filename (scratch, "approvals");
        var manager = new Manager (p, layout);
        put (Path.build_filename (p.current (VAULT), "share", "oculus-service", "policy.ini"),
             "[Manifest]\nApp=com.example.Vault\nPanelIndicator=yes\n");
        var bus = new DBusConnection.for_address_sync (
            test_bus.get_bus_address (),
            DBusConnectionFlags.AUTHENTICATION_CLIENT | DBusConnectionFlags.MESSAGE_BUS_CONNECTION);
        bus.register_object ("/com/oculusdesktop/AppServices", new Executor (bus, manager));
        var uid = (uint) Posix.getuid ();
        Error? failure;
        var ask = new Variant ("(s)", VAULT);

        look_like (p, null);
        var reply = call (bus, "CheckPanelIndicator", ask, out failure);
        assert_no_error (failure);
        assert_false (reply.get_child_value (0).get_boolean ());

        manager.approvals.allow_feature (VAULT, uid, PANEL_INDICATOR);
        reply = call (bus, "CheckPanelIndicator", ask, out failure);
        assert_true (reply.get_child_value (0).get_boolean ());
        reply = call (bus, "CheckPanelIndicator", new Variant ("(s)", "org.example.Browser"), out failure);
        assert_false (reply.get_child_value (0).get_boolean ());

        manager.approvals.turn_off (VAULT, uid, PANEL_INDICATOR);
        reply = call (bus, "CheckPanelIndicator", ask, out failure);
        assert_false (reply.get_child_value (0).get_boolean ());

        // An app has no say in this
        look_like (p, VAULT);
        call (bus, "CheckPanelIndicator", ask, out failure);
        assert_true (failure != null && failure.message.contains ("An app may not ask this"));
        bus.close_sync ();
    } catch (Error e) {
        Test.fail_printf ("%s", e.message);
    }
    test_bus.down ();
}

void test_features () {
    var test_bus = new TestDBus (TestDBusFlags.NONE);
    test_bus.up ();
    try {
        var p = paths ();
        p.proc = Path.build_filename (scratch, "proc");
        var layout = new Layout ();
        layout.approvals = Path.build_filename (scratch, "approvals");
        var manager = new Manager (p, layout);
        put (Path.build_filename (p.current (VAULT), "share", "oculus-service", "policy.ini"),
             "[Manifest]\nApp=com.example.Vault\nIdentifyCallers=yes\nVerifyUser=yes\n");

        var bus = new DBusConnection.for_address_sync (
            test_bus.get_bus_address (),
            DBusConnectionFlags.AUTHENTICATION_CLIENT | DBusConnectionFlags.MESSAGE_BUS_CONNECTION);
        var polkit = new FakePolkit ();
        bus.register_object ("/org/freedesktop/PolicyKit1/Authority", polkit);
        var named = new MainLoop ();
        Bus.own_name_on_connection (bus, "org.freedesktop.PolicyKit1", BusNameOwnerFlags.NONE, () => named.quit ());
        named.run ();
        var executor = new Executor (bus, manager);
        bus.register_object ("/com/oculusdesktop/AppServices", executor);
        bus.register_object ("/com/oculusdesktop/AppFeatures", new Features (executor));

        var uid = (uint) Posix.getuid ();
        Posix.Stat mine;
        Posix.stat ("/proc/self", out mine);
        Error? failure;

        // Allowed, and started the moment Flatpak put it in place: answered once it is set up
        put (Path.build_filename (p.flatpak, "app", VAULT, "current", "active", "files", "share", "oculus-service",
                                  "policy.ini"), "[Manifest]\n");
        var set_up = Path.build_filename (p.current (VAULT), "share", "oculus-service", "policy.ini");
        string policy;
        FileUtils.get_contents (set_up, out policy);
        FileUtils.unlink (set_up);
        manager.approvals.allow_feature (VAULT, uid, VERIFY_USER);
        look_like (p, VAULT);
        Timeout.add (300, () => {
            put (set_up, policy);
            return Source.REMOVE;
        });
        var early = call (bus, "VerifyUser", null, out failure);
        assert_no_error (failure);
        assert_true (early.get_child_value (0).get_boolean ());
        manager.approvals.turn_off (VAULT, uid, VERIFY_USER);

        // A sandboxed app that nobody allowed anything is told nothing
        look_like (p, VAULT);
        call (bus, "VerifyUser", null, out failure);
        assert_true (failure.message.contains ("NotAllowed"));

        // The person allows it, as Software does; the switch is theirs from a program of the system
        look_like (p, null);
        call (bus, "SetFeature", new Variant ("(ssb)", VAULT, "verify-user", true), out failure);
        assert_no_error (failure);
        assert_cmpstr (polkit.asked, CompareOperator.EQ, "com.oculusdesktop.appservices.approve-personal");
        call (bus, "SetFeature", new Variant ("(ssb)", VAULT, "identify-callers", true), out failure);
        assert_no_error (failure);

        look_like (p, VAULT);
        var reply = call (bus, "VerifyUser", null, out failure);
        assert_true (reply.get_child_value (0).get_boolean ());
        assert_cmpstr (polkit.asked, CompareOperator.EQ, "com.oculusdesktop.appservices.verify-user");
        polkit.allow = false;
        reply = call (bus, "VerifyUser", null, out failure);
        assert_false (reply.get_child_value (0).get_boolean ());
        polkit.allow = true;

        // Which app another process is
        var other = new Subprocess.newv ({ "sleep", "60" }, SubprocessFlags.NONE);
        var pid = other.get_identifier ();
        put (Path.build_filename (p.proc, pid, "root", ".flatpak-info"),
             "[Application]\nname=org.example.Browser\n[Instance]\napp-path=%s/app/org.example.Browser/x/files\n"
             .printf (p.flatpak));
        var handles = new UnixFDList ();
        var handle = (int) pidfd_call (PIDFD_OPEN, int.parse (pid), 0);
        handles.append (handle);
        reply = call (bus, "IdentifyCaller", new Variant ("(h)", 0), out failure, handles);
        assert_no_error (failure);
        string app_id, name;
        reply.get ("(ss)", out app_id, out name);
        assert_cmpstr (app_id, CompareOperator.EQ, "org.example.Browser");

        // Once it has ended it is nobody
        other.force_exit ();
        other.wait ();
        reply = call (bus, "IdentifyCaller", new Variant ("(h)", 0), out failure, handles);
        reply.get ("(ss)", out app_id, out name);
        assert_cmpstr (app_id, CompareOperator.EQ, "");
        Posix.close (handle);

        // Let through to ask who is calling, an app gets no further than that
        foreach (var method in new string[] { "ListGrants", "MountAll", "UnmountAll", "Reconcile" }) {
            call (bus, method, null, out failure);
            assert_true (failure != null && failure.message.contains ("An app may not ask this"));
        }
        call (bus, "SetFeature", new Variant ("(ssb)", VAULT, "verify-user", false), out failure);
        assert_true (failure != null);
        call (bus, "RevokeGrant", new Variant ("(ss)", VAULT, "feature:verify-user"), out failure);
        assert_true (failure != null);
        assert_true (manager.approvals.allows (VAULT, uid, VERIFY_USER));

        // Security & Privacy lists it and takes it back, without a password
        look_like (p, null);
        reply = call (bus, "ListGrants", null, out failure);
        assert_true (reply.get_child_value (0).get_string ().contains ("feature:verify-user"));
        polkit.asked = "";
        call (bus, "RevokeGrant", new Variant ("(ss)", VAULT, "feature:verify-user"), out failure);
        assert_no_error (failure);
        assert_cmpstr (polkit.asked, CompareOperator.EQ, "");
        look_like (p, VAULT);
        call (bus, "VerifyUser", null, out failure);
        assert_true (failure.message.contains ("NotAllowed"));

        // A parent turns one off for an account. Only a person's: the test may itself run as root, as CI does.
        look_like (p, null);
        var child = uid >= 1000 ? uid + 1 : 1000;
        call (bus, "SetFeatureFor", new Variant ("(ussb)", child, VAULT, "identify-callers", false), out failure);
        assert_no_error (failure);
        assert_cmpstr (polkit.asked, CompareOperator.EQ, "com.oculusdesktop.appservices.approve-machine");
        assert_true (manager.approvals.blocked (VAULT, child, IDENTIFY_CALLERS));
        reply = call (bus, "ListFeatures", new Variant ("(u)", child), out failure);
        var rows = Json.from_string (reply.get_child_value (0).get_string ()).get_array ();
        assert_cmpuint (rows.get_length (), CompareOperator.EQ, 2);
        assert_true (rows.get_object_element (0).get_boolean_member ("blocked"));
        call (bus, "SetFeatureFor", new Variant ("(ussb)", child, VAULT, "identify-callers", true), out failure);
        assert_no_error (failure);
        assert_true (manager.approvals.allows (VAULT, child, IDENTIFY_CALLERS));
        call (bus, "SetFeatureFor", new Variant ("(ussb)", 0, VAULT, "identify-callers", true), out failure);
        assert_true (failure.message.contains ("Not a person"));

        // What a parent turned off, the person cannot turn back on
        manager.approvals.block (VAULT, uid, IDENTIFY_CALLERS, true);
        call (bus, "SetFeature", new Variant ("(ssb)", VAULT, "identify-callers", true), out failure);
        assert_true (failure.message.contains ("parent"));
        manager.approvals.block (VAULT, uid, IDENTIFY_CALLERS, false);
        manager.approvals.allow_feature (VAULT, uid, IDENTIFY_CALLERS);

        // Refused at the password prompt, nothing changes
        polkit.allow = false;
        call (bus, "SetFeature", new Variant ("(ssb)", VAULT, "verify-user", true), out failure);
        assert_true (failure.message.contains ("Not authorized"));
        call (bus, "SetFeatureFor", new Variant ("(ussb)", child, VAULT, "identify-callers", false), out failure);
        assert_true (failure.message.contains ("Not authorized"));
        assert_false (manager.approvals.blocked (VAULT, child, IDENTIFY_CALLERS));
        assert_true (manager.approvals.allows (VAULT, uid, IDENTIFY_CALLERS));
        call (bus, "SetFeature", new Variant ("(ssb)", "org.example.Browser", "verify-user", true), out failure);
        assert_true (failure.message.contains ("does not ask"));

        bus.close_sync ();
    } catch (Error e) {
        Test.fail_printf ("%s", e.message);
    }
    test_bus.down ();
}

/* A sysext that was never merged has no list of units: that is none, not a string to split (it logged an assertion) */
void test_recorded_units () {
    var dir = DirUtils.make_tmp ("units-XXXXXX");
    var file = Path.build_filename (dir, "easyanticheat_eos");
    assert (Steps.recorded_units (file).length == 0);
    FileUtils.set_contents (file, "a.socket\nb.service\n");
    var units = Steps.recorded_units (file);
    assert (units.length == 3 && units[0] == "a.socket" && units[1] == "b.service" && units[2] == "");
    FileUtils.set_contents (file, "");
    assert (Steps.recorded_units (file).length == 0);
    FileUtils.unlink (file);
    DirUtils.remove (dir);
}

int main (string[] args) {
    Test.init (ref args);
    original_path = Environment.get_variable ("PATH");

    add_case ("steps", "units", test_units);
    add_case ("devices", "nodes", test_device_nodes);
    add_case ("steps", "extension-not-listed", test_extension_not_listed);
    add_case ("steps", "mount", test_mount);
    add_case ("steps", "recorded-units", test_recorded_units);
    add_case ("runner", "command", test_command_line);
    add_case ("runner", "extra-data", test_extra_data_stays_in_the_app);
    add_case ("runner", "boot-queue", test_boot_queue);
    add_case ("features", "over-the-bus", test_features);
    add_case ("features", "panel-indicator", test_panel_indicator);
    add_case ("features", "vault", test_vault);
    Test.add_func ("/recovery/damaged-download", test_damaged_download);
    return Test.run ();
}
