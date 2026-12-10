# 下载主页

`site/` 是发布在 `https://myxlf.helloswx.top/` 的静态下载主页。页面、样式、脚本和图标都打包进 Worker，**不占用 R2 对象空间**；R2 只继续托管 APK 和 `manifest.json`。

页面没有外部 CDN 依赖：字体使用系统字体，图标以 data URI 内嵌，运行时只额外读取同一域名下的 `manifest.json`。

## 文件

| 文件 | 用途 |
| --- | --- |
| `site/index.html` | 主页源码，内联 CSS / JS / 图标，不请求第三方资源 |
| `site/worker.js` | 把 `index.html` 作为文本导入并返回；只处理根路径 `/` |
| `site/wrangler.toml` | Worker 配置，包含 HTML 文本导入规则与根路由 |

R2 根目录仍然只有：

```text
myxlf/
├── manifest.json     # 客户端更新清单
└── releases/         # Android APK
```

## 页面行为

- 打开页面后请求 `manifest.json?t=<时间戳>`，显示最新稳定版版本号、发布日期和安装包大小。
- 根据浏览器信息识别当前系统：Android、iOS / iPadOS、Windows、macOS、Linux；识别失败时显示全部平台供手动选择。
- 主下载按钮按系统指向对应安装包：Android 为 APK、iOS 为 IPA、Windows / macOS 为 ZIP、Linux 为 TAR.GZ。桌面端和 iOS 包由 GitHub Release 托管，Android APK 由 R2 托管。
- Android 设备优先通过 `navigator.userAgentData.getHighEntropyValues(["architecture", "bitness"])` 探测 CPU 架构，失败时回退到 UA 字符串；识别到 `arm64-v8a`、`armeabi-v7a` 或 `x86_64` 时，主下载按钮直接指向对应的拆分 APK。
- 无法识别 Android 架构时使用通用 APK；如果清单里没有通用包，则回退到 arm64-v8a，并在页面上提示。
- 「选择其他 CPU 架构」只在 Android 设备上显示，列出 `platforms.android.abis` 中的全部安装包，并标记推荐项。
- 桌面端也会读取架构，用于提示兼容性：Apple 芯片 Mac 需要 Rosetta，Windows ARM 依赖系统仿真，Linux ARM / 32 位系统可能无法运行 x64 构建。
- 更新日志直接渲染清单里的 `release_notes`，支持标题、列表、粗体、行内代码和链接；不引入 Markdown 第三方库。
- 「全部平台」列出清单里的所有平台，并给当前设备对应的行标记「本机」；清单缺少该平台时显示「未发布」。
- 清单读取失败时，下载按钮回退到 GitHub Releases，页面仍可正常浏览。

## 根路径映射

R2 公开桶不会自动把 `/` 映射到 `index.html`，直接访问根路径会返回 404。因此用一个小 Worker 接管根路径：

- 路由只匹配 `myxlf.helloswx.top/`，不影响 `/manifest.json`、`/releases/...` 等路径。
- Worker 没有 R2 读写绑定，只返回打包进来的 HTML。
- 页面内容随 Worker 版本发布，响应头附带安全策略和 5 分钟缓存。

## 本地预览

```bash
wrangler dev --config site/wrangler.toml
```

本地没有 `manifest.json` 时，页面会自动回退到 GitHub Release 链接；线上部署后会读取 R2 上的真实清单。

## 部署

首次部署和以后每次修改页面都执行：

```bash
wrangler deploy --config site/wrangler.toml
```

部署后检查：

```bash
curl -fsSI https://myxlf.helloswx.top/
curl -fsSL https://myxlf.helloswx.top/manifest.json | jq -r '.version'
```

## 更新时机

- **发版不需要重新部署主页**。主页打开时读取根目录最新的 `manifest.json`，版本号、下载地址和发布日志都会自动变化。
- 只有修改 `site/index.html`、`site/worker.js` 或 `site/wrangler.toml` 时，才需要重新执行 `wrangler deploy`。
- `release.yml` 不涉及主页；它只负责 APK 与 `manifest.json` 的发布。
