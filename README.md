# NinebotDebug iOS

九号（Ninebot）车辆仪表调试工具的 iOS 移植版，对应 Android 工程 NinebotDebug。

核心能力两块：

- **Encryption2 认证** —— 复刻 Android 端的九号 BLE 认证流程，与本机车辆/仪表建链。
- **DIS / TFT 固件写入** —— 读取固件包、按协议分片写入仪表，覆盖 DIS 与 TFT 两种仪表方案。

> 本工程只做客户端，不含任何账号、云端或遥测逻辑；固件包随 app 打包，离线可用。

## 生成工程

工程文件由 [XcodeGen](https://github.com/yonaskolb/XcodeGen) 从 `project.yml` 生成，`.xcodeproj` 不入库。

```bash
brew install xcodegen      # 已装可跳过，本工程用 2.49.0
xcodegen generate
```

执行后在仓库根目录得到 `NinebotDebug.xcodeproj`。

## 直接出一个未签名 ipa 自己签

不想动 Xcode 的话，一条命令产出 `NinebotDebug-unsigned.ipa`：

```bash
./scripts/make-unsigned-ipa.sh          # Release，默认
./scripts/make-unsigned-ipa.sh Debug    # 需要日志调试时
```

脚本做的事：跑 `xcodegen`、用 `CODE_SIGNING_ALLOWED=NO` 编 arm64 真机包、去掉包里残留的 `_CodeSignature`、压成 `Payload/` 结构的 ipa。产物没有任何签名，交给 Sideloadly / AltStore / iOS App Signer 用你自己的 Apple ID 签完再装。

## 自签名安装到 iPhone

1. 打开 `NinebotDebug.xcodeproj`。
2. 选中 `NinebotDebug` target → **Signing & Capabilities**：
   - 勾选 **Automatically manage signing**；
   - **Team** 选自己的开发者账号（没有就先用 Apple ID 登录 Xcode 添加）；
   - 把 **Bundle Identifier** 改成唯一的，例如 `com.yourname.ninebotdebug`——默认的 `com.evwd.ninebotdebug` 已被占用，直接跑会报签名冲突。
3. 用数据线连上 iPhone（需在手机上点“信任此电脑”），在 Xcode 顶部的运行目标里选中这台真机。
4. Run（⌘R）。

按上面步骤即可装进手机，无需付费开发者账号。

走未签名 ipa 那条路时，Sideloadly / AltStore 会让你填 Apple ID 和新的 Bundle Identifier，效果一样。

### 免费账号的限制

- 签名 **7 天** 后失效，过期后需要重新 Run 一次；
- 首次运行若提示“不受信任的开发者”，到 **设置 > 通用 > VPN与设备管理** 里信任对应证书；
- 免费账号无法使用 Push、App Groups 等 capability；本 app 只声明了 `bluetooth-central` 后台模式（写入过程中切到后台不中断），不需要其他 capability。
- 首次启动时系统会弹蓝牙授权，拒绝后只能在 **设置 > 九号调试** 里重新打开。

## 扫不到 / 连不上车辆时

打开界面底部的「运行记录」，以 `[SCAN]` 开头的行会给出判定依据：

| 记录 | 含义 |
| --- | --- |
| `scan start state=poweredOn` | 蓝牙已就绪，扫描已经开始 |
| `scan done raw=0` | 射频没收到任何广播：距离、车辆是否通电、蓝牙是否开着 |
| `scan done raw=N named=0` | 收到了广播但没有车型名称。Encryption2 的初始密钥由广播名派生，这类设备无法连接 |
| `names=…` | 实际收到的名字。车型表按 SN 前四位匹配，查不到就会被拒 |
| `strict filter empty, relaxed matched N` | Android 原版规则要求 15 字符名，真实车辆是 14 字符；已自动放宽 |
| `central state=…` | CoreBluetooth 状态，`unauthorized` 表示权限被拒 |

`raw=0` 时问题在射频侧；`raw>0` 时把 `names=` 与 `rejected=` 两行发出来就能判断是不是车型表缺条目。

## 必须使用真机测试

**模拟器没有蓝牙**，BLE 扫描/连接/写入全部不可用。所有与车辆相关的功能只能在 iPhone 真机上验证；模拟器仅用于看界面和跑通编译。

## 免责声明

```
本工具用于个人设备调试与固件维护。固件写入可能导致仪表失效、车辆不可用或失去保修。
写入前请确认车辆型号、仪表方案和固件版本完全匹配。标注为“第三方用户上传固件”的文件由使用者自行确认来源、完整性和适用性。因选错型号或写入不匹配固件造成的后果，由使用者自行承担。
```

## 结构说明

```
NinebotDebug/
├── AppDelegate.swift        app 入口，仅负责把场景交给 SceneDelegate
├── SceneDelegate.swift      创建窗口与导航栈，启动页结束后切到握手页
├── Info.plist               蓝牙权限文案、竖屏、暗色、启动屏
├── Assets.xcassets          AppIcon 与启动页 logo
├── BLE/                     蓝牙层
├── Crypto/                  九号 Encryption2 认证与加解密
├── Firmware/                固件目录与随包资源
└── UI/                      全部界面
```

- **Crypto/** —— `NinebotEncryption2`：九号 Encryption2 认证协议的密钥派生与报文加解密，是能与车辆通信的前提。
- **BLE/** —— `VehicleBleClient` 负责扫描、连接、特征值收发与分片写入；`PairingKeyStore` 保存配对密钥；`VehicleModelCatalog` 维护车型与仪表方案的对应关系。
- **Firmware/** —— `FirmwareLibrary` 描述可写入的固件条目并从 bundle 根目录加载对应的 `.bin`；13 个 `.bin` 以资源形式打进 app，运行时通过 `Bundle.main.url(forResource:withExtension:)` 读取。
- **UI/** —— `SplashViewController` 启动动画、`Theme` 配色与字体常量，以及握手/写入等业务界面；界面全部用代码构建，不使用 storyboard 或 xib。

## 许可

见 [LICENSE](LICENSE)。
