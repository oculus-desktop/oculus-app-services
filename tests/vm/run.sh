#!/bin/bash
check() { local name=$1; shift; local out; if out=$("$@" 2>&1); then echo "PASS $name"; else echo "FAIL $name: $(echo "$out" | tail -3 | tr '\n' ' ' | cut -c1-260)"; fi; }
U=(runuser -u spikeu -- env XDG_RUNTIME_DIR=/run/user/1001 DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1001/bus)
S=(busctl call com.oculusdesktop.AppServices /com/oculusdesktop/AppServices com.oculusdesktop.AppServices)
# A service answers its own app alone: a stand-in for the app is a process whose root holds the app's .flatpak-info
as_app() { # $1 app ID, $2 where it is installed
    printf '[Application]\nname=%s\n[Instance]\napp-path=%s/app/%s/x86_64/master/c/files\n' $1 "$2" $1 >/tmp/as-$3
    chmod 644 /tmp/as-$3; }
as_app com.example.App /var/lib/flatpak own
as_app com.example.Other /var/lib/flatpak other
as_app com.example.App /var/home/spikeu/.local/share/flatpak copy
B=(bwrap --ro-bind /usr /usr --symlink usr/bin /bin --symlink usr/lib /lib --symlink usr/lib64 /lib64 --ro-bind /etc /etc
   --proc /proc --dev /dev --bind /run /run --ro-bind)
CALL=(busctl --user --timeout=60 call com.oculusdesktop.Services.com.example.App.manager /t t.I Run)
M=("${B[@]}" /tmp/as-own /.flatpak-info "${CALL[@]}")
home=/var/home/spikeu
btrfs subvolume show $home >/dev/null 2>&1 || { mv $home $home.old; btrfs -q subvolume create $home; cp -a $home.old/. $home/; chown -R spikeu:spikeu $home; restorecon -R $home; }
G=/etc/systemd/user/oas-com.example.App_manager.service

bash /root/app.sh; touch /var/lib/flatpak/.changed; sleep 5
check unapproved-generates-nothing test ! -e $G
check review-lists-missing bash -c "${S[*]} Review s com.example.App | grep -q 'action:create:command'"
digest=$("${S[@]}" Review s com.example.App | grep -o '\\"digest\\":\\"[0-9a-f]*' | grep -o '[0-9a-f]\{64\}')
check approve-wrong-digest bash -c "! ${S[*]} Approve ss com.example.App 0000"
check approve-as-user "${U[@]}" "${S[@]}" Approve ss com.example.App "$digest"
sleep 4
check units-generated test -e $G
check polkit-action pkaction --action-id com.example.App.rollback
"${U[@]}" systemctl --user restart oculus-app-services-agent >/dev/null 2>&1; sleep 4
check timer-enabled "${U[@]}" systemctl --user is-active oas-com.example.App_snapshot_hourly.timer
check timer-task-runs "${U[@]}" systemctl --user start oas-com.example.App_snapshot@hourly.service
refused_caller() { local out; out=$("$@" 2>&1) && { echo "was answered"; return 1; }; grep -q "Access denied" <<<"$out" || { echo "$out"; return 1; }; }
check host-caller-refused refused_caller "${U[@]}" "${CALL[@]}" ss list ''
check other-app-refused refused_caller "${U[@]}" "${B[@]}" /tmp/as-other /.flatpak-info "${CALL[@]}" ss list ''
check own-copy-refused refused_caller "${U[@]}" "${B[@]}" /tmp/as-copy /.flatpak-info "${CALL[@]}" ss list ''
check action-create bash -c "${U[*]} ${M[*]} ss create one | grep -q '\"0'"
"${U[@]}" "${M[@]}" ss create two
check snapshot-exists test -d /var/home/.oculus-store/com.example.App/1001/one
record=/var/lib/oculus-services/approvals/grants/1001/com.example.App.json
check grant-kept grep -q snapshots $record
check grant-listed bash -c "${U[*]} ${S[*]} ListGrants | grep -q snapshots"
# Once kept, polkit is not asked again; once removed, it is
rule=/etc/polkit-1/rules.d/20-e2e.rules; cp $rule /root/rule.keep; sed -i 's/ || action.id == "com.example.App.snapshots"//' $rule; sleep 2
check grant-used-without-asking bash -c "${U[*]} ${M[*]} ss list '' | grep -q one"
check grant-revoked bash -c "${U[*]} ${S[*]} RevokeGrant ss com.example.App snapshots && ! grep -qs snapshots $record"
check revoked-is-asked-again bash -c "${U[*]} ${M[*]} ss list '' | grep -q 'Not authorized'"
cp /root/rule.keep $rule; sleep 2
check action-list bash -c "${U[*]} ${M[*]} ss list '' | grep -q one"
check bad-parameter bash -c "${U[*]} ${M[*]} ss create ../x | grep -q error"
check undeclared-action bash -c "${U[*]} ${M[*]} ss nothing x | grep -q error"
check plain-process-refused bash -c "! ${U[*]} busctl call com.oculusdesktop.AppServices /com/oculusdesktop/AppServices com.oculusdesktop.AppServices RunAction 'sa{ss}s' list 0 ''"
check boot-action-queued bash -c "${U[*]} ${M[*]} ss rollback one | grep -q '\"0' && ls /var/lib/oculus-services/boot-queue | grep -q rollback"
check boot-action-runs bash -c "/usr/libexec/oculus-app-services/oculus-app-servicesd --boot && [ -z \"\$(ls /var/lib/oculus-services/boot-queue)\" ]"

