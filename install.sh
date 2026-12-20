#!/bin/bash

set -euo pipefail

arg_path="$(pwd -P)"
if [[ "$arg_path" == /cygdrive/* ]]; then
    arg_path="$(cygpath -w "$arg_path")"
    arg_path="${arg_path//\\//}"
fi

mode="global"
install_variant="bash"
global_install_dir="${HOME}/.cbuild"
prefix_set="false"
assume_yes="false"
vscode_target_dir="$arg_path"
config_target_dir="$arg_path"
release=""
list_tags=false
source_name="github"
custom_base_url=""
raw_base_url=""
staging_dir=""

# A globally installed updater retains its own prefix, variant, and source.
# Read only known data fields; never source a manifest. Detection is based on
# the adjacent installation manifest, not on the script's filename.
script_parent=""
script_source="${BASH_SOURCE[0]:-}"
if [[ -n "$script_source" && -f "$script_source" ]]; then
    script_parent="$(cd "$(dirname "$script_source")" && pwd -P)"
fi
if [[ -n "$script_parent" && -f "$script_parent/.install.cfg" ]]; then
    global_install_dir="$script_parent"
    while IFS= read -r line; do
        case "$line" in
            'INSTALL_VARIANT="python"') install_variant="python" ;;
            'INSTALL_VARIANT="bash"') install_variant="bash" ;;
            'INSTALL_SOURCE="gitee"'|*'gitee.com'*) source_name="gitee" ;;
            'INSTALL_SOURCE="github"'|*'github'*) source_name="github" ;;
        esac
    done < "$global_install_dir/.install.cfg"
fi

fail() { printf 'Error: %s\n' "$*" >&2; exit 1; }
rollback_dir=""
cleanup() {
    local name saved target staged failed=false
    if [[ -n "$rollback_dir" ]]; then
        trap '' INT TERM HUP
        for name in "${managed_files[@]}"; do
            saved="$rollback_dir/$name"
            target="$global_install_dir/$name"
            staged="$staging_dir/${name/cb_install.sh/install.sh}"
            # A staged file still present was never published. The other
            # variant and the legacy uninstaller are only ever removed.
            if [[ -f "$target" && ( -f "$staged" || "$name" == "$other_tool" || "$name" == cb_uninstall.sh ) ]]; then
                continue
            fi
            if [[ -f "$saved" ]]; then
                mv -f -- "$saved" "$target" || failed=true
            else
                rm -f -- "$target" || failed=true
            fi
        done
        if [[ "$failed" == true ]]; then
            printf 'Rollback incomplete. Recovery files retained in %s\n' "$rollback_dir" >&2
            return 1
        fi
        printf 'Global installation rolled back.\n' >&2
    fi
    [[ -z "$staging_dir" ]] || rm -rf -- "$staging_dir"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

print_help() {
    cat <<'EOF'
Usage:
  install.sh [--python|--bash] [--global] [--prefix <dir>] [--release <tag>]
  install.sh [--python|--bash] --simple [--release <tag>]
  install.sh --vscode [<directory>] [--release <tag>]
  install.sh --config [<directory>] [--release <tag>]
  install.sh --format [--release <tag>]
  install.sh --list-tags [--source github|gitee]
  install.sh --uninstall [--prefix <dir>] [--yes]

Options:
  --bash            Install Bash variant (default for a fresh installation)
  --python          Install Python variant
  -s, --simple      Install to current project
  -g, --global      Install globally (default)
  --prefix <dir>    Global install directory (default: ~/.cbuild)
  --release <tag>   Download this tag directly (including a literal latest)
  --list-tags       List remote tags without installing anything (requires Git)
  --source <name>   Preferred tag file source: github (default) or gitee
  --base-url <url>  Custom raw URL template containing {tag}; no public fallback
  --vscode [dir]    Install only .vscode templates (default: current directory)
  --config [dir]    Install only cb.conf (default: current directory)
  --format          Install only .clang-format in current directory
  --uninstall       Uninstall global installation (local only, no network)
  --yes             Skip the uninstall confirmation (required when non-interactive)
  -h, --help        Show this help

All download modes default to the tag in the selected source's master/CB_VERSION.
An explicit tag skips this lookup. Downloads use curl or wget.
cb_install.sh keeps its installation directory and variant unless overridden.
Do not run concurrent installations/updates into the same directory.
EOF
}

require_value() {
    [[ $# -ge 2 && -n "$2" && "$2" != -* ]] || fail "$1 requires a value"
}

while (($# > 0)); do
    case "$1" in
        format|--format) mode="format"; shift ;;
        -s|--simple|simple) mode="simple"; shift ;;
        -g|--global|global) mode="global"; shift ;;
        --uninstall|uninstall) mode="uninstall"; shift ;;
        --vscode|vscode)
            mode="vscode"
            if (($# > 1)) && [[ "$2" != -* ]]; then vscode_target_dir="$2"; shift; fi
            shift ;;
        --config|config|--conf|conf)
            mode="config"
            if (($# > 1)) && [[ "$2" != -* ]]; then config_target_dir="$2"; shift; fi
            shift ;;
        python|--python|py|--py) install_variant="python"; shift ;;
        bash|--bash|sh|--sh) install_variant="bash"; shift ;;
        --prefix) require_value "$@"; global_install_dir="$2"; prefix_set="true"; shift 2 ;;
        --yes|-y) assume_yes="true"; shift ;;
        --list-tags) list_tags=true; shift ;;
        --release) [[ -n "${2:-}" ]] || fail "--release requires a tag"; release="$2"; shift 2 ;;
        # VS Code can use a variety of shells. Keep shell metacharacters out of terminal input.
        --release-hex)
            [[ "${2:-}" =~ ^([0-9a-fA-F]{2})+$ ]] || fail "Invalid encoded tag"
            encoded="$2"
            release=""
            while [[ -n "$encoded" ]]; do
                [[ "${encoded:0:2}" != 00 ]] || fail "Invalid encoded tag"
                printf -v byte '%b' "\\x${encoded:0:2}"
                release+="$byte"
                encoded="${encoded:2}"
            done
            shift 2 ;;
        --source) require_value "$@"; source_name="$2"; shift 2 ;;
        --base-url) require_value "$@"; custom_base_url="$2"; shift 2 ;;
        --version) fail "install.sh --version was removed; run cb.sh --version after installation" ;;
        -h|--help) print_help; exit 0 ;;
        *) fail "Unknown option: $1" ;;
    esac
done

[[ "$source_name" == "github" || "$source_name" == "gitee" ]] || fail "--source must be github or gitee"
if [[ "$list_tags" == true ]]; then
    [[ -z "$custom_base_url" ]] || fail "--list-tags does not support --base-url"
    command -v git >/dev/null 2>&1 || fail "--list-tags requires Git"
    GIT_TERMINAL_PROMPT=0 git -C "$HOME" -c versionsort.suffix=- ls-remote --tags --refs \
        --sort=-version:refname "https://$source_name.com/wiseforever/cbuild.git" |
        while IFS=$'\t' read -r _ ref; do
            printf '%s\n' "${ref#refs/tags/}"
        done
    exit 0
fi

# Inspect simple PATH assignments without executing the user's startup file.
rc_has_path() {
    local file="$1" dir="$2" home_dir="$3" line part value raw
    # One assignment word, optionally followed by a comment or statement separator.
    local word="(\"[^\"]*\"|'[^']*'|[^:[:space:]\"';&|<>]*)"
    local assignment="^[[:space:]]*(export[[:space:]]+)?PATH\\+?=(${word}(:${word})*)[[:space:]]*($|;|[[:space:]]#)"
    local -a parts
    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ "$line" =~ $assignment ]] || continue
        line="${BASH_REMATCH[2]}"
        # Preserve quoting until we know whether ~ and $HOME can expand.
        while [[ -n "$line" && "$line" =~ ^$word(:|$) ]]; do
            raw="${BASH_REMATCH[1]}"
            line="${line:${#BASH_REMATCH[0]}}"
            case "$raw" in
                \"*|\'*) value="${raw:1:${#raw}-2}" ;;
                "~/"*) value="$home_dir/${raw#*/}" ;;
                *) value="$raw" ;;
            esac
            IFS=: read -r -a parts <<< "$value"
            for part in "${parts[@]}"; do
                if [[ "$raw" != \'* ]]; then
                    case "$part" in
                        '$HOME/'*|'${HOME}/'*) part="$home_dir/${part#*/}" ;;
                    esac
                fi
                if [[ "${part%/}" == "$dir" ]]; then return 0; fi
            done
        done
    done < "$file"
    return 1
}

