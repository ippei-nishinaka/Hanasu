#!/bin/zsh
# 読みの照合の単体テスト。アプリとは別にコンパイルして実行する。
#  - PhoneticMatcher：カタカナを画面の英字語に直す
#  - ReadingMatcher：読みが同じで表記が違う語を、画面・辞書の日本語の言葉にそろえる
set -euo pipefail
cd "${0:A:h}/.."
OUT="${TMPDIR:-/tmp}/kalliovoice-phonetic-test"
swiftc -O Sources/KallioVoice/PhoneticMatcher.swift Sources/KallioVoice/TermExtractor.swift Tests/PhoneticMatcher/main.swift -o "$OUT"
"$OUT"
OUT2="${TMPDIR:-/tmp}/kalliovoice-reading-test"
swiftc -O Sources/KallioVoice/ReadingMatcher.swift Tests/ReadingMatcher/main.swift -o "$OUT2"
"$OUT2"
OUT3="${TMPDIR:-/tmp}/kalliovoice-newline-test"
swiftc -O Sources/KallioVoice/NewlineAligner.swift Tests/NewlineAligner/main.swift -o "$OUT3"
"$OUT3"
OUT4="${TMPDIR:-/tmp}/kalliovoice-rule-test"
swiftc -O Sources/KallioVoice/RuleCorrector.swift Tests/RuleCorrector/main.swift -o "$OUT4"
"$OUT4"
OUT5="${TMPDIR:-/tmp}/kalliovoice-guard-test"
swiftc -O Sources/KallioVoice/RefineGuard.swift Tests/RefineGuard/main.swift -o "$OUT5"
"$OUT5"
OUT6="${TMPDIR:-/tmp}/kalliovoice-delete-test"
swiftc -O Sources/KallioVoice/DeleteTracker.swift Tests/DeleteTracker/main.swift -o "$OUT6"
"$OUT6"
OUT7="${TMPDIR:-/tmp}/kalliovoice-chat-test"
swiftc -O Sources/KallioVoice/ChatReplyCleaner.swift Tests/ChatReplyCleaner/main.swift -o "$OUT7"
"$OUT7"
