# T20 验证产物

- `default-check.txt`：无参数 `./code/scripts/check.sh` 的真实输出；脚本自动识别当前受限环境并使用仓库内缓存，未跳过包测试或两端构建。
- `tests-summary.txt`：本次具名测试与各测试 target 汇总。
- `*-accessibility[345]-*.png`：虚构训练数据，macOS ImageRenderer 在指定 DynamicTypeSize 环境下的共享组件投影。393 pt 为手机宽度；205 pt 为 Watch 的窄布局测试宽度，不把设计画板像素尺寸直接当 Watch 可用点宽度。六组状态文字有实际像素字形断言，截断/缺字负例证明检查能发现信息丢失。

这些图不是设备截图，也不能证明 iOS/watchOS 的原生字体放大、真实滚动与手势已验收。macOS 宿主与两端原生字体度量/缩放行为不同；本次验证环境驱动的单列布局和关键状态渲染，平台表现均转 T21。

本机无窗口测试宿主返回空的 SwiftUI 无障碍树，Vision OCR 也返回 nilError，因此最终无障碍自动测试使用显式 accessibilityLabel 绑定检查、状态文案断言、ImageRenderer 像素字形匹配，不冒报实际 VoiceOver 或 OCR 验证。无新增第三方依赖。
