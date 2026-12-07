# sumire worker bootstrap — implementation design (W1, lead-authored)

> **初期設計の記録（履歴資料）**。alpha.11 の正本は [現行設計仕様](../../specs/alpha11-baseline/spec.md) と [保守ランブック](maintenance.ja.md)。以下の `-I`、FD、キー受け渡し、モデル import、loopback 専用、待機/文脈既定値、一部の IPC メソッドやログ・削除基盤の設計はそのまま現行ではない。計画書 v2.4 を実装する初期段階の判断として残す。

## 1. 起動

```
<app>/Contents/Resources/Python/cpython-3.11/bin/python3.11 -I -B -m sumire.runtime.bootstrap
```

- cwd: native が渡す `Runtime` ディレクトリ。`PYTHONPATH` は native が設定（`-I` は site と PYTHON* を無視するため、`sys.path` へ明示追加する方式に統一する）。
- `-I` によりユーザー site と環境変数が無効化されるため、bootstrap は**最初の行**で次を行う:
  1. `SUMIRE_IPC_FD`（既定 3）と `SUMIRE_ROOT` / `SUMIRE_CONFIG_PATH` / `SUMIRE_INSTALLATION_ID` を読む。
  2. 必須値が欠落・不正なら **何もせず exit 78（EX_CONFIG）**。stdout/stderr へは書かない（親は exit code で判断）。
  3. `SUMIRE_ROOT` を realpath で解決し、`sumire` / `sumire-dev` 末尾名と installation marker（`Ownership/installation.json`）を検証する。失敗は exit 78。
  4. `sys.path` に `SUMIRE_PACKAGE_PATH`（native が `<app>/Contents/Resources` を渡す）を先頭挿入して `sumire` を import 可能にする。設定 TOML/JSON から任意 path を読まない。
- stdout/stderr は `/dev/null` へ向ける。例外は IPC event `WORKER_FATAL` として親へ送る（内容は code のみ。repr/stack の文字列は送らない）。
- 環境変数 `HF_*`/`XDG_*`/`TMPDIR` は native が allowlist 生成して渡す。bootstrap は HF を import する前に `HF_HUB_DISABLE_TELEMETRY=1` 等が未設定なら自前で設定する（防御的再設定。値は SumirePaths 由来で native と一致）。

## 2. IPC

- 親が `socketpair(AF_UNIX, SOCK_STREAM)` を作り、子側 FD を継承させる（`SUMIRE_IPC_FD`）。
- frame: `4 byte big-endian 長 + UTF-8 JSON`、最大 256 KiB。超過・不正 JSON・未知 `protocol_version` はエラー応答（`CONTROL_PROTOCOL_ERROR`）。
- 方向:
  1. worker → native: `{"protocol_version":1,"kind":"event","event":"runtime.ready","worker_epoch":uuid,"build":"..."}`
  2. native → worker: `{"protocol_version":1,"kind":"request","id":"...","method":"runtime.hello","params":{...}}`
  3. worker → native: `{"protocol_version":1,"kind":"response","id":"...","ok":true,"result":{...}}` または `{"kind":"response","ok":false,"error":{"code":"...","message_key":"...","params":{...}}}`
  4. 進捗: `{"kind":"event","event":"operation.progress","operation_id":"...","phase":"...","progress":{...}}`
- 応答は 5 秒以内の ack（長処理は operation ID を返して進捗 event）。
- `worker_epoch` を受領した後、native は epoch を照合し、旧 epoch の event を捨てる。
- 同一 `id` の再送は同じ結果を返す（epoch 内の直近 64 件をキャッシュ）。

### methods

| method | params | result |
|---|---|---|
| `runtime.hello` | `native_epoch`, `installation_id`, `config_path` | `protocol_version`, `build`, `config_revision`, `capabilities` |
| `runtime.status` | — | `state`, `effective`, `active`, `waiting`, `ram`(bytes), `model_variant`, `mtp_effective` |
| `config.prepare` | `patch`(部分設定), `expected_config_revision` | `candidate_revision`, `apply_mode`(`immediate`/`next_request`/`reload`/`listener`), `warnings[]` |
| `config.apply` | `candidate_revision` | `applied_revision`, `effective` |
| `config.abort` | `candidate_revision` | `ok` |
| `engine.prepare` | `variant` | `operation_id`（ロードは非同期。完了 event `engine.ready`/`engine.failed`） |
| `engine.unload` | — | `ok` |
| `model.import` | `variant`, `source_dir` | `operation_id`（コピー＋sha256/サイズ/index/config/tokenizer 検証） |
| `model.verify` | `variant` | `operation_id` |
| `cache.clear` | `scope`(`prefix`/`hot`) | `ok`, `removed_bytes` |
| `diagnostics.start` | `minutes`(≤10) | `ends_at` |
| `diagnostics.stop` | — | `ok` |
| `worker.shutdown` | `mode`(`drain`/`cancel`) | `ok` |

## 3. 状態機械（`runtime.status.state`）

`starting` → `idle_unloaded` → (`loading`) → `ready` ⇄ `busy` → `draining` → `stopped`。
`suspended` / `recovering` / `blocked` は native Supervisor が導出値を持つ（worker が終了していれば `covering`）。worker が `blocked` を返す場合は `blocked_reasons[]` を付ける。

## 4. 設定

