/*
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

namespace AppServices.Downloads {
    /* What an extension downloads besides itself, from the addresses its metadata names. Flatpak's own download size
     * leaves this out, and for an image extension it is nearly everything. */
    public uint64 extra_data_size (KeyFile? metadata) {
        uint64 total = 0;
        try {
            if (metadata == null || !metadata.has_group ("Extra Data")) {
                return 0;
            }
            // size, size1, size2 and so on, one for each file
            foreach (unowned var key in metadata.get_keys ("Extra Data")) {
                if (key.has_prefix ("size")) {
                    total += metadata.get_uint64 ("Extra Data", key);
                }
            }
        } catch (Error e) {
            warning ("Unreadable extension metadata: %s", e.message);
        }
        return total;
    }
}
