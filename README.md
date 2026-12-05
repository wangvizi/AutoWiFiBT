# AutoWiFiBT

iOS 15 / 16 **rootless 越狱** deb 插件：连接指定蓝牙设备时自动打开 WiFi，断开后自动关闭 WiFi，带设置面板。

## 功能

- 目标蓝牙设备连接 → 延迟 0.5 秒打开 WiFi（避免与蓝牙建连冲突）
- 目标设备断开 → 关闭 WiFi，或恢复连接前的原始状态
- 支持「仅对指定设备生效」：按设备名称 / MAC 地址模糊匹配
- 设置面板可一键列出当前已连接的蓝牙设备并选中，无需手查 MAC
- 修改设置通过 Darwin 通知即时生效，无需 respring
- 注入 SpringBoard，锁屏 / 解锁均生效
- **零第三方依赖**（不需要 Cephei），只用 mobilesubstrate + preferenceloader

## 目录结构

```
AutoWiFiBT/
├── .github/workflows/build.yml    # GitHub Actions 自动编译配置
├── Makefile / control             # Theos 编译与 deb 包信息
├── AutoWiFiBT.plist               # 过滤器：注入 SpringBoard
├── Tweak.xm                       # 核心 hook 代码
├── build.sh                       # 本地一键打包脚本
└── AutoWiFiBTPrefs/               # 设置面板
    ├── Makefile / RootListController.[hm]
    └── Resources/ (Root.plist + icon.png)
```

## 已编译好的 deb

仓库 https://github.com/wangvizi/AutoWiFiBT 的 GitHub Actions 已成功编译出正式版 deb：
- 打开仓库 **Actions** 页 → 最新绿色成功那次运行 → 底部 **Artifacts** → 下载 `AutoWiFiBT-deb`，解压得 `AutoWiFiBT.deb`。
- 本地副本：`/workspace/AutoWiFiBT_1.0.6_iphoneos-arm64.deb`（v1.0.6，当前版本）

## 版本历史

- **v1.0.6（修复目标设备输入，当前版本）**：v1.0.5 中「目标设备」行用的是 `PSTextFieldCell`，它在纯 plist 模式下不渲染输入框（需自定义 controller 配合），导致无法填写设备。改用系统原生的 `PSEditTextCell`（点击后进入编辑页，自动保存并发送 PostNotification），纯 plist 即可工作，无需代码。
- **v1.0.5（纯 plist 设置面板版）**：彻底解决设置面板闪退。v1.0.4 让 arm64e bundle 能加载了，但 arm64e slice 在 settings 进程执行时因 PAC 指针认证崩溃（与主 dylib 的安全模式同源），一点击进入就闪退。本版改用 **PreferenceLoader 纯 plist 方案**（Simple Approach）：把入口、标题、所有设置项写在一个 plist 里，由系统自带 `PSListController` 渲染，**完全不加载自定义 bundle 二进制、不执行任何自定义代码**，从根本上消除崩溃源。开关/文本框及 `PostNotification` 均为系统原生行为，与 tweak 侧 Darwin 通知对接，功能不变。代价：去掉了「一键列出已连接蓝牙设备」「清空目标设备」两个需要自定义代码的按钮，目标设备改为在文本框手动填写。
- **v1.0.4（设置面板 arm64e 修复版）**：修复 v1.0.3 设置面板打不开的问题。v1.0.3 为规避 SpringBoard 安全模式把全部二进制改成纯 arm64，但设置面板 bundle 由 arm64e 的 settings 进程 `dlopen` 加载，纯 arm64 会报 `incompatible architecture (have 'arm64', need 'arm64e')`。本版采用架构分离：主 tweak dylib 保持纯 arm64，设置面板 bundle 使用 arm64 + arm64e fat 二进制。但 arm64e slice 执行时 PAC 崩溃导致进入面板闪退，故被 v1.0.5 取代。
- **v1.0.3（arm64 单架构版）**：修复 v1.0.0~1.0.2 一直进安全模式的真正根因。dylib 之前同时编译了 `arm64` + `arm64e` 两个 slice，在 Dopamine 等 arm64e/rootless 环境里，arm64e slice 因指针认证(PAC)签名不匹配，SpringBoard 加载 dylib 时会直接崩溃——这与代码逻辑无关，所以连无 hook 的 1.0.2 也照崩。新版 **Makefile 改为 `ARCHS = arm64`，只产出单一 arm64 slice**，彻底规避该崩溃。
- v1.0.2（无 Hook 轮询版）：移除所有 `%hook`，改 GCD 定时器轮询蓝牙状态，诊断日志写入 `/var/jb/tmp/autowifibt.log`。
- v1.0.1（安全加固版）：加私有 API 存在性检查和 `@try/@catch`。
- v1.0.0：初始版本。

