#!/usr/bin/env bash
# lefthook/*.yaml の linter が、lh で取り込んだリポジトリのコミットで動くことを Docker (Ubuntu) で確かめる。
#
# 実行: bash tests/test-lefthook-lint.sh
#
# 環境変数:
#   GITHUB_TOKEN  明示したときだけコンテナに渡し、mise が GitHub API を呼ぶときに使う (tests/test-mise-bootstrap.sh と同じ)
#   KEEP=1        終了後もコンテナを残す (docker exec -it <名前> bash で調べる。片付けは docker rm -f <名前>)
#
# 判定の考え方:
#   - git に登録済み (stage 済みを含む) のファイルを ~/setup/dotfiles に置き、~/.config/mise などをリンクする (bootstrap と同じ配置)。
#     ツールは lefthook・typos・gitleaks だけを入れ、ほかは lazy の shim が初めてのコミットで入れる
#   - git commit は mise を activate していない最小の PATH で実行する。rc (lefthook/rc.sh) が shim を PATH に足すことも確かめる
#   - 悪い例はそのジョブで失敗し、良い例はすべてのジョブを通る。lh run fix で直したものは通る
#   - go・rust・terraform・k8s はツールが大きいので含めない
set -euo pipefail

# git の hook から呼ばれて GIT_DIR などが設定されていると、スナップショットの git init が呼び出し元のリポジトリを壊すので消す
while IFS= read -r var; do unset "${var}"; done < <(git rev-parse --local-env-vars)

repo_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
image=dotfiles-bootstrap:ubuntu
docker build -q -t "${image}" --build-arg BASE=ubuntu "${repo_dir}" >/dev/null

work_dir="$(mktemp -d "${TMPDIR:-/tmp}/lefthook-lint-test.XXXXXX")"
container="lefthook-lint-test-$$"
cleanup() {
	rm -rf "${work_dir}"
	if [[ "${KEEP:-}" == 1 ]]; then
		echo "コンテナを残しました: docker exec -it ${container} bash (片付け: docker rm -f ${container})"
	else
		docker rm -f "${container}" >/dev/null 2>&1 || true
	fi
}
trap cleanup EXIT

# 登録済みのファイルだけを使う (無視されている秘密情報などをコンテナに渡さない)。新しいファイルは先に git add する
(
	cd "${repo_dir}"
	git ls-files -z --cached |
		while IFS= read -r -d '' f; do
			if [[ -e "${f}" || -L "${f}" ]]; then printf '%s\0' "${f}"; fi
		done |
		tar --null -T - -cf -
) >"${work_dir}/dotfiles.tar"

token_env=()
if [[ -n "${GITHUB_TOKEN:-}" ]]; then
	token_env=(-e GITHUB_TOKEN)
fi
docker run -d --name "${container}" "${token_env[@]}" "${image}" sleep infinity >/dev/null
docker cp "${work_dir}/dotfiles.tar" "${container}:/tmp/dotfiles.tar"

# shellcheck disable=SC2016 # コンテナ内で展開する
docker exec -i "${container}" bash -s <<'CONTAINER'
set -euo pipefail
sudo apt-get update -qq >/dev/null
sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends zsh >/dev/null

dotfiles=~/setup/dotfiles
mkdir -p "$dotfiles" ~/.config
tar -xf /tmp/dotfiles.tar -C "$dotfiles"
for f in .config/mise .config/ruff .config/rumdl; do ln -s "$dotfiles/$f" ~/"$f"; done
# lefthook 以外の hook から毎回呼ぶツールと、テストが使う yq だけを入れる (ほかは lazy の shim が入れる)
# jq も毎回の hook (json.yaml) から呼ぶので lazy ではない
export MISE_FETCH_REMOTE_VERSIONS_TIMEOUT=30s
mise install lefthook typos gitleaks jq yq
mise reshim

repo=~/work
mkdir "$repo"
cd "$repo"
git init -q -b work
git config user.email test@example.com
git config user.name test
# lh (zsh/06func.zsh) が作るものと同じ設定
printf 'extends:\n  - %s/lefthook/*.yaml\npre-commit:\n  exclude_tags:\n    - unstable\n' "$dotfiles" >.lefthook-local.yaml
: >.lefthook.yaml
printf '.lefthook*.yaml\n' >.gitignore
git add .gitignore
git commit -qm init --no-verify
mise exec lefthook -- lefthook install >/dev/null
grep -qF "/lefthook/rc.sh" .git/hooks/pre-commit || { echo "NG: hook スクリプトに rc が無い"; exit 1; }

