# 按配置的编译器命名并使用 Conan profile

状态：已完成。

仅 `--conan-profile` 在写入前检查 GCC 或 Clang 的 C/C++ 驱动主版本是否一致。`--conan` 直接将选定的 profile 交给 Conan，并通过 `-c:h` 和 `-c:b` 为目标依赖和本机构建工具传递与 `-g` 相同的 CMake 生成器。

## Zig、Windows 上的 LLVM-MinGW 和指定目标三元组的 Clang

- Clang 默认使用 `clang-<主版本>`，Zig 使用 `zig-clang-<内置 Clang 主版本>`。设置 `target_triple` 时追加 `-<三元组>`，通过 Conan 的 `context` 区分本机工具和目标依赖。
- 只填一项或两项同名时共用一份 profile。Windows 下生成时按名称忽略大小写比较。两项不同名时仅生成 host。
- 生成 `[settings]` 和 `[buildenv]`。仅 Zig 在 `[conf]` 中为依赖的 CMakeToolchain 增加 C/C++ 静态库归档规则，使用 `zig ar rcs`。
- 通过驱动的实际目标和 C++ 头文件探测系统、架构、Clang 主版本、标准库和 C++ 标准。

## GCC 和其他未指定目标三元组的 Clang

### 生成 profile

- `[compiler] compiler` 统一指定 GCC/Clang 工具链，按同目录、PATH 顺序配对 C/C++ 驱动。
- `--conan-profile`（别名 `--conan-profle`）优先使用 `conan.host`，其次 `conan.build`，均未指定时按编译器家族和主版本命名，例如 `gcc-13`、`clang-19`。
- 生成文件时将名称限制为字母、数字及 `._+-`，排除 `.` 和 `..`。
- 每次生成一个 profile，直接覆盖、不备份；不同名的 build profile 保持不变。生成操作独立于依赖安装和 CMake 配置。
- `[buildenv]` 记录 CC/CXX、可定位的 binutils 和工具链 PATH；缺失工具警告并省略，前缀工具缺失时不猜填无前缀 binutils。
- 编译器版本、binutils 和 sysroot 查询复用构建子进程的临时环境。
- 编译器报告有效 sysroot 时（GCC 的 `-print-sysroot`）同时写入 SYSROOT 和 Conan sysroot 配置；不支持该查询的编译器跳过。
- `os/arch/cppstd` 由 Conan 探测，目标平台设置通过 profile 维护。
- 交叉编译需显式维护本机 build 与目标 host profile，并确认目标架构、ABI、SDK、三元组及额外选项。

### 使用 profile

- `--conan` 使用相同的默认命名规则。显式指定的名称优先，只配一项时两者共用。选定的 profile 直接交给 `conan install` 加载和校验。
- Conan 未启用或项目没有依赖清单时不自动匹配。未配置编译器时使用 Conan 默认 profile 行为。
- 自动匹配和生成支持 GCC 与 Clang 驱动；MSVC 等其他编译器使用显式 build/host profile。
- 日志显示配置、脚本路径及选择来源。
- 依赖构建使用 profile 的 `[buildenv]`；本项目 CMake 显式接收配置的编译器路径。
- `-g` 只接工具链并执行 CMake 配置，不查询/记录 profile，直接使用构建目录中已有的 Conan 生成文件；`-b` 不涉及 Conan 与工具链，构建目录未配置时提示先 `-g`。改 `compiler` 或 profile 后由用户自行先执行 `--conan`。
- 环境调整仅作用于当前子进程。

## 配置解析

- `conanfile.txt` 支持无值条目，仅用等号分隔选项，包名中的冒号保留原义。
