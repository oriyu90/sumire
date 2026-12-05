<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/icon-rounded-dark.svg" width="140">
    <source media="(prefers-color-scheme: light)" srcset="docs/images/icon-rounded-light.svg" width="140">
    <img alt="sumire" src="docs/images/icon-rounded-light.svg" width="140">
  </picture>
</p>

<h1 align="center">sumire</h1>
<p align="center"><b>在 Mac 上本地运行 Qwen4 的菜单栏应用</b><br>用 MLX 做 LLM 推理，全部从菜单栏管理。</p>

<p align="center">
  <img src="https://img.shields.io/badge/license-Apache%202.0-blue" alt="License">
  <img src="https://img.shields.io/badge/platform-Apple%20Silicon-black?logo=apple" alt="Apple Silicon">
  <img src="https://img.shields.io/badge/OS-macOS%2015%2B-lightgrey" alt="macOS 15+">
</p>

<p align="center">
  <a href="README.md">English</a> ·
  <a href="README.ja.md">日本語</a> ·
  <a href="README.pt.md">Português</a>
</p>

**sumire** 是一个独立的 macOS 菜单栏应用（不显示 Dock 图标），用
[MLX](https://github.com/ml-explore/mlx) 在本地运行
[Qwen4-35B-A3B](https://huggingface.co/studio-rizi)，并提供 OpenAI 兼容
API。它是从 [oMLX](https://github.com/jundot/omlx) v0.8.5 派生的独立产品，
详见下文[许可证](#许可证)。

## 目标模型

sumire 只支持 `studio-rizi` 的两个模型：

| variant | 仓库 | 状态 | 大小 |
|---|---|---|---|
| **oQ4e-mtp** | `studio-rizi/Qwen4-35B-A3B-Uncensored-oQ4e-mtp` | 正式、revision 已验证 | 约 35 GB |
| **oQ2.5e-mtp** | `studio-rizi/Qwen4-35B-A3B-Uncensored-oQ2.5e-mtp` | **未验证**（revision 待定） | — |

两者都带 MTP（multi-token prediction）。模型在首次设置时下载，保存在
sumire 专有的 Application Support 目录下。sumire 不读取、也不写入
oMLX 的数据、缓存或模型。

## 系统要求

- Apple Silicon Mac
- macOS 15 或更高版本
- oQ4e-mtp 约需 35 GB 可用磁盘空间（缓存另计）

开发基准机为 MacBook Pro（M1 Max / 64 GB）。

## 安装

1. 从 [GitHub Releases](https://github.com/oriyu90/sumire/releases)
   下载 `sumire-<version>-arm64.dmg`。
2. 打开 DMG，把 **sumire** 拖入 **应用程序（Applications）** 文件夹。
3. 从应用程序文件夹启动 sumire。

sumire 只出现在**菜单栏**——没有 Dock 图标，打开设置前也没有主窗口。

> **首次启动：** alpha 构建采用 **ad-hoc 签名、未公证**（尚无 Developer ID
> 签名和公证）。首次打开时 macOS 可能会阻止它。请在 **系统设置 → 隐私与
> 安全性** 中点按"仍要打开"允许一次，或在应用程序中右键点击应用选择
> **打开**。

## 连接

sumire 在以下地址提供 OpenAI 兼容 API：

```
http://127.0.0.1:8124/v1
```

API 密钥在设置过程中生成。sumire 没有 Dock 图标，请从菜单栏图标 →
设置的 **连接** 面板复制密钥。

```bash
curl http://127.0.0.1:8124/v1/chat/completions \
  -H "Authorization: Bearer YOUR_API_KEY" \
  -H "Content-Type: application/json" \
  -d '{
    "model": "oq4e",
    "messages": [{"role": "user", "content": "Hello!"}]
  }'
```

任何 OpenAI 兼容客户端都可以使用：把 base URL 指向
`http://127.0.0.1:8124/v1`，并使用设置中的密钥。

## 设置

从菜单栏图标打开设置。设置界面包括：

- **一般** — 语言、启动行为
- **模型与保存位置** — 模型 variant、下载／导入、保存位置（可指定外置
  SSD 卷）
- **内存** — 推理内存预算
- **缓存** — prefix 缓存与缓存存储
- **生成** — MTP **OFF / ON** 及生成相关设置
- **连接** — API 端点、端口、API 密钥（在此复制）
- **状态与维护** — 运行状态、日志／诊断、更新、完全删除

## 日志方针

sumire 以安静为设计目标：**正常时不向磁盘写日志**。请求、token、
prompt 和响应都不保存。只有需要处理的故障才会记录，为小型结构化事件，
并有严格的容量上限（最多几 MB）。需要更多细节时，可从设置启动有上限的
手动诊断会话。

## 完全删除

sumire 拥有自己的数据目录，可以删除它创建的一切——模型、配置、缓存和
事件——而 oMLX 和系统其余部分保持不动。（在此 alpha 中，专用完全删除
helper 尚未实现，见[已知限制](#已知限制-alpha)。）

## 支持

- Discord: <https://discord.gg/x7KXhNTD8M>
- X: <https://x.com/InovateofRIZI>

## 已知限制（alpha）

sumire 处于 **`v0.1.0-alpha.1`** 开发阶段。已知缺口：

- N-gram 独立存储：未实现
- KV 缓存量化：未实现
- 96 GB 级 Mac 的 RAM 模式：未验证
- 真实模型的端到端推理：尚未验证
- oQ2.5e-mtp variant：revision 未验证
- 本地化：6 个目标语言尚未完成
- 完全删除 helper：未实现
- 没有 Web 管理界面、没有量化创建功能（与上游 oMLX 不同）

详见 [docs/release/known-limitations.md](docs/release/known-limitations.md)。

## 许可证

sumire 派生自 [jundot/omlx](https://github.com/jundot/omlx) **v0.8.5**
的同一产品线，保持其 **Apache-2.0** 许可证，**并有修改**。上游的版权和
notice 得以保留，修改记录在仓库中（`upstream.lock.json`、
`docs/decisions/`）。见 [LICENSE](LICENSE) 和
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。

现阶段分发构建为 ad-hoc 签名、未公证。
