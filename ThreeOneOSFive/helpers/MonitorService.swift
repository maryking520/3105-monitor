import Foundation
import UIKit

/// 设备监测服务：复用 3105 的内核/沙盒权限状态，采集 CPU、内存、存储与 App 容器占用。
/// 设计上只用公开 API + Foundation，遇到沙盒限制时优雅降级，绝不因权限问题崩溃。
final class MonitorService: ObservableObject {

    // MARK: - 发布数据
    @Published var cpuUsage: Double = 0
    @Published var cpuPerCore: [Double] = []
    @Published var cpuHistory: [Double] = Array(repeating: 0, count: 60)

    @Published var memTotal: UInt64 = 0
    @Published var memUsed: UInt64 = 0
    @Published var memFree: UInt64 = 0
    @Published var memCached: UInt64 = 0
    @Published var memWired: UInt64 = 0
    @Published var memCompressed: UInt64 = 0
    @Published var memActive: UInt64 = 0
    @Published var memInactive: UInt64 = 0
    @Published var memFileBacked: UInt64 = 0
    @Published var memHistory: [Double] = Array(repeating: 0, count: 60)

    @Published var storageTotal: Int64 = 0
    @Published var storageFree: Int64 = 0
    @Published var appContainers: [AppContainerInfo] = []
    @Published var scanningContainers = false

    @Published var thermalState: ProcessInfo.ThermalState = .nominal
    @Published var lowPower = false
    @Published var uptime: TimeInterval = 0

    // MARK: - 内部
    private var timer: Timer?
    private let pageSize: UInt64
    private var cpuPrev: [Tick] = []

    private struct Tick {
        var user: UInt64
        var system: UInt64
        var idle: UInt64
        var nice: UInt64
        var busy: UInt64 { user &+ system &+ nice }
        var total: UInt64 { user &+ system &+ idle &+ nice }
    }

    struct AppContainerInfo: Identifiable {
        let id = UUID()
        let name: String
        let bundleID: String
        let bytes: Int64
    }

    init() {
        pageSize = UInt64(Sysctl.uint64("hw.pagesize") ?? 16384)
        memTotal = ProcessInfo.processInfo.physicalMemory
        refreshStorage()
    }

    var storageUsed: Int64 { max(storageTotal - storageFree, 0) }
    var storageRatio: Double { storageTotal > 0 ? Double(storageUsed) / Double(storageTotal) : 0 }
    var memUsedRatio: Double { memTotal > 0 ? Double(memUsed) / Double(memTotal) : 0 }

