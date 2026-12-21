#if !os(watchOS)
import Foundation
import KcSecretCrypto

public enum DisplayControl {
    public static let port: UInt16 = 49583
    public enum Failure: Error { case untrusted, stale }

    public struct Mode: Codable, Sendable, Identifiable, Equatable {
        public let id: Int32
        public let width, height, pixelWidth, pixelHeight, hz: Int
        public init(id: Int32, width: Int, height: Int, pixelWidth: Int, pixelHeight: Int, hz: Int) {
            self.id = id
            self.width = width
            self.height = height
            self.pixelWidth = pixelWidth
            self.pixelHeight = pixelHeight
            self.hz = hz
        }

        public var isHiDPI: Bool { pixelWidth > width || pixelHeight > height }

        /// Picks the best low-bandwidth (non-HiDPI preferred) mode near `targetWidth` for remote VNC sessions.
        public static func recommendedRemoteMode(in options: [Mode], targetWidth: Int) -> Mode? {
            guard !options.isEmpty else { return nil }
            let standard = options.filter { !$0.isHiDPI }
            let pool = standard.isEmpty ? options : standard

            if let exact = pool.filter({ $0.pixelWidth == targetWidth }).max(by: { $0.hz < $1.hz }) {
                return exact
            }
            let atOrBelow = pool.filter { $0.pixelWidth <= targetWidth }
            if let bestBelow = atOrBelow.max(by: {
                if $0.pixelWidth != $1.pixelWidth { return $0.pixelWidth < $1.pixelWidth }
                return $0.hz < $1.hz
            }) {
                return bestBelow
            }
            return pool.min(by: {
                if $0.pixelWidth != $1.pixelWidth { return $0.pixelWidth < $1.pixelWidth }
                return $0.hz > $1.hz
            })
        }
    }

    public enum Action: Codable, Sendable {
        case list
        case preview(token: UUID, mode: Int32)
        /// Adds a virtual portrait monitor that the physical displays mirror. Uses a `list` token.
        /// Like `preview`, it reverts unless kept; once kept it lasts while the device sends `renew`.
        case portrait(token: UUID, width: Int, height: Int)
        case keep(token: UUID)
        case restore(token: UUID)
        /// Extends a kept portrait monitor. The Mac removes it when renewals stop.
        case renew(token: UUID)
    }

    /// Portrait monitor size limits, in pixels. The Mac rejects anything outside them.
    public enum Portrait {
        public static let widths = 480...2400
        public static let heights = 640...3600
        /// Seconds between `renew` requests; the Mac waits three times this long.
        public static let renewInterval: Double = 20

        public static func isValid(width: Int, height: Int) -> Bool {
            widths.contains(width) && heights.contains(height) && height > width
        }

        /// Size for a portrait monitor that matches `safeArea` (points, either orientation),
        /// scaled by `scale` Mac pixels per point and rounded to even numbers.
        public static func size(fitting safeArea: (width: Double, height: Double), scale: Double) -> (width: Int, height: Int)? {
            let short = min(safeArea.width, safeArea.height), long = max(safeArea.width, safeArea.height)
            guard short > 0, scale > 0 else { return nil }
            func even(_ value: Double) -> Int { Int((value / 2).rounded()) * 2 }
            let size = (width: even(short * scale), height: even(long * scale))
            return isValid(width: size.width, height: size.height) ? size : nil
        }
    }

    public struct Request: Codable, Sendable {
        public let id: UUID
        public let mac, device: UUID
        public let action: Action
        public init(mac: UUID, device: UUID, action: Action) {
            id = UUID()
            self.mac = mac
            self.device = device
            self.action = action
        }
    }

    public enum Result: Codable, Sendable {
        case modes(token: UUID, current: Int32, options: [Mode])
        case previewing(token: UUID)
        case done
        case failed(String)
    }

    public struct Reply: Codable, Sendable {
        public let requestID: UUID
        public let result: Result
        public init(_ request: Request, result: Result) {
            requestID = request.id
            self.result = result
        }
    }

    /// Sign the exact encoded bytes, with a protocol-specific domain separator.
    public struct Packet: Codable, Sendable {
        private let body, signature: Data
        private static let domain = Data("RemoteSudo.display.v1\0".utf8)

        public init(_ value: some Encodable, signer: any DeviceSigningKeyProvider) throws {
            body = try JSONEncoder().encode(value)
            signature = try signer.sign(Self.domain + body)
        }

        public func request(mac: UUID, lookup: (UUID) -> Data?) throws -> Request {
            let request = try JSONDecoder().decode(Request.self, from: body)
            guard request.mac == mac, let key = lookup(request.device),
                  SoftwareDeviceKeyProvider.verify(signatureDER: signature, for: Self.domain + body, publicKeyX963: key)
            else { throw Failure.untrusted }
            return request
        }

        public func result(for request: Request, macKey: Data) throws -> Result {
            guard SoftwareDeviceKeyProvider.verify(signatureDER: signature, for: Self.domain + body, publicKeyX963: macKey)
            else { throw Failure.untrusted }
            let reply = try JSONDecoder().decode(Reply.self, from: body)
            guard reply.requestID == request.id else { throw Failure.stale }
            return reply.result
        }

        public func send(host: String, request: Request, macKey: Data) async throws -> Result {
            let frame = try PairingKeyExchange.frame(JSONEncoder().encode(self))
            let response = try await SealedFrameClient.send(frame, hosts: [host], port: DisplayControl.port,
                                                            connectTimeout: 4, replyTimeout: 8)
            return try JSONDecoder().decode(Self.self, from: response.reply).result(for: request, macKey: macKey)
        }
    }
}
#endif
