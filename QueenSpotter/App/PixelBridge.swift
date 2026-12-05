import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import QueenCore
import UniformTypeIdentifiers
import VideoToolbox

/// Converts between Apple's image types and `PixelImage`, the plain image the
/// logic in QueenCore works on. Everything here is a pure function and safe to
/// call from any thread.
enum PixelBridge {

  // MARK: Into PixelImage

  /// A decoded stream frame as a `PixelImage`. `FrameDecoder` asks for 32-bit
  /// BGRA, which is copied directly; any other layout (a raw stream delivers
  /// the camera's own format) goes through Core Graphics.
  static func pixelImage(from pixelBuffer: CVPixelBuffer) -> PixelImage? {
    guard CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_32BGRA else {
      var converted: CGImage?
      _ = VTCreateCGImageFromCVPixelBuffer(pixelBuffer, options: nil, imageOut: &converted)
      return converted.flatMap { pixelImage(from: $0) }
    }
    CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
    guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
    let width = CVPixelBufferGetWidth(pixelBuffer)
    let height = CVPixelBufferGetHeight(pixelBuffer)
    let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
    guard width > 0, height > 0, bytesPerRow >= width * 4 else { return nil }
    let bytes = [UInt8](UnsafeRawBufferPointer(start: base, count: bytesPerRow * height))
    return PixelImage(width: width, height: height, bytesPerRow: bytesPerRow, format: .bgra, bytes: bytes)
  }

  /// A JPEG or HEIC photo as a `PixelImage`, turned upright according to its
  /// EXIF orientation. Nil when the data is not an image.
  static func pixelImage(fromEncoded data: Data) -> PixelImage? {
    guard let image = cgImage(fromEncoded: data) else { return nil }
    return pixelImage(from: image)
  }

  /// A `CGImage` as an RGBA `PixelImage`.
  static func pixelImage(from image: CGImage) -> PixelImage? {
    let width = image.width, height = image.height
    guard width > 0, height > 0 else { return nil }
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
      guard
        let context = CGContext(
          data: buffer.baseAddress, width: width, height: height,
          bitsPerComponent: 8, bytesPerRow: width * 4,
          space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
      else { return false }
      context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
      return true
    }
    guard drawn else { return nil }
    return PixelImage(width: width, height: height, format: .rgba, bytes: bytes)
  }

  /// Decodes a JPEG or HEIC at full size and applies its EXIF orientation.
  static func cgImage(fromEncoded data: Data) -> CGImage? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
    let width = properties?[kCGImagePropertyPixelWidth] as? Int ?? 0
    let height = properties?[kCGImagePropertyPixelHeight] as? Int ?? 0
    let longSide = max(width, height)
    guard longSide > 0 else { return CGImageSourceCreateImageAtIndex(source, 0, nil) }
    // A "thumbnail" as large as the image itself is how ImageIO hands back a
    // full-size picture with the orientation already applied.
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: longSide,
    ]
    return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
      ?? CGImageSourceCreateImageAtIndex(source, 0, nil)
  }

  // MARK: Out of PixelImage

  /// A `PixelImage` as a `CGImage`, for drawing on screen or encoding.
  static func cgImage(from image: PixelImage) -> CGImage? {
    let info: UInt32
    switch image.format {
    case .rgba:
      info = CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    case .bgra:
      info = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
    }
    // PixelImage allows the last row to stop at the last pixel; Core Graphics
    // wants every row whole.
    var bytes = image.bytes
    let needed = image.bytesPerRow * image.height
    if bytes.count < needed {
      bytes.append(contentsOf: [UInt8](repeating: 0, count: needed - bytes.count))
    }
    guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
    return CGImage(
      width: image.width, height: image.height,
      bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: image.bytesPerRow,
      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGBitmapInfo(rawValue: info),
      provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
  }

  /// The whole image as JPEG.
  static func jpeg(from image: PixelImage, quality: Double = Tuning.jpegQuality) -> Data? {
    cgImage(from: image).flatMap { jpeg(from: $0, quality: quality) }
  }

  /// Part of the image as JPEG: a pass 1 tile (no `outputSize`, so the pixels
  /// are sent exactly as captured) or a pass 2 crop (`outputSize` set, so the
  /// crop is enlarged with smooth interpolation).
  ///
  /// The rectangle is clamped to the image. Nil when none of it is inside.
  static func jpeg(
    from image: PixelImage, crop rect: PixelRect, outputSize: PixelSize? = nil,
    quality: Double = Tuning.jpegQuality
  ) -> Data? {
    guard let cropped = image.crop(rect), let source = cgImage(from: cropped) else { return nil }
    guard let size = outputSize, size.width != cropped.width || size.height != cropped.height else {
      return jpeg(from: source, quality: quality)
    }
    guard size.width > 0, size.height > 0,
      let context = CGContext(
        data: nil, width: size.width, height: size.height,
        bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    else { return nil }
    context.interpolationQuality = .high
    context.draw(source, in: CGRect(x: 0, y: 0, width: size.width, height: size.height))
    return context.makeImage().flatMap { jpeg(from: $0, quality: quality) }
  }

  static func jpeg(from image: CGImage, quality: Double = Tuning.jpegQuality) -> Data? {
    let data = NSMutableData()
    guard
      let destination = CGImageDestinationCreateWithData(
        data as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil)
    else { return nil }
    let options = [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
    CGImageDestinationAddImage(destination, image, options)
    guard CGImageDestinationFinalize(destination) else { return nil }
    return data as Data
  }
}

extension PixelBridge {
  /// A saved photo shrunk for the screen and turned upright, without ever
  /// decoding it at full size (a full photo is tens of megabytes decoded).
  static func thumbnail(at url: URL, maxPixelSize: Int) -> CGImage? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
    ]
    return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
  }
}
