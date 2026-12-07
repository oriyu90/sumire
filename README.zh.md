# sumire

在 Apple Silicon Mac 上本地运行 Qwen4 文本推理的独立菜单栏应用。内置 Python 和 MLX，无需安装 oMLX。

[English](README.md) · [日本語](README.ja.md) · [Português](README.pt.md) · [GitHub Releases](https://github.com/oriyu90/sumire/releases)

## 安装 alpha 版

1. 将 Apple Silicon 版测试 DMG 和 SHA-256 文件放在同一个目录。对于 alpha.12，请在该目录运行 `shasum -a 256 -c sumire-0.1.0-alpha.12-arm64.dmg.sha256`。
2. 打开 DMG，将 **sumire** 拖入 **应用程序** 后启动。应用使用 **ad-hoc 签名，未经 Developer ID 签名或公证**。macOS 可能阻止首次启动。仅当你信任下载来源时，才在 **系统设置 → 隐私与安全性** 中选择“仍要打开”（如果显示该选项）。不要关闭 Gatekeeper。
3. 首次启动时，请选择显示语言。完成设置后会保存此选择。
4. 在设置向导中选择 [oQ4e-mtp（35.2 GB）](https://huggingface.co/studio-rizi/Qwen4-35B-A3B-Uncensored-oQ4e-mtp) 或 [oQ2.5e-mtp（27.8 GB）](https://huggingface.co/studio-rizi/Qwen4-35B-A3B-Uncensored-oQ2.5e-mtp)。点击 **选择模型文件夹…** 可选空文件夹用于下载，或直接使用原位置的受支持模型，无需复制。自定义下载保存在所选文件夹的 `sumire-models` 目录下。
5. 点击 **开始下载并继续**，下载期间可按独立页面逐步确认并设置生成参数、预填充、缓存、并发与队列、API 地址、端口和密钥，以及 MTP（默认 **OFF**）和自动启动。下载失败时可保留设置并重试。点击 **确认设置** 后，下载完成时会自动验证文件并测试实际推理。点击 **取消** 会放弃未保存的设置并返回语言选择，不会删除已有模型或已下载完成的模型。

目标平台为 Apple Silicon 和 macOS 15 或以上。实际推理和 DMG 测试在 MacBook Pro（M1 Max、64 GB、macOS 27.0.1）上完成，并未据此认证旧版系统或其他硬件。

## API 连接

默认基础 URL 为 `http://127.0.0.1:8124/v1`，模型 ID 为所选的 `oq4e` 或 `oq2_5e`。在 **设置 → 连接** 中复制 API 密钥。支持 Chat Completions、Completions、Messages 和无状态 Responses 的文本 JSON 与 SSE 子集，以及 `/health` 和 `/v1/models`。并非完整实现 OpenAI 或 Anthropic API。

关闭设置窗口后，sumire 仍驻留在菜单栏，不在程序坞显示图标。设置可管理启动行为、查看模型目录、选择 MTP、更改 API 端口及查看连接和运行状态。端口和 MTP 在下次启动工作进程时生效。应用不保存对话文本，但启用 SSD 缓存后，提示词生成的预填充状态会保留在磁盘上；关闭缓存不会删除现有文件。MTP 关闭时可使用 Hot/SSD 缓存和多路并发。N-gram 常驻内存需要至少 96 GB 统一内存。局域网访问默认关闭；开启后为带密钥认证的明文 HTTP，请仅在受信任网络使用。

上下文总长度包含格式化后的输入和请求预留的输出。两个 Qwen4 35B 模型声明的上限均为 **1,048,576 个 token**；可设置 **262,144 至 1,048,576**，默认 **262,144**，较小的旧设置会在读取时提高到此值。可在向导或 **设置 → 生成 → 上下文** 中修改，重启工作进程后生效。模型声明的上限不代表每台 Mac 都能处理同等长度。

默认可使用格式化输入后的全部剩余上下文。未迁移的 4,096 和 131,072 输出上限按旧默认值迁移，其他自定义上限保留。明确指定的值若放不下，请求会被拒绝，不截断输入。

## 范围与支持

当前是 **仅支持 Qwen4 文本的 alpha 版**，同一时间运行一个模型。尚不支持工具调用、多模态、KV 缓存量化、独立 N-gram 存储、自动更新和完整卸载助手。[已知限制](docs/release/known-limitations.md) · [构建说明](packaging/README.md)

开发者：**Yuki_Orita** · [Discord](https://discord.gg/x7KXhNTD8M) · [X](https://x.com/InovateofRIZI)

## 许可证

基于 [jundot/omlx v0.8.5](https://github.com/jundot/omlx) 修改，保留上游 Apache-2.0 许可证及声明。[许可证](LICENSE) · [第三方声明](THIRD_PARTY_NOTICES.md) · [上游版本](upstream.lock.json)
