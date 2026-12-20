# oculus-app-services

Lets a Flatpak from the Oculus remote ship its own user or system services, with polkit-guarded actions, without
anything app-specific in the OS image. See `docs/adr/0031-flatpak-app-services.md` in the Oculus documentation for the
design and the policy format; `tests/example-policy.ini` is a complete policy.

- `oculus-app-servicesd`: the manager and the executor (root), `com.oculusdesktop.AppServices`.
- `oculus-app-services-agent`: the person's side, `com.oculusdesktop.AppSchedules`.
- `oculus-app-access`: what a policy asks for (`facts`), what it runs (`programs`), and approval from a terminal
  (`approve`).

```bash
meson setup build
ninja -C build
meson test -C build
```

`-Dtools-only=true` builds just `oculus-app-access`, for signing. Tests needing a real system are in `tests/vm/`.
