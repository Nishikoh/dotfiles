#!/bin/sh
# ccstatusline の custom-command widget から呼ばれる (settings.json と mobile.json)。
# Claude Code が渡す JSON (標準入力) から使用率を読み、高さに応じた色で表示する。色は widget の preserveColors でそのまま出る。
#   引数: ctx (コンテキスト) | 5h (5 時間枠) | weekly (週)
#   70% を超えたら黄色、85% を超えたら赤にして ⚠ を付ける。それ以外はほかの主な値と同じ灰色 (249)
#   値が無いとき (5h と weekly はセッションの最初の応答の前など) は、補助と同じ暗い灰色 (244) で -- を出す
#   書式は ccstatusline の widget に合わせる (Ctx は小数 1 桁、5h と Weekly は末尾の 0 を削る)
exec jq -r --arg kind "$1" '
def sgr(n): "\u001b[38;5;\(n)m";
def reset: "\u001b[0m";
($kind | {
  ctx:    {label: "Ctx Used: ", path: ["context_window", "used_percentage"], fixed: true},
  "5h":   {label: "5h: ",       path: ["rate_limits", "five_hour", "used_percentage"], fixed: false},
  weekly: {label: "Weekly: ",   path: ["rate_limits", "seven_day", "used_percentage"], fixed: false}
}[.] // error("引数は ctx / 5h / weekly のどれか: \(.)")) as $w
| getpath($w.path) as $v
| if ($v | type) != "number" then
    sgr(244) + $w.label + "--" + reset
  else
    ([[$v, 0] | max, 100] | min | . * 10 | round / 10) as $p
    | ($p | tostring | if $w.fixed and (test("\\.") | not) then . + ".0" else . end) as $text
    | if $p > 85 then sgr(167) + "⚠ " + $w.label + $text + "%" + reset
      elif $p > 70 then sgr(179) + $w.label + $text + "%" + reset
      else sgr(249) + $w.label + $text + "%" + reset
      end
  end
'