update_shell_rc() {
    local dir="$1" rc_file legacy entry tmp_rc home_dir
    case "${SHELL:-}" in
        zsh|*/zsh|zsh.exe|*/zsh.exe) rc_file="$HOME/.zshrc" ;;
        *) rc_file="$HOME/.bashrc" ;;
    esac
    home_dir="$(cd "$HOME" && pwd -P)"
    printf -v legacy 'export PATH=%q:"$PATH"' "$dir"
    entry="$legacy"
    if [[ "$dir" == "$home_dir/.cbuild" ]]; then
        entry='export PATH="$HOME/.cbuild:$PATH"'
    fi

    # Only migrate or remove the exact pair written by the installer.
    if [[ -f "$rc_file" ]] && grep -Fxq -e "$legacy" -e "$entry" "$rc_file"; then
        tmp_rc="$(mktemp)"
        OLD_ENTRY="$legacy" NEW_ENTRY="$entry" ACTION="$mode" awk '
            marked {
                marked = 0
                if ($0 == ENVIRON["OLD_ENTRY"] || $0 == ENVIRON["NEW_ENTRY"]) {
                    if (ENVIRON["ACTION"] != "uninstall" && !written++) {
                        print marker
                        print ENVIRON["NEW_ENTRY"]
                    }
                    next
                }
                print marker
            }
            $0 == "# Added by cbuild install" { marker = $0; marked = 1; next }
            { print }
            END { if (marked) print marker }
        ' "$rc_file" > "$tmp_rc"
        if ! cmp -s "$tmp_rc" "$rc_file"; then
            cat "$tmp_rc" > "$rc_file"
            printf 'Updated PATH in %s\n' "$rc_file"
        fi
        rm -f "$tmp_rc"
        return 0
    fi
    [[ "$mode" != uninstall ]] || return 0
    # The current shell can retain a stale PATH after uninstall.
    if [[ -f "$rc_file" ]] && rc_has_path "$rc_file" "$dir" "$home_dir"; then return 0; fi
    if [[ -s "$rc_file" && -n "$(tail -c 1 "$rc_file")" ]]; then
        printf '\n' >> "$rc_file"
    fi
    printf '# Added by cbuild install\n%s\n' "$entry" >> "$rc_file"
    printf 'Added %s to %s; restart your terminal to use it.\n' "$dir" "$rc_file"
}

