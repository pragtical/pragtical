project('sqlite3', 'c', version: '3.55.0', license: 'blessing')

deps = [dependency('threads')]
if host_machine.system() != 'windows'
    deps += meson.get_compiler('c').find_library('m', required: false)
endif

lib = static_library('sqlite3', 'sqlite3.c',
    c_args: ['-DSQLITE_OMIT_LOAD_EXTENSION', '-DSQLITE_ENABLE_FTS5', '-DSQLITE_ENABLE_RTREE'],
    dependencies: deps)
sqlite3_dep = declare_dependency(link_with: lib,
    include_directories: include_directories('.'), dependencies: deps)
