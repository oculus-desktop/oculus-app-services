libexecdir = get_option('prefix') / get_option('libexecdir') / 'oculus-app-services'
datadir = get_option('datadir')
conf = configuration_data()
conf.set('libexecdir', libexecdir)
conf.set('datadir', get_option('prefix') / datadir)
systemunitdir = get_option('prefix') / 'lib' / 'systemd' / 'system'
userunitdir = get_option('prefix') / 'lib' / 'systemd' / 'user'

install_data('bus-proxy', 'app-mount', install_dir: libexecdir, install_mode: 'rwxr-xr-x')
foreach unit : ['oculus-app-servicesd.service', 'oculus-app-services-boot.service']
    configure_file(input: unit + '.in', output: unit, configuration: conf, install_dir: systemunitdir)
endforeach
configure_file(input: 'oculus-app-services-agent.service.in', output: 'oculus-app-services-agent.service',
               configuration: conf, install_dir: userunitdir)
install_data('com.oculusdesktop.AppSchedules.service', install_dir: datadir / 'dbus-1' / 'services')
install_data('com.oculusdesktop.AppServices.service', 'com.oculusdesktop.AppFeatures.service',
             install_dir: datadir / 'dbus-1' / 'system-services')
install_data('com.oculusdesktop.AppServices.conf', 'oculus-app-services-directories.conf',
             install_dir: datadir / 'dbus-1' / 'system.d')
install_data('oculus-app-services-session.conf', install_dir: datadir / 'dbus-1' / 'session.d')
install_data('com.oculusdesktop.appservices.policy', install_dir: datadir / 'polkit-1' / 'actions')
# Buses an app may name in [Devices]
install_data('smbus.ini', 'uinput.ini', install_dir: datadir / 'oculus-app-services' / 'devices.d')
# What an image offers to apps beyond the plain sandbox. Other packages add files of their own.
install_data('talk.ini', rename: 'oculus.ini', install_dir: datadir / 'oculus-app-services' / 'talk.d')
install_data('writable-strata.ini', rename: 'oculus-strata.ini',
             install_dir: datadir / 'oculus-app-services' / 'writable.d')
# The public half of the key flatpak-remote signs services with. Without it, nothing is installed.
fs = import('fs')
if fs.exists('keys' / 'oculus-services.gpg')
    install_data('keys' / 'oculus-services.gpg', install_dir: datadir / 'oculus' / 'keys')
endif
# Loaded when the image is built (semodule)
# The daemon's own session bus: it can start Flatpak's authenticator and nothing else
configure_file(input: 'bus.conf.in', output: 'bus.conf', configuration: conf,
    install_dir: datadir / 'oculus-app-services' / 'bus')
install_data('org.flatpak.Authenticator.Oci.service', install_dir: datadir / 'oculus-app-services' / 'bus' / 'services')
install_data('oculus-action.cil', install_dir: datadir / 'oculus' / 'selinux')
install_data('oculus-app-services.tmpfiles', rename: 'oculus-app-services.conf',
             install_dir: get_option('prefix') / 'lib' / 'tmpfiles.d')
