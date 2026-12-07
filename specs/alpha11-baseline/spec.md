# sumire 現行設計仕様書 — alpha.11 基準版

基準: `v0.1.0-alpha.11`（未公開、build 11）、実装 `5a2d9341401ed2987962efe6be7efa48070d02f2`。確認日: 2026-12-07 JST。次の最適化で「何を速くしてよいか」「何を壊してはいけないか」を判断するための**実装準拠仕様**。計画書 v2.4・ADR は判断の経緯、JSON 契約は機械可読な境界、本書はその版で実際に動く範囲を示す。表の確認条件は [計測・検証計画](plan.md) と [変更チェック表](tasks.md) に対応する。現行コードと齟齬が見つかった場合、公開契約を黙って変更せず差異を記録して判断する。

## 1. 製品境界と受け入れ条件

| ID | 利用者の目的 / 優先度 | 維持する挙動・確認条件 |
| --- | --- | --- |
| SYS-1 | 既存 oMLX を壊さずローカルで使う / P0 | Apple Silicon・macOS 15 以上を対象。別バンドル ID、設定・キャッシュ・ポート。配布版に独立した Python/MLX を同梱。oMLX の設定を継承しない。 |
| UI-1 | 初心者でも迷わず設定する / P0 | 9ページ、再設定は言語なしの8ページ。ダウンロード中も他ページを編集でき、検証成功前に未確定設定を保存しない。戻る・取消と範囲チェックを維持する。 |
| MOD-1 | 正しいモデルを安全に用意する / P0 | 固定された Qwen4 35B テキストの2種のみ。取得ファイルを検証し、互換フォルダはコピーなしで取り込む。元の重みとユーザーの既存モデルを変更しない。 |
| API-1 | 手持ちのクライアントから接続する / P0 | 許可6ルート、認証、JSON/SSE の限定互換。使用不可のモデル・不正入力・超過・満杯を区別する。履歴・ツール等の未対応機能を黙って実装済みと扱わない。 |
| INF-1 | 出力品質を変えずに高速化する / P0 | 正確なテンプレート・トークン境界、単一モデル所有権、キャンセル時の解放。決定的入力でトークン列・件数・終端を比較する。 |
| MEM-1 | メモリを空けても次に使える / P0 | 常駐設定、アイドル時のみ解放、同じ variant/MTP の単一共有再ロード。ポーリング・認証失敗・別モデル指定は復帰させない。 |
| CACHE-1 | 繰り返し入力の前処理を減らす / P1 | MTP OFF のみ Hot/SSD を使用。ヒットとミスで正しさを変えず、予算・分離・破損時の扱いを維持する。 |
| REL-1 | 実測付きの確認版を使う / P0 | 正確なソースと同梱依存の版、署名・DMG の検証と SHA-256、未検証と公開承認の区別。 |

## 2. システムの全体像

```mermaid
flowchart LR
  UI[SwiftUI 設定・セットアップ / AppKit メニュー] --> SP[AppDelegate / ServerProcess]
  UI --> CFG[AppConfig / Keychain / 固定モデルプロファイル]
  SP <-->|private socketpair v1| BOOT[Python bootstrap / 制御ループ]
  BOOT --> API[FastAPI / Uvicorn の単一 ASGI ループ]
  CLIENT[ローカルクライアント] -->|HTTP JSON / SSE| API
  BOOT --> ENG[EngineManager]
  API -->|認証・検証・入場制御| ENG
  ENG --> OWN[単一推論スレッド]
  OWN --> Q[Qwen4 tokenizer / MLX モデル]
  OWN --> CACHE[Hot / SSD prefill スナップショット]
```

