# 開発メモ

mise bootstrap の設定を変えるときに、Docker で確かめる手順と、これまでにつまずいた点をまとめる。
テストスクリプトの使い方 (環境変数) は [tests/test-mise-bootstrap.sh](../tests/test-mise-bootstrap.sh) 冒頭のコメントが正。

## 基本の流れ

```sh
# 設定を変えながら試す (ツールのインストールを省くので GitHub API を使わない)
SKIP_TOOLS=1 bash tests/test-mise-bootstrap.sh ubuntu
# 最後に一度だけ、ツールまで含めて両 OS で試す (GITHUB_TOKEN は明示したときだけコンテナに渡る)
GITHUB_TOKEN=... bash tests/test-mise-bootstrap.sh 2>&1 | tee /tmp/bootstrap-test.log
grep -E '^(=====|:::|NG)' /tmp/bootstrap-test.log   # 出力が多いので区切りの行だけ見る
```

- 新しく作ったファイルは、テストの前に `git add` する (スナップショットは git に登録済みのファイルだけで作る)
- 失敗を手で調べるときは `KEEP=1` を付ける。スナップショットが残り、コンテナに入るための `docker run` コマンドが表示される
- **GitHub API のレート制限**: 認証なしは 1 時間に 60 回 (IP ごと) で、ツールまで含めた実行では足りずに失敗することがある。ツールまで含めるときは `GITHUB_TOKEN` を明示して渡す。コンテナ内では第三者のインストールスクリプトも動くので、テストスクリプトは `gh auth token` などを自動では使わない。権限を何も付けないトークンで十分。認証なしの残りは `curl -s https://api.github.com/rate_limit` で確認できる
- CI (`.github/workflows/setup.yml`) は Actions の `GITHUB_TOKEN` (`contents: read`) を明示して渡している

## mise のバージョン

- 必要な mise は **2026.11.3 以上** (lazy のツールを確かめた最も古い版。それより古い版はテストしていない)
  - 2026.9.1: bootstrap の hook で `{{config_root}}` が展開されず、bootstrap が失敗する
  - 2026.9.4〜9.7: bootstrap は通るが `mise dot` コマンドが無い (README の手順やテストで使う)
  - 2026.9.8: lazy は効くが、`mise ls` が入っていない lazy のツールを `(lazy)` ではなく `(missing)` と表示する
- テストのイメージはキャッシュされるので、mise は最初にビルドしたときのバージョンのまま使われる。新しい mise で試すには `REBUILD=1`、特定のバージョンで試すには `MISE_VERSION=v2026.11.3` を付ける
- ホストの mise はコンテナと別物。Docker で通っても、ホストで設定を読めるかは別に確かめる (作業ツリーで `MISE_TRUSTED_CONFIG_PATHS=$PWD mise config ls` など、書き込まないコマンドで)

## つまずいた点

