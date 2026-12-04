import UIKit

/// Port of `VehicleHandshakeActivity.showHandleLightColorPicker()`.
///
/// Android builds a vertical `LinearLayout` (22dp side padding, 4dp top), wraps
/// it in a `ScrollView` and shows it inside an `AlertDialog` whose title is
/// "RGB 灯条调色盘" and whose positive button sends the colour. Here the same
/// content is a custom panel: the scrolling body keeps the dialog's order and
/// metrics, and the button row stays pinned the way AlertDialog pins its
/// buttons.
final class ColorPickerViewController: UIViewController {

    // MARK: - Geometry (dp values rendered 1:1 as points)

    private enum Layout {
        static let panelRadius: CGFloat = 22
        static let horizontalPadding: CGFloat = 22
        static let topPadding: CGFloat = 4
        static let bottomPadding: CGFloat = 22

        static let previewHeight: CGFloat = 54
        static let previewRadius: CGFloat = 14

        static let wheelSide: CGFloat = 230

        static let swatchSide: CGFloat = 40
        static let swatchGap: CGFloat = 10

        static let buttonHeight: CGFloat = 54
        static let buttonRadius: CGFloat = 14
        static let cancelWidth: CGFloat = 96
        static let buttonGap: CGFloat = 12
    }

    /// Preset swatches, in the same order as `presetColors` in the Java dialog.
    private static let presets: [UInt32] = [
        0xFF40A0,
        0xFF1744,
        0xFF6D00,
        0xFFD600,
        0x00E676,
        0x00E5FF,
        0x2979FF,
        0xD500F9,
        0xFFFFFF
    ]

    // MARK: - Public API

    /// Colour the wheel and preview start from (`lastHandleLightColor` in Java).
    var initialColor: UIColor {
        didSet {
            guard isViewLoaded else { return }
            applyInitialColor()
            refreshPreview()
        }
    }

    /// Called with the picked colour right before the sheet dismisses.
    var onSend: ((UIColor) -> Void)?

    // MARK: - Views

    private let scrollView = UIScrollView()
    private let contentStack = UIStackView()

    private let titleLabel = UILabel()
    private let helpLabel = UILabel()
    private let previewLabel = UILabel()
    private let wheel = ColorWheelView()
    private let brightnessLabel = UILabel()
    private let brightnessSlider = UISlider()
    private let presetsLabel = UILabel()
    private let presetsScrollView = UIScrollView()
    private let presetsStack = UIStackView()
    private let buttonRow = UIStackView()

    // MARK: - Init

    /// Default matches `ColorWheelView`'s own default (hue 335, saturation 0.75).
    convenience init() {
        self.init(initialColor: UIColor(hue: 335.0 / 360.0, saturation: 0.75, brightness: 1, alpha: 1))
    }

    init(initialColor: UIColor) {
        self.initialColor = initialColor
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .pageSheet
        preferredContentSize = CGSize(width: 375, height: 604)
    }

    required init?(coder: NSCoder) {
        self.initialColor = UIColor(hue: 335.0 / 360.0, saturation: 0.75, brightness: 1, alpha: 1)
        super.init(coder: coder)
    }

