# alpha.12 安定性監査 — 長文応答と復旧（Python / 契約側）

監査: stability-pm（重量級PM・lightweight、Python runtime / contracts 担当）。確認日: 2026-12-08 JST。
基準: `main @ 992c29762d529c51e3506e1b20b90a24266ed991`（MacBook Pro M1 Max、製品ルート `/Users/yuki/Places_M1/App開発/sumireの開発/sumire`）。
対象タスク: `specs/alpha12-reliability/`（G1・I1・I2・C1 の Python/契約側。Swift・DMG・実モデル検収は Main）。
runbook: [maintenance.ja.md](maintenance.ja.md) §2 の `make test contracts lint`。

> **版の注記:** 以下の既定値・移行方針と実測ログは元候補 `0cb5b654` の記録。改訂候補 `b8b358c2` では、標準は入力後の残り枠、総枠は262,144〜1,048,576、未移行の4,096/131,072出力値と下限未満の総枠は読み込み時に移行する。改訂仕様は [仕様書](../../specs/alpha12-reliability/spec.md) を参照。改訂版は Python 114件、Swift 43件、oQ2.5e の262,144指定と省略・Hot/SSD、oQ4e のMTP/EOF、DMG検証に合格した。長さ指定の受理であり、その長さの実生成完走ではない。

## 1. 基準・upstream ピン・配布経路（T01）

- HEAD = 基準 SHA一致（`git rev-parse HEAD` 実測）。追跡外: `apps/sumire-mac/sumire.xcodeproj/`、`packaging/_venvstacks_resolved.toml`、`specs/alpha12-reliability/`（いずれも取り込まない）。
- [upstream.lock.json](../../upstream.lock.json): jundot/omlx **v0.8.5 @ `318f6c65e1ba74772233e67b0c0e1b094f5ba96c`**、mlx 0.32.5、mlx_lm `0d4d3d0…`、mlx_vlm `36494b4…`、transformers 5.25.1、CPython 3.11.10（embedded layer）。実測の検証用 export は CPython **3.11.15**（`_work/python-layer.CzJBVa/locked-export`）。
- 製品ルート直下の `omlx/` は**空ディレクトリ**（git 管理ファイルなし・.gitmodules なし）。upstream コードの vendoring は行わず、ピンは upstream.lock.json と [packaging](../../packaging/README.md) の venvstacks export が正本。
- 配布経路（alpha.11 基準 §2 の維持確認）: `apps/sumire-mac` と `sumire.runtime.bootstrap`。リポジトリ内の旧 oMLX 開発用 CLI/サーバー・admin/web・ベンチマーク（`sumire/api/`、`tests/` 直下の legacy テスト等）は配布面ではない。Qwen4 互換配線は `sumire/patches/mlx_vlm_qwen4_exp_compat/`（chat.py・ple_load_resources.py・residency.py・vendor）と `sumire/models/vlm.py` 側。
- 監査時点の diff: 私側の差分は 7 ファイル +410/−21（§5）。Main の Swift 側変更と並行して作業ツリーに共存（commit は Main が統合）。

## 2. 生成設定の契約決定（G1・I1）

| 項目 | 決定 | 根拠 |
| --- | --- | --- |
| `generation.max_tokens` schema | **1..1_048_575**（旧 32768 から引上げ）。Swift `SetupTuning.Generation.outputRange = 1...(modelMaximum-1)` と一致 | G1「出力の上限と総枠を区別」、Swift draft |
| 既定値 | 新規・未設定 = **131_072**。保存済みの `current.json` 値は無変更有効（以前保存の 4096 を据置換しない・強制マイグレーションなし） | G1「新規・未設定の既定は 131,072」「既存の保存値を無断変更しない」 |
| cap ≥ 総枠の組合せ | `_apply_to_settings` の raise（"Output limit must leave room…"）を撤廃し、`config.prepare` の **warnings** に「暗黙出力は残り枠へ clamp」を報告。apply は成功・保存値不変 | Main の Swift draft（cap ≥ total context 許容）と整合。G1「実行速度や最大長の実機完走を既定値から保証しない」 |
| 明示リクエスト | `max_tokens` / `max_completion_tokens` / `max_output_tokens`: int ≥1 かつ ≤ 保存 cap（超過 → 400・detail に上限値）。prompt+明示 ≤ 実効総枠（超過 → **切り捨てず 400**・ContextLimitExceeded に内訳数値） | I1「明示指定が総枠を超える場合は切り捨てず拒否」、alpha.11 §6.2「要求出力は設定上限を超えられない」 |
| 明示 null / boolean | baseline の整数必須へ退行させない: `limit_field in body` で明示を検知し、`null`/`true`/`false` → 400 "Invalid output token limit"（省略扱いにしない） | Main の diff レビュー（退行防止） |
| 省略リクエスト | **min(保存 cap, 実効総枠 − prompt tokens)** へ clamp（拒否しない）。残り枠 ≤0 なら prompt 単独で総枠超過として 400 | I1「暗黙の出力既定値は残り枠まで」。実効総枠 = min(運用設定, profile, 実チェックポイント text_config) は従来どおり |
| 解決点 | clamp/検証はトークナイズ**後**・prefill 前（`EngineManager._text_events`）。実効総枠判定は実 tokenizer の ID 数を使用 | I1「入力はトークナイズ後に判定」 |