    func start() {
        guard timer == nil else { return }
        sampleCPU()
        sampleMemory()
        sampleMisc()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            self.sampleCPU()
            self.sampleMemory()
            self.sampleMisc()
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    // MARK: - 采样

    private func sampleCPU() {
        var count: UInt32 = 0
        var info: processor_info_array_t! = nil
        var infoCount: mach_msg_type_number_t = 0
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let kr = host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &count, &info, &infoCount)
        guard kr == KERN_SUCCESS, info != nil else { return }
        defer { vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: info)), vm_size_t(infoCount) * vm_size_t(MemoryLayout<integer_t>.stride)) }

        var ticks: [Tick] = []
        for i in 0..<Int(count) {
            let b = i * Int(CPU_STATE_MAX)
            ticks.append(Tick(
                user: UInt64(info[b + Int(CPU_STATE_USER)]),
                system: UInt64(info[b + Int(CPU_STATE_SYSTEM)]),
                idle: UInt64(info[b + Int(CPU_STATE_IDLE)]),
                nice: UInt64(info[b + Int(CPU_STATE_NICE)])
            ))
        }
        var busy: UInt64 = 0, total: UInt64 = 0
        var cores: [Double] = []
        for i in 0..<ticks.count {
            if i < cpuPrev.count {
                let b = ticks[i].busy &- cpuPrev[i].busy
                let t = ticks[i].total &- cpuPrev[i].total
                busy &+= b; total &+= t
                cores.append(t > 0 ? Double(b) / Double(t) : 0)
            } else { cores.append(0) }
        }
        cpuPrev = ticks
        cpuUsage = total > 0 ? min(max(Double(busy) / Double(total), 0), 1) : 0
        cpuPerCore = cores
        cpuHistory.append(cpuUsage)
        if cpuHistory.count > 90 { cpuHistory.removeFirst(cpuHistory.count - 90) }
    }

    private func sampleMemory() {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let kr = withUnsafeMutablePointer(to: &stats) { p in
            p.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(host, HOST_VM_INFO64, $0, &count) }
        }
        guard kr == KERN_SUCCESS else { return }
        let page = pageSize
        memWired = UInt64(stats.wire_count) &* page
        memCompressed = UInt64(stats.compressor_page_count) &* page
        memActive = UInt64(stats.active_count) &* page
        memInactive = UInt64(stats.inactive_count) &* page
        memFileBacked = UInt64(stats.external_page_count) &* page
        let free = UInt64(stats.free_count) &* page
        let speculative = UInt64(stats.speculative_count) &* page
        memUsed = memWired &+ memCompressed &+ memActive
        memCached = memFileBacked &+ memInactive
        memFree = free &+ speculative
        memHistory.append(memUsedRatio)
        if memHistory.count > 90 { memHistory.removeFirst(memHistory.count - 90) }
    }

    private func sampleMisc() {
        thermalState = ProcessInfo.processInfo.thermalState
        lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        uptime = ProcessInfo.processInfo.systemUptime
    }

    func refreshStorage() {
        let root = URL(fileURLWithPath: "/")
        let v = try? root.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey])
        storageTotal = Int64(v?.volumeTotalCapacity ?? 0)
        storageFree = v?.volumeAvailableCapacityForImportantUsage ?? 0
    }

    /// 扫描 App 容器占用。需要内核/沙盒权限；无权限时返回空并给出提示。
    func scanContainers() {
        guard !scanningContainers else { return }
        scanningContainers = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            let results = Self.collectContainers()
            DispatchQueue.main.async {
                self.appContainers = results
                self.scanningContainers = false
            }
        }
    }

    private static func collectContainers() -> [AppContainerInfo] {
        var out: [AppContainerInfo] = []
        let fm = FileManager.default
        let candidates = [
            "/var/mobile/Containers/Data/Application",
            "/private/var/mobile/Containers/Data/Application",
        ]
        for base in candidates {
            guard let dirs = try? fm.contentsOfDirectory(atPath: base) else { continue }
            for d in dirs {
                let path = (base as NSString).appendingPathComponent(d)
                let size = directorySize(path, fm: fm)
                guard size > 0 else { continue }
                var name = d
                var bundle = ""
                if let meta = try? fm.contentsOfDirectory(atPath: path),
                   meta.contains(".com.apple.mobile_container_manager.metadata.plist"),
                   let plist = NSDictionary(contentsOfFile: (path as NSString).appendingPathComponent(".com.apple.mobile_container_manager.metadata.plist")) {
                    name = plist["MCMMetadataIdentifier"] as? String ?? d
                    bundle = name
                }
                out.append(AppContainerInfo(name: name, bundleID: bundle, bytes: size))
            }
            if !out.isEmpty { break }
        }
        return out.sorted { $0.bytes > $1.bytes }
    }

    private static func directorySize(_ path: String, fm: FileManager) -> Int64 {
        var total: Int64 = 0
        guard let e = fm.enumerator(atPath: path) else { return 0 }
        while let item = e.nextObject() as? String {
            let full = (path as NSString).appendingPathComponent(item)
            if let attrs = try? fm.attributesOfItem(atPath: full), let s = attrs[.size] as? NSNumber {
                total += s.int64Value
            }
        }
        return total
    }
}

// MARK: - sysctl 工具（与 DevicePulse 中的实现一致，独立自带避免依赖）

private enum Sysctl {
    static func uint64(_ name: String) -> UInt64? {
        var value = UInt64(0)
        var size = MemoryLayout<UInt64>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        return value
    }
}