- 読み込みは `SUMIRE_CONFIG_PATH` の JSON 1 本のみ。存在しなければ組み込み初期値（`sumire/runtime/config_adapter.py` の `DEFAULT_CONFIG`）を使うが、native は setup 完了までこの経路を使わない。
- スキーマ検証は `contracts/config.schema.json` を jsonschema で適用。未知 field・型不正・製品制約違反は `CONFIG_INVALID` で拒否。
- 適用: `immediate` は次 request から / `next_request` は sampling 既定等 / `reload` は drain → 再構築 / `listener` は port 変更。reload 失敗時は直前の `last-good` へ戻し `CONFIG_APPLY_FAILED`。
- MTP は `generation.mtp_by_variant` で variant 別に保持。実効値は `effective.mtp` に返す（`off`/`on`/`request_fallback`/`blocked`）。

## 5. モデル profile と import

- `profiles/models/oq4e.json` / `oq2_5e.json` は repo 内固定。`status` は `verified` / `pending_verification`。
- `model.import` は `source_dir`（ローカルフォルダ）から `SUMIRE_ROOT/Models/<variant>/<revision>/` へ**同 volume なら clone (`cp -c`)、別 volume なら copy**。
- 検証: 必須ファイル存在、`model.safetensors.index.json` の weight_map に列挙された各 shard の実サイズ、`config.json` の arch 名 `qwen4_moe`、tokenizer ファイル（`encoding_qwen4.py`, `tokenization_qwen4.py`, `tiktoken.model`, `chat_template.jinja`）の存在とサイズ。sha256 は shard ごとに計算し `manifest.sha256` に保存（初回のみ。以後はメタデータ比較）。
- 完了時に `Ownership/imported.json` に variant/revision/source/bytes/sha256 を記録（台帳の一部）。
- `status: pending_verification` の profile は import を許可するが、UI/API で「未検証」と表示し、sha256 は入力ディレクトリ由来のローカル値を記録する（HF の公開値と照合できないため `hash_source: "local_import"` とする）。

## 6. API（公開面）

- bind は `127.0.0.1` のみ。port は設定値（既定 8124、dev は native が 8125 を渡す）。
- route allowlist（`contracts/api-routes.json`）: `GET /health`, `GET /v1/models`, `POST /v1/chat/completions`, `POST /v1/completions`, `POST /v1/messages`, `POST /v1/responses`（stateless のみ）。それ以外は 404。
- `/admin*`, `/chat*`, Web 静的 asset, benchmark, audio, embeddings, reranker, cluster, MCP, websearch は**配布ビルドで未登録**。`SUMIRE_DEV_ADMIN=1` でも登録しない（alpha）。
- uvicorn: `access_log=False`, `workers=1`, `reload=False`, `log_config=None`（自前で root を遮断）。
- auth: `Authorization: Bearer <api_key>` を native が生成し Keychain に保存。worker は native から `SUMIRE_API_KEY_PATH`（0600 のファイル、`Application Support/sumire/Runtime/api_key`）で受け取る。応答に key を含めない。
- Responses: `store=true` / `previous_response_id` は 400 `RESPONSES_STATELESS_ONLY`。ResponseStore を初期化しない。

## 7. ログ・観測

- root logger: WARNING 以上のみ、`_BoundedHandler` へ。ファイルは `SUMIRE_ROOT` ではなく `~/Library/Logs/sumire/Events/`（native が開いている時のみ）。Python は**ファイルへ書かない**。event は IPC で native へ送り、native EventStore が唯一の writer。
- 有界 queue: 256 件 / 512 KiB、non-blocking。満杯は drop counter のみ。
- RAM 統計: active/waiting、入力 token、生成 token/s（移動平均）、cache hit/miss、MTP draft/accept/verify counter、プロセス RSS。周期は active 2 秒 / idle 30 秒。
- 正常 request で event を 1 件も送出しない（access log・usage・stats・per-request INFO を遮断）。
- `usage_history` と `stats.json` は import 時点で無効化（環境変数 `SUMIRE_USAGE=off` の二重防御＋コード側で writer 起動禁止）。

## 8. メモリ・admission

- 起動時に `sumire/settings` の narrow な `RuntimeConfig` を組み立てて `omlx` 由来の既存 scheduler 設定へ一方向解決する（`config_adapter.apply_to_settings()`）。
- admission: `max_active_requests`(既定 1)、`max_waiting_requests`(既定 8、active を含まない)、待機 payload 総量 128 MiB、待機入力 token 131,072、queue timeout 300 秒。超過は 503 + `Retry-After: 5`、queue 期限切れは 503 `QUEUE_TIMEOUT`。
- 文脈上限は入力＋生成の合計（既定 32768）。超過は 400 `CONTEXT_EXCEEDED`。system prompt を黙って切らない。

## 9. 削除

- 完全削除は native の helper が所有台帳（`Ownership/`）に基づいて行う。worker は `worker.shutdown` を受けて mmap を閉じ、process を終了するだけ。worker からの削除実行は禁止。
- プレビューは native が台帳＋実ディレクトリ存在確認で作る（worker 不要）。

## 10. テスト

| 種別 | 内容 | 実モデル |
|---|---|---|
| unit | 設定検証、profile 解決、import 検証（fixture の小さな safetensors 風ファイル）、admission 計算、event 上限、IPC フレーミング | 不要 |
| contract | `contracts/*.json` と実装の一致（methods, routes, error codes, config keys）、Swift DTO とのキー一致 | 不要 |
| integration | fake worker で IPC 往復、API 起動（stub エンジン）、正常 10,000 request 相当の書込増分 0 検証 | 不要 |
| hardware | 実モデルロード・推論・MTP OFF/ON（手動、`make test-hardware`） | 必要 |
