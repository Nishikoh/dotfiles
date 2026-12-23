#!/usr/bin/env bash
# mise bootstrap で新しいマシンをセットアップできることを Docker (Ubuntu, Arch) で確かめる。
#
# 実行: bash tests/test-mise-bootstrap.sh [ubuntu] [arch]   （引数なしなら両方）
#
# 環境変数:
#   SKIP_TOOLS=1  [tools] のインストールと bootstrap タスクを省く。
#                 mise install は GitHub API を多く呼ぶので、繰り返し試すときはこれを使う。
#   GITHUB_TOKEN  明示したときだけコンテナに渡し、mise が GitHub API を呼ぶときに使う。
#                 コンテナ内では第三者のインストールスクリプトも動くので、`gh auth token` などを自動では使わない。
#                 認証なしの API は 1 時間に 60 回までで、ツールまで含めた実行では足りないことがある。
#                 権限を何も付けないトークン (fine-grained PAT など) で十分。
#   MISE_VERSION  コンテナに入れる mise のバージョン (例: v2026.9.1)。未設定なら最新。
#                 指定と違うバージョンが入ったら失敗する。
#   REBUILD=1     ベースイメージと mise を取り直す (docker build --pull --no-cache)。
#                 指定しないとイメージのキャッシュが使われ、mise は最初にビルドしたときのバージョンのままになる。
#   KEEP=1        終了後もスナップショットを残し、コンテナに入って手で調べるための docker run コマンドを表示する。
#
# 判定の考え方:
#   - git に登録済み (stage 済みを含む) のファイルを、作業ツリーの内容 (未コミットの変更を含む) で git リポジトリにスナップショットし、
#     コンテナ内で `mise bootstrap --from <snapshot>` する。新しいマシンで GitHub から clone する手順と同じ流れになる。
#   - 1 回目の後に dotfiles / repos / packages が宣言どおりになっていること、zsh が起動できることを確かめる。
#   - clone 済みのリポジトリで 2 回目の `mise bootstrap` をしても失敗しない（冪等である）ことを確かめる。
#   - 以前の手順でセットアップしたマシンの状態を再現し、README の clone 手順 (--dry-run を含む) が通ることを確かめる。
#   - README の「最小構成のマシン」の手順で、プリセットのツールだけが入ることを確かめる。
#   - Docker Hub のミラーを daemon.json に足す処理を、偽物の dockerd と systemctl で確かめる (コンテナに Docker は無い)。
set -euo pipefail

# git の hook などから呼ばれて GIT_DIR などが設定されていると、スナップショットの git init が
# 呼び出し元のリポジトリを再初期化してしまうので消しておく (tests/lefthook-dump.sh と同じ)
while IFS= read -r var; do unset "${var}"; done < <(git rev-parse --local-env-vars)

test_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_dir="$(cd "${test_dir}/.." && pwd)"

