# Claudette Desktop MVP

本机聊天界面，远端 Claude Code 的部署方式不变。不安装系统服务、不替换现有 `claude`，不启动网页服务器，不改系统网络。

## 先准备

- 本机：推荐 Apple Silicon Mac、[python.org 的 macOS Python 3.10+](https://www.python.org/downloads/macos/)（须含 Tk），以及可信的 Claudette v0.3.0 客户端，保留同一套发行包里的其他架构文件供远端辅助程序使用。
- 远端：按 [Claudette 要求](../docs/configuration.md#requirements) 准备 SSH、Claude Code、SSHFS、支持 Unix socket 的 nc 及沙箱。建议先用 Linux 远端；这不是免配置远程主机的工具。
- SSH：在 macOS 的 SSH 配置中准备主机别名、端口和密钥。必须先通过独立可信渠道核对目标主机指纹，再在已信任的 SSH 连接里确认密钥、权限和非交互连接。桌面端使用非交互 SSH 且不会接受未知主机密钥。Git 等工具如果需要特定 PATH，请让它们可从 GUI 进程使用。
- 远端 Claude Code 应已用你获授权的方式完成登录或 API 配置。检查连接不是账号验收。

## 打开

在源代码根目录运行 `python3 desktop/app.py`，或用 `sh desktop/package-macos.sh` 生成 `dist/Claudette Desktop.app` 后在 Finder 打开。包里的 GUI 不含 Python 或 Claudette，首次使用仍需上述依赖；当前 MVP 未签名、未公证。若系统阻止打开，先用源码方式验证；不要关闭 Gatekeeper。

选择仓库目录，填 SSH 主机别名，选 Claudette 可执行文件，点击 **检查连接**。这会执行原有的 `+doctor`（它可能自动安装或更新远端 Claudette 辅助程序）。通过后点 **开始会话**，在对话底部输入消息；点击 **发送** 或按 Command+Enter。命令和文件写入请求会显示在聊天里，并要求单次确认；读取不逐项弹窗。点 **断开** 关闭当前会话。

## 边界和隐私

- GUI 调用现有 stream-json 协议，不改 Rust 客户端或远端 helper。当前只支持一台主机、一个项目、一个会话。正常短暂网络断开由 Claudette 处理；退出 GUI 不保证还能接回同一进程。
- GUI 不保存聊天记录，但 Claudette 仍可能写入本机 Claude Code 的正常会话历史。详细协议日志重定向至系统空设备；禁用本机 Claude 凭据的自动转发，也不继承自定义环境转发列表。不显示或请求密码、API 密钥。
- 使用默认审批模式，不导入本机/项目的 Claude 权限设置和 MCP 配置；不自动采纳永久允许建议。远端主机可以读取被提供的项目内容。目录选择不是本机沙箱，批准的 Bash 命令可用你的本机权限访问目录外资源，必须信任远端并仔细检查命令。
- 本 GUI 不是模型或 Claude 服务，只是现有 Claudette 的客户端前端。不要把含敏感数据的仓库当作首次测试。

## 验证

```sh
python3 -m unittest discover -s desktop -v
```

无图形显示时，窗口测试跳过，协议单测仍可运行。窗口测试用本机假客户端验证实物控件和进程往返，不连接 SSH 或 Claude，不代表已验收真实 Claude Code 的认证、操作权限或断线恢复。真实环境先用无敏感内容的新项目，测试批准/拒绝以及原客户端重连。
