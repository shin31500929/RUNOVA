import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// 選んだ写真を、プロフィール画像として送れる形にする
public enum AvatarImage {
    public static let side = 512

    /// 中央を正方形に切り抜いた JPEG を返す。画像として読めなければ nil。
    /// 描き直すので、撮影場所などの付加情報は残らない。
    public static func jpeg(from data: Data) -> Data? {
        // 大きな写真でもメモリを使いすぎないよう、縮小しながら読み込む。向きの情報もここで反映する
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: side * 4,
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let full = CGFloat(side), width = CGFloat(image.width), height = CGFloat(image.height)
        let scale = full / min(width, height)
        // 透明な部分は白にする
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: full, height: full))
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: (full - width * scale) / 2, y: (full - height * scale) / 2, width: width * scale, height: height * scale))

        let output = NSMutableData()
        guard let square = context.makeImage(),
              let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, square, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }
}
