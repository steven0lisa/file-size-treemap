# DiskTreemap

macOS 磁盘占用可视化工具。用矩形树图（Treemap）把目录和文件的大小关系一眼看清，快速定位到底是哪些东西吃掉了磁盘。

## 功能

- **矩形树图**：按大小铺满画布，颜色按目录层级区分，面积越大占位越大。
- **单层聚焦**：一次只渲染当前目录的直接子项，信息密度高、布局快；双击目录进入下一层，支持前进 / 后退。
- **缩放与平移**：滚轮或双指捏合缩放，鼠标拖拽平移。
- **构成分析**：选中任意目录后，右侧抽屉用归一化堆叠柱状图展示按文件后缀聚合的大小构成。
- **右键菜单**：在 Finder 中打开、查看构成、进入该目录。
- **可中断的加载**：扫描与聚合都可随时取消，切换目录、关闭抽屉、关闭窗口都会立即中断后台任务。
- **刷新**：工具栏一键重扫当前目录，刷新期间保留旧视图并显示轻量进度。

## 安装

从 [Releases](https://github.com/steven0lisa/file-size-treemap/releases) 下载任一产物：

- `DiskTreemap.dmg`：拖入「应用程序」即可。
- `DiskTreemap.pkg`：双击安装到 `/Applications`。

安装包为 ad-hoc 签名、未经 Apple 公证。首次打开若被 Gatekeeper 拦截，右键选择「打开」，或执行：

```bash
xattr -cr /Applications/DiskTreemap.app
```

默认从根目录 `/` 开始统计。TCC 保护的目录（如其他应用的容器、部分用户目录）需要在「系统设置 → 隐私与安全性 → 完全磁盘访问权限」中授权，否则会显示权限不足。

## 构建

需要 macOS 13+ 与 Swift 6 工具链（Xcode 16+）。

```bash
swift build -c release --disable-sandbox
bash Scripts/package.sh
```

产物：

- `build/DiskTreemap.app`
- `dist/DiskTreemap.dmg`
- `dist/DiskTreemap.pkg`

## 发布

版本号唯一来源是仓库根目录的 `VERSION` 文件，`CHANGELOG.md` 记录变更。

```bash
# 先在 CHANGELOG.md 的 [Unreleased] 段落写好本次变更
Scripts/release.sh patch      # 1.0.0 → 1.0.1
Scripts/release.sh minor      # 1.0.0 → 1.1.0
Scripts/release.sh major      # 1.0.0 → 2.0.0
Scripts/release.sh patch --dry-run   # 只预览版本号与发布说明
```

脚本会依次完成：递增版本号 → 把 `[Unreleased]` 归档为 `## [x.y.z] - 日期` → 打包 → 提交并打 tag → 推送到 `origin` → 创建 GitHub Release 并上传 DMG / PKG。

首次发布（对应 tag 尚不存在）会直接使用 `VERSION` 里的版本号；此后每次运行都会按指定类型自动递增，无需手工改版本。

## 性能

扫描基于 `getattrlistbulk(2)` 批量获取目录项属性，避免逐文件 `stat`；并发度默认取 CPU 核数（上限 8）。本机 10 万文件热缓存基准：

| 并发 | 中位数 | 加速比 |
| --- | --- | --- |
| 1 | 0.81s | 1.00x |
| 4 | 0.42s | 1.92x |
| 8 | 0.33s | 2.45x |
| 16 | 0.34s | 2.42x |

复跑：`Scripts/benchmark_concurrency.swift`（见文件头注释）。

## 许可证

尚未指定。
