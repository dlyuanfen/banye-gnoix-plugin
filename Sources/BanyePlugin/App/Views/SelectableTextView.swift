import SwiftUI
import UIKit

/// 可选中正文：长按选字，选字菜单在系统项（拷贝等）前增加「过滤」，
/// 点过滤把选中文字交给 onFilter（加入过滤词并应用到正文）。
struct SelectableTextView: UIViewRepresentable {
    let text: String
    let fontName: String
    let fontSize: Double
    let lineSpacing: Double
    let textColor: Color
    let background: Color
    let onFilter: (String) -> Void
    var scrollEnabled: Bool = true
    var inset: UIEdgeInsets = UIEdgeInsets(top: 16, left: 16, bottom: 32, right: 16)

    func makeCoordinator() -> Coordinator {
        Coordinator(onFilter: onFilter)
    }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isSelectable = true
        view.isScrollEnabled = scrollEnabled
        view.alwaysBounceVertical = scrollEnabled
        view.textContainerInset = inset
        view.textContainer.lineFragmentPadding = 0
        view.delegate = context.coordinator
        // 1.5.8：不按内容固有尺寸撑宽，严格服从 SwiftUI 给的宽度，
        // 否则正文重排错位、右侧被裁出屏幕。
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.textContainer.widthTracksTextView = true
        view.textContainer.lineBreakMode = .byCharWrapping
        return view
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.onFilter = onFilter
        view.backgroundColor = UIColor(background)
        let style = NSMutableParagraphStyle()
        style.lineSpacing = lineSpacing
        style.lineBreakMode = .byCharWrapping
        let attributed = NSAttributedString(string: text, attributes: [
            .font: UIFont(name: fontName, size: fontSize)
                ?? UIFont.systemFont(ofSize: fontSize),
            .foregroundColor: UIColor(textColor),
            .paragraphStyle: style
        ])
        // 内容没变不重设，避免选区被清掉
        if view.attributedText != attributed {
            view.attributedText = attributed
        }
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var onFilter: (String) -> Void

        init(onFilter: @escaping (String) -> Void) {
            self.onFilter = onFilter
        }

        /// 选字菜单：首项「过滤」，其后保留系统建议项（拷贝、查询等）。
        func textView(
            _ textView: UITextView,
            editMenuForTextIn range: NSRange,
            suggestedActions: [UIMenuElement]
        ) -> UIMenu? {
            let selected = (textView.text as NSString).substring(with: range)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !selected.isEmpty else { return UIMenu(children: suggestedActions) }
            let filter = UIAction(
                title: "过滤",
                image: UIImage(systemName: "line.3.horizontal.decrease.circle")
            ) { [weak self] _ in
                self?.onFilter(selected)
            }
            return UIMenu(children: [filter] + suggestedActions)
        }
    }
}
