#!/bin/sh
# track-repo-branch.sh <clone のパス> <ブランチ>
# clone が <ブランチ> を fetch するように追跡させる。mise.toml の pre-repos hook から呼ぶ。
# 以前の手順の clone (git clone --depth 1) は main しか fetch しないので、[bootstrap.repos] の ref を別のブランチにすると、
# repos フェーズの checkout が「pathspec did not match」で失敗する。clone がまだ無いか、もう追跡していれば何もしない。
set -eu

repo="$1"
branch="$2"
[ -d "$repo/.git" ] || exit 0

for refspec in $(git -C "$repo" config --get-all remote.origin.fetch || true); do
	case "$refspec" in
	*"refs/heads/*:"* | *"refs/heads/$branch:"*) exit 0 ;;
	esac
done
git -C "$repo" remote set-branches --add origin "$branch"
