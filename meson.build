project('pragtical',
    ['c', 'cpp'],
    version : '3.16.0',
    license : 'MIT',
    meson_version : '>= 0.63',
    default_options : [
        'c_std=gnu11,c11',
        'wrap_mode=nofallback'
    ]
)

version = meson.project_version()
mod_version = version.split('.')
cc = meson.get_compiler('c')

#===============================================================================
# Enable static linking on windows
#===============================================================================
if host_machine.system() == 'windows'
    use_forcefallback = get_option('wrap_mode') == 'forcefallback'
    use_static_sys_libs = cc.get_id() == 'gcc' or cc.get_id() == 'clang'
    if use_forcefallback and use_static_sys_libs
        add_global_link_arguments(['-static'], language: ['c', 'cpp'])
    endif
endif

#===============================================================================
# Configure output directories
#===============================================================================
if get_option('portable') or host_machine.system() == 'windows'
    pragtical_bindir = '/'
    pragtical_docdir = '/doc'
    pragtical_datadir = '/data'
elif get_option('bundle') and host_machine.system() == 'darwin'
    pragtical_bindir = 'Contents/MacOS'
    pragtical_docdir = 'Contents/Resources'
    pragtical_datadir = 'Contents/Resources'
else
    pragtical_bindir = 'bin'
    pragtical_docdir = 'share/doc/pragtical'
    pragtical_datadir = 'share/pragtical'
endif

#===============================================================================
# System dependency settings
#===============================================================================
use_system_lua = get_option('use_system_lua')

#===============================================================================
# If jit enabled search for luajit first to properly set project version
#===============================================================================
lua_jit_found = false
if get_option('jit')
    if not use_system_lua
        luajit_dep = subproject(
            'luajit',
            default_options: ['default_library=static', 'data_dir='+pragtical_datadir]
        ).get_variable('luajit_dep')
    else
        luajit_dep = dependency('luajit', required : false,
            default_options: ['default_library=static']
        )
    endif

    if luajit_dep.found()
        lua_jit_found = true
        version += '-jit'
    endif
endif

#===============================================================================
# Project version including git commit if possible
#===============================================================================
if get_option('buildtype') != 'release'
    git_command = find_program('git', required : false)

    if git_command.found()
        git_commit = run_command(
            [git_command, 'rev-parse', 'HEAD'],
            check : false
        ).stdout().strip()

        if git_commit != ''
            version += ' (git-' + git_commit.substring(0, 8) + ')'
        endif
    endif
endif

#===============================================================================
# Configuration
#===============================================================================
conf_data = configuration_data()
conf_data.set('PROJECT_BUILD_DIR', meson.current_build_dir())
conf_data.set('PROJECT_SOURCE_DIR', meson.current_source_dir())
conf_data.set('PROJECT_VERSION', version)
conf_data.set('PROJECT_ASSEMBLY_VERSION', meson.project_version() + '.0')
conf_data.set('MOD_VERSION_MAJOR', mod_version[0])
conf_data.set('MOD_VERSION_MINOR', mod_version[1])
conf_data.set('MOD_VERSION_PATCH', mod_version[2])

#===============================================================================
# Compiler Settings
#===============================================================================
if host_machine.system() == 'darwin'
    add_languages('objc')
endif

pragtical_includes = []
pragtical_cargs = [
    '-DPCRE2_STATIC',
    '-DPRAGTICAL_PROJECT_VERSION_STR="@0@"'.format(version)
]

renderer_backend = get_option('renderer_backend')
pragtical_cargs += '-DPRAGTICAL_DEFAULT_RENDERER_BACKEND="@0@"'.format(renderer_backend)
pragtical_cargs += '-DPRAGTICAL_HAVE_SDL_RENDERER'
pragtical_cargs += '-DPRAGTICAL_HAVE_SDL_GPU'
if get_option('arch_tuple') != ''
    arch_tuple = get_option('arch_tuple')
else
    arch_tuple = '@0@-@1@'.format(target_machine.cpu_family(), target_machine.system())
endif
pragtical_cargs += '-DPRAGTICAL_ARCH_TUPLE="@0@"'.format(arch_tuple)

# Silence MSVC/clang-cl deprecation warnings for standard CRT functions
# (strcpy/strerror/getenv/freopen/...). The "secure" *_s variants are
# non-portable MSVC extensions; we use the standard functions intentionally.
if cc.get_argument_syntax() == 'msvc'
    pragtical_cargs += '-D_CRT_SECURE_NO_WARNINGS'