targets=("$@")
if [[ ${#targets[@]} -eq 0 ]]; then
	targets=(ubuntu arch)
fi

# 値をコマンドラインに載せないよう、docker には変数名だけを渡す
token_env=()
if [[ -n "${GITHUB_TOKEN:-}" ]]; then
	export GITHUB_TOKEN
	token_env=(-e GITHUB_TOKEN)
elif [[ "${SKIP_TOOLS:-}" != 1 ]]; then
	echo "warning: GITHUB_TOKEN が無いので、ツールのインストールで GitHub API のレート制限 (認証なしは 60 回/時) に当たることがある" >&2
fi

# 削除した以前のセットアップ (setup.sh / Argcfile.sh / bin_github.txt) をコードから参照していないこと (説明文の *.md は除く)
if git -C "${repo_dir}" grep --untracked -nE 'setup\.sh|Argcfile|bin_github' -- ':!tests/test-mise-bootstrap.sh' ':!*.md'; then
	echo "NG: 削除したファイルへの参照が残っています" >&2
	exit 1
fi

image_suffix="${MISE_VERSION:+-${MISE_VERSION}}"
build_args=()
if [[ -n "${MISE_VERSION:-}" ]]; then
	build_args+=(--build-arg "MISE_VERSION=${MISE_VERSION}")
fi
if [[ "${REBUILD:-}" == 1 ]]; then
	build_args+=(--pull --no-cache)
fi

work_dir="$(mktemp -d "${TMPDIR:-/tmp}/mise-bootstrap-test.XXXXXX")"
# /src の所有者がコンテナのユーザーと異なるため safe.directory を設定する。~/.gitconfig は dotfiles で配置するので環境変数で渡す
docker_git_env=(-e GIT_CONFIG_COUNT=1 -e GIT_CONFIG_KEY_0=safe.directory -e GIT_CONFIG_VALUE_0='*')

cleanup() {
	if [[ "${KEEP:-}" != 1 ]]; then
		rm -rf "${work_dir}"
		return
	fi
	echo
	echo "スナップショットを残しました: ${snapshot:-${work_dir}}"
	echo "コンテナに入って調べるには:"
	for target in "${targets[@]}"; do
		echo "  docker run --rm -it ${docker_git_env[*]@Q} -v '${snapshot:-${work_dir}/dotfiles}:/src:ro' 'dotfiles-bootstrap:${target}${image_suffix}' bash"
	done
	echo "  (コンテナ内で) mise bootstrap --from /src --from-dir ~/setup/dotfiles --yes --skip tools,task"
	echo "片付け: rm -rf '${work_dir}'"
}
trap cleanup EXIT

# グローバルの gitignore に左右されないよう、リポジトリの .gitignore だけを見てファイルを集める
snapshot="${work_dir}/dotfiles"
mkdir -p "${snapshot}"
# CI が checkout するのと同じく、git に登録済み (stage 済みを含む) のファイルだけを使う。
# 登録していないファイルは含めない (無視されている秘密情報などをコンテナに渡さないため)。新しいファイルは先に git add する。
# 作業ツリーで削除したファイル (stage していないもの) は --cached に残るので除く
(
	cd "${repo_dir}"
	git ls-files -z --cached |
		while IFS= read -r -d '' f; do
			if [[ -e "${f}" || -L "${f}" ]]; then printf '%s\0' "${f}"; fi
		done |
		tar --null -T - -cf -
) | tar -xf - -C "${snapshot}"
git -C "${snapshot}" init -q
# 集めたファイルはすべて登録済みのものなので、ignore に関係なくすべて入れる
git -C "${snapshot}" add --all --force
git -C "${snapshot}" -c user.name=test -c user.email=test@example.com commit -qm snapshot
chmod -R a+rX "${work_dir}"

skip_args=""
if [[ "${SKIP_TOOLS:-}" == 1 ]]; then
	skip_args="--skip tools,task"
fi

# コンテナ内の mise のバージョンを表示し、MISE_VERSION の指定どおりか確かめる
# shellcheck disable=SC2016 # コンテナ内で展開する
check_mise_version='
echo "::: mise $(mise --version)"
if [[ -n "${EXPECT_MISE_VERSION:-}" ]] && ! mise --version | grep -q "^${EXPECT_MISE_VERSION#v} "; then
	echo "NG: MISE_VERSION=${EXPECT_MISE_VERSION} を指定したが、入っているのは $(mise --version)"
	exit 1
fi
'

# shellcheck disable=SC2016 # コンテナ内で展開する
container_script='
set -euo pipefail
dotfiles=~/setup/dotfiles

echo "::: 1st run: mise bootstrap --from"
mise bootstrap --from /src --from-dir "$dotfiles" --yes $SKIP_ARGS

echo "::: check dotfiles"
for f in .gitconfig .vimrc .zshrc .config/git/ignore .config/helix .config/lazygit .config/mise .config/starship.toml .config/yazi \
	.config/herdr/config.toml .config/ccstatusline/settings.json .config/ccstatusline/mobile.json .config/ccstatusline/usage-level.sh .config/ruff/ruff.toml .config/rumdl/rumdl.toml .claude/settings.json .claude/hooks .claude/skills/dev-lsp; do
	test "$(readlink ~/"$f")" = "$dotfiles/$f" || { echo "NG: ~/$f -> $(readlink ~/"$f")"; exit 1; }
done

echo "::: check codex system config"
grep -qxF "writable_roots = [\"$HOME/.cache/\", \"$HOME/.local/state/mise/\", \"$HOME/.local/share/mise/\"]" /etc/codex/config.toml
grep -qxF "set = { UV_TOOL_DIR = \"$HOME/.cache/codex-uv-tools\" }" /etc/codex/config.toml
test "$(stat -c %U:%a /etc/codex/config.toml)" = root:644
# 書き込み許可先に挙げた mise の状態ディレクトリとデータディレクトリ (lazy のツールが入る) が、bootstrap の後に存在すること
test -d ~/.local/state/mise
test -d ~/.local/share/mise

cd "$dotfiles"
echo "::: check status"
mise dot status --missing
mise bootstrap repos status --missing
mise bootstrap packages status --missing
command -v zsh vim
# rust はプリセットで外しているので ~/.cargo/env が無いマシンがある。それでも zsh がエラーを出さずに起動すること
zsh -i -c true </dev/null >/tmp/zsh.log 2>&1 || { cat /tmp/zsh.log; exit 1; }
if grep -F ".cargo/env" /tmp/zsh.log; then
	echo "NG: zsh の起動で ~/.cargo/env のエラーが出た"
	exit 1
fi

echo "::: lazy のツール: 初回の実行で入るので、zsh の起動時や git・hook から呼ぶツールは lazy にしない"
# lazy = true のツール (.config/mise/*.toml のキー) を名前順に 1 行ずつ出す
lazy_tools() { sed -nE "s/^\"?([^\" =]+)\"? = \\{.*lazy = true.*/\\1/p" .config/mise/mise.toml .config/mise/config.toml | LC_ALL=C sort -u; }
test -n "$(lazy_tools)"
# (lefthook/*.yaml の linter・formatter と go・terraform は、そのファイルをコミットしたときにだけ hook から呼ぶので、例外として lazy にしている)
for tool in starship zoxide fzf aqua:worktrunk argc eza delta gh jq lefthook typos gitleaks rg yq hunk herdr fd bun uv claude codex npm:ccstatusline; do
	if lazy_tools | grep -qxF "$tool"; then
		echo "NG: $tool は zsh の起動時か、git・hook・ほかの設定から呼ぶので lazy にしない"
		exit 1
	fi
done
# lazy のツールはすべて shim が作られる (aqua: などは lazy_bins が無いと作られず、警告が出る)
mise reshim 2>&1 | tee /tmp/reshim.log
if grep -F "lazy" /tmp/reshim.log; then
	echo "NG: lazy のツールの shim が作られない (lazy_bins を書く)"
	exit 1
fi
for bin in gcloud duckdb xcp tldr htop github-comment ghalint ghatm pueue pueued tenv terraform tofu terraform-ls terraform-target \
	shellcheck shfmt hadolint actionlint zizmor pinact rumdl taplo yamlfmt ruff ty biome golangci-lint tflint trivy kube-score kubeconform kube-linter helm; do
	test -L ~/.local/share/mise/shims/"$bin" || test -x ~/.local/share/mise/shims/"$bin" || { echo "NG: lazy の $bin の shim が無い"; exit 1; }
done
# rust は lazy だが外しているので、shim も作られない (rustup の cargo を隠さない)
grep -qE "^rust = \\{.*lazy = true" .config/mise/mise.toml
test ! -e ~/.local/share/mise/shims/cargo
# zsh の起動では何も入らず、gcloud の shim しか無いときは fzf-gcloud のプラグインを読まない (プラグインの関数が無い)
ls ~/.local/share/mise/installs >/tmp/installs-before 2>/dev/null || true
zsh -i -c "whence -p gcloud; whence -w __gcloud_cmd_cache || true" </dev/null >/tmp/zsh.log 2>&1 || { cat /tmp/zsh.log; exit 1; }
grep -qxF "$HOME/.local/share/mise/shims/gcloud" /tmp/zsh.log
if grep -F "__gcloud_cmd_cache: function" /tmp/zsh.log; then
	echo "NG: gcloud の shim しか無いのに fzf-gcloud のプラグインを読んだ"
	exit 1
fi
ls ~/.local/share/mise/installs >/tmp/installs-after 2>/dev/null || true
diff /tmp/installs-before /tmp/installs-after || { echo "NG: zsh の起動でツールが入った"; exit 1; }

echo "::: 補完: claude はリポジトリの zsh/completions/_claude、mise などはツールが出す補完スクリプトを裏でキャッシュへ作り、次に開くシェルから効く"
# 裏で作り終わるまで待つ (最大 15 秒)
wait_file() { for _ in $(seq 150); do test -s "$1" && return 0; sleep 0.1; done; echo "NG: $1 ができない"; exit 1; }
# 新しいマシンと同じく、補完スクリプトもダンプも無いところから始める
# (裏で作っている途中の compinit が書いたダンプで、次のシェルに登録されないことがあった。Arch で起きる)
rm -rf ~/.cache/zsh/completions ~/.zcompdump
zsh -i -c true </dev/null >/dev/null 2>&1
wait_file ~/.cache/zsh/completions/_mise
zsh -i -c "print -r -- \"\$_comps[claude] \$_comps[mise]\" >|/tmp/comps" </dev/null >/dev/null 2>&1
test "$(cat /tmp/comps)" = "_claude _mise" || { echo "NG: 補完が登録されていない: $(cat /tmp/comps)"; exit 1; }
mise_bin="$(readlink -f "$(command -v mise)")"
head -2 ~/.cache/zsh/completions/_mise | grep -qxF "# source: ${mise_bin} $(stat -c %Y "$mise_bin")" ||
	{ echo "NG: _mise に作ったときの mise のパスと mtime が無い"; head -2 ~/.cache/zsh/completions/_mise; exit 1; }
# _mise は補完のたびに mise __complete_word__ を呼ぶ (usage CLI は要らない。usage はこのマシンに入れていない)
grep -qE "mise.? __complete_word__ --shell zsh" ~/.cache/zsh/completions/_mise || { echo "NG: _mise が mise __complete_word__ を呼ばない"; exit 1; }
mise __complete_word__ --shell zsh --line "mise us" | cut -f1 | grep -qx use || { echo "NG: mise __complete_word__ が候補を返さない"; exit 1; }
if [[ -n "$SKIP_ARGS" ]]; then
	# 補完スクリプトを作れないツールは、変わるか 1 日たつまで起動のたびには実行しない (hunk が入っていないときに偽物で確かめる)。
	# 実行した回数を数えるため、ここでは裏ではなく起動の中で作らせる (ZSH_COMP_GEN_FOREGROUND)
	failed=~/.cache/zsh/completions/failed.hunk
	rm -rf /tmp/fake-bin /tmp/fake-hunk.log "$failed"
	mkdir /tmp/fake-bin
	printf "#!/bin/sh\necho run >>/tmp/fake-hunk.log\n" >/tmp/fake-bin/hunk
	chmod +x /tmp/fake-bin/hunk
	# 起動して、偽物の hunk を実行した回数を確かめる
	fake_hunk_runs() {
		ZSH_COMP_GEN_FOREGROUND=1 PATH="/tmp/fake-bin:$PATH" zsh -i -c true </dev/null >/dev/null 2>&1
		test "$(wc -l </tmp/fake-hunk.log)" = "$1" || { echo "NG: $2 (hunk を実行した回数: $(wc -l </tmp/fake-hunk.log)、期待: $1)"; exit 1; }
	}
	fake_hunk_runs 1 "補完スクリプトを作れない hunk を実行しなかった"
	fake_hunk_runs 1 "補完スクリプトを作れない hunk を起動のたびに実行した"
	test ! -e ~/.cache/zsh/completions/_hunk || { echo "NG: 作れなかったのに _hunk がある"; exit 1; }
	# 1 日たったら (hunk は変わらなくても) 実行し直し、また記録する
	touch -d "@$(($(date +%s) - 2 * 86400))" "$failed"
	fake_hunk_runs 2 "作れなかった記録が 1 日たっても実行し直さなかった"
	fake_hunk_runs 2 "実行し直した後に記録しなかった"
	# 変わったら (自己更新など。mtime が古くなっても) 実行し直し、また記録する
	touch -d "@$(($(date +%s) - 3 * 86400))" /tmp/fake-bin/hunk
	fake_hunk_runs 3 "変わった hunk で実行し直さなかった"
	fake_hunk_runs 3 "変わった hunk で実行し直した後に記録しなかった"
	# 作り直した補完スクリプトの #compdef が変わったら、反映する (ダンプを作り直す)
	printf "#!/bin/sh\necho run >>/tmp/fake-hunk.log\necho \"#compdef hunk\"\n" >/tmp/fake-bin/hunk
	fake_hunk_runs 4 "補完スクリプトを出す hunk を実行しなかった"
	test ! -e "$failed" || { echo "NG: 作れたのに作れなかった記録が残っている"; exit 1; }
	printf "#!/bin/sh\necho run >>/tmp/fake-hunk.log\necho \"#compdef hunk hunk2\"\n" >/tmp/fake-bin/hunk
	touch -d "@$(($(date +%s) - 3 * 86400))" /tmp/fake-bin/hunk
	ZSH_COMP_GEN_FOREGROUND=1 PATH="/tmp/fake-bin:$PATH" zsh -i -c "print -r -- \"\$_comps[hunk2]\" >|/tmp/comps" </dev/null >/dev/null 2>&1
	test "$(cat /tmp/comps)" = _hunk || { echo "NG: 作り直した補完スクリプトの #compdef の変更が反映されない"; exit 1; }
	# 裏で作るので、止まったツールでもシェルの起動は待たない。止まったツールは 5 秒で打ち切られて残らず、作れなかったと記録する
	printf "#!/bin/sh\necho run >>/tmp/fake-hunk.log\nexec sleep 120\n" >/tmp/fake-bin/hunk
	started=$(date +%s)
	PATH="/tmp/fake-bin:$PATH" zsh -i -c true </dev/null >/dev/null 2>&1
	test $(($(date +%s) - started)) -lt 5 || { echo "NG: 止まった hunk がシェルの起動を待たせた"; exit 1; }
	for _ in $(seq 150); do
		grep -qxF "# source: /tmp/fake-bin/hunk $(stat -c %Y /tmp/fake-bin/hunk)" "$failed" 2>/dev/null && break
		sleep 0.1
	done
	grep -qxF "# source: /tmp/fake-bin/hunk $(stat -c %Y /tmp/fake-bin/hunk)" "$failed" || { echo "NG: 止まった hunk を打ち切って、作れなかったと記録しなかった"; exit 1; }
	test "$(wc -l </tmp/fake-hunk.log)" = 6 || { echo "NG: 止まる hunk を一度だけ実行しなかった (回数: $(wc -l </tmp/fake-hunk.log))"; exit 1; }
	sleep 1
	if for p in /proc/[0-9]*; do tr "\0" " " <"$p/cmdline" 2>/dev/null; echo; done | grep -qx "sleep 120 "; then
		echo "NG: 止まった hunk が打ち切られずに残っている"
		exit 1
	fi
	rm -rf /tmp/fake-bin /tmp/fake-hunk.log "$failed" ~/.cache/zsh/completions/_hunk
fi
# 入っていない lazy のツールは bootstrap status で missing と数えられるので、その実行だけ外して (今外しているものに足して) 調べる
status_without_lazy() {
	MISE_DISABLE_TOOLS="$({ mise settings get disable_tools | sed -e "s/[][\" ]//g" -e "s/,/\n/g"; lazy_tools; } | sed "/^\$/d" | paste -sd, -)" \
		mise bootstrap status --missing
}

if [[ -z "$SKIP_ARGS" ]]; then
	echo "::: check tools"
	status_without_lazy
	# lazy のツールは bootstrap では入らない
	installed_lazy="$(mise ls --installed --no-header | awk "{ print \$1 }" | LC_ALL=C sort -u | grep -xF -f <(lazy_tools) || true)"
	test -z "$installed_lazy" || { echo "NG: bootstrap で lazy のツールが入った: $installed_lazy"; exit 1; }
	# 初めて実行すると shim から入り、以後は入ったものが使われる (jnv は小さい)
	zsh -i -c "jnv --version" </dev/null
	mise ls --installed --no-header | grep -q "^jnv "
	zsh -i -c "whence -p jnv" </dev/null | grep -F "/installs/jnv/"
	# setup:completion が argc-completions の組み込みと lh の補完を作り、~/.zshrc (リポジトリへの symlink) は書き換えない
	test -f ~/setup/argc-completions/cache/init-shell/init-zsh.sh
	grep -qxF "    argv[0]=lefthook" ~/setup/argc-completions/completions/lh.sh
	test ! -e ~/.zshrc.argc-completions.bak
	# 組み込みを読み込むと、lh (zsh の関数) でも lefthook のサブコマンドが補完される
	(cd ~/setup/dotfiles && zsh -i -c "source ~/setup/argc-completions/cache/init-shell/init-zsh.sh && argc --argc-compgen zsh \"\" lh ins" </dev/null) | grep "^install" >/dev/null
	# 生成物で argc-completions が dirty になると、次回の repos フェーズが失敗する
	test -z "$(git -C ~/setup/argc-completions status --porcelain)" || { git -C ~/setup/argc-completions status --short; exit 1; }
	# .zshrc を読み込んだ対話シェルで、mise のツールが使えること (cargo はプリセットで外したツールなので無い)。
	# cpz・rmz・xcp・pueue・ghalint・github-comment・terraform・shellcheck は lazy なので、ここでは shim があることを確かめている
	zsh -i -c "command -v starship uv gh claude ccstatusline cpz rmz xcp pueue pueued ghalint github-comment terraform shellcheck gitleaks argc" </dev/null
	if zsh -i -c "command -v cargo" </dev/null; then
		echo "NG: 外した rust の cargo が PATH にある"
		exit 1
	fi
	# codex が System 設定を読み込むこと (features.multi_agent = false は既定値の true と異なる)
	zsh -i -c "codex features list" </dev/null | grep -E "^multi_agent +.* false$"
	# mise で入れたツールの補完は裏で作り、次に開くシェルから効く。ツールが変わらなければ作り直さない
	zsh -i -c true </dev/null >/dev/null 2>&1
	for f in _codex _herdr _hunk; do wait_file ~/.cache/zsh/completions/$f; done
	zsh -i -c "print -r -- \"\$_comps[codex] \$_comps[herdr] \$_comps[hunk]\" >|/tmp/comps" </dev/null >/dev/null 2>&1
	test "$(cat /tmp/comps)" = "_codex _herdr _hunk" || { echo "NG: 補完が登録されていない: $(cat /tmp/comps)"; exit 1; }
	# (作り直したかを起動の後すぐに見るため、ここでは起動の中で作らせる。作れなかった記録 failed.* も比べる)
	stat -c "%n %Y" ~/.cache/zsh/completions/* >/tmp/comp-mtime
	ZSH_COMP_GEN_FOREGROUND=1 zsh -i -c true </dev/null >/dev/null 2>&1
	stat -c "%n %Y" ~/.cache/zsh/completions/* | diff /tmp/comp-mtime - || { echo "NG: 2 回目の起動で補完を作り直した"; exit 1; }
	# claude の補完は help を読むので、help の形が変わってサブコマンド・オプション・選択肢を読めなくなったら失敗させる
	zsh -i -c "source \"\$ZSH_CONFIG_PATH/completions/_claude\"; { _claude_help; _claude_help mcp } >|/tmp/claude-comp" </dev/null >/dev/null 2>&1
	tab="$(printf "\t")"
	for re in "^c${tab}mcp${tab}" "^c${tab}add${tab}" "^o${tab}--model${tab}r${tab}model${tab}" "^o${tab}-p${tab}-${tab}-${tab}" \
		"^o${tab}--add-dir${tab}R${tab}directories${tab}" "^v${tab}--permission-mode${tab}(.* )?plan( |\$)"; do
		grep -qE "$re" /tmp/claude-comp || { echo "NG: claude の help から補完を作れない ($re)"; cat /tmp/claude-comp; exit 1; }
	done
fi

echo "::: 既定では disable_tools のプリセット (.config/mise/config.toml) を外し、tools:* タスクでマシンごとに変えられる"
# mise の表示 (["a", "b"]) を 1 行に 1 つにして名前順に並べる
to_lines() { sed -e "s/[][\" ]//g" -e "s/,/\n/g" | sed "/^\$/d" | LC_ALL=C sort; }
disabled() { mise settings get disable_tools | to_lines; }
preset="$(mise config get -f .config/mise/config.toml settings.disable_tools | to_lines)"
preset_line="$(echo $preset | sed "s/ /, /g")"
test -n "$preset"
# プリセットのツールはすべて設定にある (mise は disable_tools の知らない名前を何も言わずに無視する)
for tool in $preset; do
	grep -qE "^\"?${tool}\"? = " .config/mise/mise.toml .config/mise/config.toml || { echo "NG: プリセットの ${tool} が設定に無い"; exit 1; }
done
# duckdb はプリセットに無いツールとして使う
grep -q "^duckdb = " .config/mise/mise.toml
if grep -qxF duckdb <<<"$preset"; then
	echo "NG: duckdb がプリセットにある"
	exit 1
fi
test "$(disabled)" = "$preset"
test "$(cd / && disabled)" = "$preset"
mise run tools:status | grep -F "外しているツール: ${preset_line}"
if [[ -z "$SKIP_ARGS" ]]; then
	# プリセットで外したツールは 1 回目の bootstrap で入らない (いちばん大きい rust で確かめる。gcloud は lazy なので入らない)
	test ! -e ~/.local/share/mise/installs/rust
	test ! -e ~/.local/share/mise/installs/gcloud
fi
# 別の書き方の disable_tools も置き換える (settings.disable_tools と、コメント付きの [settings])
printf "# 先頭のメモ\nsettings.disable_tools = [\"duckdb\"]\n" >~/.config/mise/config.local.toml
mise run tools:enable --no-install duckdb
test -z "$(disabled)"
grep -qxF "# 先頭のメモ" ~/.config/mise/config.local.toml
printf "[settings] # このマシン\njobs = 2\ndisable_tools = [\"duckdb\"]\n" >~/.config/mise/config.local.toml
mise run tools:enable --no-install duckdb
test -z "$(disabled)"
test "$(mise settings get jobs)" = 2
# 扱えない書き方では、書き換えずに失敗する (キーを重複させてグローバルの設定を壊さない)
printf "settings = { disable_tools = [\"duckdb\"] }\n" >~/.config/mise/config.local.toml
if mise run tools:enable --no-install duckdb; then
	echo "NG: 扱えない書き方の config.local.toml を書き換えた"
	exit 1
fi
test "$(cat ~/.config/mise/config.local.toml)" = "settings = { disable_tools = [\"duckdb\"] }"
test "$(disabled)" = duckdb
# 外さないツールは外せない (README の「マシンごとにツールを外す」)
if mise run tools:disable fzf; then
	echo "NG: 外さないツールを外せた"
	exit 1
fi
# タスクは ~/.config/mise/config.local.toml のほかの内容を残す
printf "# このマシンのメモ\n" >~/.config/mise/config.local.toml
# 設定に無い名前は失敗する
if mise run tools:disable no-such-tool; then
	echo "NG: 設定に無いツールを外せてしまった"
	exit 1
fi
# 外すと、プリセットに足した全体が書かれる
mise run tools:disable duckdb
test "$(disabled)" = "$(printf "%s\n" $preset duckdb | LC_ALL=C sort)"
test "$(cd / && disabled)" = "$(printf "%s\n" $preset duckdb | LC_ALL=C sort)"
# 別のチェックアウトの中ではそのチェックアウトの設定 (プリセット) が優先されるので、tools:status がそれを示す。main では示さない
if mise run tools:status | grep -F "ただし"; then
	echo "NG: main のチェックアウトで食い違いを表示した"
	exit 1
fi
git clone -q /src ~/other-status
(cd ~/other-status && mise trust --quiet --all && mise run tools:status | grep -F "ただし $HOME/other-status の中では、そのチェックアウトの設定が優先され、外しているツール: ${preset_line}")
# 別のチェックアウトで mise run すると、そこでは外していない lazy の duckdb の shim が作り直される (shim はマシンで 1 つ)。
# 外したマシンでは実行しても入らずに失敗し (not a valid shim)、このマシンの設定で mise reshim すると消える
if [[ -e ~/.local/share/mise/shims/duckdb ]]; then
	if ~/.local/share/mise/shims/duckdb --version; then
		echo "NG: 外した duckdb を、別のチェックアウトが作った shim から実行できた"
		exit 1
	fi
	test -z "$(find ~/.local/share/mise/installs/duckdb -mindepth 1 -maxdepth 1 -type d 2>/dev/null)"
	mise reshim
fi
test ! -e ~/.local/share/mise/shims/duckdb
if [[ -z "$SKIP_ARGS" ]]; then
	# 外したツールは使われず、アンインストールされて PATH に残らない。missing とも扱わない
	# (mise ls は latest の解決に GitHub API を使うので、ツールまで含めるときだけ確かめる)
	mise ls --current --no-header | grep -q "^jq "
	if mise ls --current --no-header | grep "^duckdb "; then
		echo "NG: disable_tools で外した duckdb が残っている"
		exit 1
	fi
	if zsh -i -c "command -v duckdb" </dev/null; then
		echo "NG: 外した duckdb が PATH に残っている"
		exit 1
	fi
	# アンインストールでバージョンのディレクトリと shim が消える (latest などのエイリアスのリンクは残る)
	test -z "$(find ~/.local/share/mise/installs/duckdb -mindepth 1 -maxdepth 1 -type d 2>/dev/null)"
	test ! -e ~/.local/share/mise/shims/duckdb
	test ! -L ~/.local/share/mise/shims/duckdb
	status_without_lazy
	# 戻すとインストールされる
	mise run tools:enable duckdb
	zsh -i -c "command -v duckdb" </dev/null
else
	mise run tools:enable --no-install duckdb
fi
test "$(disabled)" = "$preset"
# プリセットと同じに戻ると、このマシンの disable_tools は消えてプリセットに従う (ほかの内容は残る)
if grep -q "disable_tools" ~/.config/mise/config.local.toml; then
	echo "NG: プリセットと同じに戻ったのに disable_tools が残っている"
	exit 1
fi
grep -qxF "# このマシンのメモ" ~/.config/mise/config.local.toml
mise run tools:status | grep -F "設定元: プリセット"
# プリセットのツールも戻せる (空のリストで置き換える)
mise run tools:enable --no-install $preset
test "$(mise settings get disable_tools)" = "[]"
test "$(cd / && mise settings get disable_tools)" = "[]"
grep -qxF "# このマシンのメモ" ~/.config/mise/config.local.toml
# 外すのをやめた rust は lazy になる: shim はできるが、mise install (bootstrap) では入らない
mise reshim
test -L ~/.local/share/mise/shims/cargo || test -x ~/.local/share/mise/shims/cargo
MISE_ENABLE_TOOLS=rust mise install --dry-run 2>&1 | tee /tmp/rust-dry.log
if grep -F "rust" /tmp/rust-dry.log | grep -F "would install"; then
	echo "NG: 外すのをやめた rust が mise install で入る (lazy になっていない)"
	exit 1
fi
test ! -e ~/.local/share/mise/installs/rust
# 2 回目の bootstrap でプリセットのツールを入れないよう、外した状態に戻す (タスクがツールを自動でインストールしないことも確かめる)。
# [settings] しか残らなければファイルごと消える
sed -i "/^# このマシンのメモ\$/d" ~/.config/mise/config.local.toml
mise run tools:disable $preset
test ! -e ~/.local/share/mise/installs/rust
test ! -e ~/.local/share/mise/shims/cargo
test ! -e ~/.config/mise/config.local.toml
test "$(disabled)" = "$preset"
# config.local.toml は git に無視される
test -z "$(git status --porcelain -- .config/mise)" || { git status --short; exit 1; }

echo "::: 外しているのに入っているツール (既存のマシンでプリセットに足したものなど) を、tools:status と bootstrap の最後に示す"
# http:terraform-target はバージョンを固定した URL から入るので GitHub API を使わない。このマシンで外してから、外したまま入れる
mise run tools:disable http:terraform-target
grep -qxF "http:terraform-target" <(disabled)
if bash bootstrap/tools.sh status | grep -F "入っているが使われないツール"; then
	echo "NG: 使われないツールが入っていないのに表示した"
	exit 1
fi
MISE_DISABLE_TOOLS= mise install http:terraform-target
test -x ~/.local/share/mise/shims/terraform-target
mise run tools:status | grep -F "入っているが使われないツール: http:terraform-target"
mise run tools:status | grep -F "消す: mise uninstall --all http:terraform-target / 使う: mise run tools:enable http:terraform-target"
bash bootstrap/tools.sh summary | grep -F "入っているが使われないツール: http:terraform-target"

echo "::: 最小構成のマシン: enable_tools に書いたツールだけを使い、tools:* では変えられない"
printf "[settings]\nenable_tools = [\"argc\", \"fzf\"]\n" >~/.config/mise/config.local.toml
test "$(mise settings get enable_tools | to_lines | paste -sd" " -)" = "argc fzf"
mise run tools:status | grep -F "許可リスト: argc, fzf"
bash bootstrap/tools.sh summary | grep -F "許可リスト: argc, fzf"
if mise run tools:disable duckdb; then
	echo "NG: 許可リストのマシンでツールを外せた"
	exit 1
fi
if mise run tools:enable --no-install duckdb 2>&1 | tee /tmp/enable.log; then
	echo "NG: 許可リストのマシンでツールを戻せた"
	exit 1
fi
# ツールの足し方を示す
grep -F "ツールを変えるときは プリセット (.config/mise/presets/) を編集するか足す" /tmp/enable.log
grep -qxF "enable_tools = [\"argc\", \"fzf\"]" ~/.config/mise/config.local.toml
# 許可リストに無いツールも、入っていれば使われないツールとして示す
mise run tools:status | grep -E "^入っているが使われないツール: .*http:terraform-target"
if [[ -z "$SKIP_ARGS" ]]; then
	# 許可リストに無いツールは、入っていても使われない (mise ls に出ない)。許可したものは使える
	mise ls --current --no-header | grep -q "^argc "
	if mise ls --current --no-header | grep -q "^jq "; then
		echo "NG: 許可リストに無い jq が使われている"
		exit 1
	fi
	zsh -i -c "command -v argc" </dev/null
fi
# 許可リストをやめ、terraform-target を外した状態に戻す
printf "[settings]\ndisable_tools = [%s]\n" "$(printf "\"%s\"\n" $preset http:terraform-target | paste -sd, -)" >~/.config/mise/config.local.toml
grep -qxF "http:terraform-target" <(disabled)
# 示したコマンドで消すと、shim も消えて表示されなくなる
mise uninstall --all http:terraform-target
test ! -e ~/.local/share/mise/shims/terraform-target
if mise run tools:status | grep -F "入っているが使われないツール"; then
	echo "NG: 消したツールを使われないツールとして表示した"
	exit 1
fi
# 戻すとプリセットに従い (このマシンの設定は消える)、lazy の shim ができる
mise run tools:enable --no-install http:terraform-target
test ! -e ~/.config/mise/config.local.toml
test "$(disabled)" = "$preset"
mise reshim
test -x ~/.local/share/mise/shims/terraform-target || test -L ~/.local/share/mise/shims/terraform-target

echo "::: 最小構成のマシン: プリセットを symlink で選び、off でやめる"
# プリセットのファイルは mise が自動で読まない (選んだときだけ conf.d から symlink を張る)
if mise settings get enable_tools >/dev/null 2>&1; then
	echo "NG: プリセットのファイルが自動で読まれている"
	exit 1
fi
# すべてのプリセットの名前は設定にある (mise は enable_tools の知らない名前を何も言わずに無視する)
for f in .config/mise/presets/*.toml; do
	for tool in $(mise config get -f "$f" settings.enable_tools | to_lines); do
		grep -qE "^\"?${tool}\"? = " .config/mise/mise.toml .config/mise/config.toml || { echo "NG: ${f} の ${tool} が設定に無い"; exit 1; }
	done
done
mise run tools:preset | grep -F "minimal"
if mise run tools:preset nope; then
	echo "NG: 無いプリセットを選べた"
	exit 1
fi
mise run tools:preset minimal
test "$(readlink ~/.config/mise/conf.d/preset.toml)" = "../presets/minimal.toml"
minimal="$(mise config get -f .config/mise/presets/minimal.toml settings.enable_tools | to_lines)"
test "$(mise settings get enable_tools | to_lines)" = "$minimal"
test "$(cd / && mise settings get enable_tools | to_lines)" = "$minimal"
mise run tools:status | grep -F "設定元: プリセット minimal"
bash bootstrap/tools.sh summary | grep -F "設定元: プリセット minimal"
# リンクは git に無視される
test -z "$(git status --porcelain -- .config/mise)" || { git status --short; exit 1; }
# プリセットの変更はリンク先を読むので、選び直さなくても反映される (rg を足して模擬し、元に戻す)
cp .config/mise/presets/minimal.toml /tmp/minimal.toml
sed -i "s/\"argc\",/\"argc\", \"rg\",/" .config/mise/presets/minimal.toml
mise settings get enable_tools | to_lines | grep -qxF rg
cp /tmp/minimal.toml .config/mise/presets/minimal.toml
# config.local.toml の enable_tools はプリセットより優先されるので、残っていると選べない
printf "[settings]\nenable_tools = [\"argc\"]\n" >~/.config/mise/config.local.toml
mise run tools:status | grep -F "設定元: このマシン"
if mise run tools:preset minimal; then
	echo "NG: config.local.toml の enable_tools があるのにプリセットを選べた"
	exit 1
fi
rm ~/.config/mise/config.local.toml
# プリセットのファイルが無くなるとリンクが切れ、mise は何も言わずに許可リストなしに戻る。bootstrap はツールを入れる前に止める
mv .config/mise/presets/minimal.toml /tmp/minimal.toml
if mise settings get enable_tools >/dev/null 2>&1; then
	echo "NG: リンクが切れても許可リストが効いている (想定と違う)"
	exit 1
fi
mise run tools:status | grep -F "リンク切れ"
# 止まらなかったときに入るのが argc だけになるよう、この実行の許可リストを絞っておく
if MISE_ENABLE_TOOLS=argc mise bootstrap --yes --only tools 2>&1 | tee /tmp/check.log; then
	echo "NG: リンクが切れているのに bootstrap が止まらなかった"
	exit 1
fi
grep -F "リンク切れ" /tmp/check.log
mv /tmp/minimal.toml .config/mise/presets/minimal.toml
bash bootstrap/tools.sh check
# off はリンクを消す。環境変数などで許可リストがまだ効いていれば失敗する
if MISE_ENABLE_TOOLS=argc mise run tools:preset off; then
	echo "NG: 許可リストが効いたままなのに off が成功した"
	exit 1
fi
mise run tools:preset off
test ! -L ~/.config/mise/conf.d/preset.toml
if mise settings get enable_tools >/dev/null 2>&1; then
	echo "NG: off の後も許可リストが効いている"
	exit 1
fi
test "$(disabled)" = "$preset"
# 設定に無い名前のプリセットは、選ぶ前に拒否する
printf "[settings]\nenable_tools = [\"no-such-tool\"]\n" >"$dotfiles/.config/mise/presets/broken.toml"
if mise run tools:preset broken; then
	echo "NG: 設定に無いツールのプリセットを選べた"
	exit 1
fi
rm "$dotfiles/.config/mise/presets/broken.toml"
test ! -L ~/.config/mise/conf.d/preset.toml

echo "::: mise run dot:add で新しい設定をリポジトリに取り込める"
mkdir -p ~/.config/example && echo "enabled = true" >~/.config/example/example.conf
mise run dot:add ~/.config/example
test "$(readlink ~/.config/example)" = "$dotfiles/.config/example"
test -f "$dotfiles/.config/example/example.conf"
grep -xF "\"~/.config/example\" = { source = \".config/example\", mode = \"symlink\" }" mise.toml

echo "::: 別のチェックアウト (worktree など) で dot:add すると、そのチェックアウトに取り込まれ、main には触らない"
git clone -q /src ~/other
(
	cd ~/other
	mise trust --quiet --all
	mkdir -p ~/.config/example2 && echo "enabled = true" >~/.config/example2/example.conf
	mise run dot:add ~/.config/example2
	test "$(readlink ~/.config/example2)" = "$HOME/other/.config/example2"
	test -f ~/other/.config/example2/example.conf
	grep -xF "\"~/.config/example2\" = { source = \".config/example2\", mode = \"symlink\" }" mise.toml
)
test ! -e "$dotfiles/.config/example2"
if grep -F example2 "$dotfiles/mise.toml"; then
	echo "NG: 別のチェックアウトの dot:add が main の mise.toml に書いた"
	exit 1
fi

echo "::: 2nd run: mise bootstrap (idempotent)"
# 以前リンクしていた ~/.claude/statusline-command.sh (リポジトリから消した) が既存のマシンに残っていたら消す
ln -s "$dotfiles/.claude/statusline-command.sh" ~/.claude/statusline-command.sh
mise bootstrap --yes $SKIP_ARGS 2>&1 | tee /tmp/2nd-run.log
if [ -L ~/.claude/statusline-command.sh ]; then
	echo "NG: 切れた ~/.claude/statusline-command.sh のリンクが残っている"
	exit 1
fi
# final hook が外しているツールを表示する
grep -F "外しているツール: ${preset_line}" /tmp/2nd-run.log
echo "::: OK"
'

# WSL を WSL_DISTRO_NAME で模擬する。tools は各 OS の通常の実行で確かめているので省く
# shellcheck disable=SC2016 # コンテナ内で展開する
wsl_script='
set -euo pipefail
dotfiles=~/setup/dotfiles
export WSL_DISTRO_NAME=Ubuntu

echo "::: WSL: -E wsl なしの --from は、WSL 以外の設定をリンクしたことを検出して失敗する"
if mise bootstrap --from /src --from-dir "$dotfiles" --yes --skip tools,task 2>&1 | tee /tmp/out; then
	echo "NG: 失敗するはずが成功した"
	exit 1
fi
grep -F "mise -E wsl bootstrap" /tmp/out

echo "::: WSL: mise -E wsl bootstrap --from は WSL 用の設定をリンクする"
mise -E wsl bootstrap --from /src --from-dir "$dotfiles" --yes --skip tools,task
test "$(readlink ~/.config/herdr/config.toml)" = "$dotfiles/.config/herdr/config.wsl.toml"

echo "::: WSL: グローバルの miserc (~/.config/mise/miserc.toml) が wsl 環境を選ぶので、-E なしでも WSL 用のまま"
cd "$dotfiles"
mise bootstrap --yes --skip tools,task
test "$(readlink ~/.config/herdr/config.toml)" = "$dotfiles/.config/herdr/config.wsl.toml"
echo "::: OK"
'

# README の「最小構成のマシン」の手順: ツールを入れずに bootstrap し、プリセットを選んでから入れる
# shellcheck disable=SC2016 # コンテナ内で展開する
minimal_script='
set -euo pipefail
dotfiles=~/setup/dotfiles
to_lines() { sed -e "s/[][\" ]//g" -e "s/,/\n/g" | sed "/^\$/d" | LC_ALL=C sort -u; }

echo "::: 最小構成のマシン: ツールを入れずに bootstrap し、プリセットを選ぶ"
mise bootstrap --from /src --from-dir "$dotfiles" --yes --skip tools,task
cd "$dotfiles"
mise run tools:preset minimal
minimal="$(mise config get -f .config/mise/presets/minimal.toml settings.enable_tools | to_lines)"
# プリセットのうち lazy のツール (dust など) は bootstrap では入れず、初めて実行したときに入る
lazy="$(sed -nE "s/^\"?([^\" =]+)\"? = \\{.*lazy = true.*/\\1/p" .config/mise/mise.toml .config/mise/config.toml | LC_ALL=C sort -u)"
eager="$(LC_ALL=C comm -23 <(echo "$minimal") <(echo "$lazy"))"
test -n "$(LC_ALL=C comm -12 <(echo "$minimal") <(echo "$lazy"))"

echo "::: 最小構成のマシン: 選んだツールだけを入れる"
if [[ -n "$SKIP_ARGS" ]]; then
	# ツールは入れずに、入れる対象がプリセットのツール (lazy を除く) だけであることを確かめる
	mise bootstrap --dry-run --only tools 2>&1 | tee /tmp/dry.log
	test "$(grep -c "would install" /tmp/dry.log)" = "$(wc -l <<<"$eager")"
	mise bootstrap --yes $SKIP_ARGS 2>&1 | tee /tmp/run.log
else
	mise bootstrap --yes 2>&1 | tee /tmp/run.log
	test "$(mise ls --current --no-header | awk "{ print \$1 }" | LC_ALL=C sort -u)" = "$minimal"
	# リポジトリの設定が使うツール (Claude の hook と statusLine、git の pager と認証) がある
	zsh -i -c "command -v jq ccstatusline delta gh" </dev/null
fi
grep -F "設定元: プリセット minimal" /tmp/run.log
zsh -i -c true </dev/null >/tmp/zsh.log 2>&1 || { cat /tmp/zsh.log; exit 1; }
echo "::: OK"
'

# 以前の手順 (Argcfile.sh) でセットアップしたマシンを再現し、README の clone 手順で bootstrap する
# shellcheck disable=SC2016 # コンテナ内で展開する
existing_script='
set -euo pipefail
dotfiles=~/setup/dotfiles

echo "::: README の手順: clone して trust し、--dry-run する"
git clone -q /src "$dotfiles"
cd "$dotfiles"
mise trust --quiet --all
mise bootstrap --dry-run

# argc-completions の v1 の clone (git clone --depth 1 で main だけを fetch する)。上流の main は v2 に置き換わったので、
# v1 の main と同じ履歴の legacy-v1 を main として clone する
clone_argc_v1() {
	local dir="$1/setup/argc-completions"
	git clone -q --depth 1 -b legacy-v1 --single-branch https://github.com/sigoden/argc-completions.git "$dir"
	git -C "$dir" branch -m legacy-v1 main
	git -C "$dir" config remote.origin.fetch +refs/heads/main:refs/remotes/origin/main
	git -C "$dir" config branch.main.merge refs/heads/main
	git -C "$dir" update-ref -d refs/remotes/origin/legacy-v1
}

echo "::: 既存マシン: 以前の手順の状態を用意する"
# 補完の生成物と、v1 の scripts/download-tools.sh が bin に入れた yq が残った argc-completions
clone_argc_v1 ~
touch ~/setup/argc-completions/completions/lh.sh
mkdir -p ~/setup/argc-completions/bin
echo "v1 の yq" >~/setup/argc-completions/bin/yq
# ~/.config/git がリポジトリへのディレクトリリンクで、他のツール (omarchy など) の config がリポジトリ側に書かれている
mkdir -p ~/.config
ln -s "$dotfiles/.config/git" ~/.config/git
echo "[user]" >"$dotfiles/.config/git/config"
# ~/.config/mise が実ディレクトリで、中のファイルだけがリポジトリへのリンク (今はディレクトリごとリンクする)
mkdir -p ~/.config/mise
ln -s "$dotfiles/.config/mise/config.toml" ~/.config/mise/config.toml
ln -s "$dotfiles/.config/mise/mise.toml" ~/.config/mise/mise.toml

check_git_dir() {
	# リポジトリの ignore は普通のファイルのまま変わっていない
	test -f "$dotfiles/.config/git/ignore" && ! test -L "$dotfiles/.config/git/ignore"
	git -C "$dotfiles" diff --quiet -- .config/git/ignore
	# ~/.config/git は実ディレクトリになり、ignore だけがリポジトリへのリンク、config は移っている
	test -d ~/.config/git && ! test -L ~/.config/git
	test "$(readlink ~/.config/git/ignore)" = "$dotfiles/.config/git/ignore"
	test "$(cat ~/.config/git/config)" = "[user]"
	test -z "$(git -C "$dotfiles" status --porcelain)" || { git -C "$dotfiles" status --short; exit 1; }
	# ~/.config/mise はディレクトリごとのリンクになっている
	test "$(readlink ~/.config/mise)" = "$dotfiles/.config/mise"
}

echo "::: 既存マシン: bootstrap できる"
mise bootstrap --yes --skip tools,task
check_git_dir
# argc-completions の v1 の clone は v2 の main に切り替わり、v1 が bin に入れた yq は消える
test "$(git -C ~/setup/argc-completions rev-parse --abbrev-ref HEAD)" = main
test -f ~/setup/argc-completions/install.sh
test ! -e ~/setup/argc-completions/bin/yq
test -z "$(git -C ~/setup/argc-completions status --porcelain)"
mise bootstrap repos status --missing
mise dot status --missing

echo "::: 既存マシン: legacy-v1 に固定していた argc-completions も v2 に切り替わり、手元に変更があれば切り替えずに止まる"
fake_home=/tmp/fake-home-argc
clone_argc_v1 "$fake_home"
repo="$fake_home/setup/argc-completions"
# git fetch が裏で始める maintenance (repack) が終わる前に最後の rm -rf をすると、消している途中でファイルが増えて
# 「Directory not empty」で失敗することがあるので、裏ではなく fetch の中で終わらせる
git -C "$repo" config maintenance.autoDetach false
git -C "$repo" remote set-branches --add origin legacy-v1
git -C "$repo" fetch -q origin legacy-v1
git -C "$repo" checkout -q -b legacy-v1 --track origin/legacy-v1
echo "local" >"$repo/local.txt"
if HOME="$fake_home" sh bootstrap/migrate-argc-completions.sh; then
	echo "NG: 変更がある argc-completions を切り替えた"
	exit 1
fi
test -f "$repo/local.txt"
test "$(git -C "$repo" rev-parse --abbrev-ref HEAD)" = legacy-v1
rm "$repo/local.txt"
HOME="$fake_home" sh bootstrap/migrate-argc-completions.sh
test "$(git -C "$repo" rev-parse --abbrev-ref HEAD)" = main
test -f "$repo/install.sh"
# (set -e は ! を付けたコマンドでは止まらないので、test で確かめる)
test -z "$(git -C "$repo" branch --list legacy-v1)"
test -z "$(git -C "$repo" config --get-all remote.origin.fetch | grep -F legacy-v1 || true)"
# 2 回目は何もしない
test -z "$(HOME="$fake_home" sh bootstrap/migrate-argc-completions.sh 2>&1)"
rm -rf "$fake_home"

echo "::: 既存マシン: --force-dotfiles でもリポジトリのファイルを壊さない"
mise bootstrap --yes --skip tools,task --force-dotfiles
check_git_dir

echo "::: 既存マシン: リポジトリへのリンク以外があるディレクトリは、ディレクトリのリンクに替えない"
fake_home=/tmp/fake-home
for extra in file foreign-link subdir; do
	rm -rf "$fake_home"
	mkdir -p "$fake_home/.config/mise"
	ln -s "$dotfiles/.config/mise/config.toml" "$fake_home/.config/mise/config.toml"
	case "$extra" in
	file) echo "local = true" >"$fake_home/.config/mise/config.local.toml" ;;
	foreign-link) ln -s /etc/hostname "$fake_home/.config/mise/mise.toml" ;;
	subdir) mkdir "$fake_home/.config/mise/conf.d" ;;
	esac
	HOME="$fake_home" bash "$dotfiles/bootstrap/migrate-dir-links.sh" "$dotfiles"
	{ test -d "$fake_home/.config/mise" && ! test -L "$fake_home/.config/mise"; } || { echo "NG ($extra): ~/.config/mise を消した"; exit 1; }
	test "$(readlink "$fake_home/.config/mise/config.toml")" = "$dotfiles/.config/mise/config.toml" || { echo "NG ($extra): リンクを消した"; exit 1; }
