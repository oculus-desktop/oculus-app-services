core_lib = static_library(
    'app-services-core',
    'Access.vala',
    'Accounts.vala',
    'Approvals.vala',
    'Callers.vala',
    'PanelGrants.vala',
    'Devices.vala',
    'Downloads.vala',
    'Facts.vala',
    'Host.vala',
    'Manifest.vala',
    'Parameters.vala',
    'Platform.vala',
    'Schedule.vala',
    'Units.vala',
    'Vault.vala',
    dependencies: core_deps + [meson.get_compiler('vala').find_library('posix')],
    vala_vapi: 'app-services-core.vapi'
)

core_dep = declare_dependency(
    link_with: core_lib,
    include_directories: include_directories('.'),
    dependencies: core_deps
)
