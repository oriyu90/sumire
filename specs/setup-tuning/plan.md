# 調査結果と実装計画

- `SetupSession` は選択フォルダ直下のみ `identify` し、インストール済み判定がディレクトリの存在検査だけ。コレクションや先に取得済みのフォルダを構造・サイズ・チェックポイントで確認する。最終確定時のインポートは従来同様ハッシュ検証する。
- `server.real_text` は温度/出力上限を使うが、Top P / Top K / 繰り返しペナルティは未配線。MTP は `mlx_lm.BatchGenerator`、OFF は `mlx_vlm.generate_step`。両方のロック済み依存の呼び出しを検証する。
- `AdmissionController` にFIFOがあるものの実モデルは1並列固定。キュー断線と生成終了時の解放をテスト。Qwen4のMLXモデルの所有スレッドは変えず、複数リクエストを受ける場合はモデル・キャッシュの共有状態と MTP の整合性を別に検証する。
- `Qwen4TextModel` は PLE を mmap 固定。N-gram テンソルは PLE の一部。`configure_qwen4_exp_runtime` で切替可能な既存モードの実装を確認してから接続。RAM条件は UI とworker両方で判定する。
- `RuntimeConfig.cache` の既存キーはQwen4推論の状態再利用に未接続。既存MLXキャッシュの互換性を調べ、バージョン固定の再利用可能な状態のみ保存。ON/OFFや容量の表示だけ先行させない。prefillは両経路で対応するMLXパラメータを選ぶ。
- アプリは `settings.json`、worker は schema 管理の `current.json`。未保存draftを検証に渡す経路を明示し、合格前の現行config書き換えは不可。設定・APIキーは分離。LANはオプトイン、認証は常時必須。
- 再設定は旧workerを取得完了まで保持し、検証時のみ切替。取消・失敗・ポート競合には既存に戻す。設定項目はグループ化し、日本語を含む表示・既定値・入力妥当性をテスト。
- 検証: SwiftPM、`make test contracts lint`、実モデルは1インスタンスだけの隔離データでプローブ、必要に応じてキャッシュヒット・多重リクエスト・キューの実測、未公開署名+DMG検証。96 GiB 実機検証ができない場合は明示する。
