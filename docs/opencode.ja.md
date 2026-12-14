# OpenCode から sumire を使う

sumire を起動し、メニューバーの **ダッシュボード…** で API URL・モデル ID を確認して、伏せ字の API キーをコピーします。以下は同じ Mac で使う [OpenCode 2.x のプロバイダー設定](https://opencode.ai/docs/providers/#custom) の例です。

```json
{
  "$schema": "https://opencode.ai/config.json",
  "providers": {
    "sumire": {
      "name": "sumire",
      "env": ["SUMIRE_CLIENT_API_KEY"],
      "package": "@opencode/ai/providers/openai-compatible",
      "settings": {"baseURL": "http://127.0.0.1:8124/v1", "encoding": "none"},
      "models": {
        "oq4e": {
          "name": "Qwen4 oQ4e (sumire)",
          "capabilities": {"tools": true, "input": ["text", "image"], "output": ["text"]},
          "limit": {"context": 32768, "output": 4096}
        }
      }
    }
  }
}
```

この例を既存の `opencode.json` に統合します。ダッシュボードの値が例と違う場合は、URL とモデルのキーを置き換えてください。`limit` は最初に試す保守的な値です。sumire で設定したコンテキスト・回答の上限より大きくしないでください。API キーを設定ファイルやコマンド履歴に書かず、OpenCode を実行するプロセスに `SUMIRE_CLIENT_API_KEY` を渡すか、OpenCode の `/connect` で対象プロバイダーに登録します。バックグラウンドサービスを利用する場合は、ターミナルだけに設定した環境変数はサービスに引き継がれないことがあります。

OpenCode の `/models` で `sumire/oq4e`（または `sumire/oq2_5e`）を選びます。画像を添付して、たとえば「画像の主な色は何？」と聞けます。ツールはクライアント側で実行されるため、OpenCode の権限設定は引き続き有効です。sumire 自体はツールを実行しません。

## API で動画を使う場合

`POST /v1/chat/completions` のユーザーメッセージの `content` に、`{"type":"video_url","video_url":{"url":"data:video/mp4;base64,…"}}` とテキストを順に入れます。H.264／HEVC の MP4（最大30秒、1920×1080画素相当以下）を時刻付き最大8フレームとしてモデルに渡します。音声は使いません。画像は `image_url` の PNG／JPEG／WebP のデータURLです。1リクエストの上限はメディア8パーツ・デコード前のバイナリ合計12 MiB・視覚4,096トークンです。HTTP URL、ローカルファイルのパスやアニメーション画像は受け付けません。動画は OpenCode の添付対応とは別機能です。

画像・動画があるリクエストのみ、通常の視覚生成を使い、MTP とテキスト用プレフィルキャッシュを使いません。テキストと関数ツールだけのリクエストは、従来どおり設定に従います。対応は Chat Completions の JSON／SSE のみで、関数定義の `strict: true` は未対応です。
