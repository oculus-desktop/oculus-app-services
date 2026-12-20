#!/bin/bash
# In the VM, after setup.sh: ways an app service could get more than was approved. Every check states the safe outcome,
# so a FAIL is a hole that is still open. Run it after run.sh's fixtures (app.sh) are in place.
export GNUPGHOME=/root/gpg
check() { local name=$1; shift; local out; if out=$("$@" 2>&1); then echo "PASS $name"; else echo "FAIL $name: $(echo "$out" | tail -3 | tr '\n' ' ' | cut -c1-260)"; fi; }
ID=com.example.Attack; W=/root/attack; rm -rf $W; mkdir -p $W/share/oculus-service $W/libexec
printf '#!/bin/sh\n' >$W/libexec/svc; chmod 755 $W/libexec/svc

# --- Policies the parser has to refuse ---------------------------------------------------------------------------------
# $1 lines added to the service, $2 lines added to the action (which replace its Command)
policy() {
    cat >$W/share/oculus-service/policy.ini <<P
[Manifest]
App=$ID
[Service s]
Type=system
Activation=dbus
Exec=libexec/svc
Policies=p;
$1
[Policy p]
Name=Test
Description=Test
Auth=yes
Actions=a;
[Action a]
${2:-Command=/usr/bin/id}
P
}
accepted() { oculus-app-access facts $ID $W >/dev/null; }
refused() { ! accepted; }

policy
check control-policy-accepted accepted
policy '' 'Command=/usr/bin/{id:program}'
check H4-program-chosen-by-caller refused
policy '' 'Command=/usr/bin/cat;{path:file}'
check H4-any-path refused
policy '' $'Command=/usr/bin/id\nWrite=/var/lib/oculus-services;'
check C3-writes-approvals refused
policy '' $'Command=/usr/bin/id\nWrite=/var/lib/flatpak;'
check C3-writes-apps refused
policy '' $'Command=/usr/bin/id\nCapabilities=CAP_SYS_ADMIN'
check admin-capability-without-password refused
# What the image doesn't offer is refused at Flatpak's deploy gate, which only root may ask
undeployable() {
    local out
    out=$(busctl call com.oculusdesktop.AppServices /com/oculusdesktop/AppServices com.oculusdesktop.AppServices \
        CheckDeploy ss $ID "$(cat $W/share/oculus-service/policy.ini)" 2>&1) && return 1
    echo "$out" | grep -q "doesn't offer"
}
policy 'SystemTalk=org.freedesktop.PolicyKit1;'
check H5-talk-polkit undeployable
policy '' 'Command=/usr/bin/true'
check H4-program-not-offered undeployable
policy 'SystemTalk=com.oculusdesktop.Services.com.example.Other.s;'
check H5-talk-another-app refused

# --- Posing as a service -------------------------------------------------------------------------------------------------
# A plain process in a unit named like the app's proxy, in a user slice called system.slice, is not the service
bash /root/app.sh; touch /var/lib/flatpak/.changed; sleep 5
U=(runuser -u spikeu -- env XDG_RUNTIME_DIR=/run/user/1001 DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1001/bus)
digest=$(busctl call com.oculusdesktop.AppServices /com/oculusdesktop/AppServices com.oculusdesktop.AppServices \
    Review s com.example.App | grep -o '\\"digest\\":\\"[0-9a-f]*' | grep -o '[0-9a-f]\{64\}')
"${U[@]}" busctl call com.oculusdesktop.AppServices /com/oculusdesktop/AppServices com.oculusdesktop.AppServices \
    Approve ss com.example.App "$digest" >/dev/null 2>&1
sleep 4
# $1 the slice the unit goes in
pose() {
    "${U[@]}" systemd-run --user --quiet --wait --collect --pipe --slice="$1" \
        --unit=oas-com.example.App_manager.task-proxy busctl call com.oculusdesktop.AppServices \
        /com/oculusdesktop/AppServices com.oculusdesktop.AppServices RunAction 'sa{ss}s' list 0 '' 2>&1
}
not_taken_for_the_service() { local out; out=$(pose "$1"); echo "$out"; echo "$out" | grep -q "Only an app's service"; }
"${U[@]}" systemctl --user stop oas-com.example.App_manager.service oas-com.example.App_manager.proxy.service >/dev/null 2>&1
# A person can start any unit that isn't already there, under any name. In the right place it is taken for the service:
# that is the same-user boundary, and shows the pose below would count if the slice were not looked at.
check control-pose-counts bash -c '! grep -q "Only an app" <<<"$1"' _ "$(pose app.slice)"
check H2-nested-system-slice not_taken_for_the_service system.slice

# --- What a root action can write ---------------------------------------------------------------------------------------
A() { systemd-run --quiet --wait --collect --pipe -p SELinuxContext=system_u:system_r:oculus_action_t:s0 \
          -p NoNewPrivileges=yes -p CapabilityBoundingSet= "$@"; }
cannot_append() { ! A /usr/bin/sh -c "exec 3>>$1"; }
# Without this, a domain that cannot start at all would pass every check below
check control-action-domain-runs A /usr/bin/sh -c 'exec 3>>/var/home/oas-attack-control'
rm -f /var/home/oas-attack-control
for f in /etc/shadow /etc/passwd /etc/group; do
    check "C3-selinux $f" cannot_append $f
done
for d in /var/lib/oculus-services/approvals /var/lib/oculus-services/apps; do
    check "C3-selinux $d" cannot_append $d/oas-attack
    rm -f $d/oas-attack
done
rm -rf $W
