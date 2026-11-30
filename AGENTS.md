# AGENTS.md

このリポジトリは dotfiles。mise bootstrap でマシンをセットアップする (手順は README.md、開発メモは docs/development.md)。

## 守ること

- 設定を変えたら Docker で確かめる。繰り返すときは `SKIP_TOOLS=1 bash tests/test-mise-bootstrap.sh`。ツールまで含めた実行は最後に一度だけ (GitHub API のレート制限があるため)。そのときの `GITHUB_TOKEN` は人間が明示して渡す (エージェントが `gh auth token` などで取得して渡さない)
- ツールの挙動の実験はホストでしない。Docker で行う (ホストの設定やサーバーは実際に使われている)
- 1 回目の bootstrap だけでなく、2 回目の実行と clone したリポジトリに変更が残っていないことまで確かめる
- テストのスナップショットは git に登録済み (stage 済みを含む) のファイルだけで作るので、新しいファイルはテストの前に `git add` する
- コミット前に `git -c core.excludesFile=/dev/null status --short` と `git status --short` を見比べる。グローバルの gitignore で黙って除外されたファイルは `git add -f` する
- git の hook から呼ばれるスクリプトで、別のリポジトリや一時ディレクトリに対して git を使うときは、先に `git rev-parse --local-env-vars` の変数を消す (引き継いだ `GIT_DIR` で呼び出し元のリポジトリを壊したことがある)。`lefthook/*.yaml` のジョブのように呼び出し元のリポジトリ自体を調べるものは消さない (`GIT_INDEX_FILE` を消すと stage の内容を正しく読めない)
- 設定ファイルを管理に加えるときは `mise run dot:add <path>` を使う (`mise dot add -l` は追記先とファイルの置き場所がずれることがある)
- dotfiles のリンクをディレクトリ単位からファイル単位に変えるときは、`bootstrap/migrate-dir-links.sh` に対象を追加し、既存マシンのテストを足す (`--force-dotfiles` がリポジトリのファイルを壊したことがある)
- worktree で `lh` を実行したり `.lefthook-local.yaml` を作ったりしない
- `master` 以外をベースにした PR では CI が自動で動かないので `gh workflow run setup.yml --ref <branch>` で起動する
- 必要な mise は 2026.11.3 以上。ホストの mise はコンテナと別物なので、ホストで設定を読めるかは別に確かめる
