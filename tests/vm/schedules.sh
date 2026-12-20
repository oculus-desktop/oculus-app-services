#!/bin/bash
# In the VM, after setup.sh: changing when a system service runs. A made-up app with one system service on a timer.
export GNUPGHOME=/root/gpg
check() { local name=$1; shift; local out; if out=$("$@" 2>&1); then echo "PASS $name"; else echo "FAIL $name: $(echo "$out" | tail -3 | tr '\n' ' ' | cut -c1-300)"; fi; }
ID=com.example.Sys; APP=/var/lib/flatpak/app/$ID; C=$APP/x86_64/master/c1
U=(runuser -u spikeu -- env XDG_RUNTIME_DIR=/run/user/1001 DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1001/bus)
S=(busctl call com.oculusdesktop.AppServices /com/oculusdesktop/AppServices com.oculusdesktop.AppServices)
rm -rf $APP /var/lib/oculus-services/schedules/$ID.ini; mkdir -p $C/files/share/oculus-service $C/files/libexec
ln -s c1 $APP/x86_64/master/active; ln -s x86_64/master $APP/current
cat >$C/files/share/oculus-service/policy.ini <<P
[Manifest]
App=$ID
[Service job]
Type=system
Activation=timer
Exec=libexec/job;{schedule}
[Timer job.daily]
OnCalendar=daily
Enabled=yes
[Timer job.fixed]
OnCalendar=weekly
Enabled=no
UserEditable=no
P
printf '#!/bin/sh\necho ran $1 as $(id -un)\n' >$C/files/libexec/job; chmod 755 $C/files/libexec/job
(cd $C/files && sha256sum share/oculus-service/policy.ini libexec/job >share/oculus-service/files.sha256 &&
    gpg -q --batch --yes --detach-sign -o share/oculus-service/files.sig share/oculus-service/files.sha256)
ORIGIN=oculus python3 -c "import os; from gi.repository import GLib; open('$C/deploy','wb').write(GLib.Variant('(ssasta{sv})', ('oculus', 'c', [], 0, {})).get_data_as_bytes().get_data())"
touch /var/lib/flatpak/.changed; sleep 5
T=/etc/systemd/system/oas-${ID}_job
check unapproved-has-no-timer test ! -e ${T}_daily.timer
digest=$("${S[@]}" Review s $ID | grep -o '\\"digest\\":\\"[0-9a-f]*' | grep -o '[0-9a-f]\{64\}')
"${S[@]}" Approve ss $ID "$digest"; sleep 4
check default-timer-on systemctl is-active oas-${ID}_job_daily.timer
check task-runs-as-its-own-account bash -c "systemctl start oas-${ID}_job@daily.service && journalctl -u oas-${ID}_job@daily.service -o cat --since -1min | grep -q 'ran daily as oas-job-'"
check action-exists bash -c "pkaction --action-id $ID.schedule.job --verbose | grep -q 'auth_admin'"
check person-without-password-refused bash -c "! ${U[*]} ${S[*]} SetSchedule 'sssasasasb' $ID job daily 1 hourly 0 0 true"
check nothing-changed bash -c "grep -q OnCalendar=daily ${T}_daily.timer"
# An administrator's answer, stood in for by a rule
printf 'polkit.addRule(function(a, s) { if (s.user == "spikeu" && a.id == "%s.schedule.job") return "yes"; });\n' $ID >/etc/polkit-1/rules.d/00-sched.rules; sleep 2
check set-changes-timer bash -c "${U[*]} ${S[*]} SetSchedule 'sssasasasb' $ID job daily 1 '*-*-* 03:00' 0 0 true && grep -q '03:00' ${T}_daily.timer"
check new-schedule-added bash -c "${U[*]} ${S[*]} SetSchedule 'sssasasasb' $ID job extra 0 1 '30 9 * * 1-5' 0 true && systemctl is-active oas-${ID}_job_extra.timer"
check too-often-refused bash -c "! ${U[*]} ${S[*]} SetSchedule 'sssasasasb' $ID job daily 1 '*-*-* *:*:0/10' 0 0 true"
check fixed-refused bash -c "! ${U[*]} ${S[*]} SetSchedule 'sssasasasb' $ID job fixed 1 daily 0 0 true"
check turned-off bash -c "${U[*]} ${S[*]} SetSchedule 'sssasasasb' $ID job daily 1 daily 0 0 false && ! systemctl is-active oas-${ID}_job_daily.timer"

# The app itself, through its own schedules interface
printf '[Application]\nname=%s\n[Instance]\napp-path=/var/lib/flatpak/app/%s/x86_64/master/c/files\n' $ID $ID >/tmp/sys-info; chmod 644 /tmp/sys-info
A=("${U[@]}" bwrap --ro-bind /usr /usr --symlink usr/bin /bin --symlink usr/lib /lib --symlink usr/lib64 /lib64 --ro-bind /etc /etc --proc /proc --dev /dev --bind /run /run --ro-bind /tmp/sys-info /.flatpak-info)
P=(busctl --user call com.oculusdesktop.AppSchedules /com/oculusdesktop/AppSchedules com.oculusdesktop.AppSchedules)
"${U[@]}" systemctl --user restart oculus-app-services-agent; sleep 3
check app-sets bash -c "${A[*]@Q} ${P[*]} Set 'ssasasasb' job daily 1 '*-*-* 04:00' 0 0 true && grep -q '04:00' ${T}_daily.timer"
check app-lists bash -c "${A[*]@Q} ${P[*]} List | grep -q '04:00' && ${A[*]@Q} ${P[*]} List | grep -q 'job'"
check app-next-runs bash -c "${A[*]@Q} ${P[*]} GetNextRuns | grep -q 'job.daily'"
check app-removes bash -c "${A[*]@Q} ${P[*]} Remove ss job extra && test ! -e ${T}_extra.timer"
rm -f /etc/polkit-1/rules.d/00-sched.rules
rm -rf $APP; touch /var/lib/flatpak/.changed; sleep 5
check removed-cleans bash -c "test ! -e ${T}_daily.timer && test ! -e /var/lib/oculus-services/schedules/$ID.ini && ! systemctl is-active oas-${ID}_job_daily.timer"
echo "--- AVC"; journalctl -b --since -3min --no-pager | grep -E "avc: +denied" | sed "s/.*avc: *//" | cut -c1-200 | sort -u | head -8
echo "--- daemon log"; journalctl -u oculus-app-servicesd --since -3min -o cat --no-pager | grep -iE "warn|critical" | head -6 | cut -c1-220
