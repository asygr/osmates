import OSMatesDomain

// What follows the paths on the command line: words, and key=value pairs.
struct ProbeOptions {
    var restores = false
    var network: NetworkSpec.Mode?
    // The control of the check that adbd's port is closed.
    var opensBridgePort = false
    var display = DisplaySpec(width: 720, height: 1280)
    var density = 320
    var recordedBuild: String?
    // The test tone and the test picture (TestSources.swift).
    var hasMicrophone = false
    var hasCamera = false
    var properties: [String: String] = [:]

    init(_ words: some Sequence<String>) throws {
        for word in words {
            let parts = word.split(separator: "=", maxSplits: 1).map(String.init)
            let value = parts.count > 1 ? parts[1] : ""
            switch parts.first {
            case "restore": restores = true
            case "open-bridge-port": opensBridgePort = true
            case "microphone": hasMicrophone = true
            case "camera": hasCamera = true
            case "network":
                guard let mode = NetworkSpec.Mode(rawValue: value) else { throw ProbeError.usage(word) }
                network = mode
            case "display":
                let size = value.split(separator: "x").compactMap { Int($0) }
                guard size.count == 2 else { throw ProbeError.usage(word) }
                display = DisplaySpec(width: size[0], height: size[1])
            case "recorded-build": recordedBuild = value
            case "density":
                guard let number = Int(value) else { throw ProbeError.usage(word) }
                density = number
            case let key? where key.hasPrefix("boot."): properties[String(key.dropFirst(5))] = value
            default: throw ProbeError.usage(word)
            }
        }
    }
}
