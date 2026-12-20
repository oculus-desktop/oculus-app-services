# Virtual machine tests

These need a throwaway Oculus Desktop VM with SELinux enforcing, a subvolume home for a user `spikeu` (uid 1001) and
root SSH. They replace files under `/usr` (`bootc usroverlay`), so never run them on a real computer.

Copy `meson install --destdir` output to `/root/dest` and these scripts to `/root`, then:

| Script | Checks |
|---|---|
| `setup.sh` | installs the host component with a throwaway signing key and a dummy app (`app.sh`) |
| `contain.sh` | the SELinux domain of root actions: ordinary work succeeds, every way out is refused |
| `mount.sh spikeu` | shared folders: mounted with the owner asked for, refused outside the home, gone when forgotten |
| `run.sh` | services, actions, approval, refusals |
| `gate.sh` | real installs and updates through Flatpak's deploy gate (needs the patched Flatpak in `/usr`) |
| `personal.sh` | an app with only user services: each person allows it, and it can't be installed for one person alone (needs the patched Flatpak) |
| `extension.sh` | an action installs and removes an extension from an OCI remote, served by `oci.py`; a root action runs as the app is uninstalled |
| `schedules.sh` | changing when a system service runs |
| `devices.sh` | hardware given to a service and taken back, the socket between services, host folders, capabilities, audio, `CheckCaller` and requirements (QEMU arguments are in the script) |
| `approvefor.sh` | a parent's approval recorded by the family service (needs Strata in `/root/strata`) |

`oculus-strata/tests/vm/strata.sh` runs Strata's real services the same way, after `setup.sh`.
