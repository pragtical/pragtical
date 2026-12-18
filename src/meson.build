pragtical_sources = [
    'api/api.c',
    'api/audio.c',
    'api/dirmonitor.c',
    'api/renderer.c',
    'api/renwindow.c',
    'api/regex.c',
    'api/system.c',
    'api/process.c',
    'api/channel.c',
    'api/thread.c',
    'api/shmem.c',
    'api/canvas.c',
    'api/utf8.c',
    'api/tokenizer.c',
    'tokenizer/arena.c',
    'tokenizer/regex.c',
    'tokenizer/lutf8.c',
    'tokenizer/lutf8_jit.c',
    'api/encoding.c',
    'api/diff.c',
    'api/utils/helpers.c',
    'api/utils/arena_allocator.c',
    'custom_events.c',
    'system_events.c',
    'renderer/atlas.c',
    'renderer/atlas_surface.c',
    'renderer/backend.c',
    'renderer/backend/surface.c',
    'renderer/backend/sdlrenderer.c',
    'renderer/backend/sdlgpu.c',
    'renderer/renderer.c',
    'renderer/window.c',
    'renderer/cache.c',
    'main.c',
]

if host_machine.system() == 'windows'
    # Microsoft's DirectWrite headers expose C++ interfaces only. Keep the
    # platform implementation in one source file with a public C interface.
    pragtical_sources += configure_file(
        input: 'fallbackfont.c', output: 'fallbackfont.cpp', copy: true
    )
    pragtical_deps += cc.find_library('dwrite')
else
    pragtical_sources += 'fallbackfont.c'
    if host_machine.system() == 'darwin'
        pragtical_deps += dependency('appleframeworks', modules: ['CoreText', 'CoreFoundation', 'CoreGraphics'])
    endif
endif

if lua_jit_found
    pragtical_sources += 'ffiexports.c'
    if host_machine.system() != 'windows' and host_machine.system() != 'darwin'
        if get_option('export_all_symbols')
            # Export all local symbols for LuaJIT FFI access.
            # reminder: on mingw the valid flag is -Wl,--export-all-symbols
            pragtical_link_args += '-Wl,--export-dynamic'
        else
            ffi_export_symbols = [
                'ren_get_target_window_ffi',
                'rencache_set_clip_rect_ffi',
                'rencache_draw_rect_ffi',
                'rencache_draw_text_ffi',
                'rencache_begin_frame_ffi',
                'system_get_time_ffi',
                'system_wait_event_ffi',
                'system_sleep_ffi',
                'system_has_pending_events_ffi',
            ]

            foreach symbol : ffi_export_symbols
                pragtical_link_args += '-Wl,--export-dynamic-symbol=' + symbol
            endforeach
        endif
    elif host_machine.system() == 'darwin'
        # macOS export dynamic symbols option slightly different
        pragtical_link_args += '-Wl,-export_dynamic'
    endif
endif

dirmonitor_backends = get_option('dirmonitor_backends')

if dirmonitor_backends.length() == 0
    if cc.has_function('inotify_init', prefix : '#include<sys/inotify.h>')
        dirmonitor_backends += 'inotify'
    endif

    if host_machine.system() == 'darwin' and cc.check_header('CoreServices/CoreServices.h')
        dirmonitor_backends += 'fsevents'
    endif

    if cc.has_function('kqueue', prefix : '#include<sys/event.h>')
        dirmonitor_backends += 'kqueue'
    endif

    if cc.has_function('create_inode_watcher', prefix : '#include<fcntl.h>')
        dirmonitor_backends += 'inodewatcher'
    endif

    if dependency('libkqueue', required : false).found()
        dirmonitor_backends += 'kqueue'
    endif

    if host_machine.system() == 'windows'
        dirmonitor_backends += 'win32'
    endif

    dirmonitor_backends += 'dummy'
endif

