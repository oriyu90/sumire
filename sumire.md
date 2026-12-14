# sumire 保守メモ

公開リポジトリの保守メモ (common rules document ルール6準拠)。今後の予定と、
バージョンアップ時に更新すべき箇所を集約する。開発経過の詳細は private の
`common-rules-document` リポジトリ内 `sumire.md` と `sumire/` を参照。

署名は ad-hoc (`codesign --sign -`)・未公証。自動更新は `ProductIdentity.githubOwner`
未設定のため無効 (ADR 0006)。

## 今後の予定

- Developer ID 署名と公証 (Apple Developer Program 加入後)。`build.sh` の署名部に
  `notarytool submit` / `stapler staple` を追加し、ルール8と本文書を更新する。
- 自動更新の有効化 (owner/repo 設定 + Ed25519 signed manifest、ADR 0006 の受け入れ条件)。
- release CI による DMG 生成と signed manifest 付与 (現行はローカルビルド + 手動 Release)。
- `docs/development/macos-ui.md` の未使用 `Ngram/` 記述の整理 (実装は PLE テーブルを
  モデル内に保持するため、データルート直下の Ngram/ は作成のみで未使用)。
- 上流継承の `omlx/` `apps/omlx-*` を残すか整理するかの判断 (別 ADR で決める)。

## バージョンアップ時に更新すべき箇所

1. `apps/sumire-mac/Scripts/build.sh` — `APP_VERSION` と `BUILD_NUMBER`。
2. `CHANGELOG.md` — 新セクションを先頭に追加。
3. `docs/release/known-limitations.md` — 実機で検証した状態に合わせる。
4. `THIRD_PARTY_NOTICES.md` — 依存を追加したら PyAV 同様の表記を追加。
5. `contracts/*.json` を変えたら `make contracts` と `tests/sumire/unit/test_contracts.py`。
6. タグ `vX.Y.Z` はリリース確定コミットに annotated で打ち、DMG と SHA256SUMS.txt を
   GitHub Release に添付 (手順は `docs/release/checklist.md`)。
