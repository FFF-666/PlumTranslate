#!/bin/zsh
# Offline check of sentence splitting: 8 spoken sentences (macOS `say`) with background chatter
# at 0 / 10 / 25 % of the speaker's loudness, through the exact Segmenter code in app/main.swift.
set -e
cd "$(dirname "$0")"
W=$(mktemp -d)
i=0
while IFS='|' read -r v t; do
  i=$((i+1)); say -v $v -o $W/c$i.aiff "$t"; afconvert -f WAVE -d LEI16@16000 -c 1 $W/c$i.aiff $W/c$i.wav
done <<'S'
Samantha|The assignment is due next Monday at noon.
Tingting|我们明天下午去实验室测试传感器。
Samantha|Okay.
Samantha|Please send me the report before the meeting, and remember to include the test results from last week.
Tingting|这个周末我要准备毕业答辩。
Samantha|Thanks.
Samantha|Can you check whether the motor driver is overheating?
Tingting|好的。
S
say -v Daniel -o $W/bg.aiff "Welcome back to the show. Today we are talking about the weather, the football results, and a new recipe for apple pie that my grandmother used to make every single Sunday afternoon when we visited her house in the countryside. First, the weather. It will be cloudy in the morning with some light rain in the afternoon, clearing up by the evening. Now the football. The home team won three to one in a very exciting match last night."
afconvert -f WAVE -d LEI16@16000 -c 1 $W/bg.aiff $W/bg.wav
python3 - "$W" <<'P'
import sys
s = open('../../app/main.swift').read()
seg = s[s.index('/// Splits 16 kHz mono audio'):s.index('/// whisper-server kept in memory')]
open(sys.argv[1] + '/harness.swift', 'w').write('import Foundation\nimport AVFoundation\nfunc debugLog(_ s: String) {}\n' + seg + open('driver.swift').read())
P
swiftc -O $W/harness.swift -o $W/harness 2>&1 | grep -E "error" || true
cd $W
for alt in "" 1; do for gap in 1.5 0.8; do for fg in 0.008 0.03 0.1; do for bg in 0 0.1 0.25; do
  ALT=$alt ./harness $fg $bg $gap | sed "s/^/${alt:+[speaker volume alternates] }/"
done; done; done; done
rm -rf $W