実装位置: [config.schema.json](../../contracts/config.schema.json)（max 引上げ + description）、[config_adapter.py](../../sumire/runtime/config_adapter.py)（既定 131_072・raise 撤廃・warning）、[server.py](../../sumire/runtime/server.py)（省略時 None・cap 超過 400 细化）、[engine.py](../../sumire/runtime/engine.py)（None 解決 = clamp）。IPC ハンドシェイク・スキーマの key 集合は不変（境界値と既定のみ変更）。

## 3. 時間制限の監査（I2「キュー待ちの期限と処理時間を分離」）

- `admission.queue_timeout_seconds`（既定 300・schema 10..3600）は **admission 待ち行列専用**: `AdmissionController.acquire` の deadline 超過で 503 + `Retry-After: 5`（server.py:85-96）。生成処理時間にはかからない。
- **生成総時間の上限は現行なし**。131,072 tokens の長文出力は 5 分で打ち切られない（実測完走は Main の smoke）。`IDLE_RELOAD_TIMEOUT_SECONDS = 300`（アイドル後再ロード待ち）と uvicorn `timeout_graceful_shutdown = 3` は別系統。
- 結論: **新規 tuning key は追加しない**。5 分を「既定の生成時間」として流用しない（plan.md）。GUI には queue_timeout を「待ち行列の期限」として表示する想定（U2・Main）。
- **切断監視（I2・統合版）**: リクエスト本文を受信した後、モデル再ロード待ち、初回フレーム待ち、非ストリームの生成中を監視する。`request.receive()` の `http.disconnect` を直接待ち、切断または親タスク取消時は処理・監視両タスクを `finally` で回収してから `aclose()` とアドミッション枠の解放に進む。切断時の 499 は内部処理上の結果であり、閉じた接続への配信は保証しない。SSE 開始後は `_ManagedStreamingResponse` と ASGI サーバーの切断処理が担当する。

## 4. IPC EOF / orphan 監査（R1 の Python 側）

- worker は stdin（socketpair FD0・`SUMIRE_IPC_FD=0`）の EOF で `ControlProtocol.run()` が break → finally で `server_manager.stop()` + `engine_manager.shutdown()` → **exit 0**。Swift 死後に worker が orphan にならない。
- worker SIGKILL 時、parent 側 recv は EOF（`b""`）を返す。Swift の terminationHandler（ServerProcess.swift:423）と読み取りタスクが終了を検知できる。
- handshake semantics は不変: `runtime.ready` event・`worker_epoch`・直近 64 ID の冪等キャッシュ・256 KiB frame 上限。
- 新規回帰: `test_parent_close_terminates_worker_without_orphan`（親クローズ → worker exit 0・ポート解放）、`test_worker_sigkill_yields_parent_eof`（SIGKILL → parent EOF・returncode -9）。

## 5. 実装・検証記録（T02 Python 側）

変更ファイルと SHA-256（統合版 `0cb5b654`・2026-12-08 実測）:

| ファイル | SHA-256（先頭12） | 差分 |
| --- | --- | --- |
| contracts/config.schema.json | `52fbdf62416a` | +description・max 32768→1048575 |
| sumire/runtime/config_adapter.py | `f1263b723e30` | 既定 131_072・raise 撤廃・warning |
| sumire/runtime/server.py | `06f6f6927faa3` | 省略時 None・cap 超過 400 细化・null/bool 退行防止・切断監視 |
| sumire/runtime/engine.py | `bd93d2267a9d` | _text_events の None 解決（clamp） |
| tests/sumire/unit/test_config_adapter.py | `1af4f33e73d1` | 既定/保存値/warning/境界・99999→1048576 置換 |
| tests/sumire/unit/test_setup_runtime_api.py | `16451001eddc` | TestImplicitOutputBudget（6本）+ null/bool（2本）+ TestNonStreamDisconnect（1本） |
| tests/sumire/integration/test_bootstrap_roundtrip.py | `c83240bc509c` | EOF/orphan（2本） |

計測（MacBook・locked-export cpython-3.11.15 + framework-mlx-base site-packages: fastapi 0.165.2 / jsonschema 4.26.0 / uvicorn 0.55.0）:

