# 九号调试 iOS 版｜开发与交付说明

更新：2026-12-14。对应 [NinebotDebug v2.8.7](https://github.com/EVWD1337/NinebotDebug/tree/8a689e245e564505b2bcd9862d35752e14f1916e)，提交 `8a689e245e564505b2bcd9862d35752e14f1916e`。原作者 ReaWork，原源码采用 MIT 许可，保留 LICENSE、THIRD_PARTY_NOTICES.md，商标与固件权利归各自权利人。非官方移植。

## 当前交付与验证边界

- 入口 `NinebotDebug.xcodeproj`，方案 `NinebotDebug`，SwiftUI、CoreBluetooth、Network、NetworkExtension、CommonCrypto、CryptoKit、钥匙串。最低 iOS 17，支持 iPhone 和 iPad。版本 2.8.7（79）。无第三方运行库。
- 独立应用标识 `com.yaozhenxiang.ninebotdebug.ios`。输出 `交付/九号调试-2.8.7-iOS-未签名.ipa`。本机已有的两份描述文件均属于同一其他应用，不能用于本应用。保留独立标识，不复用旧应用签名配置。未签名包须先签名才能装到普通 iPhone。
- 已核对 Android 源码、内置资源和模拟器编译。实车扫描、实体确认、钥匙串重连、车机热点、灯效和真实刷写尚未验收。不能凭编译成功认定已达到全功能实车等效。此轮未给车辆发指令、未在真机安装或覆盖其他应用。
- `.upstream/` 为上游只读参考副本，`.work/` 为临时构建目录及日志，均不参与应用编译。即使移走两者，也可直接从工程构建。当前目录原本为空，没有推送或发布。

## 功能与源码位置

| 入口 | 代码 | 已实现内容 |
| --- | --- | --- |
| 启动、车辆 | `App/Ninebot.swift` | 每次冷启动显示说明，退出调试后停在关闭页；过滤扫描、全部设备、信号、型号、厂商、服务、配对、断开和车型方案 |
| 蓝牙 | `App/Radio.swift`、`App/Wire.swift` | 九号与 Nordic 串口、加密通知粘包和分片、身份读取、临时配对、按键确认、认证、钥匙串与已保存密钥登录；iOS 使用外设标识而非安卓蓝牙地址 |
| 固件目录 | `App/Catalog.swift`、`App/catalog.json`、`App/Firmware/` | 13 个方案，19 个不同车型前缀，31 个实际引用文件，共 23,147,104 字节，已对照 Java 常量逐个验证 SHA-256。排除旧版未引用灯效包 |
| 固件页 | `App/Library.swift` | 原厂恢复、扩展固件、自定义文件、摘要识别、禁用三个问题包、核对与最终确认、运行记录分享。恢复是重写匹配的原厂包，不是自动备份 |
| 升级 | `App/IAP.swift`、`App/Hotspot.swift` | DIS 蓝牙标准包和高速扇区对齐；TFT 蓝牙兼容与 Wi-Fi 热点传输、窗口确认、断点、有限重传、校验、重启请求、进度及动态估时。失败直接报错，不自动改走其他通道 |
| 灯光与诊断 | `App/Diagnostic.swift`、`App/Lights.swift` | 两区五种灯效、双色、1–10 Hz、恢复默认、功率原始值与峰值规则、暂停继续、重新学习、仪表 25 显示设置、MZ3 可控显示回读 |
| 兼容工具 | `App/Legacy.swift` | 旧版呼吸灯、两组手把灯色、四路输入及油门灯光触发校准，需匹配旧固件 |
| 设置 | `App/Settings.swift` | 原项目贡献人员、版本说明、公告和照片、五秒倒计时、七天缓存、上游更新查询。上游发布的是 Android 包，iOS 没有独立更新源，不安装 APK |

## 方案核对

| 方案 | 自动识别代号 | DIS 与 TFT 范围 |
| --- | --- | --- |
| MZMIX2024 | 0WDA | v601 原厂/显示/灯效 v12，TFT v341 原厂、功率面板 v17 |
| MZMAX2025 | 手选 | 共用 MIX 25 原厂、拾贰候选包、TFT v607 |
| MZ3 30 | 4LDA、4LDB | v2.37.8412 原厂、显示、可控显示，TFT v607 原厂/彩蛋 |
| FZ330 | 36DC | 61358 原厂/显示，TFT v2.5.15 |
| Fz3 110 | 36DB | v14.1.11 原厂/显示，TFT v607 |
| Mmax2 110P | 1RDA、1RDF | v6.4.1 原厂/显示 |
| MMax110MK2 | 2VDA | 仅原厂恢复 |
| MZ MIX 25 | 2PDE、2PDD | v3.1.5 原厂/显示 |
| F2z 110 | 手选 | v865 原厂/兼容恢复/显示、TFT v342 临时固件 |
| F2z 110 Max | 0KDK | 2401 原厂/显示，无 TFT |
| Cz90 | 0MDA | v1323 原厂/显示 |
| NZMIX | 手选 | v3.18 原厂与 v3.14 显示 |
| F90M / 老款 FZMix | 手选 | 仅 v2.5.11 第三方显示包，无原厂 |

`2PDA` 对应两个车型，需手选。车名不证明板卡适配。已知文件的摘要只用于识别内容，自定义文件没有普适的板卡适配判据。未提供原厂包的车型没有相应回滚能力。

## 构建、签名与使用

1. 本机 Xcode 27.2。工程文件由 `project.yml` 通过 XcodeGen 生成（仓库内不跟踪 `.xcodeproj`），首次拉取后在根目录执行 `xcodegen generate` 生成 `NinebotDebug.xcodeproj`。打开工程，选择 `NinebotDebug` 目标的「签名与功能」，选择自己的开发团队并使用独立应用标识。Wi-Fi 高速刷写需要具备「热点配置」能力的付费开发者描述文件，保留 `App/Ninebot.entitlements` 内的 `com.apple.developer.networking.HotspotConfiguration`；如仅使用免费 Apple ID（7 天签名）通过蓝牙调试与刷写，可临时移除 `CODE_SIGN_ENTITLEMENTS`（`App/Info.plist` 中的 `bluetooth-central` 后台模式在免费账号下可用）。
2. 真机调试可选择已信任的 iPhone 直接运行。导出分发包可在 Xcode 归档后选择与设备及证书相符的分发方式。重签现成 IPA 时必须匹配应用标识、证书、设备和热点权限；缺少热点能力时 Wi-Fi 不能作为已验证功能。
3. 启动后同意说明，扫描车辆，按车型和序列号确认设备。如未找到可查看「全部设备」，或在固件页「运行记录」查看 `[SCAN] raw=… unique=… named=…` 诊断日志。点击「配对认证」，60 秒内用车辆实体按键确认；下次车辆和手机均有密钥时可直接认证。不要分享密钥或热点口令。
4. 首次接车只验证身份和只读诊断。灯光需匹配固件，功率原始值未标定为瓦。写入前核对方案、目标板、文件摘要及来源。保持停车、供电、前台运行。Wi-Fi 需要允许连接车机热点和本地网络。设备校验通过及发送重启并不证明设备已正常启动，重连后仍需核对显示和版本。

在工程根目录执行 `./scripts/make-unsigned-ipa.sh` 即可一键生成未签名包（也可手动执行以下命令）：

```sh
rtk proxy xcodebuild -project NinebotDebug.xcodeproj -scheme NinebotDebug -configuration Release -destination 'generic/platform=iOS' -derivedDataPath .work/Release CODE_SIGNING_ALLOWED=NO build
rtk proxy mkdir -p .work/包/Payload 交付
rtk proxy ditto .work/Release/Build/Products/Release-iphoneos/NinebotDebug.app .work/包/Payload/NinebotDebug.app
rtk proxy ditto -c -k --norsrc --keepParent .work/包/Payload 交付/九号调试-2.8.7-iOS-未签名.ipa
```

## 继续开发与验收

- 模拟器不等于可连接的车辆，不能用模拟器截图替代真机验证。上游 `VehicleHandshakeActivity.java`、`VehicleBleClient.java`、`TftWifiOtaClient.java` 是主要对照文件。Android 未在主界面暴露的旧协议已放在兼容工具中。
- 在具备恢复条件的测试板逐项核对 DIS、TFT 蓝牙和热点写入、窗口重传、断点、重启和原厂恢复；分别记录设备前缀、板卡版本、固件摘要、传输方式、结果及失败阶段。未经实测的型号保留待验状态。

## 构建与验证记录（2026-12-14）

- **代码修复**：
  - `App/Ninebot.swift`：`Theme.background` 由 `static let` 改为计算属性 `static var background: some View`，解决 Release 编译报不透明返回类型错误。
  - `App/Hotspot.swift`：读取 `0xEF` 失败或全零时回退默认网关 `192.168.1.1`，连接热点后增加 350 ms 稳定等待与 3 次 TCP 连接重试，并对齐上游响应帧校验。
  - `App/IAP.swift`：Wi-Fi TFT 握手返回的应答窗口为 0 或超过 255 时回退默认 128 窗口。
  - `App/Library.swift`：最终确认写入改为在「核对固件」弹窗 `onDismiss` 后触发全屏进度页，避免 sheet 与 `fullScreenCover` 并发展示冲突。
  - `App/Radio.swift`、`App/Info.plist`、`scripts/make-unsigned-ipa.sh`：吸收旧仓库真机蓝牙经验，补充 `UIBackgroundModes: bluetooth-central`、过滤无效 RSSI（`127`/`0`）、放宽 12–16 位已知前缀过滤、输出 `[SCAN]` 扫描诊断日志，并提供一键未签名 IPA 打包脚本。
- **单元测试（`NinebotTests`，iPhone 17 Pro / iOS 26.5 模拟器）**：25/25 通过（`Tests/ProtocolTests.swift`、`Tests/IAPAndHotspotTests.swift`），覆盖上游 Java `Encryption2` 固定向量与篡改拒绝、分片粘包重组、灯效/功率采样/峰值规则网格、31 个内置固件（23,147,104 字节）SHA-256 与目标板校验、禁用摘要列表、DIS 128B/224B 扇区对齐、TFT Wi-Fi 窗口/续传/重传/回退、校验失败不发送重启指令、设备主动拒绝、车机热点帧与 IP 解析、旧版油门校准及双确认期间断线保护。
- **模拟器 UI 测试（`NinebotUITests`，iPhone 17 Pro / iOS 26.5 模拟器）**：1/1 通过（`UITests/FlowUITests.swift`），验证冷启动免责声明（退出调试→重新阅读→同意）、线上 `version.json` 公告 5 秒倒计时关闭、三页导航、模拟器蓝牙不可用提示、未认证固件核对弹窗按钮锁定、切换车型方案（MZMIX2024 → MZ3 30）、贡献人员与关于页，以及切回主屏幕后台恢复状态。
- **未签名 Release 产物**：`交付/九号调试-2.8.7-iOS-未签名.ipa`（约 25 MB，arm64，`CFBundleIdentifier=com.yaozhenxiang.ninebotdebug.ios`，版本 `2.8.7 (79)`，内置 31 个 `.bin`、`catalog.json`、`LICENSE`、`Assets.car` 及蓝牙/本地网络权限与 `bluetooth-central` 后台模式）。SHA-256：`f213eb18b9b075dad160d5baee44b2e0d008eb49981d78a7b2e06724aeeb6c3c`。
- **仍待真机与实车验收**：真机签名安装、实车蓝牙扫描与实体按键配对、钥匙串直连、车机 Wi-Fi 热点接入、实车灯效/诊断与真实板卡 DIS/TFT 刷写和原厂恢复。