done
# リンク切れ (リポジトリから消えたファイルへのリンク) があっても止まらずに替える
rm -rf "$fake_home"
mkdir -p "$fake_home/.config/mise"
ln -s "$dotfiles/.config/mise/config.toml" "$fake_home/.config/mise/config.toml"
ln -s "$dotfiles/.config/mise/removed.toml" "$fake_home/.config/mise/removed.toml"
HOME="$fake_home" bash "$dotfiles/bootstrap/migrate-dir-links.sh" "$dotfiles"
test ! -e "$fake_home/.config/mise" && ! test -L "$fake_home/.config/mise"
test -z "$(git -C "$dotfiles" status --porcelain)" || { git -C "$dotfiles" status --short; exit 1; }
echo "::: OK"
'

# Docker Hub のミラー (bootstrap/docker-registry-mirror.sh)。コンテナに Docker は無いので、偽物の dockerd と systemctl を置く
# shellcheck disable=SC2016 # コンテナ内で展開する
docker_mirror_script='
set -euo pipefail
dotfiles=~/setup/dotfiles
config=/etc/docker/daemon.json
url=https://mirror.gcr.io
ng() { echo "NG: $1"; exit 1; }

echo "::: Docker のミラー: dockerd が無ければ何もしない"
mise bootstrap --from /src --from-dir "$dotfiles" --yes --skip tools,task
test ! -e /etc/docker || ng "dockerd が無いのに /etc/docker を作った"
cd "$dotfiles"
mirror_sh() { bash bootstrap/docker-registry-mirror.sh; }