if [[ "$mode" == "uninstall" ]]; then
    # Uninstall is local-only and intentionally handled before release/network
    # resolution. An installed cb_install.sh targets its own directory.
    uninstall_dir="$global_install_dir"
    if [[ "$prefix_set" != "true" && -n "$script_parent" && -f "$script_parent/.install.cfg" ]]; then
        uninstall_dir="$script_parent"
    fi
    [[ -d "$uninstall_dir" ]] || fail "Installation directory not found: $uninstall_dir"
    uninstall_dir="$(cd "$uninstall_dir" && pwd -P)"
    home_dir="$(cd "${HOME}" && pwd -P)"
    [[ "$uninstall_dir" != "/" && "$uninstall_dir" != "$home_dir" ]] ||
        fail "Refusing to uninstall unsafe directory: $uninstall_dir"
    [[ -f "$uninstall_dir/.install.cfg" ]] ||
        fail "Not a cbuild installation (missing .install.cfg): $uninstall_dir"

    printf 'Install directory: %s\n' "$uninstall_dir"
    installed_release="$(sed -n 's/^INSTALL_RELEASE="\(.*\)"$/\1/p' "$uninstall_dir/.install.cfg" | head -n1)"
    if [[ -n "$installed_release" ]]; then
        printf 'Installed release: %s\n' "$installed_release"
    fi

    if [[ "$assume_yes" != "true" ]]; then
        [[ -t 0 ]] || fail "Non-interactive uninstall requires --yes"
        read -r -p 'Confirm uninstall? [y/N] ' confirm
        case "$confirm" in
            [yY]|[yY][eE][sS]) ;;
            *) echo 'Uninstall cancelled.'; exit 0 ;;
        esac
    fi

    update_shell_rc "$uninstall_dir"
    rm -rf -- "$uninstall_dir"
    printf 'cbuild has been uninstalled: %s\n' "$uninstall_dir"
    exit 0