- **ネイティブが所有するもの**: ウィンドウ/言語、ログイン項目、モデル取得・選択、設定下書きと確定、キー、子プロセス・ポート状態。参照: [AppDelegate](../../apps/sumire-mac/Sources/App/AppDelegate.swift)、[AppConfig](../../apps/sumire-mac/Sources/Config/AppConfig.swift)、[ServerProcess](../../apps/sumire-mac/Sources/Server/ServerProcess.swift)。
- **ワーカーが所有するもの**: 入力・認証・待ち行列、ロード済み重みと MLX の状態、実行時設定。制御ループ、HTTP ループ、推論所有スレッドは別。アイドル監視スレッドは有効時のみで、直接モデルを解放しない。参照: [bootstrap](../../sumire/runtime/bootstrap.py)、[server](../../sumire/runtime/server.py)、[engine](../../sumire/runtime/engine.py)。
- **配布境界**: upstream は jundot/omlx `v0.8.5`、`318f6c65e1ba74772233e67b0c0e1b094f5ba96c`（[フォーク記録](../../upstream.lock.json)）。配布の入口は `apps/sumire-mac` と `sumire.runtime.bootstrap`。リポジトリ内の旧 CLI/サーバー・admin/web・ベンチマークのコードが存在しても配布ルートではない。実行環境の正本は [パッケージ構築](../../packaging/build-runtime.sh) と [依存ロック](../../packaging/runtime-requirements.lock)。CPython 3.11.15 の独立 export、MLX/Metal `0.32.5`、MLX-LM `0d4d3d0…`、MLX-VLM `36494b4…`、Transformers `5.25.1`。上流由来の記録にある古い環境値と混同しない。Xcode 26 以上は**ビルド**要件、対象 OS は macOS 15 以上。

## 3. ネイティブ・保存・モデル取得

| 領域 | 現行仕様 |
| --- | --- |
| アプリ識別 | `sumire`、`app.oriyu90.sumire` / `app.oriyu90.sumire.dev`、`LSUIElement=true`。設定は `sumireapp://main` 経由でも表示する。API 既定 `8124` / `8125`。 |
| 所有データ | 標準は `~/Library/Application Support/sumire`、キャッシュは `~/Library/Caches/sumire`。開発用は `sumire-dev`。`Config/settings.json` はユーザー設定、`Config/current.json` はワーカー側のスキーマ設定パス。`Ownership/installation.json`、`State/`、`Runtime/`、`Models/`、`Logs/` の責務は [Swift パス定義](../../apps/sumire-mac/Sources/Config/SumirePaths.swift) と [Python パス定義](../../sumire/runtime/paths.py) を参照。定義されているパスがすべて稼働・削除台帳を意味するわけではない。 |
| キー | ネイティブの Keychain、または明示された起動環境のキー。通常の子プロセスには平文ではなく SHA-256 verifier を渡す。設定 JSON・ログ・UI のレビューに新しい平文キーを残さない。既存移行用の読み取りとワーカーのキー・ファイル入力対応を通常経路と混同しない。 |
| セットアップ | 言語 → モデル → 生成 → メモリ → コンテキスト → キュー → 起動 → 接続 → 確認。左側は読み取り専用の進行表示。`SetupSession` が下書き・非同期処理・ページゲートを管理。確認後の認証付き実推論に成功して確定し、MTP ON では draft 呼び出しを検証する。MTP の検証には最大出力 8 トークン以上が必要。取消では下書きを破棄し、既存モデル・取得済みモデルを消さない。再設定では取得中に既存モデルを使え、新設定検証のときに切り替える。 |
| 件数・時刻の表示 | 数値欄に単位・範囲・目安・意味。64K/256K/1M は設定プリセットであり性能保証ではない。ログイン時にアプリを開く、アプリ起動時のワーカー始動、アイドル時の解放は別々。ログイン項目は `SMAppService` の OS 状態を表示し、初回はオフ。debug・読み取り専用では変更不可。 |
| 設定画面 | 一般、起動、外観、モデル、ストレージ、生成、接続、診断、メンテナンスの9項目。モデル変更と保存場所を分離。`⌘,` とメニューから表示でき、診断/モデルの遷移要求は一度だけ消費する。設定変更の反映時期は行ごとに異なり、キャッシュ・idle 等はワーカー再起動を要する。 |
| 外観 | BAMA に基づく標準コントロール（[GUI 設計](../../docs/DESIGN.md)）。alpha.11 はスミレのドット絵。ライト薄水色、ダーク黒。Icon Composer → `Assets.car` のシステム外観と静的ライト `AppIcon.icns`（旧環境向け）。メニューバーの状態シンボルは別。 |

実装入口: [SetupSession](../../apps/sumire-mac/Sources/Welcome/SetupSession.swift)、[SetupTuning](../../apps/sumire-mac/Sources/Config/SetupTuning.swift)、[SettingsView](../../apps/sumire-mac/Sources/App/SettingsView.swift)、[StartupOptions](../../apps/sumire-mac/Sources/Config/StartupOptions.swift)、[MenubarController](../../apps/sumire-mac/Sources/Menubar/MenubarController.swift)。