# --validate は JSON のオブジェクトなら通す (/tmp/invalid があれば失敗する)。systemctl は引数を記録する
# (記録は /tmp に置かない。sticky なディレクトリにあるほかのユーザーのファイルには、sudo でも書けない (fs.protected_regular))
sudo install -d -m 777 /opt/stub
sudo tee /usr/local/bin/dockerd >/dev/null <<"STUB"
#!/bin/sh
[ "$1 $2" = "--validate --config-file" ] || { echo "unexpected: $*" >&2; exit 2; }
[ ! -e /tmp/invalid ] || { echo "fake validate error" >&2; exit 1; }
jq -e "type == \"object\"" "$3" >/dev/null
STUB
sudo tee /usr/local/bin/systemctl >/dev/null <<"STUB"
#!/bin/sh
echo "$*" >>/opt/stub/systemctl.log
case "$1" in
cat) cat /tmp/unit ;;
is-active) [ -e /tmp/active ] ;;
reload) [ ! -e /tmp/reload-fails ] ;;
esac
STUB
sudo chmod 755 /usr/local/bin/dockerd /usr/local/bin/systemctl
install -m 666 /dev/null /opt/stub/systemctl.log
echo "ExecStart=/usr/bin/dockerd -H fd://" >/tmp/unit
reloads() { grep -cxF "reload docker.service" /opt/stub/systemctl.log || true; }

