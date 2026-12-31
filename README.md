# SkipAdTweak（方案 2：通用开屏广告自动跳过插件）

一个类似安卓「李跳跳」思路的 iOS 通用开屏广告跳过 Tweak（Theos / Logos 工程）。

## 工作原理
1. 在目标 App 启动（`UIApplicationDidFinishLaunchingNotification`）或从后台回到前台时，启动一个仅持续 **8 秒**、间隔 **0.15 秒** 的轻量扫描器；
2. 从 `windowLevel` 最高的窗口开始逆序扫描视图层级，查找满足以下条件的「跳过」元素：
   - 类型为 `UIButton` 或 `UILabel`；
   - 文本长度 ≤ 12，且包含 `跳过` 或 `Skip`（兼容 `跳过 3s`、`3 跳过`、`跳过广告` 等）；
   - 尺寸合理且位于屏幕顶部或底部区域（避免误点页面中间的正文）。
3. 模拟触发点击：
   - `UIControl` / `UIButton` 直接调用 `sendActionsForControlEvents:UIControlEventTouchUpInside`；
   - 带点击手势的 `UILabel` / `UIView` 读取其 `UITapGestureRecognizer` 的目标并触发回调。
4. 触发后冷却 1.5 秒，每次冷/热启动最多触发 2 次，超时自动停止定时器。

## 文件说明
- `Tweak.x`：核心逻辑（视图扫描 + 点击触发 + 调度）
- `Makefile`：Theos 编译配置（支持 `arm64` / `arm64e`）
- `control`：越狱 `.deb` 包元信息
- `SkipAdTweak.plist`：注入过滤配置（越狱用）
- `.github/workflows/build.yml`：GitHub Actions 云端 macOS 自动编译脚本

## 编译方式（你是 Windows，推荐方式 1）

### 方式 1：GitHub Actions 云端编译（最省事）
1. 将本目录推送到你的 GitHub 仓库（私有/公开均可）；
2. 进入仓库 **Actions** 页面，等待 `Build SkipAdTweak` 运行完成；
3. 在 Artifacts 里下载 `SkipAdTweak-iOS`，里面包含：
   - `*.deb`（越狱安装用）
   - `SkipAdTweak.dylib`（免越狱 IPA 注入用）

### 方式 2：macOS 本地编译
```bash
# 已安装 Theos 前提下
make package THEOS_PACKAGE_SCHEME=rootless FINALPACKAGE=1
```

## 安装与注入方式

### A. 越狱设备（Dopamine / palera1n 等 rootless 越狱）
- 将生成的 `.deb` 传到手机，使用 Sileo / Filza 安装并注销（Respring）即可生效。
- 如需排查某 App 为什么没跳过，可在控制台过滤日志关键字 `[SkipAdTweak]`。

### B. 免越狱设备（TrollStore 巨魔 / 自签名注入单个 IPA）
- 将 `SkipAdTweak.dylib` 注入目标 App 的解密 `.ipa`（可用 Sideloadly 的 *Inject Dylibs*、爱思/轻松签、或 `insert_dylib` + 重签工具）；
- 重新签名并安装该 App。

## 注意事项与后续优化
- 通用文本扫描方案对 **图片型跳过按钮**（无文字的 `UIImageView`）或 **自绘/Canvas 按钮** 无效；
- 遇到特定 App 无法跳过时，可查看 `[SkipAdTweak]` 日志或用 FLEX / Reveal 查看开屏控制器类名，再在 `Tweak.x` 中增加针对性的 `%hook`（例如直接调用该广告 SDK 的 `dismiss` / `skip` 方法）。
