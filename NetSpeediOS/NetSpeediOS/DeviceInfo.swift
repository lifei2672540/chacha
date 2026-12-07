import Foundation
import UIKit

/// 数据中心：CPU / 内存 / 电池 / 磁盘 / 屏幕 / 网络 / 设备型号，每秒刷新一次。
final class DeviceInfo: ObservableObject {
    static let shared = DeviceInfo()

    @Published var cpuTotal: Double = 0
    @Published var cpuCores: [Double] = []
    @Published var cpuCoreCount: Int = 0
    @Published var memoryUsed: UInt64 = 0
    @Published var memoryTotal: UInt64 = 0
    @Published var memoryActive: UInt64 = 0
    @Published var memoryInactive: UInt64 = 0
    @Published var memoryWired: UInt64 = 0
    @Published var memoryCompressed: UInt64 = 0
    @Published var memoryFree: UInt64 = 0
    @Published var batteryLevel: Float = 0
    @Published var batteryState: UIDevice.BatteryState = .unknown
    @Published var diskTotal: UInt64 = 0
    @Published var diskFree: UInt64 = 0
    @Published var uptime: TimeInterval = 0

    let modelName: String
    let chipName: String
    let iosVersion: String
    let kernelVersion: String
    let machine: String
    /// 屏幕 PPI（没有公开 API 读，只能按机型查表；查不到就显示 0，调用方显示 "--"）
    let ppi: Int

    private var timer: Timer?

