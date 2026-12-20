# cbuild

[中文文档](README_CN.md)

This repository provides a lightweight build workflow for C/C++ projects, with optional VSCode integration and Conan support.

The optional **CBuild Tools** extension lives in the separate `cbuild-plugin-vscode` repository. See `docs/package.md` there for VSIX installation. This repository still provides the project templates installed by `--vscode`.

## Table of Contents

- [Quick Start](#quick-start)
- [Prerequisites](#prerequisites)
- [Global Install](#global-install)
- [Project Bootstrap](#project-bootstrap)
- [Uninstall](#uninstall)
- [cb.py / cb.sh Usage](#cbpy--cbsh-usage)
  - [cb.conf Parameters](#cbconf-parameters)
  - [Command Reference](#command-reference)
- [VSCode Configuration](#vscode-configuration)
- [Conan Usage](#conan-usage)

## Quick Start

```bash
# Bash variant (default) — install globally
curl -fsSL https://raw.githubusercontent.com/wiseforever/cbuild/master/install.sh | bash

cd my-project
# cb.conf is required; install it first (existing files are backed up)
curl -fsSL https://raw.githubusercontent.com/wiseforever/cbuild/master/install.sh | \
  bash -s -- --config

# Generate, build, and run
~/.cbuild/cb.sh -g
~/.cbuild/cb.sh -b
~/.cbuild/cb.sh -r
```

`-g`, `-b`, `-t`, and `-r` require an available `cb.conf` (project root first, then the optional script-directory fallback). If neither exists, they stop with an error instead of guessing a source directory. You can install the template above or write `cb.conf` manually.

## Prerequisites

- python3 (required for `cb.py`)
- CMake + make/Ninja
- MSVC / gcc / clang
- Conan (optional)
- VSCode (optional)
- C/C++ extension (VSCode, optional)
- clangd + CodeLLDB (VSCode, optional)

Environment notes:

- On Windows, it is recommended to run Bash scripts (`install.sh`, `cb.sh`) in Git Bash.
- For the Python workflow, install Python first.
- Conan is recommended to be installed via pip:

```bash
python -m pip install conan
```

## Global Install

The default installation is global: it installs `cb.py` or `cb.sh`, along with `CB_VERSION` and `cb_install.sh`, to a shared directory. `-g` and `--global` are also accepted. Global installation does not install `cb.conf`.

### GitHub

```bash
# Install Bash variant (default)
curl -fsSL https://raw.githubusercontent.com/wiseforever/cbuild/master/install.sh | bash

# Install Python variant
curl -fsSL https://raw.githubusercontent.com/wiseforever/cbuild/master/install.sh | bash -s -- --python

# Customize install directory
curl -fsSL https://raw.githubusercontent.com/wiseforever/cbuild/master/install.sh | \
  bash -s -- --prefix ~/.cbuild
```

### Gitee

```bash
# Install Bash variant (default)
curl -fsSL https://gitee.com/wiseforever/cbuild/raw/master/install.sh | bash -s -- --source gitee

# Install Python variant
curl -fsSL https://gitee.com/wiseforever/cbuild/raw/master/install.sh | bash -s -- --source gitee --python
```

### Version Selection

Installation uses curl or wget and works without Git. Without `--release`, the installer reads the default tag from the selected source's `master/CB_VERSION`. Passing `--release <tag>` downloads files directly by tag.

Only listing remote tags requires Git. These commands print one tag per line and install nothing.

```bash
bash install.sh --list-tags --source github
bash install.sh --list-tags --source gitee
```

```bash
# Pin a specific version (works for --global, --simple, --config, --vscode, and --format)
curl -fsSL https://raw.githubusercontent.com/wiseforever/cbuild/master/install.sh | \
  bash -s -- --release vX.Y.Z --python

# Gitee-only path: both CB_VERSION and tag files come from the Gitee mirror
curl -fsSL https://gitee.com/wiseforever/cbuild/raw/master/install.sh | \
  bash -s -- --source gitee

# Install cb.conf or VS Code templates from a pinned version
~/.cbuild/cb_install.sh --config /path/to/project --release vX.Y.Z
~/.cbuild/cb_install.sh --vscode /path/to/project --release vX.Y.Z
```

- Any Git tag name works, including `stable` and `test/demo`. `--release latest` selects a literal tag named `latest`. GitHub downloads use `refs/tags/`. Gitee resolves names directly, so avoid giving a tag and branch the same name.
- `--source github|gitee` selects both the `CB_VERSION` lookup and the tag files. The selected source is authoritative; a missing file is an error and is not fetched from the other source.
- `--base-url` requires a custom raw URL template containing `{tag}` and an explicit `--release`. The installer fetches files directly from that path without querying a Git remote.
- `cb_install.sh` keeps its own installation directory, variant, and source (unless overridden), but updates to `master/CB_VERSION` unless `--release` is given.
- Global and `--simple` installs keep the commit's `CB_VERSION`, which may differ from the tag name. Global installs record the selected tag in `INSTALL_RELEASE` in `.install.cfg`. Upgrade older installers using the new `master/install.sh`.
- `cb.sh --version` and `cb.py --version` display the contents of the adjacent `CB_VERSION` file, including any leading `v`, without enforcing a version format or loading a project `cb.conf`.
- To bump the core version, edit only the root `CB_VERSION` file. Write a single Git tag such as `v0.0.1` or `v0.0.2-beta.1`, commit the change, and tag that commit with the same value. On each remote, push the tag before pushing `master`. Keep published tags immutable.

After global install, use the full path to run it from any project directory:

```bash
cd my-project
~/.cbuild/cb.sh -g    # CMake generate
~/.cbuild/cb.sh -b    # build
~/.cbuild/cb.sh -r    # run
```

Global installation checks the `PATH` entries in `~/.bashrc` (or `~/.zshrc` when `SHELL` points to Zsh) and adds the installation directory if missing. Reinstalling restores the entry even if the current terminal still has the directory in its `PATH` after uninstalling. Open a new terminal to run `cb.sh` from any project directory.

The globally installed updater is named `cb_install.sh`; for example, run `~/.cbuild/cb_install.sh --python` to update the global installation and switch to the Python variant.

**Known limitation:** concurrent installations or updates to the same directory are not protected by a lock. In particular, simultaneous Bash/Python installations can remove each other's scripts even when both report success. Wait for each installation to finish before starting another. If this happens, wait for all installers to exit, then reinstall the desired variant into that directory once.

When using the global install, `cb.py` / `cb.sh` looks for `cb.conf` in this order:

1. Current working directory: `./cb.conf`
2. Script installation directory (fallback, only if you manually create `~/.cbuild/cb.conf`)

## Project Bootstrap

Run the install script in your project root. The default is a global Bash installation; use `--simple` to install files into the current project.

### GitHub

```bash
# Install Bash variant into the current project
curl -fsSL https://raw.githubusercontent.com/wiseforever/cbuild/master/install.sh | bash -s -- --simple

# Install Python variant into the current project
curl -fsSL https://raw.githubusercontent.com/wiseforever/cbuild/master/install.sh | bash -s -- --simple --python

# Install only .vscode templates to the current directory
curl -fsSL https://raw.githubusercontent.com/wiseforever/cbuild/master/install.sh | bash -s -- --vscode

# Install only .vscode templates to another project root
curl -fsSL https://raw.githubusercontent.com/wiseforever/cbuild/master/install.sh | bash -s -- --vscode /path/to/project

# Install only cb.conf to the current directory (or append a project path)
curl -fsSL https://raw.githubusercontent.com/wiseforever/cbuild/master/install.sh | bash -s -- --config

# Only pull .clang-format
curl -fsSL https://raw.githubusercontent.com/wiseforever/cbuild/master/install.sh | bash -s format
```

### Gitee

```bash
# Install Bash variant into the current project
curl -fsSL https://gitee.com/wiseforever/cbuild/raw/master/install.sh | bash -s -- --source gitee --simple

# Install Python variant into the current project
curl -fsSL https://gitee.com/wiseforever/cbuild/raw/master/install.sh | bash -s -- --source gitee --simple --python

# Install only .vscode templates to the current directory
curl -fsSL https://gitee.com/wiseforever/cbuild/raw/master/install.sh | bash -s -- --source gitee --vscode

# Install only cb.conf to the current directory (or append a project path)
curl -fsSL https://gitee.com/wiseforever/cbuild/raw/master/install.sh | bash -s -- --source gitee --config

# Only pull .clang-format
curl -fsSL https://gitee.com/wiseforever/cbuild/raw/master/install.sh | bash -s -- --source gitee format
```

Notes:

- A simple install moves existing `.vscode`, `cb.py`, `cb.sh`, `CB_VERSION`, `cb.conf`, and `cmake/ez_custom_func.cmake` to `cbuild_bak/` before installing replacements.
- `--vscode [directory]` installs the four VS Code templates. Existing `.vscode` is moved to `<directory>/cbuild_bak/` first.
- The installer never downloads, creates, replaces, or backs up project `.clangd`; the build scripts maintain it.
- All required files are downloaded before replacement; a download failure leaves existing files untouched.
- Global updates back up the scripts, `CB_VERSION`, and the installation manifest. If replacement fails, the installer attempts to restore the previous files. If recovery is incomplete, it keeps the backups and prints their location.
- `--config [directory]` installs only `cb.conf`. An existing configuration is moved to `<directory>/cbuild_bak/` first.
- If you do not use VSCode, only `cb.py` or `cb.sh` plus `cb.conf` is required.
- `install.sh` does not generate or overwrite `.vscode/tasks.json`. The repository keeps the task files for users who still want to use VS Code's built-in Tasks manually.

## Uninstall

### Uninstall Global Installation
Uninstall using the installed updater or a downloaded `install.sh`.

```bash
# Globally installed updater:
~/.cbuild/cb_install.sh --uninstall --yes

# Re-download the installer (use --yes because stdin is not interactive):
curl -fsSL https://raw.githubusercontent.com/wiseforever/cbuild/master/install.sh | \
  bash -s -- --uninstall --yes

# Uninstall a custom installation directory via the default updater:
~/.cbuild/cb_install.sh --uninstall --prefix /path/to/cbuild --yes
```

Uninstall is local-only and does not query GitHub. It refuses `/`, your home directory, and directories that do not look like a cbuild installation. `--yes` is required when stdin is not a terminal.

### Uninstall Project-local Installation

For a project-local (simple) install, simply delete the installed files from your project directory:

```bash
rm cb.py cb.sh CB_VERSION cb.conf
rm -rf .vscode/ cmake/cbuild_bak/
```

## cb.py / cb.sh Usage

Both scripts need `cb.conf` for build operations, with this lookup order (`-h/--help`, `--version`, and no-argument runs do not require it):

1. current working directory: `./cb.conf`
2. script directory fallback: `cb.conf`

### Regarding `CMAKE_C_COMPILER` / `CMAKE_CXX_COMPILER`

`cb.py` and `cb.sh` behave as follows:

- If `[compiler] compiler` is **empty or unset**: no `-DCMAKE_C_COMPILER` / `-DCMAKE_CXX_COMPILER` is injected; CMake uses the normal environment.
- When `compiler` is **configured**, cbuild selects the C and C++ compilers from one GCC, Clang or Zig driver.
  - `gcc` → `gcc/g++`; `gcc-9` → `gcc-9/g++-9`.
  - `clang` → `clang/clang++`; `clang-14` → `clang-14/clang++-14`. Clang is never paired with G++.
  - `zig`, `zig.exe` and versioned names such as `zig-0.17.1` select a single Zig executable for `cc` and `c++`. Specify just the driver name or path. The CMake toolchain generated by `-g` calls `zig ar rcs` directly to create and index C and C++ static libraries.
  - Cross prefixes, `.exe` suffixes and paths are supported; the corresponding C++ driver can also be the entry point. Companion drivers are located in the same directory first, then by matching name on PATH.
  - Compiler directories are temporarily prepended to subprocess PATH, without changing persistent environment settings.
- In `MSVC` mode (`[msvc] enable=1` with valid `msvc_env_script`), the CMake build environment is initialized via `vcvarsall.bat`.

Note: this temporary `PATH` change is process-local and does not modify user/system persistent environment variables.

### Cross-compiling with Clang or Zig

To build for Linux ARM64 with Zig, use the following settings. On Windows, first set `[msvc] enable = 0`.

```ini
[compiler]
compiler = zig
target_triple = aarch64-linux-gnu
```

- Leave `target_triple` empty or omit it to use the compiler's default target. Only explicit Clang and Zig drivers accept this option. For GCC, select a cross driver such as `aarch64-linux-gnu-gcc`.
- Run `-g` and then `-b`. This example builds in `build/aarch64-linux-gnu-Release` by default. With `output_dir_use_subdir` disabled, clean or change `output_dir` before switching platforms. Use `-r` only when the host can run the binary.
- cbuild sets the CMake target system and processor, passes `-target` to Zig and sets `CMAKE_C_COMPILER_TARGET` and `CMAKE_CXX_COMPILER_TARGET` for Clang. Use a target name accepted by your driver. Supply any extra sysroot, SDK or unrecognized system name via `[toolchain] custom_file`.
- Enter the target triple accepted by the driver directly. Both Zig and Clang accept `aarch64-linux-gnu`. Other targets may use different spellings. For Windows ARM64, examples include `aarch64-windows-gnu` for Zig and `aarch64-w64-mingw32` for LLVM-MinGW.

### cb.conf Parameters

All the parameters in `cb.conf` can be modified according to your needs.

> **Global install path note:**
> `cb.py` / `cb.sh` looks for `cb.conf` in the following order:
> 1. **Current working directory** `./cb.conf` (project-local config)
> 2. **Script directory** (fallback, i.e. `~/.cbuild/cb.conf`)
>
> When changing the build type (`-t` / `--type`), the script always writes to whichever file was actually loaded — project-local first, global fallback otherwise. They do not interfere with each other.
>
> Relative `source_dir` is resolved from the directory of the active `cb.conf`; a relative `output_dir` is resolved from `source_dir`.

```ini
[build]
## Compilation type: Debug or Release
build_type = Debug

## Source directory, "." means the current directory
source_dir = .

## Base output directory, defaults to build
output_dir = output

## Default true: append the build type, e.g. output/Debug
# output_dir_use_subdir = true

## Default false: include the compiler in the subdirectory; requires output_dir_use_subdir = true
# subdir_use_compiler = false

## Build tool: Ninja, Unix Makefiles, ...
generator = Ninja

## Parallel compilation jobs, auto uses the CPU core count
parallel_jobs = auto

## Compiler settings (excluding MSVC); ignored when msvc enable takes effect
[compiler]
## One GCC, Clang or Zig driver name or path selects the C/C++ pair
compiler = gcc
## Optional target for Clang and Zig only
# target_triple = aarch64-linux-gnu

## Conan package manager settings
[conan]
## Whether to use Conan
enable = 1

## Profile for local tools. A single configured name applies to both contexts.
# build = gcc

## Profile for target dependencies. With distinct names, only host is generated.
# host = gcc

## vcpkg package manager settings
[vcpkg]
## Enable the vcpkg toolchain
enable = 1

## Optional; falls back to the VCPKG_ROOT environment variable
root = /path/to/vcpkg

## Direct vcpkg.cmake path; takes precedence over root
toolchain_file =

## Empty lets vcpkg infer it from the active compiler
triplet =

[toolchain]
## User-maintained CMake toolchain extension
custom_file = cbuild_custom.cmake

## The MSVC compiler needs the path of the vcvarsall.bat environment script
[msvc]
## Whether to use the MSVC compiler: 1, True, true enables it; 0, False, false disables it
enable = 1

## MSVC environment script path
msvc_env_script = D:/Develop/Visual Studio/2019/BuildTools/VC/Auxiliary/Build/vcvarsall.bat

## Target bitness of executables: x86 or x64
host_arch = x64
```

`output_dir_use_subdir` defaults to `true`, creating a build-type subdirectory. When set to `false`, the build directory is exactly `output_dir`, regardless of `subdir_use_compiler`. `subdir_use_compiler` defaults to `false`; enabling it includes the compiler name and version in the subdirectory. When switching compilers without isolated directories, clear the CMake cache first or use a separate `output_dir`.

With `output_dir_use_subdir = false`, Debug and Release share a build directory. For single-config generators such as Ninja, Unix Makefiles, and NMake Makefiles, the last successful `-g` determines the build type. Running `-b Debug` or `-r Debug` alone can still build or run the Release executable. To switch from Release to Debug, run `-g Debug`, then `-b Debug`, then `-r Debug`.

### Conan profiles

`--conan` uses the same CMake generator as `-g`. It passes the generator to Conan for host dependencies (`-c:h`) and build tools (`-c:b`) for the current installation only.

Before writing a profile, `--conan-profile` compares the major versions of the GCC or Clang C and C++ drivers. If they differ, generation stops and any existing profile stays intact. Zig uses one executable for both drivers. `--conan` skips this check.

#### Zig, LLVM-MinGW on Windows and Clang with an explicit target triple

Run `--conan-profile`, `--conan` and `-g` in order when setting up or changing toolchains. Only the first step creates or replaces a profile. The examples assume both standalone Clang and the Clang bundled with Zig report major version 22, with `[conan] build` and `host` unset.

| compiler | target_triple | Shared build and host profile |
| --- | --- | --- |
| zig | empty | zig-clang-22 |
| clang | empty | clang-22 |
| zig | aarch64-linux-gnu | zig-clang-22-aarch64-linux-gnu |
| clang | aarch64-linux-gnu | clang-22-aarch64-linux-gnu |

- By default, cbuild generates one profile. When a target triple is set, Conan uses the `context` template variable to select the driver's native target for build tools and `target_triple` for host dependencies.
- Set either name or use the same name twice to share a profile. On Windows, profile generation treats names that differ only in case as identical. With distinct names, `--conan-profile` generates only the host profile and preserves the build profile.
- cbuild probes the driver and target C++ headers for OS, architecture, Clang major version, C++ standard and standard library. Zig uses its bundled Clang version. The driver must find the target's `<cstddef>`. Use manual profiles for extra SDKs, special ABIs or unsupported platforms.
- Generated profiles contain `[settings]` and `[buildenv]`. Zig profiles also use `[conf]` to run `zig ar rcs` when archiving C and C++ static libraries for dependencies that use Conan's CMakeToolchain. The project itself and shared libraries retain their existing rules.
- `--conan` passes the selected profiles directly to `conan install` for loading and validation. Skip `--conan-profile` when using existing profiles.
- The `zig-` prefix applies only to automatic Zig profile names. Explicit profile names and target triples stay unchanged.

#### GCC and other Clang drivers without an explicit target triple

Set `[compiler] compiler` to the toolchain driver, e.g. `gcc-9`. cbuild locates the C/C++ pair in the same directory or on PATH and uses it for profile generation and CMake configuration.

```bash
bash cb.sh --conan-profile       # Prefer conan.host as the name; otherwise apply the fallback rules
python3 cb.py --conan-profile    # Same behavior; --conan-profle is also accepted
bash cb.sh --conan
bash cb.sh -g
```

- Generation uses `conan.host` first, then `conan.build`. If both are empty, the compiler family and detected major version determine the name. GCC 13.2.1 uses `gcc-13` and Clang 19.1.7 uses `clang-19`. Names may contain letters, digits and `._+-`.
- Generation handles one profile for the configured toolchain and overwrites it without a backup, even if Conan is disabled; it does not install dependencies or run CMake. When both build and host are configured with different names, only the host profile is generated; build is left untouched.
- `[buildenv]` explicitly records `CC` and `CXX`. Tool queries from the compiler itself, matching prefixes and the toolchain directory locate `AR`, `AS`, `LD`, `NM`, `RANLIB`, `STRIP`, `OBJCOPY` and `OBJDUMP`; compiler directories are prepended to `PATH`. Missing tools produce a warning and are omitted; prefixed driver names do not fall back to unprefixed binutils when companion tools are missing.
- Compiler paths are supplied by `[buildenv]`. When the compiler reports a valid sysroot (GCC's `-print-sysroot`), it is recorded as `[buildenv] SYSROOT` and `[conf] tools.build:sysroot`; compilers without that query are skipped.
- `--conan` uses the same naming rules. If only one name is set, both contexts use it. Conan loads and validates the profiles during `conan install`.
- Logs identify the active config file, script path and each profile's source (configured / auto / default).
- Profile selection leaves existing files unchanged. Conan controls dependency builds. cbuild passes the configured compiler to CMake for the project itself.
- `-g` only wires the toolchain and runs the CMake configure: it never queries, validates or records Conan profiles and simply uses the Conan-generated files already in the build directory. `-b` only builds and also stays out of Conan and toolchains, pointing at `-g` when the build directory is not configured. After changing `[compiler] compiler` or a profile, run `--conan` yourself and then `-g`.
- Conan detects `os`, `arch` and `compiler.cppstd`; profiles define the required target-platform settings.
- For cross compilation, explicitly maintain native build and target host profiles, and correct target OS/architecture, ABI, SDK, triplets and extra flags after generation. `conan profile detect` primarily detects the running machine; its default settings are not target-platform settings. The default name-based matching cannot distinguish targets.
- With `compiler` empty or unset, Conan's default profile behavior is preserved. Automatic selection/generation supports GCC and Clang drivers (`gcc`/`g++`, `clang`/`clang++`, including versioned and cross-prefixed names); for MSVC and other compilers, explicitly maintain and select build/host profiles.

### Command Reference

Python examples:

```bash
# -t|--type     Toggle or set build type
python cb.py -t
python cb.py -t Debug
python cb.py -t Release

# --conan       Build Conan dependencies
python cb.py --conan
python cb.py --conan Debug

# -g|--generate [Debug|Release] CMake generate; build type is case-insensitive
python cb.py -g
python cb.py -g Debug
python cb.py -g release

# Pass custom definitions to CMake during generate
python cb.py -g -DMY_OPTION=ON -DMY_VALUE=example
python cb.py -g -D MY_OPTION=ON

# -b|--build    Compile
python cb.py -b
python cb.py -b --target all
python cb.py -b Debug --target all

# -r|--run      Run the built executable
python cb.py -r
python cb.py -r Debug
python cb.py -r --target client  # CMake target name, even if OUTPUT_NAME is server

# -c|--clean    Clean build directory
python cb.py -c

# -h|--help     Show help
python cb.py -h

# -V|--version  Show version without reading a project cb.conf
python cb.py --version

# --list-execs  List executable target names and paths (requires cb.conf)
python cb.py --list-execs
```

Use at most one action per invocation (`--conan-profile`, `--conan`, `-g`, `-b`, `-r`, `-c`, or `--list-execs`). Repeating an action also raises an error. You can combine `-t` with a single action.

Use `-b` without a target to let CMake select the default for the generator. Explicit targets are passed through unchanged, including `all` for Ninja and `ALL_BUILD` for Visual Studio.

Both `-b --target client` and `-r --target client` use the exact CMake target name. Without a name, `-r` selects the first executable in the default build, in generated rule order. `--list-execs` also lists optional targets you can build and run by name. The `-b` summary lists existing executables in the default build. Specify a target to show only its output.

`cb.sh` prefers the CMake File API starting with CMake 3.19 and `cb.py` starting with CMake 3.14. Run `-g` once after upgrading to generate replies for existing build directories. Visual Studio generators need these replies for executable discovery, running targets, and updating launch paths. No changes to `CMakeLists.txt` are needed. Bash requires neither Python nor jq.

Both scripts still support CMake 3.10. Older versions and missing or invalid replies fall back to Ninja or Makefiles rules. These rules also determine which executables participate in the default build and in what order.

Bash examples:

```bash
# -t|--type     Toggle or set build type
bash cb.sh -t
bash cb.sh -t Debug

# --conan       Build Conan dependencies
bash cb.sh --conan

# -g|--generate CMake generate
bash cb.sh -g
bash cb.sh -g Debug
bash cb.sh -g release
bash cb.sh -g -DMY_OPTION=ON -DMY_VALUE=example

# -b|--build    Compile
bash cb.sh -b --target all

# -r|--run      Run the built executable
bash cb.sh -r

# -c|--clean    Clean build directory
bash cb.sh -c

# -h|--help     Show help
bash cb.sh -h
bash cb.sh --version

# --list-execs  List executable target names and paths (requires cb.conf)
bash cb.sh --list-execs
```

`-D` definitions are configuration-time options. They must be used with `-g` / `--generate`; cbuild does not silently reconfigure when building or running.

## VSCode Configuration

The `.vscode` directory contains debug launch configurations, C/C++ and clangd settings, and snippets. Adjust them as needed.

For clangd in any editor, when the project root `.clangd` is missing, cbuild creates it with two-space indentation, `CompileFlags.CompilationDatabase` first, and annotated defaults for `Completion.AllScopes: false` and `Completion.HeaderInsertion: Never`. For existing files, cbuild only updates or adds `CompileFlags.CompilationDatabase` in ordinary single-document block-style YAML, preserving existing indentation, other settings and comments; newly added blocks or keys use two spaces when no indentation can be inferred. No custom markers are required. Conditional, multi-document or ambiguous configurations are left unchanged with a warning and must be maintained manually. It no longer updates `.vscode/settings.json`; remove the old active `--compile-commands-dir` argument manually.

You can run the commands listed in [Command Reference](#command-reference) in a terminal.

## Conan Usage

- Create `conanfile.py` or `conanfile.txt` in the project root.
- Enable Conan in the `[conan]` section of `cb.conf` (`enable = 1`).
- Set `[conan] build` / `host` profiles in `cb.conf`.
- Use `find_package()` and `target_link_libraries()` in `CMakeLists.txt`.
- Do not override `CMAKE_TOOLCHAIN_FILE` manually when using this workflow.

### conanfile.py example

```python
from conan import ConanFile
from conan.tools.files import copy
import os

class MyProjectConan(ConanFile):
    settings = "os", "compiler", "build_type", "arch"
    generators = "CMakeToolchain", "CMakeDeps"

    def requirements(self):
        self.requires("boost/1.84.0", options={"header_only": True})

    def layout(self):
        self.folders.build = ""
        self.folders.generators = os.path.join(self.folders.build, "generators")
        self.cpp.build.bindirs = ["bin"]
        self.cpp.build.libdirs = ["lib"]

    def generate(self):
        build_bin = os.path.join(self.build_folder, "bin")
        os.makedirs(build_bin, exist_ok=True)
        for dep in self.dependencies.values():
            for shared_lib in dep.cpp_info.bindirs:
                copy(self, "*.dll", shared_lib, build_bin)
                copy(self, "*.so", shared_lib, build_bin)
                copy(self, "*.dylib", shared_lib, build_bin)
```

## Combined Conan and vcpkg Usage

`CMAKE_TOOLCHAIN_FILE` accepts only one file. When `[vcpkg]` is enabled, cbuild generates `cbuild_toolchain.cmake` in the current build directory and passes it as the single entry point. The wrapper loads `[toolchain] custom_file` first, then vcpkg chainloads Conan's generated `conan_toolchain.cmake`.

The demo installs Boost and JsonCpp through Conan by default. When you enable vcpkg in the project-root `cb.conf`, Conan installs only Boost and vcpkg installs JsonCpp from `vcpkg.json`. Use a fresh build directory when switching modes to avoid stale dependency files. For a first build, run:

```bash
python cb.py --conan
python cb.py -g
python cb.py -b
```

The vcpkg path resolution order is `toolchain_file` > `root` > `VCPKG_ROOT`. If `triplet` is empty, vcpkg infers it from the active compiler. Set it explicitly for cross builds, static linkage, or custom runtimes.

When first enabling, disabling, or changing a toolchain for an existing build directory, run `cb.py -c` (or `cb.sh -c`) first to clear its CMake cache.

Do not edit the generated `cbuild_toolchain.cmake`. Put project-specific additions in `cbuild_custom.cmake`, for example:

```cmake
set(VCPKG_OVERLAY_TRIPLETS "${CMAKE_CURRENT_LIST_DIR}/triplets")
```
