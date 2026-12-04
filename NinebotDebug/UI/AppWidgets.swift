import UIKit

// MARK: - Card

/// `createCardBackground(fill, stroke, radiusDp)`: a rounded rectangle with a
/// one-point border. Every card, pill and popup in the original used one.
///
/// Android added children to a vertical `LinearLayout` and expressed the gaps as
/// `bottomMargin` on each child. A `UIStackView` with `setCustomSpacing` maps
/// that 1:1 and keeps a single source of truth for the vertical rhythm.
final class CardView: UIView {
    private let content = UIStackView()
    private var lastArranged: UIView?

    init(fill: UIColor, stroke: UIColor, radius: CGFloat, padding: UIEdgeInsets = .zero) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        backgroundColor = fill
        layer.cornerRadius = radius
        layer.cornerCurve = .continuous
        layer.borderWidth = 1
        layer.borderColor = stroke.cgColor

        content.axis = .vertical
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: topAnchor, constant: padding.top),
            content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: padding.left),
            content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -padding.right),
            content.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -padding.bottom),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Appends a child, optionally pinning its height. The margin is the space
    /// *below* it — Android's `bottomMargin`, which leaves no leading gap.
    @discardableResult
    func append(_ child: UIView, height: CGFloat? = nil, margin: CGFloat = 0) -> UIView {
        if let height {
            child.heightAnchor.constraint(equalToConstant: height).isActive = true
        }
        content.addArrangedSubview(child)
        if let lastArranged {
            content.setCustomSpacing(margin, after: lastArranged)
        }
        lastArranged = child
        return child
    }

    func appendSpacer(_ height: CGFloat) {
        append(UIView(), height: height)
    }

    var arrangedSubviews: [UIView] { content.arrangedSubviews }
}

// MARK: - Action button

/// `createActionButton()` / `createOperationButton()`.
///
/// Android shipped a per-button `StateListDrawable` (normal / pressed / disabled
/// fills, each with its own border) plus a `ColorStateList` for the label, and
/// kept the last state in a field so it could be restored. `UIButton` cannot
/// express a disabled border colour or the operation row's per-line spacing, so
/// this is a `UIControl` that owns those three states explicitly.
final class ActionButton: UIControl {

    enum Style {
        /// `primary = true`: the filled red call to action.
        case primary
        /// `primary = false`: the dark outlined button.
        case secondary
        /// Operation row: transparent, left icon, trailing chevron, two lines.
        case operation
    }

    private enum Layout {
        static let radius: CGFloat = 16
        static let borderWidth: CGFloat = 1
        static let horizontalPadding: CGFloat = 18
        static let iconGap: CGFloat = 12
        static let iconSide: CGFloat = 40
        static let chevronSide: CGFloat = 24
    }

    private enum Colors {
        static let primaryFill = UIColor(rgb: 0xD83646)
        static let primaryPressed = UIColor(rgb: 0xF44D5E)
        static let primaryDisabled = UIColor(rgb: 0x30181D)
        static let primaryStroke = UIColor(rgb: 0xF55D6C)

        static let secondaryFill = UIColor(rgb: 0x161A22)
        static let secondaryPressed = UIColor(rgb: 0x222834)
        static let secondaryDisabled = UIColor(rgb: 0x0E1117)
        static let secondaryStroke = UIColor(rgb: 0x373D4B)

        static let disabledStroke = UIColor(rgb: 0x262A33)
        static let operationPressed = UIColor(rgb: 0x20242D)

        static let enabledText = UIColor(rgb: 0xF5F7FA)
        static let disabledPrimaryText = UIColor(rgb: 0x755159)
        static let disabledSecondaryText = UIColor(rgb: 0x535B69)
    }

    private let style: Style
    private let label = UILabel()
    private let leadingIcon = UIImageView()
    private let trailingIcon = UIImageView()
    private let titleFont: UIFont
    private let titleLineSpacing: CGFloat

    /// Re-applied on every state change so the attributed string keeps its
    /// paragraph style and the label keeps the enabled/disabled colour.
    var title: String {
        didSet { applyTitle() }
    }

    override var isEnabled: Bool {
        didSet { refreshAppearance() }
    }

    override var isHighlighted: Bool {
        didSet { refreshAppearance() }
    }

    init(
        title: String,
        style: Style,
        fontSize: CGFloat,
        lineSpacing: CGFloat = 0,
        leadingIcon leading: UIImage? = nil,
        trailingChevron: Bool = false
    ) {
        self.style = style
        self.title = title
        self.titleFont = UIFont.bold(fontSize)
        self.titleLineSpacing = lineSpacing
        super.init(frame: .zero)

        translatesAutoresizingMaskIntoConstraints = false
        layer.cornerRadius = Layout.radius
        layer.cornerCurve = .continuous
        layer.borderWidth = Layout.borderWidth

        label.translatesAutoresizingMaskIntoConstraints = false
        label.numberOfLines = 0
        label.isUserInteractionEnabled = false
        label.textAlignment = style == .operation ? .left : .center
        addSubview(label)
        label.centerYAnchor.constraint(equalTo: centerYAnchor).isActive = true

        var leadingAnchorSource: NSLayoutXAxisAnchor = self.leadingAnchor
        var leadingConstant = Layout.horizontalPadding

        if let leading {
            leadingIcon.image = leading
            leadingIcon.contentMode = .scaleAspectFit
            leadingIcon.translatesAutoresizingMaskIntoConstraints = false
            leadingIcon.isUserInteractionEnabled = false
            addSubview(leadingIcon)
            NSLayoutConstraint.activate([
                leadingIcon.widthAnchor.constraint(equalToConstant: Layout.iconSide),
                leadingIcon.heightAnchor.constraint(equalToConstant: Layout.iconSide),
                leadingIcon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Layout.horizontalPadding),
                leadingIcon.centerYAnchor.constraint(equalTo: centerYAnchor),
            ])
            leadingAnchorSource = leadingIcon.trailingAnchor
            leadingConstant = Layout.iconGap
        }

