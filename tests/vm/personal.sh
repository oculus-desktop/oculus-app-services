#!/bin/bash
# In the VM, after setup.sh: an app with only user services. It is installed for everyone like any other, each person
# allows it for themselves, and nobody can install it for themselves alone (needs the patched Flatpak in /usr).
export GNUPGHOME=/root/gpg
check() { local name=$1; shift; local out; if out=$("$@" 2>&1); then echo "PASS $name"; else echo "FAIL $name: $(echo "$out" | tail -3 | tr '\n' ' ' | cut -c1-300)"; fi; }
refused() { local text=$1; shift; local out; if out=$("$@" 2>&1); then echo "was allowed"; return 1; fi; echo "$out"; grep -q "$text" <<<"$out"; }
ID=com.example.Mine; W=/tmp/personal; rm -rf $W; mkdir -p $W
flatpak uninstall -y --system $ID >/dev/null 2>&1; flatpak remote-delete --system --force gatesrc >/dev/null 2>&1
rm -rf /var/lib/oculus-services/{apps,approvals,generated,pending}/*
cp /var/lib/flatpak/repo/config $W/config.saved
trap 'cp $W/config.saved /var/lib/flatpak/repo/config' EXIT

U=(runuser -u spikeu -- env XDG_RUNTIME_DIR=/run/user/1001 DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1001/bus)

rm -rf $W/app; mkdir -p $W/app/files/share/oculus-service $W/app/files/libexec $W/app/export
printf '[Application]\nname=%s\nruntime=com.oculusdesktop.Platform/x86_64/27.0\nsdk=com.oculusdesktop.Sdk/x86_64/27.0\n' $ID >$W/app/metadata
cat >$W/app/files/share/oculus-service/policy.ini <<P
[Manifest]
App=$ID
[Service tick]
Type=user
Activation=dbus
Exec=libexec/tick
Policies=look;
[Policy look]
Name=Look
Description=Look at who you are
Auth=yes
Actions=who;
[Action who]
Command=/usr/bin/id
As=caller
P
printf '#!/bin/sh\n' >$W/app/files/libexec/tick; chmod 755 $W/app/files/libexec/tick
(cd $W/app/files && sha256sum share/oculus-service/policy.ini libexec/tick >share/oculus-service/files.sha256 &&
    gpg -q --batch --yes --detach-sign -o share/oculus-service/files.sig share/oculus-service/files.sha256)
flatpak build-export --no-update-summary $W/repo $W/app stable >/dev/null && flatpak build-update-repo $W/repo >/dev/null
chmod -R a+rX $W

# For one person alone: refused, whatever it asks for
as_person() { "${U[@]}" flatpak remote-modify --user --url="$1" oculus; }
"${U[@]}" flatpak remote-add --user --no-gpg-verify oculus $W/repo >/dev/null
"${U[@]}" flatpak install -y --user --no-deps --no-deploy oculus $ID >/dev/null
as_person oci+https://flatpakrepo.oculusdesktop.com
check for-one-person-refused refused "installed for everyone" "${U[@]}" flatpak install -y --user --no-deps --no-pull oculus app/$ID/x86_64/stable
"${U[@]}" flatpak remote-delete --user --force oculus >/dev/null 2>&1

flatpak remote-delete --system --force oculus >/dev/null 2>&1
flatpak remote-add --system --no-gpg-verify oculus $W/repo >/dev/null
as_oculus() { flatpak remote-modify --system --url=oci+https://flatpakrepo.oculusdesktop.com oculus; }
flatpak install -y --system --no-deps --no-deploy oculus $ID >/dev/null; as_oculus
install() { flatpak install -y --system --no-deps --no-pull oculus $ID; }
check unapproved-refused refused "not been approved" install
printf 'polkit.addRule(function(a, s) { if (s.user == "spikeu" && a.id == "com.oculusdesktop.appservices.approve-personal") return "yes"; });\n' >/etc/polkit-1/rules.d/00-personal-test.rules
sleep 2
cp /root/approve.py $W/approve.py; chmod 644 $W/approve.py
check person-approves "${U[@]}" python3 $W/approve.py $ID
rm -f /etc/polkit-1/rules.d/00-personal-test.rules
check installs-for-everyone install
sleep 3
check units-generated test -e /etc/systemd/user/oas-${ID}_tick.service
check no-machine-approval test ! -e /var/lib/oculus-services/approvals/machine/$ID.json
check person-recorded test -e /var/lib/oculus-services/approvals/users/1001/$ID.json
flatpak uninstall -y --system $ID >/dev/null 2>&1; sleep 3
check removed-units test ! -e /etc/systemd/user/oas-${ID}_tick.service
check removed-approval test ! -e /var/lib/oculus-services/approvals/users/1001/$ID.json
flatpak remote-delete --system --force oculus >/dev/null 2>&1; rm -rf $W/app $W/repo $W/approve.py
