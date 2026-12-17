project('sljit', 'c', version: '0.95', license: 'BSD-2-Clause')

args = [
    '-DSLJIT_VERBOSE=0',
    '-DSLJIT_DEBUG=0',
    '-DSLJIT_ARGUMENT_CHECKS=1',
]
# Use SLJIT's MAP_JIT and thread-local write protection on Apple Silicon.
if host_machine.system() != 'darwin' or host_machine.cpu_family() != 'aarch64'
    args += '-DSLJIT_WX_EXECUTABLE_ALLOCATOR=1'
endif
lib = static_library('sljit', 'sljit_src/sljitLir.c',
    c_args: args, dependencies: dependency('threads'), build_by_default: false)
sljit_dep = declare_dependency(link_with: lib,
    include_directories: include_directories('sljit_src'), compile_args: args)
sljit_license = files('LICENSE')
