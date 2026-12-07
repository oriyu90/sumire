# 最適化変更のチェック表

この表は [現行設計仕様](spec.md) と [計測計画](plan.md) の実行順。今回このチェック表を作成しただけで、次の最適化を実施・承認した意味ではない。

| 順 | 作業 | 主な変更/確認先 | ゲート |
| --- | --- | --- | --- |
| 1 | 候補1件の仮説、基準 SHA、期待改善、許容退行と戻し方を記録 | 計測計画と実験メモ。まず実環境の有効設定を採取 | REL-1 |
| 2 | [P] 合成コーパスで現行出力・ルート・SSE・トークン境界を固定 | `tests/sumire/{unit,integration}`・`contracts`、Swift テスト | API-1 / INF-1 |
| 3 | [P] cold/warm・prefill・decode・応答・メモリの基準を採取 | `sumire/runtime/{engine,qwen4_text,server}.py`。ピンと計測設定も記録 | SYS-1 / INF-1 |
| 4 | 実験変更を限定。キャッシュ変更なら namespace・形式互換・ディスク予算も確認 | `sumire/runtime/prompt_cache.py`、MLX パッチとテスト | MOD-1 / CACHE-1 |
| 5 | 同条件の候補と基準を比較し、待機・切断・停止・idle 復帰を試す | `test_setup_runtime_api.py` / `test_idle_residency.py` / `test_prompt_cache.py`、実機 | INF-1 / MEM-1 |
| 6 | UI・同梱と既存設定を確認し、採用可否と残課題を明示 | `apps/sumire-mac`、リリースチェックリスト、保守手順 | UI-1 / REL-1 |
| 7 | 対象版の仕様と実測データを更新。一時ログと公開物を分離 | 本ディレクトリ、CHANGELOG、必要な README/非公開保守メモ | REL-1 |

[ P ] の作業は条件が揃えば独立可。ただし同一 Mac でメモリの大きな実モデルを同時に実行しない。承認なしに配布、デプロイ、ログイン項目の変更、元モデルの移動/削除を行わない。
