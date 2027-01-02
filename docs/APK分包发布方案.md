# APK 分包发布方案（Split APK by ABI）

> 状态：**方案已定、暂未实施**（当前仍发布通用 APK，v1.3.0+71）。
> 目的：把安卓安装包从约 61 MiB 降到约 29 MiB（arm64 单包），同时记录实测数据、影响面、实施清单与回滚办法，后期直接照此施工。
> 记录日期：2027-01-02 · 适用工程：`prompt_vault`（Flutter 3.50.4，release 构建）。

---

## 1. 现状与实测数据（v1.3.0+71）

产物：`prompt-vault-1.3.0+71.apk` = **64,233,101 B（≈61.3 MiB）**。
解包实测：1366 个条目，未压缩 79.2 MB，压缩后 60.9 MiB。

| 组成 | 未压缩 | 占 APK（压缩后） | 说明 |
|---|---:|---:|---|
| `lib/arm64-v8a/` | 17.46 MB | 17.46 MB | `libflutter.so` 10.82 + `libapp.so` 6.50 + 2 个小 so |
| `lib/armeabi-v7a/` | 15.34 MB | 15.34 MB | `libflutter.so` 8.07 + `libapp.so` 7.19 |
| `lib/x86_64/` | 18.70 MB | 18.70 MB | `libflutter.so` 11.89 + `libapp.so` 6.69（真机基本用不到） |
| **三套 so 合计** | **51.50 MB** | **51.50 MB（≈80%）** | Android 原生库要求页对齐、不压缩存放（zip 里 stored），压缩 APK 省不掉 |
| `assets/corpus/`（988 个） | 25.89 MB | 8.48 MB | 987 条提示词 + manifest；文本 deflate 约 1/3 |
| `classes.dex` | 0.84 MB | 0.39 MB | Kotlin（安装器/分享/导出）+ Flutter 嵌入层 |
| 新闻 feed / 图标 / 着色器 / 其它 | ≈0.6 MB | ≈0.3 MB | 字体 0.01 MB（中文走系统字体，未打包字体文件） |

结论：

- **大在 Flutter 引擎 × 3 个 CPU 架构**（`libflutter.so` 是引擎，`libapp.so` 是 Dart AOT 快照：框架 + 业务代码 + 12 种语言本地化），与提示词数量关系不大；所以从第一个版本起就在 60 MB 上下。
- **`AAB`（63.58 MB）同样带全部 ABI**，只是上架 Google Play 后由商店按设备下发对应 split；直接装手机用的是 APK，所以看到的是整包。
- 增长很慢：`+63` 62,760,222 B → `+71` 64,233,101 B（+1.47 MB），引擎那 51.5 MB 不变，增量≈语料（867→987 条，原始 22.3→25.4 MB，压缩后约 +1.2 MB）+ 少量新代码。以后每加几百条纯文本提示词，包大约只涨 1 MB 左右。

## 2. 目标形态（按 ABI 分包）

CI 改用 `flutter build apk --release --split-per-abi`，一次产出三个只含单一 ABI 的 APK：

| 包 | 预期体积（按 +71 实测推算） | 给谁 |
|---|---:|---|
| `prompt-vault-<ver>-arm64-v8a.apk` | **≈30.2 MB** | 2018 年以后几乎所有安卓手机（99%+） |
| `prompt-vault-<ver>-armeabi-v7a.apk` | ≈28.1 MB | 老 32 位机 / 部分低端老系统 |
| `prompt-vault-<ver>-x86_64.apk` | ≈31.4 MB | 模拟器、极少数 Intel 平板（可考虑不对外发） |
| `prompt-vault-<ver>.aab` | 63.6 MB（不变） | Google Play 上架（商店自动按设备发 split） |
| `prompt-vault-<ver>.ipa` | ≈17.3 MB（不变） | iOS 未签名包 |

三个包的**代码、语料、版本号完全同源**，只是各自只带一个 ABI 的 `libflutter.so` / `libapp.so`；功能、界面、性能、内存无差别，安装占用约减半。

