project(
    'oculus-app-services',
    'vala', 'c',
    version: '27.0',
    license: 'GPL-3.0-or-later',
    meson_version: '>= 1.1'
)

core_deps = [
    dependency('glib-2.0', version: '>= 2.80'),
    dependency('gobject-2.0'),
    dependency('gio-2.0'),
    dependency('json-glib-1.0')
]

add_project_arguments('-D_GNU_SOURCE', language: 'c')

subdir('src/core')
subdir('src/cli')
if not get_option('tools-only')
    subdir('src/daemon')
    subdir('src/agent')
    subdir('data')
    subdir('tests')
endif
