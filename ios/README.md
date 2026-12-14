# PictureManager (趣宝宝找图) — iOS Client

原生 iOS 16.0+ 客户端，完整对接仓库中的 `services/picture-api/server.mjs` 自托管图库后端。采用 **Swift 6 严格并发**、**零第三方依赖**（100% 苹果原生框架）架构，包含主 App 与轻量化自定义搜图键盘扩展。

---

## 目录结构

```text
ios/
├── project.yml                         # XcodeGen 工程描述（唯一工程真源）
├── .swiftlint.yml                      # 严格 SwiftLint 规则配置
├── Config/
│   ├── Base.xcconfig                   # Bundle ID、版本号 (1.13.0 / 43)、Swift 6 配置
│   ├── Debug.xcconfig
│   └── Release.xcconfig
├── Packages/PictureManagerCore/        # 纯 SwiftPM 静态库（0 第三方依赖）
│   ├── Package.swift
│   ├── Sources/PictureManagerCore/     # REST API、16 MiB 分片续传、ImageIO、dHash、9 图床、Keychain/账本
│   └── Tests/PictureManagerCoreTests/  # 离线单测 + 真实后端端到端集成测试
├── App/                                # 主 App（SwiftUI + UIKit 120Hz 混编）
│   ├── Info.plist / PictureManager.entitlements
│   ├── Assets.xcassets
│   └── Sources/
│       ├── App/                        # 入口、AppContainer、AppState、AppRouter、AppModalHost
│       ├── DesignSystem/               # Cupertino Dark Mode 主题与复用组件
│       ├── Services/                   # 图片缓存加载、后台同步调度、语音搜图、微信三通道、更新检测
│       └── Features/                   # Home / Gallery / Viewer / Sync / Settings
├── Extensions/Keyboard/                # 趣宝宝找图键盘扩展（纯 UIKit，严格控内存防 Jetsam）
├── Tests/                              # 主 App 单元测试（PictureManagerTests）
├── UITests/                            # 模拟器 UI 自动化测试（PictureManagerUITests）
├── scripts/
│   ├── generate_project.sh             # 重新生成 PictureManager.xcodeproj
│   ├── run_integration_tests.sh        # 拉起隔离本地 Node server.mjs 跑真实 HTTP 全链路闭环测试
│   └── build_ipa.sh                    # 0 证书无签名构建（及可选 --team 签名导出）.ipa
└── dist/                               # 本地打包产出目录（已在 .gitignore 忽略）
```

---

## 环境要求

