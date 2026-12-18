# 项目规划

本目录仅记录方案、实施进展、关键决策和剩余事项；维护规则见 [AGENTS.md](../AGENTS.md#规划记录)。

## 未完成事项

- **版本化安装** 已统一读取 `CB_VERSION`，下次发布需创建包含该文件的新标签。见[版本化安装](install/release_versioned_install.md)。

## 主题索引

| 分类 | 主题 | 状态 |
| --- | --- | --- |
| 安装发布 | [master/CB_VERSION 与 tag 版本化安装](install/release_versioned_install.md) | 待发布 |
| VS Code | 插件代码和规划已迁至独立仓库 `cbuild-plugin-vscode`，项目模板保留在核心仓库 | 已迁移 |
| 构建 | [clangd 编译数据库](build/clangd_compilation_database.md) | 已完成 |
| 构建 | [编译器与构建类型配置](build/build_type_config_write.md) | 已完成 |
| 构建 | [命令行构建类型](build/command_build_type_arguments.md) | 已完成 |
| 构建 | [构建目标参数](build/build_target_arguments.md) | 已完成 |
| 构建 | [CMake 输出路径解析](build/cmake_output_path_resolution.md) | 已完成 |
| 构建 | [CMake 自定义宏与插件终端](build/cmake_defines_and_plugin_terminals.md) | 已完成 |
| 依赖 | [按配置的编译器命名并使用 Conan profile](dependencies/conan_gcc_profiles.md) | 已完成 |
| 依赖 | [Conan 与 vcpkg 组合工具链](dependencies/conan_vcpkg_toolchain.md) | 已完成 |
| 安装发布 | [全局安装与配置路径](install/global_install_config_paths.md) | 已完成 |
| 安装发布 | [安装脚本全局与模板模式](install/install_script_global_and_vscode.md) | 已完成 |
| 工作流 | [清理安全与构建工作流](workflow/safety_and_workflow_fixes.md) | 已完成 |
