#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
CONFIG_FILE_CWD="$PWD/cb.conf"
CONFIG_FILE="$CONFIG_FILE_CWD"
if [[ ! -f "$CONFIG_FILE" ]]; then
  CONFIG_FILE="$SCRIPT_DIR/cb.conf"
fi

VALID_BUILD_TYPES=("Debug" "Release")

BUILD_TYPE="Release"
SOURCE_DIR="."
GENERATOR="Ninja"
PARALLEL_JOBS_RAW="auto"
cmake_major=""
cmake_minor=""

C_COMPILER=""
CXX_COMPILER=""
CONFIG_COMPILER=""
ZIG_DRIVER='^zig(-[0-9]+(\.[0-9]+)*)?(\.exe)?$'
TARGET_TRIPLE=""
TARGET_SYSTEM=""
CONFIG_C_COMPILER=""
CONFIG_CXX_COMPILER=""
CONAN_ENABLE="false"
CONAN_BUILD=""
CONAN_HOST=""
ENV_VCPKG_ROOT="${VCPKG_ROOT:-}"
VCPKG_ENABLE="false"
VCPKG_ROOT=""
VCPKG_TOOLCHAIN_FILE=""
VCPKG_TRIPLET=""
CBUILD_CUSTOM_TOOLCHAIN_FILE=""

MSVC_ENABLE="false"
MSVC_ENV_SCRIPT=""
HOST_ARCH="x64"
MSVC_CONAN_ENABLE="false"
MSVC_CONAN_BUILD=""
MSVC_CONAN_HOST=""

BUILD_DIR=""
BUILD_DIR_TYPE=""
OUTPUT_DIR_USE_SUBDIR="true"
SUBDIR_USE_COMPILER="false"
COMPILER_TYPE="unknown"
CMAKE_TOOLCHAIN_FILE=""
CMAKE_RUN_PATH_PREFIX=""
declare -a CMAKE_COMPILER_ARGS=()
declare -a CMAKE_DEFINE_ARGS=()
BUILD_TARGET=""
RUN_TARGET=""

SHOULD_CONAN_BUILD="false"
SHOULD_CONAN_PROFILE="false"
COMPILER_SYSROOT=""
declare -a COMPILER_BUILDENV=()
declare -a CONAN_PROFILE_ARGS=()
SHOULD_CONFIGURE="false"
SHOULD_BUILD="false"
SHOULD_RUN="false"
SHOULD_CLEAN="false"
SHOULD_LIST_EXECS="false"
EXIT_AFTER_TYPE_CHANGE="false"

OS_TYPE="${OSTYPE:-$(uname -s)}"
case "${OS_TYPE,,}" in
linux*) OS_TYPE="linux" ;;
darwin*) OS_TYPE="darwin" ;;
msys*|mingw*|cygwin*) OS_TYPE="windows" ;;
*) OS_TYPE="unknown" ;;
esac

log_info() { printf '[INFO] %s\n' "$*"; }
log_warn() { printf '[WARN] %s\n' "$*" >&2; }
log_err() { printf '[ERROR] %s\n' "$*" >&2; }

cmd_array_to_cmdline() {
  local out="" token
  for token in "$@"; do
    if [[ "$token" == *" "* || "$token" == *"("* || "$token" == *")"* || "$token" == *"&"* ]]; then
      out+=" \"${token}\""
    else
      out+=" ${token}"
    fi
  done
  printf '%s' "${out# }"
}

# Paths embedded in a batch file bypass Git Bash's argument conversion.
msvc_path() {
  if command -v cygpath >/dev/null 2>&1; then
    cygpath -m "$1"
  else
    printf '%s' "$1"
  fi
}

# Keep shell paths for filesystem operations and workspace-relative comparisons.
display_path() {
  if [[ "$OS_TYPE" == "windows" ]]; then
    msvc_path "${1//\\//}"
  else
    printf '%s' "$1"
  fi
}

run_with_msvc_env() {
  local user_cmd="$1"
  local msvc_env
  local tmp_cmd tmp_cmd_win
  local exit_code=0
  msvc_env="${MSVC_ENV_SCRIPT//\//\\}"
  log_info "call \"$(display_path "$MSVC_ENV_SCRIPT")\" ${HOST_ARCH} && ${user_cmd}"

  if command -v mktemp >/dev/null 2>&1; then
    tmp_cmd="$(mktemp "${TMPDIR:-/tmp}/cb_msvc_XXXXXX.cmd")"
  else
    tmp_cmd="${TMPDIR:-/tmp}/cb_msvc_$$.cmd"
  fi

  cat > "$tmp_cmd" <<EOF
@echo off
rem The MSYS switches are only for launching cmd.exe, not its child tools.
set "MSYS2_ARG_CONV_EXCL="
set "MSYS_NO_PATHCONV="
call "${msvc_env}" ${HOST_ARCH}
if errorlevel 1 exit /b %errorlevel%
${user_cmd}
exit /b %errorlevel%
EOF

  tmp_cmd_win="$tmp_cmd"
  if command -v cygpath >/dev/null 2>&1; then
    tmp_cmd_win="$(cygpath -w "$tmp_cmd")"
  fi

  # In Git Bash/MSYS, disable argument path conversion for cmd switches.
  MSYS2_ARG_CONV_EXCL='*' MSYS_NO_PATHCONV=1 \
    cmd.exe /d /c "$tmp_cmd_win" || exit_code=$?

  rm -f "$tmp_cmd"
  return $exit_code
}

trim() {
  local s="$1"
  s="${s#"${s%%[![:space:]]*}"}"
  s="${s%"${s##*[![:space:]]}"}"
  if [[ -n "${2:-}" ]]; then
    printf -v "$2" '%s' "$s"
  else
    printf '%s' "$s"
  fi
}

to_bool() {
  case "${1,,}" in
  1|true|yes|on) printf -v "$2" true ;;
  *) printf -v "$2" false ;;
  esac
}

is_windows_abs_path() {
  local path="$1"
  [[ "$path" =~ ^[A-Za-z]:[\\/].* ]]
}

