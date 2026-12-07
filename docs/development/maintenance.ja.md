# sumire 保守ランブック

対象: `0.1.0-alpha.12` / build 12 のローカル候補。[alpha.12 受け入れ仕様](../../specs/alpha12-reliability/spec.md)で今回の変更点を確認する。保守対象は配布版 `apps/sumire-mac` と `sumire/runtime`。旧 oMLX 開発用 CLI/サーバーを起動して sumire の配布版と取り違えない。[現行設計仕様](../../specs/alpha11-baseline/spec.md)・[最適化検証計画](../../specs/alpha11-baseline/plan.md)・[既知の制限](../release/known-limitations.md) を併用する。

## 1. 作業開始と環境

1. `git status --short --branch` と完全な `git rev-parse HEAD` を記録。追跡外のローカル Xcode プロジェクト・runtime resolver 出力・既存ユーザー設定を勝手に取り込まない。検証は確定 SHA の `git archive` から作った新しい作業用ディレクトリに分離する。ビルド後に作業ツリーと成果物の対象 SHA を混同しない。
2. 依存の出所は [依存入力](../../packaging/runtime-requirements.in)、[依存ロック](../../packaging/runtime-requirements.lock)、[独立 export 手順](../../packaging/README.md)。配布対象は arm64・macOS 15+。ビルドには SwiftPM、フル Xcode 26 以降（`.icon` 用 `actool`）、Python export 新規作成には `uv` が必要。CLT だけを選択している場合はコマンド環境に `DEVELOPER_DIR` を設定して切り替える。配布に oMLX ドナーを使わない。
3. 既存アプリ・モデル・OS の設定は変更しない。GUI テストは debug bundle ID と検証専用 root を使用（[SumirePaths](../../apps/sumire-mac/Sources/Config/SumirePaths.swift) の `SUMIRE_DEBUG_ROOT`: 絶対パス、末尾 `sumire-dev`、`.sumire-debug-smoke` マーカー）。ワーカー試験は空きポート、ループバック、試験専用の設定/キーを使う。本番と試験の worker がモデルを同時に載せないよう確認する。

## 2. ローカル品質ゲート

```sh
# リポジトリの検証用コピー。既に作成した独立 export の絶対パスを設定する。
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
export SUMIRE_PYTHON_EXPORT=/absolute/path/to/isolated-export
PY="$SUMIRE_PYTHON_EXPORT/cpython-3.11/bin/python3.11"
export PYTHONPATH="$SUMIRE_PYTHON_EXPORT/framework-mlx-base/lib/python3.11/site-packages"
make test contracts lint PYTHON="$PY"
swift test --package-path apps/sumire-mac
for f in apps/sumire-mac/Resources/*.lproj/*.strings; do plutil -lint "$f" || exit 1; done
```

- `make test` は対象を列挙する。Python テストを増やしたら [Makefile](../../Makefile) の入口に含める。stub で通った事項を実モデル実績としない。`make lint` は現行は構文チェックであり全面的な静的解析ではない。
- API / IPC / 設定の変更は [契約テスト](../../tests/sumire/unit/test_contracts.py) と実装側の負例でも照合。公開ルートの監査は [audit_routes](../../scripts/audit_routes.py) のヘルプで対応オプションを確認し配布サーバーを指定。本体でない旧開発サーバーの結果を混ぜない。
- 推論変更は [検証計画](../../specs/alpha11-baseline/plan.md) の該当セルを実施。UI 変更は新規/既存設定、明暗、キーボード、取消、メニュー遷移、数字の境界、長いパス・各ロケールを確認。login item は許可のある専用環境でのみ実ログイン試験を行う。

## 3. DMG を作り、検証する

```sh
# SUMIRE_NEXT_OUT と SUMIRE_DMG_OUT_DIR は今回専用の絶対パスにする。
export SUMIRE_NEXT_OUT=/absolute/path/to/this-run/stage
export SUMIRE_DMG_OUT_DIR=/absolute/path/to/this-run/dist
export SUMIRE_STAGED_APP="$SUMIRE_NEXT_OUT/sumire.app"
apps/sumire-mac/Scripts/build.sh release
/usr/bin/codesign --verify --strict "$SUMIRE_STAGED_APP"
apps/sumire-mac/Scripts/make-dmg.sh --version 0.1.0-alpha.12
(cd "$SUMIRE_DMG_OUT_DIR" && shasum -a 256 -c sumire-0.1.0-alpha.12-arm64.dmg.sha256)
```

