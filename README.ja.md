# sumire（すみれ）

Apple Silicon MacでQwen4のテキスト推論をローカル実行する独立したメニューバーアプリです。PythonとMLXを同梱し、oMLXのインストールは不要です。

[English](README.md) · [中文](README.zh.md) · [Português](README.pt.md) · [GitHub Releases](https://github.com/oriyu90/sumire/releases)

## alphaのインストール

1. Apple Silicon用の確認版DMGとSHA-256ファイルを同じフォルダに置きます。alpha.7 の場合、そのフォルダで `shasum -a 256 -c sumire-0.1.0-alpha.7-arm64.dmg.sha256` を実行します。
2. DMGを開いて **sumire** を **アプリケーション** に移し、起動します。アプリは **ad-hoc署名・Developer ID署名なし・未公証** です。macOSが初回起動を止める場合があります。入手元を信頼できる場合に限り、**システム設定 → プライバシーとセキュリティ → そのまま開く** が表示されれば使用してください。Gatekeeperの無効化は不要です。
3. 最初に表示言語を選びます。選択はセットアップ完了時に保存されます。
4. セットアップで [oQ4e-mtp（35.2 GB）](https://huggingface.co/studio-rizi/Qwen4-35B-A3B-Uncensored-oQ4e-mtp) または [oQ2.5e-mtp（27.8 GB）](https://huggingface.co/studio-rizi/Qwen4-35B-A3B-Uncensored-oQ2.5e-mtp) を選びます。**モデルフォルダを選択…** から、空のフォルダをダウンロード先に指定できます。ファイルは指定先の `sumire-models` 以下に保存されます。対応モデルがすでに入っている場合は、コピーや再取得なしで元の場所から読み込みます。
5. **ダウンロードを始めて次へ** を押すと、取得を続けたまま **生成と起動 → ローカルAPI接続 → 設定内容の確認** へ進めます。MTP（既定は **OFF**）と自動起動に加え、生成時の既定値、キャッシュ、プレフィル、同時生成とキュー、APIの接続先・ポート・キーを設定できます。途中でダウンロードに失敗しても、設定を失わず再試行できます。
6. **設定を確定** を押すと、モデルがそろい次第、自動で検証と実推論を行い設定を保存します。セットアップ中の **キャンセル** は未確定の設定を破棄し、言語選択に戻ります。ダウンロード完了済みのモデルや既存モデルは削除しません。

対象はApple Silicon搭載のmacOS 15以降です。実推論とDMGの検証機はMacBook Pro（M1 Max・64 GB・macOS 27.0.1）です。これらの試験で旧OSや他の機種まで認定したわけではありません。

## API接続

既定のベースURLは `http://127.0.0.1:8124/v1`、モデルIDは選択したモデルに応じて `oq4e` または `oq2_5e` です。APIキーは **設定 → 接続** からコピーできます。Chat Completions、Completions、Messages、ステートレスなResponsesがテキストのJSON／SSEに対応します。`/health` と `/v1/models` も利用できます。各APIの全仕様を実装したものではありません。

**設定 → モデル → モデル・保存先・セットアップ設定を変更…** から、既存の設定を残したままモデルや詳細設定を選び直せます。ダウンロード中は現在のモデルを使えます。新しいモデルの検証時だけ一時停止します。

設定では自動起動、Dockアイコン、モデル保存先、MTP、ポート、接続情報とワーカーの状態を扱います。ポートとMTPは次回ワーカー起動時に反映されます。プロンプト・応答の履歴は作りません。ただし SSD キャッシュをオンにすると、入力に由来するプレフィル状態がディスクに残ります。オフにしても保存済みキャッシュは削除されません。MTP OFF 時は、セットアップの「メモリとキャッシュ」または「設定 → 生成 → プロンプトキャッシュ」で、Hot／SSD を個別にオンにし、容量と保存件数の上限を設定できます。通常の設定で保存した値は次回のワーカー起動時に反映されます。複数の同時生成も MTP OFF 時に使えます。N-gram の RAM 常駐は 96 GB 以上の Mac でのみ選べます。LAN 接続は既定で無効です。有効にするとキー認証付きの平文 HTTP になるため、信頼できるネットワークだけで使用してください。

## 範囲とサポート

**Qwen4のテキスト限定alpha**です。同時に使うモデルは1つです。ツール呼び出し、マルチモーダル、KVキャッシュ量子化、N-gram別置き、自動更新、完全削除ヘルパーには未対応です。[既知の制限](docs/release/known-limitations.md) · [ビルド手順](packaging/README.md)

開発者: **Yuki_Orita** · [Discord](https://discord.gg/x7KXhNTD8M) · [X](https://x.com/InovateofRIZI)

## ライセンス

[jundot/omlx v0.8.5](https://github.com/jundot/omlx) を改変した派生製品です。上流のApache-2.0と著作権表記を維持しています。[LICENSE](LICENSE) · [第三者表記](THIRD_PARTY_NOTICES.md) · [上流の固定版](upstream.lock.json)
