# cbuild

[English Documentation](README.md)

一个轻量级的 C/C++ 项目构建工作流工具，提供 Python 和 Bash 两种脚本实现，可选 VSCode 集成与 Conan 包管理支持。

可选的 **CBuild Tools** 扩展由独立仓库 `cbuild-plugin-vscode` 维护，VSIX 安装步骤见该仓库的 `docs/package.md`。本仓库继续提供通过 `--vscode` 安装的项目模板。

## 目录

- [快速开始](#快速开始)
- [安装依赖](#1-安装依赖)
- [全局安装](#全局安装)
- [搭建项目](#2-搭建项目)
- [卸载](#卸载)
- [cb.py / cb.sh 使用说明](#cbpy--cbsh-的使用)
  - [参数说明](#cb_confini-参数说明)
  - [命令参考](#cbpy--cbsh-使用命令说明)
- [VSCode 配置](#vscode-配置)
- [Conan 使用](#若使用-conan)

## 快速开始

```bash
# Bash 版本（默认）— 全局安装
curl -fsSL https://raw.githubusercontent.com/wiseforever/cbuild/master/install.sh | bash

cd my-project
# cb.conf 是必需配置，先安装模板（已有文件会备份）
curl -fsSL https://raw.githubusercontent.com/wiseforever/cbuild/master/install.sh | \
  bash -s -- --config

# 生成、编译、运行
~/.cbuild/cb.sh -g
~/.cbuild/cb.sh -b
~/.cbuild/cb.sh -r
```

`-g`、`-b`、`-t`、`-r` 都依赖可用的 `cb.conf`（先找项目根目录，再找可选的脚本目录回退配置）。两处都不存在时会直接报错停止，不会猜测源码目录。可以安装上面的模板，也可以手动编写 `cb.conf`。

## 1. 安装依赖

- python3 (required for `cb.py`)
- CMake + make / Ninja
- MSVC / gcc / clang
- conan (可选)
- VSCode (可选)
- C/C++ (VSCode插件、可选)
- clangd + CodeLLDB (VSCode插件、可选)

环境建议：

- Windows 下使用 Bash 版本（`install.sh` / `cb.sh`）时，建议在 Git Bash 终端执行。
- 使用 Python 版本（`cb.py`）前，请先安装 Python（建议 Python 3.8+）。
- Conan 建议通过 `pip` 安装：

```bash
python -m pip install conan
```

## 全局安装

默认安装方式是全局安装：会将 `cb.py` 或 `cb.sh` 以及 `CB_VERSION`、`cb_install.sh` 安装到共享目录。`-g` 与 `--global` 也可显式使用。全局安装不会安装 `cb.conf`。

### GitHub

```bash
# 安装 Bash 版本（默认）
curl -fsSL https://raw.githubusercontent.com/wiseforever/cbuild/master/install.sh | bash

# 安装 Python 版本
curl -fsSL https://raw.githubusercontent.com/wiseforever/cbuild/master/install.sh | bash -s -- --python

# 自定义安装目录
curl -fsSL https://raw.githubusercontent.com/wiseforever/cbuild/master/install.sh | bash -s -- --prefix ~/.cbuild
```

### Gitee

```bash
# 安装 Bash 版本（默认）
curl -fsSL https://gitee.com/wiseforever/cbuild/raw/master/install.sh | bash -s -- --source gitee

# 安装 Python 版本
curl -fsSL https://gitee.com/wiseforever/cbuild/raw/master/install.sh | bash -s -- --source gitee --python

# 自定义安装目录
curl -fsSL https://gitee.com/wiseforever/cbuild/raw/master/install.sh | bash -s -- --source gitee --prefix ~/.cbuild
```

### 版本选择

安装使用 curl 或 wget，不依赖 Git。省略 `--release` 时，安装器从所选源的 `master/CB_VERSION` 读取默认标签。指定 `--release <tag>` 时，安装器直接按标签下载文件。

只有查询远端标签列表时需要 Git。以下命令每行输出一个标签，不执行安装。

```bash
bash install.sh --list-tags --source github
bash install.sh --list-tags --source gitee
```

```bash
# 固定版本（--global、--simple、--config、--vscode、--format 均支持）
curl -fsSL https://raw.githubusercontent.com/wiseforever/cbuild/master/install.sh | \
  bash -s -- --release vX.Y.Z --python

# 仅使用 Gitee：版本号和 tag 文件都来自 Gitee 镜像
curl -fsSL https://gitee.com/wiseforever/cbuild/raw/master/install.sh | \
  bash -s -- --source gitee

# 为项目安装指定版本的 cb.conf 或 VS Code 模板
~/.cbuild/cb_install.sh --config /path/to/project --release vX.Y.Z
~/.cbuild/cb_install.sh --vscode /path/to/project --release vX.Y.Z
```

- 标签名可以是 `stable`、`test/demo` 等任意 Git 标签。`--release latest` 指定名为 `latest` 的标签。GitHub 下载地址明确使用 `refs/tags/`。Gitee 按名称提供文件，建议避免分支与标签重名。
- `--source github|gitee` 同时决定 `CB_VERSION` 和 tag 文件来源。所选源是唯一来源，文件缺失会直接报错，不会从另一个源补取。
- `--base-url` 是必须包含 `{tag}` 的自定义 URL 模板，要求显式指定 `--release`。自定义文件源按路径下载，不查询远程 Git 仓库。
- `cb_install.sh` 默认保留自身安装目录、变体和来源（显式参数优先），但版本默认跟随 `master/CB_VERSION`；需要固定时加 `--release`。
- 全局和 `--simple` 安装保留目标提交的 `CB_VERSION`，其内容可以与标签名不同。全局安装另在 `.install.cfg` 的 `INSTALL_RELEASE` 中记录所选标签。旧安装器需通过新版 `master/install.sh` 更新。
- `cb.sh --version` 和 `cb.py --version` 直接显示脚本所在目录的 `CB_VERSION` 内容，保留 `v` 前缀，不限制版本号格式，也不读取项目 `cb.conf`。
- 升级核心版本只需编辑根目录的 `CB_VERSION`，写入一行完整的 Git 标签，如 `v0.0.1` 或 `v0.0.2-beta.1`。提交后在该提交上创建同名标签。每个远端都应先推送标签，再推送 `master`。已发布的标签保持不变。

全局安装后，在项目目录中通过完整路径使用：

```bash
cd my-project
~/.cbuild/cb.sh -g    # CMake 生成
~/.cbuild/cb.sh -b    # 编译
~/.cbuild/cb.sh -r    # 运行
```

全局安装时，脚本会检查 `~/.bashrc`（`SHELL` 指向 Zsh 时检查 `~/.zshrc`）中的 `PATH` 配置，缺少安装目录时自动补写。即使当前终端的 `PATH` 仍保留卸载前的目录，重新安装也会恢复该配置。重新打开终端后即可直接运行 `cb.sh`。

全局安装目录中的更新脚本名为 `cb_install.sh`；例如执行 `~/.cbuild/cb_install.sh --python` 可更新全局安装并切换到 Python 版本。

**已知限制：**同一安装目录的并发安装或更新没有互斥保护，尤其同时安装 Bash/Python 两种变体时，即使都报告成功，也可能互相删除脚本。请等待前一次操作结束，再执行下一次。若已发生，请先等待所有安装进程结束，再向原目录单独重装所需变体。

全局安装时，`cb.py` / `cb.sh` 查找 `cb.conf` 的顺序：

1. 当前工作目录 `./cb.conf`
2. 脚本安装目录（作为回退；仅在手动创建 `~/.cbuild/cb.conf` 时可用）

## 2. 搭建项目

进入项目根目录运行安装脚本。默认是全局 Bash 安装；使用 `--simple` 才将文件安装到当前项目。

### GitHub

```bash
# 安装 Bash 版本到当前项目
curl -fsSL https://raw.githubusercontent.com/wiseforever/cbuild/master/install.sh | bash -s -- --simple

# 安装 Python 版本到当前项目
curl -fsSL https://raw.githubusercontent.com/wiseforever/cbuild/master/install.sh | bash -s -- --simple --python

# 只安装 VS Code 模板到当前目录
curl -fsSL https://raw.githubusercontent.com/wiseforever/cbuild/master/install.sh | bash -s -- --vscode

# 只安装 VS Code 模板到指定项目根目录
curl -fsSL https://raw.githubusercontent.com/wiseforever/cbuild/master/install.sh | bash -s -- --vscode /path/to/project

# 只安装 cb.conf 到当前目录（也可在后面追加项目目录）
curl -fsSL https://raw.githubusercontent.com/wiseforever/cbuild/master/install.sh | bash -s -- --config

# 仅拉取 .clang-format
curl -fsSL https://raw.githubusercontent.com/wiseforever/cbuild/master/install.sh | bash -s format
```

### Gitee

```bash
# 安装 Bash 版本到当前项目
curl -fsSL https://gitee.com/wiseforever/cbuild/raw/master/install.sh | bash -s -- --source gitee --simple

# 安装 Python 版本到当前项目
curl -fsSL https://gitee.com/wiseforever/cbuild/raw/master/install.sh | bash -s -- --source gitee --simple --python

# 只安装 VS Code 模板到当前目录
curl -fsSL https://gitee.com/wiseforever/cbuild/raw/master/install.sh | bash -s -- --source gitee --vscode

# 只安装 cb.conf 到当前目录（也可在后面追加项目目录）
curl -fsSL https://gitee.com/wiseforever/cbuild/raw/master/install.sh | bash -s -- --source gitee --config

# 仅拉取 .clang-format
curl -fsSL https://gitee.com/wiseforever/cbuild/raw/master/install.sh | bash -s -- --source gitee format
```

前提：

- 项目级 `--simple` 安装会先将已有 `.vscode`、`cb.py`、`cb.sh`、`CB_VERSION`、`cb.conf` 和 `cmake/ez_custom_func.cmake` 移至 `cbuild_bak/`，再安装新文件。
- `--vscode [目录]` 安装四个 VS Code 模板；已有 `.vscode` 会先移至 `<目录>/cbuild_bak/`。
- 安装器不会下载、创建、替换或备份项目 `.clangd`；该文件由构建脚本维护。
- 替换前会先下载全部必需文件；下载失败时保留已有文件。
- 全局更新会先备份脚本、`CB_VERSION` 和安装记录。替换失败时安装器会尝试恢复原文件，恢复不完整时会保留备份并输出路径。
- `--config [目录]` 仅安装 `cb.conf`；若已有配置，会先移至 `<目录>/cbuild_bak/`。
- 若不需要使用 VSCode 可以不依赖 `.vscode` 目录，仅仅需要 `cb.py` 或 `cb.sh` 与 `cb.conf` 文件即可。
- `install.sh` 安装 VS Code 模板时不包含 `.vscode/tasks.json`；仓库提供的 task 文件可供 VS Code 内置 Tasks 手动参考。

## 卸载

### 卸载全局安装

使用已安装的更新器或下载的 `install.sh` 卸载。

```bash
# 全局更新器：
~/.cbuild/cb_install.sh --uninstall --yes

# 重新下载安装器（stdin 非交互，需加 --yes）：
curl -fsSL https://raw.githubusercontent.com/wiseforever/cbuild/master/install.sh | \
  bash -s -- --uninstall --yes

# 使用默认更新器卸载自定义安装目录：
~/.cbuild/cb_install.sh --uninstall --prefix /path/to/cbuild --yes
```

卸载完全在本地执行，不查询 GitHub。会拒绝删除 `/`、用户主目录，以及不像 cbuild 安装目录的路径。stdin 不是终端时必须显式传入 `--yes`。

### 卸载项目级安装

对于通过普通（simple）模式安装到项目的文件，直接删除即可：

```bash
rm cb.py cb.sh CB_VERSION cb.conf
rm -rf .vscode/ cmake/cbuild_bak/
```

## cb.py / cb.sh 的使用

`cb.py` 与 `cb.sh` 执行构建操作时需要 `cb.conf`，查找顺序如下（`-h/--help`、`--version` 以及无参数运行不需要配置）：

1. 当前工作目录 `./cb.conf`
2. 脚本同级目录 `cb.conf`（回退）

### 关于 `CMAKE_C_COMPILER` / `CMAKE_CXX_COMPILER`

`cb.py` 与 `cb.sh` 的行为如下：

- `[compiler] compiler` **留空或未配置**：不注入 `-DCMAKE_C_COMPILER` / `-DCMAKE_CXX_COMPILER`，按系统环境正常调用 CMake。
- `compiler` **已配置**时，脚本根据 GCC、Clang 或 Zig 驱动设置 CMake 的 C/C++ 编译器。
  - `gcc` → `gcc/g++`，`gcc-9` → `gcc-9/g++-9`。
  - `clang` → `clang/clang++`，`clang-14` → `clang-14/clang++-14`；不会将 Clang 与 G++ 混配。
  - `zig`、`zig.exe` 或带数字版本后缀的 `zig-0.17.1` 使用同一程序的 `cc` 和 `c++` 子命令。填写驱动名称或路径即可。`-g` 生成的 CMake 工具链直接调用 `zig ar rcs` 创建 C 和 C++ 静态库并生成索引。
  - 支持交叉前缀、`.exe` 后缀和路径，也接受对应的 C++ 驱动名作为入口；优先寻找同目录的配套驱动，再查找同名 PATH 项。
  - 编译器目录仅临时补到当前子进程的 `PATH`，不改写持久环境。
- `MSVC` 模式（`[msvc] enable=1` 且 `msvc_env_script` 有效）通过 `vcvarsall.bat` 初始化 CMake 构建环境。

### 使用 Clang 或 Zig 交叉编译

例如，使用 Zig 构建 Linux ARM64 程序，Windows 上需先设置 `[msvc] enable = 0`。

```ini
[compiler]
compiler = zig
target_triple = aarch64-linux-gnu
```

- 留空或省略 `target_triple` 使用编译器默认目标。只有显式选择 Clang 或 Zig 才能设置该项。GCC 交叉编译请直接填写 `aarch64-linux-gnu-gcc` 等驱动名。
- 运行 `-g` 后再执行 `-b`。默认构建目录为 `build/aarch64-linux-gnu-Release`。关闭 `output_dir_use_subdir` 后，切换目标平台前请清理构建目录或更换 `output_dir`。仅在本机能执行目标程序时使用 `-r`。
- cbuild 根据目标设置 CMake 系统和处理器，向 Zig 传入 `-target`，为 Clang 设置 `CMAKE_C_COMPILER_TARGET` 和 `CMAKE_CXX_COMPILER_TARGET`。目标名称须符合所选驱动的语法。可通过 `[toolchain] custom_file` 指定额外的 sysroot、SDK 或未识别的目标系统。
- 直接填写编译器接受的目标三元组。上例中的 `aarch64-linux-gnu` 同样适用于 Clang。其他平台的写法可能不同，例如 Windows ARM64 可用 Zig 的 `aarch64-windows-gnu` 或 LLVM-MinGW 的 `aarch64-w64-mingw32`。

说明：这里的 `PATH` 处理仅对当前 `cb.py`/`cb.sh` 启动的子进程生效，不会修改系统级或用户级环境变量。

### cb.conf 参数说明

`cb.conf` 中的参数都可以自行进行合理的修改，以下是参数的说明：

> **全局安装路径说明：**
> `cb.py` / `cb.sh` 按以下顺序查找 `cb.conf`：
> 1. **当前工作目录** `./cb.conf`（项目级配置）
> 2. **脚本所在目录**（回退，即 `~/.cbuild/cb.conf`）
>
> 修改构建类型时（`-t` / `--type`），始终修改**实际加载的那个文件**——
> 项目目录有就改项目目录的，没有则改全局的，互不干扰。
>
> 相对 `source_dir` 以实际加载的 `cb.conf` 所在目录为基准；相对 `output_dir` 以 `source_dir` 为基准。
>

```ini
[build]
## 编译类型：Debug 或 Release
build_type = Debug

## 源码目录，"."表示当前目录
source_dir = .

## 基础输出目录，默认 build
output_dir = output

## 默认 true：追加构建类型子目录，例如 output/Debug
# output_dir_use_subdir = true

## 默认 false；开启后子目录包含编译器，仅 output_dir_use_subdir = true 时生效
# subdir_use_compiler = false

## 构建工具：Ninja、Unix Makefiles 等
generator = Ninja

## 并行编译任务数，auto 表示按 CPU 核心数
parallel_jobs = auto

## 编译器相关配置（不含 MSVC）；msvc 的 enable 生效时此项无效
[compiler]
## 自动配对 C/C++ 编译器，支持 gcc、clang、zig、版本后缀及驱动路径
compiler = gcc
## 仅用于 Clang 和 Zig，直接填写目标三元组，留空使用默认目标
# target_triple = aarch64-linux-gnu

## Conan 包管理器配置
[conan]
## 是否使用 Conan
enable = 1

## 本机工具使用的 profile。仅填一项时 build 和 host 共用该名称
# build = gcc

## 目标依赖使用的 profile。两项不同名时只生成 host
# host = gcc

## vcpkg 包管理器配置
[vcpkg]
## 是否启用 vcpkg toolchain
enable = 1

## 可留空，留空时读取环境变量 VCPKG_ROOT
root = /path/to/vcpkg

## 可直接指定 vcpkg.cmake；非空时优先于 root
toolchain_file =

## 留空时由 vcpkg 根据当前编译器自动推断
triplet =

[toolchain]
## 用户维护的 CMake 工具链扩展文件
custom_file = cbuild_custom.cmake

## MSVC 编译器比较特殊，需要指定环境变量脚本 vcvarsall.bat 的路径
[msvc]
## 是否使用 MSVC 编译器，1、True、true 表示使用，0、False、false 表示不使用
enable = 1

## MSVC 环境变量脚本路径
msvc_env_script = D:/Develop/Visual Studio/2019/BuildTools/VC/Auxiliary/Build/vcvarsall.bat

## 编译可执行程序的位数，可选 x86、x64
host_arch = x64
```

`output_dir_use_subdir` 默认 `true`，按构建类型创建子目录；设为 `false` 时直接使用 `output_dir`，忽略 `subdir_use_compiler`。`subdir_use_compiler` 默认 `false`，设为 `true` 时子目录包含编译器名称和版本。没有独立目录隔离时，切换编译器前应清理 CMake 缓存或使用另一 `output_dir`。

当 `output_dir_use_subdir = false` 时，Debug 和 Release 共用构建目录。对于 Ninja、Unix Makefiles 和 NMake Makefiles 等单配置生成器，实际构建类型由最近一次成功的 `-g` 决定。单独执行 `-b Debug` 或 `-r Debug` 不会切换构建类型，仍可能构建或运行 Release 程序。从 Release 切换到 Debug 时，请依次执行 `-g Debug`、`-b Debug`、`-r Debug`。

### Conan profile

`--conan` 使用与 `-g` 相同的 CMake 生成器，通过 `-c:h` 和 `-c:b` 分别传给 Conan 的目标依赖和本机构建工具。生成器配置仅对本次安装生效。

`--conan-profile` 在写入文件前比较 GCC 或 Clang 的 C 和 C++ 驱动主版本。主版本不一致时停止生成，已有文件保持不变。Zig 的两个驱动共用同一程序。`--conan` 跳过这项检查。

#### Zig、Windows 上的 LLVM-MinGW 和配置了 `target_triple` 的 Clang

首次使用或切换工具链时，依次执行 `--conan-profile`、`--conan` 和 `-g`。仅第一步会生成或覆盖 profile。默认名称使用 Clang 主版本号。下表假设 Zig 内置的 Clang 和独立的 Clang 均为 22，且 `[conan] build`、`host` 均留空。

| compiler | target_triple | build 和 host 共用的 profile |
| --- | --- | --- |
| zig | 留空 | zig-clang-22 |
| clang | 留空 | clang-22 |
| zig | aarch64-linux-gnu | zig-clang-22-aarch64-linux-gnu |
| clang | aarch64-linux-gnu | clang-22-aarch64-linux-gnu |

- 默认只生成一份 profile。设置了目标三元组时，Conan 按模板变量 `context` 选择配置。构建本机工具时使用驱动的默认目标，构建目标依赖时使用 `target_triple`。
- 只填一项或两项同名时，build 和 host 共用一份 profile。Windows 下生成时忽略名称的大小写差异。两项不同名时，`--conan-profile` 只生成 host，已有的 build 保持不变。
- 生成器从驱动和目标 C++ 头文件探测系统、架构、Clang 主版本、C++ 标准和标准库。Zig 使用内置 Clang 的版本。需要能找到目标平台的 `<cstddef>`。额外 SDK、特殊 ABI 或无法探测的平台请手动配置两个 profile。
- 生成的 profile 包含 `[settings]` 和 `[buildenv]`。Zig 还在 `[conf]` 中为使用 Conan CMakeToolchain 的依赖配置 C 和 C++ 静态库归档规则，调用 `zig ar rcs`。项目自身和动态库沿用原有规则。
- `--conan` 将选定的 profile 直接传给 `conan install`，由 Conan 加载和校验。使用已有 profile 时可跳过 `--conan-profile`。
- `zig-` 前缀只用于自动命名。手动指定的名称和目标三元组保持原样。

#### GCC 和其他未配置 `target_triple` 的 Clang

使用 `[compiler] compiler` 指定工具链，例如 `gcc-9`。脚本从同目录或 PATH 配对 C/C++ 驱动。生成 profile 和配置 CMake 时使用该配对。

```bash
bash cb.sh --conan-profile       # 优先按 conan.host 命名；未配置时采用回退规则
python3 cb.py --conan-profile    # 相同行为；--conan-profle 是命令别名
bash cb.sh --conan
bash cb.sh -g
```

- 生成名称优先使用 `conan.host`，其次使用 `conan.build`。两者均留空时，按实际编译器家族和主版本命名，例如 GCC 13.2.1 使用 `gcc-13`，Clang 19.1.7 使用 `clang-19`。名称只允许字母、数字及 `._+-`。
- 生成命令只处理当前配置工具链对应的一个 profile，直接覆盖、不备份；不要求启用 Conan，不安装依赖或配置项目。build/host 均配置且不同时仅生成 host，build 保持不变。
- `[buildenv]` 显式写入 `CC`、`CXX`，通过编译器自身的工具查询、对应前缀及工具链目录定位 `AR`、`AS`、`LD`、`NM`、`RANLIB`、`STRIP`、`OBJCOPY`、`OBJDUMP`，并将编译器目录加入 `PATH`。找不到的工具会警告并省略；驱动名带前缀时不因缺少配套工具而回退到无前缀的 binutils。
- 编译器路径由 `[buildenv]` 提供。编译器报告有效 sysroot 时（GCC 的 `-print-sysroot`），同时写入 `[buildenv] SYSROOT` 和 `[conf] tools.build:sysroot`；不支持该查询的编译器跳过。
- `--conan` 按相同规则选择 profile。只配置一项时，build 和 host 共用该名称。由 `conan install` 加载和校验 profile。
- 日志显示配置文件、脚本路径及 build 和 host 的来源（configured / auto / default）。
- 选择 profile 时保留已有文件的内容。依赖按 Conan 配置构建，项目自身的 CMake 配置使用 cbuild 指定的编译器。
- `-g` 只负责工具链与 CMake 配置：不查询、不校验、不记录 Conan profile，直接使用构建目录中已有的 Conan 生成文件。`-b` 只执行构建，同样不涉及 Conan 与工具链；构建目录尚未配置时直接提示先 `-g`。因此修改 `[compiler] compiler` 或 profile 后，需要自己先执行 `--conan`，再执行 `-g`。
- `os`、`arch`、`compiler.cppstd` 由 Conan 探测，具体的目标平台设置由 profile 维护。
- 交叉编译时请显式维护本机 build 与目标 host profile，并在生成后校正目标 `os/arch`、ABI、SDK、三元组及额外选项。`conan profile detect` 主要探测当前机器，不能将其默认设置当作目标平台设置；缺省匹配只按名称，不能区分不同目标。
- `compiler` 未配置或留空时保留 Conan 默认 profile 行为。自动匹配/生成支持 GCC 与 Clang 驱动（`gcc`/`g++`、`clang`/`clang++` 及带版本、带交叉前缀的名称）；MSVC 等其他编译器请显式配置 build/host。

### cb.py / cb.sh 使用命令说明

`cb.py` 脚本依赖 `cb.conf` 文件中的参数具有一些记忆功能，但也可以通过命令行让其不过分依赖。

Python 版本命令参考：

```bash
# -t|--type 切换默认的编译类型
python cb.py -t
python cb.py -t Debug
python cb.py -t Release
python cb.py --type

# --conan 使用 conan 构建依赖库
python cb.py --conan
python cb.py --conan Debug
python cb.py --conan Release

# -g|--generate [Debug|Release] 生成 CMake 缓存；类型不区分大小写
python cb.py -g
python cb.py -g Debug
python cb.py -g Release
python cb.py -g release
python cb.py --generate

# 仅在生成阶段向 CMake 传递自定义宏
python cb.py -g -DMY_OPTION=ON -DMY_VALUE=example
python cb.py -g -D MY_OPTION=ON

# -b|--build 编译
python cb.py -b
python cb.py -b Debug
python cb.py -b Release
python cb.py -b --target all
python cb.py -b Debug --target all
python cb.py -b Release --target all
python cb.py --build

# -c|--clean 清理
python cb.py -c
python cb.py --clean

# -r|--run 运行
python cb.py -r
python cb.py -r Debug
python cb.py -r Release
python cb.py --run

# -h|--help 帮助
python cb.py -h
python cb.py --help

# -V|--version 查询版本（不依赖项目 cb.conf）
python cb.py --version

# --list-execs 列出可执行目标名称和实际路径（需要 cb.conf）
python cb.py --list-execs
```

每次调用只能指定一个主要操作（`--conan-profile`、`--conan`、`-g`、`-b`、`-r`、`-c` 或 `--list-execs`）。重复指定同一操作也会报错。`-t` 仍可与一个主要操作组合使用。

`-b` 省略目标时由 CMake 选择生成器的默认目标。显式目标按原名传递，例如 Ninja 的 `all` 和 Visual Studio 的 `ALL_BUILD`。

`-b --target client` 和 `-r --target client` 都按 CMake 目标名匹配。即使 `OUTPUT_NAME` 把程序改名为 `server`，运行时仍使用 `-r --target client`。省略目标时，`-r` 按构建规则顺序选择默认构建范围内的首个可执行目标。`--list-execs` 也会列出可单独构建和运行的可选目标。

`cb.sh` 从 CMake 3.19 起、`cb.py` 从 CMake 3.14 起优先使用 CMake File API 查询当前配置的程序路径。升级后对已有构建目录重新执行一次 `-g` 即可生成查询结果。Visual Studio 生成器的目标查询、运行和调试路径更新需要这些结果。无需修改 `CMakeLists.txt`，Bash 版无需 Python 或 jq。

两版均兼容 CMake 3.10。版本较低或查询结果缺失、无效时，回退到 Ninja 或 Makefiles 构建规则。这些规则也用于确定默认构建范围和顺序。`-b` 列出默认构建范围内已生成的程序，指定单个程序目标时只显示该目标的输出。

Bash 版本参数与 Python 版本保持一致：

```bash
bash cb.sh -t
bash cb.sh --conan
bash cb.sh -g
bash cb.sh -g Debug
bash cb.sh -g release
bash cb.sh -g -DMY_OPTION=ON -DMY_VALUE=example
bash cb.sh -b --target all
bash cb.sh -c
bash cb.sh -r
bash cb.sh -h
bash cb.sh --version

# --list-execs 列出可执行目标名称和实际路径（需要 cb.conf）
bash cb.sh --list-execs
```

`-D` 是 CMake 配置阶段参数，只能与 `-g` / `--generate` 一起使用；执行 `-b` 或 `-r` 时不会隐式重新配置。

## VSCode 配置

`.vscode` 目录包含调试启动配置、C/C++ 与 clangd 设置以及代码片段，可以自行修改。

无论使用何种编辑器，项目根目录缺少 `.clangd` 时，cbuild 会以 2 空格缩进创建该文件，将 `CompileFlags.CompilationDatabase` 放在最前面，并生成带可选值注释的 `Completion.AllScopes: false` 和 `Completion.HeaderInsertion: Never` 默认配置。对于已有文件，cbuild 在常规单文档块式 YAML 中直接更新或补充 `CompileFlags.CompilationDatabase`，不需要自定义标记，保留已有缩进、其他设置和注释；新增块或无法推断缩进时使用 2 空格。条件配置、多文档或存在歧义的复杂格式会警告并保持原样，需手动维护。不再更新 `.vscode/settings.json`，请自行删除旧的生效参数 `--compile-commands-dir`。

可以在终端中使用 [cb.py/cb.sh 命令](#cbpy--cbsh-使用命令说明)快速编译运行。

## 若使用 Conan

- 首先安装 conan
- 然后在项目根目录下创建 `conanfile.py` 文件，并在其中定义依赖库
- 在 `conanfile.py` 中，指定依赖库的名称、版本、路径等信息
- 在 `cb.conf` 的 `[conan]` 中，将 `enable` 设置为 1
- 在 `[conan]` 中指定 `build` 和 `host` 对应的 profile
- Conan 的 profile 可以根据自己项目的需求进行修改，但需要注意，profile 的名称必须与 `cb.conf` 中定义的名称一致（需要开发者自行了解相关知识）
- 在 `CMakeLists.txt` 中，使用 `find_package()` 函数查找依赖库，并使用 `target_link_libraries()` 函数链接依赖库
- `cb.py` 脚本会自动设置 `CMAKE_TOOLCHAIN_FILE` 变量，并使用 conan 的 profile 编译依赖库，请不要在 `CMakeLists.txt` 中覆盖 `CMAKE_TOOLCHAIN_FILE` 变量
- 运行 `cb.py` 脚本，会自动使用 conan 编译依赖库

### conanfile.py 示例

```python
from conan import ConanFile
from conan.tools.files import copy
import os

class MyProjectConan(ConanFile):
    settings = "os", "compiler", "build_type", "arch"

    # 生成器
    generators = "CMakeToolchain", "CMakeDeps"

    def requirements(self):
        self.requires("boost/1.84.0", options={"header_only": True})  # 仅头文件库

    def layout(self):
        self.folders.build = ""
        self.folders.generators = os.path.join(self.folders.build, "generators")
        self.cpp.build.bindirs = ["bin"]
        self.cpp.build.libdirs = ["lib"]

    def generate(self):
        # 将动态库拷贝到 bin 目录，便于运行时直接加载
        build_bin = os.path.join(self.build_folder, "bin")
        os.makedirs(build_bin, exist_ok=True)
        for dep in self.dependencies.values():
            for shared_lib in dep.cpp_info.bindirs:
                copy(self, "*.dll", shared_lib, build_bin)
                copy(self, "*.so", shared_lib, build_bin)
                copy(self, "*.dylib", shared_lib, build_bin)
```

## Conan 与 vcpkg 混用

`CMAKE_TOOLCHAIN_FILE` 只能传入一个文件。启用 `[vcpkg]` 后，cbuild 会在当前构建目录生成 `cbuild_toolchain.cmake`，并将它作为唯一入口：它先加载 `[toolchain] custom_file`，再由 vcpkg chainload Conan 生成的 `conan_toolchain.cmake`。

本仓库示例默认通过 Conan 安装 Boost 和 JsonCpp。启用项目根目录 `cb.conf` 中的 `[vcpkg] enable` 后，Conan 只安装 Boost，vcpkg 根据 `vcpkg.json` 安装 JsonCpp。切换模式时请使用新的构建目录，避免复用旧的依赖配置。首次构建依次执行：

```bash
python cb.py --conan
python cb.py -g
python cb.py -b
```

`root`、`toolchain_file` 和环境变量 `VCPKG_ROOT` 的优先级为：`toolchain_file` > `root` > `VCPKG_ROOT`。若 `triplet` 留空，由 vcpkg 根据当前编译器自动推断；交叉编译、静态库或自定义运行时应显式填写。

首次为某个构建目录启用、禁用或切换 toolchain 时，需先执行 `cb.py -c`（或 `cb.sh -c`）清理 CMake cache。

不要编辑构建目录内自动生成的 `cbuild_toolchain.cmake`。项目需要额外工具链设置时，编辑 `cbuild_custom.cmake`，例如：

```cmake
set(VCPKG_OVERLAY_TRIPLETS "${CMAKE_CURRENT_LIST_DIR}/triplets")
```
