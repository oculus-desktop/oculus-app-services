/*
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/* Flatpak keeps what it has downloaded and doesn't fetch it again. A computer switched off while an image is being
 * written is left with a file of the right size and partly blank, and every later install fails on it. */
namespace AppServices.Recovery {
    /* What Flatpak says about an unusable download: "Extra data missing in detached metadata", "Invalid checksum for
     * extra data", "Invalid size for extra data" */
    public bool is_damaged_download (Error error) {
        return "extra data" in error.message.down ();
    }

    /* Forgets what was downloaded of those `refs` that aren't installed, so that they are downloaded again */
    public void forget_downloads (Flatpak.Installation installation, string remote, string[] refs) throws Error {
        foreach (unowned var reference in refs) {
            var installed = false;
            foreach (var other in installation.list_installed_refs ()) {
                installed = installed || other.format_ref () == reference;
            }
            if (!installed) {
                try {
                    installation.remove_local_ref_sync (remote, reference);
                } catch (Error e) {
                    // Nothing was downloaded of this one
                    debug ("%s: %s", reference, e.message);
                }
            }
        }
        // Only what nothing refers to any more goes
        installation.prune_local_repo ();
    }
}
