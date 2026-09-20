# T14 + T15 验证证据

`final-check.txt` 为 `SLASHWOD_CONSTRAINED_BUILD=1 ./code/scripts/check.sh` 最后一次完整 stdout，退出 0；没有删去失败步骤或代替测试。默认模式首次因用户目录缓存不可写而退出 1，说明见 [016](../../../../codingplan/016-训练后复盘与补记.md)。

`tests-summary.txt` 为同次完整包测试的原样汇总行，合计 291 项测试。

`review-light.png` / `review-dark.png` 来自 `TrainingReviewTests.reviewComponentsRender`，使用虚构记录的 Mac SwiftUI ImageRenderer 输出，393 pt 宽、accessibility1 环境。显示月度脚注、缺失断线、暂停斜纹／文字和中断健康状态；不是 iOS 模拟器截图或真机验收证据。

`sha256.txt` 标明关键源码和测试文件对应版本。未运行 UI 自动点击、真机传感与跨设备端到端流程；未执行 Claude review 或产品验收。
