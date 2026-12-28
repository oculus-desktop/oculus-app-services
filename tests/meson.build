core_test = executable('core-test', 'CoreTest.vala',
                       dependencies: [core_dep, meson.get_compiler('vala').find_library('posix')])
test('core', core_test, args: ['-k'], env: ['EXAMPLE=' + meson.current_source_dir() / 'example-policy.ini',
                                    'BUSES=' + meson.project_source_root() / 'data'])
test('mount', find_program('python3'), args: ['-I', files('test_mount.py')])

# The daemon's own code, without its main: the flatpak library comes with building the daemon
daemon_src = meson.project_source_root() / 'src' / 'daemon'
daemon_test = executable(
    'daemon-test',
    'DaemonTest.vala',
    daemon_src / 'Bundle.vala',
    daemon_src / 'Manager.vala',
    daemon_src / 'received.c',
    daemon_src / 'Recovery.vala',
    daemon_src / 'Runner.vala',
    daemon_src / 'Service.vala',
    daemon_src / 'Steps.vala',
    dependencies: core_deps + [core_dep, dependency('gio-unix-2.0'), dependency('flatpak'),
                               meson.get_compiler('vala').find_library('posix')],
    vala_args: ['--vapidir', meson.project_source_root() / 'vapi'],
    build_by_default: false
)
test('daemon', daemon_test, args: ['-k'])