echo "::: Docker のミラー: daemon.json が無ければ作り、動いていない Docker は reload しない"
mise bootstrap --yes --skip tools,task
test "$(jq -c . "$config")" = "{\"registry-mirrors\":[\"$url\"]}" || ng "daemon.json の中身が違う: $(cat "$config")"
test "$(stat -c %U:%a "$config")" = root:644
test "$(reloads)" = 0 || ng "動いていない Docker を reload した"

echo "::: Docker のミラー: 2 回目は何もせず、sudo も使わない"
touch /tmp/active
before="$(stat -c "%i %y" "$config")"
mise bootstrap --yes --skip tools,task
mkdir /tmp/no-sudo
printf "#!/bin/sh\necho sudo >>/tmp/sudo.log\nexit 1\n" >/tmp/no-sudo/sudo
chmod +x /tmp/no-sudo/sudo
test -z "$(PATH="/tmp/no-sudo:$PATH" mirror_sh 2>&1)" || ng "足してあるのに何か表示した"
test ! -e /tmp/sudo.log || ng "足してあるのに sudo を使った"
test "$(stat -c "%i %y" "$config")" = "$before" || ng "足してあるのに書き換えた"
test ! -e "$config.bak" || ng "足してあるのにバックアップを作った"
test "$(reloads)" = 0 || ng "足してあるのに reload した"
# 末尾に / があるものも同じとみなす
echo "{\"registry-mirrors\": [\"$url/\"]}" | sudo tee "$config" >/dev/null
test -z "$(mirror_sh 2>&1)" || ng "末尾に / があるミラーを別のものとみなした"