foreach backend : dirmonitor_backends
    if backend == 'inotify'
        pragtical_sources += 'api' / 'dirmonitor' / 'inotify.c'
        pragtical_cargs += '-DDIRMONITOR_INOTIFY'
    elif backend == 'fsevents'
        pragtical_sources += 'api' / 'dirmonitor' / 'fsevents.c'
        pragtical_cargs += '-DDIRMONITOR_FSEVENTS'
    elif backend == 'kqueue'
        pragtical_sources += 'api' / 'dirmonitor' / 'kqueue.c'
        libkqueue_dep = dependency('libkqueue', required : false)
        if libkqueue_dep.found()
            pragtical_deps += libkqueue_dep
        endif
        pragtical_cargs += '-DDIRMONITOR_KQUEUE'
    elif backend == 'inodewatcher'
        add_languages('cpp')
        pragtical_sources += 'api' / 'dirmonitor' / 'inodewatcher.cpp'
        pragtical_cargs += '-DDIRMONITOR_INODEWATCHER'
    elif backend == 'win32'
        pragtical_sources += 'api' / 'dirmonitor' / 'win32.c'
        pragtical_cargs += '-DDIRMONITOR_WIN32'
    elif backend == 'dummy'
        pragtical_sources += 'api' / 'dirmonitor' / 'dummy.c'
        pragtical_cargs += '-DDIRMONITOR_DUMMY'
    else
        error('Unknown dirmonitor backend @0@'.format(backend))
    endif
endforeach

summary('dirmonitor backends', dirmonitor_backends)

# luajit compatibility files
if lua_compat_needed
    pragtical_sources += [
        'compat/liolib.c',
        'compat/lstrlib.c',
        'compat/ltablib.c',
        'compat/lutf8lib.c'
    ]

    if not lua_jit_found
        pragtical_sources += 'compat/ljbitlib.c'
    endif
endif

message('lua-compat-5.3 needed: @0@'.format(lua_compat_needed))

pragtical_rc = []
if host_machine.system() == 'windows'
    pragtical_deps += cc.find_library('dwmapi', required: true)
    windows = import('windows')
    pragtical_rc += windows.compile_resources('../resources/icons/icon.rc')
    pragtical_rc += windows.compile_resources('../resources/windows/manifest.rc')
    version_rc = configure_file(
        input: '../resources/windows/version.rc.in',
        output: 'version.rc',
        configuration: conf_data
    )
    pragtical_rc += windows.compile_resources(version_rc)

    # solve missing symbols when building from sdl3 cmake subproject
    if sdl_dep.type_name() == 'internal'
        pragtical_deps += cc.find_library('winmm', required : true)
        pragtical_deps += cc.find_library('imm32', required: true)
        pragtical_deps += cc.find_library('setupapi', required: true)
        pragtical_deps += cc.find_library('version', required: true)
        pragtical_deps += iconv_dep
    endif

    if cc.get_id() == 'gcc' and get_option('b_pgo') == 'generate'
        # MinGW GCC does not always inject libgcov for static PGO links.
        pragtical_deps += cc.find_library('gcov', required: true)
    endif
elif host_machine.system() == 'darwin'
    pragtical_sources += 'bundle_open.m'

    # SDL's CMake framework dependencies are not propagated by the subproject.
    if sdl_dep.type_name() == 'internal'
        pragtical_link_args += [
            '-framework', 'Carbon',
            '-framework', 'CoreFoundation',
            '-framework', 'CoreAudio',
            '-framework', 'AudioToolbox',
            '-framework', 'AVFoundation',
            '-framework', 'Metal',
            '-framework', 'AppKit',
            '-framework', 'CoreVideo',
            '-framework', 'IOKit',
            '-framework', 'UniformTypeIdentifiers'
        ]
    endif
endif

pragtical_includes += include_directories('.')

# load and configure linenoise
if get_option('repl_history')
    if lua_jit_found
        linenoise_jit = 'jit=true'
    else
        linenoise_jit = 'jit=false'
    endif
    pragtical_deps += subproject('linenoise',
        default_options: default_fallback_options + [
            'default_library=static', linenoise_jit
        ]
    ).get_variable('linenoise_dep')
    pragtical_cargs += '-DPRAGTICAL_REPL_HISTORY'
endif

if get_option('sqlite3')
    sqlite3_dep = disabler()
    if get_option('wrap_mode') != 'forcefallback' and 'sqlite3' not in get_option('force_fallback_for')
        sqlite3_dep = dependency('sqlite3', version: '>=3.8.7', required: false, allow_fallback: false)
    endif
    if not sqlite3_dep.found()
        sqlite3_dep = subproject('sqlite3', default_options: default_fallback_options).get_variable('sqlite3_dep')
    endif
    pragtical_deps += sqlite3_dep
    pragtical_sources += 'api/db.c'
    pragtical_cargs += '-DPRAGTICAL_SQLITE3'
