# sumire ドキュメント索引

sumire の文書はここから辿る。上流 oMLX 由来の参考資料 (`DESIGN.md`, `TESTING.md`,
`experimental/` など) は、sumire の配布面を説明するものではない点に注意。

## 使う

- [クイックスタート](quickstart.ja.md) — 起動から最初の応答、削除の選択肢まで
- [OpenCode 接続ガイド](opencode.ja.md) — プロバイダー設定、ツールと画像、動画 API
- [既知の制限](release/known-limitations.md) / [リリースチェックリスト](release/checklist.md)

## 保守する

- [保守ランブック](development/maintenance.ja.md) — 品質ゲート、DMG 検証、復元、回帰試験、検証実績
- [開発診断](development/runtime-debug.ja.md) — 隔離 DEBUG ルートと診断ファイル
- [bootstrap ワーカー設計](development/bootstrap-worker-design.md) / [macOS UI 規約](development/macos-ui.md)
- [安定性監査 alpha.12](development/alpha12-stability-audit.ja.md)

## 意思決定 (ADR)

`docs/decisions/` — 番号順が正。新しい決定は次の番号で追加し、本文からのみ参照する。

| ADR | 一行要約 |
| --- | --- |
| [0001](decisions/0001-fork-with-history.md) | 上流履歴を継いだ独立リポジトリ。同期は手動・レビュー付き |
| [0002](decisions/0002-product-namespace-and-paths.md) | `sumire/` 名前空間と sumire 専用パス。上流・共有キャッシュに落ちない |
| [0003](decisions/0003-two-process-private-ipc.md) | アプリ + ワーカーの2プロセス、非公開 socketpair IPC |
| [0004](decisions/0004-config-schema-single-source.md) | 設定は `contracts/` スキーマを唯一の情報源にする |
| [0005](decisions/0005-minimal-logging.md) | 通常運転はディスクに書かない最小ロギング |
| [0006](decisions/0006-update-trust-boundary.md) | 更新元は sumire の Releases のみ。署名と発信元を固定 |
| [0007](decisions/0007-in-ram-request-telemetry.md) | ダッシュボード集計は RAM 内 1 分バケット。ディスクに残らない |
| [0008](decisions/0008-tool-and-media-boundary.md) | ツールは実行せず仲介のみ。メディアは上限付きデータ URL のみ |
| [0009](decisions/0009-uninstall-ownership-boundary.md) | 削除は所有証明付き対象だけ。ゴミ箱移動、元モデルは保持 |

## リポジトリ規約

- [AGENTS.md](../AGENTS.md) — エージェントとコードの規約 (コマンド、面、テスト)
- [CONTRIBUTING.md](CONTRIBUTING.md) — 上流由来の開発手順
