# shellcheck shell=sh
# lefthook/util.yaml の rc。lefthook が hook スクリプト (.git/hooks/*) に埋め込み、lefthook を呼ぶ前に読む。
# lefthook run (lh run lint など) を直接実行したときは読まれない。
#
# lefthook/*.yaml はツールを裸のコマンド名で呼び、ツールは mise の shim (.config/mise/mise.toml。多くは lazy) で見つける。
# mise を activate していない環境 (GUI の git クライアントや IDE など) から hook が動いても見つかるよう、
# mise の shim のディレクトリを PATH の最後に足す。最後なので、activate したシェルやプロジェクトの PATH が優先される
mise_shims="${MISE_DATA_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/mise}/shims"
case ":${PATH}:" in
*":${mise_shims}:"*) ;;
*) if [ -d "${mise_shims}" ]; then
	PATH="${PATH}:${mise_shims}"
	export PATH
fi ;;
esac
unset mise_shims
