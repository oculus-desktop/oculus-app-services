executable(
    'oculus-app-servicesd',
    'Bundle.vala',
    'main.vala',
    'Manager.vala',
    'received.c',
    'Recovery.vala',
    'Runner.vala',
    'Service.vala',
    'Steps.vala',
    dependencies: core_deps + [core_dep, dependency('gio-unix-2.0'), dependency('flatpak'), meson.get_compiler('vala').find_library('posix')],
    vala_args: ['--vapidir', meson.project_source_root() / 'vapi'],
    install: true,
    install_dir: get_option('libexecdir') / 'oculus-app-services'
)