    private init() {
        machine = Self.machineString()
        modelName = Self.modelMap[machine] ?? machine
        chipName = Self.chipMap[machine] ?? "--"
        ppi = Self.ppiMap[machine] ?? 0
        iosVersion = UIDevice.current.systemVersion
        kernelVersion = Self.kernelRelease()
        UIDevice.current.isBatteryMonitoringEnabled = true
        refresh()
    }

    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.refresh()
        }
        if let timer = timer {
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    func refresh() {
        let cpu = Self.cpuUsage()
        cpuTotal = cpu.total
        cpuCores = cpu.cores
        cpuCoreCount = cpu.cores.count
        let mem = Self.memoryUsage()
        memoryUsed = mem.used
        memoryTotal = mem.total
        memoryActive = mem.active
        memoryInactive = mem.inactive
        memoryWired = mem.wired
        memoryCompressed = mem.compressed
        memoryFree = mem.free
        batteryLevel = UIDevice.current.batteryLevel
        batteryState = UIDevice.current.batteryState
        let disk = Self.diskUsage()
        diskTotal = disk.total
        diskFree = disk.free
        uptime = Self.uptimeInterval()
    }

    // MARK: - CPU（host_processor_info）

    /// 返回总占用与每核占用（0~1）。
    static func cpuUsage() -> (total: Double, cores: [Double]) {
        var cpuInfo: processor_info_array_t?
        var numCPUInfo: mach_msg_type_number_t = 0
        var numCPUs: natural_t = 0
        let result = host_processor_info(
            mach_host_self(), PROCESSOR_CPU_LOAD_INFO,
            &numCPUs, &cpuInfo, &numCPUInfo)
        guard result == KERN_SUCCESS, let cpuInfo = cpuInfo else {
            return (0, [])
        }
        // 用完必须释放，否则每次调用都漏内存
        defer {
            let size = vm_size_t(numCPUInfo) * vm_size_t(MemoryLayout<integer_t>.size)
            vm_deallocate(mach_host_self(), vm_address_t(bitPattern: cpuInfo), size)
        }
        var cores: [Double] = []
        var totalUsed: Double = 0
        var totalAll: Double = 0
        for i in 0..<Int(numCPUs) {
            let base = cpuInfo + i * Int(CPU_STATE_MAX)
            let user = Double(base[Int(CPU_STATE_USER)])
            let system = Double(base[Int(CPU_STATE_SYSTEM)])
            let nice = Double(base[Int(CPU_STATE_NICE)])
            let idle = Double(base[Int(CPU_STATE_IDLE)])
            let used = user + system + nice
            let all = used + idle
            if all > 0 {
                cores.append(used / all)
                totalUsed += used
                totalAll += all
            } else {
                cores.append(0)
            }
        }
        let total = totalAll > 0 ? totalUsed / totalAll : 0
        return (total, cores)
    }

    // MARK: - 内存（vm_statistics64）

    static func memoryUsage() -> (
        used: UInt64, total: UInt64,
        active: UInt64, inactive: UInt64, wired: UInt64, compressed: UInt64, free: UInt64
    ) {
        let total = UInt64(ProcessInfo.processInfo.physicalMemory)
        var pageSize: vm_size_t = 0
        host_page_size(mach_host_self(), &pageSize)
        let page = UInt64(pageSize)
        var size = mach_msg_type_number_t(
            MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        var vmStat = vm_statistics64()
        let result = withUnsafeMutablePointer(to: &vmStat) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(size)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &size)
            }
        }
        guard result == KERN_SUCCESS else {
            return (0, total, 0, 0, 0, 0, 0)
        }
        let active = UInt64(vmStat.active_count) * page
        let inactive = UInt64(vmStat.inactive_count) * page
        let wired = UInt64(vmStat.wire_count) * page
        let compressed = UInt64(vmStat.compressor_page_count) * page
        let free = UInt64(vmStat.free_count) * page
        let used = active + inactive + wired + compressed
        return (used, total, active, inactive, wired, compressed, free)
    }

    // MARK: - 磁盘

    static func diskUsage() -> (total: UInt64, free: UInt64) {
        do {
            let attrs = try FileManager.default.attributesOfFileSystem(forPath: NSHomeDirectory())
            let total = (attrs[.systemSize] as? NSNumber)?.uint64Value ?? 0
            let free = (attrs[.systemFreeSize] as? NSNumber)?.uint64Value ?? 0
            return (total, free)
        } catch {
            return (0, 0)
        }
    }

    // MARK: - 运行时间（sysctl kern.boottime）

    static func uptimeInterval() -> TimeInterval {
        var mib: [Int32] = [CTL_KERN, KERN_BOOTTIME]
        var bootTime = timeval()
        var size = MemoryLayout<timeval>.size
        let result = sysctl(&mib, 2, &bootTime, &size, nil, 0)
        guard result == 0 else { return ProcessInfo.processInfo.systemUptime }
        let bootDate = Date(timeIntervalSince1970: TimeInterval(bootTime.tv_sec))
        return Date().timeIntervalSince(bootDate)
    }

    static func uptimeString(_ interval: TimeInterval) -> String {
        let days = Int(interval) / 86400
        let hours = (Int(interval) % 86400) / 3600
        let minutes = (Int(interval) % 3600) / 60
        if days > 0 {
            return "\(days)天\(hours)小时"
        } else if hours > 0 {
            return "\(hours)小时\(minutes)分"
        } else {
            return "\(minutes)分"
        }
    }

    // MARK: - 机型（uname machine）

    static func machineString() -> String {
        var sysinfo = utsname()
        uname(&sysinfo)
        return withUnsafePointer(to: &sysinfo.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 256) { ptr in
                String(cString: ptr)
            }
        }
    }

    /// 内核版本，如 24.6.0（对应截图里的 Darwin Kernel Version 24.6.0）
    static func kernelRelease() -> String {
        var sysinfo = utsname()
        uname(&sysinfo)
        return withUnsafePointer(to: &sysinfo.release) {
            $0.withMemoryRebound(to: CChar.self, capacity: 256) { ptr in
                String(cString: ptr)
            }
        }
    }

    /// 机型映射：映射不到就显示 machine 原串（如 iPhone17,2）。
    /// 2025 年的 iPhone 17 系列（iPhone18,x）待真机核对，映射不到时原串显示。
    static let modelMap: [String: String] = [
        "iPhone17,1": "iPhone 16 Pro",
        "iPhone17,2": "iPhone 16 Pro Max",
        "iPhone17,3": "iPhone 16 Plus",
        "iPhone17,4": "iPhone 16",
        "iPhone17,5": "iPhone 16e",
        "iPhone16,1": "iPhone 15 Pro",
        "iPhone16,2": "iPhone 15 Pro Max",
        "iPhone15,2": "iPhone 14 Pro",
        "iPhone15,3": "iPhone 14 Pro Max",
        "iPhone15,4": "iPhone 14",
        "iPhone15,5": "iPhone 14 Plus",
        "iPhone14,2": "iPhone 13 Pro",
        "iPhone14,3": "iPhone 13 Pro Max",
        "iPhone14,4": "iPhone 13 mini",
        "iPhone14,5": "iPhone 13",
        "iPhone14,6": "iPhone SE 3",
        "iPhone13,1": "iPhone 12 mini",
        "iPhone13,2": "iPhone 12",
        "iPhone13,3": "iPhone 12 Pro",
        "iPhone13,4": "iPhone 12 Pro Max",
        "iPhone12,1": "iPhone 11",
        "iPhone12,3": "iPhone 11 Pro",
        "iPhone12,5": "iPhone 11 Pro Max",
        "iPhone12,8": "iPhone SE 2",
        "iPhone11,2": "iPhone XS",
        "iPhone11,4": "iPhone XS Max",
        "iPhone11,6": "iPhone XS Max",
        "iPhone11,8": "iPhone XR",
        "iPhone10,3": "iPhone X",
        "iPhone10,6": "iPhone X",
        "iPhone10,1": "iPhone 8",
        "iPhone10,4": "iPhone 8",
        "iPhone10,2": "iPhone 8 Plus",
        "iPhone10,5": "iPhone 8 Plus",
        "iPhone9,1": "iPhone 7",
        "iPhone9,3": "iPhone 7",
        "iPhone9,2": "iPhone 7 Plus",
        "iPhone9,4": "iPhone 7 Plus",
        "iPhone8,1": "iPhone 6s",
        "iPhone8,2": "iPhone 6s Plus",
        "iPhone8,4": "iPhone SE",
        "iPhone7,2": "iPhone 6",
        "iPhone7,1": "iPhone 6 Plus",
    ]

    /// PPI 查表（163 × scale 算出来不对，如 16 Pro Max 是 460 不是 489）
    static let ppiMap: [String: Int] = [
        "iPhone17,1": 460, "iPhone17,2": 460, "iPhone17,3": 460,
        "iPhone17,4": 460, "iPhone17,5": 460,
        "iPhone16,1": 460, "iPhone16,2": 460,
        "iPhone15,2": 460, "iPhone15,3": 460, "iPhone15,4": 460, "iPhone15,5": 460,
        "iPhone14,2": 460, "iPhone14,3": 458, "iPhone14,4": 476,
        "iPhone14,5": 460, "iPhone14,6": 326,
        "iPhone13,1": 476, "iPhone13,2": 460, "iPhone13,3": 460, "iPhone13,4": 458,
        "iPhone12,1": 326, "iPhone12,3": 460, "iPhone12,5": 458, "iPhone12,8": 326,
        "iPhone11,2": 458, "iPhone11,4": 458, "iPhone11,6": 458, "iPhone11,8": 326,
        "iPhone10,3": 458, "iPhone10,6": 458, "iPhone10,1": 326, "iPhone10,4": 326,
        "iPhone10,2": 401, "iPhone10,5": 401,
        "iPhone9,1": 326, "iPhone9,3": 326, "iPhone9,2": 401, "iPhone9,4": 401,
        "iPhone8,1": 326, "iPhone8,2": 401, "iPhone8,4": 326,
        "iPhone7,2": 326, "iPhone7,1": 401,
    ]

    static let chipMap: [String: String] = [
        "iPhone17,1": "A18 Pro",
        "iPhone17,2": "A18 Pro",
        "iPhone17,3": "A18",
        "iPhone17,4": "A18",
        "iPhone17,5": "A18",
        "iPhone16,1": "A17 Pro",
        "iPhone16,2": "A17 Pro",
        "iPhone15,2": "A16",
        "iPhone15,3": "A16",
        "iPhone15,4": "A16",
        "iPhone15,5": "A16",
        "iPhone14,2": "A15",
        "iPhone14,3": "A15",
        "iPhone14,4": "A15",
        "iPhone14,5": "A15",
        "iPhone14,6": "A15",
        "iPhone13,1": "A14",
        "iPhone13,2": "A14",
        "iPhone13,3": "A14",
        "iPhone13,4": "A14",
        "iPhone12,1": "A13",
        "iPhone12,3": "A13",
        "iPhone12,5": "A13",
        "iPhone12,8": "A13",
        "iPhone11,2": "A12",
        "iPhone11,4": "A12",
        "iPhone11,6": "A12",
        "iPhone11,8": "A12",
        "iPhone10,3": "A11",
        "iPhone10,6": "A11",
        "iPhone10,1": "A11",
        "iPhone10,4": "A11",
        "iPhone10,2": "A11",
        "iPhone10,5": "A11",
        "iPhone9,1": "A10",
        "iPhone9,3": "A10",
        "iPhone9,2": "A10",
        "iPhone9,4": "A10",
        "iPhone8,1": "A9",
        "iPhone8,2": "A9",
        "iPhone8,4": "A9",
        "iPhone7,2": "A8",
        "iPhone7,1": "A8",
    ]
}