- **グローバルの gitignore で新しいファイルが黙って除外される**: 古いグローバル ignore (`.*` や `*lefthook*`) が残っているマシンでは、`.` で始まるファイルや `.config/` 配下の新しいファイルが `git add -A` で追加されない。コミット前に `git -c core.excludesFile=/dev/null status --short` と `git status --short` を見比べ、足りないものは `git add -f` する
- **テストのスナップショットは git に登録済み (stage 済みを含む) のファイルだけで作る**: CI が checkout するのと同じ内容で、無視されている秘密情報などをコンテナに渡さないため。新しいファイルはテストの前に `git add` (グローバル ignore に当たるなら `git add -f`、中身をまだ stage しないなら `git add -N`) する。登録を忘れたファイルはテストでも使われないので、コミット漏れに気づける
- **bootstrap の前にコンテナのホームにファイルを作らない**: `git config --global` で `~/.gitconfig` を作ると、dotfiles の配置と衝突する。git の設定は `GIT_CONFIG_COUNT` などの環境変数で渡す (テストスクリプト参照)
- **git の hook から呼ばれるスクリプトは、別のリポジトリや一時ディレクトリに対して git を使う前に `GIT_DIR` などを消す** (呼び出し元のリポジトリ自体を調べる `lefthook/*.yaml` のジョブは消さない): git は hook の実行時に `GIT_DIR` などを設定する。これを引き継いだ `git init` が一時ディレクトリではなく呼び出し元のリポジトリを再初期化し、worktree から push したときに共有の設定へ `core.bare=true` が書かれて main の作業ツリーが使えなくなったことがある。`while IFS= read -r v; do unset "$v"; done < <(git rev-parse --local-env-vars)` で消す (tests/lefthook-dump.sh 参照)。直すときは `git -C <main のパス> config core.bare false`
- **リポジトリ内の `.config/mise/mise.toml` もプロジェクトの設定として読まれる**: clone しただけの状態では信頼されていないので、README の手順は `mise trust --all`。`--from` の後の hook ではパスを明示して trust する (`--from` の実行中は一時的に信頼されているので、`--all` は何も記録しない)
- **`--dry-run` は hook を実行しない**: 以前の手順の生成物が残った argc-completions は、除外を登録する pre-repos hook が動かないので `--dry-run` では「local changes」で止まる (実際の `mise bootstrap` は通る)
- **dotfiles のリンクをディレクトリ単位からファイル単位に変えるときは移行が要る**: 以前 `~/.config/git` をディレクトリごとリポジトリにリンクしていたマシンで `~/.config/git/ignore` をファイル単位でリンクすると、配置先がリポジトリのファイル自身になる。`--force-dotfiles` ではリポジトリの `ignore` が自分自身を指す symlink に置き換わり、中身が消えた。[bootstrap/migrate-dir-links.sh](../bootstrap/migrate-dir-links.sh) に対象を追加し、既存マシンのシナリオでテストする
- **逆に、ファイル単位からディレクトリ単位に変えるときも移行が要る**: `~/.config/mise` が実ディレクトリで、中の `config.toml` と `mise.toml` だけがリポジトリへのリンクになっていたマシンでは、ディレクトリごとリンクする設定に対して mise が「refusing to overwrite existing files」で止まった。中身がすべてリポジトリの同じ場所へのリンクなら消しても失うものは無いので、[bootstrap/migrate-dir-links.sh](../bootstrap/migrate-dir-links.sh) の `linked_dirs` に足すと、リンクを消してディレクトリを空にする。ほかのもの (実ファイルなど) があれば触らず mise が止まるので、中身を見て決める
- **`dotfiles.root` はチェックアウトの場所を表せない**: `{{config_root}}` は展開されず、その名前のディレクトリが作られる。相対パスは実行時のカレントディレクトリ基準で、リンクも相対パスで壊れる。固定のパスだと別のチェックアウト (worktree) から取り込んだときにファイルと設定が別々のチェックアウトに入る。設定の取り込みは `mise run dot:add <path>` を使う
- **`mise run` は設定のツールをすべて自動でインストールする** (`task.run_auto_install` が既定で true): `SKIP_TOOLS=1` でもテストの `mise run dot:add` が 49 個のツールを入れようとし、GitHub API のレート制限で失敗したことがある。また `tools:disable` が、外すツールを先にインストールしてしまう。このリポジトリの `mise.toml` で無効にしている (ほかのプロジェクトには効かない)
- **`mise ls` や `mise run` は `latest` を解決するために GitHub API を使う**: ツールが入っていないと、自動インストールを止めても API を呼ぶ (レート制限に当たっても警告だけで失敗はしない)。`SKIP_TOOLS=1` のテストの判定には `mise ls` を使わず、`mise settings get` などを使う
- **`disable_tools` (マシンごとにツールを外す) の癖**: [bootstrap/tools.sh](../bootstrap/tools.sh) がまとめて扱っている
  - `config.local.toml` の値はプリセット (`config.toml`) に足されず置き換わる。`MISE_DISABLE_TOOLS` も同じ
  - リポジトリの別のチェックアウトの中では、そのチェックアウトの `.config/mise/config.toml` がプロジェクトの設定として優先される
  - 名前を間違えても何も言われない。外しただけではインストール先と shim が残り、`mise prune` でも消えない (`mise uninstall --all <tool>` で消える)
  - `mise config set` は空のリストを書けない (`'[]'` は `["[]"]` になり、`--remove` で空にするとキーごと消えてプリセットに戻る)
  - `mise settings get` はリストを名前順に表示する
- **`lazy = true` のツールの癖** (2026.11.3〜2026.11.8 で確かめた):
  - bootstrap の tools フェーズ・`mise install`・`mise upgrade` は、まだ入っていない lazy のツールを入れない。入れるのは shim の初回の実行、`mise exec`、`mise install --include-lazy`、名前を指定した `mise install <tool>`
  - `mise bootstrap status --missing` は、まだ入っていない lazy のツールを missing と数えて失敗する。テストでは、その実行だけ `MISE_DISABLE_TOOLS` に lazy のツールを足して調べる (`status_without_lazy`)
  - registry にコマンド名が無いツール (`aqua:`・`github:`・`pipx:` など) は `lazy_bins` が要る。無いと `mise reshim` が `Skipping invalid lazy shim declaration` と警告し、shim を作らない
  - shim は入る前からあるので `command -v` が成功する。`mise which <tool>` は入っていなければ失敗する (入れはしない)
  - shim はマシンで 1 つなので、`mise run` を実行した場所の設定で作り直される。テストでは、duckdb を外したあと別のチェックアウトで `mise run tools:status` すると duckdb の shim が戻り、CI の「外した duckdb が PATH に残っている」で失敗した (手元の SKIP_TOOLS=1 ではこの確認をしないので気づかなかった)。外した場所で `mise reshim` すると消える
