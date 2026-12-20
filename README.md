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
| `Extensions=` | installs or removes the app's own Flatpak extensions, chosen by the `install` and `remove` parameters, and reports progress (`Progress` signal) | declared by the installed app, from the Oculus remote |
| `Mount=`, `Owner=` | mounts folders a person chooses into a folder in their home, seen as `Owner`'s; an action of its own, with the `verb` parameter `add`, `remove`, `list` or `forget` | the person's own folders inside their home; `nosuid,nodev,noexec`; needs `bindfs` |

Root actions run in the SELinux domain of `data/oculus-action.cil`, which the image loads: they can't have anything
else started with more than they hold.

```bash
meson setup build
ninja -C build
meson test -C build
```

`-Dtools-only=true` builds just `oculus-app-access`, for signing. Tests needing a real system are in `tests/vm/`.