### モデル固定と取込み

| API ID | 固定リビジョン | プロファイル記載容量 / テキスト上限 |
| --- | --- | --- |
| `oq4e` | `b1d7aca0dc5f401bf07da858244b37766b6a3d4d` | 35,215,477,491 B / 1,048,576 |
| `oq2_5e` | `ad9a49e4177b667cbfb6f5a7f6787d6b0943af71` | 27,826,424,787 B / 1,048,576 |

- [モデルプロファイル](../../profiles/models/oq4e.json) / [oQ2.5e](../../profiles/models/oq2_5e.json) が repo・固定 revision・サイズ・SHA-256・必須ファイルの正本。対応アーキテクチャは `qwen4_moe`。配布物にモデルは入らない。
- [ModelDownload](../../apps/sumire-mac/Sources/Config/ModelDownload.swift) は固定配布元のファイルを取得・照合する。既存取得データの再利用と再試行を扱う。既定格納構造は `Models/<variant>/<revision>`、利用者が空フォルダを選ぶ場合はその下の `sumire-models`。任意フォルダの [LocalModelImport](../../apps/sumire-mac/Sources/Config/LocalModelImport.swift) は対象ファイルを検証し、元データを変更せず参照する（取り込みは Swift。IPC の `model.import` ではない）。Python は選択済み Models ルートと profile から解決する。
- [Qwen4TextModel](../../sumire/runtime/qwen4_text.py) は `strict=True, trust_remote_code=False`、チェックポイントの独自 Python を実行しない。`tiktoken.model` と `tokenizer_config.json` を使い、BPE 順序・特殊トークンを照合する。ユーザー本文の `<think>` 等は通常テキストとして encode し、会話プロトコルの区切りは組み込みテンプレートだけが付ける。EOS と生成トークン数、UTF-8 の増分デコードを維持する。

## 4. 起動 / IPC / 設定の適用

1. `ServerProcess` が同ポートの所有関係を確認し、他プロセスを採用・停止しない。バンドル済み `python3.11 -B -m sumire.runtime.bootstrap` を専用 `Runtime` で起動する。`-I` は付けない（同梱の `PYTHONPATH` を使うため）。子環境は明示的に構築し、既存 oMLX・任意のシェル設定・プロキシ等を無条件に継承させない。[PythonRuntime](../../apps/sumire-mac/Sources/Server/PythonRuntime.swift)、[WorkerEnvironment](../../apps/sumire-mac/Sources/Config/WorkerEnvironment.swift)。
2. `AF_UNIX` `SOCK_STREAM` の socketpair を作り、子側は Foundation `Process` の stdin 経由で FD 0 (`SUMIRE_IPC_FD=0`)。標準出力/エラーは通常捨てる。ワーカーはルート名・marker・UUID・資産パスを解決し、listener 起動後に `runtime.ready` を送る。Swift は選択した `engine.prepare` を発行し、`engine.ready` または失敗を個別に表示。**HTTP の起動完了、モデル使用可能、モデル常駐は別の状態**。
3. [IPC スキーマ](../../contracts/ipc.schema.json) / [ControlProtocol](../../sumire/runtime/control.py): 4バイト BE 長 + UTF-8 JSON、最大 256 KiB、`protocol_version=1`、`request/response/event` と操作 ID。Python 側に直近64 ID の冪等応答キャッシュ。Swift は読み取りタスクのローカル epoch で旧プロセスからの結果を受理しない。`runtime.hello` は対応メソッドだが Swift の `runtime.ready` 後の通常経路を hello の送信必須と記述しない。
4. `runtime.status`、`config.prepare/apply/abort`、`engine.prepare/unload`、`worker.shutdown` を実装。停止モードは `drain` / `immediate`。`model.import/verify`、`cache.clear`、`diagnostics.start/stop` は **`NOT_IMPLEMENTED`**。IPC 診断値の `waiting`・`ram` 等には暫定値があり、負荷指標として信用しない。`active_requests`、`mtp_draft_calls`、キャッシュヒット、`idle_released` 等は意味・リセット条件を確認し、プロセス横断累計とは扱わない。
5. [ConfigAdapter](../../sumire/runtime/config_adapter.py) が [設定スキーマ](../../contracts/config.schema.json) を検証。`current.json` の読み込みとネイティブ `settings.json` を区別する。起動時に Swift が `SUMIRE_SETUP_TUNING`（操作中のドラフトまたは保存値）、host/port、model dir、idle 分数等を渡す。host/port の明示環境 override は UI の値より優先される。詳細設定の不正な起動 override は exit 78。`config.prepare` は候補 revision を作り、`apply` は原子的な置換を通して候補を保存し、requested と effective を区別する。現行 `config.apply` は listener やキャッシュなど再起動を要する設定を稼働中に作り直さない。すべてがライブ更新される前提にしない。
6. Swift は健康監視（5秒・連続3失敗）と子終了通知を扱う。通常停止は drain → 期限内に停止しなければ SIGTERM → SIGKILL（既定15秒）。自動再起動は 5/15/60 秒の backoff と稼働履歴の予算。強制再起動は所有する worker のみ。停止時の安全を維持し、遅い長文を単純に「故障」と扱わない。