## 编译方式一：GitHub Actions（推荐，无需本机环境）

代码 push 到 GitHub 后，云端会自动编译并在 Actions 页面产出 deb 下载链接。

步骤：

1. 在 GitHub 新建一个仓库（如 `AutoWiFiBT`）。

2. 在本地把代码推上去（把 URL 换成你自己的）：
   ```bash
   cd AutoWiFiBT
   git init
   git add .
   git commit -m "initial"
   git branch -M main
   git remote add origin https://github.com/<你的用户名>/AutoWiFiBT.git
   git push -u origin main
   ```

3. 打开仓库的 **Actions** 标签页，等待 `Build AutoWiFiBT (.deb)` 工作流跑完（绿色对勾）。

4. 点击进入该次运行，页面底部 **Artifacts** 里有 `AutoWiFiBT-deb`，下载解压即得 `AutoWiFiBT.deb`。

> 工作流会自动安装 Theos + iOS 16.5 SDK 并编译。如需换 SDK 版本，改 `.github/workflows/build.yml` 里的 `v16.5` / `iPhoneOS16.5.sdk.tar.xz`。

## 编译方式二：本地 Theos

需要装了 Theos + iOS 16 SDK 的 Mac / Linux 主机：

```bash
cd AutoWiFiBT
./build.sh          # 自动检查环境 + 编译打包，产出 packages/*.deb
# 或
make package
```

## 安装方法

把 deb 传到手机（scp / 文件 App 均可），用 Sileo / Zebra 安装，或：

```bash
dpkg -i com.autowifibt.tweak_1.0.0_iphoneos-arm64.deb
```

安装后自动 respring，打开「设置」顶部的 **AutoWiFiBT** 配置。

## 使用说明

1. 打开「启用插件」。
2. 连上你的蓝牙设备（车机 / 耳机等）。
3. 设置 →「选择已连接的蓝牙设备…」→ 选中，地址自动填入。
   - 也可手动填设备名称或 MAC 地址的一部分（模糊匹配）。
4. 保持「仅对指定设备生效」开启，则只响应该设备；关闭则任意蓝牙设备都触发。
5. 想断开时恢复原状而非强制关闭，就打开「断开时恢复连接前的状态」。

## 常见问题

- **设置里找不到插件？** 确认 `preferenceloader` 已安装，然后 respring。
- **WiFi 没自动切换？** 插件运行时探测 `WiFiManager` / `SBWiFiManager` 的私有 `setWiFiEnabled:`。iOS 各版本私有接口有差异，可用 `class-dump` 核对，再调整 `Tweak.xm` 的 `awbtWiFiManager()`。Console 过滤 `[AutoWiFiBT]` 可看日志。
- **Actions 编译失败？** 点开工作流看报错日志；最常见是 SDK 版本或 Theos 下载问题。

## 说明

本项目仅用于个人学习与合法越狱设备调试，请遵守当地法律法规。修改系统私有 API 有不确定性，升级系统后可能需要重新适配。
