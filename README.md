# oculus-app-services

Lets a Flatpak from the Oculus remote ship its own user or system services, with polkit-guarded actions, without
anything app-specific in the OS image. See `docs/adr/0031-flatpak-app-services.md` in the Oculus documentation for the
design and the policy format; `tests/example-policy.ini` is a complete policy.

- `oculus-app-servicesd`: the manager and the executor (root), `com.oculusdesktop.AppServices`.
- `oculus-app-services-agent`: the person's side, `com.oculusdesktop.AppSchedules`.
- `oculus-app-access`: what a policy asks for (`facts`), what it runs (`programs`), and approval from a terminal
  (`approve`).

## What the host does for an action

An action may have the host itself do things, so that no program of the app needs privilege for them. Each is part of
what a person approves, and Software and the parent's request list it.

| Key | The host | Limits |
|---|---|---|
| `Stops=`, `Starts=` | stops and disables units before the program runs, enables and starts them after | only units an image package offers in `/usr/share/oculus-app-services/units.d` |
| `Sysext=<name>` | lets the action's program make `/var/lib/extensions/<name>.raw` (and nothing else in that folder); the host then runs `systemd-sysext refresh`. It adds software to the whole computer, so it is its own approval | the name is the app's own choice, `[a-z][a-z0-9_]*` |
| `Owns=/var/lib/<name>` | a system folder, directly under `/var/lib`, that only this app's actions write, made by the host | not an oculus, flatpak, systemd or similar folder, and not one the image offers |
| `Read={app.extra}` | the app's own downloaded (extra) data, read-only: the signed copies hold none of it | read only |
| `RootUser=yes` | the program runs as uid 0 of its own sandbox, not as the app's account, for a program that refuses to run as anyone else. Only the capabilities listed; `/root` is the person's folder of the store | not as the caller |
| `OnLaunch=yes` | the settings daemon (and only it) runs the action as root for the person starting the app, when the app is one of the game launchers it knows (`RunLaunchAction`); the policy is `Auth=yes`, not `Persist` | for what each person needs once, such as being let in to a shared service |
| `When=install` | the host runs the action as root each time a version of the app is put in place (so it has to cope with repeats); an app with only `install` and `uninstall` actions needs no service | its own program, no caller: `{caller.uid}` is 0 |
| `Extensions=` | installs or removes the app's own Flatpak extensions, chosen by the `install` and `remove` parameters, and reports progress (`Progress` signal) | declared by the installed app, from the Oculus remote |
| `Mount=`, `Owner=` | mounts folders a person chooses into a folder in their home, seen as `Owner`'s; an action of its own, with the `verb` parameter `add`, `remove`, `list` or `forget` | the person's own folders inside their home; `nosuid,nodev,noexec`; needs `bindfs` |

An action runs as an account of its app's own, never as root, in an empty root with only the folders it listed and the
capabilities it declared, within its policy's `Capabilities=`. It runs in the SELinux domain of
`data/oculus-action.cil`, which the image loads: it can't have anything else started with more than it holds.
`openat2` and `mount(8)` don't work there.

## What the image offers

A policy may only ask for these where the image lists them, in `/usr/share/oculus-app-services/`. A group is the name
or path, with `App=` to limit it to one app.

| Directory | Offers | Used by |
|---|---|---|
| `units.d` | units to stop and start | `Stops=`, `Starts=` |
| `commands.d` | commands (`Exec=`) | `Command=`, `Then=` |
| `writable.d` | folders to write (`When=boot` to limit it to boot) | `Write=`, `rw` in `Paths=` |
| `readable.d` | folders to read | `Read=` |
| `talk.d` | bus names (`Bus=session` or `system`) | `Talk=`, `SystemTalk=` |

`{store}` and `{caller.home}` need no offer.

## Grants

`[Policy x]` has `Name=`, `Description=`, `Capabilities=`, `Auth=` and `Persist=`. `ListGrants` and `RevokeGrant` on
`com.oculusdesktop.AppServices` list and remove what persists.

## What the host does for an app itself

`[Manifest]` may hold `IdentifyCallers=yes`, `VerifyUser=yes`, `KeepSecrets=yes` and `PanelIndicator=yes`, in a policy with or without services. Each person
allows them for themselves, as part of approving the app (a supervised account needs a parent), and may take them back.
The app needs `--system-talk-name=com.oculusdesktop.AppFeatures`, and asks at `/com/oculusdesktop/AppFeatures`, interface
`com.oculusdesktop.AppFeatures`. The name is apart from `com.oculusdesktop.AppServices`, which Flatpak gives to no
sandbox: it has these three methods and nothing else.

| Method | Answers |
|---|---|
| `IdentifyCaller (h pidfd) -> (s app_id, s name)` | which app that process is: an installed app by its sandbox, or a program of the read-only image by its path (not a shell or interpreter). Empty when that can't be told |
| `VerifyUser () -> (b)` | whether the person just gave their password or PIN; asked every time |
| `GetVaultKey (h pidfd, t address, b may_prompt) -> (s)` | `ok`, `unavailable` (no TPM), `denied` or `locked`; on `ok`, the app's 32-byte key has been written at `address` in that process |

