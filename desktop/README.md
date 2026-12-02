# Claudette Desktop：原生 Swift 版

Apple Silicon Mac（macOS 13 或以上）的单窗口聊天工具。SwiftUI 和系统框架实现界面；不需要 Python、Tk、Node 或 Xcode 来**运行**已经构建好的应用。应用内附固定版本的 Claudette 客户端及它需要的远端辅助程序，不替换系统 PATH 上的 claude，不修改远端部署方式。

## 使用

1. 解压后打开 Claudette Desktop.app。开发构建用临时签名，没有 Apple 公证；如系统阻止，请核对构建来源和校验值，不要关闭 Gatekeeper。
2. 填入你信任的 SSH 主机或别名，点击「选择项目」，再点「检查连接」。
3. 通过后点「开始会话」。在聊天里输入消息，Command+Enter 发送。命令和文件写入请求支持「仅允许这一次」或「拒绝」。

应用不自带 SSH 服务器或 Claude Code。远端仍要提前完成 [Claudette 的 SSH、Claude Code、SSHFS、nc 和沙箱配置](https://github.com/oshinop/claudette/blob/v0.3.0/docs/configuration.md#requirements)。本机要事先核对并信任 SSH 主机密钥，且支持无交互登录（推荐配置 SSH 密钥或 Agent）。连接检查不是 Claude 登录验收；它沿用 +doctor，可能自动安装或更新远端 Claudette 辅助程序。

MVP 不自动转发本机 Claude 凭据、自定义环境或调试协议日志；不导入项目及用户的额外 Claude 权限、MCP 设置。工具读取不逐项弹窗，远端可以读到提供给它的项目内容。目录选择不是系统沙箱，批准的 Bash 可用本机账户权限访问其他资源。请只连接可信远端，并用无敏感文件的项目试用。应用不单独保存聊天历史，但 Claudette 的正常会话存储不受此限制。

## 编译和验证

    sh desktop/test-swift.sh
    sh desktop/package-macos.sh

编译需要 macOS 和 Apple Swift/Xcode 命令行工具；生成 arm64 的 dist/Claudette Desktop.app。包内的 Claudette v0.3.0 四平台二进制来自 [上游发布](https://github.com/oshinop/claudette/releases/tag/v0.3.0)，打包脚本使用固定 SHA-256 检查，保持二进制内容不变。也可通过 CLAUDETTE_ENGINE_DIR 提供已经下载的同一批原始文件。原生 Swift GUI 与上游引擎是两个不同的构建来源。

脚本的协议和本机子进程测试不连 SSH 或 Claude；真实迁移验收应另测 Mac 开窗、真实 SSH 会话、审批拒绝与通过，以及断线恢复不重复执行。