fi

if [[ -n "$custom_base_url" && "$custom_base_url" != *'{tag}'* ]]; then
    fail '--base-url must contain {tag}; unversioned URLs are no longer supported'
fi

_download_one() {
    local url="$1" destination="$2"
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL --connect-timeout 15 --max-time 120 "$url" -o "$destination" && return 0
    elif command -v wget >/dev/null 2>&1; then
        wget -q --timeout=120 -O "$destination" "$url" && return 0
    else
        printf 'Neither curl nor wget found.\n' >&2
    fi
    rm -f -- "$destination"
    return 1
}

staging_dir="$(mktemp -d "${TMPDIR:-/tmp}/cbuild-install.XXXXXX")"
if [[ -z "$release" ]]; then
    [[ -z "$custom_base_url" ]] || fail "--base-url requires an explicit --release"
    case "$source_name" in
        gitee) latest_url="https://gitee.com/wiseforever/cbuild/raw/master/CB_VERSION" ;;
        *) latest_url="https://raw.githubusercontent.com/wiseforever/cbuild/master/CB_VERSION" ;;
    esac
    latest_file="$staging_dir/latest-tag"
    _download_one "$latest_url" "$latest_file" ||
        fail "Cannot read $latest_url. Use --release <tag> or push CB_VERSION to that source."
    release="$(< "$latest_file")"
    release="${release%$'\r'}"
    [[ "$release" =~ [^[:space:]] ]] || fail "Empty CB_VERSION at $latest_url"
fi

# Keep tag names inside the raw file URL and on one line in the manifest.
case "/$release/" in
    *//*|*/./*|*/../*|*[[:cntrl:]]*|*\\*) fail "Invalid tag path" ;;
esac

encode_tag() {
    local LC_ALL=C i char
    for ((i=0; i<${#1}; i++)); do
        char="${1:i:1}"
        case "$char" in
            [a-zA-Z0-9._/-]) printf '%s' "$char" ;;
            *) printf '%%%02X' "'$char" ;;
        esac
    done
}
tag_path="$(encode_tag "$release")"
if [[ -n "$custom_base_url" ]]; then
    raw_base_url="${custom_base_url//\{tag\}/$tag_path}"
elif [[ "$source_name" == "gitee" ]]; then
    raw_base_url="https://gitee.com/wiseforever/cbuild/raw/$tag_path"
else
    raw_base_url="https://raw.githubusercontent.com/wiseforever/cbuild/refs/tags/$tag_path"
fi
raw_base_url="${raw_base_url%/}"
printf 'Selected cbuild release: %s\nTag file source: %s\n' "$release" "$raw_base_url"

download_file() {
    local relative="$1" destination="$2"
    mkdir -p "$(dirname "$destination")"
    _download_one "$raw_base_url/$relative" "$destination" || return 1
    [[ -s "$destination" ]]
}

selected_tool="cb.sh"
[[ "$install_variant" != "python" ]] || selected_tool="cb.py"
vscode_files=(.vscode/c_cpp_header.code-snippets .vscode/c_cpp_properties.json .vscode/launch.json .vscode/settings.json)
case "$mode" in
    global) files=("$selected_tool" CB_VERSION install.sh) ;;
    simple) files=("${vscode_files[@]}" "$selected_tool" CB_VERSION cb.conf cmake/ez_custom_func.cmake) ;;
    vscode) files=("${vscode_files[@]}") ;;
    config) files=(cb.conf) ;;
    format) files=(.clang-format) ;;
esac
for relative in "${files[@]}"; do
    download_file "$relative" "$staging_dir/$relative" ||
        fail "Failed to download $relative from $release. Existing installation/project preserved."
    if [[ "$relative" == CB_VERSION && ! "$(< "$staging_dir/$relative")" =~ [^[:space:]] ]]; then
        fail "Empty CB_VERSION in $release. Existing installation/project preserved."
    fi