# A wider version: held by the gate, and nothing of it starts
wide=$(sed 's/CAP_DAC_OVERRIDE;CAP_FOWNER/CAP_DAC_OVERRIDE;CAP_FOWNER;CAP_CHOWN/' /var/lib/flatpak/app/com.example.App/current/active/files/share/oculus-service/policy.ini)
check gate-allows-same bash -c "${S[*]} CheckDeploy ss com.example.App \"\$(cat /var/lib/flatpak/app/com.example.App/current/active/files/share/oculus-service/policy.ini)\" | grep -q true"
check gate-holds-wider bash -c "${S[*]} CheckDeploy ss com.example.App \"\$1\" | grep -q false" _ "$wide"
check old-version-runs-while-held bash -c "${U[*]} ${M[*]} ss list '' | grep -q '\"0'"
check gate-refuses-people bash -c "! ${U[*]} ${S[*]} CheckDeploy ss com.example.App x"
bash /root/app.sh ';CAP_CHOWN' 2; touch /var/lib/flatpak/.changed; sleep 5
check wider-version-not-started test ! -e $G
bash /root/app.sh '' 3; touch /var/lib/flatpak/.changed; sleep 5
check approved-version-back test -e $G
# Approving a held version: the record must survive until it is installed
"${S[@]}" CheckDeploy ss com.example.App "$wide" >/dev/null
digest=$("${S[@]}" Review s com.example.App | grep -o '\\"digest\\":\\"[0-9a-f]*' | grep -o '[0-9a-f]\{64\}')
check approve-held "${U[@]}" "${S[@]}" Approve ss com.example.App "$digest"
touch /var/lib/flatpak/.changed; sleep 5
check held-approval-kept bash -c "${S[*]} CheckDeploy ss com.example.App \"\$1\" | grep -q true" _ "$wide"
# Tampering
echo '# x' >> /var/lib/flatpak/app/com.example.App/current/active/files/libexec/rollback; touch /var/lib/flatpak/.changed; sleep 5
check altered-file-refused test ! -e $G
rm -rf /var/lib/flatpak/app/com.example.App; touch /var/lib/flatpak/.changed; sleep 5
check removed-cleans bash -c "test ! -e $G && test ! -e /etc/polkit-1/actions/com.example.App.policy && test ! -e /var/lib/oculus-services/apps/com.example.App && test ! -e /var/lib/oculus-services/approvals/machine/com.example.App.json"
account=oas-act-$(printf com.example.App | sha256sum | cut -c1-20)
check removed-account bash -c "! getent passwd $account && ! getent group $account"
check removed-files-kept bash -c "test -d /var/home/.oculus-store/com.example.App/1001 && test -z \"\$(find /var/home/.oculus-store -xdev \( -nouser -o -nogroup \))\""
echo "--- daemon log"; journalctl -u oculus-app-servicesd --since -2min -o cat --no-pager | grep -iE "warn|error|critical" | head -8 | cut -c1-220
echo "--- AVC"; journalctl -b --since -2min --no-pager | grep -E "avc: +denied" | sed "s/.*avc: *//" | cut -c1-200 | sort -u | head -8

# Only the Oculus remote may install services
ORIGIN=example-origin bash /root/app.sh; touch /var/lib/flatpak/.changed; sleep 5
check other-source-refused test ! -e $G
bash /root/app.sh; cp /var/lib/flatpak/repo/config /root/config.saved
sed -i 's#^url=oci+https://flatpakrepo.oculusdesktop.com.*#url=https://elsewhere.example/#' /var/lib/flatpak/repo/config
touch /var/lib/flatpak/.changed; sleep 5
check other-address-refused test ! -e $G
cp /root/config.saved /var/lib/flatpak/repo/config
