<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/icon-rounded-dark.svg" width="140">
    <source media="(prefers-color-scheme: light)" srcset="docs/images/icon-rounded-light.svg" width="140">
    <img alt="sumire" src="docs/images/icon-rounded-light.svg" width="140">
  </picture>
</p>

<h1 align="center">sumire</h1>
<p align="center"><b>Mac で Qwen4 をローカル推論するメニューバーアプリ</b><br>MLX による LLM 推論を、メニューバーからまるごと管理します。</p>

<p align="center">
  <img src="https://img.shields.io/badge/license-Apache%202.0-blue" alt="License">
  <img src="https://img.shields.io/badge/platform-Apple%20Silicon-black?logo=apple" alt="Apple Silicon">
  <img src="https://img.shields.io/badge/OS-macOS%2015%2B-lightgrey" alt="macOS 15+">
</p>

<p align="center">
  <a href="README.md">English</a> ·
  <a href="README.zh.md">中文</a> ·
  <a href="README.pt.md">Português</a>
</p>

**sumire** は、[Qwen4-35B-A3B](https://huggingface.co/studio-rizi) を
[MLX](https://github.com/ml-explore/mlx) でローカル実行し、OpenAI 互換 API を
提供する、単独の macOS メニューバーアプリです（Dock に表示されません）。
[oMLX](https://github.com/jundot/omlx) v0.8.5 から派生した別製品です。
詳細は [ライセンス](#ライセンス) を参照してください。

## 対象モデル

sumire が対応するのは `studio-rizi` の 2 モデルのみです:

| variant | リポジトリ | 状態 | サイズ |
|---|---|---|---|
| **oQ4e-mtp** | `studio-rizi/Qwen4-35B-A3B-Uncensored-oQ4e-mtp` | 正式・検証済み revision | 約 35 GB |
| **oQ2.5e-mtp** | `studio-rizi/Qwen4-35B-A3B-Uncensored-oQ2.5e-mtp` | **未検証**（revision 未確定） | — |

どちらも MTP（multi-token prediction）付きです。モデルは初回セットアップ時に
ダウンロードされ、sumire 専有の Application Support 配下に保存されます。
sumire は oMLX のデータ・キャッシュ・モデルを読まないし、書き込まない。

## 必要環境

- Apple Silicon Mac
- macOS 15 以降
- oQ4e-mtp 用で約 35 GB の空き容量（キャッシュ分は別途）

開発基準機は MacBook Pro（M1 Max / 64 GB）です。

## インストール

1. [GitHub Releases](https://github.com/oriyu90/sumire/releases) から
   `sumire-<version>-arm64.dmg` をダウンロードします。
2. DMG を開き、**sumire** を **Applications（アプリケーション）** へドラッグします。
3. Applications から sumire を起動します。

sumire は **メニューバー** にだけ表示されます。Dock のアイコンも、設定を
開くまでのメインウインドウもありません。

> **初回起動:** alpha ビルドは **ad-hoc 署名で未公証**です（Developer ID
> 署名・公証とも未実施）。初めて開くとき macOS がブロックすることがあります。
> **システム設定 → プライバシーとセキュリティ** の「そのまま開く」で一度だけ
> 許可するか、Applications 内でアプリを右クリックして「開く」を選んでください。

## 接続方法

sumire は OpenAI 互換 API を以下で提供します:

```
http://127.0.0.1:8124/v1
```

API キーはセットアップ時に生成されます。sumire に Dock アイコンはないため、
キーはメニューバーアイコン → 設定の **接続** 画面からコピーします。

```bash
curl http://127.0.0.1:8124/v1/chat/completions \
  -H "Authorization: Bearer YOUR_API_KEY" \
  -H "Content-Type: application/json" \
  -d '{
    "model": "oq4e",
    "messages": [{"role": "user", "content": "Hello!"}]
  }'
```

OpenAI 互換クライアントなら何でも使えます。base URL を
`http://127.0.0.1:8124/v1` に指定し、設定画面のキーを使ってください。

## 設定画面

メニューバーアイコンから設定を開きます。設定画面には以下があります:

- **一般** — 言語、起動時の動作
- **モデルと保存先** — モデル variant、ダウンロード／インポート、保存先
  （外付け SSD ボリュームも指定可能）
- **メモリ** — 推論メモリ予算
- **キャッシュ** — prefix キャッシュとキャッシュ保存先
- **生成** — MTP の **OFF / ON** と生成関連の設定
- **接続** — API エンドポイント、ポート、API キー（コピーはここ）
- **状態と保守** — 実行状態、ログ／診断、更新、完全削除

## ログ方針

sumire は静かであることが設計方針です: **正常時はログをディスクに記録しません**。
リクエスト・token・プロンプト・応答は保存されません。記録されるのは対応が必要な
障害だけで、小型の構造化イベントとして厳密な容量上限（数 MB）を守ります。
詳しい情報が必要なときだけ、設定から制限付きの手動診断セッションを開始できます。

## 完全削除

sumire は専有データディレクトリを持ち、自分が作成したもの（モデル・設定・
キャッシュ・イベント）をすべて削除できます。oMLX や他のシステムファイルは
そのまま残ります。（この alpha では完全削除専用 helper は未実装です。
[既知の制限](#既知の制限-alpha) を参照。）

## サポート

- Discord: <https://discord.gg/x7KXhNTD8M>
- X: <https://x.com/InovateofRIZI>

## 既知の制限（alpha）

sumire は **`v0.1.0-alpha.1`** の開発段階です。既知の制限:

- N-gram の別置きストレージ: 未実装
- KV キャッシュ量子化: 未実装
- 96 GB クラスの RAM モード: 未検証
- 実モデルによる推論の E2E: 未検証
- oQ2.5e-mtp variant: revision 未検証
- 翻訳: 6 ロケール目標のうち未完成
- 完全削除 helper: 未実装
- Web 管理画面・量子化作成機能は無し（上流 oMLX と異なる）

詳細: [docs/release/known-limitations.md](docs/release/known-limitations.md)。

## ライセンス

sumire は [jundot/omlx](https://github.com/jundot/omlx) **v0.8.5** の同一プロダクト
からの派生で、**Apache-2.0** を維持し、**変更を加えています**。上流の著作権・
notice は保持され、変更点はリポジトリに記録されています
（`upstream.lock.json`、`docs/decisions/`）。[LICENSE](LICENSE) と
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) を参照してください。

配布ビルドは現段階で ad-hoc 署名・未公証です。