echo "::: Docker のミラー: ほかの設定・ミラー・権限を残して足し、動いている Docker を reload する"
echo "{\"dns\": [\"172.17.0.1\"], \"registry-mirrors\": [\"https://example.test\"], \"bip\": \"172.17.0.1/16\"}" | sudo tee "$config" >/dev/null
sudo chmod 664 "$config"
cp "$config" /tmp/original.json
mise bootstrap --yes --skip tools,task
test "$(jq -c . "$config")" = "{\"dns\":[\"172.17.0.1\"],\"registry-mirrors\":[\"https://example.test\",\"$url\"],\"bip\":\"172.17.0.1/16\"}" || ng "ほかの設定が変わった: $(cat "$config")"
test "$(stat -c %U:%a "$config")" = root:664 || ng "権限が変わった"
cmp /tmp/original.json "$config.bak"
test "$(reloads)" = 1 || ng "reload した回数が違う: $(reloads)"
# もう一度変えるときも、前のバックアップを消さない
echo "{\"debug\": true}" | sudo tee "$config" >/dev/null
mirror_sh
test "$(jq -c . "$config.bak")" = "{\"debug\":true}"
cmp /tmp/original.json "$config.bak.~1~"

echo "::: Docker のミラー: 足せないときは、ファイルを変えずに失敗する"
# 中身が $1 の daemon.json で失敗し、ファイルもバックアップも変わらず、reload もしない
expect_stop() {
	echo "$1" | sudo tee "$config" >/dev/null
	local n
	n="$(reloads)"
	ls -l --time-style=full-iso /etc/docker >/tmp/ls-before
	if mirror_sh 2>/tmp/err; then ng "失敗するはずが成功した: $1"; fi
	grep -F "ファイルは変えていない" /tmp/err
	test "$(cat "$config")" = "$1" || ng "失敗したのに書き換えた: $1"
	ls -l --time-style=full-iso /etc/docker | diff /tmp/ls-before - || ng "失敗したのに /etc/docker が変わった: $1"
	test "$(reloads)" = "$n" || ng "失敗したのに reload した: $1"
}
expect_stop "{ broken"
expect_stop "[]"
expect_stop "{\"registry-mirrors\": \"https://example.test\"}"
touch /tmp/invalid
expect_stop "{\"debug\": true}"
grep -F "fake validate error" /tmp/err
rm /tmp/invalid
# bootstrap も失敗として終わるが、外しているツールの表示は済んでいる
echo "{ broken" | sudo tee "$config" >/dev/null
if mise bootstrap --yes --skip tools,task 2>&1 | tee /tmp/broken.log; then ng "壊れた daemon.json で bootstrap が成功した"; fi
grep -F "外しているツール: " /tmp/broken.log