- macOS + Xcode（支持 iOS 16.0+ SDK 与 Swift 6）
- [XcodeGen](https://github.com/yonaskolb/XcodeGen)：`brew install xcodegen`
- [SwiftLint](https://github.com/realm/SwiftLint)：`brew install swiftlint`
- Node.js 22+（用于本地拉起 `services/picture-api/server.mjs` 运行真实后端集成测试）

---

## 常用构建与测试命令

在仓库根目录执行：

```bash
# 1. 从 ios/project.yml 生成干净的 Xcode 工程
./ios/scripts/generate_project.sh

# 2. 严格静态代码检查（0 violations）
swiftlint lint --strict --config ios/.swiftlint.yml ios/

# 3. 运行 PictureManagerCore 离线单元测试（无需启动后端）
swift test --package-path ios/Packages/PictureManagerCore

# 4. 拉起本地隔离临时 Node 后端运行全链路真实 HTTP 集成测试
#    （覆盖账号/邀请码/图库分享/直传+缩略图预览+dhash/64KiB分片断点续传/搜图排序筛选/
#     中文空格快捷标签/私密图床外链确认与撤销/30天回收站/Staff只读403/Range 206流式校验）
./ios/scripts/run_integration_tests.sh

# 5. 运行 iOS 模拟器单元测试与 XCUITest
xcodebuild \
  -project ios/PictureManager.xcodeproj \
  -scheme PictureManager \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro' \
  CODE_SIGNING_ALLOWED=NO \
  test

# 6. 默认 0 证书无签名打包 arm64 Release .ipa（产出在 ios/dist/）
./ios/scripts/build_ipa.sh

# 7. 可选：使用 Apple 开发者团队 ID 签名归档并导出 .ipa
./ios/scripts/build_ipa.sh --team <YOUR_TEAM_ID> --export-method development
```

构建完成后会在 `ios/dist/` 生成：
- `PictureManager-iOS-v1.13.0-unsigned.ipa`
- `PictureManager-iOS-v1.13.0-unsigned.ipa.sha256`

可通过以下命令核验完整性：

```bash
(cd ios/dist && shasum -a 256 -c PictureManager-iOS-v1.13.0-unsigned.ipa.sha256)
```

---

## 真机安装指引

本工程产出的 `PictureManager-iOS-v1.13.0-unsigned.ipa` 为标准无签名 `arm64` 安装包（内置主 App 与 `PictureManagerKeyboard.appex` 键盘扩展），可通过以下任意方式安装至 iOS 16.0+ 真机：

### 1. TrollStore（推荐 · 永久免续签）
1. 将 `PictureManager-iOS-v1.13.0-unsigned.ipa` 隔空投送或导入至 iPhone「文件」App。
2. 用 **TrollStore** 打开该 `.ipa` 并点击 **Install**。
3. 无需 Apple ID 签名且永不过期，App Group、Keychain 与自定义搜图键盘扩展均开箱可用。

### 2. AltStore / SideStore（免费 Apple ID 7 天自动续签）
1. 在 iPhone 安装并配置好 AltStore 或 SideStore。
2. 将 `PictureManager-iOS-v1.13.0-unsigned.ipa` 导入 AltStore / SideStore 并点击安装。
3. 安装时若提示保留应用扩展（Extensions），建议选择保留以启用「趣宝宝找图键盘」；如遇免费账号 App ID 数量上限，可选择移除扩展仅安装主 App（主 App 内置完整「极速找图工作台」）。
4. 首次运行前需前往 **系统设置 → 通用 → VPN 与设备管理** 信任开发者证书。

### 3. Sideloadly（macOS / Windows 电脑端一键自签）
1. 在电脑端打开 Sideloadly 并通过 USB 或 Wi-Fi 连接 iPhone。
2. 拖入 `PictureManager-iOS-v1.13.0-unsigned.ipa`，输入 Apple ID 后点击 **Start**。
3. 如使用免费个人账号重签导致 App Group Keychain 无法共享，App 内置 `-34018` 安全降级保护，主 App 仍可完整登录与正常使用，并在「设置」页给出友好提示。

### 4. Xcode 直接源码编译运行
1. 运行 `./ios/scripts/generate_project.sh`，使用 Xcode 打开 `ios/PictureManager.xcodeproj`。
2. 在 `ios/Config/Base.xcconfig` 将 `PM_BUNDLE_ID` 修改为你的唯一反向域名标识（同步更新 `App/PictureManager.entitlements` 与 `Extensions/Keyboard/Keyboard.entitlements` 中的 App Group ID）。
3. 在 `PictureManager` 与 `PictureManagerKeyboard` 两个 Target 的 **Signing & Capabilities** 选择你的 Apple Development Team。
4. 连接 iPhone 后点击 **Run (⌘R)** 即可安装调试。

---

## 首次使用配置

1. **连接自托管服务器**：打开 App 后进入「设置」，填写你的后端服务地址（例如 `http://192.168.1.100:8088` 或个人反代 HTTPS 域名），使用邮箱账号登录、邀请码注册或管理员/只读口令连接。
2. **授予相册与语音权限**：在「首页 → 系统权限与就绪状态」中按需开启「相册完全访问」（用于本地无损同步与原图保存）及「麦克风与语音识别」（用于语音搜图）。
3. **启用微信内自定义搜图键盘（可选）**：前往 **系统设置 → 通用 → 键盘 → 键盘 → 添加新键盘 → 趣宝宝找图**，随后点进该键盘开启 **允许完全访问**（用于访问网络图库与复制图片到剪贴板；扩展严禁在后台静默读取剪贴板，仅在用户主动点击「📋 粘贴搜图」时读取）。
