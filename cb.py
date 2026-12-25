#!/usr/bin/env python3
# -*- coding: utf-8 -*-

import os
import sys
import platform
import subprocess
import shutil
import re
import glob
import configparser
import importlib.util
import json
import logging
import shlex
import tempfile

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))

# Version queries must work without a readable or even valid cb.conf.
if __name__ == "__main__":
    if not sys.argv[1:]:
        print("Use -h for help.")
        sys.exit(0)
    if "-V" in sys.argv[1:] or "--version" in sys.argv[1:]:
        version_file = os.path.join(SCRIPT_DIR, "CB_VERSION")
        try:
            with open(version_file, encoding="utf-8") as file:
                version = file.read().rstrip("\n")
        except FileNotFoundError:
            sys.exit(f"[ERROR] CB_VERSION file not found: {version_file}")
        except (OSError, UnicodeError) as error:
            sys.exit(f"Cannot read {version_file}: {error}")
        if not version:
            sys.exit(f"Empty version in {version_file}")
        print(f"cbuild {version}")
        sys.exit(0)

logging.basicConfig(
    level=logging.DEBUG,
    # format='%(asctime)s [%(levelname)s] [%(filename)s:%(lineno)d]: %(message)s'
    format='[%(levelname)s] [%(filename)s:%(lineno)d]: %(message)s'
)
log = logging.getLogger()

# -------------------- 配置文件 --------------------
CONFIG_FILE_CWD = os.path.join(os.getcwd(), "cb.conf")
CONFIG_FILE = CONFIG_FILE_CWD if os.path.isfile(CONFIG_FILE_CWD) else os.path.join(SCRIPT_DIR, "cb.conf")
CONFIG_DIR = os.path.dirname(os.path.abspath(CONFIG_FILE))

def resolve_config_path(value):
    """Resolve a configured path relative to the active cb.conf file."""
    path = os.path.expandvars(os.path.expanduser((value or "").strip()))
    if not path:
        return None
    if not os.path.isabs(path):
        path = os.path.join(CONFIG_DIR, path)
    return os.path.abspath(path)

# -------------------- 读取配置 --------------------
CONFIG = configparser.ConfigParser(inline_comment_prefixes=("#", ";"))
CONFIG.read(CONFIG_FILE, encoding="utf-8")
if not os.path.isfile(CONFIG_FILE) and not any(arg in ("-h", "--help") for arg in sys.argv[1:]):
    log.error(
        f"Config file not found: {CONFIG_FILE}. "
        "Create one with 'install.sh --config <project-dir>' or copy cb.conf into the project root."
    )
    sys.exit(1)

BUILD_TYPE = CONFIG.get("build", "build_type", fallback="Release")
VALID_BUILD_TYPES = ["Debug", "Release"]
SOURCE_DIR = resolve_config_path(CONFIG.get("build", "source_dir", fallback=".") or ".")
BUILD_DIR = None
BUILD_DIR_TYPE = None
GENERATOR = CONFIG.get("build", "generator", fallback="Ninja")
PARALLEL_JOBS_RAW = CONFIG.get("build", "parallel_jobs", fallback="auto")
if str(PARALLEL_JOBS_RAW).lower() == "auto":
    PARALLEL_JOBS = os.cpu_count() or 1
else:
    PARALLEL_JOBS = int(PARALLEL_JOBS_RAW)

# CMake 版本检测（用于兼容性判断）
def get_cmake_version():
    try:
        out = subprocess.run(["cmake", "--version"], stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=True).stdout.decode("utf-8")
        m = re.search(r'(\d+)\.(\d+)', out)
        if m:
            return (int(m.group(1)), int(m.group(2)))
    except Exception:
        pass
    return (0, 0)

CMAKE_VERSION = get_cmake_version()

# Generator 自动降级：若配置了 Ninja 但未安装，退化为 Unix Makefiles
if GENERATOR == "Ninja" and not shutil.which("ninja"):
    log.warning("Ninja not found, falling back to Unix Makefiles")
    GENERATOR = "Unix Makefiles"

OUTPUT_DIR = (CONFIG.get("build", "output_dir", fallback="") or "").strip() or None
OUTPUT_DIR_USE_SUBDIR = CONFIG.getboolean("build", "output_dir_use_subdir", fallback=True)
SUBDIR_USE_COMPILER = CONFIG.getboolean("build", "subdir_use_compiler", fallback=False)

if any(CONFIG.has_option("compiler", key) for key in ("c_compiler", "cpp_compiler")) and not any(
        arg in ("-h", "--help") for arg in sys.argv[1:]):
    log.error("Unsupported [compiler] options: c_compiler/cpp_compiler; configure compiler = gcc, clang, zig or a toolchain driver path")
    sys.exit(1)
CONFIG_COMPILER = (CONFIG.get("compiler", "compiler", fallback="") or "").strip()
TARGET_TRIPLE = (CONFIG.get("compiler", "target_triple", fallback="") or "").strip()
ZIG_DRIVER = re.compile(r"zig(?:-\d+(?:\.\d+)*)?(?:\.exe)?")
# Internal C/C++ paths are derived from the single toolchain entry.
CONFIG_C_COMPILER = ""
CONFIG_CXX_COMPILER = ""
CONAN_ENABLER = CONFIG.getboolean("conan", "enable", fallback=False)
CONAN_BUILD = CONFIG.get("conan", "build", fallback=None)
CONAN_HOST = CONFIG.get("conan", "host", fallback=None)
VCPKG_ENABLER = CONFIG.getboolean("vcpkg", "enable", fallback=False)
VCPKG_ROOT = (CONFIG.get("vcpkg", "root", fallback="") or "").strip()
VCPKG_TOOLCHAIN_FILE = (CONFIG.get("vcpkg", "toolchain_file", fallback="") or "").strip()
VCPKG_TRIPLET = (CONFIG.get("vcpkg", "triplet", fallback="") or "").strip()
CBUILD_CUSTOM_TOOLCHAIN_FILE = (CONFIG.get("toolchain", "custom_file", fallback="") or "").strip()

MSVC_ENABLE = False
MSVC_ENV_SCRIPT = None
HOST_ARCH = None

COMPILER_TYPE = None
COMPILER_EXEC_P = []
CMAKE_TOOLCHAIN_FILE = None
CMAKE_RUN_ENV = None
BUILD_TARGET = None
RUN_TARGET = None

# -------------------- 系统识别 --------------------
OS_TYPE = platform.system().lower()
if OS_TYPE == "windows":
    MSVC_ENABLE = CONFIG.getboolean("msvc", "enable", fallback=False)
    MSVC_ENV_SCRIPT = CONFIG.get("msvc", "msvc_env_script", fallback=None)
    HOST_ARCH = CONFIG.get("msvc", "host_arch", fallback="x64")
    C_COMPILER_EXEC, CXX_COMPILER_EXEC = "gcc.exe", "g++.exe"
elif OS_TYPE == "linux":
    C_COMPILER_EXEC, CXX_COMPILER_EXEC = "gcc", "g++"
elif OS_TYPE == "darwin":
    C_COMPILER_EXEC, CXX_COMPILER_EXEC = "clang", "clang++"
else:
    log.error(f"Unknown system: {OS_TYPE}")
    sys.exit(1)

# -------------------- 工具函数 --------------------
def resolve_compiler_and_bin_dir(compiler_value):
    value = (compiler_value or "").strip()
    if not value:
        return None, None

    value = os.path.expandvars(os.path.expanduser(value))
    has_path_sep = os.sep in value or (os.path.altsep and os.path.altsep in value)
    resolved = os.path.abspath(value) if os.path.isabs(value) or has_path_sep else shutil.which(value)
    if not resolved:
        return value, None

    # shutil.which may return an uppercase .EXE extension from PATHEXT.
    if OS_TYPE == "windows":
        if resolved.lower().endswith(".exe"):
            resolved = resolved[:-4] + ".exe"
        elif os.path.isfile(resolved + ".exe"):
            resolved += ".exe"
    return resolved, os.path.dirname(resolved) or None

def configure_compiler_pair():
    global CONFIG_C_COMPILER, CONFIG_CXX_COMPILER
    if not CONFIG_COMPILER or (MSVC_ENABLE and MSVC_ENV_SCRIPT):
        return
    resolved, directory = resolve_compiler_and_bin_dir(CONFIG_COMPILER)
    base = os.path.basename(resolved)
    if ZIG_DRIVER.fullmatch(base):
        CONFIG_C_COMPILER = CONFIG_CXX_COMPILER = resolved
        return
    match = re.fullmatch(r"(.*-)?(gcc|g\+\+|clang|clang\+\+)(-\d+(?:\.\d+)*)?(\.exe)?", base)
    if not match:
        raise RuntimeError(f"Unsupported [compiler] compiler: {CONFIG_COMPILER}; use a GCC, Clang or Zig driver")
    prefix, family, version, extension = match.groups()
    families = ("gcc", "g++") if family in ("gcc", "g++") else ("clang", "clang++")
    drivers = []
    for driver in families:
        name = (prefix or "") + driver + (version or "") + (extension or "")
        nearby = os.path.join(directory, name) if directory else name
        if driver == family:
            path = resolved
        elif os.path.isfile(nearby) and os.access(nearby, os.X_OK):
            path = nearby
        else:
            path = shutil.which(name) or nearby
        drivers.append(path)
    CONFIG_C_COMPILER, CONFIG_CXX_COMPILER = drivers


def cmake_path(path):
    """Return a CMake-safe absolute path using forward slashes."""
    return os.path.abspath(path).replace("\\", "/")

