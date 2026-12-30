# Auto Lens · 达芬奇自动镜头校正

[English](README.md) · [下载安装包](https://github.com/musepy/auto-lens-ofx/releases/latest/download/AutoLens-macOS-arm64.pkg) · [版本记录](https://github.com/musepy/auto-lens-ofx/releases) · [反馈镜头适配问题](https://github.com/musepy/auto-lens-ofx/issues/new/choose)

把 Auto Lens 加到调色节点，默认同时校正镜头畸变和暗角。复制节点到下一张照片时，插件重新读取那张原片的镜头、焦距、光圈和画幅，无需翻预设。

![桶形畸变与边角失光校正示意图](docs/optics.svg)

*上图为原理示意。实际裁切和角落亮度取决于原片、镜头与输入伽马。*

## 安装和使用

1. 退出 DaVinci Resolve，在 Apple 芯片 Mac 上下载并打开 [AutoLens-macOS-arm64.pkg](https://github.com/musepy/auto-lens-ofx/releases/latest/download/AutoLens-macOS-arm64.pkg)。安装需要管理员权限。
2. 重新打开达芬奇，在「调色 → 效果」中搜索 **Auto Lens**，拖到创意调色和裁切之前的节点。
3. 点「查看识别结果」可以核对镜头、实际焦距、光圈、画幅和数据来源。复制这个节点到其他照片即可批量复用。

首个公开预览版的插件使用本地临时签名，安装包没有开发者签名和 Apple 公证，macOS 可能阻止打开。下载页提供 SHA-256 校验值，也可以[自行编译](README.md#build-and-contribute)。如需手动安装，解压 [ZIP](https://github.com/musepy/auto-lens-ofx/releases/latest/download/AutoLens-macOS-arm64.zip)，将 `AutoLens.ofx.bundle` 放到 `/Library/OFX/Plugins/`。卸载时先退出达芬奇，再移走这个插件包。

**Lightroom Classic 16.1 适配**。如果本机默认位置装有 Lightroom Classic，插件会自动读取其镜头库，之后再查找 Camera Raw 的共享和用户配置目录。[16.1 全库检查](docs/compatibility.md)读取了 3,656 份 LCP，其中 3,264 份至少有一个唯一名称或别名。按每份配置的一组测试参数，2,207 份启用两项、1,373 份仅启用畸变、76 份仅启用暗角。这些是文件数，不能等同于逐镜头实拍验证。光心、鱼眼投影和对焦距离采用近似处理，校正结果可能与 Lightroom 不同。

公开包不含 Adobe 配置。未安装 Lightroom 时，仍可使用机内数据和内置 Lensfun 库。无需 Python、ExifTool 或网络连接。插件按 macOS 的应用语言偏好显示中文或英文，其他语言回退到英文。

## 自动匹配规则

| 原片 | 处理方式 |
| --- | --- |
| 本机 Lightroom 配置与厂商、镜头和 RAW 类型匹配 | 优先使用本机 LCP。JPEG、TIFF 等仅使用相匹配的非 RAW 配置 |
| Sony ARW 包含有效的两组校正参数 | 优先从原片读取畸变、暗角数据 |
| RW2、RWL 包含机内畸变校正 | 从原片读取机内几何参数，暗角取自匹配到的 LCP 或 Lensfun |
| 其他带有完整 EXIF 的 ARW、NEF、RW2、RWL 或 DNG | 按机身系列、镜头名称、焦距和画幅匹配随包的 Lensfun 数据 |
| 只有畸变标定 | 仅执行畸变校正，识别结果会标明 |
| 文件离线、路径缺失或匹配不唯一 | 保留原图，不沿用上一张的参数 |

内置 383 条 Sony E、Nikon Z、L 卡口镜头与卡口记录，其中 231 条有暗角标定。实际匹配取决于机身写入的 EXIF 名称。部分不在库里的 Sony 镜头也能从 ARW 直接读取校正曲线。

**输入伽马**默认 DaVinci Intermediate。请按该节点实际接收的曲线设置一次。若上游已校正暗角或畸变，请关闭相应开关。建议用未裁切的 3:2 或 2:3 画面，黑边或重新构图可能造成光心偏移。

## 验证范围和限制

公开版在 7 张 ARW 上验证过 16.1 本机 LCP 匹配和原片内嵌参数读取，并用这些参数对照过 CPU 和 Metal 测试图输出。

| 镜头 | 已测焦段 |
| --- | --- |
| 索尼 FE PZ 16–35mm F4 G | 16mm 全画幅及 APS-C |
| 腾龙 28–75mm F2.8 G2 A063 | 28mm、74mm |
| 索尼 FE 24–70mm F2.8 GM II | 24mm |
| 适马 85mm F1.4 DG DN Art | 85mm |
| 适马 16mm F1.4 DC DN Contemporary | 16mm APS-C |

早期本机版在 Resolve Studio 21.1 内做过开关导出对比。公开版改用了原片内嵌参数和开放数据库，尚未在达芬奇内完成同样的导出复测。两项同时开启时，高反差边缘可能出现彩点。尼康、转换后的 DNG 和其他宿主版本还需更多实测。编译目标为 macOS 12 及以上，不支持 Intel Mac、Windows 或 Linux。

## 数据更新

[REVISION](data/REVISION) 记录每个版本采用的 Lensfun 提交。[每日构建](https://github.com/musepy/auto-lens-ofx/actions/workflows/build.yml)会获取上游最新镜头库并重新打包。需要最新数据时，可登录 GitHub，打开最近一次成功的定时构建，在 Artifacts 中下载安装包。发布包内置的 Lensfun 库使用固定快照。更新 Lightroom 后重启达芬奇，会重新索引本机 LCP。

[贡献指南](CONTRIBUTING.md) · [更新日志](CHANGELOG.md) · [安全反馈](SECURITY.md)

基于 [Murtaza Tunio 的 lenscorrect-ofx](https://github.com/murtazatunio/lenscorrect-ofx) 开发。代码使用 [MIT](LICENSE)，Lensfun 衍生数据遵循 [CC BY-SA 3.0](data/COPYING.CC_BY-SA_3.0)。详见[第三方声明](NOTICE.md)。