endif

#===============================================================================
# Linker Settings
#===============================================================================
pragtical_link_args = []
pragtical_link_whole = []
if host_machine.system() == 'darwin'
    pragtical_link_args += ['-framework', 'CoreServices', '-framework', 'Foundation']
endif

#===============================================================================
# Dependencies
#===============================================================================
if not get_option('source-only')
    libm = cc.find_library('m', required : false)
    libdl = cc.find_library('dl', required : false)
    librt = cc.find_library('rt', required : false)

    if host_machine.system() == 'windows'
        if cc.get_argument_syntax() == 'msvc'
            iconv_dep = dependency('iconv', required: true,
                fallback: ['libiconv', 'libiconv_dep'])
            if iconv_dep.type_name() == 'internal'
                libiconv_project = subproject('libiconv')
                install_data(libiconv_project.get_variable('libiconv_license'),
                    install_dir: pragtical_docdir, rename: 'libiconv-COPYING.LIB')
            endif
        else
            iconv_dep = cc.find_library('iconv', required: false)
        endif
    endif

    default_fallback_options = ['warning_level=0', 'werror=false']

    if not use_system_lua and not lua_jit_found
        lua_dep = subproject('lua',
        default_options: default_fallback_options + [
                'default_library=static',
                'line_editing=disabled',
                'interpreter=false'
            ]
        ).get_variable('lua_dep')
    elif not lua_jit_found
        # Lua has no official .pc file
        # so distros come up with their own names
        lua_names = [
            'lua5.4', # Debian
            'lua-5.4', # FreeBSD
            'lua',    # Fedora
            'lua5.3', # Debian
            'lua-5.3', # FreeBSD
            'lua5.2', # Debian
            'lua-5.2', # FreeBSD
        ]

        foreach lua : lua_names
            last_lua = (lua == lua_names[-1] or get_option('wrap_mode') == 'forcefallback')
            lua_dep = dependency(lua, fallback: last_lua ? ['lua', 'lua_dep'] : [], required : false,
                version: '>= 5.2',
                default_options: default_fallback_options + ['default_library=static', 'line_editing=false', 'interpreter=false']
            )
            if lua_dep.found()
                break
            endif

            if last_lua
                # If we could not find lua on the system and fallbacks are disabled
                # try the compiler as a last ditch effort, since Lua has no official
                # pkg-config support.
                lua_dep = cc.find_library('lua', required : true)
            endif
        endforeach
    else
        lua_dep = luajit_dep
        pragtical_cargs += '-DLUA_JIT'
    endif

    pcre2_dep = dependency('libpcre2-8', fallback: ['pcre2', 'libpcre2_8'],
        default_options: default_fallback_options + ['default_library=static', 'grep=false', 'test=false']
    )

    if get_option('wrap_mode') == 'forcefallback'
        # FreeType's PNG support pulls libpng as a nested fallback. Pre-resolve
        # libpng and zlib as static subprojects so --forcefallback does not
        # leave pragtical linked against libpng/zlib dylibs on macOS.
        dependency('zlib', fallback: ['zlib', 'zlib_dep'],
            default_options: default_fallback_options + ['default_library=static']
        )
        dependency('libpng', fallback: ['libpng', 'libpng_dep'],
            default_options: default_fallback_options + ['default_library=static']
        )
    endif

    freetype_dep = dependency('freetype2', fallback: ['freetype2', 'freetype_dep'],
        default_options: default_fallback_options + ['default_library=static', 'zlib=enabled', 'bzip2=disabled', 'png=enabled', 'harfbuzz=disabled', 'brotli=disabled']
    )

    harfbuzz_options = default_fallback_options + [
        'default_library=static',
        'glib=disabled',
        'gobject=disabled',
        'cairo=disabled',
        'chafa=disabled',
        'icu=disabled',
        'graphite=disabled',
        'graphite2=disabled',
        'freetype=enabled',
        'fontations=disabled',
        'gdi=disabled',
        'directwrite=disabled',
        'coretext=disabled',
        'harfrust=disabled',
        'kbts=disabled',
        'wasm=disabled',
        'raster=disabled',
        'vector=disabled',
        'subset=disabled',
        'tests=disabled',
        'introspection=disabled',
        'docs=disabled',
        'utilities=disabled',
        'benchmark=disabled'
    ]

    if host_machine.system() == 'windows' and get_option('wrap_mode') == 'forcefallback'
        harfbuzz_windows_options = harfbuzz_options + [
            # The app links this archive whole on MinGW. Keep HarfBuzz as
            # regular objects so LTO/PGO builds do not depend on ld's LTO
            # plugin handling inside a whole-archive static library.
            'b_lto=false',
            'b_pgo=off'
        ]
        harfbuzz_subproject = subproject('harfbuzz', default_options: harfbuzz_windows_options)
        harfbuzz_dep = harfbuzz_subproject.get_variable('libharfbuzz_dep')

        # MinGW LTO/PGO static links have failed to extract HarfBuzz API objects
        # from the archive even though libharfbuzz.a is present on the link line.
        pragtical_link_whole += harfbuzz_subproject.get_variable('libharfbuzz')
        harfbuzz_pragtical_dep = harfbuzz_dep.partial_dependency(
            compile_args: true,
            includes: true,
            sources: true
        )
    else
        harfbuzz_dep = dependency('harfbuzz', fallback: ['harfbuzz', 'libharfbuzz_dep'],
            default_options: harfbuzz_options
        )
        harfbuzz_pragtical_dep = harfbuzz_dep
    endif

    uchardet_dep = dependency('uchardet', fallback: ['uchardet', 'uchardet_dep'],
        default_options: default_fallback_options + ['default_library=static', 'test=false']
    )

    if get_option('wrap_mode') != 'forcefallback'
        sdl_dep = dependency('sdl3', version: '>=3.4.0')
    else
        cmake = import('cmake')

        sdl_build_type = 'Release'
        if get_option('buildtype') == 'debug'
            sdl_build_type = 'Debug'
        endif

        sdl_x11 = 'ON'
        sdl_wayland = 'ON'
        if host_machine.system() == 'windows' or host_machine.system() == 'darwin'
            sdl_x11 = 'OFF'
            sdl_wayland = 'OFF'
        endif

        sdl_opengl = 'ON'
        sdl_opengles = 'ON'
        if host_machine.system() == 'windows'
            sdl_opengl = 'OFF'
            sdl_opengles = 'OFF'
        endif

        sdl_osx_deploy_target = '10.11'
        if host_machine.system() == 'darwin' and target_machine.cpu_family() == 'aarch64'
            sdl_osx_deploy_target = '11.0'
        endif

        sdl_options = cmake.subproject_options()

        sdl_vulkan = 'OFF'
        sdl_metal = 'OFF'
        if host_machine.system() == 'darwin'
            sdl_metal = 'ON'
        else
            sdl_vulkan = 'ON'
        endif

        sdl_options.add_cmake_defines({
            'CMAKE_BUILD_TYPE': sdl_build_type,
            'CMAKE_POSITION_INDEPENDENT_CODE': 'ON',
            'CMAKE_OSX_DEPLOYMENT_TARGET': sdl_osx_deploy_target,
            'SDL_DEPS_SHARED': 'ON', 'SDL_SHARED': 'OFF', 'SDL_STATIC': 'ON',
            'SDL_DBUS': 'ON', 'SDL_IBUS': 'ON', 'SDL_AUDIO': 'ON',
            'SDL_GPU': 'ON', 'SDL_RPATH': 'OFF', 'SDL_PIPEWIRE': 'ON',
            'SDL_CAMERA': 'OFF', 'SDL_JOYSTICK': 'OFF', 'SDL_HAPTIC': 'OFF',
            'SDL_HIDAPI': 'OFF', 'SDL_DIALOG': 'ON', 'SDL_POWER': 'OFF',
            'SDL_SENSOR': 'OFF', 'SDL_VULKAN': sdl_vulkan, 'SDL_METAL': sdl_metal, 'SDL_LIBUDEV': 'ON',
            'SDL_X11': sdl_x11, 'SDL_WAYLAND': sdl_wayland,
            'SDL_TESTS': 'OFF', 'SDL_X11_XTEST': 'OFF',
            'SDL_OPENGL': sdl_opengl, 'SDL_OPENGLES': sdl_opengles,
            'SDL_DIRECTX': 'ON', 'SDL_EXAMPLES': 'OFF',
            'SDL_SYSTEM_ICONV': 'ON', 'SDL_LIBICONV': 'ON',
            'SDL_VENDOR_INFO': 'pragtical'
        })

        if host_machine.system() == 'linux'
            # SDL_internal.h enables GNU extensions, so CMake's libc probes
            # need the same feature set. CMake 4 does not pass SDL's
            # CMAKE_REQUIRED_FLAGS to check_symbol_exists() try-compiles.
            sdl_options.add_cmake_defines({
                'CMAKE_REQUIRED_DEFINITIONS': '-D_GNU_SOURCE=1'
            })
        endif

        if host_machine.system() == 'windows'
            if cc.get_argument_syntax() == 'msvc'
                # Meson's CRT option is not forwarded to CMake subprojects.
                # SDL must probe and compile against the editor's runtime.
                sdl_debug_crt = sdl_build_type == 'Debug' ? 'Debug' : ''
                sdl_auto_crt = get_option('buildtype') == 'plain' ? '' : 'MultiThreaded' + sdl_debug_crt
                sdl_crt_options = {
                    'none': '',
                    'md': 'MultiThreadedDLL',
                    'mdd': 'MultiThreadedDebugDLL',
                    'mt': 'MultiThreaded',
                    'mtd': 'MultiThreadedDebug',
                    'from_buildtype': sdl_auto_crt == '' ? '' : sdl_auto_crt + 'DLL',
                    'static_from_buildtype': sdl_auto_crt,
                }
                sdl_options.add_cmake_defines({
                    'CMAKE_MSVC_RUNTIME_LIBRARY': sdl_crt_options[get_option('b_vscrt')],
                    # SDL's MSVC cache assumes iconv.h is absent. Probe the
                    # actual environment so external GNU libiconv is enabled.
                    'SDL_PRESEED': 'OFF',
                })
                if iconv_dep.type_name() == 'internal'
                    sdl_options.add_cmake_defines({
                        'CMAKE_PROJECT_SDL3_INCLUDE': meson.current_source_dir() / 'scripts/cmake/meson-iconv.cmake',
                        # SDL also includes iconv.h in its libc symbol probes.
                        'CMAKE_REQUIRED_INCLUDES': iconv_dep.get_variable('includedir'),
                    })
                    # CMake-to-Meson translation drops sibling subproject
                    # include directories, so pass the headers explicitly.
                    sdl_options.append_compile_args('c',
                        '/I' + iconv_dep.get_variable('includedir'), target: 'SDL3-static')
                endif
            endif

            # warn about the implications of missing iconv
            if not iconv_dep.found()
                warning('LIBICONV not found, various encoding conversions may fail')
            endif
        endif

        sdl = cmake.subproject('sdl3', options: sdl_options)
        sdl_dep = sdl.dependency('SDL3-static')
        meson.override_dependency('sdl3', sdl_dep)
    endif

    sdl_image = dependency('SDL3_image', 'sdl3-image', fallback: ['sdl3_image', 'sdl3_image_dep'],
        default_options: default_fallback_options + ['default_library=static']
    )
    sdl_mixer = dependency('SDL3_mixer', 'sdl3-mixer', version: '>=3.2.4',
        fallback: ['sdl3_mixer', 'sdl3_mixer_dep'],
        default_options: default_fallback_options + ['default_library=static']
    )

    pragtical_deps = [lua_dep, sdl_dep, sdl_image, sdl_mixer, freetype_dep, harfbuzz_pragtical_dep, pcre2_dep, uchardet_dep, libm, libdl, librt]

    # Load the wrap explicitly because this project defaults to nofallback.
    sljit_opt = get_option('lutf8_jit')
    sljit_dep = disabler()
    force_sljit_wrap = (get_option('wrap_mode') == 'forcefallback'
                        or 'sljit' in get_option('force_fallback_for'))
    if not sljit_opt.disabled() and not force_sljit_wrap
        sljit_dep = dependency('sljit', version: '>=0.95', required: false)
    endif
    if not sljit_dep.found()
        sljit_project = subproject('sljit', required: sljit_opt,
            default_options: default_fallback_options)
        if sljit_project.found()
            sljit_dep = sljit_project.get_variable('sljit_dep')
        endif
    endif
    if sljit_dep.found()
        # Let SLJIT detect the target CPU, including during cross builds.
        if cc.compiles('''
            #include <sljitLir.h>
            #if defined(SLJIT_CONFIG_UNSUPPORTED) && SLJIT_CONFIG_UNSUPPORTED
            #error Unsupported SLJIT target
            #endif
            _Static_assert(sizeof(void *) == (1 << SLJIT_WORD_SHIFT), "Unsupported pointer size");
        ''', dependencies: sljit_dep.partial_dependency(compile_args: true, includes: true),
            name: 'SLJIT support for the target')
            pragtical_deps += sljit_dep
            pragtical_cargs += '-DLUTF8_JIT'
            if sljit_dep.type_name() == 'internal'
                install_data(sljit_project.get_variable('sljit_license'),
                    install_dir: pragtical_docdir, rename: 'sljit-LICENSE')
            endif
        elif sljit_opt.enabled()
            error('SLJIT does not support the target architecture or ABI')
        endif
    endif