- **baseline（基準 SHA・編集前）**: `Ran 99 tests in 5.146s — OK`、contracts 5 ファイル valid、lint（構文）pass。
- **DMG 対象の統合版**: `Ran 113 tests in 7.513s — OK`（+14 = budget 6 + null/bool 2 + EOF 2 + config_adapter 3 + disconnect 1）、contracts valid、lint pass、`git diff --check` clean（EOF 空行修正込み）。
- コマンド: `make test contracts lint PYTHON="$SUMIRE_PYTHON_EXPORT/cpython-3.11/bin/python3.11"`（PYTHONPATH=framework-mlx-base site-packages）。ログ: `_work/stability-alpha12-pm/make-test-after.log`（自己専用スクラッチ）。
- 新規テストの要点: 省略時 clamp（保存 cap 4096 + 総枠 8192 + prompt 8000 → 実効 192）、prompt が総枠を満たす時の 400、明示 cap 超過 400（detail に上限値）、明示が総枠超過時の切り捨てなし 400（数値付き）、stream 経路の clamp、`data: [DONE]`、明示 null/bool → 400（completions と chat の max_completion_tokens）、非stream生成中の切断 → 499 + generator close + 後続リクエストが枠を得る。

## 6. 公開一次資料と配布実装の照合（T01/T04）

Main による確認: 2026-12-08 JST。上流機能の説明と、この候補で検証した機能を分ける。

- [oMLX v0.8.5 の固定 README](https://raw.githubusercontent.com/jundot/omlx/318f6c65e1ba74772233e67b0c0e1b094f5ba96c/README.md) は `EnginePool`＋`Scheduler`＋`BatchGenerator` と、共有・CoW 対応のページ単位キャッシュを記載。sumire 配布版はこの汎用サーバーを起動せず、単一モデル・単一 MLX 所有スレッドに限定する。MTP OFF で要求を交互処理するが、上流の連続バッチ処理と同一ではない。多モデル入れ替え、分散、Web 管理、ツール・画像は今回の配布範囲外。
- キャッシュは上流のページ形式を持ち込まず、[Qwen4 テキスト経路](../../sumire/runtime/qwen4_text.py) の pristine prefill を [PromptCache](../../sumire/runtime/prompt_cache.py) に保存。モデル revision・prefix token・prefill の刻みを分離し、QSA の K/V と補助配列、recurrent state を含めて復元する。生成中や MTP の投機状態を再利用しない。上流の Affine4/8 KV 圧縮や別置き N-gram はこの形式との互換性・正答性を確認しておらず未採用。破損・異なる revision のミス扱いは回帰試験、RAM/SSD 復元結果の一致は実モデルで確認。
- [ASGI HTTP 仕様 2.5](https://asgi.readthedocs.io/en/stable/specs/www.html#disconnect-receive-event): 受信側 `http.disconnect` と送信側例外は競合し得る。非ストリームや初回フレーム前に送信例外だけを待たない。切断後の枠解放は回帰で確認したが、長い MLX prefill カーネルの途中で即取消できる保証ではない。
- [Apple AppKit の `.accessory` 資料](https://developer.apple.com/tutorials/data/documentation/appkit/nsapplication/activationpolicy-swift.enum/accessory.json) は `LSUIElement=1` に対応し Dock アイコンなしと明記。通常のアプリメニューとは別の `NSStatusItem` で設定・接続・診断・終了を提供し、隔離 GUI で再表示と子回収を確認。

### 委任レビューの記録

- 上流・ASGI・AppKit の照合は Main が上記一次資料で実施。元候補の公開資料調査の委任結果はこの記録の根拠に含めていない。
- 改訂候補 `b8b358c2` は `limits-review` が読み取り専用で独立確認。Python と Swift の設定、スキーマの範囲、旧既定の移行と再保存後の上限維持でリリースを止める指摘なし。テスト・実機試験は Main の実行記録を参照。

## 7. 未検証・残作業

- DMG 同梱ランタイムの実モデル試験は合格。oQ2.5e OFF で 128K 上限を指定して短く正常終了、Hot/SSD 復元で応答一致と SSE 完了。oQ4e ON で draft 13 回、親 IPC EOF 後 exit 0。詳細は MacBook のローカル QA レポートに記録。128K の生成完走、長時間 prefill 中の実クライアント切断は未検証。
- alpha.11 からの持ち越し: 1,048,576 tokens 実生成、96 GiB 級常駐、LAN 他端末、実ログアウト/ログイン 等は未検証のまま。
- 注意点（ツール運用）: MCP file_* のパス解決が不安定な案例あり（再試行で解消・sha256 と git status で盲点確認）。パスは「sumireの開発」で固定し、terminal は $HOME/find ベースでディレクトリ名直打ちを避けた。