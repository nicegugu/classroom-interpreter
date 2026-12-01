#!/bin/zsh
# 双击即可在「终端」App 里开始录音识别（等同于 ./live.sh）
exec "${0:A:h}/live.sh" "$@"
