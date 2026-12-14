# sumire 保守ランブック

対象: `0.1.0-alpha.12` / build 12（常駐・ランタイムガード反映後）。保守対象は配布版 `apps/sumire-mac` と `sumire/runtime`。旧 oMLX 開発用 CLI/サーバーを配布版と取り違えない。日常の操作は [開き方・使い方](../quickstart.ja.md)、生成契約は [alpha.12 受け入れ仕様](../../specs/alpha12-reliability/spec.md)、Dock・障害復旧の現行動作は [常駐・ランタイムガード仕様](../../specs/resident-runtime-guard/spec.md) を参照する。[最適化検証計画](../../specs/alpha11-baseline/plan.md)・[既知の制限](../release/known-limitations.md) も併用する。文書と ADR の入口は [文書索引](../README.ja.md) に一元する。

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
| アプリが開かない / アイコンが表示されない | Apple Silicon・最低OS・ローカル照合・署名・初回許可を確認。初回セットアップとモデル再設定を開いている間のみ Dock に稼働中のアイコンを表示する。それ以外の操作は画面上部のメニューバーから行う。メニューバーが混み合っていれば前面のアプリや外部の非表示ツールを確認する。アイコン検証はメニューバーの状態シンボル、Dock の稼働中項目、AppIcon の明暗・旧面の `.icns` を分ける。固定済み／最近使った項目はアプリの制御対象外。 |
| ログイン時に開かない | インストール済みの release 版か、設定上の `SMAppService` 状態と「ログイン項目と機能拡張」を確認。DMG 上や debug では変更不可。アプリのログイン起動と worker 自動起動は独立。 |
| ポート競合 / 起動失敗 | listener と所有者を確認。別アプリやユーザーの既存 sumire を停止・採用しない。ポートの設定と起動時 override、worker の fault code、必要ならアプリ側の診断を見る。 |
| `/health` は OK、生成しない | `/health` は listener のみ。認証付き `/v1/models`・メニューのロード中/失敗/待機表示を照合。別モデル指定、手動 unload、idle 解放後の初回待ちを区別。401 のときはキーをローテーションする前にクライアントのヘッダーを確認し、値をログに記録しない。 |
| 初回が遅い / 長文で失敗 | モデル cold load、プリフィル、キュー待ち、キャッシュ miss、idle reload を別に計測。要求出力分も含む正確なトークン数、実効枠、prefill step、MTP、メモリと同時数を確認。待機キューの期限（既定300秒）を生成の制限時間と取り違えない。明示した出力と残り枠の衝突、リクエスト省略時のクランプ、既存の保存値をまず切り分ける。 |
| モデルが見つからない / ダウンロードが途中停止 | プロファイルの variant/revision/必要ファイル、読み取り権限、空き容量、選択フォルダの移動有無。既存ファイルを削除せず再設定/再試行。ネットワークと破損を切り分ける。 |
| 容量を空けたい | idle 設定は重みのメモリ解放でありディスク削減ではない。Hot/SSD の無効化・SSD ファイルの残存・既存モデル folder の参照を区別。現行開発版では **設定 → メンテナンス** の削除操作で、モデルを残すか管理モデルを含めるかを選べる。外部の元モデルや未確認の旧外部ダウンロードは残る。バックアップやファイル操作は所有範囲を確認し、元データや他製品キャッシュを一括削除しない。 |

## 5. ワーカー復旧と開発診断

1. **設定 → 診断** で、起動失敗・モデル読み込み中・無応答・自動復旧待ちを区別する。設定やポートの異常があれば先にその原因を解消する。
2. 予期しない子プロセス終了はバックオフ付きで再試行する。上限は10分に3回かつ24時間に6回。予算枯渇または設定エラー（`EX_CONFIG`）で止まった場合は、原因対処後に **サーバーの起動を再試行**。セットアップ検証用のワーカーも失敗時は自動再試行しない。生きたまま無応答のワーカーはメニューで **サーバーを再起動** または **サーバーを停止** を選ぶ。
3. 明示停止は保留中の自動復旧を取り消す。停止要求後は、子プロセスの終了を確認するまで停止成功とみなさない。ローカル制御の `stop` は、停止を確認できなければ `unavailable` を返す。次の起動は古いワーカーを回収してから行う。
4. 開発中に PID・状態・終了理由を追うには [隔離 DEBUG 診断](runtime-debug.ja.md) を使う。障害注入は隔離 DEBUG の試験ワーカーに限定し、本番アプリや本番ワーカーを対象にしない。Dock の回帰では `LSUIElement` だけでなく activation policy と Dock の稼働中項目を両方見る。復旧ではアプリPIDの維持、ワーカー重複なし、停止後のPID・待ち受け消滅を確認する。

## 6. ダッシュボード・プロバイダー・削除の回帰試験

