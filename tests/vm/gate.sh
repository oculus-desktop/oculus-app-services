#!/bin/bash
# In the VM: real installs and updates through Flatpak's deploy gate
export GNUPGHOME=/root/gpg
check() { local name=$1; shift; local out; if out=$("$@" 2>&1); then echo "PASS $name"; else echo "FAIL $name: $(echo "$out" | tail -3 | tr '\n' ' ' | cut -c1-300)"; fi; }
refused() { local text=$1; shift; local out; if out=$("$@" 2>&1); then echo "was allowed"; return 1; fi; echo "$out"; grep -q "$text" <<<"$out"; }
ID=com.example.Gate; W=/root/gate; rm -rf $W; mkdir -p $W
flatpak uninstall -y --system $ID >/dev/null 2>&1; flatpak remote-delete --system --force gatesrc >/dev/null 2>&1
rm -rf /var/lib/oculus-services/{apps,approvals,generated,pending,settled}/*
cp /var/lib/flatpak/repo/config $W/config.saved
trap 'cp $W/config.saved /var/lib/flatpak/repo/config' EXIT

export_version() { # $1 extra capability
    rm -rf $W/app; mkdir -p $W/app/files/share/oculus-service $W/app/files/libexec $W/app/export
    printf '[Application]\nname=%s\nruntime=com.oculusdesktop.Platform/x86_64/27.0\nsdk=com.oculusdesktop.Sdk/x86_64/27.0\n' $ID >$W/app/metadata
    cat >$W/app/files/share/oculus-service/policy.ini <<P
[Manifest]
App=$ID
[Service sync]
Type=user
Activation=dbus
Exec=libexec/sync
Policies=list;
[Policy list]
Name=Saved files
Capabilities=CAP_DAC_READ_SEARCH${1:-}
Description=List the app's saved files
Auth=yes
Actions=list;
[Action list]
Command=/usr/bin/ls;{store}
Capabilities=CAP_DAC_READ_SEARCH${1:-}
Read={store}
P
    printf '#!/bin/sh\n' >$W/app/files/libexec/sync; chmod 755 $W/app/files/libexec/sync
    (cd $W/app/files && sha256sum share/oculus-service/policy.ini libexec/sync >share/oculus-service/files.sha256 &&
        gpg -q --batch --yes --detach-sign -o share/oculus-service/files.sig share/oculus-service/files.sha256)
    flatpak build-export --no-update-summary $W/repo $W/app stable >/dev/null && flatpak build-update-repo $W/repo >/dev/null
}

export_version
check other-source-refused refused "only apps from Oculus Apps" bash -c \
    "flatpak remote-add --system --no-gpg-verify gatesrc $W/repo && flatpak install -y --system --no-deps gatesrc $ID"
check nothing-deployed test ! -e /var/lib/flatpak/app/$ID/current

# A stand-in for Oculus Apps: pulled from the local repo, then given the real name and address for the deploy
flatpak remote-delete --system --force gatesrc >/dev/null 2>&1
flatpak remote-delete --system --force oculus >/dev/null 2>&1
flatpak remote-add --system --no-gpg-verify oculus $W/repo >/dev/null
as_oculus() { flatpak remote-modify --system --url=oci+https://flatpakrepo.oculusdesktop.com oculus; }
as_local() { flatpak remote-modify --system --url=file://$W/repo oculus; }
pull_install() { flatpak install -y --system --no-deps --no-deploy oculus $ID && as_oculus && flatpak install -y --system --no-deps --no-pull oculus $ID; }
check unapproved-refused refused "not been approved" pull_install
check held-for-review bash -c "busctl call com.oculusdesktop.AppServices /com/oculusdesktop/AppServices com.oculusdesktop.AppServices Review s $ID | grep -q 'action:list'"
approve() { python3 /root/approve.py $ID; }
check cli-approves approve
check approved-installs flatpak install -y --system --no-deps --no-pull oculus $ID
check deployed test -e /var/lib/flatpak/app/$ID/current/active/files/share/oculus-service/policy.ini
old=$(readlink /var/lib/flatpak/app/$ID/current/active)

export_version ';CAP_CHOWN'
update() { as_local && flatpak update -y --system --no-deps --no-deploy $ID && as_oculus && flatpak update -y --system --no-deps --no-pull $ID; }
check wider-update-refused refused "not been approved" update
check old-version-stays test "$(readlink /var/lib/flatpak/app/$ID/current/active)" = "$old"
check cli-approves-update approve
check approved-update-installs flatpak update -y --system --no-deps --no-pull $ID
check new-version-deployed test "$(readlink /var/lib/flatpak/app/$ID/current/active)" != "$old"

# Widening right after a narrower version, before the manager has got to it. The gate is asked directly, the moment
# the change is in place: Flatpak goes on working for longer than the manager waits. `window-open` says the record
# still held the wider access then, so the test really was that quick.
record=/var/lib/oculus-services/approvals/machine/$ID.json
active=/var/lib/flatpak/app/$ID/current/active
gate() { busctl call com.oculusdesktop.AppServices /com/oculusdesktop/AppServices com.oculusdesktop.AppServices \
    CheckDeploy ss $ID "$(cat $W/app/files/share/oculus-service/policy.ini)"; }
export_version ''
as_local && flatpak update -y --system --no-deps --no-deploy $ID >/dev/null && as_oculus
export_version ';CAP_CHOWN'
before=$(readlink $active)
flatpak update -y --system --no-deps --no-pull $ID >/dev/null 2>&1 &
for i in $(seq 1500); do [ "$(readlink $active)" != "$before" ] && break; sleep 0.02; done
held=$(grep -c CAP_CHOWN $record); answer=$(gate)
wait
check window-open test "$held" != 0
check widening-again-at-once-refused test "$answer" = 'b false'
check record-narrowed bash -c "! grep -q CAP_CHOWN $record"
check widening-update-refused refused "not been approved" update
# The same for removing it and installing it again at once
check approve-again approve
check wider-installs flatpak update -y --system --no-deps --no-pull $ID
sleep 3
flatpak uninstall -y --system $ID >/dev/null 2>&1 &
for i in $(seq 1500); do [ ! -e $active ] && break; sleep 0.02; done
answer=$(gate)
wait
check reinstall-at-once-asks test "$answer" = 'b false'
as_local
check reinstall-refused refused "not been approved" pull_install

# The same as an ordinary person, whose deploy is done by the system helper
flatpak uninstall -y --system $ID >/dev/null 2>&1; sleep 3
rm -rf /var/lib/oculus-services/{apps,approvals,generated,pending,settled}/*
printf 'polkit.addRule(function(a, s) { if (s.user == "spikeu" && a.id.indexOf("org.freedesktop.Flatpak.") == 0) return "yes"; });\n' >/etc/polkit-1/rules.d/00-gate-test.rules
sleep 2
U=(runuser -u spikeu -- env XDG_RUNTIME_DIR=/run/user/1001 DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1001/bus)
as_local; flatpak install -y --system --no-deps --no-deploy oculus $ID >/dev/null; as_oculus
check helper-refuses refused "not been approved" "${U[@]}" flatpak install -y --system --no-deps --no-pull oculus $ID
check helper-approve approve
check helper-installs "${U[@]}" flatpak install -y --system --no-deps --no-pull oculus $ID
rm -f /etc/polkit-1/rules.d/00-gate-test.rules
flatpak uninstall -y --system $ID >/dev/null 2>&1; sleep 3

flatpak uninstall -y --system $ID >/dev/null 2>&1; flatpak remote-delete --system --force oculus >/dev/null 2>&1
