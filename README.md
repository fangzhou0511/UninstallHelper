# 卸载助手 4.4 · 应用卸载与空间管理

查看 Mac 磁盘占用，卸载应用并检查残留文件，支持备份与还原。

<p align="center">
  <img src="docs/images/overview.png" alt="卸载助手 · 空间概览" width="840">
</p>

- **定位大应用**　从空间概览查看占用最大的五个应用。
- **核对残留**　按应用分组查看候选文件、路径和大小，逐项勾选。
- **保留退路**　选择「备份并清理」后，可在工具中还原。

<details>
<summary>查看批量清理确认截图</summary>

<img src="docs/images/detail.png" alt="卸载助手 · 批量清理确认" width="840">

</details>

## 从源码构建

需要 macOS 14 或更新版本及 Xcode 命令行工具。在仓库根目录运行以下命令。构建后打开当前目录的 `卸载助手.app`。 清理前请逐项核对路径，优先使用备份并清理。

```sh
./build.command
```

## 使用方法

详见[使用说明](使用说明.md)。

## 许可

[MIT](LICENSE) © 2026 fangzhou0511

品牌图标另见[来源](Artwork/Brands/Sources.json)、[许可](Artwork/Brands/LICENSE.md)和[商标声明](Artwork/Brands/DISCLAIMER.md)。
