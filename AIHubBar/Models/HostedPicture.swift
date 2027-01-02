import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A picture that goes with a message. A dropped file is read only when the message is sent.
struct HostedPicture: Identifiable, Equatable, Sendable {
    enum Source: Equatable, Sendable { case file(URL), data(Data) }

    let id = UUID()
    let source: Source
    let name: String

    static let limit = 10
    /// The API's own limits: 5 MB a picture as base64, and nothing gained past this side.
    static let bytesLimit = 3_700_000, sideLimit = 2000

    static func isPicture(_ url: URL) -> Bool {
        UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true
    }

    /// The same read and made to fit, away from the main actor: what is sent or waits in line no longer needs its file.
    func ready() -> HostedPicture? {
        encoded().map { HostedPicture(source: .data($0.data), name: name) }
    }

    /// The picture as Claude takes it, made smaller or another kind when it must be; nil — it is no picture.
    func encoded() -> (type: String, data: Data)? {
        let data: Data
        switch source {
        case .data(let bytes): data = bytes
        case .file(let url):
            guard let bytes = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
            data = bytes
        }
        guard let image = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(image) > 0 else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any]
        let side = max(properties?[kCGImagePropertyPixelWidth] as? Int ?? 0, properties?[kCGImagePropertyPixelHeight] as? Int ?? 0)
        let kinds = [UTType.png.identifier: "image/png", UTType.jpeg.identifier: "image/jpeg", UTType.gif.identifier: "image/gif",
                     UTType.webP.identifier: "image/webp"]
        if let type = (CGImageSourceGetType(image) as String?).flatMap({ kinds[$0] }), data.count <= Self.bytesLimit, side <= Self.sideLimit {
            return (type, data)
        }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: min(max(side, 1), Self.sideLimit)]
        guard let small = CGImageSourceCreateThumbnailAtIndex(image, 0, options as CFDictionary) else { return nil }
        let out = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(target, small, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(target), out.length <= Self.bytesLimit else { return nil }
        return ("image/jpeg", out as Data)
    }
}