endif

lua_compat_needed = lua_dep.version() < '5.3.0'

#===============================================================================
# Check for X11 existence to detect scale factor when video driver is x11
#===============================================================================
if host_machine.system() != 'darwin' and cc.find_library('X11', required : false).found()
    pragtical_cargs += '-DX11_FOUND'
endif

#===============================================================================
# Install Configuration
#===============================================================================
if get_option('portable') or host_machine.system() == 'windows'
    if host_machine.system() == 'windows'
        configure_file(
            input: 'resources/windows/pragtical.exe.manifest.in',
            output: 'pragtical.exe.manifest',
            configuration: conf_data
        )
    endif
    install_data('resources/portable/README.md',
        install_dir : pragtical_bindir / 'user'
    )
elif get_option('bundle') and host_machine.system() == 'darwin'
    pragtical_cargs += '-DMACOS_USE_BUNDLE'
    conf_data.set(
        'CURRENT_YEAR',
        run_command('date', '+%Y', capture: true).stdout().strip()
    )
    install_data('resources/icons/icon.icns', install_dir : 'Contents/Resources')
    configure_file(
        input : 'resources/macos/Info.plist.in',
        output : 'Info.plist',
        configuration : conf_data,
        install : true,
        install_dir : 'Contents'
    )
else
    if host_machine.system() == 'linux'
        install_data('resources/icons/logo.svg',
            install_dir : 'share/icons/hicolor/scalable/apps',
            rename : 'pragtical.svg'
        )
        install_data('resources/linux/dev.pragtical.Pragtical.desktop',
            install_dir : 'share/applications'
        )
        install_data('resources/linux/dev.pragtical.Pragtical.appdata.xml',
            install_dir : 'share/metainfo'
        )
    endif
