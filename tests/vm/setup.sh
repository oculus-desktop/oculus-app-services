#!/bin/bash
# In the VM: install the host component over a writable /usr and lay out a signed dummy app
set -eu
bootc usroverlay >/dev/null 2>&1 || true
systemctl stop oculus-app-servicesd oculus-app-services.path 2>/dev/null || true
pkill -x oculus-app-serv 2>/dev/null || true; sleep 1
# Something may have started the daemon again meanwhile: replace its program rather than write into it
cp -r --remove-destination /root/dest/usr/. /usr/
chcon -R -t bin_t /usr/libexec/oculus-app-services
semodule -i /usr/share/oculus/selinux/oculus-action.cil
systemd-tmpfiles --create oculus-app-services.conf
for s in /var/home/.oculus-store/*/*/*; do [ -d "$s" ] && btrfs -q subvolume delete "$s"; done
rm -rf /var/lib/oculus-services/{apps,approvals,boot-queue,generated,pending,settled}/* /var/home/.oculus-store/*
mkdir -p /usr/share/oculus/keys /root/gpg; chmod 700 /root/gpg; export GNUPGHOME=/root/gpg
gpg --list-secret-keys test@example.com >/dev/null 2>&1 || gpg -q --batch --passphrase '' --quick-gen-key test@example.com ed25519 sign
gpg --export test@example.com > /usr/share/oculus/keys/oculus-services.gpg
cat > /etc/polkit-1/rules.d/20-e2e.rules <<'R'
polkit.addRule(function(action, subject) {
  if (subject.user == "spikeu" && (action.id == "com.oculusdesktop.appservices.approve-personal" ||
      action.id == "com.oculusdesktop.appservices.approve-machine" || action.id == "com.example.App.rollback" || action.id == "com.example.App.snapshots"))
    return polkit.Result.YES;
});
R
id spikeu >/dev/null 2>&1 || useradd -m -u 1001 spikeu
loginctl enable-linger spikeu
# What the test apps need offered to them (commands.d, writable.d)
mkdir -p /usr/share/oculus-app-services/{commands.d,writable.d}
printf '[/usr/bin/%s]\n' btrfs ls id >/usr/share/oculus-app-services/commands.d/test.ini
printf '[/var/home]\nApp=com.example.App\nWhen=boot\n[/var/lib/oas-test]\nApp=com.example.App\n' \
    >/usr/share/oculus-app-services/writable.d/test.ini
systemctl daemon-reload
busctl call org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus ReloadConfig
systemctl restart polkit
systemctl restart oculus-app-servicesd
