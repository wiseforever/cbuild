# Release 与 tag 版本化安装

状态：版本文件迁移已完成，待发布新标签。

## 安装与版本规则

- 所有安装模式默认 `--release latest`，从所选源 `master/CB_VERSION` 读取 tag；显式 `--release vX.Y.Z` 直接使用对应 tag。
- 构建脚本、更新器、配置及 VS Code 模板从同一个 tag 下载。
- `--source github|gitee` 同时决定版本指针和文件来源；文件缺失直接报错，不跨源补取。
- `--base-url` 必须包含 `{tag}`，并配合显式版本使用。
- 下载到暂存目录，确认必需文件齐全。安装构建脚本时，校验 `CB_VERSION` 与目标 tag 完全一致后再替换文件。
- 全局更新在替换前备份安装器管理的文件，替换失败时回滚，恢复不完整时保留备份。
- 安装目录记录版本、变体和来源；`cb_install.sh` 默认沿用自身目录及变体，版本默认 latest，显式参数优先。
- 核心版本只写入根目录 `CB_VERSION`。全局与项目级安装均校验并安装同一 tag 的 `CB_VERSION`，两个脚本从自身目录读取。插件版本由 npm 独立维护。

## 插件与卸载

- 插件 `cbuild.installRelease` 选择核心版本而非插件版本，默认 latest，作用于内置全局安装及 `--config` / `--vscode` 命令。
- 自定义初始化命令由用户维护，PATH 查找顺序独立于安装版本设置。
- `install.sh` / `cb_install.sh --uninstall [--prefix] [--yes]` 统一执行卸载。
- 非交互卸载要求 `--yes`，拒绝根目录、主目录和源码仓库。
- 同一安装目录的安装、更新需串行执行。

## 发布流程

- 直接编辑根目录的 `CB_VERSION`，在包含该文件的提交上创建同名 tag。各远端先推送不可变 tag，再推送更新 `CB_VERSION` 的 master。
- 安装使用 tag 文件，不依赖 GitHub API 或 Release 附件。

## 剩余事项

- 下次发布使用包含 `CB_VERSION` 的新标签。旧版更新器需通过新版 `master/install.sh` 升级。