normalize_path() {
  # Normalize absolute paths lexically: do not resolve symlinks and do not
  # require the path to exist. Standalone relative prefixes such as ./ and ../
  # are returned unchanged.
  local path="$1" prefix="" rest component
  local -a parts=() components=()

  if [[ "$path" =~ ^[A-Za-z]:[\\/] ]]; then
    path="${path//\\//}"
    prefix="${path:0:3}"
    rest="${path:3}"
  elif [[ "$path" == /* ]]; then
    prefix="/"
    rest="${path#/}"
  else
    prefix="$path"
    rest=""
  fi

  IFS='/' read -r -a components <<< "$rest"
  for component in "${components[@]}"; do
    case "$component" in
      ''|.)
        ;;
      ..)
        if (( ${#parts[@]} > 0 )); then
          unset "parts[$(( ${#parts[@]} - 1 ))]"
        fi
        ;;
      *)
        parts+=("$component")
        ;;
    esac
  done

  local IFS=/
  if [[ -n "${2:-}" ]]; then
    printf -v "$2" '%s%s' "$prefix" "${parts[*]}"
  else
    printf '%s%s' "$prefix" "${parts[*]}"
  fi
}

resolve_config_path() {
  local value
  trim "$1" value
  [[ -n "$value" ]] || return 0

  if [[ "$value" == /* ]] || is_windows_abs_path "$value"; then
    normalize_path "$value"
  else
    normalize_path "$(cd "${CONFIG_FILE%/*}/" && pwd -P)/$value"
  fi
}

load_config() {
  if [[ ! -f "$CONFIG_FILE" ]]; then
    log_err "Config file not found: $(display_path "$CONFIG_FILE")"
    exit 1
  fi

  # Parse once in this shell. Preserve the first value, including empty values.
  local -A settings=()
  local line section="" key value
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line%$'\r'}"
    [[ -z "$line" ]] && continue
    [[ "$line" =~ ^[[:space:]]*[#\;] ]] && continue
    if [[ "$line" =~ ^[[:space:]]*\[(.*)\][[:space:]]*$ ]]; then
      trim "${BASH_REMATCH[1]}" section
      section="${section,,}"
      continue
    fi
    [[ "$section" =~ ^[a-z0-9_]+$ && "$line" == *=* ]] || continue
    trim "${line%%=*}" key
    [[ "$key" =~ ^[a-zA-Z0-9_]+$ ]] || continue
    key="$section.${key,,}"
    [[ -z "${settings[$key]+set}" ]] || continue
    value="${line#*=}"
    trim "${value%%[#;]*}" value
    settings[$key]="$value"
  done < "$CONFIG_FILE"

  BUILD_TYPE="${settings[build.build_type]-Release}"
  SOURCE_DIR="$(resolve_config_path "${settings[build.source_dir]-.}")"
  GENERATOR="${settings[build.generator]-Ninja}"
  PARALLEL_JOBS_RAW="${settings[build.parallel_jobs]-auto}"
  OUTPUT_DIR="${settings[build.output_dir]-}"
  to_bool "${settings[build.output_dir_use_subdir]-true}" OUTPUT_DIR_USE_SUBDIR
  to_bool "${settings[build.subdir_use_compiler]-false}" SUBDIR_USE_COMPILER

  local unsupported_key
  for unsupported_key in c_compiler cpp_compiler; do
    if [[ -n "${settings[compiler.$unsupported_key]+set}" ]]; then
      log_err "Unsupported [compiler] options: c_compiler/cpp_compiler; configure compiler = gcc, clang, zig or a toolchain driver path"
      exit 1
    fi
  done
  CONFIG_COMPILER="${settings[compiler.compiler]-}"
  TARGET_TRIPLE="${settings[compiler.target_triple]-}"
  CONFIG_C_COMPILER=""
  CONFIG_CXX_COMPILER=""
  C_COMPILER=""
  CXX_COMPILER=""
  to_bool "${settings[conan.enable]-false}" CONAN_ENABLE
  CONAN_BUILD="${settings[conan.build]-}"
  CONAN_HOST="${settings[conan.host]-}"
  to_bool "${settings[vcpkg.enable]-false}" VCPKG_ENABLE
  VCPKG_ROOT="${settings[vcpkg.root]-}"
  VCPKG_TOOLCHAIN_FILE="${settings[vcpkg.toolchain_file]-}"
  VCPKG_TRIPLET="${settings[vcpkg.triplet]-}"
  CBUILD_CUSTOM_TOOLCHAIN_FILE="${settings[toolchain.custom_file]-}"

  to_bool "${settings[msvc.enable]-false}" MSVC_ENABLE
  MSVC_ENV_SCRIPT="${settings[msvc.msvc_env_script]-}"
  HOST_ARCH="${settings[msvc.host_arch]-x64}"

  case "$OS_TYPE" in
  windows)
    [[ -n "$C_COMPILER" ]] || C_COMPILER="gcc.exe"
    [[ -n "$CXX_COMPILER" ]] || CXX_COMPILER="g++.exe"
    ;;
  linux)
    [[ -n "$C_COMPILER" ]] || C_COMPILER="gcc"
    [[ -n "$CXX_COMPILER" ]] || CXX_COMPILER="g++"
    ;;
  darwin)
    [[ -n "$C_COMPILER" ]] || C_COMPILER="clang"
    [[ -n "$CXX_COMPILER" ]] || CXX_COMPILER="clang++"
    ;;
  *)
    log_err "Unknown system: $OS_TYPE"
    exit 1
    ;;
  esac
  configure_compiler_pair
}

resolve_compiler_and_bin_dir() {
  local compiler_value="$1"
  RESOLVED_COMPILER=""
  RESOLVED_BIN_DIR=""

  compiler_value="$(trim "$compiler_value")"
  [[ -n "$compiler_value" ]] || return 0

  if [[ "$compiler_value" == *"/"* || "$compiler_value" == *"\\"* ]]; then
    if [[ "$OS_TYPE" == "windows" ]]; then
      compiler_value="${compiler_value//\\//}"
    fi
    if [[ "$compiler_value" == /* ]] || is_windows_abs_path "$compiler_value"; then
      RESOLVED_COMPILER="$compiler_value"
    else
      RESOLVED_COMPILER="$PWD/$compiler_value"
    fi
  else
    RESOLVED_COMPILER="$(type -P "$compiler_value" || true)"
    if [[ -z "$RESOLVED_COMPILER" ]]; then
      RESOLVED_COMPILER="$compiler_value"
      return 0
    fi
  fi

  # Git Bash may omit .exe, but Windows CMake needs the full filename.
  if [[ "$OS_TYPE" == windows ]]; then
    if [[ "$RESOLVED_COMPILER" == *.[eE][xX][eE] ]]; then
      RESOLVED_COMPILER="${RESOLVED_COMPILER%.*}.exe"
    elif [[ -f "$RESOLVED_COMPILER.exe" ]]; then
      RESOLVED_COMPILER+=".exe"
    fi
  fi
  RESOLVED_BIN_DIR="$(dirname "$RESOLVED_COMPILER")"
}

msvc_enabled() {
  [[ "$OS_TYPE" == "windows" && "$MSVC_ENABLE" == "true" && -n "$MSVC_ENV_SCRIPT" ]]
}

configure_compiler_pair() {
  [[ -n "$CONFIG_COMPILER" ]] || return 0
  msvc_enabled && return 0
  local resolved directory base prefix family version extension driver name nearby path
  local -a families=() drivers=()
  resolve_compiler_and_bin_dir "$CONFIG_COMPILER"
  resolved="$RESOLVED_COMPILER"
  directory="$RESOLVED_BIN_DIR"
  base="$(basename "$resolved")"
  if [[ "$base" =~ $ZIG_DRIVER ]]; then
    CONFIG_C_COMPILER="$resolved"
    CONFIG_CXX_COMPILER="$resolved"
    return 0
  fi
  if [[ ! "$base" =~ ^(.*-)?(gcc|g\+\+|clang|clang\+\+)(-[0-9]+(\.[0-9]+)*)?(\.exe)?$ ]]; then
    log_err "Unsupported [compiler] compiler: $CONFIG_COMPILER; use a GCC, Clang or Zig driver"
    exit 1
  fi
  prefix="${BASH_REMATCH[1]}"
  family="${BASH_REMATCH[2]}"
  version="${BASH_REMATCH[3]}"
  extension="${BASH_REMATCH[5]}"
  case "$family" in
  gcc|g++) families=(gcc 'g++') ;;
  *) families=(clang 'clang++') ;;
  esac
  for driver in "${families[@]}"; do
    name="${prefix}${driver}${version}${extension}"
    nearby="$name"
    [[ -z "$directory" ]] || nearby="$directory/$name"
    if [[ "$driver" == "$family" ]]; then
      path="$resolved"
    elif [[ -x "$nearby" && ! -d "$nearby" ]]; then
      path="$nearby"
    else
      path="$(type -P "$name" || true)"
      [[ -n "$path" ]] || path="$nearby"
    fi
    drivers+=("$path")
  done
  CONFIG_C_COMPILER="${drivers[0]}"
  CONFIG_CXX_COMPILER="${drivers[1]}"
  C_COMPILER="$CONFIG_C_COMPILER"
  CXX_COMPILER="$CONFIG_CXX_COMPILER"
}

prepare_cmake_compiler_env() {
  CMAKE_COMPILER_ARGS=()
  CMAKE_RUN_PATH_PREFIX=""

  if [[ "$OS_TYPE" == "windows" && "$MSVC_ENABLE" == "true" && -n "$MSVC_ENV_SCRIPT" ]]; then
    return 0
  fi

  local resolved_c="" resolved_cxx="" c_bin_dir="" cxx_bin_dir=""
  local -a bin_dirs=()

  if [[ -n "$CONFIG_C_COMPILER" ]]; then
    resolve_compiler_and_bin_dir "$CONFIG_C_COMPILER"
    resolved_c="$RESOLVED_COMPILER"
    c_bin_dir="$RESOLVED_BIN_DIR"
    if [[ -n "$resolved_c" ]]; then
      C_COMPILER="$resolved_c"
      CMAKE_COMPILER_ARGS+=("-DCMAKE_C_COMPILER=$resolved_c")
    fi
    if [[ -n "$c_bin_dir" ]]; then
      bin_dirs+=("$c_bin_dir")
    fi
  fi

  if [[ -n "$CONFIG_CXX_COMPILER" ]]; then
    resolve_compiler_and_bin_dir "$CONFIG_CXX_COMPILER"
    resolved_cxx="$RESOLVED_COMPILER"
    cxx_bin_dir="$RESOLVED_BIN_DIR"
    if [[ -n "$resolved_cxx" ]]; then
      CXX_COMPILER="$resolved_cxx"
      CMAKE_COMPILER_ARGS+=("-DCMAKE_CXX_COMPILER=$resolved_cxx")
    fi
    if [[ -n "$cxx_bin_dir" ]]; then
      bin_dirs+=("$cxx_bin_dir")
    fi
  fi

  if [[ ${#bin_dirs[@]} -eq 0 ]]; then
    return 0
  fi

  local -a unique_dirs=()
  local dir
  for dir in "${bin_dirs[@]}"; do
    local exists="false"
    local seen
    for seen in "${unique_dirs[@]}"; do
      if [[ "$seen" == "$dir" ]]; then
        exists="true"
        break
      fi
    done
    if [[ "$exists" == "false" ]]; then
      unique_dirs+=("$dir")
    fi
  done

  CMAKE_RUN_PATH_PREFIX="$(IFS=:; printf '%s' "${unique_dirs[*]}")"

  # 只注入不在当前 PATH 中的目录，避免无意义的提示
  local -a new_dirs=()
  local dir
  for dir in "${unique_dirs[@]}"; do
    case ":${PATH}:" in
      *":${dir}:"*) ;;
      *) new_dirs+=("$dir") ;;
    esac
  done

  if [[ ${#new_dirs[@]} -eq 0 ]]; then
    CMAKE_RUN_PATH_PREFIX=""
    return 0
  fi

  CMAKE_RUN_PATH_PREFIX="$(IFS=:; printf '%s' "${new_dirs[*]}")"
  log_info "Temporary PATH injection for CMake subprocess: $CMAKE_RUN_PATH_PREFIX"
}

save_build_type() {
  local new_type="$1"
  awk -v new_type="$new_type" '
    BEGIN { in_build=0; done=0 }
    {
      # Normalize CRLF and use explicit spaces/tabs for mawk 1.3.3.
      sub(/\r$/, "")
      if ($0 ~ /^[ \t]*\[.*\][ \t]*$/) {
        if (in_build && !done) {
          print "build_type = " new_type
          done=1
        }
        section=$0
        sub(/^[ \t]*\[/, "", section)
        sub(/\][ \t]*$/, "", section)
        sub(/^[ \t]*/, "", section)
        sub(/[ \t]*$/, "", section)
        in_build = (tolower(section) == "build")
      }
      if (in_build && tolower($0) ~ /^[ \t]*build_type[ \t]*=/ && !done) {
        print "build_type = " new_type
        done=1
        next
      }
      print
    }
    END {
      if (!done) {
        if (!in_build) {
          print ""
          print "[build]"
        }
        print "build_type = " new_type
      }
    }
  ' "$CONFIG_FILE" > "$CONFIG_FILE.tmp"
  mv "$CONFIG_FILE.tmp" "$CONFIG_FILE"
}

is_build_type() {
  local t="${1:-}"
  [[ "$t" == "Debug" || "$t" == "Release" ]]
}

resolve_generator() {
  local gen="${1:-Ninja}"
  case "$gen" in
  Ninja)
    if ! command -v ninja >/dev/null 2>&1; then
      log_warn "Ninja not found, falling back to Unix Makefiles"
      printf 'Unix Makefiles'
    else
      printf '%s' "$gen"
    fi
    ;;
  *)
    printf '%s' "$gen"
    ;;
  esac
}

get_compiler_type() {
  if [[ "$OS_TYPE" == "windows" && "$MSVC_ENABLE" == "true" && -n "$MSVC_ENV_SCRIPT" ]]; then
    printf 'msvc'
    return 0
  fi
  local base
  base="$(basename "${CXX_COMPILER:-$C_COMPILER}" | tr '[:upper:]' '[:lower:]')"
  if [[ "$base" =~ $ZIG_DRIVER ]]; then
    printf 'zig'
  elif [[ "$base" =~ ^(.*-)?(gcc|g\+\+|clang|clang\+\+)(-[0-9]+(\.[0-9]+)*)?(\.exe)?$ ]]; then
    printf '%s' "${BASH_REMATCH[2]}"
  else
    case "$base" in
    cl|cl.exe|vcvarsall.bat) printf 'msvc' ;;
    *) printf 'unknown' ;;
    esac
  fi
}

validate_target_triple() {
  [[ -n "$TARGET_TRIPLE" ]] || return 0
  if [[ -z "$CONFIG_COMPILER" || ( "$COMPILER_TYPE" != clang++ && "$COMPILER_TYPE" != zig ) ]]; then
    log_err "[compiler] target_triple requires Clang or Zig with MSVC disabled"
    return 1
  fi
  if [[ ! "$TARGET_TRIPLE" =~ ^[a-zA-Z0-9_]+(-[a-zA-Z0-9_][a-zA-Z0-9_.+]*)+$ ]]; then
    log_err "Invalid [compiler] target_triple: $TARGET_TRIPLE"
    return 1
  fi
}

configure_cmake_target_system() {
  [[ -n "$TARGET_TRIPLE" ]] || return 0
  # Match the OS component with or without a vendor, e.g. aarch64-unknown-linux-gnu.
  case "-${TARGET_TRIPLE#*-}-" in
    *-android*-*) TARGET_SYSTEM=Android ;;
    *-linux-*|*-linux.*-*) TARGET_SYSTEM=Linux ;;
    *-windows-*|*-windows.*-*|*-mingw32-*|*-win32-*) TARGET_SYSTEM=Windows ;;
    *-darwin*-*|*-macos*-*) TARGET_SYSTEM=Darwin ;;
    *-freebsd*-*) TARGET_SYSTEM=FreeBSD ;;
    *-freestanding-*|*-none-*|*-eabi*-*) TARGET_SYSTEM=Generic ;;
    *)
      [[ -n "$CBUILD_CUSTOM_TOOLCHAIN_FILE" ]] && return 0
      log_err "Unknown target system for $TARGET_TRIPLE; set CMAKE_SYSTEM_NAME in [toolchain] custom_file"
      return 1 ;;
  esac
}

