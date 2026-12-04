import UIKit

/// Port of `showFirmwarePopup()`.
///
/// Android used a `PopupWindow` anchored under the selector: a dark panel with
/// the heading "可用固件" and one 52dp row per profile, the active row tinted and
/// marked with a red tick. A dimmed overlay keeps that geometry on iOS, because
/// a `UIMenu` cannot render a heading or a highlighted row.
final class FirmwarePickerViewController: UIViewController {

    private enum Layout {
        static let panelRadius: CGFloat = 16
        static let headingTop: CGFloat = 10
        static let headingBottom: CGFloat = 7
        static let rowHeight: CGFloat = 52
        static let sidePadding: CGFloat = 10
        static let bottomPadding: CGFloat = 9
    }

    private static let panelFill = UIColor(rgb: 0x11141B)
    private static let panelBorder = UIColor(rgb: 0x343B48)
    private static let selectedFill = UIColor(rgb: 0x1E1B22)
    private static let selectedBorder = UIColor(rgb: 0x743641)
    private static let headingColor = UIColor(rgb: 0x8591A2)

    /// Fired with the row the operator picked.
    var onSelect: ((FirmwareProfile) -> Void)?

    /// Android anchored this list to the bottom edge of the firmware dropdown
    /// (a PopupWindow), not the middle of the screen; set this to reproduce it.
    var anchorView: UIView?

    private var cardTop: NSLayoutConstraint?

    private let current: FirmwareProfile
    private let panel = UIStackView()
    private let dimming = UIControl()

    init(current: FirmwareProfile) {
        self.current = current
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        modalTransitionStyle = .crossDissolve
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        configureDimming()
        configurePanel()
    }

    private func configureDimming() {
        dimming.translatesAutoresizingMaskIntoConstraints = false
        dimming.backgroundColor = UIColor(white: 0, alpha: 0.45)
        dimming.addTarget(self, action: #selector(dismissSelf), for: .touchUpInside)
        view.addSubview(dimming)
        NSLayoutConstraint.activate([
            dimming.topAnchor.constraint(equalTo: view.topAnchor),
            dimming.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            dimming.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            dimming.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    private func configurePanel() {
        let card = CardView(
            fill: FirmwarePickerViewController.panelFill,
            stroke: FirmwarePickerViewController.panelBorder,
            radius: Layout.panelRadius,
            padding: UIEdgeInsets(
                top: Layout.headingTop,
                left: Layout.sidePadding,
                bottom: Layout.bottomPadding,
                right: Layout.sidePadding
            )
        )
        view.addSubview(card)

        let heading = UILabel()
        heading.attributedText = NSAttributedString(
            string: "可用固件",
            attributes: [
                .font: UIFont.bold(10),
                .foregroundColor: FirmwarePickerViewController.headingColor,
                .kern: 1.2,
            ]
        )
        card.append(heading, margin: Layout.headingBottom)
        heading.setContentHuggingPriority(.required, for: .vertical)

        for profile in FirmwareProfile.allCases {
            card.append(makeRow(for: profile), height: Layout.rowHeight)
        }

        cardTop = card.topAnchor.constraint(equalTo: view.centerYAnchor)
        NSLayoutConstraint.activate([
            card.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            card.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            cardTop!,
        ])
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard let anchor = anchorView, anchor.window != nil else { return }
        let frame = anchor.convert(anchor.bounds, to: view)
        var offset = frame.maxY + 8 - view.bounds.midY
        // PopupWindow flips/clamps instead of running off the bottom edge.
        if let card = cardTop?.firstItem as? UIView {
            let height = card.bounds.height
            let limit = view.safeAreaLayoutGuide.layoutFrame.maxY - 8
            let top = view.bounds.midY + offset
            if top + height > limit {
                offset -= (top + height - limit)
            }
        }
        cardTop?.constant = offset
    }

    private func makeRow(for profile: FirmwareProfile) -> UIView {
        let selected = profile == current
        let row = UIControl()
        row.translatesAutoresizingMaskIntoConstraints = false
        row.backgroundColor = selected ? FirmwarePickerViewController.selectedFill : .clear
        row.layer.cornerRadius = 10
        row.layer.cornerCurve = .continuous
        row.layer.borderWidth = selected ? 1 : 0
        row.layer.borderColor = FirmwarePickerViewController.selectedBorder.cgColor
        row.accessibilityLabel = profile.rawValue

        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = .bold(15)
        label.textColor = UIColor(rgb: 0xF2F5F9)
        label.text = profile.rawValue
        row.addSubview(label)

        let tick = UILabel()
        tick.translatesAutoresizingMaskIntoConstraints = false
        tick.font = .bold(18)
        tick.text = "✓"
        tick.textColor = selected ? Palette.accent : .clear
        row.addSubview(tick)

        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 14),
            label.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            tick.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -14),
            tick.centerYAnchor.constraint(equalTo: row.centerYAnchor),
        ])

        row.addAction(
            UIAction { [weak self] _ in
                self?.onSelect?(profile)
                self?.dismiss(animated: false)
            },
            for: .touchUpInside
        )
        return row
    }

    @objc private func dismissSelf() {
        dismiss(animated: false)
    }
}