## 3. 影响面（要提前知道的）

### 3.1 用户下载：必须选对架构
- 选错包的系统报错是「应用未安装 / 与设备不兼容」（`INSTALL_FAILED_NO_MATCHING_ABIS`）；Android 不会自动挑。
- 所以 Release 文件名必须带架构，Release 说明写一句：「绝大多数手机装 **arm64-v8a**；老机装 armeabi-v7a；x86_64 仅模拟器」。
- 可选：同时保留一个通用包（`prompt-vault-<ver>.apk`，64 MB）作为手装兜底；总 Release 体积从「64+63+17」变为「30+28+（31）+64+63+17」，可接受。

### 3.2 老用户升级：可覆盖，但要盯 versionCode
- 手机里现在是通用包：装更高版本的单 ABI 包属于正常覆盖更新（同 `applicationId`、同签名即可），**收藏/置顶/使用规范同意记录/翻译缓存/百度密钥等本机数据全部保留**，不需要重装或重新同意规范；反过来从分包升回通用包也行。
- **坑**：Flutter/Gradle 的 ABI split 可能给不同 ABI 分配不同的 `versionCode`（AGP 会做 ABI 偏移）。必须核对三个产物 `build/app/outputs/apk/release/output-metadata.json` 里的 `versionCode`，保证 **都大于手机上已装通用包的 versionCode**，否则系统按「降级」拒绝安装。建议 CI 在 collect artifacts 时打印每个 variant 的 versionCode 做留档。

### 3.3 软件内更新（必须配合改，否则会下错包）
当前 `lib/core/update/update_models.dart` 的 `UpdateInfo.fromApi` 取 release 资产里**第一个 `.apk`**。Release 挂三个 APK 后第一个可能是 v7a / x86_64，arm64 手机下下来会装不上。需要：

1. 原生取设备主 ABI：`MainActivity`（`prompt_vault/install` 或新 channel）新增 `abi` 方法返回 `Build.SUPPORTED_ABIS[0]`（如 `arm64-v8a`）；Dart 侧封装 `DeviceAbi.current()`（测试可注入，默认 `arm64-v8a`）。
2. `UpdateInfo.fromApi` 选包规则（优先级从高到低）：
   - 文件名包含设备 ABI（`arm64-v8a` / `armeabi-v7a` / `x86_64`）的 `.apk` → 选它，`apkBytes` 取该 asset 的 `size`；
   - 找不到设备 ABI 专属包 → 退回**通用包**（文件名不含架构标识的 `prompt-vault-*.apk`）；
   - 都没有 → `apkUrl` 为空，弹层按现有逻辑显示「前往下载页」。
3. 断点续传不用改：临时文件名仍是 `prompt-vault-<version>+<build>.apk`，一台设备只会下同一 ABI 的包；体积减半后续传更轻。
4. 测试：给 `update_service_test` 补「assets 顺序为 x86_64、armeabi-v7a、arm64-v8a、universal 时，arm64 设备选到 arm64-v8a；只有 universal 时退回 universal；设备 ABI 无对应包且无 universal 时 apkUrl 为空」。

### 3.4 发布 / 商店 / 第三方
- 同一套 keystore 签名（现状就是）；换签名会导致老用户无法覆盖安装。
- 国内应用商店多数支持多 ABI APK 或直接收 AAB；GitHub Release 手装用户靠文件名 + 说明区分。
- scripts / 第三方自动下载脚本如果写死了 `prompt-vault-*.apk` 单文件，需要按新命名适配（或继续匹配通用包）。

## 4. 实施清单（施工时照做）

### 4.1 `.github/workflows/build.yml`
- `build apk` 步骤改为：
  ```bash
  flutter build apk --release --split-per-abi \
    --build-name="${{ steps.ver.outputs.name }}" \
    --build-number="${{ steps.ver.outputs.build }}"
  ```
