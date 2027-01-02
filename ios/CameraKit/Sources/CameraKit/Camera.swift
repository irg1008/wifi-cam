import Foundation

/// Cameras of one brand connect the same way, so far. The photos say which model took them.
public enum Brand: String, CaseIterable, Codable, Identifiable, Sendable {
    // What earlier versions of the app saved, when each brand had one camera.
    case fujifilm = "x30", nikon = "d5300", panasonic = "gx8"

    public var id: String { rawValue }

    public var name: String {
        switch self {
        case .fujifilm: "Fujifilm"
        case .nikon: "Nikon"
        case .panasonic: "Panasonic"
        }
    }

    /// The models tried for real. Others may work.
    public var tested: [String] {
        switch self {
        case .fujifilm: ["X30"]
        case .nikon: ["D5300", "1 V3"]
        case .panasonic: ["GX8"]
        }
    }

    public var sendsRAW: Bool { self != .fujifilm }

    /// Used when the camera doesn't say how big a file is. Measured on the real cameras.
    func typicalSize(_ kind: CameraFile.Kind) -> Int {
        switch (self, kind) {
        case (_, .video): 100_000_000
        case (.fujifilm, _): 5_800_000
        case (.panasonic, .jpeg): 6_400_000
        case (.nikon, .jpeg): 10_600_000
        case (_, .raw): 23_900_000
        }
    }

    /// Bytes per second, measured on the real cameras.
    func typicalSpeed(_ kind: CameraFile.Kind) -> Double {
        switch (self, kind) {
        case (.panasonic, .jpeg), (.panasonic, .video): 1_200_000
        case (.panasonic, .raw): 600_000
        default: 1_900_000
        }
    }

    public func estimate(_ files: [CameraFile]) -> (bytes: Int, seconds: Double) {
        files.reduce(into: (0, 0)) { total, file in
            // The GX8 sends the whole RAW, and the Nikons only the JPEG inside it.
            let kind = file.isFromRAW && self == .panasonic ? .raw : file.kind
            let bytes = file.size ?? (file.isFromRAW && self == .nikon ? 3_200_000 : typicalSize(kind))
            total.bytes += bytes
            total.seconds += Double(bytes) / typicalSpeed(kind)
        }
    }

    public func makeSession(_ endpoint: Endpoint? = nil) -> any CameraSession {
        let endpoint = endpoint ?? .real(self)
        return switch self {
        case .fujifilm: X30Camera(endpoint)
        case .nikon: NikonCamera(endpoint)
        case .panasonic: LumixCamera(endpoint)
        }
    }
}

public struct Endpoint: Sendable {
    public var host: String
    /// The X30 also uses the two ports after this one.
    public var port: UInt16
    /// Only the GX8 has a separate port for its photo list.
    public var listPort: UInt16
    /// How long to keep trying to reach the camera.
    public var patience: Double
    /// The pause between a request and its data. The X30 ignores them when they arrive together.
    var dataGap = Duration.milliseconds(50)
    /// Seconds to wait for the X30's first answer. Something else, like a router, may have its address.
    var firstAnswer = 15.0

    public init(host: String, port: UInt16, listPort: UInt16 = 0, patience: Double = 30) {
        self.host = host
        self.port = port
        self.listPort = listPort
        self.patience = patience
    }

    static func real(_ brand: Brand) -> Endpoint {
        switch brand {
        case .fujifilm: Endpoint(host: "192.168.0.1", port: 55740)
        case .nikon: Endpoint(host: "192.168.1.1", port: 15740)
        case .panasonic: Endpoint(host: "192.168.54.1", port: 80, listPort: 60606)
        }
    }

    /// The simulated cameras in ios/Tests/fake_cameras.py. There are three Nikons, one of which hangs up.
    /// The GX8 has its real address, since iOS allows plain HTTP to that one only.
    public static func simulated(_ brand: Brand, isV3: Bool = false, isFlaky: Bool = false) -> Endpoint {
        // On a real iPhone, the fake cameras run on a computer next to it.
        let computer = ProcessInfo.processInfo.environment["CAMERA_HOST"]
        switch brand {
        case .fujifilm:
            // A busy test computer can take a while to read the first packet.
            var endpoint = Endpoint(host: computer ?? "127.0.0.1", port: 55740, patience: 10)
            endpoint.dataGap = .milliseconds(250)
            return endpoint
        case .nikon: return Endpoint(host: computer ?? "127.0.0.1", port: isFlaky ? 15742 : isV3 ? 15741 : 15740, patience: 10)
        case .panasonic: return Endpoint(host: computer ?? "192.168.54.1", port: 8054, listPort: 8054, patience: 10)
        }
    }
}

public struct CameraFile: Hashable, Sendable {
    public enum Kind: Hashable, Sendable { case jpeg, raw, video }
    enum Location: Hashable, Sendable {
        case handle(UInt32)
        case url(URL)
    }

