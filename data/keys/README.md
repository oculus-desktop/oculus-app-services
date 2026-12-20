Put the public half of the Oculus service signing key here as `oculus-services.gpg` (binary, `gpg --export`). Also copy
it to `flatpak-remote/signing/services.gpg`. The private half is the `OCULUS_SERVICE_KEY` secret of flatpak-remote's
`publish` environment and is never committed.
