# 最適化：計測・検証計画

基準は [現行設計仕様](spec.md) の alpha.11。以下は**今後の計測計画**であり、新規ベンチマークの実績ではない。既存実測の条件は仕様 §7 と [保守手順](../../docs/development/maintenance.ja.md) を参照。

## 実験設計

1. **比較の起点**: 正確なソース SHA、依存ロック、機種/チップ/物理 RAM、macOS/SDK、電源モード、モデル ID・revision、MTP、N-gram の実効モード、論理/実効総枠、prefill step、active/queue、Hot/SSD 状態と保存先を記録。元モデルを不変にし、同じ Mac 上の他の大きなモデル負荷を避ける。baseline を先に測り、candidate は**変更1点**で同じ条件、同じ固定の非機密入力、同じ試行順の組合せで比較する。
2. **フェーズ分け**: ワーカー起動→HTTP ready、cold load→engine ready、loaded cold-cache、Hot-hit、SSD-hit（別プロセスも）、idle release→次回 ready を区別。OS page cache が温かい状態は「cold disk」と呼ばない。ストレージとモデルの起動状態、再試行・ウォームアップ最大回数を記録。
3. **正しさを先に比較**: temperature 0、固定 corpus、同一フォーマット・tokenizer 確認。応答テキスト、可能なら内部 token ID 列、入出力件数と終端理由、API 状態/HTTP エラー、SSE 再構成と usage の比較を先に行う。温度ありの結果の完全一致を一般化せず、別試験で出力分布を評価。失敗した試行を性能統計から黙って除かない。
4. **反復**: 短いセルは初回の予熱と本試行を分け、本試行は目安10回以上。高価な長文はまず3回を目安とし、信頼性を得られなければ分位数を結論に使わない。n、各値、cold/warm 区分、中央値、必要な標本数がある場合のみ p95、範囲、異常値の説明を残す。機種間の差を同じベンチマークの改善率に混ぜない。

## 観測と判定

| 指標 | 計り方・落とし穴 |
| --- | --- |
| 初回応答 | HTTP 発行→最初の内容差分（SSE開始フレームだけを初トークンと数えない）。可能なら admission 待ち / reload / tokenize / prefill も monotonic clock で分離。 |
| 生成速度 | 実 output token 数と decode 時間を使う。文字数/バイト数や SSEイベント数から推定しない。完走とキャンセルを別集計。 |
| メモリ | 親と子のプロセスを別計測し、ロード後・prefill peak・decode peak・解放後を測る。MLX の active/peak/cache を取る場合は利用可能な API と計測区間を記録し、プロセス footprint と同じ値とみなさない。system swap/pressure と SSD の増分は別。 |
| キュー | active/waiting の負荷別に admission wait と再試行数/timeout、切断後の回復を測る。IPC の暫定 `waiting` と `ram` を実数として使わない。 |
| キャッシュ | 同一 prefix あり/なし、Hot/SSD/無効、境界・破損を分ける。ヒットカウンターと warm/cold の出力一致、ディスク容量・件数・書込量を確認。原文、認証値、SSD 本体を記録しない。 |
| アイドル | 最後の推論→解放、次回 admission→ready→内容差分、復帰回数、同時初回の待ち時間を別に測る。RSS がゼロになることを求めず、モデル解放と他メモリを区別する。 |

## 最小回帰マトリクス

| セル | 条件（変更箇所に応じて追加） | 合格条件 |
| --- | --- | --- |
| A | stub + IPC + schema + Swift | SYS-1/UI-1/API-1。既存 suite/ルート監査に合格。runtime 実測の代用ではない。 |
| B | 両 variant × MTP OFF/ON、短文、JSON/SSE 4 API、ASCII/日本語/特殊文字 | MOD-1/API-1/INF-1。決定的な出力/usage/終端が同等。MTP ON の draft 呼び出し > 0、OFF は 0 を確かめる。 |
| C | OFF で active 1 と 2～4、ON で単一。短・長混在、FIFO、満杯、切断、再接続 | INF-1。Iterator が解放され、次の要求/停止が詰まらない。並行入場と並列 GPU 実行を混同しない。 |
| D | 2K級・32K級→64K→既測 256K、prefill step を一つずつ変更。境界 −1/等号/+1 | INF-1。超過は prefill 前 400。1M は別の高負荷実験として事前に時間/メモリ上限を決め、過去の 1M 設定確認を 1M 完走とは扱わない。 |
| E | OFF で cold/Hot/SSD、prefix 同/異、編集中断、壊れたキャッシュ、予算縮小。ON ではキャッシュ非使用 | CACHE-1。ヒットでも cold と出力同等。ミスへ退避、別のプロファイルや prefill 実験が混ざらない。 |
| F | 0分と1分、復帰競合、未知モデル/401/health/list、明示 unload | MEM-1。idle と明示 unload の違いを保持し、重みのロードは決められたときだけ一度。 |
| G | stock release の bundle、cold 初回/既存設定アップグレード、DMG checksum・署名 | UI-1/REL-1。debug 環境と release を区別。macOS 15、ログイン、LAN、96 GiB と耐久は該当実機で別記。 |

## 優先順・リリースゲート

- **P0 計測の再現性**：アプリ/UI と推論を切り分け、現行にない数値の計測は一時/内部の集約カウンターに限る。公開 API・ログ・設定キーの追加は別仕様で承認する。
- **P1 prefill の時間とメモリ**：step と Hot/SSD の効果を同一 prefix で一変数ずつ確認。MTP と相互に混ぜない。
- **P1 応答のばらつき**：OFF の交互実行、待ち行列、切断時の回収、idle 復帰を負荷別に測定。平均だけの改善で tail の悪化を隠さない。
- **P2 構造変更**：KV 量子化・別置き N-gram・依存更新は別設計。モデル品質/形式互換/破損検知と元に戻せる手順が揃うまで既定にしない。
- 計測前に改善対象（例：同一条件で median TTFT を10%以上短縮）と許容退行（例：peak memory と p95 の上限）を設定する。ここでの例は**製品の性能約束ではない**。機能回帰、資源上限破り、測定条件不一致、改善率が測定ばらつき内なら採用しない。実験ごとに差分と依存を一緒に戻せるようにし、私有キャッシュ形式更新は旧 snapshot を誤読しない方法を用意する。
