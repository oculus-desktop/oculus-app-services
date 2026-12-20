# SPDX-License-Identifier: GPL-3.0-or-later
# SPDX-FileCopyrightText: 2026 Oculus Desktop
import importlib.machinery
import importlib.util
import os
import sys
import tempfile
import unittest

sys.dont_write_bytecode = True
loader = importlib.machinery.SourceFileLoader(
    "app_mount", os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "data", "app-mount"))
app_mount = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
loader.exec_module(app_mount)
TARGET = ".local/share/app/Shared"


class MountTest(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.home = os.path.join(os.path.realpath(self.temporary.name), "home")
        for folder in ("Pictures", ".local/share/app/Shared", ".local/share/app/data"):
            os.makedirs(os.path.join(self.home, folder))
        self.uid = os.getuid()

    def check(self, path, uid=None):
        app_mount.check_source(path, self.uid if uid is None else uid, self.home, TARGET)

    def test_a_folder_in_the_home(self):
        self.check(os.path.join(self.home, "Pictures"))
        self.check(os.path.join(self.home, ".local/share/app/data"))

    def test_refused(self):
        os.symlink("/etc", os.path.join(self.home, "link"))
        os.symlink("Pictures", os.path.join(self.home, "also"))
        for path in [self.home, os.path.dirname(self.home), "/", "/etc", "relative", self.home + "/Pictures/..",
                     self.home + "/link", self.home + "/link/ssh", self.home + "/also", self.home + "/missing",
                     self.home + "/.local", self.home + "/" + TARGET, self.home + "/.local/share/app"]:
            with self.assertRaises(app_mount.Refused, msg=path):
                self.check(path)

    def test_someone_elses_folder(self):
        with self.assertRaises(app_mount.Refused):
            self.check(os.path.join(self.home, "Pictures"), self.uid + 1)

    def test_walk_does_not_leave_the_start(self):
        base = app_mount.walk(self.home)
        self.addCleanup(os.close, base)
        with self.assertRaises(app_mount.Refused):
            app_mount.walk("../..", base)

    def test_links_at_the_start(self):
        aliases = [("/home/ada", "/var/home/ada"), ("/home", "/var/home")]
        self.assertEqual(app_mount.canonical("/home/ada/Pictures", aliases), "/var/home/ada/Pictures")
        self.assertEqual(app_mount.canonical("/homework", aliases), "/homework")

    def test_names(self):
        self.assertEqual(app_mount.share_name("/a/Pictures", []), "Pictures")
        self.assertEqual(app_mount.share_name("/a/pictures", ["Pictures"]), "pictures 2")
        self.assertEqual(app_mount.share_name("/a/..hidden:\n", []), "hidden")
        self.assertEqual(app_mount.share_name("/a/...", []), "Folder")


if __name__ == "__main__":
    unittest.main()