detect_compiler_version() {
  local -x PATH="${CMAKE_RUN_PATH_PREFIX}${CMAKE_RUN_PATH_PREFIX:+:}$PATH"
  local ctype="$1" output first_line ver compiler_exec
  case "$ctype" in
  zig)
    if output="$("$C_COMPILER" version 2>/dev/null)" && [[ "$output" =~ ^([0-9]+(\.[0-9]+)*) ]]; then
      printf 'Zig-%s' "${BASH_REMATCH[1]}"
    else
      log_warn "Cannot query compiler: $C_COMPILER"
    fi
    ;;
  gcc|g++)
    if [[ "$ctype" == "gcc" ]]; then
      compiler_exec="$C_COMPILER"
    else
      compiler_exec="$CXX_COMPILER"
    fi
    if ! output="$("$compiler_exec" --version 2>/dev/null)" || [[ -z "$output" ]]; then
      log_warn "Cannot query compiler: $compiler_exec"
      return 0
    fi
    first_line="${output%%$'\n'*}"
    # GCC provides a machine-readable version, unlike distribution banners.
    ver="$("$compiler_exec" -dumpfullversion -dumpversion 2>/dev/null || true)"
    if [[ ! "$ver" =~ ^[0-9]+(\.[0-9]+)*$ ]]; then
      ver="$(printf '%s' "$first_line" | grep -Eo '[0-9]+(\.[0-9]+){1,2}' | head -n1 || true)"
    fi
    [[ -n "$ver" ]] || ver="unknown"
    if [[ "${first_line,,}" == *"mingw"* ]]; then
      printf 'MinGW-%s' "$ver"
    else
      printf 'GCC-%s' "$ver"
    fi
    ;;
  clang|clang++)
    if [[ "$ctype" == "clang" ]]; then
      compiler_exec="$C_COMPILER"
    else
      compiler_exec="$CXX_COMPILER"
    fi
    if ! output="$("$compiler_exec" --version 2>/dev/null)" || [[ -z "$output" ]]; then
      log_warn "Cannot query compiler: $compiler_exec"
      return 0
    fi
    first_line="${output%%$'\n'*}"
    ver="$(printf '%s' "$first_line" | grep -Eo '[0-9]+(\.[0-9]+){1,2}' | head -n1 || true)"
    [[ -n "$ver" ]] || ver="unknown"
    printf 'Clang-%s' "$ver"
    ;;
  msvc)
    printf 'MSVC-%s' "${HOST_ARCH:-x64}"
    ;;
  *)
    printf ''
    ;;
  esac
}

