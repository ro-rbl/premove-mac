import Foundation
import CoreGraphics
import ImageIO

/// Finds Mission Control's "+" (add a desktop) in a screenshot.
///
/// Mission Control exposes nothing to Accessibility on macOS 27, and the "+"
/// moves: measured at 78pt below the top of an iMac (main display, 1920x1080)
/// and 102pt below the top of a MacBook (not main), against 126pt on the same
/// MacBook as main. A fixed spot clicks empty strip on the iMac. It is always 26pt in from the display's
/// right edge, a thin white cross about 20pt across, so: look for exactly one
/// horizontal and one vertical white stroke of that size crossing at one point
/// in the display's right-hand strip. Anything else — no cross, two crosses,
/// a white blob of snow — is "not found", never a guess.
public enum PlusFinder {

    /// Luminance 0–255, row-major, of a CGImage (any colour space, drawn to RGBA).
    public static func brightness(of image: CGImage) -> (pixels: [UInt8], width: Int, height: Int) {
        let width = image.width, height = image.height
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = rgba.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return ([], 0, 0) }
        var luma = [UInt8](repeating: 0, count: width * height)
        for i in 0..<(width * height) {
            let r = Double(rgba[i * 4]), g = Double(rgba[i * 4 + 1]), b = Double(rgba[i * 4 + 2])
            luma[i] = UInt8(min(255, 0.299 * r + 0.587 * g + 0.114 * b))
        }
        return (luma, width, height)
    }

    /// The "+"'s centre in points from the image's top-left, or nil.
    /// Searches only the rightmost `rightStripPoints` of the image.
    public static func find(brightness pixels: [UInt8], width: Int, height: Int, pointsPerPixel: Double,
                            rightStripPoints: Double = 80) -> (x: Double, y: Double)? {
        guard width > 0, height > 0, pixels.count >= width * height, pointsPerPixel > 0 else { return nil }
        let white: UInt8 = 215
        let stroke = (14.0 / pointsPerPixel)...(28.0 / pointsPerPixel)   // run length, in pixels
        let firstColumn = max(0, width - Int(rightStripPoints / pointsPerPixel))
        func lit(_ x: Int, _ y: Int) -> Bool { pixels[y * width + x] >= white }

        func verticalRun(atColumn x: Int, through y: Int) -> (top: Int, bottom: Int) {
            var top = y, bottom = y
            while top > 0, lit(x, top - 1) { top -= 1 }
            while bottom < height - 1, lit(x, bottom + 1) { bottom += 1 }
            return (top, bottom)
        }

        var centres: [(x: Double, y: Double)] = []
        for y in 0..<height {
            var x = firstColumn
            while x < width {
                guard lit(x, y) else { x += 1; continue }
                let start = x
                while x < width, lit(x, y) { x += 1 }
                let length = Double(x - start)
                guard stroke.contains(length) else { continue }
                let mid = (start + x - 1) / 2
                let run = verticalRun(atColumn: mid, through: y)
                let tall = Double(run.bottom - run.top + 1)
                // A cross: the vertical stroke is as long as the horizontal one
                // and centred on this row.
                guard stroke.contains(tall), abs(tall - length) <= 4.0 / pointsPerPixel,
                      abs(Double(run.top + run.bottom) / 2 - Double(y)) <= 2.5 / pointsPerPixel else { continue }
                centres.append((Double(start + x - 1) / 2 * pointsPerPixel,
                                Double(run.top + run.bottom) / 2 * pointsPerPixel))
            }
        }
        guard let first = centres.first else { return nil }
        // The stroke is a few pixels thick, so one "+" yields a few rows; all of
        // them must agree, or there is more than one cross and nothing is clicked.
        guard centres.allSatisfy({ abs($0.x - first.x) <= 3 && abs($0.y - first.y) <= 3 }) else { return nil }
        let n = Double(centres.count)
        return (centres.map(\.x).reduce(0, +) / n, centres.map(\.y).reduce(0, +) / n)
    }

    /// A screenshot of `rect` (global points, top-left origin), via the system
    /// `screencapture` tool. Needs Screen Recording; without it the image can
    /// come back as wallpaper only, which `find` reports as not found.
    public static func capture(_ rect: CGRect) -> CGImage? {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("premove-plus-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: file) }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        task.arguments = ["-x", "-R",
                          "\(Int(rect.minX)),\(Int(rect.minY)),\(Int(rect.width)),\(Int(rect.height))", file.path]
        do { try task.run() } catch { return nil }
        let deadline = Date().addingTimeInterval(5)
        while task.isRunning, Date() < deadline { usleep(50_000) }
        if task.isRunning { task.terminate(); return nil }
        guard task.terminationStatus == 0,
              let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// Where the "+" is on screen now, for the display at `bounds` (global
    /// points), or nil. Screenshots the display's top-right 80x260pt.
    public static func locate(onDisplayBounds bounds: CGRect) -> CGPoint? {
        let region = CGRect(x: bounds.maxX - 80, y: bounds.minY, width: 80, height: 260)
        guard let image = capture(region) else { return nil }
        let (pixels, width, height) = brightness(of: image)
        guard let plus = find(brightness: pixels, width: width, height: height,
                              pointsPerPixel: region.width / Double(max(width, 1))) else { return nil }
        return CGPoint(x: region.minX + plus.x, y: region.minY + plus.y)
    }
}
