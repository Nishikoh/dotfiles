#!/usr/bin/env bash
# Docker Hub のミラー (mirror.gcr.io) を /etc/docker/daemon.json の registry-mirrors に足す。mise.toml の final hook から呼ぶ。
# daemon.json は OS や Omarchy が dns・bip などを書いていてマシンごとに違うので、[bootstrap.files] で丸ごと置き換えず、このキーだけを足す。
# dockerd が無い (Docker を入れていない、WSL で Docker Desktop を使っている) マシンと、もう足してあるマシンでは何もしない
# (sudo も使わない。daemon.json を root しか読めないときだけは、読むために使う)。
set -euo pipefail

mirror="https://mirror.gcr.io"
config=/etc/docker/daemon.json

command -v dockerd >/dev/null || exit 0

stop() {
	echo "docker: ${config} に ${mirror} を足せない ($1)。ファイルは変えていない" >&2
	exit 1
}

tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT

# ディレクトリやファイルを root しか読めなければ sudo で読む (見えないだけのファイルを、無いものとして上書きしないため)
config_dir="$(dirname "${config}")"
read_as=()
if [[ -d "${config_dir}" && ! -x "${config_dir}" ]] || [[ -e "${config}" && ! -r "${config}" ]]; then
	read_as=(sudo)
	# sudo の失敗と、ファイルが無いことを区別できるよう、先に確かめる
	sudo true || stop "読むための sudo が失敗した"
fi
exists=false
if "${read_as[@]}" test -e "${config}"; then
	exists=true
	"${read_as[@]}" cat "${config}" >"${tmp}/old.json" || stop "読めない"
fi
# 無いか、空 (空白だけを含む) なら、空の設定に足す
if ! grep -q '[^[:space:]]' "${tmp}/old.json" 2>/dev/null; then
	echo '{}' >"${tmp}/old.json"
fi

# ほかのミラーがあれば残して後ろに足す。docker info の表示のように末尾に / があっても同じものとみなす
# shellcheck disable=SC2016 # jq の変数
jq --arg url "${mirror}" '
  (.["registry-mirrors"] // []) as $mirrors
  | if any($mirrors[]; rtrimstr("/") == $url) then . else .["registry-mirrors"] = $mirrors + [$url] end
' "${tmp}/old.json" >"${tmp}/daemon.json" || stop "JSON として扱えない"
# 整形の違いだけなら書き換えない
if [[ "$(jq -cS . "${tmp}/old.json")" == "$(jq -cS . "${tmp}/daemon.json")" ]]; then
	exit 0
fi

# dockerd の引数と daemon.json の両方に同じ設定があると、dockerd は次の起動で失敗する (--validate では分からない)
# 引数は unit に直接書くほか、unit の EnvironmentFile や /etc/default/docker (Debian・Ubuntu の docker.io) の DOCKER_OPTS でも渡せる
unit="$(systemctl cat docker.service 2>/dev/null || true)"
mapfile -t env_files < <(sed -nE 's/^EnvironmentFile=-?//p' <<<"${unit}")
args="$({
	printf '%s\n' "${unit}"
	cat /etc/default/docker "${env_files[@]}" 2>/dev/null || true
} | sed '/^[[:space:]]*#/d')"
if [[ "${args}" == *--registry-mirror* ]]; then
	echo "docker: dockerd の引数に --registry-mirror があるので、${config} には足さない"
	exit 0
fi

dockerd --validate --config-file "${tmp}/daemon.json" >"${tmp}/validate.log" 2>&1 || {
	cat "${tmp}/validate.log" >&2
	stop "dockerd --validate が失敗した"
}

echo "docker: ${config} に ${mirror} を足す"
if "${exists}"; then
	# 前のバックアップがあれば daemon.json.bak.~1~ などに残る
	sudo cp -pL --backup=numbered "${config}" "${config}.bak"
else
	sudo mkdir -p "${config_dir}"
	sudo install -m 644 /dev/null "${config}"
fi
# 元の所有者と権限を変えないよう、中身だけを書き換える
# shellcheck disable=SC2024 # 読むのは自分の一時ファイルなので、sudo の外で開いてよい
sudo tee "${config}" <"${tmp}/daemon.json" >/dev/null

# registry-mirrors は再起動しなくても reload で反映される (動いているコンテナは止まらない)
if systemctl is-active --quiet docker.service 2>/dev/null; then
	sudo systemctl reload docker.service || {
		# 次の bootstrap は、もう足してあるので reload しない
		echo "docker: ${config} は変えたが、reload に失敗した。'sudo systemctl reload docker' で反映する" >&2
		exit 1
	}
else
	echo "docker: 次に dockerd を起動したときに反映される"
fi