- ダッシュボード: 生成完了時の非公開 IPC を [IPC スキーマ](../../contracts/ipc.schema.json) と照合する。送るのはトークン数と経過時間のみ。直近24時間の1分バケットを合算し、prefill は未キャッシュ入力トークン合計÷最初の出力までの計算時間（初回 decode を含む）、decode は2個目以降の出力トークン合計÷生成時間、キャッシュ効率は再利用入力トークン合計÷入力トークン合計。キュー・モデルのロード待ちは速度に含まない。履歴はアプリ終了で消え、ワーカー再起動では消えない。
- プロバイダー: [OpenCode ガイド](../opencode.ja.md) の隔離設定とダミーキーで、模擬結果ではなく実モデルの画像、動画、関数ツールの往復を別々に確認する。旧 API のテキスト・SSE・許可ルートも回帰対象。視覚入力はデータURLのみとし、メディア・タイトル・ツール結果をアプリのディスクログへ保存しない。
- アンインストール: DEBUG ではファイル操作を無効化し、対象計画と実行順は注入したテスト用のゴミ箱・登録解除処理で検証する。通常のアプリやユーザー設定で削除を試さない。外部フォルダはインストール時の所有証明があるチェックポイントだけが対象。部分失敗時はゴミ箱とログイン項目を確認してから再試行する。

## 7. インストール済みバンドルの照合と復元

インストール状態だけを確認するなら起動は不要。ハッシュは配布 DMG、バンドル内の実行ファイルのどちらを測ったか区別し、同じビルド番号でも出所・ソースSHAを照合する。

```sh
APP=/Applications/sumire.app
/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP/Contents/Info.plist"
/usr/bin/codesign --verify --strict "$APP"
/usr/bin/shasum -a 256 "$APP/Contents/MacOS/sumire"
```

更新・復元の実施は別途承認を得る。**sumire を終了** したうえでアプリ・管理下のワーカー・その待ち受けが残っていないことを確認する。置き換え元と現行版を照合し、両方を戻せるように退避してから作業し、変更後に同じ照合を再実施する。ユーザー設定・モデル・ログイン項目を巻き戻し対象に含めない。起動の承認や依頼がなければ照合だけで止める。

## 8. 検証実績と引き継ぎ

| 版 | 実測の範囲 |
| --- | --- |
| ダッシュボード・プロバイダー（ローカル開発候補） | M1 Max。Swift 49 / Python 128、契約・構文・配布ルート、隔離 DEBUG のメニュー・分をまたぐダッシュボード更新・削除ボタン、削除確認後のモデルフォルダ変更を拒否する回帰、oQ4e（MTP ON）と oQ2.5e（OFF）の画像・MP4・ツール JSON/SSE、OpenCode 2.2.7 の画像添付と読み取りツール往復。アンインストールの破壊操作、本番インストール、公開は行っていない。 |
| 設定反映と終了猶予（ローカル開発候補） | M1 Max。Swift 49 / Python 128。ウィザード完了後にアプリ内設定を即時反映、アプリ終了・アンインストールのワーカー停止を既定の 15 秒猶予に統一。実モデルで drain 要求→exit 0（0.7 秒）、親 EOF→exit 0（0.8 秒）、隔離 GUI の終了でアプリ・ワーカーの残留なし。本番導入は未実施。 |
| alpha.12（長文改訂） | `b8b358c2`。Swift 43 / Python 114、実モデルで明示262,144出力予算の受理と短い応答、Hot/SSD キャッシュ・SSE・MTP 試験、ローカル DMG 検証。262,144の出力完走や1,048,576を使い切る実行は未検証。[安定性監査の版注記](alpha12-stability-audit.ja.md)を参照。 |
| alpha.12（常駐ガード） | `efb34d95`。Swift 43 / Python 114、MacBook の隔離 DEBUG で Dock・停止・復旧、最終 Release バンドルで署名／ルート／更新元を監査。IPC の待機ポーリングを除去し起動・停止5往復の Unix FD は毎回2→0。推論速度・省電力は未測定。このバンドルを前工程の DMG と取り違えない。 |
| alpha.11 | M1 Max 64 GiB / macOS 27.0.1。Swift 42 / Python 99、契約・構文、DMG SHA-256・マウント後の署名、同梱資産と明暗アイコン描画。SHA-256 `e7a0c8aa4941bb867f58e28875de7b8f714cbdb91758ba799a00993c487d1be9`。Dock/Finder での外観切替と旧 OS 実機は未試験。 |
| alpha.10 | 隔離デバッグ版で 9 ページの操作・取消、設定/診断の往復と縮小ウィンドウ。全設定の操作、VoiceOver、全言語の完全な目視試験までは行っていない。 |
| alpha.9 | 同系の実モデル worker で1分 idle 解放、認証・モデル状態の負例、次回の単一復帰、同じ出力。実ログインは未試験。 |
| alpha.8 | oQ2.5e / MTP OFF / prefill 1024 で 262,143 入力＋1 出力を 843.1 秒。1M は設定・応答上限の照合だけ。性能の基準値を更新するなら条件を揃えて再計測。 |

保守時には仕様・実装・テストの対応、ライセンス（上流 Apache-2.0 を維持）、CHANGELOG、該当 README、非公開の保守メモを最後に同期する。未承認の GitHub push/Release、紹介サイトの更新、非公開メモの同期を行わない。本書はリポジトリの開発手順であり、非公開メモ・ローカルのログ/パス・認証情報・診断用原文を公開文書へ転載しない。
