# -----------------------------
# Functions
# -----------------------------

# dotfilesディレクトリのパス
ORIGIN_DOTFILES_DIR="${ORIGIN_DOTFILES_DIR:-$HOME/setup/dotfiles}"

# ripgrep->fzf->vim [QUERY]
_rfv() (
	RELOAD='reload:rg --column --color=always --smart-case {q} || :'
	OPENER="if [[ \$FZF_SELECT_COUNT -eq 0 ]]; then
            vim {1} +{2}     # No selection. Open the current line in Vim.
          else
            vim +cw -q {+f}  # Build quickfix list for the selected items.
          fi"
	fzf --disabled --ansi --multi \
		--bind "start:$RELOAD" --bind "change:$RELOAD" \
		--bind "enter:become:$OPENER" \
		--bind "ctrl-o:execute:$OPENER" \
		--bind 'alt-a:select-all,alt-d:deselect-all,ctrl-/:toggle-preview' \
		--delimiter : \
		--preview 'bat --style=full --color=always --highlight-line {2} {1}' \
		--preview-window '~4,+{2}+4/3,<80(up)' \
		--query "$*"
)
alias rfv='_rfv'

# fd -> fzf -> cd
_cdf() {
	local pattern="${1:-}"
	local search_dir="${2:-.}"
	local dir
	dir=$(fd -t d "$pattern" "$search_dir" | fzf --preview 'eza -T -L 2 -a -I ".git" {}') || return
	echo "$dir"
	cd "$dir" || return
}
alias cdf='_cdf'

git-completion() {
	# setup:completion は argc-completions が更新されたときだけ動くので、手で再生成するときは --force を付ける
	mise -C "$ORIGIN_DOTFILES_DIR" run --force setup:completion
}

# lefthook wrapper
lh() {
	project_root=$(git rev-parse --show-toplevel)

	if lefthook dump | grep -q "couldn't load config: No config files with names"; then
		echo "creating .lefthook.yaml"
		touch "$project_root/.lefthook.yaml"
		echo "created .lefthook.yaml"
	fi

	# .lefthook.yamlが存在するか確認
	if [ ! -f "$project_root/.lefthook-local.yaml" ]; then
		echo "creating .lefthook-local.yaml"
		touch "$project_root/.lefthook-local.yaml"
		yq -n '.extends[0] = "'"$ORIGIN_DOTFILES_DIR"'/lefthook/*.yaml" |
			."pre-commit"."exclude_tags"[0]="unstable"' >|"$project_root/.lefthook-local.yaml"
	fi

	lefthook "$@"
}

# https://yazi-rs.github.io/docs/quick-start
function y() {
	local tmp="$(mktemp -t "yazi-cwd.XXXXXX")" cwd
	command yazi "$@" --cwd-file="$tmp"
	IFS= read -r -d '' cwd < "$tmp"
	[ "$cwd" != "$PWD" ] && [ -d "$cwd" ] && builtin cd -- "$cwd"
	rm -f -- "$tmp"
}

heavy() { systemd-run --user --scope -q -p CPUQuota=1200% -p MemoryMax=12G -p MemorySwapMax=0 -- "$@"; }

# fzf-diff() {
#   preview="git diff $@ --color=always -- {-1} | delta"
#   git diff $@ --name-only | fzf -m --ansi --preview-window='down:85%' --preview $preview
# }
