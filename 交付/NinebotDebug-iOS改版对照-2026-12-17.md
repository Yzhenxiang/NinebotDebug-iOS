# NinebotDebug 的公开 iOS 改版与 MZ3 30 现场问题

核对时间：2026-12-17（北京时间）。以 [Android 上游](https://github.com/EVWD1337/NinebotDebug) 为起点，核对 GitHub 公开仓库的说明、发布附件、问题和合并记录。下表列出除本项目外已确认发布 IPA 的五个例子。它们多为单独建立的移植仓库，不一定在上游的分叉列表里。没有在手机上安装这些第三方安装包。

| iOS 项目 | 已核对的 IPA 发布页 | 与 MZ3 30 问题的关系 |
| --- | --- | --- |
| [huajiaoshu520](https://github.com/huajiaoshu520/NinebotDebug-iOS) | [2.9.0，构建 112](https://github.com/huajiaoshu520/NinebotDebug-iOS/releases/tag/v2.9.0-build112) | 包含 607 彩蛋资源。针对无互联网热点处理路由选择、连接检测，以及重签时无法自动加入或无法获取热点名称的问题。相关实车反馈来自 MMAX2 110P。 |
| [zero5tart](https://github.com/zero5tart/NinebotDebug-iOS) | [构建 14，滚动发布页](https://github.com/zero5tart/NinebotDebug-iOS/releases/tag/latest) | 作者明确验证了 MZ3 30 的扫描、连接、预通信、识别与认证。没有找到该版本完整写入 607 彩蛋包的实车记录。 |
| [Boos4721](https://github.com/Boos4721/NinebotDebug-iOS) | [iOS 2.9.4](https://github.com/Boos4721/NinebotDebug-iOS/releases/tag/ios-v2.9.4) | 有 TFT 无线升级和离线预览。[问题 1](https://github.com/Boos4721/NinebotDebug-iOS/issues/1) 也提到已连接却读取不到 Wi-Fi，未见明确解决结论。发布列表里还有 Android 镜像。 |
| [Jun28-CncU](https://github.com/Jun28-CncU/NinebotDebug-iOS) | [2.9.0.154](https://github.com/Jun28-CncU/NinebotDebug-iOS/releases/tag/v2.9.0.154) | 包含 MZ3 30 资源，说明以蓝牙为主。未找到本次无线问题的修复证据。 |
| [midi89888i](https://github.com/midi89888i/NinebotDebug-iOS-mix) | [2.8.4.1](https://github.com/midi89888i/NinebotDebug-iOS-mix/releases/tag/v2.8.4.1) | 侧重 MZ MIX 25 实验固件，不能作为 MZ3 30 实车验证依据。 |

## 607 彩蛋包是否有区别

本地包与 Android 上游均为 3,891,272 字节，SHA-256 为 `7f2810f16761186f21523a213d3c5a3bdf3430c1408f0dd57ff5a4ada0223d93`，与现场记录一致。

- `huajiaoshu520`、`zero5tart`、`Boos4721` 主分支的同名 `.bin` 文件与本地包的 Git 文件对象摘要及长度相同。
- 另两家用 `.fw` 存放资源，核对的是写入前预期的 `.bin` 摘要。[Jun28-CncU 清单](https://github.com/Jun28-CncU/NinebotDebug-iOS/blob/main/Sources/Model/FirmwareCatalog.swift)和 [midi89888i 清单](https://github.com/midi89888i/NinebotDebug-iOS-mix/blob/main/Sources/Model/FirmwareCatalog.swift)均列出上述完整 SHA-256。
- 以上核对的是公开源代码与资源，不等同于对每个发布附件做二进制验证。没有证据说明换用其他仓库的 607 包能解决 0/0 超时。

## 两个故障分开看

1. [上游问题 124](https://github.com/EVWD1337/NinebotDebug/issues/124)：同车型蓝牙在 TFT 开始写入时返回状态 11。[发帖人回复](https://github.com/EVWD1337/NinebotDebug/issues/124#issuecomment-7605468366) 将蓝牙拒绝归因于仪表固件，并提到 VPN 可能影响 Wi-Fi。这是用户报告，不是厂商状态码定义。原始记录没有给出本车蓝牙报错的完整阶段，暂不能认定原因完全相同。
2. [iOS 合并请求 7](https://github.com/huajiaoshu520/NinebotDebug-iOS/pull/7)：另一车型在无互联网的热点上强制指定 Wi-Fi 接口，TCP 一直未就绪。可借鉴让系统先选路、再核对实际路径的思路。其余关于传输中丢包的改动不解释本次 `0/0`。
3. [iOS 合并请求 9](https://github.com/huajiaoshu520/NinebotDebug-iOS/pull/9)：重签可能缺少热点配置或读取无线网络名称的能力。该版本支持手动加入并核对名称。我们的旧版没有用读取名称作为放行条件，不能直接套用这个结论。

## 本项目 2.8.10 的现场检查

先完成蓝牙认证，在「固件 → 测试车机 Wi-Fi」检查，不选固件。该步骤读取车机热点参数并测试 TCP，连接后关闭，不发送任何升级帧。若系统询问，允许本地网络并保留无互联网的热点。使用 VPN 时可先暂停再对比测试结果。

- 若配置阶段失败，查看系统错误编号和重签是否保留热点配置能力。
- 若未分配地址或网段不符，检查 iPhone 是否仍在仪表热点上。
- 若端口超时，检查本地网络权限、VPN 分流和车机服务状态。端口可达不能证明固件兼容。
- 在「车辆 → 连接诊断」导出本次记录。已有蓝牙错误可附原报错行，不必为了采集日志重复刷写。
