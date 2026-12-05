# NetworkPrint 用法（自用笔记，2026-12-06）

## 本机环境值（新克隆必读）

```bash
cp tools/env.local.sh.example tools/env.local.sh
# 填 PRINTER_IP（目的打印机）、S3A_DEVICE（`adb devices` 里那串 ip:port）
```

仓库是公开的，所以**局域网地址与无线 adb 端口不入库**（`tools/env.local.sh` 已 gitignore）。
不配会怎样：`tools/verify.sh` 里设备相关判据拿到占位地址 `127.0.0.1:1` ⇒ `device_online` 记红；
`tools/print_ipp.sh` 直接拒打。两个都是**故意响**，不是拿占位值冒充通过。
仓库文档里残留的 `203.0.113.x` / `198.51.100.x` 是 RFC 5737 保留的示例地址（改写历史时统一替过来的），
不是你能直接用的真值，也不指向任何真实主机。

## 装

- APK：`app/build/outputs/apk/debug/app-debug.apk`。手机连着 adb 就 `adb install -r <apk>`；不连就拷进手机点安装（debug 签名，覆盖装不用卸载）。
- 打印机走系统打印服务（MagicOS 自带），目标 = Lenovo LJ2268W / `203.0.113.100`。app 不直连 IPP，也不需要 CUPS。

## 打一批发票/票据

1. 点选文件，可多选：PDF、JPG、PNG、WebP。JPG 原字节直嵌（不重编码），PNG/WebP 无损重嵌；HEIC 看机型，解不出会明确报错。
2. 点「发票（up=4 · A4 · →↓）」：一次设好 4 页版、A4、先横后竖、裁白边。之后再手改档位/页序/纸张/裁白边，手改的就是显式参数，压过模板。
3. 看结果行：「N 版 · 每版 c×r 格（up=…）· 正文 24pt → 约 Xpt」。版数 = 要出几张纸；等效字号是「还能不能看清」的唯一硬指标。
4. 看预览：渲的是这一轮 `out.pdf` 的第 1 页。往下滚有照片提示（只对照片格、低于 200 dpi 才出现）：「原图 W×H px，缩放后约 Z dpi」。它只是提醒，不挡打印——嫌糊就换高分辨率原图或减少格数。
5. 点「打印（系统打印服务）」，在弹出的系统界面里选 LJ2268W，再由你点「打印」。app 只负责把拼好的 PDF 交给系统。

**预览与打印是同一份字节**：两处都从同一个 `out.pdf` 出发。改了参数会重算，重算完再预览；没有版面结果时打印按钮不出现。

## 裁白边

- 只裁 PDF 页：200 dpi 渲一遍求墨迹盒，四周留 2 pt 安全带；照片整张就是内容，不裁。
- 什么时候关掉：票面本身贴边/满版、有想保留的边框或底纹、扫描件带黑边、或者裁完发现内容被切。关掉就是整页缩放，最稳。
- 墨迹盒退化（墨迹太少、贴边、几乎整页）时自动退回整页，并在结果里留一条 `trim-inactive`——不是失败，仍可打。

## 失败提示怎么读

- `trim-inactive`：勾了裁白边但这一页没裁成（退化或图片输入），已退回整页。
- `no-layout`：这组参数排不出版面（边距太大、页数和档位不匹配）。换档位/边距/纸张。
- `unknown-paper`：纸张名不在 9 个名字的闭集里（正常 UI 点不出来，出现就是参数传错）。
- `one-to-one-does-not-fit`：1:1 模式塞不进这张纸。换大纸或换档位，它不会偷偷缩放。

失败时页面显示「失败：<人话>」；警告显示「提示：<code>：<说明>」。两者都不崩、不静默跳过文件。

## 省纸三条

1. 先看「几版/每版几格/等效字号」和预览，再点打印。别拿纸试参数。
2. 票类先点「发票」模板（4 格 + 裁白边）再打，别用默认 1 版一页一张。
3. 同一批票凑满 4 的倍数（12 张 → 3 张纸），系统界面里只点一次「打印」；重复送 job 就会重复出纸。

## 发布版（release）

```bash
./gradlew :app:assembleRelease        # 产物 app/build/outputs/apk/release/app-release.apk
```

- 签名凭据在 `local.properties` 的 `NP_RELEASE_*`（keystore 在 `~/.android-keys/networkprint-release.jks`，**只在本机**）。
  keystore 丢了就只能换包名重发，已装的应用无法升级。
- release 与 debug **签名不同** ⇒ 从 debug 换到 release 要先 `adb uninstall com.networkprint.app`（应用不存数据，不会丢东西）。
- release 里 `--es debug-input` 无效（`BuildConfig.DEBUG` 守着的自测入口），参数面板照常手选。
- 不 minify（R8 与 PDFBox 反射面未验证），APK ≈ 16.9 MB。
