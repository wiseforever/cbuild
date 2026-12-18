# CMake 自定义宏

状态：已完成。

## 关键决策

- Bash/Python 接受 `-DNAME=value` 和 `-D NAME=value`，保留每个定义的独立参数边界，并附加到 CMake 配置命令。
- `-D` 仅能与 `-g` / `--generate` 使用，不会触发隐式重新配置；其他动作使用时明确报错。