- **`[bootstrap.directories]` で作るディレクトリは root の持ち物になる**: `~/.local/share/mise` を作らせたら、mise が shims を作れなくなった。ユーザーのディレクトリは hook の `mkdir -p` で作る
- **1 回目が通るだけでは足りない**: 2 回目の `mise bootstrap` と、clone したリポジトリに変更が残っていないことまで確かめる。タスクの生成物で argc-completions が dirty になり、2 回目の repos フェーズが失敗したことがある
- **Dockerfile の「素のマシン」の再現には意図がある**: パッケージリストの扱いや一般ユーザーで動かす理由は [Dockerfile](../Dockerfile) のコメントを参照
- **ツールの挙動は Docker で試す**: codex や herdr が設定ファイルをどう書き換えるかは、ホストではなく Docker で試す (ホストでは herdr のサーバーが動いていて、実際に使っている設定がある)。スクリプトをマウントしてツールを入れて実行する

  ```sh
  docker run --rm -v "$PWD/try.sh:/t.sh:ro" dotfiles-bootstrap:ubuntu \
    bash -c 'mise use -g herdr@latest && eval "$(mise activate bash --shims)" && bash /t.sh'
  ```

## WSL

- Docker では本物の WSL を試せない。テストは `WSL_DISTRO_NAME` で模擬している
- WSL の上で Docker を動かしても、コンテナからは通常 binfmt_misc (`WSLInterop`) が見えないので WSL ではない扱いになる。ガード (`bootstrap/check-wsl-dotfiles.sh`) の判定にカーネル名を使わないのはこのため
- `wsl` 環境はグローバルの miserc (`.config/mise/miserc.toml`) で選ぶ。プロジェクトの `.miserc.toml` は信頼なしで読まれるので、mise 2026.10.19 からテンプレートで `get_env()` を使えず、`env` も空になる (`get_env()` は展開されずに TOML の解析エラーになる)
- グローバルの miserc でもテンプレートでは環境変数しか使えない (`exec()` や `read_file()` は使えない)

## lefthook

- `lefthook run test` は `lefthook/*.yaml` を `lh` と同じく取り込んだ設定を検査する ([tests/lefthook-dump.sh](../tests/lefthook-dump.sh))
- worktree などで `lh` を実行しない。マシンごとの `.lefthook-local.yaml` が作られ、コミット時に `lefthook/*.yaml` の linter が動くようになる
- `bash tests/test-lefthook-lint.sh` は Docker で `lefthook/*.yaml` を取り込んだリポジトリを作り、mise を activate していない PATH でコミットして、各ジョブが悪い例で失敗し、良い例と `lh run fix` で直したものを通すことを確かめる。lazy のツールを毎回入れ直すので、何度も繰り返さない (go・rust・terraform・k8s は含めていない)
- ジョブを足したら、悪い例が「そのジョブで」失敗することを確かめる。ツールが入らなかったときも同じジョブが失敗するので、テストは mise のエラーが出たら止める
- lefthook 2.x で確かめたこと:
  - `exclude` は glob だけ。正規表現の文字列は何にもマッチしない
  - `glob` の `*` は `/` にもマッチする (`*.sh` は下の階層にもマッチする)。先頭が文字のパターン (`[Dd]ockerfile*`) はルート直下にしかマッチしない
  - `files` を設定していないジョブで `{files}` を使うと、ジョブは常にスキップされる
  - `file_types` の `text/x-shellscript` は shebang で判定し、zsh も含む。`symlink` は切れたリンクを含まない (`{staged_files}` から落ちる)
  - `templates` は extends したファイルでも使えるが、`{staged_files}` などを展開した後に置き換わる (テンプレートの中の `{staged_files}` は展開されない)。そのためテンプレートではシェル関数を定義し、ファイルは引数で渡す
  - `rc` は `lefthook run` では読まれず、`lefthook install` が hook スクリプトに埋め込む。シェルの変数は hook の実行時に展開される
  - `parallel: false` は既定値なので `lefthook dump` に出ない
  - ジョブは `sh` で動く。Ubuntu の `sh` (dash) の `echo` は `\n` などを解釈するので、変数の中身は `printf '%s\n'` で渡す (Arch の `sh` は bash なのでホストでは気づかない)
- mise の lazy の shim は、コマンドの引数の `--offline` を mise 自身の指定と取り違え、初めての実行でツールを入れられない (zizmor は `ZIZMOR_OFFLINE` で指定する)

## CI

- [.github/workflows/setup.yml](../.github/workflows/setup.yml) は `master` 向けの PR でしか自動で動かない。別のブランチをベースにした PR では手動で起動する

  ```sh
  gh workflow run setup.yml --ref <branch>
  gh run list --workflow setup.yml --branch <branch> --limit 1
  ```
