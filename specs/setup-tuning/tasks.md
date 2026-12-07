# 依存順

1. [P] 確認済みモデル候補を探索する（`LocalModelImport.swift`、検出テスト、M1）。
2. [P] 生成値をパースし、キューを改修する（`runtime/server.py`、APIユニットテスト、G1/Q1）。
3. schemaとRuntimeConfig、アプリのドラフトを接続する（`contracts/config.schema.json`、`runtime/config_adapter.py`、`bootstrap.py`、`AppConfig.swift`、`ServerProcess.swift`。G1/C1/C2/P1/Q1/A1）。
4. Qwen4推論パスに接続し、対応範囲と資源制約を検証する（`runtime/qwen4_text.py`、`engine.py`、Pythonテスト。G1/C1/C2/P1/Q1）。
5. 初回/再設定フロー・レビュー・ロールバックを更新する（`SetupSession.swift`、`WelcomeWindow.swift`、UIの紐付けと翻訳、Swiftテスト。全条件）。
6. 独立レビュー、固定環境テスト・実モデル確認、ビルド（QA・リリース文書・チェックサム。外部公開なし）。