prepare_build_dir() {
  local create="${1:-true}"
  if [[ -z "$BUILD_DIR" || "$BUILD_DIR_TYPE" != "$BUILD_TYPE" ]]; then
    local compiler_id suffix="$BUILD_TYPE"
    [[ -z "$TARGET_TRIPLE" ]] || suffix="${TARGET_TRIPLE}-${BUILD_TYPE}"
    if [[ "$OUTPUT_DIR_USE_SUBDIR" == "true" && "$SUBDIR_USE_COMPILER" == "true" ]]; then
      compiler_id="$(detect_compiler_version "$COMPILER_TYPE")"
      if [[ -n "$compiler_id" ]]; then
        suffix="${compiler_id}-${suffix}"
      fi
    fi

    local base_dir
    if [[ -n "$OUTPUT_DIR" ]]; then
      if [[ "$OUTPUT_DIR" == /* ]] || is_windows_abs_path "$OUTPUT_DIR"; then
        base_dir="$OUTPUT_DIR"
      else
        base_dir="${SOURCE_DIR}/${OUTPUT_DIR}"
      fi
    else
      base_dir="${SOURCE_DIR}/build"
    fi

    if [[ "$OUTPUT_DIR_USE_SUBDIR" == "true" ]]; then
      BUILD_DIR="${base_dir}/${suffix}"
    else
      BUILD_DIR="${base_dir}"
    fi
    BUILD_DIR="$(normalize_path "$BUILD_DIR")"
    BUILD_DIR_TYPE="$BUILD_TYPE"
  fi
  if [[ "$create" == "true" ]]; then
    mkdir -p "$BUILD_DIR"
  fi
}

copy_compile_commands() {
  local src dst
  src="$BUILD_DIR/compile_commands.json"
  dst="$SOURCE_DIR/build/compile_commands.json"
  if [[ -f "$src" ]]; then
    mkdir -p "$(dirname "$dst")"
    cp -f "$src" "$dst"
    log_info "Copy compile_commands.json to $dst"
  fi
}

update_cpp_properties() {
  local cpp_json rel_path compile_commands_path escaped
  cpp_json="$SOURCE_DIR/.vscode/c_cpp_properties.json"
  [[ -f "$cpp_json" ]] || return 0

  prepare_build_dir false

  if [[ "$BUILD_DIR" == "$SOURCE_DIR/"* ]]; then
    rel_path="${BUILD_DIR#"$SOURCE_DIR"/}"
    compile_commands_path="\${workspaceFolder}/${rel_path}/compile_commands.json"
  else
    compile_commands_path="${BUILD_DIR}/compile_commands.json"
  fi

#   cp -f "$cpp_json" "${cpp_json}.bak"
  escaped="${compile_commands_path//\//\\/}"
  sed -E "s/(\"compileCommands\"[[:space:]]*:[[:space:]]*\")[^\"]*(\")/\1${escaped}\2/g" \
    "$cpp_json" > "${cpp_json}.tmp"
  mv "${cpp_json}.tmp" "$cpp_json"
  log_info "Updated .vscode/c_cpp_properties.json compileCommands -> ${compile_commands_path}"
}

update_clangd_config() {
  local path="$SOURCE_DIR/.clangd" directory tmp='' input missing=false last_newline=true
  prepare_build_dir false
  if [[ "$BUILD_DIR" == "$SOURCE_DIR" ]]; then
    directory='.'
  elif [[ "$SOURCE_DIR" == / && "$BUILD_DIR" == /* ]]; then
    directory="${BUILD_DIR#/}"
  elif [[ "$BUILD_DIR" == "$SOURCE_DIR/"* ]]; then
    directory="${BUILD_DIR#"$SOURCE_DIR"/}"
  else
    directory="$BUILD_DIR"
    if [[ "$OS_TYPE" == windows ]] && command -v cygpath >/dev/null 2>&1; then
      directory="$(cygpath -m "$directory")" || { log_warn "Failed to convert .clangd path"; return 0; }
    fi
  fi
  if [[ "$directory" == *$'\n'* || "$directory" == *$'\r'* || -L "$path" ]]; then
    log_warn "Failed to update .clangd: invalid path or symbolic link"
    return 0
  fi
  if [[ -e "$path" ]]; then
    if [[ ! -f "$path" || ! -r "$path" ]]; then
      log_warn "Failed to update .clangd: not a readable regular file"
      return 0
    fi
    if [[ -s "$path" && -n "$(tail -c 1 "$path")" ]]; then last_newline=false; fi
  else
    missing=true
  fi
  tmp="$(mktemp "$SOURCE_DIR/.clangd.XXXXXXXX")" || { log_warn "Failed to create .clangd temporary file"; return 0; }
  if [[ -e "$path" ]] && ! cp -p "$path" "$tmp"; then
    log_warn "Failed to preserve .clangd permissions"; rm -f "$tmp"; return 0
  fi
  input="$path"
  [[ "$missing" == false ]] || input=/dev/null
  # Recognize plain block mappings only; never guess at conditional or complex YAML.
  if ! CBUILD_CLANGD_DIR="$directory" CBUILD_CLANGD_MISSING="$missing" CBUILD_CLANGD_NEWLINE="$last_newline" awk '
    function fail(reason) {
      print "Cannot update .clangd: " reason > "/dev/stderr"
      exit 2
    }
    function indent(s) { match(s, /^ */); return RLENGTH }
    function suffix(s, q, c, j, tail) {
      q = substr(s, 1, 1)
      if (q == sq || q == "\"") {
        for (j = 2; j <= length(s); j++) {
          c = substr(s, j, 1)
          if (q == "\"" && c == "\\") { j++; continue }
          if (c != q) continue
          if (q == sq && substr(s, j + 1, 1) == sq) { j++; continue }
          tail = substr(s, j + 1)
          if (tail !~ /^ *(#.*)?$/) fail("unsupported CompilationDatabase scalar")
          return tail
        }
        fail("unsupported CompilationDatabase scalar")
      }
      if (q == "#") return " " s
      if (length(q) && index("[{&*!|>", q)) fail("CompilationDatabase must be a single-line scalar")
      if (match(s, / +#/)) return substr(s, RSTART)
      match(s, / *$/)
      return substr(s, RSTART)
    }
    { lines[NR] = $0 }
    END {
      sq = sprintf("%c", 39)
      directory = ENVIRON["CBUILD_CLANGD_DIR"]
      gsub(sq, sq sq, directory)
      value = sq directory sq
      n = NR
      if (ENVIRON["CBUILD_CLANGD_MISSING"] == "true") {
        print "CompileFlags:"
        print "  CompilationDatabase: " value
        print ""
        print "Completion:"
        print "  # 可选值：true（包含不可见作用域的补全）、false（仅当前可见作用域）。"
        print "  AllScopes: false"
        print "  # 可选值：IWYU（补全时按需插入头文件）、Never（不自动插入）。"
        print "  HeaderInsertion: Never"
      } else {
        block_end = n + 1
        insert_at = 1
        for (i = 1; i <= n; i++) {
          raw = lines[i]
          if (index(raw, "\r")) fail("expected LF-delimited text")
          if (raw ~ /^ *\t/) fail("tab indentation is not supported")
          if (raw ~ /^ *(#.*)?$/) continue
          if (raw ~ /^ /) {
            seen = 1
            if (block_start && block_end == n + 1) {
              width = indent(raw)
              if (!child_indent || width < child_indent) child_indent = width
            }
            continue
          }
          if (raw ~ /^--- *(#.*)?$/) {
            if (seen) fail("multiple YAML documents are not supported")
            seen = 1
            insert_at = i + 1
            continue
          }
          seen = 1
          if (!match(raw, /^[A-Za-z_][A-Za-z_0-9.-]* *:( |$)/)) fail("expected plain top-level YAML keys")
          key = substr(raw, 1, RLENGTH)
          rest = substr(raw, RLENGTH + 1)
          sub(/ *: *$/, "", key)
          if (key == "If") fail("conditional YAML configuration is not supported")
          if (block_start && block_end == n + 1) block_end = i
          if (key == "CompileFlags") {
            if (block_start) fail("duplicate CompileFlags blocks")
            if (rest !~ /^ *(#.*)?$/) fail("CompileFlags must be a block mapping")
            block_start = i
          }
        }
        if (block_start) {
          if (!child_indent) child_indent = 2
          for (i = block_start + 1; i < block_end; i++) {
            raw = lines[i]
            if (raw ~ /^ *(#.*)?$/) continue
            width = indent(raw)
            if (after_target) {
              if (width > child_indent) fail("multiline CompilationDatabase is not supported")
              after_target = 0
            }
            if (width != child_indent) continue
            if (raw !~ /^ +[A-Za-z_][A-Za-z_0-9.-]* *:( |$)/) fail("CompileFlags must contain plain mapping keys")
            if (raw ~ /^ +CompilationDatabase *:( |$)/) {
              if (target) fail("duplicate CompilationDatabase keys")
              target = i
              after_target = 1
            }
          }
          if (target) {
            match(lines[target], /^ +CompilationDatabase *:( |$) */)
            prefix = substr(lines[target], 1, RLENGTH)
            scalar = substr(lines[target], RLENGTH + 1)
            if (substr(prefix, length(prefix), 1) != " ") prefix = prefix " "
            lines[target] = prefix value suffix(scalar)
          }
        }
        for (i = 1; i <= n + 1; i++) {
          if (!block_start && i == insert_at) {
            print "CompileFlags:"
            print "  CompilationDatabase: " value
            if (i <= n) print ""
          }
          if (block_start && !target && i == block_start + 1)
            print sprintf("%*s", child_indent, "") "CompilationDatabase: " value
          if (i <= n) {
            printf "%s", lines[i]
            if (i < n || ENVIRON["CBUILD_CLANGD_NEWLINE"] == "true" ||
                (block_start && !target && i == block_start) ||
                (!block_start && i == insert_at - 1)) printf "\n"
          }
        }
      }
    }
  ' "$input" > "$tmp"; then
    log_warn "Failed to update .clangd; original file preserved"; rm -f "$tmp"; return 0
  fi
  if [[ -e "$path" ]] && cmp -s "$path" "$tmp"; then
    rm -f "$tmp"
  elif ! mv -f "$tmp" "$path"; then
    log_warn "Failed to replace .clangd"; rm -f "$tmp"
  else
    log_info "Updated .clangd CompilationDatabase"
  fi
}

detect_cmake_version() {
  local version
  version="$(cmake --version 2>/dev/null)" || version=""
  cmake_major=0
  cmake_minor=0
  if [[ "$version" =~ ([0-9]+)\.([0-9]+) ]]; then
    cmake_major="${BASH_REMATCH[1]}"
    cmake_minor="${BASH_REMATCH[2]}"
  fi
}

supports_file_api() {
  (( cmake_major > 3 || (cmake_major == 3 && cmake_minor >= 19) ))
}

# Keep the installed script self-contained. CMake 3.19+ can read JSON directly.
file_api_targets() (
  local reader index build_dir="$BUILD_DIR"
  # Standalone queries let cmake -P enforce the minimum version in one call.
  if [[ -n "$cmake_major" ]] && ! supports_file_api; then return 1; fi
  # Quote the directory separately so brackets in its name stay literal.
  local -a indexes=("$BUILD_DIR"/.cmake/api/v1/reply/index-*.json)
  (( ${#indexes[@]} )) || return 1
  index="${indexes[${#indexes[@]}-1]}"
  [[ -f "$index" ]] || return 1
  # Keep the caller's working directory so relative PATH entries resolve consistently.
  if [[ "$OS_TYPE" == windows && "$build_dir" == /* ]]; then
    build_dir="$(msvc_path "$build_dir")" || return 1
  fi
  reader="$(mktemp "${TMPDIR:-/tmp}/cb_api_XXXXXXXX")" || return 1
  trap 'rm -f "$reader" "$reader.out"' EXIT
  cat > "$reader" <<'CMAKE'
cmake_minimum_required(VERSION 3.19)
set(reply "${build_dir}/.cmake/api/v1/reply")
file(READ "${reply}/${index}" data)
string(JSON model GET "${data}" reply codemodel-v2 jsonFile)
file(READ "${reply}/${model}" data)
string(JSON count LENGTH "${data}" configurations)
math(EXPR last "${count} - 1")
foreach(i RANGE ${last})
  string(JSON name GET "${data}" configurations ${i} name)
  if(name STREQUAL config OR (count EQUAL 1 AND name STREQUAL ""))
    string(JSON targets GET "${data}" configurations ${i} targets)
    break()
  endif()
endforeach()
string(JSON count LENGTH "${targets}")
# Parsing the entire array with string(JSON) for each index is quadratic.
# Split flat codemodel references once, still decoding each object with CMake.
string(REGEX MATCHALL "[{][^{}]*[}]" refs "${targets}")
list(LENGTH refs ref_count)
if(NOT ref_count EQUAL count OR targets MATCHES "[{][^{}]*[{]")
  set(refs "")
  while(count GREATER 0)
    math(EXPR count "${count} - 1")
    string(JSON ref GET "${targets}" ${count})
    list(PREPEND refs "${ref}")
  endwhile()
endif()
set(executables "")
foreach(ref IN LISTS refs)
  if(NOT requested STREQUAL "" AND NOT default_only)
    string(JSON ref_name GET "${ref}" name)
    if(NOT ref_name STREQUAL requested)
      continue()
    endif()
  endif()
  string(JSON filename GET "${ref}" jsonFile)
  file(READ "${reply}/${filename}" target)
  string(JSON type GET "${target}" type)
  string(JSON name GET "${target}" name)
  if(DEFINED ref_name AND NOT name STREQUAL ref_name)
    message(FATAL_ERROR "Mismatched File API target")
  endif()
  string(JSON id GET "${target}" id)
  if(type STREQUAL "EXECUTABLE")
    string(JSON path GET "${target}" artifacts 0 path)
    if(path STREQUAL "")
      message(FATAL_ERROR "Missing executable path")
    endif()
    set("row_${id}" "${name}\t${path}\n")
    list(APPEND executables "${id}")
  elseif(name STREQUAL "ALL_BUILD" AND type STREQUAL "UTILITY")
    set(root "${id}")
  endif()
  if(DEFINED ref_name)
    break()
  endif()
  if(default_only)
    string(JSON n ERROR_VARIABLE error LENGTH "${target}" dependencies)
    while(n GREATER 0)
      math(EXPR n "${n} - 1")
      string(JSON dep GET "${target}" dependencies ${n} id)
      list(APPEND "deps_${id}" "${dep}")
    endwhile()
  endif()
endforeach()
set(mode api)
if(default_only AND DEFINED root)
  set(queue "${root}")
  while(queue)
    list(POP_BACK queue id)
    if(NOT DEFINED "included_${id}")
      set("included_${id}" TRUE)
      list(APPEND queue ${deps_${id}})
    endif()
  endwhile()
elseif(default_only AND (EXISTS "${build_dir}/build.ninja" OR EXISTS "${build_dir}/CMakeFiles/Makefile2"))
  set(mode rules)
endif()
set(rows "${mode}\n")
foreach(id IN LISTS executables)
  if(NOT default_only OR NOT DEFINED root OR DEFINED "included_${id}")
    string(APPEND rows "${row_${id}}")
  endif()
endforeach()
file(WRITE "${CMAKE_SCRIPT_MODE_FILE}.out" "${rows}")
CMAKE
  cmake "-Dbuild_dir=$build_dir" "-Dindex=${index##*/}" "-Dconfig=$BUILD_TYPE" "-Ddefault_only=$1" \
    "-Drequested=${2:-}" -P "$reader" 2>/dev/null || return 1
  tr -d '\r' < "$reader.out"
)

exec_targets() {
  local target="${1:-}" default_only="${2:-0}" rows mode name path normalized
  if ! rows="$(file_api_targets "$default_only" "$target")"; then
    rule_targets "$target" "$default_only"
    return
  fi
  local -A paths=()
  {
    read -r mode
    while IFS=$'\t' read -r name path; do
      [[ -n "$name" && ( -z "$target" || "$target" == "$name" ) ]] || continue
      if [[ "$path" != /* ]] && ! is_windows_abs_path "$path"; then path="$BUILD_DIR/$path"; fi
      normalize_path "$path" normalized
      if [[ "$mode" == rules ]]; then
        paths["$name"]="$normalized"
      else
        printf '%s\t%s\n' "$name" "$normalized"
      fi
    done
  } <<< "$rows"
  if [[ "$mode" == rules ]]; then
    # The codemodel omits the native all target. Keep its membership and order.
    while IFS=$'\t' read -r name path; do
      [[ -n "${paths[$name]:-}" ]] || continue
      printf '%s\t%s\n' "$name" "${paths[$name]}"
      unset 'paths[$name]'
    done < <(rule_targets "" 1)
  fi
}

# Read generated rules in build order. Keep target names separate from
# filenames: Ninja encodes punctuation in rule IDs and OUTPUT_NAME can differ.
rule_targets() {
  local rules mode name path normalized
  local -a extra_rules=()
  if [[ -f "$BUILD_DIR/build.ninja" ]]; then
    mode=ninja
    rules=build.ninja
    if [[ -f "$BUILD_DIR/CMakeFiles/impl-$BUILD_TYPE.ninja" ]]; then
      rules="CMakeFiles/impl-$BUILD_TYPE.ninja"
      if [[ "${2:-0}" == 1 && -f "$BUILD_DIR/CMakeFiles/common.ninja" ]]; then
        extra_rules+=(CMakeFiles/common.ninja)
      fi
    fi
  elif [[ -f "$BUILD_DIR/CMakeFiles/Makefile2" ]]; then
    mode=make
    rules=CMakeFiles/Makefile2
  else
    if [[ -f "$BUILD_DIR/CMakeCache.txt" ]]; then
      log_warn "No usable File API reply or Ninja/Makefiles rules. Run -g again."
    else
      log_warn "Build directory is not configured. Run -g first."
    fi
    return 1
  fi

  while IFS=$'\t' read -r name path; do
    path="${path//\\//}"
    if [[ "$path" != /* ]] && ! is_windows_abs_path "$path"; then
      path="$BUILD_DIR/$path"
    fi
    normalize_path "$path" normalized
    printf '%s\t%s\n' "$name" "$normalized"
  done < <(
    cd "$BUILD_DIR" || exit 1
    awk -v mode="$mode" -v target="${1:-}" -v default_only="${2:-0}" -v config="$BUILD_TYPE" '
      function record(name, path, key) {
        if (target != "" && ("@" name) != ("@" target)) return
        names[++count] = name
        paths[count] = path
        keys[count] = key
      }
      # Protect Ninja escaped spaces before splitting the dependency list.
      function ninja_edges(out, rule, outputs, inputs, n, m, i, j, key) {
        gsub(/\$ /, "\t", out)
        gsub(/\$ /, "\t", rule)
        n = split(out, outputs, / +/)
        m = split(rule, inputs, / +/)
        for (j = 2; j <= m; j++) gsub(/\t/, "$ ", inputs[j])
        for (i = 1; i <= n; i++) {
          key = outputs[i]
          if (key == "|") continue
          gsub(/\t/, "$ ", key)
          size[key] = 0
          for (j = 2; j <= m; j++) {
            if (inputs[j] !~ /^(\||\|\||\|@)$/) deps[key,++size[key]] = inputs[j]
          }
        }
      }
      function include_group(key, i) {
        if (included[key]) return
        included[key] = 1
        for (i = 1; i <= size[key]; i++) include_group(deps[key,i])
      }
      function make_path(s) {
        sub(/^[[:space:]]*"/, "", s); sub(/"$/, "", s)
        gsub(/\\ /, " ", s); gsub(/\\#/, "#", s); gsub(/\$\$/, "$", s)
        gsub(/\\/, "/", s)
        return s
      }
      { sub(/\r$/, "") }
      mode == "ninja" {
        if (sub(/^# Link build statements for EXECUTABLE target /, "")) {
          name = $0
        } else if (sub(/^build +/, "")) {
          pos = index($0, ": ")
          if (!pos) next
          out = substr($0, 1, pos - 1)
          rule = substr($0, pos + 2)
          if (default_only) ninja_edges(out, rule)
          if (name != "" && rule ~ /^[[:alnum:]_]+_EXECUTABLE_LINKER/) {
            match(out, /^(\$[ $:]|[^ ])+/)
            key = substr(out, 1, RLENGTH)
            path = key
            gsub(/\$ /, " ", path); gsub(/\$:/, ":", path); gsub(/\$\$/, "$", path)
            record(name, path, key)
            name = ""
          }
        }
        next
      }
      /all:/ {
        pos = index($0, ":")
        key = make_path(substr($0, 1, pos - 1))
        if (key !~ /(^|\/)all$/) next
        dep = substr($0, pos + 1)
        sub(/^ +/, "", dep)
        if (!(key in size)) size[key] = 0
        if (dep != "") deps[key,++size[key]] = make_path(dep)
        if (key !~ /\.dir\/all$/ || seen[key]++) next
        dir = substr(key, 1, length(key) - 4)
        name = dir
        sub(/^.*\//, "", name); sub(/\.dir$/, "", name)
        file = dir "/build.make"
        executable = 0
        while ((getline line < file) > 0) {
          if (line ~ /Linking [[:alnum:]_]+ executable | -E vs_link_exe /) executable = 1
          if (sub(/^.*\.dir[\\\/]build:[[:space:]]+/, "", line)) {
            sub(/\r$/, "", line)
            # CMAKE_RULE_MESSAGES=OFF omits the Linking message.
            if (!executable) {
              link = dir "/link.txt"
              if ((getline command < link) > 0)
                executable = command ~ / -o / && command !~ /(^|[[:space:]])-(shared|dynamiclib|bundle)([[:space:]]|$)/
              close(link)
            }
            if (executable) record(name, make_path(line), key)
            break
          }
        }
        close(file)
      }
      END {
        root = ("all" in size) ? "all" : "all$:" config
        if (default_only) include_group(root)
        for (i = 1; i <= count; i++)
          if (!default_only || included[keys[i]]) print names[i] "\t" paths[i]
      }
    ' "$rules" "${extra_rules[@]}"
  )
}

get_exec_path() {
  local rows name path default_only=0
  if [[ -z "${1:-}" ]]; then default_only=1; fi
  rows="$(exec_targets "${1:-}" "$default_only")" || return 1
  IFS=$'\t' read -r name path <<< "$rows"
  printf '%s' "$path"
}

# Convert display paths in one cygpath process. Keep original paths for file
# checks and workspace-relative launch.json updates.
print_execs() {
  local mode="$1" name path i
  local -a names=() paths=() converted=()
  while IFS=$'\t' read -r name path; do
    [[ -n "$path" ]] || continue
    if [[ "$mode" == build ]]; then
      [[ -f "$path" ]] || continue
      if (( ${#paths[@]} == 0 )) && has_vscode_launch; then
        update_vscode_launch "$path"
      fi
    fi
    names+=("$name")
    paths+=("$path")
  done
  (( ${#paths[@]} )) || return 0

  if [[ "$OS_TYPE" == windows ]] && command -v cygpath >/dev/null 2>&1; then
    mapfile -t converted < <(printf '%s\n' "${paths[@]}" | cygpath -m -f -)
    if (( ${#converted[@]} == ${#paths[@]} )); then paths=("${converted[@]}"); fi
  fi
  for i in "${!paths[@]}"; do
    if [[ "$mode" == build ]]; then
      log_info "exec: ${paths[i]}"
    else
      printf '  - %s -> %s\n' "${names[i]}" "${paths[i]}"
    fi
  done
}

list_execs() {
  local rows
  rows="$(exec_targets)" || return 1
  if [[ -z "$rows" ]]; then
    log_warn "No executable targets found"
    return 1
  fi
  log_info "Available executable targets:"
  print_execs list <<< "$rows"
}

update_vscode_launch() {
  local launch_json rel_path program_path escaped
  launch_json="$SOURCE_DIR/.vscode/launch.json"
  [[ -f "$launch_json" ]] || return 0

  prepare_build_dir false

  local exe_path="${1:-}"
  if [[ -z "$exe_path" ]]; then exe_path="$(get_exec_path)" || return 0; fi

  if [[ -z "$exe_path" ]]; then
    log_warn "Cannot find executable path, skipping launch.json update"
    return 0
  fi

  exe_path="${exe_path//\\//}"
  if [[ "$OS_TYPE" == "windows" ]]; then
    exe_path="${exe_path%.[eE][xX][eE]}"
  fi
  if [[ "$exe_path" == "$SOURCE_DIR/"* ]]; then
    rel_path="${exe_path#"$SOURCE_DIR"/}"
    program_path="\${workspaceFolder}/${rel_path}"
  else
    program_path="${exe_path}"
  fi

#   cp -f "$launch_json" "${launch_json}.bak"
  escaped="${program_path//&/\\&}"
  escaped="${escaped//\//\\/}"
  sed -E "s/(\"program\"[[:space:]]*:[[:space:]]*\")[^\"]*(\")/\1${escaped}\2/g" \
    "$launch_json" > "${launch_json}.tmp"
  mv "${launch_json}.tmp" "$launch_json"
  log_info "Updated .vscode/launch.json program -> ${program_path}"
}

has_vscode_launch() {
  [[ -f "$SOURCE_DIR/.vscode/launch.json" ]]
}

print_help() {
  cat <<'EOF'
Usage: cb.sh [options]
Options:
  -h, --help                     显示帮助 / Show this help
  -t | --type [Debug|Release]    切换编译类型 (Debug/Release)，保存到 cb.conf
                                 / Toggle or set build type, saves to cb.conf
  --conan-profile | --conan-profle  按配置的编译器生成/覆盖 profile / Generate the compiler's profile
  --conan [<type>]               使用 Conan 构建依赖库 / Build Conan dependencies
  -g | --generate [<type>]       运行 CMake 配置 / Run CMake configure only
  -D<name>=<value>               传递 CMake 定义（仅与 -g/--generate 一起使用）
  -D <name>=<value>              Pass a CMake definition (only with -g/--generate)
  -b | --build [<type>] [--target <target>]  构建项目 / Build the project
  -r | --run [<type>] [--target <target>]    按 CMake 目标运行 / Run executable target
  -c | --clean [<type>]          清理构建目录 / Clean build directory
  --list-execs                   列出可执行目标及路径 / List executable targets and paths
  -V | --version                 显示版本 / Show version
EOF
}

parse_args() {
  local args=("$@")
  local i=0 arg next type_changed="false" action=""

  # Check before -t can write configuration or editor files.
  for arg in "$@"; do
    case "$arg" in
    --conan-profile|--conan-profle|--conan|-g|--generate|-b|--build|-r|--run|-c|--clean|--list-execs)
      if [[ -n "$action" ]]; then
        log_err "Only one action is allowed: $action and $arg"
        exit 1
      fi
      action="$arg"
      ;;
    esac
  done

  while (( i < ${#args[@]} )); do
    arg="${args[i]}"
    case "$arg" in
    -h|--help)
      print_help
      exit 0
      ;;
    -t|--type)
      if (( i + 1 < ${#args[@]} )) && [[ "${args[i+1]}" != -* ]]; then
        next="${args[i+1]}"
        next="${next^}"
        if ! is_build_type "$next"; then
          log_err "Invalid build type: $next, valid types are: Debug Release"
          exit 1
        fi
        i=$((i + 1))
        if [[ "$next" != "$BUILD_TYPE" ]]; then
          BUILD_TYPE="$next"
          save_build_type "$BUILD_TYPE"
          if has_vscode_launch; then
            update_vscode_launch
          fi
          update_cpp_properties
          update_clangd_config
          log_info "The build type has been switched to: $BUILD_TYPE"
          type_changed="true"
        else
          log_info "The build type is already: $BUILD_TYPE"
        fi
      else
        if [[ "$BUILD_TYPE" == "Release" ]]; then
          BUILD_TYPE="Debug"
        else
          BUILD_TYPE="Release"
        fi
        save_build_type "$BUILD_TYPE"
        if has_vscode_launch; then
          update_vscode_launch
        fi
        update_cpp_properties
        update_clangd_config
        log_info "The build type has been switched to: $BUILD_TYPE"
        type_changed="true"
      fi
      ;;
    --conan-profile|--conan-profle)
      SHOULD_CONAN_PROFILE="true"
      ;;
    --conan)
      SHOULD_CONAN_BUILD="true"
      if (( i + 1 < ${#args[@]} )) && [[ "${args[i+1]}" != -* ]]; then
        type="${args[i+1]^}"
        if is_build_type "$type"; then
          BUILD_TYPE="$type"
          i=$((i + 1))
        fi
      fi
      ;;
    -g|--generate)
      SHOULD_CONFIGURE="true"
      if (( i + 1 < ${#args[@]} )) && [[ "${args[i+1]}" != -* ]]; then
        type="${args[i+1]^}"
        if is_build_type "$type"; then
          BUILD_TYPE="$type"
          i=$((i + 1))
        fi
      fi
      ;;
    -D)
      if (( i + 1 >= ${#args[@]} )) || [[ -z "${args[i+1]}" ]]; then
        log_err "-D requires a definition, for example: -DMY_OPTION=ON"
        exit 1
      fi
      CMAKE_DEFINE_ARGS+=("-D${args[i+1]}")
      i=$((i + 1))
      ;;
    -D?*)
      CMAKE_DEFINE_ARGS+=("$arg")
      ;;
    -b|--build|-r|--run)
      if [[ "$arg" == -b || "$arg" == --build ]]; then
        SHOULD_BUILD="true"
      else
        SHOULD_RUN="true"
      fi
      next="${args[i+1]:-}"
      next="${next,,}"
      if is_build_type "${next^}"; then
        BUILD_TYPE="${next^}"
        i=$((i + 1))
      fi
      if [[ "${args[i+1]:-}" == "--target" ]]; then
        next="${args[i+2]:-}"
        if [[ -z "${next//[[:space:]]/}" || "$next" == -* ]]; then
          log_err "--target requires a CMake target name"
          exit 1
        fi
        if [[ "$arg" == -b || "$arg" == --build ]]; then
          BUILD_TARGET="$next"
        else
          RUN_TARGET="$next"
        fi
        i=$((i + 2))
      fi
      if (( i + 1 < ${#args[@]} )) && [[ "${args[i+1]}" != -* ]]; then
        log_err "$arg: use --target <name> to specify a target"
        exit 1
      fi
      ;;
    --list-execs)
      SHOULD_LIST_EXECS="true"
      ;;
    -c|--clean)
      SHOULD_CLEAN="true"
      if (( i + 1 < ${#args[@]} )) && [[ "${args[i+1]}" != -* ]]; then
        type="${args[i+1]^}"
        if is_build_type "$type"; then
          BUILD_TYPE="$type"
          i=$((i + 1))
        fi
      fi
      ;;
    *)
      log_err "Unknown option: $arg"
      exit 1
      ;;
    esac
    i=$((i + 1))
  done

  if (( ${#CMAKE_DEFINE_ARGS[@]} > 0 )) && [[ "$SHOULD_CONFIGURE" != "true" ]]; then
    log_err "CMake definitions (-D...) are only valid together with -g or --generate"
    exit 1
  fi

  if [[ "$type_changed" == "true" && -z "$action" ]]; then
    EXIT_AFTER_TYPE_CHANGE="true"
  fi
}

compiler_profile_buildenv() {
  local -x PATH="${CMAKE_RUN_PATH_PREFIX}${CMAKE_RUN_PATH_PREFIX:+:}$PATH"
  local directory base prefix="" tool query candidate nearby found
  local -a candidates=()
  directory="$(dirname "$C_COMPILER")"
  base="$(basename "$C_COMPILER")"
  if [[ "$base" =~ ^(.*-)?(gcc|g\+\+|clang|clang\+\+)(-[0-9]+(\.[0-9]+)*)?(\.exe)?$ ]]; then
    prefix="${BASH_REMATCH[1]}"
  fi
  COMPILER_BUILDENV=("CC=${C_COMPILER//\\//}" "CXX=${CXX_COMPILER//\\//}")
  # Leave LD to the build system (some projects expect the compiler driver, not ld).
  # for tool in ar as ld nm ranlib strip objcopy objdump; do
  for tool in ar as nm ranlib strip objcopy objdump; do
    query="$("$C_COMPILER" "-print-prog-name=$tool" 2>/dev/null || true)"
    candidates=()
    if [[ -n "$query" && ( "$query" != "$tool" || -z "$prefix" ) ]]; then
      candidates+=("$query")
    fi
    candidates+=("${prefix}${tool}")
    found=""
    for candidate in "${candidates[@]}"; do
      nearby="$candidate"
      if [[ "$candidate" != /* ]] && ! is_windows_abs_path "$candidate"; then
        nearby="$directory/$candidate"
      fi
      if [[ -x "$nearby" && ! -d "$nearby" ]]; then
        found="$(normalize_path "$nearby")"
        break
      fi
      if [[ "$candidate" != *'/'* && "$candidate" != *'\\'* ]]; then
        found="$(type -P "$candidate" || true)"
        [[ -z "$found" ]] || break
      fi
    done
    if [[ -n "$found" ]]; then
      COMPILER_BUILDENV+=("${tool^^}=${found//\\//}")
    else
      log_warn "Toolchain tool not found, omitted from profile: ${tool^^}"
    fi
  done
  COMPILER_SYSROOT="$("$C_COMPILER" -print-sysroot 2>/dev/null || true)"
  if [[ -n "$COMPILER_SYSROOT" ]]; then
    if [[ "$COMPILER_SYSROOT" != /* ]] && ! is_windows_abs_path "$COMPILER_SYSROOT"; then
      COMPILER_SYSROOT="$directory/$COMPILER_SYSROOT"
    fi
    COMPILER_SYSROOT="$(normalize_path "$COMPILER_SYSROOT")"
    if [[ ! -d "$COMPILER_SYSROOT" ]]; then
      log_err "Compiler sysroot directory not found: $COMPILER_SYSROOT"
      return 1
    fi
    COMPILER_BUILDENV+=("SYSROOT=${COMPILER_SYSROOT//\\//}")
  fi
}

use_target_profile() {
  [[ "$COMPILER_TYPE" == zig || -n "$TARGET_TRIPLE" ]] && return 0
  # Conan detect can assign MSVC runtime settings to LLVM-MinGW.
  [[ "$OS_TYPE" == windows && -n "$CONFIG_COMPILER" && "$COMPILER_TYPE" == clang++ ]] || return 1
  local machine
  machine="$("$C_COMPILER" -dumpmachine)" || return 1
  [[ "$machine" == *windows-gnu* || "$machine" == *mingw32* ]]
}

conan_profile_names() {
  local check_pair="${1:-false}" version family cxx_version
  local -a args=()
  host="${CONAN_HOST:-$CONAN_BUILD}"
  [[ "$COMPILER_TYPE" != zig ]] || check_pair=false
  if [[ -z "$host" || "$check_pair" == true ]]; then
    local -x PATH="${CMAKE_RUN_PATH_PREFIX}${CMAKE_RUN_PATH_PREFIX:+:}$PATH"
    case "$COMPILER_TYPE" in
      zig) family=zig-clang; args=(cc -dumpversion) ;;
      gcc|g++) family=gcc; args=(-dumpfullversion -dumpversion) ;;
      *) family=clang; args=(-dumpversion) ;;
    esac
    version="$("$C_COMPILER" "${args[@]}")" || return 1
    version="${version%$'\r'}"
    if [[ "$check_pair" == true ]]; then
      cxx_version="$("$CXX_COMPILER" "${args[@]}")" || return 1
      cxx_version="${cxx_version%$'\r'}"
      if [[ "${version%%.*}" != "${cxx_version%%.*}" ]]; then
        log_err "Configured C/C++ compiler versions differ: ${version%%.*} vs ${cxx_version%%.*}"
        return 1
      fi
    fi
    [[ -n "$host" ]] || host="$family-${version%%.*}${TARGET_TRIPLE:+-$TARGET_TRIPLE}"
  fi
  build="${CONAN_BUILD:-$host}"
}

conan_target_arch() {
  local machine="$1" arch="${1%%-*}"
  case "$arch" in
    aarch64|arm64) arch=armv8 ;;
    amd64) arch=x86_64 ;;
    i[3-6]86) arch=x86 ;;
    powerpc64le) arch=ppc64le ;;
    powerpc64) arch=ppc64 ;;
    armv7*) arch=armv7; [[ "$machine" != *hf ]] || arch=armv7hf ;;
  esac
  printf '%s' "$arch"
}

render_target_profile() {
  local triple="$1" machine arch system="" macros major cppstd libcxx cc cxx bin tool exe=""
  local -a cargs=() cppargs=()
  if [[ "$COMPILER_TYPE" == zig ]]; then
    cargs=(cc)
    cppargs=(c++)
    if [[ -n "$triple" ]]; then
      cargs+=(-target "$triple")
      cppargs+=(-target "$triple")
    fi
  elif [[ -n "$triple" ]]; then
    cargs=("--target=$triple")
    cppargs=("--target=$triple")
  fi
  # Probe the actual target headers, not Conan's build-machine defaults.
  machine="$("$C_COMPILER" "${cargs[@]}" -dumpmachine)" || return 1
  machine="${machine%$'\r'}"
  arch="$(conan_target_arch "$machine")"
  case "-$machine-" in
    *-android*-*) ;;
    *-windows-*|*-mingw32-*) system=Windows ;;
    *-linux-*) system=Linux ;;
    *-darwin*-*|*-macos*-*) system=Macos ;;
    *-freebsd*-*) system=FreeBSD ;;
  esac
  if [[ -z "$system" ]]; then
    log_err "Cannot infer Conan settings for $machine; set [conan] build and host explicitly"
    return 1
  fi
  macros="$("$CXX_COMPILER" "${cppargs[@]}" -dM -E -x c++ - <<< '#include <cstddef>')" || return 1
  macros="${macros//$'\r'/}"
  if [[ "$macros" == *'#define __ARM_ARCH 7'* ]]; then
    arch=armv7
    [[ "$macros" != *'#define __ARM_PCS_VFP 1'* ]] || arch=armv7hf
  fi
  if [[ "$macros" == *'#define _LIBCPP_VERSION '* ]]; then
    libcxx="libc++"
  elif [[ "$macros" == *'#define __GLIBCXX__ '* ]]; then
    libcxx="libstdc++"
    [[ "$macros" != *'#define _GLIBCXX_USE_CXX11_ABI 1'* ]] || libcxx="libstdc++11"
  else
    log_err "Unknown C++ library for $machine; set [conan] build and host explicitly"
    return 1
  fi
  major="$(awk '$2=="__clang_major__" {print $3}' <<< "$macros")"
  case "$(awk '$2=="__cplusplus" {print $3}' <<< "$macros")" in
    199711L) cppstd=98 ;; 201103L) cppstd=11 ;; 201402L) cppstd=14 ;;
    201703L) cppstd=17 ;; 202002L) cppstd=20 ;; 202302L) cppstd=23 ;;
    *) cppstd="" ;;
  esac
  if [[ -z "$major" || -z "$cppstd" ]]; then
    log_err "Cannot detect Clang version or C++ standard for $machine"
    return 1
  fi

  cc="$(cmake_path "$C_COMPILER")"
  cxx="$(cmake_path "$CXX_COMPILER")"
  bin="${cc%/*}"
  [[ "$OS_TYPE" != windows ]] || exe=".exe"
  [[ "$cc" != *" "* ]] || cc="\"$cc\""
  [[ "$cxx" != *" "* ]] || cxx="\"$cxx\""
  printf '[settings]\nos=%s\narch=%s\nbuild_type=Release\n' "$system" "$arch"
  printf 'compiler=clang\ncompiler.version=%s\ncompiler.libcxx=%s\ncompiler.cppstd=%s\n' "$major" "$libcxx" "$cppstd"
  printf '\n[buildenv]\nCC=%s\nCXX=%s\n' "$cc${cargs[*]:+ ${cargs[*]}}" "$cxx${cppargs[*]:+ ${cppargs[*]}}"
  if [[ "$COMPILER_TYPE" == zig ]]; then
    printf 'AR=%s ar\nRANLIB=%s ranlib\n' "$cc" "$cc"
    # Escape the quoted driver path for both CMake and the Conan dictionary.
    local archive="$cc"
    [[ "$cc" != \"* ]] || archive='\\\"'"${cc:1:${#cc}-2}"'\\\"'
    archive+=" ar rcs <TARGET> <LINK_FLAGS> <OBJECTS>"
    printf '\n[conf]\n!&:tools.cmake.cmaketoolchain:extra_variables*={"CMAKE_C_CREATE_STATIC_LIBRARY": "%s", "CMAKE_CXX_CREATE_STATIC_LIBRARY": "%s"}\n' "$archive" "$archive"
  else
    for tool in ar ranlib; do
      if [[ -x "$bin/llvm-$tool$exe" ]]; then
        printf '%s=%s\n' "${tool^^}" "$bin/llvm-$tool$exe"
      fi
    done
    printf 'PATH=+(path)%s\n' "$bin"
  fi
}

write_target_profile() (
  local home temporary
  home="$(conan config home)"
  home="${home%$'\r'}"
  home="${home//\\//}"
  mkdir -p "$home/profiles"
  temporary="$(mktemp "$home/profiles/.cb.XXXXXXXX")"
  trap 'rm -f -- "$temporary"' EXIT
  {
    if [[ -n "$TARGET_TRIPLE" && "$build" == "$host" ]]; then
      printf '%s\n' '{% if context == "build" %}'
      render_target_profile ""
      printf '%s\n' '{% else %}'
    fi
    render_target_profile "$TARGET_TRIPLE"
    if [[ -n "$TARGET_TRIPLE" && "$build" == "$host" ]]; then
      printf '%s\n' '{% endif %}'
    fi
  } > "$temporary"
  mv "$temporary" "$home/profiles/$host"
  log_info "Generated Conan profile: $host"
  [[ "$build" == "$host" ]] || log_info "Build profile left unchanged: $build"
)

generate_conan_profile() {
  local name="" build host path line entry directory cpp_directory separator=":"
  if msvc_enabled; then
    log_err "Automatic Conan profile generation does not support MSVC; use the default profile or set [conan] build/host"
    return 1
  fi
  if [[ -z "$CONFIG_COMPILER" ]]; then
    log_err "Set [compiler] compiler before generating a Conan profile"
    return 1
  fi
  conan_profile_names true || return 1
  if [[ "$OS_TYPE" == windows && "${build,,}" == "${host,,}" ]]; then
    build="$host"
  fi
  name="$host"
  if [[ ! "$name" =~ ^[A-Za-z0-9_.+-]+$ || "$name" == "." || "$name" == ".." ]]; then
    log_err "Invalid Conan profile name: $name"
    return 1
  fi
  if use_target_profile; then
    write_target_profile
    return
  fi
  compiler_profile_buildenv || return 1
  CC="$C_COMPILER" CXX="$CXX_COMPILER" PATH="${CMAKE_RUN_PATH_PREFIX}${CMAKE_RUN_PATH_PREFIX:+:}$PATH" \
    conan profile detect --name "$name" --force
  path="$(conan profile path "$name")"
  directory="$(dirname "$C_COMPILER")"
  cpp_directory="$(dirname "$CXX_COMPILER")"
  [[ "$OS_TYPE" != "windows" ]] || separator=";"
  {
    while IFS= read -r line || [[ -n "$line" ]]; do
      line="${line%$'\r'}"
      printf '%s\n' "$line"
    done < "$path"
    printf '\n[buildenv]\n'
    for entry in "${COMPILER_BUILDENV[@]}"; do
      printf '%s\n' "$entry"
    done
    printf 'PATH=+(path)%s' "${directory//\\//}"
    [[ "$cpp_directory" == "$directory" ]] || printf '%s%s' "$separator" "${cpp_directory//\\//}"
    printf '\n'
    if [[ -n "$COMPILER_SYSROOT" ]]; then
      printf '\n[conf]\ntools.build:sysroot=%s\n' "${COMPILER_SYSROOT//\\//}"
    fi
  } > "$path.tmp"
  mv "$path.tmp" "$path"
  log_info "Generated Conan profile: $name ($path)"
  log_info "Profile settings retain Conan's detected defaults; review os/arch/ABI and build/host profiles for cross compilation"
  if [[ -n "$build" && "$build" != "$name" ]]; then
    log_info "Build profile left unchanged: $build"
  fi
}

prepare_conan_profiles() {
  [[ "$CONAN_ENABLE" == "true" ]] || return 0
  [[ -f "$SOURCE_DIR/conanfile.txt" || -f "$SOURCE_DIR/conanfile.py" ]] || return 0
  local build host auto_build="false" auto_host="false"
  build="$(trim "$CONAN_BUILD")"
  host="$(trim "$CONAN_HOST")"
  [[ -n "$build" ]] || auto_build="true"
  [[ -n "$host" ]] || auto_host="true"
  if [[ -n "$CONFIG_COMPILER" ]] && ! msvc_enabled; then
    conan_profile_names || return 1
  fi
  CONAN_PROFILE_ARGS=()
  [[ -z "$build" ]] || CONAN_PROFILE_ARGS+=(--profile:build "$build")
  [[ -z "$host" ]] || CONAN_PROFILE_ARGS+=(--profile:host "$host")
  log_info "Conan config: $(display_path "$CONFIG_FILE") (script: $(display_path "$SCRIPT_DIR/cb.sh"))"
  local build_source="configured" host_source="configured"
  if [[ "$auto_build" == "true" ]]; then
    build_source="default"
    [[ -z "$build" ]] || build_source="auto"
  fi
  if [[ "$auto_host" == "true" ]]; then
    host_source="default"
    [[ -z "$host" ]] || host_source="auto"
  fi
  log_info "Conan profiles: build=${build:-default}, host=${host:-default}"
  log_info "Conan profile sources: build=$build_source, host=$host_source"
}

run_conan_install() {
  local conan_enabled="$CONAN_ENABLE"
  local conan_file_txt conan_file_py
  local cmd=() line key value

  [[ "$conan_enabled" == "true" ]] || return 0

  conan_file_txt="$SOURCE_DIR/conanfile.txt"
  conan_file_py="$SOURCE_DIR/conanfile.py"
  if [[ ! -f "$conan_file_txt" && ! -f "$conan_file_py" ]]; then
    return 0
  fi

  local source_dir="$SOURCE_DIR" build_dir="$BUILD_DIR"
  if msvc_enabled; then
    source_dir="$(msvc_path "$source_dir")"
    build_dir="$(msvc_path "$build_dir")"
  fi
  cmd=(conan install "$source_dir" -s "build_type=$BUILD_TYPE" --output-folder "$build_dir" --build=missing)

  local generator_conf="tools.cmake.cmaketoolchain:generator=$GENERATOR"
  cmd+=(-c:h "$generator_conf" -c:b "$generator_conf")
  cmd+=("${CONAN_PROFILE_ARGS[@]}")

  if [[ -f "$conan_file_txt" ]]; then
    local in_options="false"
    while IFS= read -r line || [[ -n "$line" ]]; do
      line="${line%$'\r'}"
      line="$(trim "$line")"
      [[ -z "$line" ]] && continue
      [[ "$line" =~ ^[[:space:]]*[#\;] ]] && continue
      if [[ "$line" =~ ^\[(.*)\]$ ]]; then
        if [[ "${BASH_REMATCH[1],,}" == "options" ]]; then
          in_options="true"
        else
          in_options="false"
        fi
        continue
      fi
      [[ "$in_options" == "true" ]] || continue
      if [[ "$line" == *"="* ]]; then
        key="$(trim "${line%%=*}")"
        value="$(trim "${line#*=}")"
        cmd+=(-o "${key}=${value}")
      fi
    done < "$conan_file_txt"
  fi

  log_info "$(cmd_array_to_cmdline "${cmd[@]}")"
  if msvc_enabled; then
    run_with_msvc_env "$(cmd_array_to_cmdline "${cmd[@]}")"
  else
    PATH="${CMAKE_RUN_PATH_PREFIX}${CMAKE_RUN_PATH_PREFIX:+:}$PATH" "${cmd[@]}"
  fi

  local toolchain_file
  toolchain_file="$(detect_toolchain_file)"
  if [[ -n "$toolchain_file" && -f "$toolchain_file" ]]; then
    patch_conan_toolchain "$toolchain_file"
    CMAKE_TOOLCHAIN_FILE="${toolchain_file//\\//}"
  fi
}

patch_conan_toolchain() {
  local toolchain_file="$1"
  [[ -n "$toolchain_file" && -f "$toolchain_file" ]] || return 0

  # cp -f "$toolchain_file" "${toolchain_file}.bak"
  sed -E \
    -e 's/^(set\(CMAKE_GENERATOR_(PLATFORM|TOOLSET).*FORCE\))/#\1/' \
    -e 's/^(message\(STATUS "Conan toolchain: CMAKE_GENERATOR_TOOLSET=.*"\))/#\1/' \
    -e 's/^(string\(APPEND CONAN_(CXX_FLAGS|C_FLAGS) " \/MP[0-9]+"\))/#\1/' \
    -e '/message\(FATAL_ERROR "The .CMakeToolchain./s/^/#/' \
    -e 's/(list\(PREPEND ([^ )]*))/list(INSERT \2 0/' \
    -e '/CMAKE_FIND_PACKAGE_PREFER_CONFIG/s/^/#/' \
    "$toolchain_file" > "${toolchain_file}.tmp"
  mv "${toolchain_file}.tmp" "$toolchain_file"

  # 同样 patch 同目录下 *Config.cmake 中的 CMake 版本检查
  local gen_dir
  gen_dir="$(dirname "$toolchain_file")"
  while IFS= read -r -d '' cfg; do
    if grep -q 'message(FATAL_ERROR.*CMakeDeps.*generator.*only works with CMake' "$cfg" 2>/dev/null; then
      sed -i '/message(FATAL_ERROR.*CMakeDeps.*generator.*only works with CMake/s/^/#/' "$cfg"
      log_info "Patched CMake version check in $(basename "$cfg")"
    fi
  done < <(find "$gen_dir" -maxdepth 1 -name '*Config.cmake' -print0 2>/dev/null)
}

cmake_path() {
  local path="$1"
  if [[ "$path" != /* ]] && ! is_windows_abs_path "$path"; then
    path="$(cd "$(dirname "$path")" && pwd -P)/$(basename "$path")"
  fi
  display_path "${path//\\//}"
}

get_vcpkg_toolchain_file() {
  local toolchain_file vcpkg_root
  if [[ -n "$VCPKG_TOOLCHAIN_FILE" ]]; then
    toolchain_file="$(resolve_config_path "$VCPKG_TOOLCHAIN_FILE")"
  else
    vcpkg_root="$VCPKG_ROOT"
    if [[ -z "$vcpkg_root" ]]; then
      vcpkg_root="$ENV_VCPKG_ROOT"
    fi
    if [[ -z "$vcpkg_root" ]]; then
      log_err "vcpkg is enabled but neither [vcpkg] toolchain_file/root nor VCPKG_ROOT is set"
      return 1
    fi
    vcpkg_root="$(resolve_config_path "$vcpkg_root")"
    toolchain_file="${vcpkg_root}/scripts/buildsystems/vcpkg.cmake"
  fi

  if [[ ! -f "$toolchain_file" ]]; then
    log_err "vcpkg toolchain file not found: $toolchain_file"
    return 1
  fi
  cmake_path "$toolchain_file"
}

get_custom_toolchain_file() {
  local custom_file
  [[ -n "$CBUILD_CUSTOM_TOOLCHAIN_FILE" ]] || return 0
  custom_file="$(resolve_config_path "$CBUILD_CUSTOM_TOOLCHAIN_FILE")"
  if [[ ! -f "$custom_file" ]]; then
    log_err "Custom toolchain file not found: $custom_file"
    return 1
  fi
  cmake_path "$custom_file"
}

write_compiler_toolchain() {
  local triple="$1"
  if [[ -n "$triple" ]]; then
    if [[ -n "$TARGET_SYSTEM" ]]; then
      printf 'set(CMAKE_SYSTEM_NAME %s)\n' "$TARGET_SYSTEM"
    fi
    printf 'set(CMAKE_SYSTEM_PROCESSOR %s)\n' "${triple%%-*}"
  fi
  if [[ "$COMPILER_TYPE" == zig ]]; then
    local target_args="${triple:+ -target $triple}"
    printf 'set(CMAKE_C_COMPILER_ARG1 "cc%s")\n' "$target_args"
    printf 'set(CMAKE_CXX_COMPILER_ARG1 "c++%s")\n' "$target_args"
    local zig lang
    zig="$(cmake_path "$C_COMPILER")"
    for lang in C CXX; do
      printf 'set(CMAKE_%s_CREATE_STATIC_LIBRARY [=["%s" ar rcs <TARGET> <LINK_FLAGS> <OBJECTS>]=])\n' "$lang" "$zig"
    done
  elif [[ -n "$triple" ]]; then
    printf 'set(CMAKE_C_COMPILER_TARGET %s)\n' "$triple"
    printf 'set(CMAKE_CXX_COMPILER_TARGET %s)\n' "$triple"
  fi
}

write_cbuild_toolchain() {
  local vcpkg_toolchain_file="$1"
  local conan_toolchain_file="$2"
  local custom_toolchain_file="$3"
  local toolchain_file="${BUILD_DIR}/cbuild_toolchain.cmake"

  {
    printf '%s\n' '# Generated by cbuild. Do not edit.'
    printf '%s\n' '# Edit the configured [toolchain] custom_file instead.'
    printf '\n'
    write_compiler_toolchain "$TARGET_TRIPLE"
    if [[ -n "$custom_toolchain_file" ]]; then
      printf '%s\n' '# User settings must be visible before vcpkg is initialized.'
      printf 'include("%s")\n\n' "$custom_toolchain_file"
    fi
    if [[ -n "$vcpkg_toolchain_file" ]]; then
      if [[ -n "$conan_toolchain_file" ]]; then
        printf 'set(VCPKG_CHAINLOAD_TOOLCHAIN_FILE "%s")\n\n' "$conan_toolchain_file"
      fi
      if [[ -n "$VCPKG_TRIPLET" ]]; then
        printf 'set(VCPKG_TARGET_TRIPLET "%s")\n\n' "$VCPKG_TRIPLET"
      fi
      printf 'include("%s")\n' "$vcpkg_toolchain_file"
    elif [[ -n "$conan_toolchain_file" ]]; then
      printf 'include("%s")\n' "$conan_toolchain_file"
    fi
  } > "${toolchain_file}.tmp"
  mv "${toolchain_file}.tmp" "$toolchain_file"
  CMAKE_TOOLCHAIN_FILE="$(cmake_path "$toolchain_file")"
  log_info "Generated cbuild toolchain: $CMAKE_TOOLCHAIN_FILE"
}

reset_cmake_cache_for_toolchain_change() {
  local cache_file="${BUILD_DIR}/CMakeCache.txt"
  local cache_line=""
  local cached_toolchain=""
  local desired_toolchain="${CMAKE_TOOLCHAIN_FILE:-}"
  local reset_required="false"

  [[ -f "$cache_file" ]] || return 0
  cache_line="$(grep -m1 '^CMAKE_TOOLCHAIN_FILE:[^=]*=' "$cache_file" || true)"

  if [[ -z "$cache_line" ]]; then
    [[ -n "$desired_toolchain" ]] && reset_required="true"
  elif [[ "$cache_line" == CMAKE_TOOLCHAIN_FILE:UNINITIALIZED=* ]]; then
    # CMake records a newly supplied toolchain this way when a previous cache
    # prevented it from being loaded during the initial configuration.
    reset_required="true"
  else
    cached_toolchain="${cache_line#*=}"
    cached_toolchain="$(cmake_path "$cached_toolchain")"
    [[ "$cached_toolchain" != "$desired_toolchain" ]] && reset_required="true"
  fi

  [[ "$reset_required" == "true" ]] || return 0

  log_info "Resetting stale CMake cache so the current toolchain can be loaded"
  rm -f "$cache_file"
  rm -rf "${BUILD_DIR}/CMakeFiles"
}

prepare_cmake_toolchain() {
  configure_cmake_target_system
  local conan_toolchain_file=""
  local vcpkg_toolchain_file=""
  local custom_toolchain_file=""

  CMAKE_TOOLCHAIN_FILE=""
  if [[ "$CONAN_ENABLE" == "true" && ( -f "$SOURCE_DIR/conanfile.txt" || -f "$SOURCE_DIR/conanfile.py" ) ]]; then
    conan_toolchain_file="$(detect_toolchain_file)"
    if [[ -n "$conan_toolchain_file" && -f "$conan_toolchain_file" ]]; then
      patch_conan_toolchain "$conan_toolchain_file"
      conan_toolchain_file="$(cmake_path "$conan_toolchain_file")"
    else
      conan_toolchain_file=""
    fi
  fi

  if [[ "$VCPKG_ENABLE" == "true" ]]; then
    vcpkg_toolchain_file="$(get_vcpkg_toolchain_file)" || exit 1
  fi
  custom_toolchain_file="$(get_custom_toolchain_file)" || exit 1

  if [[ "$COMPILER_TYPE" == zig || -n "$TARGET_TRIPLE" || -n "$vcpkg_toolchain_file" || -n "$custom_toolchain_file" ]]; then
    write_cbuild_toolchain "$vcpkg_toolchain_file" "$conan_toolchain_file" "$custom_toolchain_file"
  else
    CMAKE_TOOLCHAIN_FILE="$conan_toolchain_file"
  fi
  reset_cmake_cache_for_toolchain_change
}

detect_toolchain_file() {
  local toolchain_file=""
  if [[ -f "$BUILD_DIR/conan_toolchain.cmake" ]]; then
    toolchain_file="$BUILD_DIR/conan_toolchain.cmake"
  else
    toolchain_file="$(find "$BUILD_DIR" -type f -name conan_toolchain.cmake 2>/dev/null | head -n1 || true)"
  fi
  printf '%s' "$toolchain_file"
}

run_cmake_configure() {
  detect_cmake_version
  if supports_file_api; then
    local query="$BUILD_DIR/.cmake/api/v1/query"
    mkdir -p "$query"
    : >> "$query/codemodel-v2"
  fi
  if msvc_enabled; then
    local cmake_cmd source_dir build_dir
    source_dir="$(msvc_path "$SOURCE_DIR")"
    build_dir="$(msvc_path "$BUILD_DIR")"
    cmake_cmd="cmake -H\"${source_dir}\" -B\"${build_dir}\" -G \"${GENERATOR}\" -DCMAKE_BUILD_TYPE=${BUILD_TYPE}"
    if [[ -n "$CMAKE_TOOLCHAIN_FILE" ]]; then
      cmake_cmd+=" -DCMAKE_TOOLCHAIN_FILE:FILEPATH=\"${CMAKE_TOOLCHAIN_FILE}\""
    fi
    if (( ${#CMAKE_DEFINE_ARGS[@]} > 0 )); then
      cmake_cmd+=" $(cmd_array_to_cmdline "${CMAKE_DEFINE_ARGS[@]}")"
    fi
    run_with_msvc_env "$cmake_cmd"
    return 0
  fi

  local cmd=()
  cmd=(cmake -H"$SOURCE_DIR" -B"$BUILD_DIR" -G "$GENERATOR" "-DCMAKE_BUILD_TYPE=$BUILD_TYPE")
  if [[ ${#CMAKE_COMPILER_ARGS[@]} -gt 0 ]]; then
    cmd+=("${CMAKE_COMPILER_ARGS[@]}")
  fi
  if [[ -n "$CMAKE_TOOLCHAIN_FILE" ]]; then
    cmd+=("-DCMAKE_TOOLCHAIN_FILE:FILEPATH=$CMAKE_TOOLCHAIN_FILE")
  fi
  cmd+=("${CMAKE_DEFINE_ARGS[@]}")
  log_info "$(cmd_array_to_cmdline "${cmd[@]}")"
  if [[ -n "$CMAKE_RUN_PATH_PREFIX" ]]; then
    PATH="$CMAKE_RUN_PATH_PREFIX${PATH:+:$PATH}" "${cmd[@]}"
  else
    "${cmd[@]}"
  fi
}

run_cmake_build() {
  detect_cmake_version
  set_parallel_jobs
  # CMake --build -j flag requires CMake >= 3.12, use -- separator for older versions

  local build_dir="$BUILD_DIR"
  if msvc_enabled; then build_dir="$(msvc_path "$BUILD_DIR")"; fi
  local cmd=(cmake --build "$build_dir" --config "$BUILD_TYPE")
  if [[ -n "$BUILD_TARGET" ]]; then cmd+=(--target "$BUILD_TARGET"); fi
  if [[ "$GENERATOR" != "NMake Makefiles" ]]; then
    if (( cmake_major < 3 || (cmake_major == 3 && cmake_minor < 12) )); then
      cmd+=("--")
    fi
    cmd+=("-j$PARALLEL_JOBS")
  fi
  if msvc_enabled; then
    run_with_msvc_env "$(cmd_array_to_cmdline "${cmd[@]}")"
    return 0
  fi
  log_info "$(cmd_array_to_cmdline "${cmd[@]}")"
  if [[ -n "$CMAKE_RUN_PATH_PREFIX" ]]; then
    PATH="$CMAKE_RUN_PATH_PREFIX${PATH:+:$PATH}" "${cmd[@]}"
  else
    "${cmd[@]}"
  fi
}

run_application() {
  local exe_path
  exe_path="$(get_exec_path "$RUN_TARGET")" || exit 1
  if [[ -z "$exe_path" ]]; then
    log_err "Executable target not found: ${RUN_TARGET:-<default>}. Use --list-execs."
    exit 1
  fi
  if [[ ! -f "$exe_path" ]]; then
    log_err "The executable file: $(display_path "$exe_path") cannot be found."
    exit 1
  fi
  log_info "Running $(display_path "$exe_path")"
  "$exe_path"
}

clean_build() {
  prepare_build_dir false
  if [[ -d "$BUILD_DIR" ]]; then
    local source_real build_real
    source_real="$(cd "$SOURCE_DIR" && pwd -P)"
    build_real="$(cd "$BUILD_DIR" && pwd -P)"
    if [[ "$source_real" == "$build_real" || "$source_real" == "${build_real%/}/"* ]]; then
      log_err "Refusing to clean source directory or its ancestor: $(display_path "$BUILD_DIR")"
      return 1
    fi
    log_info "Cleaning $(display_path "$BUILD_DIR")"
    rm -rf "$BUILD_DIR"
  fi
  rm -f "$SOURCE_DIR/build/compile_commands.json"
}

set_parallel_jobs() {
  if [[ "${PARALLEL_JOBS_RAW,,}" == "auto" || -z "$PARALLEL_JOBS_RAW" ]]; then
    if command -v nproc >/dev/null 2>&1; then
      PARALLEL_JOBS="$(nproc)"
    elif [[ "$OS_TYPE" == "darwin" ]]; then
      PARALLEL_JOBS="$(sysctl -n hw.ncpu)"
    else
      PARALLEL_JOBS="1"
    fi
  else
    PARALLEL_JOBS="$PARALLEL_JOBS_RAW"
  fi
}

detect_existing_toolchain() {
  local toolchain_file
  toolchain_file="$(detect_toolchain_file)"
  if [[ -n "$toolchain_file" && -f "$toolchain_file" ]]; then
    patch_conan_toolchain "$toolchain_file"
    CMAKE_TOOLCHAIN_FILE="${toolchain_file//\\//}"
  fi
}

main() {
  if (($# == 0)); then
    printf 'Use -h for help.\n'
    exit 0
  fi

  local arg
  for arg in "$@"; do
    case "$arg" in
    -V|--version)
      local version
      if [[ ! -f "$SCRIPT_DIR/CB_VERSION" ]]; then
        log_err "CB_VERSION file not found: $(display_path "$SCRIPT_DIR/CB_VERSION")"
        exit 1
      fi
      version="$(< "$SCRIPT_DIR/CB_VERSION")"
      version="${version%$'\r'}"
      if [[ -z "$version" ]]; then
        log_err "Empty version in $(display_path "$SCRIPT_DIR/CB_VERSION")"
        exit 1
      fi
      printf 'cbuild %s\n' "$version"
      exit 0 ;;
    -h|--help) print_help; exit 0 ;;
    esac
  done

  load_config
  GENERATOR="$(resolve_generator "$GENERATOR")"
  prepare_cmake_compiler_env
  COMPILER_TYPE="$(get_compiler_type)"
  validate_target_triple

  parse_args "$@"

  if [[ "$EXIT_AFTER_TYPE_CHANGE" == "true" ]]; then
    exit 0
  fi

  if [[ "$SHOULD_CONAN_PROFILE" == "true" ]]; then
    generate_conan_profile
    exit 0
  fi
  if [[ "$SHOULD_CONAN_BUILD" == "true" ]]; then
    prepare_conan_profiles
  fi
  prepare_build_dir true

  if [[ "$SHOULD_CLEAN" == "true" ]]; then
    clean_build
    exit 0
  fi

  if [[ "$SHOULD_CONAN_BUILD" == "true" ]]; then
    run_conan_install
    rm -rf "$SOURCE_DIR/CMakeUserPresets.json"
    exit 0
  fi

  if [[ "$SHOULD_CONFIGURE" == "true" ]]; then
    prepare_cmake_toolchain
    run_cmake_configure
    if has_vscode_launch; then
      update_vscode_launch
    fi
    update_cpp_properties
    update_clangd_config
    exit 0
  fi

  if [[ "$SHOULD_BUILD" == "true" ]]; then
    if [[ ! -f "$BUILD_DIR/CMakeCache.txt" ]]; then
      log_err "Build directory is not configured: $(display_path "$BUILD_DIR"); run -g/--generate first"
      exit 1
    fi
    run_cmake_build

    local target="$BUILD_TARGET" default_only=0
    if [[ -z "$target" || "$target" == all || ( "$target" == ALL_BUILD && "$GENERATOR" == "Visual Studio "* ) ]]; then
      target=""; default_only=1
    fi
    print_execs build < <(exec_targets "$target" "$default_only")
    update_cpp_properties
    update_clangd_config
    exit 0
  fi

  if [[ "$SHOULD_RUN" == "true" ]]; then
    run_application
    exit 0
  fi

  if [[ "$SHOULD_LIST_EXECS" == "true" ]]; then
    list_execs
    exit 0
  fi

  printf 'Use -h for help.\n'
}

main "$@"
