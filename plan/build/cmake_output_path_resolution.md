# CMake 可执行文件输出路径解析

状态：已完成。

## 路径规则

- Bash/Python 对 POSIX 和 Windows 绝对路径保留原值，仅对相对路径补充 `BUILD_DIR`；`-b`、`-r` 和 VS Code 启动路径更新复用该逻辑。
- Bash 从 CMake 3.19 起通过内嵌 CMake 脚本读取 JSON，Python 从 3.14 起使用标准库。`-g` 创建 File API 的 `codemodel-v2` 查询，按配置和目标读取可执行文件路径。Visual Studio 通过 `ALL_BUILD` 依赖关系确定默认范围。
- 兼容 CMake 3.10。版本较低或 File API 数据不可用时回退到原有规则。Ninja 从可执行目标的链接段标题读取目标名，从链接规则提取主输出。Makefiles 从 `Makefile2` 识别目标目录，从 `build.make` 提取程序路径。
- 显式指定单个目标时，两版先在当前配置的 `codemodel` 中精确匹配目标名，只读取匹配目标的 JSON 文件，不受默认构建范围限制。
- Bash 查询 File API 时保留调用目录，按原有 `PATH` 查找 CMake，版本判断仅使用本次调用的检测结果。批量输出时仅转换日志展示路径，文件检查和调试配置仍使用原路径。
- Ninja 和 Makefiles 的默认构建、默认运行和默认调试路径按 `all` 的直接和间接依赖筛选程序。
- 完整路径采用词法规范化，清理 `/./` 和可折叠的 `..`，不解析符号链接，不要求目标已经存在。
- 同一规范化规则用于配置阶段的 `SOURCE_DIR`、`BUILD_DIR`，覆盖 CMake 参数及清理日志。

## 边界

- 不改变 CMake 的实际输出目录配置。
- 独立的 `./`、`../`、`../../` 等相对路径前缀保持原样，不作为绝对路径规范化目标。
- 相关规则见[清理安全与构建工作流](../workflow/safety_and_workflow_fixes.md)。