# mise を activate していない環境 (GUI の git クライアントなど) と同じく、shim も ~/.local/bin も PATH に無い状態でコミットする。
# バージョンの一覧の取得は既定の 3 秒では時間切れになることがあるので延ばす (lazy のツールが入らず、別の理由で失敗してしまう)
commit() {
	env -i HOME="$HOME" PATH=/usr/bin:/bin LANG=C.UTF-8 MISE_FETCH_REMOTE_VERSIONS_TIMEOUT=30s ${GITHUB_TOKEN:+GITHUB_TOKEN="$GITHUB_TOKEN"} git commit -qm test >/tmp/out 2>&1
	local status=$?
	# ツールが入らなかったときも同じジョブが失敗するので、mise のエラーがあれば止める
	if grep -F "mise ERROR" /tmp/out; then
		echo "NG: lazy のツールが入らなかった"
		exit 1
	fi
	return $status
}

# 作業ツリーと stage をきれいにする
reset() { git reset -q --hard; git clean -qfdx -e .lefthook.yaml -e .lefthook-local.yaml; }

# expect_fail <ジョブ名> <説明>: stage したものをコミットすると、そのジョブで失敗する
expect_fail() {
	if commit; then
		echo "NG: $2 なのにコミットできた"
		exit 1
	fi
	if ! grep -qE "(🥊|✗) +$1(:| |$)" /tmp/out; then
		cat /tmp/out
		echo "NG: $2 で $1 が失敗しなかった"
		exit 1
	fi
	echo "OK: $2 -> $1"
	reset
}

# 悪い例を 1 つずつ置く (put <パス> <内容> で書いて stage する)
put() { mkdir -p "$(dirname "$1")"; printf '%b' "$2" >"$1"; git add -- "$1"; }

# 誤字の例 (このファイル自体が typos に引っかからないよう組み立てる)
typo="t""eh"

echo "::: util"
put a.txt 'hello \n'; expect_fail trailing-whitespace "行末の空白"
put a.txt 'hello'; expect_fail end-of-file-fixer "末尾の改行が無い"
put a.txt '<<<<<<< HEAD\na\n>>>>>>> b\n'; expect_fail check-merge-conflict "conflict のマーカー"
put README '' ; git commit -qm readme --no-verify; put readme 'x\n'; expect_fail check-case-conflict "大文字・小文字だけが違うパス"
git reset -q --hard HEAD~1
put run.txt 'echo\n'; chmod +x run.txt; git add run.txt; expect_fail check-executables-have-shebangs "shebang の無い実行ファイル"
ln -s missing link; git add link; expect_fail check-broken-symlinks "切れたリンク"
put a.txt "$typo\n"; expect_fail typos "誤字"
put a.txt "token = \"ghp_$(printf 'a1B2c3D4e5F6g7H8i9J0k1L2m3N4o5P6q7R8')\"\n"; expect_fail detect-secrets "秘密情報"
head -c 1100000 /dev/zero | tr '\0' 'a' >big.txt; echo >>big.txt; git add big.txt; expect_fail block-large-size-file "大きいファイル"

echo "::: shell"
put bin/tool '#!/bin/sh\necho $1\n'; chmod +x bin/tool; git add bin/tool; expect_fail shellcheck "拡張子の無い sh のスクリプト"
put a.sh '#!/bin/sh\nif true;   then\necho "x"\nfi\n'; expect_fail shfmt "整形されていない sh"
put z.zsh 'if true; then\n'; expect_fail zsh-syntax "zsh の構文エラー"

echo "::: yaml・toml・json・markdown"
put a.yaml 'a:   1\n'; expect_fail yamlfmt "整形されていない YAML"
put a.toml 'a = \n'; expect_fail taplo-lint "TOML の構文エラー"
put a.toml 'a=1\n'; expect_fail taplo-format "整形されていない TOML"
put a.json '{"a": 1,}\n'; expect_fail jq "JSON の構文エラー"
put a.md '# a\n## b\n'; expect_fail rumdl "見出しの前後に空行が無い Markdown"

