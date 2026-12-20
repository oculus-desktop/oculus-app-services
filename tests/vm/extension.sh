#!/bin/bash
# In the VM, after setup.sh: an action installs and removes part of its app from an OCI remote, for which Flatpak asks
# its authenticator on the daemon's own bus. The only remote trusted is Oculus's own address, so for the test that name
# is this computer, with a certificate of its own. Throwaway machines only.
export GNUPGHOME=/root/gpg
check() { local name=$1; shift; local out; if out=$("$@" 2>&1); then echo "PASS $name"; else echo "FAIL $name: $(echo "$out" | tail -3 | tr '\n' ' ' | cut -c1-300)"; fi; }
ID=com.example.App; EXT=$ID.Extra; W=/root/ext; rm -rf $W; mkdir -p $W/part/files
U=(runuser -u spikeu -- env XDG_RUNTIME_DIR=/run/user/1001 DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1001/bus)
S=(busctl call com.oculusdesktop.AppServices /com/oculusdesktop/AppServices com.oculusdesktop.AppServices)
ref=runtime/$EXT/$(flatpak --default-arch)/master
flatpak uninstall -y --system $ref >/dev/null 2>&1
cp /var/lib/flatpak/repo/config $W/config.saved
HOST=flatpakrepo.oculusdesktop.com; anchor=/etc/pki/ca-trust/source/anchors/oas-test.pem; cp /etc/hosts $W/hosts.saved
trap 'flatpak uninstall -y --system $ref >/dev/null 2>&1; kill $server 2>/dev/null; cp $W/config.saved /var/lib/flatpak/repo/config
      cp $W/hosts.saved /etc/hosts; rm -f $anchor; update-ca-trust' EXIT
openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj "/CN=$HOST" -addext "subjectAltName=DNS:$HOST" \
    -keyout $W/key.pem -out $W/cert.pem 2>/dev/null
cp $W/cert.pem $anchor; update-ca-trust
echo "127.0.0.1 $HOST" >>/etc/hosts

printf '[Runtime]\nname=%s\n\n[ExtensionOf]\nref=app/%s/%s/master\n' $EXT $ID $(flatpak --default-arch) >$W/part/metadata
echo part >$W/part/files/part
flatpak build-export --no-update-summary --runtime $W/repo $W/part master >/dev/null
flatpak build-bundle --oci --runtime $W/repo $W/layout $EXT master
python3 /root/oci.py $W/layout $HOST $W/cert.pem $W/key.pem >$W/server.log 2>&1 & server=$!
sleep 1
flatpak remote-delete --system --force oculus >/dev/null 2>&1
flatpak remote-add --system --no-gpg-verify oculus oci+https://$HOST

bash /root/app.sh
C=$(readlink -f /var/lib/flatpak/app/$ID/current/active)
printf '[Application]\nname=%s\n\n[Extension %s]\ndirectory=extra\nversion=master\nno-autodownload=true\n' $ID $EXT >$C/metadata
P=$C/files/share/oculus-service/policy.ini
sed -i 's/^Policies=snapshots;rollback;$/Policies=snapshots;rollback;parts;/' $P
printf '\n[Policy parts]\nName=Parts\nDescription=Download parts of the app\nAuth=yes\nActions=parts;leave;\n\n[Action parts]\nExtensions=%s;\n' $EXT >>$P
# Run as the app goes, when nobody may have a folder in its store
printf '\n[Action leave]\nHelper=libexec/leave\nArguments={store}/left\nWrite={store};\nWhen=uninstall\n' >>$P
printf '#!/bin/sh\ntouch "$1"\n' >$C/files/libexec/leave; chmod 755 $C/files/libexec/leave
(cd $C/files && sha256sum share/oculus-service/policy.ini libexec/* >share/oculus-service/files.sha256 &&
    gpg -q --batch --yes --detach-sign -o share/oculus-service/files.sig share/oculus-service/files.sha256)
sed -i 's/com.example.App.snapshots"))/com.example.App.snapshots" || action.id == "com.example.App.parts"))/' \
    /etc/polkit-1/rules.d/20-e2e.rules
touch /var/lib/flatpak/.changed; sleep 5
digest=$("${S[@]}" Review s $ID | grep -o '\\"digest\\":\\"[0-9a-f]*' | grep -o '[0-9a-f]\{64\}')
check approve "${U[@]}" "${S[@]}" Approve ss $ID "$digest"
sleep 4
"${U[@]}" systemctl --user restart oculus-app-services-agent >/dev/null 2>&1; sleep 4
printf '[Application]\nname=%s\n[Instance]\napp-path=/var/lib/flatpak/app/%s/x86_64/master/c/files\n' $ID $ID >/tmp/as-ext
chmod 644 /tmp/as-ext
M=(bwrap --ro-bind /usr /usr --symlink usr/bin /bin --symlink usr/lib64 /lib64 --ro-bind /etc /etc --proc /proc --dev /dev
   --bind /run /run --ro-bind /tmp/as-ext /.flatpak-info busctl --user --timeout=60 call
   com.oculusdesktop.Services.$ID.manager /t t.I Run ss parts)
installed() { test -e /var/lib/flatpak/$ref/active/files/part; }
check install bash -c '[[ $("$@") == *"\"0"* ]] || { "$@"; false; }' _ "${U[@]}" "${M[@]}" install=$EXT
check installed installed
check downloaded grep -q 'GET /v2/parts/blobs' $W/server.log
check actions-cannot-reach-the-bus bash -c '! systemd-run --quiet --wait --pipe -p User=nobody test -e /run/oculus-app-services-bus/.'
check remove bash -c '[[ $("$@") == *"\"0"* ]] || { "$@"; false; }' _ "${U[@]}" "${M[@]}" remove=$EXT
check removed bash -c "! test -e /var/lib/flatpak/$ref/active"
rm -rf /var/home/.oculus-store/$ID /var/lib/flatpak/app/$ID; touch /var/lib/flatpak/.changed; sleep 8
check uninstall-action-ran test -e /var/home/.oculus-store/$ID/0/left
check account-gone bash -c "! getent passwd | grep -q '^oas-'"
journalctl -u oculus-app-servicesd --since -2min --no-pager | grep -i 'authenticator\|warn' | tail -5