    public let kind: Kind
    public let name: String
    /// Nil when the camera doesn't say before the download.
    public let size: Int?
    let location: Location
    /// The camera has only the RAW, so this JPEG has to come out of it.
    public private(set) var isFromRAW = false

    public func with(size: Int) -> CameraFile {
        var copy = CameraFile(kind: kind, name: name, size: size, location: location)
        copy.isFromRAW = isFromRAW
        return copy
    }

    fileprivate var asJPEG: CameraFile {
        var copy = CameraFile(
            kind: .jpeg, name: name.replacing(/\.[^.]*$/, with: "") + ".JPG", size: nil, location: location
        )
        copy.isFromRAW = true
        return copy
    }

    init(kind: Kind, name: String, size: Int?, location: Location) {
        self.kind = kind
        self.name = name
        self.size = size
        self.location = location
    }
}

/// One press of the shutter: a JPEG, a RAW, or both. Or one video.
public struct Shot: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let date: Date?
    public let width: Int?
    public let height: Int?
    public internal(set) var jpeg: CameraFile?
    public internal(set) var raw: CameraFile?
    public internal(set) var video: CameraFile?
    /// Nil when the camera has no small picture of it.
    let thumbnail: CameraFile.Location?
    let preview: CameraFile.Location?
    /// How the camera was held, as in EXIF. Thumbnails don't say it themselves.
    var orientation = 1

    /// The files to download, or the only one there is when the preferred kind is missing.
    public func files(for format: DownloadFormat) -> [CameraFile] {
        if let video { return [video] }
        return switch format {
        case .jpeg: [jpeg ?? raw?.asJPEG].compactMap(\.self)
        case .raw: [raw ?? jpeg].compactMap(\.self)
        case .both: [jpeg, raw].compactMap(\.self)
        }
    }
}

public enum DownloadFormat: String, CaseIterable, Sendable {
    case jpeg = "JPEG", raw = "RAW", both = "JPEG + RAW"
}

public enum ConnectionStep: Sendable {
    case reaching, waitingForCamera, preparing
}

public struct DownloadedFile: Sendable {
    public let url: URL
    /// The camera sent a smaller copy instead of the original.
    public let isReduced: Bool
}

/// Bytes of one file so far.
public struct Received: Sendable {
    public let done: Int
    /// Nil when the camera doesn't say.
    public let total: Int?
}

public typealias ProgressHandler = @Sendable (Received) -> Void

/// A connection to one camera. It only reads: nothing here deletes, changes or takes photos.
public protocol CameraSession: Actor {
    func connect(step: @escaping @Sendable (ConnectionStep) -> Void) async throws
    /// Such as "Nikon D5300". Nil when neither the camera nor this photo says it.
    func model(from shot: Shot?) async throws -> String?
    /// The next photos, newest first. Empty when there are no more.
    func nextShots(_ limit: Int) async throws -> [Shot]
    func thumbnail(of shot: Shot) async throws -> Data
    /// A larger JPEG for viewing.
    func preview(of shot: Shot) async throws -> Data
    /// The start of the original file, which says how the photo was taken.
    func beginning(of shot: Shot) async throws -> Data
    func download(_ file: CameraFile, to folder: URL, progress: @escaping ProgressHandler) async throws -> DownloadedFile
    /// For files listed without their size. Nil when the camera doesn't say.
    func size(of file: CameraFile) async throws -> Int?
    func disconnect() async
}

extension CameraSession {
    public func size(of file: CameraFile) async throws -> Int? { file.size }

    public func model(from shot: Shot?) async throws -> String? {
        guard let shot else { return nil }
        return ShotDetails(try await beginning(of: shot))?.camera
    }
}

/// Enough for the details in every sample file, which end within 5 KB.
let beginningLength = 16384

public enum CameraError: LocalizedError, Equatable {
    case unreachable
    case notAllowed
    case wrongMode(String)
    case connectionLost
    case refused(String)
    case incomplete(String)
    case tooLarge(String)
    case noJPEG(String)

    public var errorDescription: String? {
        switch self {
        case .unreachable:
            String(localized: """
                The camera isn't answering. Check that this iPhone is on the camera's wifi, that any VPN is off, \
                and that Local Network is allowed for this app in Settings.
                """, bundle: .main)
        case .notAllowed: String(localized: "The camera didn't allow the connection. Press OK on the camera and try again.", bundle: .main)
        case .wrongMode(let help): help
        case .connectionLost: String(localized: "The connection to the camera was lost.", bundle: .main)
        case .refused(let detail): String(localized: "The camera refused a request (\(detail)).", bundle: .main)
        case .incomplete(let name): String(localized: "\(name) didn't arrive complete.", bundle: .main)
        case .noJPEG(let name):
            String(localized: "\(name) can't be made from its RAW file on this iPhone. Choose RAW to get the original.", bundle: .main)
        case .tooLarge(let name): String(localized: "\(name) is over 4 GB, too large for this camera to send over wifi.", bundle: .main)
        }
    }
}
