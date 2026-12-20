core_test = executable('core-test', 'CoreTest.vala', dependencies: core_dep)
test('core', core_test, args: ['-k'], env: ['EXAMPLE=' + meson.current_source_dir() / 'example-policy.ini'])