A program the person runs outside a sandbox can start an installed app with arguments of its own, and so act as it.

`SetFeature` turns one on or off for the caller, `SetFeatureFor` for another account (an administrator or parent, whose
"off" the person cannot undo), `ListFeatures` shows how they stand, and `ListGrants` / `RevokeGrant` carry them as
`feature:<name>`. `provides` lists `feature identify-callers`, `feature keep-secrets`, `feature panel-indicator` and
`feature verify-user`.

### A panel indicator (`PanelIndicator=yes`)

The app runs `com.oculusdesktop.wingpanel --indicator=<module>` in its own sandbox, with `--socket=wayland` and
`--talk-name=com.oculusdesktop.PanelIndicators`. While the person allows it, `oculus-app-services-agent` writes the
grant the compositor needs for that drawing to `~/.config/oculus-desktop/wayland-grants/<app-id>.desktop`, which it reads
when the app next starts, and the panel asks `CheckPanelIndicator (s app_id) -> (b)` before it shows the indicator. The
grant is for the app, not only its indicator: it can draw any layer surface.

### The vault key (`KeepSecrets=yes`)

An app keeps its saved data encrypted with a key only the system holds: random, one per app and person, sealed to the
TPM and readable by root alone. The app passes a pidfd of its own process and the address of 32 bytes on its heap.

- The app must have made itself non-dumpable (`prctl(PR_SET_DUMPABLE, 0)`) first.
- Signing in with a password opens the person's vaults until they sign out (the sign-in hook of
  `oculus-desktop/oculus-keyring` leaves `/run/oculus-vault/<uid>`, naming the logind session, and it counts only
  while that session lives), so there is no prompt, however often the app
  starts.
- A saved key that can no longer be opened (TPM cleared, disk moved) gives `locked`, and after the person confirms
  a new one; the old file is kept as `<app>.cred.unreadable-<time>`.
- Otherwise, or when the process is not the installed app untouched (another command, code from a file the person can
  write, a library or plugin search path outside `/app` and `/usr`, something tracing it, or memory open to other
  programs), the person gives their password or PIN first. That opens the session, as signing in with it would.
- With `may_prompt` false nobody is asked and the answer is `locked`. An app asks this way, and waits for the answer,
  at the very start of `main()`: once it draws, graphics drivers and script engines map code of their own, and it no
  longer counts as untouched.
- Plugins an app loads later from the person's own folders (Vulkan layers, for one) are not seen by these checks.
- The key is written into the process, never sent in a reply.

This stops copied files, the keyring and most programs running as the person. It is not airtight: something that can
drive the real app, for example on a display of its own, can use what the app opens.

## What a service may have

Everything is declared in the policy, shown before approval, and refused if unknown.

| Key | Gives | Limits |
|---|---|---|
| `Devices=` | the hardware of a `[Devices x]` block: `Description`, `Hid=` (`vendor:product` or `bus:vendor:product`), `Usb=`, `Buses=` (named in `devices.d`; one with `App=`, such as `uinput`, is for that app alone) | system services; full IDs only; never security keys or smart cards. `Usb=` skips devices with a HID interface: list those under `Hid=` |
| `Session=audio` | the person's PipeWire socket | user services |
| `Paths=/x:ro;/y:rw;` | host folders | system services; writing only below `/var/lib`, `/var/opt`, `/var/cache`, `/var/log`, `/srv`, and only what `writable.d` offers |
| `Capabilities=` | the capabilities actions can list | system services |
| `Uses=other` | the sockets of another system service of the app, in `{runtime}` | `other` is persistent and uses none |

`Exec=` may hold `{runtime}` and `{state}`. A policy with `Active=yes` is only for someone at the computer.

A service is called only by its own app: its D-Bus proxy refuses everyone else, host tools and scripts included. A
system service still asks `CheckCaller` whether this caller is approved and allowed. Services with `Paths=` or
`Capabilities=` run in the same SELinux domain as root actions.

`MinPlatform=`, `NeedsLibraries=`, `NeedsPrograms=` and `Required=` say what a service needs from the computer. An app
whose required services can't run there is refused; an optional one is left out. They are not part of the approval.
`OSVersion=` is gone.

Each release says what it has: `oculus-app-access provides`, run as the image is built. Signing holds an app against
that list, and before the computer upgrades, `oculus-app-access upgrade-check` holds the installed apps against the
list of the release to come (os-image's `oculus-upgrade-check`). An upgrade that would stop one of them waits.

```bash
meson setup build
ninja -C build
meson test -C build
```

`-Dtools-only=true` builds just `oculus-app-access`, for signing. Tests needing a real system are in `tests/vm/`.
