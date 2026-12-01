#!/bin/zsh
# 一键开始：麦克风实时识别 + 本地翻译，Ctrl-C 结束并保存。
# 额外参数会原样传给 LectureProbe，例如：./live.sh --vp（开系统降噪）、./live.sh --no-translate
cd "${0:A:h}"

if [[ ! -x .build/release/LectureProbe || -n "$(find Sources -name '*.swift' -newer .build/release/LectureProbe | head -1)" ]]; then
  echo "编译中…"
  swift build -c release 2>&1 | tail -1
fi

if ! curl -s -m 2 http://127.0.0.1:11434/api/version > /dev/null; then
  echo "启动 Ollama…"
  open -a Ollama
  for i in {1..20}; do
    sleep 1
    curl -s -m 1 http://127.0.0.1:11434/api/version > /dev/null && break
  done
fi

# 上课期间不让电脑因空闲而睡眠（录音结束自动解除）
caffeinate -i -w $$ &
exec .build/release/LectureProbe live "$@"
