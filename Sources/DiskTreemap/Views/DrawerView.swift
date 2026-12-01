import SwiftUI
import AppKit

/// 右侧抽屉：归一化堆叠柱状图 + loading / 空态 / 取消态
struct DrawerView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Group {
            if model.isDrawerOpen {
                VStack(alignment: .leading, spacing: 0) {
                    DrawerHeader()
                    Divider()
                    drawerContent
                }
                .frame(width: 320)
                .background(Color(nsColor: .windowBackgroundColor))
                .overlay(Divider(), alignment: .leading)
                .transition(.move(edge: .trailing))
            }
        }
        .animation(.easeInOut(duration: 0.22), value: model.isDrawerOpen)
    }

    @ViewBuilder
    private var drawerContent: some View {
        switch model.drawerPhase {
        case .idle:
            placeholder("点击任意矩形，查看文件构成")
        case .loading:
            VStack(spacing: 14) {
                ProgressView()
                    .scaleEffect(1.2)
                Text("正在统计文件后缀…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Button("取消") { model.closeDrawer() }
                    .buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .cancelled:
            placeholder("已取消")
        case .loaded:
            if model.buckets.isEmpty {
                placeholder("该目录下没有可统计的文件")
            } else {
                StackedBarChart(buckets: model.buckets)
                    .padding(16)
            }
        }
    }

    private func placeholder(_ text: String) -> some View {
        VStack {
            Spacer()
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding()
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }
}

private struct DrawerHeader: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("文件构成")
                    .font(.headline)
                if let node = model.selectedNode {
                    Text(node.displayName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer()
            Button {
                model.closeDrawer()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("关闭抽屉（取消统计）")
        }
        .padding(14)
    }
}

/// 单条归一化堆叠柱：所有后缀按大小比例拼接为 100%。
private struct StackedBarChart: View {
    let buckets: [ExtensionBucket]

    private var total: Int64 { buckets.reduce(0) { $0 + $1.size } }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 2) {
                Text("按扩展名聚合")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(formatBytes(total))
                    .font(.title3.weight(.semibold).monospacedDigit())
            }

            GeometryReader { geo in
                HStack(spacing: 1) {
                    ForEach(buckets.prefix(40), id: \.id) { bucket in
                        Rectangle()
                            .fill(ColorPalette.swiftUIColor(for: bucket.colorIndex))
                            .frame(width: max(1, geo.size.width * CGFloat(bucket.size) / CGFloat(total)))
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            .frame(height: 46)

            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(buckets.prefix(12)), id: \.id) { bucket in
                    HStack(spacing: 8) {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(ColorPalette.swiftUIColor(for: bucket.colorIndex))
                            .frame(width: 12, height: 12)
                        Text(bucket.ext)
                            .font(.caption)
                            .lineLimit(1)
                        Spacer()
                        Text(formatBytes(bucket.size))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Text(String(format: "%.1f%%", Double(bucket.size) / Double(total) * 100))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                            .frame(width: 44, alignment: .trailing)
                    }
                }
                if buckets.count > 12 {
                    Text("还有 \(buckets.count - 12) 种后缀…")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 格式化工具（全局可用）
func formatBytes(_ bytes: Int64) -> String {
    let formatter = ByteCountFormatter()
    formatter.allowedUnits = [.useBytes, .useKB, .useMB, .useGB, .useTB]
    formatter.countStyle = .file
    formatter.isAdaptive = true
    return formatter.string(fromByteCount: bytes)
}
