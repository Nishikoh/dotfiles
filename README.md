# dotfiles

[![CI](https://github.com/Nishikoh/dotfiles/actions/workflows/setup.yml/badge.svg?branch=master)](https://github.com/Nishikoh/dotfiles/actions/workflows/setup.yml)

[mise bootstrap](https://mise.jdx.dev/bootstrap.html) で Ubuntu と Arch (どちらも WSL を含む) をセットアップする。mise は 2026.11.3 以上が必要。

| 何を | どこで宣言しているか |
| --- | --- |
| OS パッケージ・clone するリポジトリ・symlink する dotfiles・タスク | [mise.toml](mise.toml) |
| WSL だけの差し替え | [mise.wsl.toml](mise.wsl.toml) ([.config/mise/miserc.toml](.config/mise/miserc.toml) が WSL のときに読み込む) |
| インストールするツール | [.config/mise/](.config/mise/) (`~/.config/mise` にリンクされる)。既定で外すツール (プリセット) は `config.toml` の `disable_tools`、マシンごとの変更は `~/.config/mise/config.local.toml` ([マシンごとにツールを外す](#マシンごとにツールを外す)) |
| Claude Code のステータスライン (ccstatusline) の設定 | [.config/ccstatusline/settings.json](.config/ccstatusline/settings.json) (パソコン用)・[.config/ccstatusline/mobile.json](.config/ccstatusline/mobile.json) (狭い画面用) (`~/.config/ccstatusline/` にリンクされる) |
| ruff・rumdl の既定の設定 (プロジェクトに設定が無いときに使われる) | [.config/ruff/ruff.toml](.config/ruff/ruff.toml)・[.config/rumdl/rumdl.toml](.config/rumdl/rumdl.toml) (`~/.config/` にリンクされる) |
| git の hook (lefthook) | [lefthook/](lefthook/) ([git の hook](#git-の-hook-lefthook)) |
| codex の設定 | [etc/codex/config.toml](etc/codex/config.toml) (`/etc/codex/config.toml` にコピーされる) |
| Docker Hub のミラー (`mirror.gcr.io`) | [bootstrap/docker-registry-mirror.sh](bootstrap/docker-registry-mirror.sh) (`/etc/docker/daemon.json` の `registry-mirrors` に足す。[Docker Hub のミラー](#docker-hub-のミラー)) |

## 新しいマシン

### 1. 前提をそろえる

```sh
# Ubuntu
sudo apt-get update && sudo apt-get install -y ca-certificates curl git
# Arch
sudo pacman -S --needed curl git sudo

# mise (~/.local/bin/mise に入る。zsh の設定 zsh/02path.zsh はこのパスの mise を使う)
curl https://mise.run | sh
```

### 2. bootstrap する

```sh
# Ubuntu / Arch
~/.local/bin/mise bootstrap --from https://github.com/Nishikoh/dotfiles.git --from-dir ~/setup/dotfiles --yes

# WSL では -E wsl を付ける
~/.local/bin/mise -E wsl bootstrap --from https://github.com/Nishikoh/dotfiles.git --from-dir ~/setup/dotfiles --yes
```

- clone 先は `~/setup/dotfiles` にする。zsh の設定がこのパスを前提にしている
- OS パッケージと `/etc/codex` を入れるときと、`/etc/docker/daemon.json` を変えるときに sudo のパスワードを聞かれる (`--yes` が省くのは mise の確認だけ)
- ツールのインストールで GitHub API のレート制限に当たったら、`GITHUB_TOKEN` を設定して再実行する
- 使うツールが少ないマシンは、先に [最小構成のマシン](#最小構成のマシン) を読む

### 3. 実行後にやること

```sh
# ログインシェルを zsh にする (bootstrap は変更しない)。反映はログインし直してから
sudo chsh -s /usr/bin/zsh "$(id -un)"
```

- 必要なら対話的なセットアップをする: `mise run setup:copilot` (GitHub へのログイン)、claude や codex などは初回起動時にログインする
- Claude Code のステータスライン (ccstatusline) は powerline を使わず、背景色なしの灰色の文字を罫線の `│` で区切る (目に優しいように、文字色は明るさの違う灰色 2 つだけにしている)。使用量の表示は claude にログインしてから出る
- コンテキストと 5 時間枠・週の使用量は、70% を超えると黄色、85% を超えると赤になり `⚠` が付く。ccstatusline に値で色を変える設定が無いので、custom-command widget から [.config/ccstatusline/usage-level.sh](.config/ccstatusline/usage-level.sh) を呼んで、Claude Code が渡す JSON (`context_window` と `rate_limits`) から出している (しきい値と色はこのスクリプトで変える)。5 時間枠と週の使用量は、セッションの最初の応答が返るまで `--` になる (Claude Code が `rate_limits` を渡すのは応答の後で、Pro・Max・Ultra の契約のときだけ)
- starship のプロンプトは Nerd Font の記号を使う。端末 (Windows Terminal など、表示する側) のフォントを Nerd Font にする
- gcloud など一部のツールは既定で入らない (bootstrap の最後に `外しているツール: ...` と表示される)。使うものは `mise run tools:enable` で入れる ([マシンごとにツールを外す](#マシンごとにツールを外す))
- WSL では [.config/herdr/config.wsl.toml](.config/herdr/config.wsl.toml) を WSL 用 (ssh・画面描画・通知) に調整してコミットする。今は WSL 以外の設定のコピー

## WSL

- グローバルの miserc ([.config/mise/miserc.toml](.config/mise/miserc.toml)。`~/.config/mise` にリンクされる) が `WSL_DISTRO_NAME` を見て `wsl` 環境を選び、[mise.wsl.toml](mise.wsl.toml) が herdr の設定を `config.wsl.toml` に差し替える。`wsl` 環境は WSL のどのディレクトリでも選ばれる
- `WSL_DISTRO_NAME` が無い実行 (ssh 経由など) や、初回に `-E wsl` を付け忘れた場合は、次のメッセージで止まる。`mise -E wsl bootstrap` で再実行する

  ```text
  WSL ですが WSL 用の設定がリンクされていません。'mise -E wsl bootstrap' で再実行してください
  ```

- [bin/ssh](bin/ssh) は WSL では Windows の `ssh.exe` を使う (仕組みはファイル冒頭のコメント)
- [bin/wsl-disk](bin/wsl-disk) は今のディストリビューションの VHDX の容量と、compact で減る容量の目安・compact の手順を表示する

## 既存のマシンに適用する

前提: `~/setup/dotfiles` に clone してあり、2026.11.3 以上の mise が `~/.local/bin/mise` にある (`curl https://mise.run | sh` で入る。パッケージマネージャーで入れた mise だけだと、zsh の起動時に `~/.local/bin/mise` が見つからずエラーになる。`mise --version` で確認し、古ければ `mise self-update`)。

```sh
cd ~/setup/dotfiles
git pull
mise trust --all   # リポジトリ内の .config/mise/mise.toml も一緒に信頼する
mise bootstrap --dry-run
mise bootstrap
```

- 置き換え先に実ファイル (例: 以前コピーした `~/.config/lazygit`) があると dotfiles の配置で止まる。中身がリポジトリと同じか、取り込み済みであることを確かめてから `mise bootstrap --force-dotfiles` (WSL では `mise -E wsl bootstrap --force-dotfiles`) で置き換える
- 以前の手順で `~/.config/git` をディレクトリごとリポジトリにリンクしていたマシンでは、bootstrap がリンクを外して実ディレクトリに戻す (他のツールがリポジトリ側に書いた `config` などはそこへ移す)。`--dry-run` は hook を実行しないので、このようなマシンでは `~/.config/git/ignore` の衝突を報告して止まる
- 以前の手順 (Argcfile.sh) で補完を生成したマシンでは、`~/setup/argc-completions` に残った生成物のせいで `--dry-run` が「local changes」で止まる。`mise bootstrap` は repos フェーズの前に生成物を git から無視させるので、そのまま実行してよい
- 上流の argc-completions は 2026-11 に main が履歴ごと v2 に置き換わった。それより前に clone したマシンでは、`mise bootstrap` が repos フェーズの前に v2 の main に切り替える (v1 が `bin` に入れた `yq` なども消す)。手元に変更やコミットがあると切り替えずに止まるので、片付けるか `~/setup/argc-completions` を消してからやり直す。`99local.zsh` などの読み込みは以前の行のままでも動くが、`mise run setup:completion` が表示する 1 行 (`cache/init-shell/init-zsh.sh` を読む) に替えられる
- ccstatusline: 以前 `bun add -g ccstatusline` などで入れていたら、mise の版と二重になるので外す (`bun remove -g ccstatusline`)。`~/.config/ccstatusline/settings.json` が実ファイルなら、リポジトリに取り込んでから上の `--force-dotfiles` で置き換える
- codex: `~/.codex/config.toml` から [etc/codex/config.toml](etc/codex/config.toml) と重複するキーを取り除く。残すと `/etc/codex/config.toml` より優先される

## 日々の運用

```sh
cd ~/setup/dotfiles && git pull && mise bootstrap   # リポジトリの変更を反映する
mise upgrade                                       # ツールを更新する
mise bootstrap repos update                        # clone したリポジトリ (argc-completions など) を更新する
mise bootstrap status                              # 宣言どおりになっているか確認する
mise tasks                                         # 個別のタスク (setup:copilot など)
mise dot unapply                                   # dotfiles の symlink を外す

# 新しい設定を管理に加える (チェックアウトの中で実行)。ファイルをそのチェックアウトに移して symlink し、mise.toml に相対パスで追記する
mise run dot:add ~/.config/foo
```

- `etc/codex/config.toml` はコピーなので、編集したら `mise bootstrap` で反映する
- symlink で配置したファイルは、`~/.config` 側で編集してもリポジトリに反映される
- ccstatusline の設定は、端末で `ccstatusline` を実行して開く TUI で変える (保存するとリポジトリのファイルが書き換わる)。TUI は末尾に改行を付けずに保存するので、コミットの前に足す (コミット時の hook が止める)。ccstatusline の版が上がって設定の形式が変わると、読み込み時に変換され、TUI で保存したとき (移行が通知メッセージを足す版では、ステータスラインを表示したときにも) ファイルが書き換わる。`mise upgrade` の後に差分が出たら、中身を確かめてコミットする (TUI で保存したときは、元のファイルが `~/.config/ccstatusline/settings.json.v<N>.bak` に残る)。TUI の「Install to Claude Code」は `.claude/settings.json` も書き換える (下の幅による切り替えが消える)
- ステータスラインは端末の幅で設定を切り替える。`.claude/settings.json` の `statusLine.command` が、Claude Code の渡す `COLUMNS` が 64 以下 (herdr の `mobile_width_threshold` の既定値。これ以下で herdr がモバイル表示になる) のとき `mobile.json` を、それ以外は `settings.json` を読ませる。`mobile.json` が読めないときは `settings.json` を使う (無いパスを `--config` に渡すと、ccstatusline がそこに既定の設定を作るため)。パソコン用は 2 行、狭い画面用は 4 行 (大事な項目が各行の左端に来るように分ける) で、項目のまとまりと並び順 (コンテキスト・キャッシュ → 5 時間枠と週の使用量 → モデル・effort → リポジトリ・PR) はそろえている。狭い画面用を TUI で直すときは `ccstatusline --config ~/.config/ccstatusline/mobile.json` で開く。hook が要る widget (Skills) を足すと、TUI が足す hook (`<statusLine のコマンド> --hook`) はこの `sh -c` の形では ccstatusline に `--hook` が届かないので、コマンドを直す

## Docker Hub のミラー

`dockerd` があるマシンでは、bootstrap の最後に [bootstrap/docker-registry-mirror.sh](bootstrap/docker-registry-mirror.sh) が `/etc/docker/daemon.json` の `registry-mirrors` に `https://mirror.gcr.io` を足し、Docker が動いていれば reload する (コンテナは止まらない)。ほかの設定とミラーは残し、元のファイルは `daemon.json.bak` に残す。足せないとき (JSON が壊れているなど) は、ファイルを変えずに bootstrap がエラーで終わる。dockerd の引数に `--registry-mirror` があるマシンでは足さない (重なると dockerd が起動しなくなる)。

- この dotfiles は Docker を入れない。後から Docker を入れたマシンでは、もう一度 `mise bootstrap` を実行する
- WSL で Docker Desktop を使うマシンは対象外 (設定は Windows 側の Docker Desktop にある)
- 効くのは Docker Hub のイメージだけ (`ghcr.io` などには効かない)。ミラーに無いイメージは Docker Hub から直接取得する
- `--dry-run` は hook を実行しないので、この変更は表示されない
- 確認: `docker info --format '{{json .RegistryConfig.Mirrors}}'`

## たまに使うツール (lazy)

[.config/mise/mise.toml](.config/mise/mise.toml) で `lazy = true` を付けたツール (gcloud・duckdb・yazi・go・terraform 関係など) は、bootstrap では入れず、最初にコマンドを実行したときに shim から入る。どのマシンでも同じ一覧のまま、使ったものだけが入る。

```sh
mise install --include-lazy   # lazy のツールも前もって入れる (オフラインで使うときなど)
mise install duckdb           # 1 つだけ前もって入れる
```

- `mise upgrade` は、入っている lazy のツールを更新するが、まだ入っていないものは入れない
- shim は入る前からあるので、`command -v` はインストール前でも成功する。実体があるかで分けるときは、PATH で見つかったのが shim (`~/.local/share/mise/shims/`) かを見る ([zsh/07plugin.zsh](zsh/07plugin.zsh) の gcloud)
- 初めての実行ではダウンロードが始まり、ネットワークが要る。そのため zsh の起動時に呼ぶツール (starship・zoxide・fzf・worktrunk・argc・eza) と、git・毎回の hook・ほかの設定から呼ぶツール (delta・gh・lefthook・typos・gitleaks・rg・yq・jq・hunk・herdr・fd) は lazy にしない。テストで確かめている。例外として、そのファイルをコミットしたときにだけ hook から呼ぶ linter と formatter (shellcheck・ruff・go・terraform 関係など。[git の hook](#git-の-hook-lefthook)) は lazy にしている (そのリポジトリでの初めてのコミットがダウンロードを待つことがある)
- shim は PATH の `/usr/local/bin` や `/usr/bin` より前にあるので、mise の外で入れたもの (apt や公式インストーラの gcloud・terraform など) を隠し、初めての実行で mise 版が入る。外で入れたものを使うマシンでは `mise run tools:disable gcloud` (terraform は `github:tofuutils/tenv`) で外す
- `aqua:`・`github:`・`pipx:` などのツールを lazy にするときは、`lazy_bins` にコマンド名を書く (書かないと shim が作られず、`mise reshim` で警告が出る)
- helix の LSP (marksman など) は `mise exec` で起動するので、初めて開いたときに入る (入るまで LSP は動かない)
- Codex のサンドボックスの中でも入れられるよう、`etc/codex/config.toml` で mise のデータディレクトリ (`~/.local/share/mise/`) を書き込み可にしている
- 外したツール (下の `disable_tools`) と、許可リスト (最小構成のマシン) に無いツールは、lazy でも入らない。外したまま lazy を付けておくと、外すのをやめたマシンでは lazy になる (rust)
- lazy のツールを外したマシンでも、そのツールを外していない場所 (このリポジトリの別の worktree など) で `mise run` すると shim が作り直される。実行しても入らずに `not a valid shim` で失敗するだけだが、`command -v` は成功する。外した設定の場所 (ホームなど) で `mise reshim` すると消える

## マシンごとにツールを外す

外したツールは bootstrap や `mise upgrade` でインストールされず、PATH にも出ない。既定では [.config/mise/config.toml](.config/mise/config.toml) の `disable_tools` (プリセット。今は rust だけ) を外す。rust は shim が rustup の cargo を隠すので外している。大きいだけのツールは外さずに lazy にする。新しいマシンもプリセットのまま bootstrap し、必要ならあとから変える。

```sh
# チェックアウトの中で実行する
mise run tools:status                  # 外しているツールと、その設定元 (プリセットかこのマシンか) を表示する
mise run tools:enable rust             # 戻してインストールする
mise run tools:enable --no-install rust  # 戻すだけ。rust は lazy なので、初めて cargo を実行したときに入る
mise run tools:disable duckdb rclone   # 外してアンインストールする (ディスクと shim も消える)
mise run tools:disable                 # 引数を省くと fzf で選ぶ (TAB で選択、ENTER で決定)。tools:enable も同じ
```

- 変更は `~/.config/mise/config.local.toml` の `disable_tools` に書かれる。プリセットと同じに戻ると消え、以後はプリセットの変更に従う。`~/.config/mise` はリポジトリへの symlink なので実体はリポジトリの `.config/mise/` にあるが、git では無視される
- 手で編集するときの注意 (タスクはこれらを扱う):
  - `disable_tools` はプリセットに足されず**置き換わる**。そのマシンで外すツールをすべて書く (`[]` ならすべて入れる)
  - 名前は [.config/mise/mise.toml](.config/mise/mise.toml) のキーと同じにする (例: `"github:tofuutils/tenv"`)。違う名前は何も言わずに無視される
  - 外しただけではインストール済みのものが残り、shim を実行すると `not a valid shim` のエラーになる。`mise uninstall --all <tool>` で消す (`mise prune` では消えない)。残っているツールは `tools:status` と bootstrap の最後に `入っているが使われないツール` として表示される
- 外したツールは、プロジェクトの `mise.toml` に書かれていても使われない。rust などを使うプロジェクトがあるマシンでは `mise run tools:enable rust` で戻す
- bun・uv・lefthook・fzf は外さない (npm: と pipx: のツール、git の hook、zsh の設定と tools タスクの選択で使う)。`tools:disable` も外さない
- リポジトリの別のチェックアウト (worktree) の中では、そのチェックアウトの `.config/mise/config.toml` が優先されるので、このマシンの設定に関係なくプリセットになる (`tools:status` は食い違うときに表示する)

## 最小構成のマシン

使うツールが少ないマシンでは、外すものを並べるより、使うものを並べる。プリセット ([.config/mise/presets/](.config/mise/presets/)) の `enable_tools` (許可リスト) に書いたツールだけを入れ、それ以外は入らない。`config.toml` の `disable_tools` は使われない。

新しいマシンでは、ツールを入れずに bootstrap し、プリセットを選んでからツールを入れる。

```sh
# 1. ツールを入れずに bootstrap する (WSL では mise -E wsl bootstrap ...)
~/.local/bin/mise bootstrap --from https://github.com/Nishikoh/dotfiles.git --from-dir ~/setup/dotfiles --yes --skip tools,task
# 2. プリセットを選ぶ
cd ~/setup/dotfiles && ~/.local/bin/mise run tools:preset minimal
# 3. 選んだツールだけを入れる
~/.local/bin/mise bootstrap --yes
```

- `tools:preset minimal` は `~/.config/mise/conf.d/preset.toml` (git に無視される) から `presets/minimal.toml` へ symlink を張る。プリセットの変更は `git pull` でそのまま反映される。`mise run tools:preset off` でやめる
- 今の `minimal` は argc・aqua:worktrunk・bat・bun・claude・codex・delta・dust・eza・fzf・gh・helix・herdr・jq・lazygit・node・npm:ccstatusline・starship・uv・zoxide。jq・npm:ccstatusline・delta・gh はリポジトリの設定 (Claude の hook と statusLine、git の pager と認証) が使うので外さない。このうち dust・lazygit は lazy なので、bootstrap では入らず、初めて実行したときに入る
- プリセットのファイルの名前を変えたり消したりしない。選んでいるマシンではリンクが切れ、mise は何も言わずに許可リストなしに戻る。bootstrap はツールを入れる前に止まるが、`mise upgrade` は止まらない
- 一覧は置き換わる (足されない)。一覧に無いツールは、プロジェクトの `mise.toml` に書いてあっても使われない
- 名前を間違えても mise は何も言わない。`tools:preset` は設定に無い名前を拒否し、テストですべてのプリセットの名前を確かめている
- ツールを足すときは、プリセットを編集するか、新しいプリセットを足す。そのマシンだけ一覧を変えるときは、`config.local.toml` に `enable_tools` の全体を書く (プリセットより優先される。以後プリセットの変更は届かない)。`mise run tools:status` に設定元が出る
- 許可リストのマシンでは `tools:disable` と `tools:enable` は使えない
- 既存のマシンで後から選んだ場合、一覧から外れたツールは残り、shim を実行すると `not a valid shim` のエラーになる (zoxide などは zsh の起動のたびにエラーになる)。`tools:status` と bootstrap の最後に `入っているが使われないツール` と、消すコマンド (`mise uninstall --all <tool>...`。shim も消える) が表示される

## git の hook (lefthook)

[lefthook/](lefthook/) は、ほかのリポジトリで使う linter と formatter の設定。そのリポジトリで `lh` (zsh/06func.zsh の lefthook のラッパー) を実行すると、git に無視される `.lefthook-local.yaml` が `lefthook/*.yaml` を取り込む。

```sh
lh install       # 初めてのときと、lefthook/rc.sh を足す前に install したリポジトリで一度。以後はコミットのたびに lint が動く (unstable のタグのものは除く)
lh run lint      # stage したファイルを検査する (--all-files ですべてのファイル。unstable のタグのもの (ty・trivy) も動く)
lh run fix       # stage したファイルを直す (formatter と typos など)
```

- trivy (依存の脆弱性と設定ミス。HIGH 以上) は、変更と関係の無い指摘でも失敗するので、コミットや push では動かさず `lh run lint` で動く。初めての実行ではデータベースをダウンロードする
- ツールは `mise exec` ではなくコマンド名で呼び、[.config/mise/mise.toml](.config/mise/mise.toml) に lazy で宣言している。初めて hook から呼ばれたときに入る。プロジェクトの `mise.toml` でバージョンを決めていればそちらを使う。外したツール (`tools:disable`) は `not a valid shim` で失敗する
- mise を activate していない環境 (GUI の git クライアントなど) から hook が動いても見つかるよう、hook スクリプトが [lefthook/rc.sh](lefthook/rc.sh) を読み、mise の shim を PATH の最後に足す (`~/setup/dotfiles` 以外に置いたマシンでは、hook を動かす環境に `ORIGIN_DOTFILES_DIR` を設定する)。rc は `lh install` が hook スクリプトに書き込むので、それより前に install したリポジトリでは `lh install` をもう一度実行する (lefthook/*.yaml を変えても hook スクリプトは作り直されない)
- ruff と rumdl (Markdown) は、プロジェクトに設定が無ければ `~/.config/ruff/ruff.toml` と `~/.config/rumdl/rumdl.toml` を使う。typos・yamlfmt・taplo などはプロジェクトの設定だけを読む

## test

開発時の手順とつまずいた点は [docs/development.md](docs/development.md) にまとめている。

```sh
# lefthook/*.yaml (lh で各リポジトリに取り込む設定) を検査する
lefthook run test
# lefthook/*.yaml の linter が、悪い例で失敗し、良い例と lh run fix で直したものを通すことを Docker で確かめる
bash tests/test-lefthook-lint.sh

# Docker (Ubuntu, Arch) で mise bootstrap を試す。WSL は WSL_DISTRO_NAME で模擬する
bash tests/test-mise-bootstrap.sh
# 繰り返し試すときはツールのインストールを省いて GitHub API のレート制限を避ける
SKIP_TOOLS=1 bash tests/test-mise-bootstrap.sh
# ツールまで含めるときは GITHUB_TOKEN を明示して渡す (認証なしは 60 回/時で足りない。権限なしのトークンで十分)
GITHUB_TOKEN=... bash tests/test-mise-bootstrap.sh

# bin/ssh のテスト
bash tests/test-ssh-wrapper.sh
# bin/wsl-disk のテスト
bash tests/test-wsl-disk.sh
```
