# 作業順

- [x] T01 現行構成と基準SHA、OpenCode 版、既存文書の差分を記録。仕様・設計を決める（全項目）。
- [x] T02 [P] `Sources/Menubar`・`Sources/App` のメニューとダッシュボード UI。モデル・診断は設定から使えること（UI1, D1）。
- [x] T03 [P] `sumire/runtime/engine.py`, `qwen4_text.py` とネイティブの非公開 IPC・24h集計・単体試験を接続（D2）。
- [x] T04 [P] `Sources/App` と `Sources/Config` に削除計画（所有境界）、確認表示、停止→実行→終了、隔離テスト（U1, U2）。
- [x] T05 [P] `sumire/runtime/text_api.py` / `server.py` とQwen4のチャットテンプレートにツール入出力とSSEを追加し、会話の往復を検証（P1, P3）。
- [x] T06 モデルパス・依存の監査後にメディア正規化、Qwen4 の視覚前処理、動画フレーム上限、画像／動画入力試験（P2, P3）。
- [x] T07 前回の未コミット文書を保ったまま当該記述を更新し、全回帰、MacBook隔離GUI・実モデル・OpenCode、配布段階の監査（全項目）。Swift 49件／Python 128件、隔離 GUI、両モデル、OpenCode 2.2.7、署名済みローカル候補のワーカーで合格。本番の削除・導入・公開は実施しない。