echo "::: python・js・docker・GitHub Actions"
put a.py 'import os\n'; expect_fail ruff-check "使っていない import"
put a.py 'x=1\n'; expect_fail ruff-format "整形されていない Python"
put a.js 'debugger;\n'; expect_fail biome "debugger の残った JS"
put sub/Dockerfile 'FROM ubuntu\nRUN apt-get update && apt-get install -y curl\n'; expect_fail hadolint "下の階層の Dockerfile"
workflow='on: push\npermissions: {}\njobs:\n  a:\n    runs-on: ubuntu-latest\n    timeout-minutes: 5\n    steps:\n      - uses: actions/checkout@v4\n        with:\n          persist-credentials: false\n'
put .github/workflows/a.yml "$workflow"; expect_fail pinact "SHA で固定していない action"
put .github/workflows/a.yml "${workflow/actions\/checkout@v4/actions/checkout@11d5960a326750d5838078e36cf38b85af677262 # v4.4.0}      - run: echo \"\${{ github.event.head_commit.message }}\"\n"
expect_fail zizmor "テンプレートの注入"

echo "::: 良い例はすべて通る"
put bin/tool '#!/bin/sh\necho "$1"\n'; chmod +x bin/tool; git add bin/tool
put a.sh '#!/bin/sh\nif true; then\n\techo "x"\nfi\n'
# zsh の構文は shellcheck と shfmt に渡さない
put z.zsh 'typeset -A m\nm[a]=1\nprint -r -- ${(k)m}\n'
put .zshrc 'autoload -Uz compinit\n'
put a.yaml 'a: 1\n'
put a.toml 'a = 1\n'
put a.json '{"a": 1}\n'
# 長い行は既定の設定 (.config/rumdl/rumdl.toml) で許す
put a.md "# a\n\n$(printf 'あ%.0s' $(seq 200))\n"
# ruff は既定の設定 (.config/ruff/ruff.toml。ルールはすべて) で見る
put a.py 'import os\n\nSEP = os.sep\n'
put a.js 'console.log("a");\n'
put sub/Dockerfile 'FROM ubuntu:24.04\nCMD ["true"]\n'
put .github/workflows/a.yml "${workflow/actions\/checkout@v4/actions/checkout@11d5960a326750d5838078e36cf38b85af677262 # v4.4.0}"
put a.svg "<svg>$typo</svg>\n"
# 日本語の名前の有効なリンク (git がパスをクォートしても、切れたリンクと誤検知しない)
ln -s a.json リンク; git add リンク
commit || { cat /tmp/out; echo "NG: 良い例をコミットできない"; exit 1; }
echo "OK: 良い例をコミットできた"

echo "::: lh run fix で直したものは通る"
put a.txt "$typo \n"
printf 'no newline' >b.txt; git add b.txt
put a.sh '#!/bin/sh\nif true;   then\necho "x"\nfi\n'
put a.yaml 'a:   1\n'
put a.toml 'a=1\n'
put a.py 'import os,sys\nSEP = os.sep\n'
put a.md '# a\n## b\n'
# lh run fix と同じ。rc は hook スクリプトでしか読まれないので、ここでは自分で読む
env -i HOME="$HOME" PATH=/usr/bin:/bin LANG=C.UTF-8 MISE_FETCH_REMOTE_VERSIONS_TIMEOUT=30s ${GITHUB_TOKEN:+GITHUB_TOKEN="$GITHUB_TOKEN"} sh -c '. ~/setup/dotfiles/lefthook/rc.sh && lefthook run fix' >/tmp/fix 2>&1 || { cat /tmp/fix; echo "NG: lh run fix が失敗した"; exit 1; }
git add -A
commit || { cat /tmp/fix /tmp/out; echo "NG: lh run fix で直したものをコミットできない"; exit 1; }
test "$(cat a.txt)" = "the" || { echo "NG: typos と trailing-whitespace の修正: $(cat a.txt)"; exit 1; }
echo "OK: lh run fix で直したものをコミットできた"

echo "::: lefthook/*.yaml の自己検査"
cd "$dotfiles"
git init -q
git add -A
MISE_TRUSTED_CONFIG_PATHS="$dotfiles" mise exec lefthook yq -- lefthook run test --no-auto-install
echo "OK: すべて通った"
CONTAINER