- 実際の候補版に合わせ、`build.sh` の短縮版と build 番号、DMG の alpha 名、CHANGELOG、公開用の説明を照合する。alpha.12 の plist は短縮版 `0.1.0`・build `12`。DMG は `0.1.0-alpha.12` が名前に入る。`--bare` は debug 限定で、配布検証の代替にしない。
- 読み取り専用でマウントし、`codesign --verify --strict`、識別子、`LSUIElement`、最低 OS、Python/契約/固定プロファイル、配布ハンドラ、アイコン（`Assets.car` の Aqua/DarkAqua と `AppIcon.icns`）、`Applications` リンクを確認。必要なら staged app の対象ファイルとバイト比較し、最後に作業用マウントを取り出す。署名は**ad-hoc、未公証**。ユーザーは信頼できる配布元と SHA-256 を確認してから、macOS がブロックする場合のみシステム設定の「そのまま開く」を使う。Gatekeeper を無効化しない。
- 版、commit SHA、SHA-256、試験機と条件、実測・未検証を記録。配布承認がない間はローカル確認用 DMG のみ。[公開チェックリスト](../release/checklist.md) の未実施項目を達成済みにしない。

## 4. 障害の切り分け

| 症状 | 確認 → 次の一手 |
| --- | --- |
| アプリが開かない / アイコンが表示されない | Apple Silicon・最低OS・ローカル照合・署名・初回許可を確認。Dock に出ないのは仕様。メニューバーの sumire から操作し、メニューバーがいっぱいならコントロールセンターや外部の非表示ツールも確認する。アイコン検証はメニューバーの状態シンボル、AppIcon の明暗、旧面の `.icns` を分ける。 |
| ログイン時に開かない | インストール済みの release 版か、設定上の `SMAppService` 状態と「ログイン項目と機能拡張」を確認。DMG 上や debug では変更不可。アプリのログイン起動と worker 自動起動は独立。 |
| ポート競合 / 起動失敗 | listener と所有者を確認。別アプリやユーザーの既存 sumire を停止・採用しない。ポートの設定と起動時 override、worker の fault code、必要ならアプリ側の診断を見る。 |
| `/health` は OK、生成しない | `/health` は listener のみ。認証付き `/v1/models`・メニューのロード中/失敗/待機表示を照合。別モデル指定、手動 unload、idle 解放後の初回待ちを区別。401 のときはキーをローテーションする前にクライアントのヘッダーを確認し、値をログに記録しない。 |
| 初回が遅い / 長文で失敗 | モデル cold load、プリフィル、キュー待ち、キャッシュ miss、idle reload を別に計測。要求出力分も含む正確なトークン数、実効枠、prefill step、MTP、メモリと同時数を確認。待機キューの期限（既定300秒）を生成の制限時間と取り違えない。明示した出力と残り枠の衝突、リクエスト省略時のクランプ、既存の保存値をまず切り分ける。 |
| モデルが見つからない / ダウンロードが途中停止 | プロファイルの variant/revision/必要ファイル、読み取り権限、空き容量、選択フォルダの移動有無。既存ファイルを削除せず再設定/再試行。ネットワークと破損を切り分ける。 |
| 容量を空けたい | idle 設定は重みのメモリ解放でありディスク削減ではない。Hot/SSD の無効化・SSD ファイルの残存・既存モデル folder の参照を区別。完全削除 helper は未実装。バックアップやファイル操作は所有範囲を確認し、元データや他製品キャッシュを一括削除しない。 |

## 5. 検証実績と引き継ぎ

| 版 | 実測の範囲 |
| --- | --- |
| alpha.11 | M1 Max 64 GiB / macOS 27.0.1。Swift 42 / Python 99、契約・構文、DMG SHA-256・マウント後の署名、同梱資産と明暗アイコン描画。SHA-256 `e7a0c8aa4941bb867f58e28875de7b8f714cbdb91758ba799a00993c487d1be9`。Dock/Finder での外観切替と旧 OS 実機は未試験。 |
| alpha.10 | 隔離デバッグ版で 9 ページの操作・取消、設定/診断の往復と縮小ウィンドウ。全設定の操作、VoiceOver、全言語の完全な目視試験までは行っていない。 |
| alpha.9 | 同系の実モデル worker で1分 idle 解放、認証・モデル状態の負例、次回の単一復帰、同じ出力。実ログインは未試験。 |
| alpha.8 | oQ2.5e / MTP OFF / prefill 1024 で 262,143 入力＋1 出力を 843.1 秒。1M は設定・応答上限の照合だけ。性能の基準値を更新するなら条件を揃えて再計測。 |

保守時には仕様・実装・テストの対応、ライセンス（上流 Apache-2.0 を維持）、CHANGELOG、該当 README、非公開の保守メモを最後に同期する。未承認の GitHub push/Release、紹介サイトの更新、非公開メモの同期を行わない。本書はリポジトリの開発手順であり、非公開メモ・ローカルのログ/パス・認証情報・診断用原文を公開文書へ転載しない。