def prepare_cmake_compiler_env():
    global C_COMPILER_EXEC, CXX_COMPILER_EXEC, COMPILER_EXEC_P, CMAKE_RUN_ENV

    if MSVC_ENABLE and MSVC_ENV_SCRIPT:
        COMPILER_EXEC_P = []
        CMAKE_RUN_ENV = None
        return

    compiler_flags = []
    bin_dirs = []

    if CONFIG_C_COMPILER:
        resolved_c, c_bin_dir = resolve_compiler_and_bin_dir(CONFIG_C_COMPILER)
        if resolved_c:
            C_COMPILER_EXEC = resolved_c
            compiler_flags.append("-DCMAKE_C_COMPILER=" + resolved_c.replace(os.sep, "/"))
        if c_bin_dir:
            bin_dirs.append(c_bin_dir)

    if CONFIG_CXX_COMPILER:
        resolved_cxx, cxx_bin_dir = resolve_compiler_and_bin_dir(CONFIG_CXX_COMPILER)
        if resolved_cxx:
            CXX_COMPILER_EXEC = resolved_cxx
            compiler_flags.append("-DCMAKE_CXX_COMPILER=" + resolved_cxx.replace(os.sep, "/"))
        if cxx_bin_dir:
            bin_dirs.append(cxx_bin_dir)

    COMPILER_EXEC_P = compiler_flags
    if not bin_dirs:
        CMAKE_RUN_ENV = None
        return

    unique_dirs = list(dict.fromkeys(bin_dirs))

    # 只注入不在当前 PATH 中的目录，避免无意义的提示
    current_path_dirs = os.environ.get("PATH", "").split(os.pathsep)
    new_dirs = [d for d in unique_dirs if d not in current_path_dirs]
    if not new_dirs:
        CMAKE_RUN_ENV = None
        return

    env = os.environ.copy()
    old_path = env.get("PATH", "")
    env["PATH"] = os.pathsep.join(new_dirs + ([old_path] if old_path else []))
    CMAKE_RUN_ENV = env

    log.info(f"Temporary PATH injection for CMake subprocess: {os.pathsep.join(new_dirs)}")

def get_compiler_type(compiler):
    if MSVC_ENABLE and MSVC_ENV_SCRIPT:
        return "msvc"
    if compiler is None:
        return "unknown"
    base = os.path.basename(compiler).lower()
    if ZIG_DRIVER.fullmatch(base):
        return "zig"
    match = re.fullmatch(r"(?:.*-)?(gcc|g\+\+|clang|clang\+\+)(?:-\d+(?:\.\d+)*)?(?:\.exe)?", base)
    if match:
        return match.group(1)
    if base in ["cl", "cl.exe", "vcvarsall.bat"]:
        return "msvc"
    return "unknown"

def validate_target_triple():
    if not TARGET_TRIPLE:
        return
    if not CONFIG_COMPILER or COMPILER_TYPE not in ("clang++", "zig"):
        raise RuntimeError("[compiler] target_triple requires Clang or Zig with MSVC disabled")
    if not re.fullmatch(r"[a-zA-Z0-9_]+(?:-[a-zA-Z0-9_][a-zA-Z0-9_.+]*)+", TARGET_TRIPLE):
        raise RuntimeError(f"Invalid [compiler] target_triple: {TARGET_TRIPLE}")

def cmake_target_system(triple):
    # Match the OS component with or without a vendor, e.g. aarch64-unknown-linux-gnu.
    parts = triple.split("-")[1:]
    for pattern, system in (
        (r"android.*", "Android"), (r"linux(?:\..*)?", "Linux"),
        (r"windows(?:\..*)?|mingw32|win32", "Windows"), (r"darwin.*|macos.*", "Darwin"),
        (r"freebsd.*", "FreeBSD"), (r"freestanding|none|eabi.*", "Generic"),
    ):
        if any(re.fullmatch(pattern, part) for part in parts):
            return system
    if not CBUILD_CUSTOM_TOOLCHAIN_FILE:
        raise RuntimeError(f"Unknown target system for {triple}; set CMAKE_SYSTEM_NAME in [toolchain] custom_file")
    return None

if not any(arg in ("-h", "--help") for arg in sys.argv[1:]):
    try:
        configure_compiler_pair()
        prepare_cmake_compiler_env()
        COMPILER_TYPE = get_compiler_type(CXX_COMPILER_EXEC or C_COMPILER_EXEC)
        validate_target_triple()
    except RuntimeError as error:
        log.error(str(error))
        sys.exit(1)

def rm_rf(path):
    """跨平台删除文件或目录，等价 rm -rf"""
    import os
    import shutil

    if not os.path.exists(path):
        return  # 路径不存在，直接返回

    try:
        if os.path.isdir(path):
            shutil.rmtree(path)
        else:
            os.remove(path)
    except Exception as e:
        log.warning(f"Failed to remove {path}: {e}")

def _ninja_targets(filename, default_only):
    # CMake escapes punctuation in the linker rule ID. The section header
    # retains the actual target name, including dots and configuration suffixes.
    targets, groups = [], {}
    name = None
    token = re.compile(r"(?:\$[ $:]|[^ $]|\$(?![ $:]))+")
    header = "# Link build statements for EXECUTABLE target "
    with open(filename, encoding="utf-8", errors="replace") as lines:
        for line in lines:
            if line.startswith(header):
                name = line[len(header):].strip()
            if not line.startswith("build "):
                continue
            output, sep, rule = line[6:].strip().partition(": ")
            if not sep:
                continue
            if default_only:
                # Includes implicit and order-only dependencies (| and ||).
                inputs = [key for key in token.findall(rule)[1:] if key not in ("|", "||", "|@")]
                for key in token.findall(output):
                    if key != "|":
                        groups[key] = inputs
            if name and re.match(r"\w+_EXECUTABLE_LINKER", rule):
                primary = token.match(output)[0]
                path = re.sub(r"\$([ $:])", r"\1", primary)
                targets.append((name, path, primary))
                name = None
    return targets, groups


def _make_path(value):
    return value.strip().strip('"').replace("\\ ", " ").replace("\\#", "#").replace("$$", "$").replace("\\", "/")


def _make_targets(filename):
    # Makefile2 contains only active targets. The .dir/build dependency is
    # relative to the top-level build tree, including for add_subdirectory().
    targets, groups, seen = [], {}, set()
    with open(filename, encoding="utf-8", errors="replace") as lines:
        for line in lines:
            key, sep, dep = line.rstrip().partition(":")
            if not sep or not key.endswith("all"):
                continue
            key = _make_path(key)
            if key != "all" and not key.endswith("/all"):
                continue
            groups.setdefault(key, [])
            if dep.strip():
                groups[key].append(_make_path(dep))
            if not key.endswith(".dir/all") or key in seen:
                continue
            seen.add(key)
            directory = key[:-4]
            name = os.path.basename(directory)[:-4]
            build_file = os.path.join(BUILD_DIR, directory, "build.make")
            if not os.path.isfile(build_file):
                continue
            with open(build_file, encoding="utf-8", errors="replace") as rules:
                executable = False
                for rule in rules:
                    if re.search(r"Linking \w+ executable | -E vs_link_exe ", rule):
                        executable = True
                    if not re.search(r"\.dir[/\\]build:\s+", rule):
                        continue
                    # With CMAKE_RULE_MESSAGES=OFF, inspect the native link command.
                    link = os.path.join(BUILD_DIR, directory, "link.txt")
                    if not executable and os.path.isfile(link):
                        with open(link, encoding="utf-8", errors="replace") as f:
                            command = f.read()
                        executable = " -o " in command and not re.search(
                            r"(?:^|\s)-(?:shared|dynamiclib|bundle)(?:\s|$)", command)
                    if executable:
                        targets.append((name, _make_path(rule.split("build:", 1)[1]), key))
                    break
    return targets, groups


def _file_api_targets(default_only, target_name=None):
    reply = os.path.join(BUILD_DIR, ".cmake", "api", "v1", "reply")

    def read(filename):
        if not filename.endswith(".json") or os.path.basename(filename) != filename:
            raise ValueError("Invalid File API filename")
        with open(os.path.join(reply, filename), encoding="utf-8") as f:
            return json.load(f)

    index = read(max(f for f in os.listdir(reply) if f.startswith("index-") and f.endswith(".json")))
    model = read(index["reply"]["codemodel-v2"]["jsonFile"])
    configs = model["configurations"]
    config = next(c for c in configs if c["name"] == BUILD_TYPE or (len(configs) == 1 and not c["name"]))
    paths, dependencies = {}, {}
    root = None
    for ref in config["targets"]:
        if target_name and ref["name"] != target_name:
            continue
        target = read(ref["jsonFile"])
        name = target["name"]
        if target_name and name != target_name:
            raise ValueError("Mismatched File API target")
        if name == "ALL_BUILD" and target["type"] == "UTILITY":
            root = target["id"]
        if default_only:
            dependencies[target["id"]] = [dep["id"] for dep in target.get("dependencies", [])]
        if target["type"] == "EXECUTABLE":
            path = target["artifacts"][0]["path"]
            if not isinstance(path, str) or not path:
                raise ValueError("Invalid executable artifact")
            paths[name] = (path, target["id"])
        if target_name:
            break

    if default_only and root:
        included = _reachable(dependencies, root)
        return [(name, path) for name, (path, key) in paths.items() if key in included]
    if default_only and (os.path.isfile(os.path.join(BUILD_DIR, "build.ninja")) or
                         os.path.isfile(os.path.join(BUILD_DIR, "CMakeFiles", "Makefile2"))):
        # The codemodel omits the native all target. Preserve its order and membership.
        names = dict.fromkeys(name for name, _ in _rule_targets(True))
        return [(name, paths[name][0]) for name in names if name in paths]
    return [(name, path) for name, (path, _) in paths.items()]


def _reachable(groups, root):
    included, pending = set(), [root]
    while pending:
        key = pending.pop()
        if key not in included:
            included.add(key)
            pending.extend(groups.get(key, []))
    return included