## 5. HTTP と制御面の分離

| HTTP | 入力 / 振る舞い |
| --- | --- |
| `GET /health` | 認証不要の listener 生存確認。モデル ready を保証しない。 |
| `GET /v1/models` | 認証付き。選択されたモデルがロード済み、または自動再ロード可能な idle-retained のときだけリスト。`context_window` と `model_context_window` を別々に返す（実モデル）。 |
| `POST /v1/chat/completions` | `messages` テキスト。`max_tokens` または `max_completion_tokens`。 |
| `POST /v1/completions` | `prompt` テキスト。`max_tokens`。 |
| `POST /v1/messages` | Anthropic 形式のテキスト部分集合。`max_tokens`。 |
| `POST /v1/responses` | `input`、`max_output_tokens`。stateless のみ、保存・過去の response ID は拒否。 |

- [ルート許可一覧](../../contracts/api-routes.json)。既定 loopback `127.0.0.1`、明示時のみ `0.0.0.0`（IPv4 LAN、キー必須、HTTP/TLS なし）。WAN に公開しない。[APIKeyAuth](../../sumire/runtime/server.py) は `Authorization: Bearer` または `x-api-key` を受理し、ハッシュを定時間比較する。有効な verifier がなければ API は 401 を返す（非 loopback は listener 自体が起動しない）。認証を通らないリクエストをロード・キャッシュ・admission の副作用へ到達させない。
- [TextWire / prompt_for](../../sumire/runtime/text_api.py) が入力の形式と JSON/SSE の各 API 方言を担当する。ストリームはモデル・コンテキストを先に検証し、その後に開始・差分・終端を送る。JSON の使用量・終端も同じ推論イベントから作る。ストリーム開始前の HTTP エラーと開始後の失敗イベントを分ける。接続切れ・送信失敗でも生成 iterator と入場枠を解放する。
- 現行 HTTP の形式は主に `detail`。`400`（無効入力・コンテキスト超過。超過時は正確な入力・出力予算・実効上限を提示）、`401`（キー不正）、`404`（非公開パス、ロード/保持中とは異なる variant）、`413`（ボディ上限）、`503`（準備不可・キュー満杯/期限切れ。キュー側 `Retry-After: 5`）、`500`（生成失敗）。無モデル時に `503` になる場合など、優先順位は現在の検証順序をテストする。[エラーコード契約](../../contracts/error-codes.json) の IPC エラー識別子を HTTP がすべて同名 JSON で返すわけではない。
- 出力は要求あたり1件。Completions は空でない単一文字列、ほかの API はテキストのみ。Messages の `system`、Responses の `instructions` は先頭の system turn に正規化する。OpenAI 系と Messages/Responses では SSE 終端・usage の形式が異なるため、速度計測で同じイベント名を仮定しない。`store`、`previous_response_id`、`conversation` による永続状態は利用不可。互換パラメータの全網羅を保証しない。
- admin HTTP、Web UI、embeddings、音声、画像、ツール呼び出し、任意 stop、会話/Responses の履歴は配布面にない。メニューの概要は既存の設定/稼働状態から作り、廃止された upstream stats HTTP を再導入しない。

## 6. 生成・メモリ・最適化の不変条件

### 6.1 リクエストと所有権（INF-1）

