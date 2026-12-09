# MyXLF

基于 Flutter 的成绩查询与分析客户端。

## 安装

访问 **[myxlf.helloswx.top](https://myxlf.helloswx.top/)** 下载主页，或从 [GitHub Releases](https://github.com/xuanxuan1231/MyXLF/releases/latest)、[蓝奏云 (密码 5cfc)](https://wwasj.lanzouu.com/b01i5y6dji) 下载。Android 客户端支持应用内更新，更新源为 Cloudflare R2 上的 `manifest.json`（见 [docs/updates.md](docs/updates.md)）。下载主页的维护方式见 [docs/site.md](docs/site.md)。

## 本地开发

项目使用 [FVM](https://fvm.app/) 固定 Flutter 版本（见 `.fvmrc`）：

```bash
fvm install
fvm flutter pub get
fvm flutter run
```

常用命令：

```bash
fvm flutter analyze
fvm flutter test --exclude-tags e2e   # 单元测试（跳过需要真实服务器的 e2e）
fvm flutter test test/e2e_test.dart   # 手动运行端到端测试
```

## 界面适配

界面按 Material 3 的窗口尺寸分级自适应：

- 手机 / 窄窗口：M3E 悬浮底部导航，单列内容。
- 平板横屏 / 桌面（≥ 840dp）：改用侧边导航，首页筛选条横向排列。
- 宽桌面（≥ 1200dp）：侧边导航展开显示文字标签。
- 报告、账户等页面（≥ 1000dp）：自动拆分为双栏，滚动内容限制在可读宽度内。
- 成绩分析 / 学科分析的图表位于右栏；滚动时左栏保持固定，左栏内容过长时可在左栏内单独滚动。
- 图表按图片宽高比自动瀑布流排列：高图旁可堆叠多张矮图，特别宽的全景图独占一行。

桌面端同时启用鼠标拖动滚动、滚动条，并在各列表页提供 AppBar 刷新按钮。窗口缩放时只做布局重排、不重建整页内容；侧边导航展开 / 收起带过渡动画，且侧边栏完全收起后才会出现底部导航，两种导航不会同时显示。

未来学苑登录在 Android / iOS / macOS 上使用应用内 WebView；Windows / Linux 会打开独立的系统 WebView 登录窗口（Windows 为 WebView2，Linux 为 WebKitGTK），登录成功后自动回到应用。网页版暂不支持未来学苑应用内登录。

首页默认只展示搜索框和筛选按钮；搜索可即时匹配考试名称、科目、日期或报告版本，展开筛选后可按科目多选并选择学年 / 学期。结果数量与排序方式会随筛选实时更新，点击排序按钮即可在「最新在前 / 最早在前」之间切换；学年 / 学期仍由平台筛选，点击「查询」后生效。搜索、筛选与考试列表位于同一个滚动区域，整页一起滚动。

账号密码保存在系统安全存储中（Android Keystore / iOS Keychain / Linux libsecret），不会写入 `shared_preferences`。Linux 运行需要 `libsecret` 及可用的密钥环服务（GNOME Keyring / KWallet）；密钥环不可用时应用会提示重新登录，而不是把密码降级为明文保存。未来学苑登录窗口还需要 WebKitGTK 4.1（`libwebkit2gtk-4.1`）和 libsoup 3（`libsoup-3.0`），大多数 GNOME / KDE 桌面已默认安装。

## Web 版

```bash
fvm flutter build web --release
```

Web 版需要 HTTPS 部署，并且 API 必须同源（推荐反向代理）或由服务端开启 CORS——当前测试平台没有返回 `Access-Control-Allow-Origin`，直接跨域访问会被浏览器拦截。可用 `--dart-define=XLF_BASE_URL=https://your-host/tqweb` 指定构建时的平台地址。

Web 端的「保存到相册」会改为浏览器下载，「分享」优先使用 Web Share API；会话 Cookie 与证书校验交给浏览器处理。部署细节、Nginx 示例和已知限制见 **[docs/web.md](docs/web.md)**。

## 遥测与隐私

应用集成了 [PostHog](https://posthog.com) 匿名使用统计（装机量、活跃度、版本分布、登录成功率、崩溃与稳定性）与诊断日志，debug 构建默认关闭遥测，profile / release 通过事件属性 `app_env` 区分。首次启动会在登录页之前展示「可选访问信息收集」说明页（默认勾选，可取消），之后随时可在「账户 → 隐私与遥测」中退出或重新加入。「账户 → 帮助与反馈」还可以提交在线工单，并可选择附带诊断信息；报告解析异常时，可在报告页或「诊断日志 → 原始数据」中主动导出平台返回的原始 HTML。**不自动收集**账号、姓名、学校 / 班级、成绩与答卷内容等个人数据；诊断日志只记录错误类型、页面路径、耗时、响应大小与考试 / 试卷匿名编号等排查所需的元数据，并在上报前自动打码密码、令牌、Cookie、邮箱、手机号、身份证号与 URL 查询参数。详见 [docs/telemetry.md](docs/telemetry.md) 与 [docs/support.md](docs/support.md)。

## CI

[`.github/workflows/ci.yml`](.github/workflows/ci.yml) 在推送到 `main`、向 `main` 提交 PR 或手动触发时运行：

- `flutter analyze`
- `flutter test --exclude-tags e2e`

## 构建与发布 Release

`.github/workflows/release.yml` 将构建和发版分为两个阶段：先按选择构建平台产物，再根据开关决定是否创建 GitHub Release。

### 打标签发布

1. 更新 `pubspec.yaml` 中的 `version`（如 `1.2.3+4`）。
2. 提交并推送代码。
3. 创建并推送版本标签：

   ```bash
   git tag v1.2.3
   git push origin v1.2.3
   ```

标签推送会自动构建全部平台并创建 GitHub Release。工作流会：

1. 运行静态分析和单元测试（Android 任务）。
2. 构建 Release APK、AAB、IPA，以及 Windows ZIP、macOS APP ZIP 和 Linux TAR.GZ。
3. 生成更新清单并创建 GitHub Release（版本名取自标签去掉开头的 `v`），Release Notes 由 [git-cliff](https://git-cliff.org/) 根据提交历史生成，并附加以下文件：
   - `MyXLF-<version>-arm64-v8a.apk`、`MyXLF-<version>-armeabi-v7a.apk`、`MyXLF-<version>-x86_64.apk`：按 ABI 拆分的安装包（应用内更新优先使用，约 26MB）
   - `MyXLF-<version>.apk`：可直接安装的通用 APK（过渡期兼容旧客户端）
   - `MyXLF-<version>.aab`：用于 Google Play 上架
   - `MyXLF-<version>.ipa`：已签名的 iOS 安装包（配置 iOS 签名时）
   - `MyXLF-<version>-unsigned.ipa`：未签名 IPA（未配置 iOS 签名时），用户需自行重签侧载
   - `MyXLF-<version>-windows-x64.zip`：Windows x64 应用压缩包
   - `MyXLF-<version>-macos.zip`：macOS 应用压缩包
   - `MyXLF-<version>-linux-x64.tar.gz`：Linux x64 应用压缩包
   - `manifest.json`：多平台更新清单
   - `SHA256SUMS-<version>-{android,ios,windows,macos,linux}.txt`：校验文件
4. Release 创建后，只把 Android APK（通用包 + 按 ABI 拆分包）与更新清单上传到 Cloudflare R2；其他平台产物继续由 GitHub Release 托管。根路径的下载主页由独立 Worker 提供，不占用 R2 空间。

也可以进入 **Actions → Release → Run workflow** 手动触发；版本号留空时使用 `pubspec.yaml` 中的版本。手动触发时可设置：

- `publish_release`：关闭时只构建并上传 Actions Artifacts，不创建 GitHub Release；开启时在构建完成后创建 Release。
- `build_android`、`build_ios`、`build_windows`、`build_macos`、`build_linux`：分别控制是否构建对应平台。

手动发版时至少选择一个平台。桌面产物为未签名压缩包，下载后可直接解压运行；macOS 如需绕过 Gatekeeper 或发布到 App Store，仍需自行签名和公证。

### Release Notes

Release Notes 由 git-cliff 根据上一个版本标签到本次标签之间的提交生成，规则见 [`cliff.toml`](cliff.toml)：

- 提交信息建议遵循 [Conventional Commits](https://www.conventionalcommits.org/)，如 `feat: 新增成绩对比`、`fix: 修复登录失败`。
- `feat` / `fix` / `perf` / `refactor` / `docs` / `revert` 会分组展示，其余提交归入「其他改动」。
- 本地预览：

  ```bash
  git cliff --latest                  # 最新版本的 Release Notes
  git cliff --unreleased --tag v1.2.3 # 模拟下一个版本的 Release Notes
  ```

### 应用内更新（Cloudflare R2）

所有平台的客户端都不再调用 GitHub API，而是读取 R2 上的 `manifest.json` 检查更新。R2 只托管 **Android APK 和清单**，IPA / 桌面压缩包仍留在 GitHub Release：

- Android：发现新版本后可在应用内下载 APK，校验 `size` 与 `SHA-256` 后调起系统安装程序（首次需要允许「安装未知应用」）。
- iOS / Windows / macOS / Linux / Web：读取清单判断版本后，打开清单里的 GitHub Release 资产地址（没有时退回 `release_url`）。

R2 的端点、桶名和公开域名不是机密，已直接写在 [`.github/workflows/release.yml`](.github/workflows/release.yml) 顶部：

```yaml
R2_ENDPOINT: https://66c00241227771096180f53b021844f0.r2.cloudflarestorage.com
R2_BUCKET: myxlf
R2_PUBLIC_BASE_URL: https://myxlf.helloswx.top
```

只需要配置两个 GitHub Secrets：

| Secret | 说明 |
| --- | --- |
| `R2_ACCESS_KEY_ID` | R2 API 令牌的 Access Key ID |
| `R2_SECRET_ACCESS_KEY` | R2 API 令牌的 Secret Access Key |

客户端默认从 `https://myxlf.helloswx.top/manifest.json` 读取清单，可在 [`lib/config.dart`](lib/config.dart) 修改，或在构建时用 `--dart-define=XLF_UPDATE_MANIFEST_URL=...` 覆盖。清单格式、R2 创建步骤、CORS 与故障排查见 **[docs/updates.md](docs/updates.md)**。

### iOS 侧载

没有 Apple Developer Program 也可以发布 IPA：工作流会构建未签名的 `MyXLF-<version>-unsigned.ipa`。它不能直接安装，用户需要用 AltStore、SideStore、Sideloadly 或 Xcode 以自己的 Apple ID 重新签名后安装（免费 Apple ID 签名 7 天后过期）。

已签名 IPA 需要配置 Apple Distribution 证书和描述文件；详细步骤、侧载方法和常见问题见 **[docs/signing.md](docs/signing.md)**。

### 签名配置

详细步骤见 **[docs/signing.md](docs/signing.md)**，包括：

- 创建 Android keystore 并配置为 GitHub Secrets
- 创建 Apple Distribution 证书（`.p12`）和描述文件（`.mobileprovision`）
- 将证书 / 描述文件转为 Base64 并配置 iOS Secrets

未配置 Android 签名时会回退到 debug 签名；未配置 iOS 签名时会构建未签名 IPA（供侧载），不影响 Android 发布。iOS 构建运行在 `macos-latest`。

常用 Secrets：

| Secret | 用途 |
| --- | --- |
| `ANDROID_KEYSTORE_BASE64` | Android keystore 的 Base64 |
| `ANDROID_KEYSTORE_PASSWORD` | Android keystore 密码 |
| `ANDROID_KEY_ALIAS` | Android 密钥别名 |
| `ANDROID_KEY_PASSWORD` | Android 密钥密码 |
| `IOS_CERTIFICATE_BASE64` | iOS `.p12` 的 Base64 |
| `IOS_CERTIFICATE_PASSWORD` | iOS `.p12` 导出密码 |
| `IOS_PROVISIONING_PROFILE_BASE64` | iOS 描述文件的 Base64 |
| `IOS_PROVISIONING_PROFILE_SPECIFIER` | 描述文件的 Name |
| `IOS_TEAM_ID` | Apple Developer Team ID |

本地构建已签名 Android Release 时，将 [`android/key.properties.example`](android/key.properties.example) 复制为 `android/key.properties` 并填写。该文件已被 `.gitignore` 忽略。