def _rule_targets(default_only):
    ninja = os.path.join(BUILD_DIR, "build.ninja")
    multi = os.path.join(BUILD_DIR, "CMakeFiles", f"impl-{BUILD_TYPE}.ninja")
    make = os.path.join(BUILD_DIR, "CMakeFiles", "Makefile2")
    try:
        if os.path.isfile(ninja):
            targets, groups = _ninja_targets(multi if os.path.isfile(multi) else ninja, default_only)
            common = os.path.join(BUILD_DIR, "CMakeFiles", "common.ninja")
            if default_only and os.path.isfile(multi) and os.path.isfile(common):
                groups.update(_ninja_targets(common, True)[1])
        elif os.path.isfile(make):
            targets, groups = _make_targets(make)
        else:
            if os.path.isfile(os.path.join(BUILD_DIR, "CMakeCache.txt")):
                log.warning("No usable File API reply or Ninja/Makefiles rules. Run -g again.")
            else:
                log.warning("Build directory is not configured. Run -g first.")
            return []
    except OSError as error:
        log.warning(f"Cannot read build rules: {error}")
        return []

    root = "all" if "all" in groups else "all$:" + BUILD_TYPE
    included = _reachable(groups, root) if default_only else set()
    return [(name, path) for name, path, key in targets if not default_only or key in included]


def exec_targets(target_name=None, default_only=False):
    targets = None
    if CMAKE_VERSION >= (3, 14):
        try:
            targets = _file_api_targets(default_only, None if default_only else target_name)
        except (OSError, ValueError, KeyError, IndexError, TypeError, AttributeError, StopIteration):
            pass  # Old build tree, incomplete reply or unsupported configuration.
    if targets is None:
        targets = _rule_targets(default_only)

    results = []
    for name, path in targets:
        if target_name and name != target_name:
            continue
        if not os.path.isabs(path) and not re.match(r"^[A-Za-z]:[\\/]", path):
            path = os.path.join(BUILD_DIR, path)
        results.append((name, os.path.normpath(path).replace("\\", "/")))
    return results


def get_exec_path(target_name=None):
    targets = exec_targets(target_name, default_only=not target_name)
    return targets[0][1] if targets else None


def list_execs():
    targets = exec_targets()
    if not targets:
        log.warning("No executable targets found")
        return False
    log.info("Available executable targets:")
    for name, path in targets:
        log.info(f"  - {name} -> {path}")
    return True


def run_cmd(cmd, **kwargs):
    """Run a command; on failure print the command as a readable string instead of Python list format."""
    try:
        return subprocess.run(cmd, check=True, **kwargs)
    except subprocess.CalledProcessError as e:
        if isinstance(cmd, list):
            cmd_str = " ".join(shlex.quote(c) if " " in c else c for c in cmd)
        else:
            cmd_str = str(cmd)
        log.error(f"command failed (exit {e.returncode}):{cmd_str}")
        sys.exit(e.returncode)


def save_config():
    """Write build_type in place so comments and formatting survive."""
    lines = []
    if os.path.isfile(CONFIG_FILE):
        with open(CONFIG_FILE, encoding="utf-8") as f:
            lines = f.read().split("\n")
    section = None
    written = False
    result = []
    for line in lines:
        header = re.match(r"\s*\[(.*)\]\s*$", line)
        if header:
            if section == "build" and not written:
                result.append(f"build_type = {BUILD_TYPE}")
                written = True
            section = header.group(1).strip().lower()
            result.append(line)
            continue
        if section == "build" and not written and re.match(r"\s*build_type\s*=", line, re.IGNORECASE):
            result.append(f"build_type = {BUILD_TYPE}")
            written = True
            continue
        result.append(line)
    if not written:
        if section != "build":
            if result and result[-1].strip():
                result.append("")
            result.append("[build]")
        elif result and not result[-1].strip():
            result.pop()
        result.append(f"build_type = {BUILD_TYPE}")
        result.append("")
    with open(CONFIG_FILE, "w", encoding="utf-8", newline="\n") as f:
        f.write("\n".join(result))

def update_vscode_launch(exe_path=None):
    """更新 .vscode/launch.json 中的 program 路径，保留注释"""
    launch_json_path = os.path.join(SOURCE_DIR, ".vscode", "launch.json")
    if not os.path.isfile(launch_json_path):
        return  # 没有 launch.json 就跳过

    try:
        with open(launch_json_path, "r", encoding="utf-8") as f:
            content = f.read()

        prepare_build_dir(create=False)
        if exe_path is None:
            exe_path = get_exec_path()
        if exe_path is None:
            log.warning("Cannot find executable path, skipping launch.json update")
            return
        if os.path.abspath(exe_path).startswith(os.path.abspath(SOURCE_DIR) + os.sep):
            rel_path = os.path.relpath(exe_path, SOURCE_DIR).replace(os.sep, '/')
            program_path = f"${{workspaceFolder}}/{rel_path}"
        else:
            program_path = exe_path
        if OS_TYPE == "windows" and program_path.lower().endswith(".exe"):
            program_path = program_path[:-4]

        # 用正则匹配 "program": "xxx"
        # 保留前后的引号和 key，只替换路径
        new_content, n = re.subn(
            r'("program"\s*:\s*")[^"]*(")',
            lambda match: match[1] + program_path + match[2],
            content
        )

        if n > 0:
            # 先备份原文件
            # bak_file = launch_json_path + ".bak"
            # with open(bak_file, "w", encoding="utf-8") as f:
            #     f.write(content)

            # 写回修改后的内容
            with open(launch_json_path, "w", encoding="utf-8", newline="\n") as f:
                f.write(new_content)

            log.info(f"Updated .vscode/launch.json program -> {program_path}")
        else:
            log.warning("No program field found in launch.json")
    except Exception as e:
        log.warning(f"Failed to update launch.json: {e}")

def has_vscode_launch():
    launch_json_path = os.path.join(SOURCE_DIR, ".vscode", "launch.json")
    return os.path.isfile(launch_json_path)

def is_option_token(tok: str) -> bool:
    return tok.startswith("-")

# -------------------- 命令行参数 --------------------
SHOULD_CONAN_BUILD = False
SHOULD_CONAN_PROFILE = False
CONAN_PROFILE_ARGS = []
SHOULD_CONFIGURE = False
SHOULD_BUILD = False
SHOULD_RUN = False
SHOULD_CLEAN = False
EXIT_AFTER_TYPE_CHANGE = False  # 仅切换类型时立即退出
CMAKE_DEFINE_ARGS = []

def parse_args():
    global BUILD_TYPE, SHOULD_CONAN_BUILD, SHOULD_CONAN_PROFILE, SHOULD_CONFIGURE, SHOULD_BUILD, SHOULD_RUN, SHOULD_CLEAN, BUILD_TARGET, EXIT_AFTER_TYPE_CHANGE, CMAKE_DEFINE_ARGS, RUN_TARGET, SHOULD_LIST_EXECS
    args = sys.argv[1:]
    i = 0
    BUILD_TARGET = None
    CMAKE_DEFINE_ARGS = []
    RUN_TARGET = None
    SHOULD_LIST_EXECS = False

    type_changed = False
    # Check before -t can write configuration or editor files.
    actions = [arg for arg in args if arg in (
        "--conan-profile", "--conan-profle", "--conan", "-g", "--generate",
        "-b", "--build", "-r", "--run", "-c", "--clean", "--list-execs",
    )]
    if len(actions) > 1:
        log.error(f"Only one action is allowed: {actions[0]} and {actions[1]}")
        sys.exit(1)

    while i < len(args):
        arg = args[i]
        if arg in ("-h", "--help"):
            print("Usage: cb.py [options]")
            print("Options:")
            print("  -h, --help                     显示帮助 / Show this help")
            print("  -t | --type [Debug|Release]    切换编译类型 (Debug/Release)，保存到 cb.conf")
            print("                                 / Toggle or set build type, saves to cb.conf")
            print("  --conan-profile | --conan-profle  按配置的编译器生成/覆盖 profile / Generate the compiler's profile")
            print("  --conan [<type>]               使用 Conan 构建依赖库 / Build Conan dependencies")
            print("  -g | --generate [<type>]       运行 CMake 配置 / Run CMake configure only")
            print("  -D<name>=<value>               传递 CMake 定义（仅与 -g/--generate 一起使用）")
            print("  -D <name>=<value>              Pass a CMake definition (only with -g/--generate)")
            print("  -b | --build [<type>] [--target <target>]  构建项目 / Build the project")
            print("  -r | --run [<type>] [--target <target>]    按 CMake 目标运行 / Run executable target")
            print("  -c | --clean [<type>]          清理构建目录 / Clean build directory")
            print("  --list-execs                   列出可执行目标及路径 / List executable targets and paths")
            print("  -V | --version                 显示版本 / Show version")
            sys.exit(0)

        elif arg in ("-t", "--type"):
            next_is_value = (i + 1 < len(args)) and (not is_option_token(args[i + 1]))
            if next_is_value:
                new_type = args[i + 1].capitalize()
                i += 1
                if new_type not in VALID_BUILD_TYPES:
                    log.error(f"Invalid build type: {new_type}, valid types are: {VALID_BUILD_TYPES}")
                    sys.exit(1)
                if new_type != BUILD_TYPE:
                    BUILD_TYPE = new_type
                    save_config()
                    if has_vscode_launch():
                        update_vscode_launch()
                    update_cpp_properties()
                    update_clangd_config()
                    log.info(f"The build type has been switched to: {BUILD_TYPE}")
                    type_changed = True
                else:
                    log.info(f"The build type is already: {BUILD_TYPE}")
            else:
                BUILD_TYPE = "Debug" if BUILD_TYPE == "Release" else "Release"
                save_config()
                if has_vscode_launch():
                    update_vscode_launch()
                update_cpp_properties()
                update_clangd_config()
                log.info(f"The build type has been switched to: {BUILD_TYPE}")
                type_changed = True

        elif arg in ("--conan-profle", "--conan-profile"):
            SHOULD_CONAN_PROFILE = True

        elif arg == "--conan":
            SHOULD_CONAN_BUILD = True
            if i + 1 < len(args) and not is_option_token(args[i + 1]) and args[i + 1].capitalize() in VALID_BUILD_TYPES:
                BUILD_TYPE = args[i + 1].capitalize()
                i += 1

        elif arg in ("-g", "--generate"):
            SHOULD_CONFIGURE = True
            if i + 1 < len(args) and not is_option_token(args[i + 1]) and args[i + 1].capitalize() in VALID_BUILD_TYPES:
                BUILD_TYPE = args[i + 1].capitalize()
                i += 1

        elif arg == "-D":
            if i + 1 >= len(args) or not args[i + 1]:
                log.error("-D requires a definition, for example: -DMY_OPTION=ON")
                sys.exit(1)
            CMAKE_DEFINE_ARGS.append(f"-D{args[i + 1]}")
            i += 1

        elif arg.startswith("-D") and len(arg) > 2:
            CMAKE_DEFINE_ARGS.append(arg)

        elif arg in ("-b", "--build", "-r", "--run"):
            building = arg in ("-b", "--build")
            if building:
                SHOULD_BUILD = True
            else:
                SHOULD_RUN = True
            if i + 1 < len(args) and args[i + 1].capitalize() in VALID_BUILD_TYPES:
                BUILD_TYPE = args[i + 1].capitalize()
                i += 1
            if i + 1 < len(args) and args[i + 1] == "--target":
                if i + 2 >= len(args) or not args[i + 2].strip() or is_option_token(args[i + 2]):
                    log.error("--target requires a CMake target name")
                    sys.exit(1)
                if building:
                    BUILD_TARGET = args[i + 2]
                else:
                    RUN_TARGET = args[i + 2]
                i += 2
            if i + 1 < len(args) and not is_option_token(args[i + 1]):
                log.error(f"{arg}: use --target <name> to specify a target")
                sys.exit(1)

        elif arg in ("-c", "--clean"):
            SHOULD_CLEAN = True
            if i + 1 < len(args) and not is_option_token(args[i + 1]) and args[i + 1].capitalize() in VALID_BUILD_TYPES:
                BUILD_TYPE = args[i + 1].capitalize()
                i += 1

        elif arg == "--list-execs":
            SHOULD_LIST_EXECS = True

        else:
            log.error(f"Unknown option: {arg}")
            sys.exit(1)

        i += 1

    if CMAKE_DEFINE_ARGS and not SHOULD_CONFIGURE:
        log.error("CMake definitions (-D...) are only valid together with -g or --generate")
        sys.exit(1)

    EXIT_AFTER_TYPE_CHANGE = (type_changed and not actions)