認証 → ボディ読取上限 → モデルの到達性・生成パラメータ・prompt 形式 → admission → モデル状態を再確認/必要に応じ再ロード → **実 tokenizer でコンテキスト判定** → prefill → decode/stream → iterator close → 枠の解放。`EngineManager.stream_text` は `next` と close を同じ1本の executor に投入する。同時数は独立モデルや複数 GPU スレッドを意味しない。MTP OFF は設定で最大4本の iterator が交互に進み、ON（保持済み ON の再ロード含む）は1本。MLX の mutable RoPE メタデータを iterator 間で復元する。終端やキャンセルの cleanup を別スレッドへ移さない。

### 6.2 既定値と上限

| 項目 | 新規設定の既定値 / 現行仕様 |
| --- | --- |
| サンプリング | 出力上限 4096、temperature 0.7、top_p 0.95、top_k 50、repetition_penalty 1.1。MTP は variant ごとに OFF 既定。API の要求出力は設定上限を超えられない。 |
| 総枠 / prefill | 262,144 トークン / 2048 トークン step。設定可能な総枠は UI 2,048～1,048,576、かつ出力上限より大きいこと。既存保存値は上書きしない。 |
| 実効総枠 | `min(運用設定, profile, 実チェックポイント text_config)`。画像側の position limit を用いない。整形済み入力と要求出力の**合計**。等号は通し、+1 で prefill 前に拒否。自動切り詰めしない。 |
| 入場制御 | 既定 active 1 / waiting 8、待機 payload 合計 128 MiB、待機入力見積もり 131,072、最大待ち 300 秒。待機 FIFO、active は waiting に含めない。待機 0 は混雑時に拒否。 |
| ボディと見積もり | ボディの個別上限も現行の payload budget を参照する。待ち行列では UTF-8 バイト＋ターン加算などの保守的な概算を使う。空き枠へ直行する要求には**待機**入力予算は適用されない。BPE で決める総枠とは別物。 |
| Hot / SSD | 既定 OFF/OFF。Hot 256 MiB / 256件、SSD 10 GiB / 0件（件数無制限、容量で制限）。Qwen4 N-gram の RAM 常駐は物理 RAM 96 GiB 以上だけ、既定 mmap。 |
| 常駐 | 既定 0（解放なし）。1～1440 分、ワーカー起動時設定。UI の15分は目安で既定ではない。 |

### 6.3 MTP・QSA・PLE とキャッシュ（CACHE-1）

- MTP OFF は `mlx_vlm.generate.generate_step`。ON は `BatchGenerator` に単一行、埋め込み head を利用し、`mtp_forward` 呼び出し数を確認する。MTP ON に速度・品質改善を保証しない。現行の互換パッチは [Qwen4 実行配線](../../sumire/patches/mlx_vlm_qwen4_exp_compat/) と [モデルアダプタ](../../sumire/models/vlm.py) も参照。MLX-LM/VLM pin を変えるなら API 呼び出し・RoPE・QSA と PLE/N-gram を一緒に確認する。
- [PromptCache](../../sumire/runtime/prompt_cache.py) は MTP OFF で Hot または SSD が有効なときのみ使用。128-token 境界の **prefill 状態**を再利用（入力末尾は必ず再処理される範囲に残る）。最長候補から検索。同じ revision 等の名前空間・prefill サイズ・prefix token 列のダイジェストが一致する必要がある。状態には recurrent `ArraysCache`（PLE 履歴を含む）と `QSAKVCache`（indexer を含む）がある。K/V のみの差し替えでは足りない。
- 実際の SSD 保存先は Python root 下の `Cache/Qwen4Prefill`（Swift にある `~/Library/Caches/sumire/Prefix` の定義を見ただけでこの保存先とみなさない）。`cache.prefix_cache_enabled` / `max_prefix_entries`、`context.system_prompt_reserved`、`generation.stop_sequences` は設定表現に存在するが、この Qwen4 テキスト経路の有効な最適化ノブとは限らない。実 consumer を変更前に確認する。
- ヒット時には K/V だけでなく全入力から RoPE 位置を求め、repetition penalty の既定履歴（直近20トークン）の同等性を保つ。復元状態は別のリクエストで共有・破壊しない。SSD は私有ディレクトリ、safetensors、私有形式、原子的なファイル置換。破損・読み取り失敗はミスとして通常処理へ。書込は容量と件数で管理して古い利用から退避。Hot の LRU はサイズと件数の両方で制限。SSD 制限は同じ保存先の対象ファイルをモデル横断で数える。無効化は既存 SSD ファイルの削除ではない。SSD 内容は入力由来のデータであり暗号化や完全消去を前提にしない。

