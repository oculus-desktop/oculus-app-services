#!/bin/bash
check() { local name=$1; shift; local out; if out=$("$@" 2>&1); then echo "PASS $name"; else echo "FAIL $name: $(echo "$out" | tail -3 | tr '\n' ' ' | cut -c1-300)"; fi; }
export GNUPGHOME=/root/gpg
ID=com.oculusdesktop.strata; APPDIR=/var/lib/flatpak/app/$ID; C=$APPDIR/x86_64/stable/c1
S=(busctl call com.oculusdesktop.AppServices /com/oculusdesktop/AppServices com.oculusdesktop.AppServices)
U=(runuser -u spikeu --)
rm -rf $APPDIR; mkdir -p $C/files/share/oculus-service $C/files/libexec
ln -s c1 $APPDIR/x86_64/stable/active; ln -s x86_64/stable $APPDIR/current
cp /root/strata/data/policy.ini $C/files/share/oculus-service/; cp /root/strata/service/strata-{helper,service} $C/files/libexec/
(cd $C/files && sha256sum share/oculus-service/policy.ini libexec/* >share/oculus-service/files.sha256 && gpg -q --batch --yes --detach-sign -o share/oculus-service/files.sig share/oculus-service/files.sha256)
python3 -c "from gi.repository import GLib; open('$C/deploy','wb').write(GLib.Variant('(ssasta{sv})', ('oculus', 'c', [], 0, {})).get_data_as_bytes().get_data())"
touch /var/lib/flatpak/.changed; sleep 3
digest=$("${S[@]}" Review s $ID | grep -o '\\"digest\\":\\"[0-9a-f]*' | grep -o '[0-9a-f]\{64\}')
check person-refused bash -c "! runuser -u spikeu -- ${S[*]} ApproveFor ssu $ID $digest 1001"
check other-digest-refused bash -c "! ${S[*]} ApproveFor ssu $ID $(printf 'a%.0s' {1..64}) 1001"
check approve-for "${S[@]}" ApproveFor ssu $ID "$digest" 1001
check machine-recorded bash -c "ls /var/lib/oculus-services/approvals/machine/$ID.json || find / -xdev -name $ID.json -path '*machine*' | grep ."
check user-recorded bash -c "find /var/lib /etc -name $ID.json -path '*users/1001*' | grep ."
rm -rf $APPDIR; touch /var/lib/flatpak/.changed; sleep 4