# -------------------- 构建目录 --------------------
def detect_compiler_version(compiler_type, c_compiler_exec, cxx_compiler_exec,
                            msvc_env_script=None, host_arch="x64"):
    if compiler_type == "msvc":
        return f"MSVC-{host_arch}"
    if compiler_type not in ("gcc", "g++", "clang", "clang++", "zig"):
        return ""

    compiler_exec = c_compiler_exec if compiler_type in ("gcc", "clang") else cxx_compiler_exec
    try:
        option = "version" if compiler_type == "zig" else "--version"
        result = subprocess.run([compiler_exec, option], env=CMAKE_RUN_ENV,
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE, universal_newlines=True, check=True)
        if not result.stdout.strip():
            log.warning(f"Cannot query compiler: {compiler_exec}")
            return ""
        first_line = result.stdout.splitlines()[0]
        match = re.search(r"\d+(?:\.\d+){1,2}", first_line)
        ver = match.group(0) if match else "unknown"
        if compiler_type in ("gcc", "g++"):
            # Prefer GCC's machine-readable version over distribution banners.
            try:
                result = subprocess.run([compiler_exec, "-dumpfullversion", "-dumpversion"], env=CMAKE_RUN_ENV,
                                        stdout=subprocess.PIPE, stderr=subprocess.PIPE, universal_newlines=True, check=True)
                dumped_version = result.stdout.strip()
                if re.fullmatch(r"\d+(?:\.\d+)*", dumped_version):
                    ver = dumped_version
            except (OSError, subprocess.CalledProcessError):
                pass
            family = "MinGW" if "mingw" in first_line.lower() else "GCC"
            return f"{family}-{ver}"
        return f"Zig-{ver}" if compiler_type == "zig" else f"Clang-{ver}"
    except (OSError, subprocess.CalledProcessError):
        log.warning(f"Cannot query compiler: {compiler_exec}")
        return ""

def prepare_build_dir(create=True):
    global BUILD_DIR, BUILD_DIR_TYPE
    if BUILD_DIR is None or BUILD_DIR_TYPE != BUILD_TYPE:
        suffix = f"{TARGET_TRIPLE}-{BUILD_TYPE}" if TARGET_TRIPLE else BUILD_TYPE
        if OUTPUT_DIR_USE_SUBDIR and SUBDIR_USE_COMPILER:
            compiler_id = detect_compiler_version(
                COMPILER_TYPE,
                C_COMPILER_EXEC,
                CXX_COMPILER_EXEC,
                MSVC_ENV_SCRIPT,
                HOST_ARCH or "x64"
            )
            if compiler_id:
                suffix = f"{compiler_id}-{suffix}"

        if OUTPUT_DIR:
            if os.path.isabs(OUTPUT_DIR):
                base_dir = OUTPUT_DIR
            else:
                base_dir = os.path.join(SOURCE_DIR, OUTPUT_DIR)
        else:
            base_dir = os.path.join(SOURCE_DIR, "build")

        if OUTPUT_DIR_USE_SUBDIR:
            BUILD_DIR = os.path.normpath(os.path.join(base_dir, suffix)).replace("\\", "/")
        else:
            BUILD_DIR = os.path.normpath(base_dir).replace("\\", "/")
        BUILD_DIR_TYPE = BUILD_TYPE

    if create:
        os.makedirs(BUILD_DIR, exist_ok=True)

def copy_compile_commands():
    src = os.path.join(BUILD_DIR, "compile_commands.json").replace("\\", "/")
    dst = os.path.join(SOURCE_DIR, "build", "compile_commands.json").replace("\\", "/")
    if os.path.isfile(src):
        os.makedirs(os.path.dirname(dst), exist_ok=True)
        shutil.copy2(src, dst)
        log.info(f"Copy compile_commands.json to {dst}")

def update_cpp_properties():
    """更新 .vscode/c_cpp_properties.json 中的 compileCommands 路径"""
    cpp_json_path = os.path.join(SOURCE_DIR, ".vscode", "c_cpp_properties.json")
    if not os.path.isfile(cpp_json_path):
        return

    try:
        with open(cpp_json_path, "r", encoding="utf-8") as f:
            content = f.read()

        prepare_build_dir(create=False)
        rel_path = os.path.relpath(BUILD_DIR, SOURCE_DIR).replace(os.sep, '/')
        if rel_path.startswith('..'):
            compile_commands_path = f"{BUILD_DIR}/compile_commands.json"
        else:
            compile_commands_path = f"${{workspaceFolder}}/{rel_path}/compile_commands.json"

        new_content, n = re.subn(
            r'("compileCommands"\s*:\s*")[^"]*(")',
            rf'\1{compile_commands_path}\2',
            content
        )

        if n > 0:
            # bak_file = cpp_json_path + ".bak"
            # with open(bak_file, "w", encoding="utf-8") as f:
            #     f.write(content)
            with open(cpp_json_path, "w", encoding="utf-8") as f:
                f.write(new_content)
            log.info(f"Updated .vscode/c_cpp_properties.json compileCommands -> {compile_commands_path}")
        else:
            log.warning("No compileCommands field found in c_cpp_properties.json")
    except Exception as e:
        log.warning(f"Failed to update c_cpp_properties.json: {e}")