done

if [[ "$mode" == "global" ]]; then
    mkdir -p "$global_install_dir"
    global_install_dir="$(cd "$global_install_dir" && pwd -P)"
    # Copy to a same-filesystem staging directory before individual atomic moves.
    publish_dir="$(mktemp -d "$global_install_dir/.cbuild-update.XXXXXX")"
    cp -R "$staging_dir/." "$publish_dir/"
    rm -rf -- "$staging_dir"
    staging_dir="$publish_dir"
    chmod +x "$staging_dir/$selected_tool" "$staging_dir/install.sh"
    {
        printf '# cbuild installation manifest\n'
        printf 'INSTALL_DIR=%q\n' "$global_install_dir"
        printf 'INSTALL_RELEASE="%s"\n' "$release"
        printf 'INSTALL_VARIANT="%s"\n' "$install_variant"
        printf 'INSTALL_SOURCE="%s"\n' "$source_name"
    } > "$staging_dir/.install.cfg"
    # Snapshot only installer-owned files, including the variant being removed.
    other_tool=cb.py
    [[ "$selected_tool" != cb.py ]] || other_tool=cb.sh
    managed_files=("$selected_tool" "$other_tool" cb_install.sh cb_uninstall.sh CB_VERSION .install.cfg)
    mkdir "$staging_dir/previous"
    for name in "${managed_files[@]}"; do
        target="$global_install_dir/$name"
        if [[ -e "$target" || -L "$target" ]]; then
            [[ -f "$target" && ! -L "$target" ]] || fail "Expected a regular file: $target"
            cp -p -- "$target" "$staging_dir/previous/$name"
        fi
    done
    # Arm the EXIT trap only after all backups are complete.
    rollback_dir="$staging_dir/previous"
    mv -f "$staging_dir/$selected_tool" "$global_install_dir/$selected_tool"
    mv -f "$staging_dir/install.sh" "$global_install_dir/cb_install.sh"
    rm -f "$global_install_dir/cb_uninstall.sh" "$global_install_dir/$other_tool"
    mv -f "$staging_dir/CB_VERSION" "$global_install_dir/CB_VERSION"
    mv -f "$staging_dir/.install.cfg" "$global_install_dir/.install.cfg"
    rollback_dir=""
    printf 'Globally installed %s (%s) to: %s\n' "$install_variant" "$release" "$global_install_dir"
    update_shell_rc "$global_install_dir"
    exit 0
fi

case "$mode" in
    vscode) target_dir="$vscode_target_dir" ;;
    config) target_dir="$config_target_dir" ;;
    *) target_dir="$arg_path" ;;
esac
mkdir -p "$target_dir"
target_dir="$(cd "$target_dir" && pwd -P)"
backup_dir=""
backup_file() {
    local relative="$1"
    [[ -e "$target_dir/$relative" || -L "$target_dir/$relative" ]] || return 0
    if [[ -z "$backup_dir" ]]; then
        mkdir -p "$target_dir/cbuild_bak"
        backup_dir="$(mktemp -d "$target_dir/cbuild_bak/bak_$(date +%Y%m%d_%H%M%S)_XXXXXX")"
    fi
    mkdir -p "$(dirname "$backup_dir/$relative")"
    mv "$target_dir/$relative" "$backup_dir/$relative"
}
case "$mode" in
    simple)
        for relative in .vscode cb.sh cb.py CB_VERSION cb.conf cmake/ez_custom_func.cmake; do backup_file "$relative"; done
        ;;
    vscode) backup_file .vscode ;;
    config) backup_file cb.conf ;;
    format) backup_file .clang-format ;;
esac
for relative in "${files[@]}"; do
    mkdir -p "$(dirname "$target_dir/$relative")"
    cp "$staging_dir/$relative" "$target_dir/$relative"
done
if [[ "$mode" == "simple" ]]; then chmod +x "$target_dir/$selected_tool"; fi
printf 'Installed %s files from %s to: %s\n' "$mode" "$release" "$target_dir"
