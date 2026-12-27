# 全民电视 iOS 版

安卓版（`QuanMinTV-v1.6.apk`）的 iOS 对应版本。597 个频道、49 个分组，与安卓版同一份数据。

功能：全屏播放 / 点屏幕弹出菜单 / 上一台下一台 / 频道列表切台 / 暂停 / 横竖屏手动切换 / 粘贴 m3u 加自定义源 / 退出 / 断流自动换备用线路。

---

## 先明确一件事

iOS 的 App 必须先用 macOS 编译成 arm64 二进制，再签名才能运行。这两步里：

- **编译**：只能在 macOS 上做（Windows 没有 iOS SDK）。所以本工程配好了云端编译流水线，用苹果的云机器代劳。
- **签名**：可以有好几种办法，见下表。

流水线会一次产出两个文件：

| 产物 | 用途 |
|---|---|
| `QuanMinTV-trollstore.ipa` | 已做 ad-hoc 签名，**TrollStore 可直接安装，不需要 Apple ID** |
| `QuanMinTV-unsigned.ipa` | 未签名，用 Sideloadly / AltStore 自签，或交给企业签名服务 |

---

## 五种拿到可安装 App 的办法

### 1. TrollStore（唯一真正"不用签名"的路）

TrollStore 利用系统漏洞安装 ad-hoc 签名的 App，绕过证书校验。**先确认你的 iPhone 在支持范围**：

| iOS 版本 | 是否支持 |
|---|---|
| 14.0 – 16.6.1 | 支持 |
| 16.7 RC（20H18） | 支持 |
| 17.0 | 支持 |
| 其他版本（15.6 以下的某些、16.7 正式版、17.0.1 以上） | 不支持 |

查看方法：设置 → 通用 → 关于本机 → 软件版本。

支持的话：装 TrollStore → 把 `QuanMinTV-trollstore.ipa` 传进手机 → TrollStore 里点开安装。永久有效，不续签。

### 2. 自签安装（Sideloadly / AltStore，Windows 就能做）

用 `QuanMinTV-unsigned.ipa`：

1. 电脑装 **Sideloadly**（sideloadly.io，免费）
2. iPhone 连电脑，ipa 拖进去，Apple ID 填自己的，点 Start
3. 手机输入密码 → 装好 → 设置 → 通用 → VPN与设备管理 → 信任一次

免费账号限制：7 天失效、最多 3 个自签 App。到期重连电脑再点一次 Start 续签。买 Apple Developer（$99/年）可管一年。

### 3. 找企业签名（花钱省事）

把 `QuanMinTV-unsigned.ipa` 发给代签商（淘宝/闲鱼搜"IPA 企业签名"），几十块，他们用自己的企业证书签好给你，直接装。缺点是证书可能被苹果封，封了要重签。

### 4. 借一台 Mac / 租云 Mac

找朋友的 Mac，或者 MacInCloud、MacStadium 这类云 Mac（约 $1/小时）：

```bash
brew install xcodegen
cd ios && xcodegen generate && open QuanMinTV.xcodeproj
```

Xcode 里 Signing & Capabilities 选你的 Apple ID，连上 iPhone 直接跑，一步到位。

### 5. 不用自己的 App，直接看

装个 **GSE Smart IPTV**（App Store 免费），导入随工程一起给你的 `全民电视-频道列表.m3u`，597 个台立刻能看。零成本、零折腾。

---

## 云端编译怎么跑（对应办法 1、2、3）

1. 注册 GitHub 账号（免费），新建一个**私有**仓库
2. 把本文件夹**所有内容**传上去，`.github` 这个隐藏文件夹必须一起传（流水线在里面）
3. 自动开始编译，点仓库顶部 **Actions** 看进度，5–10 分钟
4. 完成后在页面底部 **Artifacts** 下载 `QuanMinTV-ipa`，解压得到两个 ipa

> Actions 没自动跑就手动触发：Actions → 左侧 `build-ipa` → 右侧 `Run workflow`。

---

## 想自己改

| 文件 | 作用 |
|---|---|
| `Sources/QuanMinTVApp.swift` | 全部代码：数据加载、播放器、界面、自定义源 |
| `Resources/channels.json` | 频道数据（和安卓版完全一致，换源只需替换这个文件） |
| `Info.plist` | 已打开 http 明文访问权限（很多直播源是 http，不开就全黑屏） |
| `project.yml` | Xcode 工程配置（xcodegen 用它生成 .xcodeproj） |
| `.github/workflows/build.yml` | 云端编译流水线，含 ad-hoc 签名步骤 |

要更新频道，把新的 `channels.json` 覆盖 `Resources/channels.json` 重新编译即可。

---

## 可能遇到的情况

- **编译报错**：这份工程是在 Windows 上写的，我这边没有 Xcode 无法预编译验证，个别语法或 API 可能要你贴报错给我，我改一版
- **某些台黑屏**：多数是国内源的 http 限制或线路失效，App 会自动尝试备用线路；频道列表里带「N线」标记的台有多条线路
- **TrollStore 装不上**：先核对 iOS 版本是否在支持范围，不支持的版本只能走签名
- **完全不显示画面**：检查 `Info.plist` 里 `NSAllowsArbitraryLoads` 有没有被签名工具改掉

