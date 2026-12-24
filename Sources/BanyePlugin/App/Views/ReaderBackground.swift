import SwiftUI
import UIKit

/// 自定义阅读背景图：图片文件持久化在 Documents，重启/更新后仍在。
/// 选图时缩放压缩后存 JPEG，避免原图过大拖慢翻页。
@MainActor
final class ReaderBackgroundStore: ObservableObject {
    static let shared = ReaderBackgroundStore()

    @Published private(set) var image: UIImage?
    /// 图片变更计数：整页 Equatable 视图靠它感知背景变化
    @Published private(set) var revision = 0

    private var fileURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("reader-background.jpg")
    }

    private init() {
        if let data = try? Data(contentsOf: fileURL) {
            image = UIImage(data: data)
        }
    }

    var hasImage: Bool { image != nil }
    var storedData: Data? { try? Data(contentsOf: fileURL) }

    /// 保存用户选的图片数据；成功返回 true
    @discardableResult
    func save(_ data: Data) -> Bool {
        guard let original = UIImage(data: data) else { return false }
        let scaled = Self.downscaled(original, maxDimension: 1800)
        guard let jpeg = scaled.jpegData(compressionQuality: 0.85) else { return false }
        do {
            try jpeg.write(to: fileURL, options: .atomic)
        } catch {
            return false
        }
        image = UIImage(data: jpeg) ?? scaled
        revision += 1
        return true
    }

    func clear() {
        try? FileManager.default.removeItem(at: fileURL)
        image = nil
        revision += 1
    }

    private static func downscaled(_ image: UIImage, maxDimension: CGFloat) -> UIImage {
        let size = image.size
        let longest = max(size.width, size.height)
        guard longest > maxDimension, longest > 0 else { return image }
        let scale = maxDimension / longest
        let target = CGSize(width: size.width * scale, height: size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
    }
}

/// 阅读背景：有自定义图时全屏铺满（scaledToFill 裁剪），否则用主题色。
struct ReaderBackgroundView: View {
    let fallback: Color
    @ObservedObject private var store = ReaderBackgroundStore.shared

    var body: some View {
        ZStack {
            fallback
            if let image = store.image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            }
        }
        .ignoresSafeArea()
        .clipped()
    }
}