def update_clangd_text(content, database_dir):
    """Update the direct database key in a plain, single-document configuration."""
    if "\n" in database_dir or "\r" in database_dir:
        raise ValueError("compilation database path contains a newline")
    value = "'" + database_dir.replace("'", "''") + "'"
    block = "CompileFlags:\n  CompilationDatabase: " + value + "\n"
    if content is None:
        return (block + "\nCompletion:\n"
                "  # 可选值：true（包含不可见作用域的补全）、false（仅当前可见作用域）。\n"
                "  AllScopes: false\n"
                "  # 可选值：IWYU（补全时按需插入头文件）、Never（不自动插入）。\n"
                "  HeaderInsertion: Never\n").encode("utf-8")
    text = content.decode("utf-8")
    if "\r" in text or "\x00" in text:
        raise ValueError("expected LF-delimited text")
    lines = text.splitlines(keepends=True)
    start = None
    end = len(lines)
    insertion = 0
    seen = False
    indent = None
    for i, line in enumerate(lines):
        raw = line.rstrip("\n")
        if re.match(r" *\t", raw):
            raise ValueError("tab indentation is not supported")
        if not raw.strip() or raw.lstrip(" ").startswith("#"):
            continue
        if raw.startswith(" "):
            seen = True
            if start is not None and end == len(lines):
                width = len(raw) - len(raw.lstrip(" "))
                indent = width if indent is None else min(indent, width)
            continue
        if re.fullmatch(r"--- *(?:#.*)?", raw):
            if seen:
                raise ValueError("multiple YAML documents are not supported")
            seen = True
            insertion = i + 1
            continue
        seen = True
        key = re.match(r"([A-Za-z_][A-Za-z_0-9.-]*) *:(?= |$)(.*)$", raw)
        if not key:
            raise ValueError("expected plain top-level YAML keys")
        if key[1] == "If":
            raise ValueError("conditional YAML configuration is not supported")
        if start is not None and end == len(lines):
            end = i
        if key[1] == "CompileFlags":
            if start is not None:
                raise ValueError("duplicate CompileFlags blocks")
            if key[2].strip() and not key[2].lstrip().startswith("#"):
                raise ValueError("CompileFlags must be a block mapping")
            start = i
    if start is None:
        if insertion and not lines[insertion - 1].endswith("\n"):
            lines[insertion - 1] += "\n"
        lines[insertion:insertion] = [block + ("\n" if insertion < len(lines) else "")]
    else:
        indent = indent or 2
        target = None
        after_target = False
        for i in range(start + 1, end):
            raw = lines[i].rstrip("\n")
            if not raw.strip() or raw.lstrip(" ").startswith("#"):
                continue
            width = len(raw) - len(raw.lstrip(" "))
            if after_target:
                if width > indent:
                    raise ValueError("multiline CompilationDatabase is not supported")
                after_target = False
            if width != indent:
                continue
            if not re.match(r" +[A-Za-z_][A-Za-z_0-9.-]* *:(?= |$)", raw):
                raise ValueError("CompileFlags must contain plain mapping keys")
            match = re.match(r"( +CompilationDatabase *:(?= |$) *)(.*)$", raw)
            if match:
                if target is not None:
                    raise ValueError("duplicate CompilationDatabase keys")
                target = (i, match)
                after_target = True
        if target is None:
            if not lines[start].endswith("\n"):
                lines[start] += "\n"
            lines.insert(start + 1, " " * indent + "CompilationDatabase: " + value + "\n")
        else:
            i, match = target
            scalar = match[2]
            if scalar.startswith(("'", '"')):
                quoted = re.match(r"'(?:[^']|'')*'|\"(?:[^\"\\]|\\.)*\"", scalar)
                if not quoted or not re.fullmatch(r" *(?:#.*)?", scalar[quoted.end():]):
                    raise ValueError("unsupported CompilationDatabase scalar")
                suffix = scalar[quoted.end():]
            elif scalar.startswith("#"):
                suffix = " " + scalar
            else:
                if scalar.startswith(tuple("[{&*!|>")):
                    raise ValueError("CompilationDatabase must be a single-line scalar")
                suffix = re.fullmatch(r".*?( +#.*| *)", scalar)[1]
            prefix = match[1] if match[1].endswith(" ") else match[1] + " "
            lines[i] = prefix + value + suffix + ("\n" if lines[i].endswith("\n") else "")
    return "".join(lines).encode("utf-8")


def update_clangd_config():
    """Safely update the compilation database directory in .clangd."""
    path = os.path.join(SOURCE_DIR, ".clangd")
    temp_path = None
    try:
        prepare_build_dir(create=False)
        source = os.path.abspath(SOURCE_DIR)
        build = os.path.abspath(BUILD_DIR)
        try:
            relative = os.path.relpath(build, source)
        except ValueError:  # Different Windows drives.
            relative = None
        directory = (relative if relative is not None and relative != os.pardir
                     and not relative.startswith(os.pardir + os.sep) else build)
        directory = directory.replace("\\", "/")
        if os.path.islink(path):
            raise ValueError(".clangd is a symbolic link")
        if os.path.exists(path) and not os.path.isfile(path):
            raise ValueError(".clangd is not a regular file")
        try:
            with open(path, "rb") as f:
                content = f.read()
        except FileNotFoundError:
            content = None
        updated = update_clangd_text(content, directory)
        if updated == content:
            return
        fd, temp_path = tempfile.mkstemp(prefix=".clangd.", dir=SOURCE_DIR)
        with os.fdopen(fd, "wb") as f:
            f.write(updated)
        if os.path.exists(path):
            os.chmod(temp_path, os.stat(path).st_mode & 0o7777)
        os.replace(temp_path, path)
        temp_path = None
        log.info(f"Updated .clangd CompilationDatabase -> {directory}")
    except (OSError, ValueError, UnicodeError) as e:
        log.warning(f"Failed to update .clangd: {e}")
    finally:
        if temp_path is not None:
            try:
                os.unlink(temp_path)
            except OSError:
                pass

def read_conanfile_txt_options(conanfile_txt_path):
    import configparser
    config = configparser.ConfigParser(interpolation=None, allow_no_value=True, delimiters=("=",))
    config.optionxform = str
    config.read(conanfile_txt_path)
    cli_args = []
    if config.has_section("options"):
        for key, value in config.items("options"):
            # subprocess.run(list) 需要把 flag 与 value 分开传递
            cli_args += ["-o", f"{key}={value}"]
    return cli_args

def can_import_conan_module():
    try:
        import conan  # noqa: F401
        return True
    except ModuleNotFoundError:
        return False

def read_python_from_shebang(script_path):
    """从 conan 启动脚本 shebang 中解析真实 Python 解释器"""
    try:
        with open(script_path, "rb") as f:
            first_line = f.readline(512).decode("utf-8", errors="ignore").strip()
    except OSError:
        return None

    if not first_line.startswith("#!"):
        return None

    parts = shlex.split(first_line[2:])
    if not parts:
        return None

    if os.path.basename(parts[0]) == "env":
        for part in parts[1:]:
            if part.startswith("-"):
                continue
            return shutil.which(part) or part

    return parts[0]

def query_conan_module_paths(python_exec):
    """让 conan 命令所属 Python 返回可导入 Conan 的路径"""
    if not python_exec:
        return []

    code = r'''
import json
import os
import sysconfig

import conan

paths = []
for key in ("purelib", "platlib"):
    path = sysconfig.get_paths().get(key)
    if path:
        paths.append(path)

module_dir = os.path.abspath(os.path.dirname(conan.__file__))
paths.append(os.path.dirname(module_dir))

print(json.dumps(list(dict.fromkeys(paths))))
'''
    try:
        result = subprocess.run(
            [python_exec, "-c", code],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            universal_newlines=True,
            check=True
        )
        return json.loads(result.stdout)
    except Exception as e:
        log.debug(f"Failed to query Conan Python paths from {python_exec}: {e}")
        return []

def enable_conan_from_cli_python():
    conan_cmd = shutil.which("conan")
    if conan_cmd is None:
        return False

    entry_scripts = [conan_cmd]
    cmd_root, cmd_ext = os.path.splitext(conan_cmd)
    if cmd_ext.lower() == ".exe":
        entry_scripts.append(cmd_root + "-script.py")

    for entry_script in entry_scripts:
        python_exec = read_python_from_shebang(entry_script)
        for path in query_conan_module_paths(python_exec):
            if os.path.isdir(path) and path not in sys.path:
                sys.path.insert(0, path)
            # log.info(f"Conan module path: {path}")
        if can_import_conan_module():
            return True

    return False

def prepare_conan_python_env(conanfile_path):
    """确保当前 Python 可以导入 conanfile.py 依赖的 Conan 模块"""
    if not os.path.isfile(conanfile_path):
        return False

    if can_import_conan_module():
        return True

    if enable_conan_from_cli_python():
        return True

    log.debug("The Conan module is not installed in current Python. Skip conanfile.py layout inspection.")
    return False

def get_generators_folder(conanfile_path):
    if not os.path.isfile(conanfile_path):
        return None

    try:
        from conan import ConanFile
    except ModuleNotFoundError:
        log.debug("The Conan module is not installed. Skip.")
        return None
    
    spec = importlib.util.spec_from_file_location("conanfile_module", conanfile_path)
    conanfile_module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(conanfile_module)

    # 找到继承自 ConanFile 的类
    for attr in dir(conanfile_module):
        cls = getattr(conanfile_module, attr)
        if isinstance(cls, type) and issubclass(cls, ConanFile) and cls is not ConanFile:
            instance = cls()
            # 调用 layout 方法确保 folders.generators 被正确设置
            if hasattr(instance, "layout"):
                instance.layout()
            return instance.folders.generators
    return None

# -------------------- Conan 处理 --------------------
def conan_output(*args):
    return subprocess.check_output(["conan"] + list(args), universal_newlines=True).strip()


def compiler_profile_buildenv():
    """Resolve tools from the configured drivers and matching executable prefixes, without arch guesses."""
    env = CMAKE_RUN_ENV or os.environ
    directory = os.path.dirname(C_COMPILER_EXEC)
    prefix = re.sub(r"(?:gcc|g\+\+|clang|clang\+\+)(?:-\d+(?:\.\d+)*)?(?:\.exe)?$", "", os.path.basename(C_COMPILER_EXEC))
    result = {"CC": C_COMPILER_EXEC, "CXX": CXX_COMPILER_EXEC}
    # Leave LD to the build system (some projects expect the compiler driver, not ld).
    # for tool in ("ar", "as", "ld", "nm", "ranlib", "strip", "objcopy", "objdump"):
    for tool in ("ar", "as", "nm", "ranlib", "strip", "objcopy", "objdump"):
        try:
            query = subprocess.check_output([C_COMPILER_EXEC, f"-print-prog-name={tool}"],
                                            env=CMAKE_RUN_ENV, universal_newlines=True,
                                            stderr=subprocess.DEVNULL).strip()
        except (OSError, subprocess.CalledProcessError):
            query = ""
        candidates = []
        if query and (query != tool or not prefix):
            candidates.append(query)
        candidates.append(prefix + tool if prefix else tool)
        found = None
        for candidate in candidates:
            nearby = candidate if os.path.isabs(candidate) else os.path.join(directory, candidate)
            if os.path.isfile(nearby) and os.access(nearby, os.X_OK):
                found = os.path.abspath(nearby)
                break
            if not os.path.dirname(candidate):
                found = shutil.which(candidate, path=env.get("PATH"))
                if found:
                    break
        if found:
            result[tool.upper()] = found
        else:
            log.warning(f"Toolchain tool not found, omitted from profile: {tool.upper()}")
    try:
        sysroot = subprocess.check_output([C_COMPILER_EXEC, "-print-sysroot"], env=CMAKE_RUN_ENV,
                                          universal_newlines=True, stderr=subprocess.DEVNULL).strip()
    except (OSError, subprocess.CalledProcessError):
        sysroot = ""
    if sysroot:
        sysroot = os.path.abspath(sysroot if os.path.isabs(sysroot) else os.path.join(directory, sysroot))
        if not os.path.isdir(sysroot):
            raise RuntimeError(f"Compiler sysroot directory not found: {sysroot}")
        result["SYSROOT"] = sysroot
    directories = list(dict.fromkeys(os.path.dirname(driver) for driver in (C_COMPILER_EXEC, CXX_COMPILER_EXEC)))
    return result, directories, sysroot