endif

# enable networking support
if get_option('net')
    pragtical_deps += dependency('SDL3_net', 'sdl3-net', fallback: ['sdl3_net', 'sdl3_net_dep'],
        default_options: default_fallback_options + ['default_library=static']
    )

    use_system_mbedtls = get_option('wrap_mode') != 'forcefallback'

    mbedtls_dep = disabler()
    mbedx509_dep = disabler()
    tfpsacrypto_dep = disabler()
    system_mbedtls_ok = false

    if use_system_mbedtls
        mbedtls_dep = dependency('mbedtls', version: '>=4.0.0', required: false)
        mbedx509_dep = dependency('mbedx509', version: '>=4.0.0', required: false)
        tfpsacrypto_dep = dependency('tfpsacrypto', required: false)
        system_mbedtls_ok = mbedtls_dep.found() and mbedx509_dep.found() and tfpsacrypto_dep.found()
    endif

    if not use_system_mbedtls or not system_mbedtls_ok
        mbedtls = subproject('mbedtls',
            default_options: default_fallback_options + ['default_library=static']
        )
        mbedtls_dep = mbedtls.get_variable('mbedtls_dep')
        mbedx509_dep = mbedtls.get_variable('mbedx509_dep')
        tfpsacrypto_dep = mbedtls.get_variable('tfpsacrypto_dep')
    endif

    pragtical_deps += [mbedtls_dep, mbedx509_dep, tfpsacrypto_dep]

    pragtical_sources += 'api/net.c'
    pragtical_cargs += '-DPRAGTICAL_NET'
endif

msvc_pgo = get_option('msvc_pgo')
if msvc_pgo != 'off'
    if cc.get_id() != 'msvc' or not get_option('b_lto') or get_option('b_pgo') != 'off'
        error('msvc_pgo requires MSVC with b_lto=true and b_pgo=off')
    endif
    # Meson 1.12 puts b_pgo's /link flags into compile commands too.
    # MSVC instruments at link time, so apply its flags only to the editor.
    pragtical_link_args += msvc_pgo == 'generate' ? '/GENPROFILE' : '/USEPROFILE'
endif

msvc_pgo_enabled = cc.get_id() == 'msvc' and (msvc_pgo != 'off' or get_option('b_pgo') != 'off')
pragtical_exe_link_args = pragtical_link_args
if msvc_pgo_enabled
    # The GUI and console executables share a basename, but their PGO
    # databases must remain separate for instrumentation and profile use.
    pragtical_exe_link_args += '/PGD:' + (meson.current_build_dir() / 'pragtical.pgd')
endif

executable('pragtical',
    pragtical_sources + pragtical_rc,
    include_directories: pragtical_includes,
    dependencies: pragtical_deps,
    c_args: pragtical_cargs,
    objc_args: pragtical_cargs,
    link_args: pragtical_exe_link_args,
    link_whole: pragtical_link_whole,
    install_dir: pragtical_bindir,
    install: true,
    win_subsystem: 'windows',
)

if host_machine.system() == 'windows'
    # MSVC generates pragtical.lib/.exp as side effects of linking. Without a
    # distinct implib name, the .exe and .com builds race to write the same
    # files in parallel and one fails with LNK1104.
    pragtical_com_link_args = pragtical_link_args
    if cc.get_id() == 'msvc' or cc.get_id() == 'clang-cl'
        pragtical_com_link_args += '/IMPLIB:pragtical_com.lib'
    endif
    if msvc_pgo_enabled
        pragtical_com_link_args += '/PGD:' + (meson.current_build_dir() / 'pragtical_com.pgd')
    endif
    executable('pragtical',
        pragtical_sources + pragtical_rc,
        include_directories: pragtical_includes,
        dependencies: pragtical_deps,
        c_args: pragtical_cargs,
        objc_args: pragtical_cargs,
        link_args: pragtical_com_link_args,
        link_whole: pragtical_link_whole,
        name_suffix: 'com',
        install_dir: pragtical_bindir,
        install: true,
        win_subsystem: 'console',
    )
endif
