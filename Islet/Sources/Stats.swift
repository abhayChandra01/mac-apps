import Foundation
import IOKit
import IOKit.ps

/// Direct kernel counters. Nothing here runs unless a view is showing the numbers.
struct Sample {
    var cpu = 0.0, gpu: Double?, memUsed = 0.0, memTotal = 0.0
    var netIn = 0.0, netOut = 0.0           // bytes per second
    var diskFree = 0.0, diskTotal = 0.0
    var battery: Int?, charging = false
    var mem: Double { memTotal > 0 ? memUsed / memTotal : 0 }
}

final class Sampler {
    private var lastTicks: (busy: UInt64, all: UInt64)?
    private var lastNet: (i: UInt64, o: UInt64, t: Double)?
    private let host = mach_host_self()
    private let total = Double(ProcessInfo.processInfo.physicalMemory)

    deinit { mach_port_deallocate(mach_task_self_, host) }

    /// `full` adds everything the closed notch does not show.
    func sample(full: Bool) -> Sample {
        var s = Sample()
        s.cpu = cpu()
        s.memTotal = total
        s.memUsed = memory()
        if full {
            s.gpu = gpu()
            (s.netIn, s.netOut) = network()
            (s.diskFree, s.diskTotal) = disk()
            (s.battery, s.charging) = Self.power()
        }
        return s
    }

    private func cpu() -> Double {
        var info = host_cpu_load_info(), n = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / 4)
        let rc = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { host_statistics(host, HOST_CPU_LOAD_INFO, $0, &n) } }
        guard rc == KERN_SUCCESS else { return 0 }
        let t = info.cpu_ticks                 // user, system, idle, nice
        let busy = UInt64(t.0) + UInt64(t.1) + UInt64(t.3), all = busy + UInt64(t.2)
        defer { lastTicks = (busy, all) }
        guard let l = lastTicks, all > l.all, busy >= l.busy else { return 0 }
        return Double(busy - l.busy) / Double(all - l.all)
    }

    private func memory() -> Double {
        var v = vm_statistics64(), n = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / 4)
        let rc = withUnsafeMutablePointer(to: &v) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { host_statistics64(host, HOST_VM_INFO64, $0, &n) } }
        guard rc == KERN_SUCCESS else { return 0 }
        // Same definition as Activity Monitor: app memory + wired + compressed.
        let app = Int64(v.internal_page_count) - Int64(v.purgeable_count)
        return Double(max(app, 0) + Int64(v.wire_count) + Int64(v.compressor_page_count)) * Double(vm_kernel_page_size)
    }

    private func gpu() -> Double? {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &it) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(it) }
        var best: Double?
        while case let s = IOIteratorNext(it), s != 0 {
            defer { IOObjectRelease(s) }
            guard let p = IORegistryEntryCreateCFProperty(s, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any],
                  let u = p["Device Utilization %"] as? NSNumber else { continue }
            best = max(best ?? 0, u.doubleValue / 100)
        }
        return best
    }

    private func network() -> (Double, Double) {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0], len = 0
        guard sysctl(&mib, 6, nil, &len, nil, 0) == 0, len > 0 else { return (0, 0) }
        var buf = [UInt8](repeating: 0, count: len)
        guard sysctl(&mib, 6, &buf, &len, nil, 0) == 0 else { return (0, 0) }
        var i: UInt64 = 0, o: UInt64 = 0
        buf.withUnsafeBytes { p in
            var at = 0
            while at + MemoryLayout<if_msghdr>.size <= len {
                let h = p.loadUnaligned(fromByteOffset: at, as: if_msghdr.self)
                if h.ifm_msglen == 0 { break }
                if Int32(h.ifm_type) == RTM_IFINFO2, at + MemoryLayout<if_msghdr2>.size <= len {
                    let m = p.loadUnaligned(fromByteOffset: at, as: if_msghdr2.self)
                    var name = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
                    if m.ifm_data.ifi_type == UInt8(IFT_ETHER), if_indextoname(UInt32(m.ifm_index), &name) != nil,
                       name[0] == 101, name[1] == 110 {        // en*: skips bridges, AWDL and VPN tunnels, which would count twice
                        i += m.ifm_data.ifi_ibytes; o += m.ifm_data.ifi_obytes
                    }
                }
                at += Int(h.ifm_msglen)
            }
        }
        let now = CFAbsoluteTimeGetCurrent()
        defer { lastNet = (i, o, now) }
        guard let l = lastNet, now > l.t, now - l.t < 5, i >= l.i, o >= l.o else { return (0, 0) }   // an old reading says nothing about now
        return (Double(i - l.i) / (now - l.t), Double(o - l.o) / (now - l.t))
    }

    private func disk() -> (Double, Double) {
        var s = statfs()
        guard statfs("/System/Volumes/Data", &s) == 0 || statfs("/", &s) == 0 else { return (0, 0) }
        return (Double(s.f_bavail) * Double(s.f_bsize), Double(s.f_blocks) * Double(s.f_bsize))
    }

    static func power() -> (Int?, Bool) {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return (nil, false) }
        for ps in list {
            guard let d = IOPSGetPowerSourceDescription(blob, ps)?.takeUnretainedValue() as? [String: Any],
                  d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType, let c = d[kIOPSCurrentCapacityKey] as? Int else { continue }
            return (c, d[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue)
        }
        return (nil, false)
    }

    /// This app's own memory as Activity Monitor reports it.
    static func ownFootprint() -> Double {
        var info = task_vm_info_data_t(), n = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / 4)
        let rc = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &n) } }
        return rc == KERN_SUCCESS ? Double(info.phys_footprint) : 0
    }
}

func bytes(_ v: Double, base: Double = 1000) -> String {
    let u = ["B", "KB", "MB", "GB", "TB"]
    var v = v, i = 0
    while v >= base && i < 4 { v /= base; i += 1 }
    if v >= 999.5 && i < 4 { v /= base; i += 1 }
    return (i < 2 || v >= 99.95 ? "\(Int(v.rounded()))" : "\(Int(v * 10) / 10).\(Int(v * 10) % 10)") + " " + u[i]
}
