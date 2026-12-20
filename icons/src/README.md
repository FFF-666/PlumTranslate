# 图标来源（B 水墨国风 · 像素 96 格）
1. `python3 gen.py`：生成 icon_B_noseal.svg（不带印章的矢量原图）
2. `qlmanage -t -s 1024 -o . icon_B_noseal.svg`：渲染成 1024 PNG
3. `swift pixelate2.swift icon_B_noseal.svg.png px.png 96`：缩到 96 格。每格取它大部分面积的颜色（金色花蕊、花瓣间的白色描边、墨色枝条优先保留），白色描边只留在花瓣旁边
   - 旧的 48 格用 `swift pixelate.swift icon_B_noseal.svg.png px.png 48`（先平均再套色；格子多了会出噪点，所以 64 格以上改用 pixelate2）
4. `swift finalize.swift px.png AppIcon_1024.png`：加上矢量「译」印章、圆角和阴影
5. 用 sips 做出各尺寸后 `iconutil -c icns` 生成 AppIcon.icns
