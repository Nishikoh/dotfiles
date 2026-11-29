#!/bin/sh
# argc-completions の v1 の clone を、v2 の main に切り替える。mise.toml の pre-repos hook から呼ぶ。
# 上流の main は 2026-11 に履歴ごと v2 に置き換わった。v1 の clone (以前の main と、legacy-v1 に固定していた頃の legacy-v1) は
# repos フェーズでは v2 にならない (ref が無いと clone 済みのものは触らず、ref = "main" だと fast-forward できずに失敗する)。
# clone が無いか、もう v2 なら何もしない。手元に変更やコミットがあるときは消さないよう、切り替えずに失敗する。
set -eu

repo="$HOME/setup/argc-completions"
[ -d "$repo/.git" ] || exit 0
# v2 には install.sh がある
git -C "$repo" cat-file -e HEAD:install.sh 2>/dev/null && exit 0

stop() {
	echo "argc-completions: $repo を v2 に切り替えられない ($1)。片付けるか消してから、mise bootstrap をやり直す" >&2
	exit 1
}

# 補完の生成物 (completions/lh.sh) は exclude-generated-files.sh で無視させているので、ここには出ない
[ -z "$(git -C "$repo" status --porcelain)" ] || stop "変更がある"

# 以前の clone (git clone --depth 1) は main しか fetch しないので、refspec を明示する
git -C "$repo" fetch -q origin +refs/heads/main:refs/remotes/origin/main +refs/heads/legacy-v1:refs/remotes/origin/legacy-v1
for ref in HEAD refs/heads/main refs/heads/legacy-v1; do
	git -C "$repo" rev-parse -q --verify "$ref" >/dev/null || continue
	git -C "$repo" merge-base --is-ancestor "$ref" origin/legacy-v1 ||
		git -C "$repo" merge-base --is-ancestor "$ref" origin/main ||
		stop "$ref に上流に無いコミットがある"
done

git -C "$repo" checkout -q -B main --track origin/main
git -C "$repo" branch -q -D legacy-v1 2>/dev/null || true
# legacy-v1 に固定していた頃に足した refspec を外す
git -C "$repo" config --unset-all remote.origin.fetch 'legacy-v1' || true
git -C "$repo" update-ref -d refs/remotes/origin/legacy-v1
# v1 の scripts/download-tools.sh が bin に入れた argc や yq は、PATH の先頭に入って mise のものより優先されるので消す
# (v2 の bin で git が管理していないファイルはすべて無視されている)
git -C "$repo" clean -q -f -X -- bin
echo "argc-completions: $repo を v2 の main に切り替えた"
