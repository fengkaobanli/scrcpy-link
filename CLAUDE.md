# CLAUDE.md

本仓库的唯一 AI 工程规范与索引入口为 **[AGENTS.md](AGENTS.md)**。在开始阅读代码、修改文件、运行构建或发起提交之前，请先完整阅读 `AGENTS.md`，并按其路由表按需加载对应分册：

- 全局架构与模块地图：[docs/architecture.md](docs/architecture.md)
- iOS / iPadOS 开发与排坑手册：[docs/ios-guide.md](docs/ios-guide.md)
- Android 伴生端开发手册：[docs/android-guide.md](docs/android-guide.md)
- 伴生通道协议 v3 契约：[docs/companion-protocol.md](docs/companion-protocol.md)
- 远程相机与震动协议（SCAM / SCMC v1）：[docs/remote-camera-protocol.md](docs/remote-camera-protocol.md)
- 开源贡献与提交流程：[CONTRIBUTING.md](CONTRIBUTING.md)

> 本机私有调试参数（如真机 UDID、个人 Team ID、局域网 IP）禁止写入本仓库；如需本地补充，请使用被 `.gitignore` 忽略的 `AGENTS.local.md` / `CLAUDE.local.md` 或仓外目录。