### 6.4 アイドル解放と例外（MEM-1）

`ready → idle_unloaded → reloading → ready`。単調時計で最終活動を測り、生成中・ロード中・停止中は解放不可。解放の予約と executor への投入は同じロック境界で行う。解放と後続ロードが逆順になる変更を入れない。最後に成功した variant/MTP/モデル上限を保持。次の認証付きで対象 variant の要求は admission 後に状態を再確認して再ロードを共有（待機上限 300 秒）。`/health`、`/v1/models`、401、別 variant の指定ではロードを開始しない。明示 `engine.unload` は保持情報を消すため自動ロードしない。常駐解除してもプロセス、API、モデルファイルは残る。待機上限に達したリクエストを失敗させることと、進行中のロードを中止することは同じではない。

### 6.5 回帰箇所と計測対象

| 対象 | 既存の主な回帰確認 | 最適化で足すべき確認 |
| --- | --- | --- |
| 上限・実効設定・入場 | [engine テスト](../../tests/sumire/unit/test_engine.py)、[設定・API テスト](../../tests/sumire/unit/test_setup_runtime_api.py) | 実 tokenizerで UTF-8 多バイト・テンプレート境界と既存保存値。待機見積りを実トークンと混ぜない。 |
| 状態遷移とキャンセル | [idle テスト](../../tests/sumire/unit/test_idle_residency.py)、[bootstrap 往復](../../tests/sumire/integration/test_bootstrap_roundtrip.py) | 大きな prefill の途中切断と回復、同時再開、再ロード時間の tail。 |
| キャッシュと生成品質 | [キャッシュ テスト](../../tests/sumire/unit/test_prompt_cache.py)（復元・上限・不正データ） | OFF の cold/Hot/SSD で完全 token 比較。RoPE の iterator 間分離、repetition 窓、境界 checkpoint の実モデル回帰。形式を変える場合は名前空間更新または明確な不互換処理。 |

## 7. 運用・検証・残課題（REL-1）

- 配布は SwiftPM + 独立 Python export + `actool` による資産生成。モデル非同梱、ad-hoc 署名、未公証。署名済み `.app` と読み取り専用でマウントした DMG を別々に検証する。[保守手順](../../docs/development/maintenance.ja.md) と [チェックリスト](../../docs/release/checklist.md) を参照。
- **alpha.11 実測**: M1 Max 64 GiB / macOS 27.0.1 で Swift 42・Python 99、契約・構文チェック、build 11、厳格署名検証、DMG SHA-256、一致確認、ライト/ダークのアイコン描画・asset 同梱。**alpha.10 実測**: 9ページ遷移と取消、設定/診断への繰り返し遷移。**alpha.9 実測**: 実 oQ2.5e で1分設定→60.0秒で解放、API継続、負例で復帰なし、次の推論で一度だけ復帰し同じ出力。**alpha.8 実測**: 実 oQ2.5e MTP OFF・prefill 1024で `262143 + 1` トークンを 843.1秒。oQ4e MTP ON の 1M 設定・超過拒否は短い正常生成で照合。**1M フル窓を通したわけではない**。これらは同世代の実装履歴であり、alpha.11 の全行程を再計測した記録ではない。
- **未検証**: 1,048,576 トークン実生成、96 GiB 級での実 RAM 常駐、全量の初回モデル取得、LAN 他端末、実ログアウト/ログイン、macOS 15 実機と全 UI の外観回帰、長時間耐久。**未実装**: 製品用 KV 量子化、別置き N-gram、完全削除 helper、製品用の署名付き自動更新。メニュー/IPC に項目・契約上の名前があっても提供を意味しない。
- 正常な対話の本文・履歴をログへ残さない。主な利用者向け障害情報は有界 event/エラー、ネイティブの [WorkerFaultLog](../../apps/sumire-mac/Sources/Server/WorkerFaultLog.swift)。生のキー、認証ヘッダー、プロンプトや byte-for-byte SSD ファイルは診断・ベンチマーク成果物に含めない。実装の [観測モジュール](../../sumire/runtime/observability.py) は有界キューであり、完全な永続ログ集約基盤ではない。