echo "::: Docker のミラー: 空白だけの daemon.json にも足す"
echo | sudo tee "$config" >/dev/null
mirror_sh
test "$(jq -c . "$config")" = "{\"registry-mirrors\":[\"$url\"]}" || ng "空白だけの daemon.json に足していない"

echo "::: Docker のミラー: root しか読めない daemon.json も、中身と権限を残して足す"
for modes in "700 644" "755 600"; do
	read -r dir_mode file_mode <<<"$modes"
	sudo rm -rf /etc/docker
	sudo install -d -m "$dir_mode" /etc/docker
	echo "{\"bip\": \"172.17.0.1/16\"}" | sudo tee "$config" >/dev/null
	sudo chmod "$file_mode" "$config"
	# sudo が失敗したら、無いものとして上書きせずに止まる
	if PATH="/tmp/no-sudo:$PATH" mirror_sh 2>/tmp/err; then ng "読めないのに成功した ($modes)"; fi
	grep -F "ファイルは変えていない" /tmp/err
	mirror_sh
	test "$(sudo jq -c . "$config")" = "{\"bip\":\"172.17.0.1/16\",\"registry-mirrors\":[\"$url\"]}" || ng "中身が違う ($modes): $(sudo cat "$config")"
	test "$(sudo jq -c . "$config.bak")" = "{\"bip\":\"172.17.0.1/16\"}" || ng "バックアップが違う ($modes)"
	test "$(sudo stat -c %U:%a "$config")" = "root:$file_mode" || ng "権限が変わった ($modes)"
	test -z "$(mirror_sh 2>&1)" || ng "足してあるのに何かした ($modes)"
