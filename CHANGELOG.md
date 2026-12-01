# 更新日志

本项目的所有重要变更都记录在此文件。

格式参考 [Keep a Changelog](https://keepachangelog.com/zh-CN/1.1.0/)，版本号遵循 [语义化版本](https://semver.org/lang/zh-CN/)。

发布流程见 [`Scripts/release.sh`](Scripts/release.sh)：脚本会把 `Unreleased` 段落归档为本次发布的版本，自动递增版本号、打 tag、推送并创建 GitHub Release。

## [Unreleased]

## [1.0.0] - 2026-12-01

### 新增

- 矩形树图（Treemap）可视化磁盘占用，默认从根目录 `/` 开始。
- 右侧抽屉展示按文件后缀聚合的归一化堆叠柱状图，展示选中目录的构成。
- 滚轮 / 双指捏合缩放，鼠标拖拽平移，双击目录进入下一层，前进 / 后退导航。
- 右键菜单：在 Finder 中打开、查看构成、进入该目录。
- 工具栏：在 Finder 中打开当前目录、刷新当前目录统计。

### 性能

- 扫描基于 `getattrlistbulk(2)` 批量获取目录项属性，单次系统调用返回名字、类型、逻辑大小、分配大小、链接数与 inode，消除了逐文件 `lstat`。
- 复用 256KB 扫描缓冲区，多 worker 并发扫描（默认并发度取 CPU 核数上限 8），进度事件按 120ms 节流。
- 硬链接按 `(dev, inode)` 去重（仅 `linkCount > 1` 时记录），避免重复计数与去重集合膨胀。
- 通过设备白名单区分系统卷与数据卷，避免 APFS firmlink 把同一份数据算两遍；跳过挂载点与虚拟卷。
- 树图布局采用 squarified treemap，目标长宽比为黄金比；按大小降序 + 路径字典序稳定排序；单层渲染只布局当前目录的直接子项，超出上限的合并为「其他」。
- 绘制端带空间网格索引加速命中测试，缩放时按屏幕像素面积过滤不可见瓦片。

### 体验

- 所有扫描与聚合任务均可中断：切换目录、关闭抽屉、窗口关闭、应用退出都会取消对应任务。
- 扫描加载态展示已扫描文件数、累计字节数与耗时，并提供取消按钮。
- 刷新当前目录时保留已有视图，改为工具栏内轻量进度提示，支持中途停止，并有超时兜底。
- 瓦片标签字号随矩形面积开方缩放；竖长瓦片采用 90° 竖排文字，避免长目录名被截断。

### 构建

- `Scripts/package.sh` 一键产出 `.app`、`.dmg` 与 `.pkg`，含图标生成与 ad-hoc 签名。
- `Scripts/benchmark_concurrency.swift` 提供 1/2/4/8/16 并发度对比基准测试。

[Unreleased]: https://github.com/steven0lisa/file-size-treemap/compare/v1.0.0...HEAD
[1.0.0]: https://github.com/steven0lisa/file-size-treemap/releases/tag/v1.0.0

