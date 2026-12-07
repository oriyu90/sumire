# sumire

在 Apple Silicon Mac 上本地运行 Qwen4 文本推理的独立菜单栏应用。内置 Python 和 MLX，无需安装 oMLX。

[English](README.md) · [日本語](README.ja.md) · [Português](README.pt.md) · [GitHub Releases](https://github.com/oriyu90/sumire/releases)

## 安装 alpha 版

1. 从 GitHub Releases 下载 Apple Silicon 版 DMG 和 SHA-256 文件，在下载目录中运行 `shasum -a 256 -c sumire-0.1.0-alpha.3-arm64.dmg.sha256`。
2. 打开 DMG，将 **sumire** 拖入 **应用程序** 后启动。应用使用 **ad-hoc 签名，未经 Developer ID 签名或公证**。macOS 可能阻止首次启动。仅当你信任下载来源时，才在 **系统设置 → 隐私与安全性** 中选择“仍要打开”（如果显示该选项）。不要关闭 Gatekeeper。
3. 首次启动时，请选择显示语言。应用会保存此选择。
4. 在设置向导中选择 [oQ4e-mtp（35.2 GB）](https://huggingface.co/studio-rizi/Qwen4-35B-A3B-Uncensored-oQ4e-mtp) 或 [oQ2.5e-mtp（27.8 GB）](https://huggingface.co/studio-rizi/Qwen4-35B-A3B-Uncensored-oQ2.5e-mtp)，点击 **Download and Start**。需要网络和足够的磁盘空间，无需账户或预先下载。如果已有官方模型，请选择使用现有模型文件夹。应用从原位置读取权重，不会复制或重新下载。请保留原文件夹。
5. MTP 默认为 **OFF**，也可选 **ON**。向导会检查文件并验证实际推理，完成后通过菜单栏管理服务。

目标平台为 Apple Silicon 和 macOS 15 或以上。实际推理和 DMG 测试在 MacBook Pro（M1 Max、64 GB、macOS 27.0.1）上完成，并未据此认证旧版系统或其他硬件。

## API 连接

默认基础 URL 为 `http://127.0.0.1:8124/v1`，模型 ID 为所选的 `oq4e` 或 `oq2_5e`。在 **设置 → 连接** 中复制 API 密钥。支持 Chat Completions、Completions、Messages 和无状态 Responses 的文本 JSON 与 SSE 子集，以及 `/health` 和 `/v1/models`。并非完整实现 OpenAI 或 Anthropic API。

设置可管理启动行为、Dock 图标、查看模型目录、选择 MTP、更改 API 端口及查看连接和运行状态。端口和 MTP 在下次启动工作进程时生效。应用不保存提示词或响应，只保留有容量限制的故障记录。

## 范围与支持

当前是 **仅支持 Qwen4 文本的 alpha 版**，同一时间运行一个模型。尚不支持工具调用、多模态、KV 缓存量化、独立 N-gram 存储、自动更新和完整卸载助手。[已知限制](docs/release/known-limitations.md) · [构建说明](packaging/README.md)

开发者：**Yuki_Orita** · [Discord](https://discord.gg/x7KXhNTD8M) · [X](https://x.com/InovateofRIZI)

## 许可证

基于 [jundot/omlx v0.8.5](https://github.com/jundot/omlx) 修改，保留上游 Apache-2.0 许可证及声明。[许可证](LICENSE) · [第三方声明](THIRD_PARTY_NOTICES.md) · [上游版本](upstream.lock.json)