endif

install_data('licenses/licenses.md', install_dir : pragtical_docdir)

excluded_apis = get_option('net') ? [] : ['net.lua']
if not get_option('sqlite3')
    excluded_apis += 'db.lua'
endif
install_subdir(
    'docs/api',
    install_dir : pragtical_datadir,
    strip_directory : true,
    exclude_files : excluded_apis
)

install_subdir(
    'data/core',
    install_dir : pragtical_datadir,
    exclude_files : get_option('net') ? ['start.lua'] : [
        'start.lua', 'http.lua', 'websocket.lua'
    ]
)

fs = import('fs')

data_dirs = ['fonts', 'plugins', 'colors', 'widget']
if lua_compat_needed
    data_dirs += ['compat']
endif
foreach data_module : data_dirs
    module_path = 'data' / data_module
    if fs.exists(module_path)
        install_subdir(module_path, install_dir : pragtical_datadir)
    else
        install_emptydir(pragtical_datadir / data_module)
    endif
endforeach

# Pull in widgets if necessary
if not fs.exists('data/widget/init.lua')
    subproject('widget', default_options: ['data_dir='+pragtical_datadir])
endif

# Pull extra colors
if get_option('extra_colors')
    subproject('colors', default_options: ['data_dir='+pragtical_datadir])
endif

# Pull extra languages
if get_option('extra_languages')
    subproject('plugins', default_options: ['data_dir='+pragtical_datadir])
endif

# Include the plugin manager
if get_option('ppm')
    default_ppm_options = [
        'static=true',
        'install_plugin=true',
        'pragtical_datadir='+pragtical_datadir,
        'binary_name=ppm.'+arch_tuple,
        'target_arch='+arch_tuple,
    ]
    subproject('ppm', default_options: default_ppm_options)
endif

configure_file(
    input : 'data/core/start.lua',
    output : 'start.lua',
    configuration : conf_data,
    install_dir : join_paths(pragtical_datadir, 'core'),
)

if not get_option('source-only')
    subdir('src')
    subdir('scripts')
endif
