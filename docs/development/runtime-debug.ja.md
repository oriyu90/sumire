# macOS アプリ・ワーカーの開発診断

本番のアプリや設定を再利用せず、`build.sh debug` で作った開発版を使う。[保守ランブック](maintenance.ja.md)の Xcode と独立 Python export を用意し、`SUMIRE_NEXT_OUT` は専用の出力先にする。

```sh
work="$(mktemp -d)"
root="$work/sumire-dev"
mkdir -m 700 "$root"
: > "$root/.sumire-debug-smoke"
export SUMIRE_NEXT_OUT="$work/stage"
apps/sumire-mac/Scripts/build.sh debug
open -n -a "$SUMIRE_NEXT_OUT/sumire.app" --env "SUMIRE_DEBUG_ROOT=$root"
python3 -m json.tool "$root/State/DevelopmentDiagnostics/runtime.json"
```

普段の設定を読み込む必要はない。最初はセットアップが表示され、まだワーカーがないため `phase` は `unavailable` になる。モデルや既存の API を用いないアプリ開発には `build.sh debug --bare` でも Dock とセットアップを確認できる。ワーカーを動かす検証ではループバックの空きポートとテスト用モデル・キーを選び、運用中のサービスと共有しない。アプリが指す設定・キャッシュ・言語選択は隔離されるが、Keychain とログイン項目まで隔離されるわけではない。検証中はログイン項目を切り替えず、Keychain に変更を残さない試験ではテスト値を `SUMIRE_API_KEY` として明示する。

| フィールド | 内容 |
|---|---|
| `schema` | 現在は `1`。 |
| `appPID` / `workerPID` | アプリ／管理中のワーカーの PID。ワーカーがいなければ後者を省略。 |
| `dockPolicy` | セットアップの `regular` と、それ以外の `accessory`。 |
| `phase` | `unavailable`、`stopped`、`starting`、`running`、`recovering`、`stopping`、`failed`、`unresponsive`、`blocked` のいずれか。`running` は IPC/HTTP の正常性であり、モデルのロード完了を意味しない。 |
| `lastUnexpectedExit` / `lastUnexpectedExitWasSignal` | この管理ワーカーについて最後に観測した意図しない終了コード、またはシグナル番号とその区別。未観測なら省略。 |

状態遷移時に同じ小さなファイルを原子的に置換する。履歴ではなく、終了後も最後の値が残る。PID を使ってプロファイラ等を接続する前に、その PID がこの開発版およびその直下のワーカーであることを確認する。障害注入ではワーカーだけを対象にし、メニューバーから再起動／停止後に `phase` と PID の消滅を確認する。

既存の隔離マーカーを認識する `DEBUG` ビルドだけがこの診断を作る。任意のコマンドや HTTP の追加口はない。JSON には API キー・プロンプト・応答・モデル名・パスを入れない。通常の Release のランタイム障害は従来どおりメニューバーの「状態とトラブル対処…」で確認する。
