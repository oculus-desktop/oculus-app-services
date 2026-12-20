/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

/* An app's share/oculus-service: checked against the signature, then copied where only root can change it, so that
 * what was verified is what runs. */
namespace AppServices {
    public errordomain BundleError {
        UNTRUSTED
    }

    namespace Bundle {
        private const string SERVICE_DIR = "share/oculus-service";

        /* The signed list: file (relative to the app's files) -> sha256 */
        private HashTable<string, string> read_list (string text) throws BundleError {
            var list = new HashTable<string, string> (str_hash, str_equal);
            foreach (unowned var line in text.split ("\n")) {
                if (line == "") {
                    continue;
                }
                var parts = line.split ("  ", 2);
                if (parts.length != 2 || !Regex.match_simple ("^[0-9a-f]{64}$", parts[0])
                    || !Parameters.valid_path (parts[1])) {
                    throw new BundleError.UNTRUSTED ("files.sha256 is malformed");
                }
                list[parts[1]] = parts[0];
            }
            return list;
        }

        /* The bytes of a file below `root`, refusing links and anything that isn't a regular file */
        private uint8[] read (string root, string relative) throws Error {
            var path = root;
            foreach (unowned var part in relative.split ("/")) {
                path = Path.build_filename (path, part);
                if (FileUtils.test (path, FileTest.IS_SYMLINK)) {
                    throw new BundleError.UNTRUSTED ("%s is a link", relative);
                }
            }
            if (!FileUtils.test (path, FileTest.IS_REGULAR)) {
                throw new BundleError.UNTRUSTED ("%s is not a file", relative);
            }
            uint8[] data;
            FileUtils.get_data (path, out data);
            return data;
        }

        private void put (string path, uint8[] data, int mode) throws Error {
            if (DirUtils.create_with_parents (Path.get_dirname (path), 0755) != 0) {
                throw new IOError.FAILED ("Could not create %s", Path.get_dirname (path));
            }
            FileUtils.set_data (path, data);
            FileUtils.chmod (path, mode);
        }

        /* Verifies the app at `files` and copies what the signature covers into `target`. Everything is checked on
         * the bytes that were written, not on what is in the app's folder afterwards. */
        public async Manifest install (Paths paths, string app_id, string files, string target) throws Error {
            var staging = target + ".new";
            if (FileUtils.test (staging, FileTest.EXISTS)) {
                remove_tree (File.new_for_path (staging));
            }
            var list_name = SERVICE_DIR + "/files.sha256";
            var signature_name = SERVICE_DIR + "/files.sig";
            var list_data = read (files, list_name);
            put (Path.build_filename (staging, list_name), list_data, 0644);
            put (Path.build_filename (staging, signature_name), read (files, signature_name), 0644);

            string output;
            var status = yield run ({ "gpgv", "--keyring", paths.key, Path.build_filename (staging, signature_name),
                             Path.build_filename (staging, list_name) }, out output);
            if (status != 0) {
                throw new BundleError.UNTRUSTED ("The signature is not Oculus Desktop's");
            }

            var listed = read_list ((string) terminated (list_data));
            var policy_name = SERVICE_DIR + "/policy.ini";
            if (listed[policy_name] == null) {
                throw new BundleError.UNTRUSTED ("policy.ini is not signed");
            }
            foreach (unowned var name in listed.get_keys ()) {
                var data = read (files, name);
                if (Checksum.compute_for_data (ChecksumType.SHA256, data) != listed[name]) {
                    throw new BundleError.UNTRUSTED ("%s does not match the signature", name);
                }
                var program = name.has_prefix ("libexec/") || name.has_prefix ("bin/");
                put (Path.build_filename (staging, name), data, program ? 0755 : 0644);
            }

            uint8[] policy;
            FileUtils.get_data (Path.build_filename (staging, policy_name), out policy);
            var manifest = Manifest.parse (app_id, (string) terminated (policy));
            foreach (unowned var program in manifest.programs ()) {
                if (listed[program] == null) {
                    throw new BundleError.UNTRUSTED ("%s is not signed", program);
                }
                // systemd may only run what is labelled as a program
                yield must_run ({ "chcon", "-t", "bin_t", Path.build_filename (staging, program) });
            }
            if (manifest.os_version != "" && manifest.os_version != os_version (paths)) {
                throw new BundleError.UNTRUSTED ("Built for Oculus Desktop %s", manifest.os_version);
            }

            if (FileUtils.test (target, FileTest.EXISTS)) {
                remove_tree (File.new_for_path (target));
            }
            if (FileUtils.rename (staging, target) != 0) {
                throw new IOError.FAILED ("Could not put %s in place", target);
            }
            return manifest;
        }

        private uint8[] terminated (uint8[] data) {
            var copy = new uint8[data.length + 1];
            Memory.copy (copy, data, data.length);
            return copy;
        }

        private string os_version (Paths paths) throws Error {
            string text;
            FileUtils.get_contents (paths.os_release, out text);
            foreach (unowned var line in text.split ("\n")) {
                if (line.has_prefix ("VERSION_ID=")) {
                    return line.substring (11).replace ("\"", "");
                }
            }
            return "";
        }
    }
}
