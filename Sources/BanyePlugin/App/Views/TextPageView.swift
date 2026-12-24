import SwiftUI
import CoreText

/// 绘制分页器生成的原始文字范围，尺寸与分页时保持一致；
/// 1.5.4 起正文不画图片；此视图已不再被阅读页使用。
struct TextPageView: UIViewRepresentable {
    let pagination: TextPagination
    let page: Int
    let color: Color
    var background: Color = .clear

    func makeUIView(context: Context) -> PageCanvas {
        let view = PageCanvas()
        view.isOpaque = true
        view.isUserInteractionEnabled = false
        // 预渲染为位图：翻页动画只移动图层，不逐帧重绘 CoreText 文字
        view.contentScaleFactor = UIScreen.main.scale
        return view
    }

    func updateUIView(_ view: PageCanvas, context: Context) {
        let textColor = UIColor(color)
        // 拖动只改变页面的位置；正文、页码、颜色或图片就绪状态没变时无需重新绘制。
        view.backgroundColor = UIColor(background)
        guard view.pagination !== pagination || view.page != page
            || view.textColor != textColor else { return }
        view.pagination = pagination
        view.page = page
        view.textColor = textColor
        view.setNeedsDisplay()
    }
}

final class PageCanvas: UIView {
    var pagination: TextPagination?
    var page = 0
    var textColor = UIColor.label

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext(), let pagination,
              let frame = pagination.frame(at: page) else { return }
        context.saveGState()
        context.textMatrix = .identity
        context.translateBy(x: 0, y: pagination.layout.height)
        context.scaleBy(x: 1, y: -1)
        context.setFillColor(textColor.cgColor)
        CTFrameDraw(frame, context)
        context.restoreGState()

    }
}