    // MARK: - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        configurePanel()
        configureScrollingBody()
        configureButtons()
        applyInitialColor()
        refreshPreview()
    }

    // MARK: - Panel

    private func configurePanel() {
        view.backgroundColor = Palette.panelBackground
        view.layer.cornerRadius = Layout.panelRadius
        view.layer.masksToBounds = true
    }

    // MARK: - Scrolling body

    private func configureScrollingBody() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.alwaysBounceVertical = true
        scrollView.showsVerticalScrollIndicator = false
        scrollView.keyboardDismissMode = .onDrag
        view.addSubview(scrollView)

        contentStack.axis = .vertical
        contentStack.alignment = .fill
        contentStack.spacing = 0
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(contentStack)

        titleLabel.text = "RGB 灯条调色盘"
        titleLabel.font = .bold(17)
        titleLabel.textColor = Palette.title
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 0
        contentStack.addArrangedSubview(titleLabel)

        helpLabel.attributedText = Self.helpText()
        helpLabel.numberOfLines = 0
        contentStack.addArrangedSubview(spaced(helpLabel, top: 8))

        configurePreview()
        contentStack.addArrangedSubview(spaced(previewLabel, top: 12, height: Layout.previewHeight))

        configureWheel()
        contentStack.addArrangedSubview(centered(wheel, top: 12, height: Layout.wheelSide))

        configureBrightness()
        contentStack.addArrangedSubview(spaced(brightnessLabel, top: 8))
        contentStack.addArrangedSubview(brightnessSlider)

        configurePresets()
        contentStack.addArrangedSubview(spaced(presetsLabel, top: 8, bottom: 6))
        contentStack.addArrangedSubview(presetsScrollView)

        let frameGuide = scrollView.frameLayoutGuide
        let contentGuide = scrollView.contentLayoutGuide
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.topAnchor, constant: Layout.topPadding),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            contentStack.topAnchor.constraint(equalTo: contentGuide.topAnchor),
            contentStack.bottomAnchor.constraint(equalTo: contentGuide.bottomAnchor),
            contentStack.leadingAnchor.constraint(
                equalTo: contentGuide.leadingAnchor,
                constant: Layout.horizontalPadding
            ),
            contentStack.trailingAnchor.constraint(
                equalTo: contentGuide.trailingAnchor,
                constant: -Layout.horizontalPadding
            ),
            contentStack.widthAnchor.constraint(
                equalTo: frameGuide.widthAnchor,
                constant: -Layout.horizontalPadding * 2
            )
        ])
    }

    private func configurePreview() {
        previewLabel.textAlignment = .center
        previewLabel.font = .bold(14)
        previewLabel.layer.cornerRadius = Layout.previewRadius
        previewLabel.layer.masksToBounds = true
        previewLabel.layer.borderWidth = 1
        previewLabel.layer.borderColor = Palette.previewBorder.cgColor
        previewLabel.isAccessibilityElement = true
        previewLabel.accessibilityLabel = "当前颜色"
    }

    private func configureWheel() {
        wheel.translatesAutoresizingMaskIntoConstraints = false
        wheel.addTarget(self, action: #selector(wheelColorChanged), for: .valueChanged)
        // Java keeps the wheel row MATCH_PARENT wide and 230dp tall; `centered(_:)`
        // supplies the 230pt square inside that full-width row.
    }

    private func configureBrightness() {
        brightnessLabel.font = .bold(12)
        brightnessLabel.textColor = Palette.body

        brightnessSlider.minimumValue = 0
        brightnessSlider.maximumValue = 100
        brightnessSlider.isContinuous = true
        brightnessSlider.minimumTrackTintColor = Palette.accent
        brightnessSlider.maximumTrackTintColor = Palette.track
        brightnessSlider.thumbTintColor = Palette.title
        brightnessSlider.addTarget(self, action: #selector(brightnessChanged), for: .valueChanged)
        brightnessSlider.accessibilityLabel = "亮度"
    }

    private func configurePresets() {
        presetsLabel.text = "常用颜色"
        presetsLabel.font = .bold(12)
        presetsLabel.textColor = Palette.title

        presetsScrollView.translatesAutoresizingMaskIntoConstraints = false
        presetsScrollView.showsHorizontalScrollIndicator = false
        presetsScrollView.alwaysBounceHorizontal = true

        presetsStack.axis = .horizontal
        presetsStack.alignment = .center
        presetsStack.spacing = Layout.swatchGap
        presetsStack.translatesAutoresizingMaskIntoConstraints = false
        presetsScrollView.addSubview(presetsStack)

        let contentGuide = presetsScrollView.contentLayoutGuide
        let frameGuide = presetsScrollView.frameLayoutGuide
        NSLayoutConstraint.activate([
            presetsScrollView.heightAnchor.constraint(equalToConstant: Layout.swatchSide),
            presetsStack.topAnchor.constraint(equalTo: contentGuide.topAnchor),
            presetsStack.bottomAnchor.constraint(equalTo: contentGuide.bottomAnchor),
            presetsStack.leadingAnchor.constraint(equalTo: contentGuide.leadingAnchor),
            presetsStack.trailingAnchor.constraint(equalTo: contentGuide.trailingAnchor),
            presetsStack.heightAnchor.constraint(equalTo: frameGuide.heightAnchor),
            // Nine 40pt swatches plus eight 10pt gaps exceed a 375pt sheet, so the
            // row scrolls horizontally exactly like Android's HorizontalScrollView.
            presetsStack.widthAnchor.constraint(greaterThanOrEqualTo: frameGuide.widthAnchor)
        ])

        for preset in Self.presets {
            presetsStack.addArrangedSubview(makeSwatch(preset))
        }
    }

    private func makeSwatch(_ rgb: UInt32) -> UIButton {
        let color = UIColor(rgb: rgb)
        let button = UIButton(type: .custom)
        button.backgroundColor = color
        button.layer.cornerRadius = Layout.swatchSide / 2
        button.layer.borderWidth = 1
        button.layer.borderColor = Palette.swatchBorder.cgColor
        button.translatesAutoresizingMaskIntoConstraints = false
        button.accessibilityLabel = "选择颜色 " + color.hexString
        button.accessibilityTraits = .button
        button.addAction(
            UIAction { [weak self] _ in self?.apply(preset: color) },
            for: .touchUpInside
        )
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: Layout.swatchSide),
            button.heightAnchor.constraint(equalToConstant: Layout.swatchSide)
        ])
        return button
    }

    // MARK: - Buttons

    private func configureButtons() {
        buttonRow.axis = .horizontal
        buttonRow.alignment = .fill
        buttonRow.distribution = .fill
        buttonRow.spacing = Layout.buttonGap
        buttonRow.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(buttonRow)

        let cancel = makeButton(
            title: "取消",
            fill: UIColor(rgb: 0x161A22),
            border: UIColor(rgb: 0x373D4B),
            action: UIAction { [weak self] _ in self?.dismiss(animated: true) }
        )
        let send = makeButton(
            title: "发送到两侧灯条",
            fill: UIColor(rgb: 0xD83646),
            border: UIColor(rgb: 0xF55D6C),
            action: UIAction { [weak self] _ in self?.sendTapped() }
        )
        buttonRow.addArrangedSubview(cancel)
        buttonRow.addArrangedSubview(send)
        cancel.translatesAutoresizingMaskIntoConstraints = false
        cancel.widthAnchor.constraint(equalToConstant: Layout.cancelWidth).isActive = true

        NSLayoutConstraint.activate([
            buttonRow.leadingAnchor.constraint(
                equalTo: view.leadingAnchor,
                constant: Layout.horizontalPadding
            ),
            buttonRow.trailingAnchor.constraint(
                equalTo: view.trailingAnchor,
                constant: -Layout.horizontalPadding
            ),
            buttonRow.bottomAnchor.constraint(
                equalTo: view.safeAreaLayoutGuide.bottomAnchor,
                constant: -Layout.bottomPadding
            ),
            buttonRow.heightAnchor.constraint(equalToConstant: Layout.buttonHeight),

            scrollView.bottomAnchor.constraint(equalTo: buttonRow.topAnchor, constant: -16)
        ])
    }

    private func makeButton(
        title: String,
        fill: UIColor,
        border: UIColor,
        action: UIAction
    ) -> UIButton {
        let button = UIButton(type: .custom)
        button.setTitle(title, for: .normal)
        button.setTitleColor(.white, for: .normal)
        button.titleLabel?.font = .bold(15)
        button.titleLabel?.adjustsFontSizeToFitWidth = true
        button.titleLabel?.minimumScaleFactor = 0.8
        button.backgroundColor = fill
        button.layer.cornerRadius = Layout.buttonRadius
        button.layer.borderWidth = 1
        button.layer.borderColor = border.cgColor
        button.addAction(action, for: .touchUpInside)
        button.accessibilityLabel = title
        return button
    }

    // MARK: - State

    private func applyInitialColor() {
        guard isViewLoaded else { return }
        wheel.setColor(initialColor, notify: false)
        brightnessSlider.value = Float((wheel.brightness * 100).rounded())
        updateBrightnessLabel()
    }

    /// Java: `wheel.setColor(presetColor, true)` then push `hsv[2]` into the SeekBar.
    private func apply(preset color: UIColor) {
        wheel.setColor(color, notify: true)
        brightnessSlider.value = Float((wheel.brightness * 100).rounded())
        updateBrightnessLabel()
        refreshPreview()
    }

    @objc private func wheelColorChanged() {
        refreshPreview()
    }

    /// Java: `onProgressChanged` → `wheel.setBrightness(progress / 100f, true)`.
    /// The task contract asks for `notify: false` plus an explicit preview refresh,
    /// which produces the same visible result without a second listener hop.
    @objc private func brightnessChanged() {
        brightnessSlider.value = round(brightnessSlider.value)
        wheel.setBrightness(CGFloat(brightnessSlider.value) / 100, notify: false)
        updateBrightnessLabel()
        refreshPreview()
    }

    private func updateBrightnessLabel() {
        brightnessLabel.text = "亮度 \(Int(brightnessSlider.value.rounded()))%"
    }

    /// Java: `updateColorPreview`.
    private func refreshPreview() {
        let color = wheel.selectedColor
        previewLabel.backgroundColor = color
        previewLabel.textColor = color.isLight ? Palette.shell : .white
        previewLabel.text = color.hexString
        previewLabel.accessibilityValue = color.hexString
    }

    private func sendTapped() {
        onSend?(wheel.selectedColor)
        dismiss(animated: true)
    }

    // MARK: - Helpers

    /// Java: 12sp, rgb(145, 154, 169), `setLineSpacing(dp(2), 1f)`.
    private static func helpText() -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 2
        return NSAttributedString(
            string: "拖动色轮选择颜色，亮度可单独调节；左右灯条会收到同一个颜色。",
            attributes: [
                .font: UIFont.systemFont(ofSize: 12),
                .foregroundColor: Palette.tertiary,
                .paragraphStyle: paragraph
            ]
        )
    }

    /// Wraps a fixed-size view in a full-width container that centres it, so it
    /// can carry its own vertical margins inside the vertical stack
    /// (Android's `topMargin` on a `MATCH_PARENT` row holding a centred child).
    private func centered(
        _ subview: UIView,
        top: CGFloat,
        height: CGFloat
    ) -> UIView {
        let container = UIView()
        container.translatesAutoresizingMaskIntoConstraints = false
        subview.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(subview)
        NSLayoutConstraint.activate([
            subview.topAnchor.constraint(equalTo: container.topAnchor, constant: top),
            subview.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            subview.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            subview.widthAnchor.constraint(equalToConstant: height),
            subview.heightAnchor.constraint(equalToConstant: height)
        ])
        return container
    }

    /// Wraps a view in a full-width container so it can carry its own vertical
    /// margins inside the vertical stack (Android's `topMargin`).
    private func spaced(
        _ subview: UIView,
        top: CGFloat,
        bottom: CGFloat = 0,
        height: CGFloat? = nil
    ) -> UIView {
        let container = UIView()
        container.translatesAutoresizingMaskIntoConstraints = false
        subview.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(subview)

        var constraints: [NSLayoutConstraint] = [
            subview.topAnchor.constraint(equalTo: container.topAnchor, constant: top),
            subview.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -bottom),
            subview.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            subview.trailingAnchor.constraint(equalTo: container.trailingAnchor)
        ]
        if let height {
            constraints.append(subview.heightAnchor.constraint(equalToConstant: height))
        }
        NSLayoutConstraint.activate(constraints)
        return container
    }
}
