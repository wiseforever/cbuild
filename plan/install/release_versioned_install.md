# Release 与 tag 版本化安装

状态：`v0.0.1` 保持不变，下一版本为 `v0.0.2-beta.1`。

## 安装与版本规则

- 省略 `--release` 时从所选源 `master/CB_VERSION` 读取默认标签。显式指定时按原名选择任意 Git 标签，包括 `latest`。
- 安装使用 curl 或 wget 按标签直接下载。只有独立的 `--list-tags` 查询使用 Git，不触发安装。
- `--source github|gitee` 同时决定版本指针和文件来源；文件缺失直接报错，不跨源补取。
- `--base-url` 必须包含 `{tag}`，并配合显式版本使用。
- 下载到暂存目录并确认必需文件齐全。安装构建脚本前确认 `CB_VERSION` 含有非空白内容，允许与标签名不同。
- 全局更新在替换前备份安装器管理的文件，替换失败时回滚，恢复不完整时保留备份。
- 全局安装在 `.install.cfg` 记录标签、变体和来源。`cb_install.sh` 默认沿用自身目录及变体，显式参数优先。
- 全局与项目级安装保留目标标签的 `CB_VERSION`。两个脚本读取自身目录的版本文件并保留原始版本字符串。
- 旧版更新器需通过新版 `master/install.sh` 升级。

## 卸载与更新

- `install.sh` / `cb_install.sh --uninstall [--prefix] [--yes]` 统一执行卸载。
- 非交互卸载要求 `--yes`，拒绝根目录、主目录和源码仓库。
- 同一安装目录的安装、更新需串行执行。

## 发布流程

- 直接编辑根目录的 `CB_VERSION`，在包含该文件的提交上创建同名 tag。各远端先推送不可变 tag，再推送更新 `CB_VERSION` 的 master。
- 安装使用 tag 文件，不依赖 GitHub API 或 Release 附件。
