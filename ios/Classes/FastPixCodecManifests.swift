import AVFoundation
import Foundation
import VideoToolbox

/// Master playlists filtered to one video codec, by the URL playback opens.
///
/// AVPlayer has no codec preference: offered H.264 and H.265 it picks H.265.
/// Dart fetches the master, keeps only the preferred codec's variants and
/// registers the text here, before the engine builds its asset.
/// `FastPixCachingAssetHook` then creates that asset from a `data:` URL
/// holding the filtered text, so AVPlayer sees one codec only. The variant,
/// segment and key URLs inside are unchanged, so everything after the master
/// is fetched from FastPix as before.
@objc public class FastPixCodecManifests: NSObject {

    private static let lock = NSLock()
    private static var manifests: [String: String] = [:]

    /// Play [url] from [text] instead of fetching it.
    @objc public static func register(url: String, text: String) {
        lock.lock()
        manifests[url] = text
        lock.unlock()
    }

    @objc public static func clear(url: String) {
        lock.lock()
        manifests.removeValue(forKey: url)
        lock.unlock()
    }

    /// The `data:` URL to open in place of [url], or nil when [url] is not
    /// registered.
    @objc public static func dataURL(for url: URL) -> URL? {
        lock.lock()
        let text = manifests[url.absoluteString]
        lock.unlock()
        guard let text, let data = text.data(using: .utf8) else { return nil }
        return URL(string: "data:application/vnd.apple.mpegurl;base64,"
                   + data.base64EncodedString())
    }

    /// Whether [url] is registered, so a warm asset built from the full
    /// playlist is not reused for it.
    @objc public static func isRegistered(_ url: URL) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return manifests[url.absoluteString] != nil
    }

    /// Whether this device decodes H.265 in hardware.
    @objc public static func canDecodeHevc() -> Bool {
        VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)
    }

    /// What [item] says of the video it plays, for Dart to name the codec:
    /// `subtype`, the video format's four-character code (`hvc1`, `avc1`),
    /// when AVFoundation exposes it, and `indicatedBitrate`, the `BANDWIDTH`
    /// of the rendition it streams, which Dart matches to the manifest. Either
    /// may be missing; HLS items often carry no format description.
    static func playing(_ item: AVPlayerItem) -> [String: Any] {
        var answer: [String: Any] = [:]
        if let bitrate = item.accessLog()?.events.last?.indicatedBitrate, bitrate > 0 {
            answer["indicatedBitrate"] = bitrate
        }
        for track in item.tracks where track.isEnabled {
            guard let asset = track.assetTrack, asset.mediaType == .video,
                  let first = asset.formatDescriptions.first else { continue }
            let subtype = CMFormatDescriptionGetMediaSubType(first as! CMFormatDescription)
            answer["subtype"] = fourCharacterCode(subtype)
            break
        }
        return answer
    }

    private static func fourCharacterCode(_ code: FourCharCode) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8((code >> $0) & 0xFF) }
        return String(bytes: bytes, encoding: .ascii) ?? ""
    }
}
