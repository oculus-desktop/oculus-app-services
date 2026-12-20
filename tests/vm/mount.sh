#!/bin/bash
# In the VM, after setup.sh: folders shared with an app (app-mount). Needs bindfs and an account named in $1.
who=${1:-kid}; uid=$(id -u $who); gid=$(id -g $who); home=$(getent passwd $who | cut -d: -f6)
m=/usr/libexec/oculus-app-services/app-mount; [ -x $m ] || m=/root/dest/usr/libexec/oculus-app-services/app-mount
app=org.example.Shares; shared=$home/.local/share/oas-test/Shared
check() { local name=$1; shift; local out; if out=$("$@" 2>&1); then echo "PASS $name"; else echo "FAIL $name: $(echo "$out" | tail -2 | tr '\n' ' ' | cut -c1-200)"; fi; }
refused() { ! "$@"; }
runuser -u $who -- mkdir -p $home/.local/share/oas-test $home/OasPictures
runuser -u $who -- sh -c "echo hello > $home/OasPictures/a.txt"
ln -sfn /etc $home/oas-link

check add $m add $app $uid .local/share/oas-test/Shared 1023:1023 $home/OasPictures
check mounted mountpoint -q $shared/OasPictures
check reads grep -q hello $shared/OasPictures/a.txt
check owner-inside test "$(stat -c %u:%g $shared/OasPictures/a.txt)" = 1023:1023
check writes-as-owner sh -c "setpriv --reuid=1023 --regid=1023 --clear-groups sh -c 'echo x > /proc/self/cwd/w.txt' 2>/dev/null || echo x > $shared/OasPictures/w.txt; test \$(stat -c %u $home/OasPictures/w.txt) = $uid"
check nosuid sh -c "findmnt -no OPTIONS $shared/OasPictures | grep -q nosuid"
check listed sh -c "$m list $app $uid | grep -q OasPictures"
check link-refused refused $m add $app $uid .local/share/oas-test/Shared 1023:1023 $home/oas-link
check etc-refused refused $m add $app $uid .local/share/oas-test/Shared 1023:1023 /etc
check other-home-refused refused $m add $app $uid .local/share/oas-test/Shared 1023:1023 /var/home
check unmount $m unmount $uid
check gone refused mountpoint -q $shared/OasPictures
check remount $m mount $uid
check refresh $m refresh $uid
check mounted-again mountpoint -q $shared/OasPictures
check forget-app $m forget-app $app
check gone-after-forget refused test -e $shared/OasPictures
check nothing-left refused sh -c 'mount | grep -q oculus-app-services/mounts; true && systemctl list-units --no-legend "oas-mount-*" | grep -q .'
check host-files-kept grep -q hello $home/OasPictures/a.txt
rm -rf /var/lib/oculus-services/mounts/$app $home/.local/share/oas-test $home/OasPictures $home/oas-link
