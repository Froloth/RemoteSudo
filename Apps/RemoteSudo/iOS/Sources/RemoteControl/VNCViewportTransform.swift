import CoreGraphics
import simd

/// Shared geometry transform for aspect-fit scaling, pinch-to-zoom, and pan across
/// both the Metal vertex shader and touch/trackpad coordinate mapping.
struct VNCViewportTransform: Equatable, Sendable {
    struct Insets: Equatable, Sendable {
        var top: CGFloat = 0, left: CGFloat = 0, bottom: CGFloat = 0, right: CGFloat = 0
    }

    var viewSize: CGSize = .zero
    /// Safe-area insets: the remote screen fits inside them (Dynamic Island, home indicator),
    /// while a zoomed screen still pans under them.
    var contentInsets = Insets()
    var framebufferSize: CGSize = .zero
    var fillsView = false
    var zoomScale: CGFloat = 1.0
    var panOffset: CGSize = .zero // In view points

    static let minZoom: CGFloat = 1.0
    static let maxZoom: CGFloat = 6.0

    /// The area the remote screen fits into: the view minus `contentInsets`.
    var contentArea: CGRect {
        let width = viewSize.width - contentInsets.left - contentInsets.right
        let height = viewSize.height - contentInsets.top - contentInsets.bottom
        guard width > 0, height > 0 else { return CGRect(origin: .zero, size: viewSize) }
        return CGRect(x: contentInsets.left, y: contentInsets.top, width: width, height: height)
    }

    /// The aspect-fitted content size at `zoomScale == 1.0` in view points.
    var baseFittedSize: CGSize {
        let area = contentArea.size
        guard area.width > 0, area.height > 0,
              framebufferSize.width > 0, framebufferSize.height > 0 else {
            return .zero
        }
        let scale = min(area.width / framebufferSize.width, area.height / framebufferSize.height)
        return CGSize(width: framebufferSize.width * scale, height: framebufferSize.height * scale)
    }

    /// The displayed remote screen rectangle in UIKit view points (origin top-left).
    var contentRect: CGRect {
        let base = baseFittedSize
        guard base.width > 0, base.height > 0 else { return .zero }
        let scaledW = base.width * zoomScale
        let scaledH = base.height * zoomScale
        let area = contentArea
        let originX = area.midX - scaledW * 0.5 + panOffset.width
        let originY = area.midY - scaledH * 0.5 + panOffset.height
        return CGRect(x: originX, y: originY, width: scaledW, height: scaledH)
    }

    /// Clamps `zoomScale` and `panOffset` so the framebuffer stays comfortably within view bounds.
    mutating func clamp() {
        let base = baseFittedSize
        let area = contentArea.size
        if fillsView, base.width > 0, base.height > 0 {
            zoomScale = max(area.width / base.width, area.height / base.height)
        } else {
            zoomScale = min(max(zoomScale, Self.minZoom), Self.maxZoom)
        }
        let scaledW = base.width * zoomScale
        let scaledH = base.height * zoomScale
        let maxPanX = max(0, (scaledW - area.width) * 0.5)
        let maxPanY = max(0, (scaledH - area.height) * 0.5)
        panOffset.width = min(max(panOffset.width, -maxPanX), maxPanX)
        panOffset.height = min(max(panOffset.height, -maxPanY), maxPanY)
    }

    mutating func fill() {
        fillsView = true
        panOffset = .zero
        clamp()
    }

    mutating func reveal(_ pixel: CGPoint) {
        guard zoomScale > 1, let point = remotePixelToViewPoint(pixel) else { return }
        let area = contentArea
        let inset = min(area.width, area.height) * 0.05
        let x = min(max(point.x, area.minX + inset), area.maxX - inset)
        let y = min(max(point.y, area.minY + inset), area.maxY - inset)
        panOffset.width += x - point.x
        panOffset.height += y - point.y
        clamp()
    }

    mutating func reset() {
        fillsView = false
        zoomScale = 1.0
        panOffset = .zero
    }

    /// Converts a UIKit view point (top-left origin) to clamped remote framebuffer pixel coordinates.
    func viewPointToRemotePixel(_ point: CGPoint) -> CGPoint? {
        let rect = contentRect
        guard rect.width > 0, rect.height > 0,
              framebufferSize.width > 0, framebufferSize.height > 0 else {
            return nil
        }
        let u = (point.x - rect.minX) / rect.width
        let v = (point.y - rect.minY) / rect.height
        let clampedU = min(max(u, 0), 1)
        let clampedV = min(max(v, 0), 1)
        let px = clampedU * max(0, framebufferSize.width - 1)
        let py = clampedV * max(0, framebufferSize.height - 1)
        return CGPoint(x: px, y: py)
    }

    /// Converts a remote framebuffer pixel coordinate to a UIKit view point (top-left origin).
    func remotePixelToViewPoint(_ pixel: CGPoint) -> CGPoint? {
        let rect = contentRect
        guard rect.width > 0, rect.height > 0,
              framebufferSize.width > 0, framebufferSize.height > 0 else {
            return nil
        }
        let u = pixel.x / max(1, framebufferSize.width - 1)
        let v = pixel.y / max(1, framebufferSize.height - 1)
        return CGPoint(x: rect.minX + u * rect.width, y: rect.minY + v * rect.height)
    }

    /// Computes Metal NDC `scale` and `offset` uniforms matching `contentRect`.
    func metalUniforms() -> (scale: SIMD2<Float>, offset: SIMD2<Float>) {
        guard viewSize.width > 0, viewSize.height > 0 else {
            return (SIMD2<Float>(1, 1), SIMD2<Float>(0, 0))
        }
        let rect = contentRect
        guard rect.width > 0, rect.height > 0 else {
            return (SIMD2<Float>(0, 0), SIMD2<Float>(0, 0))
        }
        let scaleX = Float(rect.width / viewSize.width)
        let scaleY = Float(rect.height / viewSize.height)
        // UIKit Y increases downward; Metal NDC Y increases upward.
        let centerX = rect.midX
        let centerY = rect.midY
        let ndcOffsetX = Float((centerX / viewSize.width) * 2.0 - 1.0)
        let ndcOffsetY = Float(1.0 - (centerY / viewSize.height) * 2.0)
        return (SIMD2<Float>(scaleX, scaleY), SIMD2<Float>(ndcOffsetX, ndcOffsetY))
    }
}