- `collect artifacts`：复制三个产物并改名：
  - `build/app/outputs/apk/release/app-arm64-v8a-release.apk` → `dist/prompt-vault-${VER}-arm64-v8a.apk`
  - `...app-armeabi-v7a-release.apk` → `dist/prompt-vault-${VER}-armeabi-v7a.apk`
  - `...app-x86_64-release.apk` → `dist/prompt-vault-${VER}-x86_64.apk`
  - 同时 `cat build/app/outputs/apk/release/output-metadata.json`（记录各 ABI 的 versionCode）。
- `build appbundle` 与 `build-ipa` 不变；`publish release` 的 `files: dist/*` 与说明文字更新（列出各架构包与适用机型）。
- 可选：如需保留通用包，在同一 job 追加一次 `flutter build apk --release`（不带 `--split-per-abi`，会覆盖 outputs 目录，注意先收集分包再编通用包，或改输出目录）。

### 4.2 Dart
- `prompt_vault/lib/core/update/update_models.dart`：选 ABI 资产（见 3.3），可在 `UpdateInfo` 上加 `apkAbi` 字段用于界面显示。
- `prompt_vault/lib/core/update/installer.dart`：新增 `ApkInstaller.deviceAbi()`（MethodChannel 调 `abi`，失败回落 `arm64-v8a`）。
- `prompt_vault/android/.../MainActivity.kt`：channel 增加 `"abi" -> result.success(Build.SUPPORTED_ABIS[0])`。
- 更新弹层文案无需改动。

### 4.3 验收标准
1. CI 产出 3 个 APK，体积分别约 28 / 30 / 31 MB（±3 MB）；AAB、IPA 与之前一致。
2. 模拟器（x86_64）装 x86_64 包可启动；arm64 真机装 arm64 包可启动。
3. 已装 +71 通用包的真机，覆盖安装新版本 arm64 分包成功，且收藏 / 已同意规范 / 百度密钥仍在。
4. 仓库发新版后，软件内「检查更新 → 下载并安装」下到的是对应设备 ABI 的包（可在下载完成提示/文件名核对），断点续传可用。
5. 单元测试全绿（含新增 ABI 选包用例），`flutter analyze --fatal-infos` 通过。

## 5. 风险与回滚

- **风险**：手装用户选错架构 → 在 Release 说明与文件名写清；保留通用包可兜底。
- **风险**：ABI split 的 versionCode 偏移导致覆盖安装被拒 → CI 打印/校验 versionCode；必要时在 Gradle 里显式控制 `versionCodeOverride`。
- **风险**：软件内更新未适配就分包 → 按 3.3 先改 Dart 再切 CI（或同一提交内一起上）。
- **回滚**：分包方案只动 CI 构建命令、产物命名与更新选包逻辑；回滚 = 还原 `.github/workflows/build.yml` 的 build/collect 两步 + `UpdateInfo.fromApi` 的 ABI 选择（退回取第一个 `.apk`），再推一次即恢复通用 APK 发布。已安装的分包用户下个通用包版本号更高，可直接覆盖升级，无需卸载。
- 语料改按需下载可再省 ~8.5 MB，但会失去「完全离线可用 + 离线全文搜索」，**不纳入本方案**。

## 6. 参考

- 实测样本：`prompt-vault-1.3.0+71.apk`（64,233,101 B，sha256 `e894266d…2211`）。
- 相关文件：`.github/workflows/build.yml`（build apk / collect artifacts / release）、`prompt_vault/lib/core/update/update_models.dart`、`prompt_vault/lib/core/update/update_service.dart`、`prompt_vault/lib/core/update/installer.dart`、`prompt_vault/android/app/src/main/kotlin/com/b1nary/prompt_vault/MainActivity.kt`。
- 同期体积记录：+63 62,760,222 B → +65 63,654,683 B → +66 63,720,219 B → +67 63,750,779 B → +69 63,767,163 B → +70 63,832,795 B → +71 64,233,101 B。