        if trailingChevron {
            trailingIcon.image = AppIcons.chevronRight
            trailingIcon.contentMode = .scaleAspectFit
            trailingIcon.translatesAutoresizingMaskIntoConstraints = false
            trailingIcon.isUserInteractionEnabled = false
            addSubview(trailingIcon)
            NSLayoutConstraint.activate([
                trailingIcon.widthAnchor.constraint(equalToConstant: Layout.chevronSide),
                trailingIcon.heightAnchor.constraint(equalToConstant: Layout.chevronSide),
                trailingIcon.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Layout.horizontalPadding),
                trailingIcon.centerYAnchor.constraint(equalTo: centerYAnchor),
            ])
            label.trailingAnchor.constraint(
                lessThanOrEqualTo: trailingIcon.leadingAnchor,
                constant: -Layout.iconGap
            ).isActive = true
        } else {
            label.trailingAnchor.constraint(
                lessThanOrEqualTo: trailingAnchor,
                constant: -Layout.horizontalPadding
            ).isActive = true
        }

        if style == .operation, leading == nil {
            label.leadingAnchor.constraint(
                equalTo: leadingAnchor,
                constant: Layout.horizontalPadding
            ).isActive = true
        } else {
            label.leadingAnchor.constraint(
                equalTo: leadingAnchorSource,
                constant: leadingConstant
            ).isActive = true
        }
        if style != .operation, leading == nil {
            // Centred labels still need bounds so the intrinsic size is honoured.
            label.leadingAnchor.constraint(
                greaterThanOrEqualTo: leadingAnchor,
                constant: Layout.horizontalPadding
            ).isActive = true
        }

        applyTitle()
        refreshAppearance()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var textColor: UIColor {
        guard isEnabled else {
            return style == .primary ? Colors.disabledPrimaryText : Colors.disabledSecondaryText
        }
        return Colors.enabledText
    }

    private func applyTitle() {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = label.textAlignment
        paragraph.lineSpacing = titleLineSpacing
        label.attributedText = NSAttributedString(
            string: title,
            attributes: [
                .font: titleFont,
                .foregroundColor: textColor,
                .paragraphStyle: paragraph,
            ]
        )
    }

    private func refreshAppearance() {
        let fill: UIColor
        let stroke: UIColor

        if !isEnabled {
            switch style {
            case .primary:
                fill = Colors.primaryDisabled
                stroke = Colors.disabledStroke
            case .secondary:
                fill = Colors.secondaryDisabled
                stroke = Colors.disabledStroke
            case .operation:
                fill = .clear
                stroke = .clear
            }
        } else if isHighlighted {
            switch style {
            case .primary:
                fill = Colors.primaryPressed
                stroke = Colors.primaryStroke
            case .secondary:
                fill = Colors.secondaryPressed
                stroke = Colors.secondaryStroke
            case .operation:
                fill = Colors.operationPressed
                stroke = .clear
            }
        } else {
            switch style {
            case .primary:
                fill = Colors.primaryFill
                stroke = Colors.primaryStroke
            case .secondary:
                fill = Colors.secondaryFill
                stroke = Colors.secondaryStroke
            case .operation:
                fill = .clear
                stroke = .clear
            }
        }

        backgroundColor = fill
        layer.borderColor = stroke.cgColor
        let iconAlpha: CGFloat = isEnabled ? 1 : 0.35
        leadingIcon.alpha = iconAlpha
        trailingIcon.alpha = iconAlpha
        applyTitle()
    }

    override var isAccessibilityElement: Bool {
        get { true }
        set { }
    }

    override var accessibilityLabel: String? {
        get { title.replacingOccurrences(of: "\n", with: " ") }
        set { }
    }

    override var accessibilityTraits: UIAccessibilityTraits {
        get { isEnabled ? .button : [.button, .notEnabled] }
        set { }
    }
}

// MARK: - Section label

