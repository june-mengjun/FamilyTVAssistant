import FamilyTVCore
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

@main
struct FamilyTVCLI {
    static func main() async {
        let command = CommandLine.arguments.dropFirst().first ?? "status"
        guard let suppliedIP = ProcessInfo.processInfo.environment["FAMILY_TV_IP"],
              let televisionIP = TelevisionAddress.normalized(suppliedIP) else {
            fputs("请设置 FAMILY_TV_IP 为目标电视的局域网 IPv4 地址。\n", stderr)
            exit(1)
        }
        let controller = DLNAController(televisionIP: televisionIP)

        do {
            switch command {
            case "native-check":
                try await NativeTVController(televisionIP: televisionIP).check()
                print("云视听原生控制连接正常（未播放）")
            case "status":
                let info = try await controller.transportInfo()
                print("\(info.state) / \(info.status) / speed=\(info.speed)")
            case "pause":
                try await controller.pause()
                print("已暂停")
            case "resume":
                try await controller.resume()
                print("已继续")
            case "stop":
                try await controller.stop()
                print("已停止")
            default:
                print("用法：family-tv [status|native-check|pause|resume|stop]")
            }
        } catch {
            fputs("失败：\(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }
}
