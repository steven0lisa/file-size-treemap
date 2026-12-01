// 磁盘扫描并发度对比 benchmark。
// 用法（在项目根目录执行，文件名必须是 main.swift）：
//   mkdir -p /tmp/bench_src
//   cp Scripts/benchmark_concurrency.swift /tmp/bench_src/main.swift
//   swiftc -O /tmp/bench_src/main.swift \
//     Sources/DiskTreemap/Services/DiskScanner.swift \
//     Sources/DiskTreemap/Models/DiskNode.swift \
//     Sources/DiskTreemap/Utilities/ColorPalette.swift -o /tmp/bench
//   /tmp/bench
// 会在 /tmp/disktreemap_bench 生成 10 万文件并对比 1/2/4/8/16 并发的扫描耗时，
// 结束后自动清理。通过 DiskScanner.Options.maxConcurrency 控制并发度。

import Foundation
import Darwin

// MARK: - 生成测试目录树：dirCount 个目录，每目录 filesPerDir 个文件
func makeTestTree(root: String, dirCount: Int, filesPerDir: Int) {
    let fm = FileManager.default
    try? fm.createDirectory(atPath: root, withIntermediateDirectories: true)
    let payload = String(repeating: "x", count: 512)
    for d in 0..<dirCount {
        let dir = "\(root)/dir\(String(format: "%03d", d))"
        try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        for f in 0..<filesPerDir {
            let path = "\(dir)/file\(String(format: "%04d", f)).dat"
            // 用 Data 写一次，避免字符串编码开销
            try? Data(payload.utf8).write(to: URL(fileURLWithPath: path))
        }
    }
}

func removeTree(_ path: String) {
    try? FileManager.default.removeItem(atPath: path)
}

// MARK: - 单次扫描计时
func measure(concurrency: Int, rootURL: URL, rounds: Int) -> (median: Double, all: [Double], files: Int) {
    var times: [Double] = []
    var fileCount = 0
    for _ in 0..<rounds {
        var options = DiskScanner.Options()
        options.maxConcurrency = concurrency
        let scanner = DiskScanner(options: options)
        let session = scanner.makeSession { _ in }

        let start = Date.timeIntervalSinceReferenceDate
        let result = DispatchQueue.global().sync { () -> ScanResult? in
            let sem = DispatchSemaphore(value: 0)
            var boxed: ScanResult?
            Task {
                boxed = await scanner.run(session: session, rootURL: rootURL)
                sem.signal()
            }
            sem.wait()
            return boxed
        }
        let elapsed = Date.timeIntervalSinceReferenceDate - start
        if let result { times.append(elapsed); fileCount = result.scannedFiles }
    }
    let sorted = times.sorted()
    let median = sorted.isEmpty ? .nan : sorted[sorted.count / 2]
    return (median, times, fileCount)
}

// MARK: - 主流程
let testRoot = "/tmp/disktreemap_bench"
let dirCount = 200
let filesPerDir = 500
let totalFiles = dirCount * filesPerDir
let rounds = 5

print("生成测试数据：\(dirCount) 个目录 × \(filesPerDir) 文件 = \(totalFiles) 文件 ...")
removeTree(testRoot)
makeTestTree(root: testRoot, dirCount: dirCount, filesPerDir: filesPerDir)

// 预热：让文件系统缓存进入热态
_ = measure(concurrency: 8, rootURL: URL(fileURLWithPath: testRoot), rounds: 1)

let configs = [1, 2, 4, 8, 16]
print("\n并发度对比（每组 \(rounds) 轮取中位数，热缓存）：")
print("并发      中位数(s)    最快(s)     各轮(s)")
var baseline = 0.0
for c in configs {
    let r = measure(concurrency: c, rootURL: URL(fileURLWithPath: testRoot), rounds: rounds)
    if c == 1 { baseline = r.median }
    let speedup = baseline / r.median
    let all = r.all.map { String(format: "%.3f", $0) }.joined(separator: ", ")
    print(String(format: "%-8d %-12.3f %-12.3f %@  (%.2fx)", c, r.median, r.all.min() ?? .nan, all, speedup))
}

print("\n扫描文件数校验：\(measure(concurrency: 8, rootURL: URL(fileURLWithPath: testRoot), rounds: 1).files)")
removeTree(testRoot)
print("清理测试数据完成")