/// `createSectionLabel()`: 12pt bold, 0.04 tracking, 22pt above and 9pt below.
final class SectionLabel: UILabel {
    init(_ text: String) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        numberOfLines = 0
        attributedText = NSAttributedString(
            string: text,
            attributes: [
                .font: UIFont.bold(12),
                .foregroundColor: Palette.tertiary,
                .kern: 0.48,
            ]
        )
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

// MARK: - Icons

/// The four vector drawables from `res/drawable`, redrawn with Core Graphics so
/// the iOS build ships no bitmap assets beyond the app icon.
enum AppIcons {
    static let boardTile = render(side: 40) { context in
        circleBase(context, fill: 0x2B1A1F, stroke: 0x5C3540)
        let box = UIBezierPath(rect: CGRect(x: 14, y: 13, width: 12, height: 14))
        box.lineWidth = 1.5
        box.lineJoinStyle = .round
        UIColor(rgb: 0x8A93A3).setStroke()
        box.stroke()
        UIColor(rgb: 0xEE4B58).setFill()
        UIBezierPath(rect: CGRect(x: 18, y: 18, width: 4, height: 4)).fill()
    }

    static let displayTile = render(side: 40) { context in
        circleBase(context, fill: 0x201F29, stroke: 0x434653)
        let screen = UIBezierPath(rect: CGRect(x: 12, y: 13, width: 16, height: 12))
        screen.lineWidth = 1.5
        UIColor(rgb: 0x8A93A3).setStroke()
        screen.stroke()
        let stand = UIBezierPath()
        stand.move(to: CGPoint(x: 17, y: 28))
        stand.addLine(to: CGPoint(x: 23, y: 28))
        stand.lineWidth = 2
        stand.lineCapStyle = .round
        UIColor(rgb: 0xEE4B58).setStroke()
        stand.stroke()
    }

    static let chevronRight = render(side: 24) { context in
        let path = UIBezierPath()
        path.move(to: CGPoint(x: 9, y: 6))
        path.addLine(to: CGPoint(x: 15, y: 12))
        path.addLine(to: CGPoint(x: 9, y: 18))
        path.lineWidth = 1.7
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        UIColor(rgb: 0x8A93A3).setStroke()
        path.stroke()
    }

    static let dropdownArrow = render(side: 24) { context in
        let path = UIBezierPath()
        path.move(to: CGPoint(x: 7, y: 9.5))
        path.addLine(to: CGPoint(x: 12, y: 14.5))
        path.addLine(to: CGPoint(x: 17, y: 9.5))
        path.close()
        UIColor.white.setFill()
        path.fill()
    }

    private static func circleBase(_ context: CGContext, fill: UInt32, stroke: UInt32) {
        let circle = UIBezierPath(ovalIn: CGRect(x: 0.5, y: 0.5, width: 39, height: 39))
        UIColor(rgb: fill).setFill()
        circle.fill()
        circle.lineWidth = 1
        UIColor(rgb: stroke).setStroke()
        circle.stroke()
    }

    private static func render(side: CGFloat, _ body: (CGContext) -> Void) -> UIImage {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: side, height: side))
        let image = renderer.image { context in
            body(context.cgContext)
        }
        return image.withRenderingMode(.alwaysOriginal)
    }
}

// MARK: - Label helper

extension UILabel {
    /// Applies the multi-line paragraph spacing the original set with
    /// `setLineSpacing(dp(n), 1f)`.
    func setParagraph(
        _ text: String,
        font: UIFont,
        color: UIColor,
        lineSpacing: CGFloat,
        alignment: NSTextAlignment = .natural
    ) {
        self.font = font
        self.textColor = color
        self.numberOfLines = 0
        self.textAlignment = alignment
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = lineSpacing
        paragraph.alignment = alignment
        attributedText = NSAttributedString(
            string: text,
            attributes: [
                .font: font,
                .foregroundColor: color,
                .paragraphStyle: paragraph,
            ]
        )
    }
}

// MARK: - Pill label

/// `UILabel` with content insets — the connection pill used `padding: 12/7`,
/// which a plain label cannot express.
final class InsetLabel: UILabel {
    var insets = UIEdgeInsets(top: 7, left: 12, bottom: 7, right: 12) {
        didSet { invalidateIntrinsicContentSize() }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func drawText(in rect: CGRect) {
        super.drawText(in: rect.inset(by: insets))
    }

    override var intrinsicContentSize: CGSize {
        let base = super.intrinsicContentSize
        return CGSize(
            width: base.width + insets.left + insets.right,
            height: base.height + insets.top + insets.bottom
        )
    }
}

// MARK: - Hairline

/// The 1pt separator `addOperation()` inserts between consecutive operation
/// rows, inset 16pt on both sides.
final class HairlineView: UIView {
    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 0, height: 1))
        translatesAutoresizingMaskIntoConstraints = false
        backgroundColor = UIColor(rgb: 0x232731)
        heightAnchor.constraint(equalToConstant: 1).isActive = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Wraps the hairline in a container so it can be inset while the row still
    /// fills the card width.
    static func inset(_ amount: CGFloat = 16) -> UIView {
        let container = UIView()
        container.translatesAutoresizingMaskIntoConstraints = false
        let line = HairlineView()
        container.addSubview(line)
        NSLayoutConstraint.activate([
            container.heightAnchor.constraint(equalToConstant: 1),
            line.topAnchor.constraint(equalTo: container.topAnchor),
            line.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            line.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: amount),
            line.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -amount),
        ])
        return container
    }
}
