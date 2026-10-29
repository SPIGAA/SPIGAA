import Foundation

/// Reads the App Group entitlement from this process's own Mach-O signature.
/// SideStore may append the signing Team ID to the configured group identifier,
/// so a build-time constant is not sufficient for sideloaded builds.
enum WidgetAppGroupResolver {
    static func resolve(prefix: String, executableURL: URL) -> String? {
        guard let data = try? Data(contentsOf: executableURL),
              let slices = executableSlices(in: data) else { return nil }

        for slice in slices {
            guard let signature = codeSignature(in: slice),
                  let entitlements = entitlementPlist(in: signature),
                  let groups = entitlements["com.apple.security.application-groups"] as? [String],
                  let group = groups.first(where: { $0 == prefix || $0.hasPrefix(prefix + ".") }) else {
                continue
            }
            return group
        }
        return nil
    }

    private static func executableSlices(in data: Data) -> [Data]? {
        guard let magic = uint32(data, at: 0, bigEndian: true) else { return nil }
        let isFat = magic == 0xcafebabe || magic == 0xbebafeca
            || magic == 0xcafebabf || magic == 0xbfbafeca
        guard isFat else { return [data] }

        let bigEndian = magic == 0xcafebabe || magic == 0xcafebabf
        let is64 = magic == 0xcafebabf || magic == 0xbfbafeca
        guard let count = uint32(data, at: 4, bigEndian: bigEndian) else { return nil }
        let stride = is64 ? 32 : 20
        var slices: [Data] = []
        for index in 0..<Int(count) {
            let entry = 8 + index * stride
            let offset: UInt64?
            let size: UInt64?
            if is64 {
                offset = uint64(data, at: entry + 8, bigEndian: bigEndian)
                size = uint64(data, at: entry + 16, bigEndian: bigEndian)
            } else {
                offset = uint32(data, at: entry + 8, bigEndian: bigEndian).map(UInt64.init)
                size = uint32(data, at: entry + 12, bigEndian: bigEndian).map(UInt64.init)
            }
            guard let offset, let size,
                  offset <= UInt64(data.count), size <= UInt64(data.count) - offset else { continue }
            slices.append(data.subdata(in: Int(offset)..<Int(offset + size)))
        }
        return slices.isEmpty ? nil : slices
    }

    private static func codeSignature(in data: Data) -> Data? {
        guard let magic = uint32(data, at: 0, bigEndian: false) else { return nil }
        let is64 = magic == 0xfeedfacf || magic == 0xcffaedfe
        guard is64 || magic == 0xfeedface || magic == 0xcefaedfe,
              let commandCount = uint32(data, at: 16, bigEndian: false) else { return nil }

        var cursor = is64 ? 32 : 28
        for _ in 0..<Int(commandCount) {
            guard let command = uint32(data, at: cursor, bigEndian: false),
                  let commandSize = uint32(data, at: cursor + 4, bigEndian: false),
                  commandSize >= 8, cursor + Int(commandSize) <= data.count else { return nil }
            if command == 0x1d,
               let offset = uint32(data, at: cursor + 8, bigEndian: false),
               let size = uint32(data, at: cursor + 12, bigEndian: false),
               Int(offset) + Int(size) <= data.count {
                return data.subdata(in: Int(offset)..<(Int(offset) + Int(size)))
            }
            cursor += Int(commandSize)
        }
        return nil
    }

    private static func entitlementPlist(in signature: Data) -> [String: Any]? {
        guard uint32(signature, at: 0, bigEndian: true) == 0xfade0cc0,
              let count = uint32(signature, at: 8, bigEndian: true) else { return nil }
        for index in 0..<Int(count) {
            let entry = 12 + index * 8
            guard uint32(signature, at: entry, bigEndian: true) == 5,
                  let blobOffset = uint32(signature, at: entry + 4, bigEndian: true),
                  let blobLength = uint32(signature, at: Int(blobOffset) + 4, bigEndian: true),
                  blobLength >= 8,
                  Int(blobOffset) + Int(blobLength) <= signature.count else { continue }
            let plistData = signature.subdata(in: (Int(blobOffset) + 8)..<(Int(blobOffset) + Int(blobLength)))
            return (try? PropertyListSerialization.propertyList(from: plistData, format: nil)) as? [String: Any]
        }
        return nil
    }

    private static func uint32(_ data: Data, at offset: Int, bigEndian: Bool) -> UInt32? {
        guard offset >= 0, offset + 4 <= data.count else { return nil }
        let bytes = data[offset..<(offset + 4)]
        if bigEndian {
            return bytes.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        }
        return bytes.enumerated().reduce(UInt32(0)) { value, element in
            value | (UInt32(element.element) << (8 * element.offset))
        }
    }

    private static func uint64(_ data: Data, at offset: Int, bigEndian: Bool) -> UInt64? {
        guard offset >= 0, offset + 8 <= data.count else { return nil }
        let bytes = data[offset..<(offset + 8)]
        if bigEndian {
            return bytes.reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        }
        return bytes.enumerated().reduce(UInt64(0)) { value, element in
            value | (UInt64(element.element) << (8 * element.offset))
        }
    }
}
