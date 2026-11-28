import Darwin
import Foundation
import FavenioRust

enum RustContent {
    enum Kind: UInt8 {
        case generation, position, preview
    }

    static func parse(_ kind: Kind, _ value: Any, encoding: String? = nil) -> [String: Any]? {
        guard let value = value as? [String: Any], JSONSerialization.isValidJSONObject(value),
              let input = try? JSONSerialization.data(withJSONObject: value, options: .withoutEscapingSlashes)
        else { return nil }
        return withSlice(input) { input in
            withSlice(Data((encoding ?? "").utf8)) { encoding in
                object(favenio_content_parse(kind.rawValue, input, encoding))
            }
        }
    }

    static func currentGeneration(_ path: Data, localOnly: Bool) -> [String: Any]? {
        withSlice(path) { object(favenio_content_current_generation($0, localOnly)) }
    }

    static func statGeneration(_ information: stat) -> [String: Any]? {
        let facts = FavenioContentStatFacts(
            device: UInt64(truncatingIfNeeded: information.st_dev),
            inode: information.st_ino,
            size: UInt64(truncatingIfNeeded: information.st_size),
            modified_seconds: Int64(information.st_mtimespec.tv_sec),
            modified_nanoseconds: Int64(information.st_mtimespec.tv_nsec),
            changed_seconds: Int64(information.st_ctimespec.tv_sec),
            changed_nanoseconds: Int64(information.st_ctimespec.tv_nsec)
        )
        return object(favenio_content_stat_generation(facts))
    }

    static func validateFinder(_ input: Data, size: Int?, modified: Double?, inArchive: Bool) -> Bool {
        withSlice(input) { bytes in
            favenio_content_validate_finder(bytes, inArchive, size != nil, Int64(size ?? 0),
                                            modified != nil, modified ?? 0)
        }
    }

    private static func withSlice<Result>(_ input: Data, _ use: (FavenioHitSlice) -> Result) -> Result {
        input.withUnsafeBytes { bytes in
            use(FavenioHitSlice(data: bytes.bindMemory(to: UInt8.self).baseAddress, count: bytes.count))
        }
    }

    private static func object(_ buffer: FavenioHitsBuffer) -> [String: Any]? {
        guard let address = buffer.data else { return nil }
        let data = Data(bytesNoCopy: address, count: buffer.count, deallocator: .custom { address, count in
            favenio_hits_buffer_free(FavenioHitsBuffer(data: address.assumingMemoryBound(to: UInt8.self), count: count))
        })
        return preservedJSONObject(data) as? [String: Any]
    }
}