done
sudo rm -rf /etc/docker
sudo install -d -m 755 /etc/docker

echo "::: Docker のミラー: reload に失敗したら、手で反映する方法を示して失敗する"
touch /tmp/reload-fails
if mirror_sh 2>/tmp/err; then ng "reload に失敗したのに成功した"; fi
grep -F "sudo systemctl reload docker" /tmp/err
rm /tmp/reload-fails

echo "::: Docker のミラー: dockerd の引数に --registry-mirror があれば足さない"
echo "ExecStart=/usr/bin/dockerd --registry-mirror=https://example.test" >/tmp/unit
echo "{\"debug\": true}" | sudo tee "$config" >/dev/null
mirror_sh | grep -F "足さない"
test "$(cat "$config")" = "{\"debug\": true}" || ng "引数と重なる設定を足した"
# unit の外のファイルで渡す引数も見る
for env_file in /etc/default/docker /opt/stub/docker.env; do
	printf "EnvironmentFile=-/opt/stub/docker.env\nExecStart=/usr/bin/dockerd \$DOCKER_OPTS\n" >/tmp/unit
	sudo mkdir -p /etc/default
	echo "DOCKER_OPTS=\"--registry-mirror=https://example.test\"" | sudo tee "$env_file" >/dev/null
	mirror_sh | grep -F "足さない"
	test "$(cat "$config")" = "{\"debug\": true}" || ng "$env_file の引数と重なる設定を足した"
	sudo rm "$env_file"
done
# コメントの中のものは引数ではないので足す
echo "# DOCKER_OPTS=\"--registry-mirror=https://example.test\"" | sudo tee /etc/default/docker >/dev/null
mirror_sh
jq -e ".[\"registry-mirrors\"] == [\"$url\"]" "$config" >/dev/null || ng "コメントを引数とみなした"

test -z "$(git status --porcelain)" || { git status --short; exit 1; }
echo "::: OK"
'

for target in "${targets[@]}"; do
	echo "===== ${target} ====="
	image="dotfiles-bootstrap:${target}${image_suffix}"
	docker build -q "${build_args[@]}" --build-arg BASE="${target}" -t "${image}" "${repo_dir}" >/dev/null
	docker run --rm \
		"${token_env[@]}" \
		-e SKIP_ARGS="${skip_args}" \
		-e EXPECT_MISE_VERSION="${MISE_VERSION:-}" \
		"${docker_git_env[@]}" \
		-v "${snapshot}:/src:ro" \
		"${image}" bash -c "${check_mise_version}${container_script}"

	echo "===== ${target} (WSL) ====="
	docker run --rm \
		"${docker_git_env[@]}" \
		-v "${snapshot}:/src:ro" \
		"${image}" bash -c "${wsl_script}"

	echo "===== ${target} (最小構成のマシン) ====="
	docker run --rm \
		"${token_env[@]}" \
		-e SKIP_ARGS="${skip_args}" \
		"${docker_git_env[@]}" \
		-v "${snapshot}:/src:ro" \
		"${image}" bash -c "${minimal_script}"

	echo "===== ${target} (既存マシン / clone 手順) ====="
	docker run --rm \
		"${docker_git_env[@]}" \
		-v "${snapshot}:/src:ro" \
		"${image}" bash -c "${existing_script}"

	echo "===== ${target} (Docker のミラー) ====="
	docker run --rm \
		"${docker_git_env[@]}" \
		-v "${snapshot}:/src:ro" \
		"${image}" bash -c "${docker_mirror_script}"
done