def use_target_profile():
    if COMPILER_TYPE == "zig" or TARGET_TRIPLE:
        return True
    # Conan detect can assign MSVC runtime settings to LLVM-MinGW.
    if OS_TYPE == "windows" and CONFIG_COMPILER and COMPILER_TYPE == "clang++":
        machine = target_machine("")
        return "windows-gnu" in machine or "mingw32" in machine
    return False


def conan_profile_names(check_pair=False):
    host = CONAN_HOST or CONAN_BUILD
    check_pair = check_pair and COMPILER_TYPE != "zig"
    if not host or check_pair:
        if COMPILER_TYPE == "zig":
            family, args = "zig-clang", ["cc", "-dumpversion"]
        elif COMPILER_TYPE in ("gcc", "g++"):
            family, args = "gcc", ["-dumpfullversion", "-dumpversion"]
        else:
            family, args = "clang", ["-dumpversion"]

        def major_version(driver):
            version = subprocess.check_output([driver] + args, env=CMAKE_RUN_ENV, universal_newlines=True)
            return version.strip().split(".")[0]

        major = major_version(C_COMPILER_EXEC)
        if check_pair:
            cxx_major = major_version(CXX_COMPILER_EXEC)
            if major != cxx_major:
                raise RuntimeError(f"Configured C/C++ compiler versions differ: {major} vs {cxx_major}")
        if not host:
            host = f"{family}-{major}" + ("-" + TARGET_TRIPLE if TARGET_TRIPLE else "")
    return CONAN_BUILD or host, host


def conan_target_arch(machine):
    cpu = machine.split("-")[0]
    arch = {"aarch64": "armv8", "arm64": "armv8", "amd64": "x86_64",
            "powerpc64le": "ppc64le", "powerpc64": "ppc64"}.get(cpu, cpu)
    if re.fullmatch(r"i[3-6]86", cpu):
        arch = "x86"
    if cpu.startswith("armv7"):
        arch = "armv7hf" if machine.endswith("hf") else "armv7"
    return arch


def conan_target_settings(machine, defines):
    """Translate the driver's effective target (including ABI) to Conan settings."""
    arch = conan_target_arch(machine)
    if defines.get("__ARM_ARCH") == "7":
        arch = "armv7hf" if "__ARM_PCS_VFP" in defines else "armv7"
    systems = {"windows": "Windows", "mingw32": "Windows", "linux": "Linux",
               "darwin": "Macos", "macos": "Macos", "freebsd": "FreeBSD"}
    for token in machine.split("-")[1:]:
        system = systems.get(token) or systems.get(re.sub(r"[\d.]+$", "", token))
        if system and "android" not in machine:
            return system, arch
    raise RuntimeError(f"Cannot infer Conan settings for {machine}; set [conan] build and host explicitly")


def target_driver_args(triple, language):
    if COMPILER_TYPE == "zig":
        return [language] + (["-target", triple] if triple else [])
    return ["--target=" + triple] if triple else []


def target_machine(triple):
    cmd = [C_COMPILER_EXEC] + target_driver_args(triple, "cc") + ["-dumpmachine"]
    return subprocess.check_output(cmd, env=CMAKE_RUN_ENV, universal_newlines=True).strip()


def render_target_profile(triple):
    zig = COMPILER_TYPE == "zig"
    cxx = target_driver_args(triple, "c++")
    # Probe the actual target headers, not Conan's build-machine defaults.
    machine = target_machine(triple)
    macros = subprocess.check_output([CXX_COMPILER_EXEC] + cxx + ["-dM", "-E", "-x", "c++", "-"],
                                     input="#include <cstddef>\n", env=CMAKE_RUN_ENV, universal_newlines=True)
    defines = dict(re.findall(r"^#define (\w+) ([^\n]+)", macros, re.M))
    system, arch = conan_target_settings(machine, defines)
    major = defines.get("__clang_major__")
    if "_LIBCPP_VERSION" in defines:
        libcxx = "libc++"
    elif "__GLIBCXX__" in defines:
        libcxx = "libstdc++11" if defines.get("_GLIBCXX_USE_CXX11_ABI") == "1" else "libstdc++"
    else:
        raise RuntimeError(f"Unknown C++ library for {machine}; set [conan] build and host explicitly")
    cppstd = {"199711": "98", "201103": "11", "201402": "14", "201703": "17",
              "202002": "20", "202302": "23"}.get(defines.get("__cplusplus", "").rstrip("L"))
    if not major or not cppstd:
        raise RuntimeError(f"Cannot detect Clang version or C++ standard for {machine}")

    cc_path, cxx_path = cmake_path(C_COMPILER_EXEC), cmake_path(CXX_COMPILER_EXEC)
    if " " in cc_path:
        cc_path = f'"{cc_path}"'
    if " " in cxx_path:
        cxx_path = f'"{cxx_path}"'
    env = {"CC": " ".join([cc_path] + target_driver_args(triple, "cc")),
           "CXX": " ".join([cxx_path] + cxx)}
    if zig:
        env.update(AR=cc_path + " ar", RANLIB=cc_path + " ranlib")
    else:
        for tool in ("ar", "ranlib"):
            suffix = ".exe" if OS_TYPE == "windows" else ""
            llvm_tool = os.path.join(os.path.dirname(C_COMPILER_EXEC), "llvm-" + tool + suffix)
            if os.path.isfile(llvm_tool) and os.access(llvm_tool, os.X_OK):
                env[tool.upper()] = cmake_path(llvm_tool)

    profile = ["[settings]", f"os={system}", f"arch={arch}",
               "build_type=Release", "compiler=clang", f"compiler.version={major}",
               f"compiler.libcxx={libcxx}", f"compiler.cppstd={cppstd}", "", "[buildenv]"]
    profile.extend(f"{key}={value}" for key, value in env.items())
    if zig:
        archive = cc_path.replace('"', r'\"') + " ar rcs <TARGET> <LINK_FLAGS> <OBJECTS>"
        rules = {f"CMAKE_{lang}_CREATE_STATIC_LIBRARY": archive for lang in ("C", "CXX")}
        profile += ["", "[conf]", "!&:tools.cmake.cmaketoolchain:extra_variables*=" + json.dumps(rules, ensure_ascii=False)]
    else:
        profile.append("PATH=+(path)" + cmake_path(os.path.dirname(C_COMPILER_EXEC)))
    return "\n".join(profile) + "\n"


def write_target_profile(build, host):
    profiles_dir = os.path.join(conan_output("config", "home"), "profiles")
    os.makedirs(profiles_dir, exist_ok=True)
    fd, temporary = tempfile.mkstemp(dir=profiles_dir)
    try:
        with os.fdopen(fd, "w", encoding="utf-8", newline="\n") as f:
            if TARGET_TRIPLE and build == host:
                f.write('{% if context == "build" %}\n')
                f.write(render_target_profile(""))
                f.write("{% else %}\n")
            f.write(render_target_profile(TARGET_TRIPLE))
            if TARGET_TRIPLE and build == host:
                f.write("{% endif %}\n")
        os.replace(temporary, os.path.join(profiles_dir, host))
    finally:
        if os.path.exists(temporary):
            os.remove(temporary)
    log.info(f"Generated Conan profile: {host}")
    if build != host:
        log.info(f"Build profile left unchanged: {build}")


def generate_conan_profile():
    if MSVC_ENABLE and MSVC_ENV_SCRIPT:
        raise RuntimeError("Automatic Conan profile generation does not support MSVC; use the default profile or set [conan] build/host")
    if not CONFIG_COMPILER:
        raise RuntimeError("Set [compiler] compiler before generating a Conan profile")
    build, name = conan_profile_names(check_pair=True)
    if OS_TYPE == "windows" and build.lower() == name.lower():
        build = name
    if not re.fullmatch(r"[A-Za-z0-9_.+-]+", name) or name in (".", ".."):
        raise RuntimeError(f"Invalid Conan profile name: {name}")
    if use_target_profile():
        write_target_profile(build, name)
        return
    buildenv, directories, sysroot = compiler_profile_buildenv()
    env = (CMAKE_RUN_ENV or os.environ).copy()
    env.update(CC=C_COMPILER_EXEC, CXX=CXX_COMPILER_EXEC)
    run_cmd(["conan", "profile", "detect", "--name", name, "--force"], env=env)
    path = conan_output("profile", "path", name)
    with open(path, encoding="utf-8") as f:
        content = f.read()
    lines = [content.rstrip(), "", "[buildenv]"]
    lines += [f"{key}={value.replace(chr(92), '/')}" for key, value in buildenv.items()]
    lines.append("PATH=+(path)" + os.pathsep.join(directory.replace("\\", "/") for directory in directories))
    conf = []
    if sysroot:
        conf.append("tools.build:sysroot=" + sysroot.replace("\\", "/"))
    if conf:
        lines += ["", "[conf]"] + conf
    with open(path, "w", encoding="utf-8", newline="\n") as f:
        f.write("\n".join(lines) + "\n")
    log.info(f"Generated Conan profile: {name} ({path})")
    log.info("Profile settings retain Conan's detected defaults; review os/arch/ABI and build/host profiles for cross compilation")
    if build and build != name:
        log.info(f"Build profile left unchanged: {build}")


