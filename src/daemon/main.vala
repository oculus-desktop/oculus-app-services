/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

int main (string[] args) {
    var manager = new AppServices.Manager (new AppServices.Paths (), new AppServices.Layout ());
    // Held from the start, for programs that will be running from it after system extensions are merged again
    manager.paths.remember_usr ();
    var loop = new MainLoop ();

    // Before anyone's home is in use: only the queued boot actions
    if (args.length > 1 && args[1] == "--boot") {
        AppServices.Runner.run_queued.begin (manager.paths, manager, () => loop.quit ());
        loop.run ();
        return 0;
    }

    var status = 0;
    manager.watch ();
    Bus.own_name (BusType.SYSTEM, "com.oculusdesktop.AppServices", BusNameOwnerFlags.NONE, (connection) => {
        try {
            var executor = new AppServices.Executor (connection, manager);
            connection.register_object ("/com/oculusdesktop/AppServices", executor);
            connection.register_object ("/com/oculusdesktop/AppFeatures", new AppServices.Features (executor));
            Bus.own_name_on_connection (connection, "com.oculusdesktop.AppFeatures", BusNameOwnerFlags.NONE);
            // Agents answer this by reloading, and stopping what is no longer there
            manager.units_changed.connect (() => executor.approvals_changed ());
        } catch (IOError e) {
            warning ("%s", e.message);
            status = 1;
            loop.quit ();
        }
    }, () => manager.reconcile.begin (), () => {
        status = 1;
        loop.quit ();
    });
    loop.run ();
    return status;
}
