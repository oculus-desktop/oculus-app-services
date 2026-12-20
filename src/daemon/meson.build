executable(
    'oculus-app-servicesd',
    'Bundle.vala',
    'main.vala',
    'Manager.vala',
    'Runner.vala',
    'Service.vala',
    dependencies: core_deps + [core_dep, dependency('gio-unix-2.0'), meson.get_compiler('vala').find_library('posix')],
    install: true,
    install_dir: get_option('libexecdir') / 'oculus-app-services'
)