def prepare_conan_profiles():
    """Profile selection policy for --conan; -g and -b do not touch Conan profiles."""
    global CONAN_PROFILE_ARGS
    if not CONAN_ENABLER or not any(os.path.isfile(os.path.join(SOURCE_DIR, name)) for name in ("conanfile.txt", "conanfile.py")):
        return
    build = (CONAN_BUILD or "").strip()
    host = (CONAN_HOST or "").strip()
    auto_build, auto_host = not build, not host
    if CONFIG_COMPILER and not (MSVC_ENABLE and MSVC_ENV_SCRIPT):
        build, host = conan_profile_names()
    CONAN_PROFILE_ARGS = []
    for context, profile in (("build", build), ("host", host)):
        if profile:
            CONAN_PROFILE_ARGS += [f"--profile:{context}", profile]
    log.info(f"Conan config: {CONFIG_FILE} (script: {os.path.abspath(__file__)})")
    log.info(f"Conan profiles: build={build or 'default'}, host={host or 'default'}")
    log.info("Conan profile sources: build=%s, host=%s",
             "configured" if not auto_build else "auto" if build else "default",
             "configured" if not auto_host else "auto" if host else "default")


def run_conan_install():
    global CONAN_BUILD, CONAN_HOST, CONAN_ENABLER

    if not CONAN_ENABLER:
        return

    conan_file_txt = os.path.join(SOURCE_DIR, "conanfile.txt")
    conan_file_py = os.path.join(SOURCE_DIR, "conanfile.py")

    if os.path.isfile(conan_file_txt) or os.path.isfile(conan_file_py):
        cmd = ["conan", "install", SOURCE_DIR, "-s", f"build_type={BUILD_TYPE}", "--output-folder", BUILD_DIR, "--build=missing"]
        generator_conf = f"tools.cmake.cmaketoolchain:generator={GENERATOR}"
        cmd += ["-c:h", generator_conf, "-c:b", generator_conf]
        cmd += CONAN_PROFILE_ARGS

        options_list = []
        if os.path.isfile(conan_file_txt):
            options_list += read_conanfile_txt_options(conan_file_txt)
        if options_list:
            cmd += options_list

        log.info(" ".join(f'"{c}"' if " " in c else c for c in cmd))
        run_cmd(cmd, env=CMAKE_RUN_ENV)

        # toolchain_file = os.path.join(BUILD_DIR, "generators/conan_toolchain.cmake")
        generators_folder = get_generators_folder(conan_file_py)
        if generators_folder is None:
            toolchain_file = os.path.join(BUILD_DIR, "conan_toolchain.cmake")
        else:
            toolchain_file = os.path.join(BUILD_DIR, generators_folder, "conan_toolchain.cmake")

        if os.path.isfile(toolchain_file):
            patch_conan_toolchain(toolchain_file)
            global CMAKE_TOOLCHAIN_FILE
            CMAKE_TOOLCHAIN_FILE = toolchain_file.replace("\\", "/")

def patch_conan_toolchain(toolchain_file):
    """Patch Conan 生成的 toolchain / Config.cmake 以兼容 CMake 3.10"""
    if not os.path.isfile(toolchain_file):
        return
    # bak_file = toolchain_file + ".bak"
    # shutil.copy2(toolchain_file, bak_file)
    with open(toolchain_file, "r", encoding="utf-8") as f:
        content = f.read()
    content = re.sub(
        r'^(set\(CMAKE_GENERATOR_(PLATFORM|TOOLSET).*FORCE\)|message\(STATUS "Conan toolchain: CMAKE_GENERATOR_TOOLSET=.*"\)|string\(APPEND CONAN_(CXX_FLAGS|C_FLAGS) " /MP[0-9]+"\))',
        r'#\1',
        content,
        flags=re.MULTILINE
    )
    # list(PREPEND ...) → list(INSERT ... 0 ...)  —— CMake 3.12+
    content = re.sub(
        r'(list\(PREPEND )(\w+)',
        r'list(INSERT \2 0',
        content
    )
    # CMAKE_FIND_PACKAGE_PREFER_CONFIG —— CMake 3.15+
    content = re.sub(
        r'^(.*CMAKE_FIND_PACKAGE_PREFER_CONFIG.*)$',
        r'#\1',
        content,
        flags=re.MULTILINE
    )
    # CMakeToolchain / CMakeDeps 版本检查
    content = re.sub(
        r'^(.*message\(FATAL_ERROR "The \'CMakeToolchain\'.*)$',
        r'#\1',
        content,
        flags=re.MULTILINE
    )
    with open(toolchain_file, "w", encoding="utf-8") as f:
        f.write(content)

    # 同样 patch 同目录下 *Config.cmake 中的 CMakeDeps 版本检查
    gen_dir = os.path.dirname(toolchain_file)
    for cfg in glob.glob(os.path.join(gen_dir, "*Config.cmake")):
        with open(cfg, "r", encoding="utf-8") as f:
            cfg_content = f.read()
        if "CMakeDeps" in cfg_content and "only works with CMake" in cfg_content:
            cfg_content = re.sub(
                r'^(.*message\(FATAL_ERROR.*CMakeDeps.*only works with CMake.*)$',
                r'#\1',
                cfg_content,
                flags=re.MULTILINE
            )
            with open(cfg, "w", encoding="utf-8") as f:
                f.write(cfg_content)
            log.info(f"Patched CMake version check in {os.path.basename(cfg)}")

def get_existing_conan_toolchain_file():
    """Locate the Conan toolchain generated for the current build directory."""
    conan_file_txt = os.path.join(SOURCE_DIR, "conanfile.txt")
    conan_file_py = os.path.join(SOURCE_DIR, "conanfile.py")
    if not CONAN_ENABLER or not (os.path.isfile(conan_file_txt) or os.path.isfile(conan_file_py)):
        return None

    if os.path.isfile(conan_file_py):
        prepare_conan_python_env(conan_file_py)
    generators_folder = get_generators_folder(conan_file_py)
    if generators_folder is None:
        toolchain_file = os.path.join(BUILD_DIR, "conan_toolchain.cmake")
    else:
        toolchain_file = os.path.join(BUILD_DIR, generators_folder, "conan_toolchain.cmake")

    if not os.path.isfile(toolchain_file):
        return None
    patch_conan_toolchain(toolchain_file)
    return cmake_path(toolchain_file)

def get_vcpkg_toolchain_file():
    """Resolve the user-configured vcpkg toolchain file."""
    if VCPKG_TOOLCHAIN_FILE:
        toolchain_file = resolve_config_path(VCPKG_TOOLCHAIN_FILE)
    else:
        vcpkg_root = VCPKG_ROOT or os.environ.get("VCPKG_ROOT", "")
        if not vcpkg_root:
            log.error("vcpkg is enabled but neither [vcpkg] toolchain_file/root nor VCPKG_ROOT is set")
            sys.exit(1)
        toolchain_file = os.path.join(
            resolve_config_path(vcpkg_root), "scripts", "buildsystems", "vcpkg.cmake"
        )

    if not os.path.isfile(toolchain_file):
        log.error(f"vcpkg toolchain file not found: {toolchain_file}")
        sys.exit(1)
    return cmake_path(toolchain_file)

def get_custom_toolchain_file():
    if not CBUILD_CUSTOM_TOOLCHAIN_FILE:
        return None
    custom_file = resolve_config_path(CBUILD_CUSTOM_TOOLCHAIN_FILE)
    if not os.path.isfile(custom_file):
        log.error(f"Custom toolchain file not found: {custom_file}")
        sys.exit(1)
    return cmake_path(custom_file)

def compiler_toolchain_lines(triple):
    lines = []
    if triple:
        system = cmake_target_system(triple)
        if system:
            lines.append(f"set(CMAKE_SYSTEM_NAME {system})")
        lines.append(f"set(CMAKE_SYSTEM_PROCESSOR {triple.split('-')[0]})")
    if COMPILER_TYPE == "zig":
        target_args = f" -target {triple}" if triple else ""
        lines += [
            f'set(CMAKE_C_COMPILER_ARG1 "cc{target_args}")',
            f'set(CMAKE_CXX_COMPILER_ARG1 "c++{target_args}")',
        ]
        zig = cmake_path(C_COMPILER_EXEC)
        for lang in ("C", "CXX"):
            lines.append(f'set(CMAKE_{lang}_CREATE_STATIC_LIBRARY [=["{zig}" ar rcs <TARGET> <LINK_FLAGS> <OBJECTS>]=])')
    elif triple:
        lines += [
            f"set(CMAKE_C_COMPILER_TARGET {triple})",
            f"set(CMAKE_CXX_COMPILER_TARGET {triple})",
        ]
    return lines

def write_cbuild_toolchain(vcpkg_toolchain_file, conan_toolchain_file, custom_toolchain_file):
    """Generate the single CMake toolchain entry point used by cbuild."""
    toolchain_file = os.path.join(BUILD_DIR, "cbuild_toolchain.cmake")
    lines = [
        "# Generated by cbuild. Do not edit.",
        "# Edit the configured [toolchain] custom_file instead.",
        "",
    ]
    lines.extend(compiler_toolchain_lines(TARGET_TRIPLE))

    if custom_toolchain_file:
        lines += [
            "# User settings must be visible before vcpkg is initialized.",
            f'include("{custom_toolchain_file}")',
            "",
        ]

    if vcpkg_toolchain_file:
        if conan_toolchain_file:
            lines += [
                f'set(VCPKG_CHAINLOAD_TOOLCHAIN_FILE "{conan_toolchain_file}")',
                "",
            ]
        if VCPKG_TRIPLET:
            lines += [
                f'set(VCPKG_TARGET_TRIPLET "{VCPKG_TRIPLET}")',
                "",
            ]
        lines.append(f'include("{vcpkg_toolchain_file}")')
    elif conan_toolchain_file:
        lines.append(f'include("{conan_toolchain_file}")')

    with open(toolchain_file, "w", encoding="utf-8", newline="\n") as f:
        f.write("\n".join(lines) + "\n")
    toolchain_file = cmake_path(toolchain_file)
    log.info(f"Generated cbuild toolchain: {toolchain_file}")
    return toolchain_file

def reset_cmake_cache_for_toolchain_change():
    """Reset only CMake state when it has not loaded the selected toolchain."""
    cache_file = os.path.join(BUILD_DIR, "CMakeCache.txt")
    if not os.path.isfile(cache_file):
        return

    cache_line = None
    with open(cache_file, "r", encoding="utf-8", errors="ignore") as f:
        for line in f:
            if line.startswith("CMAKE_TOOLCHAIN_FILE:") and "=" in line:
                cache_line = line.strip()
                break

    desired_toolchain = CMAKE_TOOLCHAIN_FILE or ""
    reset_required = False
    if cache_line is None:
        reset_required = bool(desired_toolchain)
    elif cache_line.startswith("CMAKE_TOOLCHAIN_FILE:UNINITIALIZED="):
        # CMake leaves this marker when an older cache prevented the newly
        # supplied toolchain from being read during initial configuration.
        reset_required = True
    else:
        cached_toolchain = cache_line.split("=", 1)[1].strip()
        reset_required = cmake_path(cached_toolchain) != desired_toolchain

    if not reset_required:
        return

    log.info("Resetting stale CMake cache so the current toolchain can be loaded")
    if os.path.isfile(cache_file):
        os.remove(cache_file)
    cmake_files_dir = os.path.join(BUILD_DIR, "CMakeFiles")
    if os.path.isdir(cmake_files_dir):
        shutil.rmtree(cmake_files_dir)

def prepare_cmake_toolchain():
    """Select or create the one toolchain file passed to CMake configure."""
    global CMAKE_TOOLCHAIN_FILE

    conan_toolchain_file = get_existing_conan_toolchain_file()
    vcpkg_toolchain_file = get_vcpkg_toolchain_file() if VCPKG_ENABLER else None
    custom_toolchain_file = get_custom_toolchain_file()

    if COMPILER_TYPE == "zig" or TARGET_TRIPLE or vcpkg_toolchain_file or custom_toolchain_file:
        CMAKE_TOOLCHAIN_FILE = write_cbuild_toolchain(
            vcpkg_toolchain_file,
            conan_toolchain_file,
            custom_toolchain_file,
        )
    else:
        CMAKE_TOOLCHAIN_FILE = conan_toolchain_file
    reset_cmake_cache_for_toolchain_change()

# -------------------- 配置 & 构建 --------------------
def run_cmake_configure():
    if CMAKE_VERSION >= (3, 14):
        query = os.path.join(BUILD_DIR, ".cmake", "api", "v1", "query")
        os.makedirs(query, exist_ok=True)
        with open(os.path.join(query, "codemodel-v2"), "a"):
            pass
    if MSVC_ENABLE and MSVC_ENV_SCRIPT:
        # 确保路径为反斜杠
        msvc_env = MSVC_ENV_SCRIPT.replace("/", "\\")

        cmake_configure_cmd = f'cmake -H"{SOURCE_DIR}" -B"{BUILD_DIR}" -G "{GENERATOR}" -DCMAKE_BUILD_TYPE={BUILD_TYPE}'
        if COMPILER_EXEC_P:
            cmake_configure_cmd += " " + " ".join(COMPILER_EXEC_P)
        if CMAKE_TOOLCHAIN_FILE:
            cmake_configure_cmd += f' -DCMAKE_TOOLCHAIN_FILE:FILEPATH="{CMAKE_TOOLCHAIN_FILE}"'
        if CMAKE_DEFINE_ARGS:
            cmake_configure_cmd += " " + subprocess.list2cmdline(CMAKE_DEFINE_ARGS)

        # 在 cmd 中调用 vcvarsall.bat，然后执行 cmake 配置
        log.info(cmake_configure_cmd)
        return subprocess.run(f'call "{msvc_env}" {HOST_ARCH} && {cmake_configure_cmd}', shell=True, check=True)
    else:
        cmd = ["cmake", f"-H{SOURCE_DIR}", f"-B{BUILD_DIR}", "-G", GENERATOR, f"-DCMAKE_BUILD_TYPE={BUILD_TYPE}"]
        if COMPILER_EXEC_P:
            cmd += COMPILER_EXEC_P
        if CMAKE_TOOLCHAIN_FILE:
            cmd.append(f"-DCMAKE_TOOLCHAIN_FILE:FILEPATH={CMAKE_TOOLCHAIN_FILE}")
        cmd += CMAKE_DEFINE_ARGS
        log.info(" ".join(f'"{c}"' if " " in c else c for c in cmd))
        return run_cmd(cmd, env=CMAKE_RUN_ENV)

def run_cmake_build():
    cmd = ["cmake", "--build", BUILD_DIR, "--config", BUILD_TYPE]
    if BUILD_TARGET is not None:
        cmd.extend(["--target", BUILD_TARGET])
    # Older CMake forwards arguments after -- directly to the native tool.
    if GENERATOR != "NMake Makefiles":
        if CMAKE_VERSION < (3, 12):
            cmd.append("--")
        cmd.append(f"-j{PARALLEL_JOBS}")
    if MSVC_ENABLE and MSVC_ENV_SCRIPT:
        msvc_env = MSVC_ENV_SCRIPT.replace("/", "\\")
        # cmd.exe interprets & and parentheses even in paths without spaces.
        command = " ".join(f'"{arg}"' if re.search(r'[\s&()|<>^]', arg) else arg for arg in cmd)
        log.info(command)
        return subprocess.run(f'call "{msvc_env}" {HOST_ARCH} && {command}', shell=True, check=True)
    log.info(" ".join(f'"{c}"' if " " in c else c for c in cmd))
    return run_cmd(cmd, env=CMAKE_RUN_ENV)


def run_application():
    exe_path = get_exec_path(RUN_TARGET)
    if exe_path is None:
        raise RuntimeError(f"Executable target not found: {RUN_TARGET or '<default>'}. Use --list-execs.")
    if not os.path.isfile(exe_path):
        log.error(f"The executable file: {exe_path} cannot be found. ")
        sys.exit(1)
    log.info(f"Running {exe_path}")
    try:
        # 直接使用run，Python会自动处理Ctrl+C信号传递
        subprocess.run(exe_path, check=True)
    except KeyboardInterrupt:
        log.info("\nProcess interrupted by user (Ctrl+C)")
        sys.exit(130)  # 130是通常用于Ctrl+C退出的代码
    except subprocess.CalledProcessError as e:
        log.error(f"Application exited with error code: {e.returncode}")
        sys.exit(e.returncode)

def clean_build():
    prepare_build_dir(create=False)
    if os.path.isdir(BUILD_DIR):
        source_path = os.path.normcase(os.path.realpath(SOURCE_DIR))
        build_path = os.path.normcase(os.path.realpath(BUILD_DIR))
        try:
            unsafe = os.path.commonpath([source_path, build_path]) == build_path
        except ValueError:  # Different drives cannot contain each other.
            unsafe = False
        if unsafe:
            log.error(f"Refusing to clean source directory or its ancestor: {BUILD_DIR}")
            sys.exit(1)
        log.info(f"Cleaning {BUILD_DIR}")
        shutil.rmtree(BUILD_DIR)

    compile_json = os.path.join(SOURCE_DIR, "build", "compile_commands.json")
    if os.path.isfile(compile_json):
        os.remove(compile_json)

# -------------------- 执行 --------------------
def run():
    parse_args()

    if EXIT_AFTER_TYPE_CHANGE:
        return

    if SHOULD_CONAN_PROFILE:
        generate_conan_profile()
        return
    if SHOULD_CONAN_BUILD:
        prepare_conan_profiles()
    prepare_build_dir()

    if SHOULD_CLEAN:
        clean_build()
        return

    if SHOULD_CONAN_BUILD:
        run_conan_install()
        rm_rf(os.path.join(SOURCE_DIR, "CMakeUserPresets.json"))
        return

    if SHOULD_CONFIGURE:
        prepare_cmake_toolchain()
        if run_cmake_configure():
            if has_vscode_launch():
                update_vscode_launch()
            update_cpp_properties()
            update_clangd_config()
        else:
            log.error("CMake configure failed.")
        return

    if SHOULD_BUILD:
        if not os.path.isfile(os.path.join(BUILD_DIR, "CMakeCache.txt")):
            raise RuntimeError(f"Build directory is not configured: {BUILD_DIR}; run -g/--generate first")
        run_cmake_build()

        target = None if BUILD_TARGET == "all" or (
            BUILD_TARGET == "ALL_BUILD" and GENERATOR.startswith("Visual Studio")) else BUILD_TARGET
        first = True
        for _, exe_path in exec_targets(target, default_only=target is None):
            if not os.path.isfile(exe_path):
                continue
            if first and has_vscode_launch():
                update_vscode_launch(exe_path)
            first = False
            log.info(f"exec: {exe_path}")
        update_cpp_properties()
        update_clangd_config()
        return

    if SHOULD_RUN:
        run_application()
        return

    if SHOULD_LIST_EXECS:
        if not list_execs():
            sys.exit(1)
        return

    print("Use -h for help.")

if __name__ == "__main__":
    try:
        run()
    except KeyboardInterrupt:
        log.info("\nProcess interrupted by user (Ctrl+C)")
        sys.exit(130)  # 130是通常用于Ctrl+C退出的代码
    except Exception as e:
        log.error(f"{e}")
        sys.exit(1)
