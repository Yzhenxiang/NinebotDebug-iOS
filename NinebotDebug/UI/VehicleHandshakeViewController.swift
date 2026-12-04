import CoreBluetooth
import UIKit
import UniformTypeIdentifiers

/// Port of `VehicleHandshakeActivity`.
///
/// The Android screen is one long scroll: header → device card → status card →
/// five section cards → log. Everything below the device card is driven by
/// `updateConnectionUi(connected)`, which is the single place that decides which
/// buttons are live, so this port keeps one `refreshControls()` with the same
/// predicate set instead of scattering `isEnabled = …` around the callbacks.
final class VehicleHandshakeViewController: UIViewController {

    // MARK: - Layout constants

    private enum Layout {
        static let actionHeight: CGFloat = 54
        static let operationHeight: CGFloat = 68
        static let twoColumnHeight: CGFloat = 52
        static let sectionTop: CGFloat = 22
        static let sectionBottom: CGFloat = 9
        static let progressBarHeight: CGFloat = 6
        static let reportMinHeight: CGFloat = 140
        static let menuButtonSide: CGFloat = 46
        static let deviceIconSide: CGFloat = 64
        static let selectorHeight: CGFloat = 56
    }

    private enum Colors {
        static let scanNote = Palette.muted
        static let thirdPartyNotice = UIColor(rgb: 0x8B92A0)
        static let progressFile = UIColor(rgb: 0xC6CEDA)
        static let progressDone = UIColor(rgb: 0xBEC6D2)
        static let autoRestart = UIColor(rgb: 0xA0A9B8)
        static let statusDotIdle = UIColor(rgb: 0x5B6374)
        static let menuGlyph = UIColor(rgb: 0xD6DCE6)
        static let menuFill = UIColor(rgb: 0x12141A)
        static let menuBorder = UIColor(rgb: 0x2B2F3A)
    }

    // MARK: - State (mirrors the activity's fields)

    private var selectedFirmware: FirmwareProfile = .mzMixUntested
    private var scanHits: [ScanHit] = []
    private var scanning = false
    private var activeScanUnfiltered = false
    private var connected = false
    private var otaInProgress = false
    private var lightCommandInProgress = false
    private var pairingInProgress = false

    private var currentIdentity: VehicleIdentity?
    private var selectedAddress: String?
    private var modelName: String?

    private var selectedDisFirmware: PickedFirmware?
    private var selectedTftFirmware: PickedFirmware?
    private var lastHandleLightColor = UIColor(rgb: 0xFF40A0)

    private var hasShownDisclaimer = false

    private struct PickedFirmware {
        let data: Data
        let name: String
        let sha256: String
    }

    // MARK: - Collaborators

    private lazy var client = VehicleBleClient(listener: self)
    private let scanner = BluetoothScanner()
    private let keyStore = PairingKeyStore()

    // MARK: - Views

    private let scrollView = UIScrollView()
    private let contentStack = UIStackView()

    private let deviceNameView = UILabel()
    private let deviceMetaView = UILabel()
    private let connectionPillView = InsetLabel()

    private let statusDotView = UILabel()
    private let operationStateView = UILabel()

    private let progressContainer = UIStackView()
    private let progressFileNameView = UILabel()
    private let progressPercentView = UILabel()
    private let progressBar = UIProgressView(progressViewStyle: .default)
    private let progressDetailView = UILabel()

    private let scanButton = ActionButton(
        title: "扫描附近车辆", style: .secondary, fontSize: 13
    )
    private let unfilteredScanButton = ActionButton(
        title: "无过滤扫描", style: .secondary, fontSize: 13
    )
    private let pairButton = ActionButton(
        title: "临时配对认证", style: .secondary, fontSize: 13
    )
    private let firmwareSelector = FirmwareSelectorView()
    private let operationModelView = UILabel()
    private let disStockButton = ActionButton(
        title: "DIS · 仪表控制器\n恢复原厂仪表固件",
        style: .operation, fontSize: 14, lineSpacing: 4,
        leadingIcon: AppIcons.boardTile, trailingChevron: true
    )
    private let tftStockButton = ActionButton(
        title: "TFT · 彩屏仪表\n恢复原厂固件 · v341",
        style: .operation, fontSize: 14, lineSpacing: 4,
        leadingIcon: AppIcons.displayTile, trailingChevron: true
    )
    private let disSpeedButton = ActionButton(
        title: "DIS · 仪表控制器\nMZMIX2024 · 仅写入速度解锁",
        style: .operation, fontSize: 14, lineSpacing: 4,
        leadingIcon: AppIcons.boardTile, trailingChevron: true
    )
    private let thirdPartyNoticeView = UILabel()
    private let disUnlockVoltageButton = ActionButton(
        title: "DIS · 显示解锁\nMZMIX2024 · 未测试固件",
        style: .operation, fontSize: 14, lineSpacing: 4,
        leadingIcon: AppIcons.boardTile, trailingChevron: true
    )
    private let disStockVoltageButton = ActionButton(
        title: "DIS · 原厂基线\nMZMIX2024 · 未测试固件",
        style: .operation, fontSize: 14, lineSpacing: 4,
        leadingIcon: AppIcons.boardTile, trailingChevron: true
    )
    private let customFirmwareInfo = UILabel()
    private let selectDisFirmwareButton = ActionButton(
        title: "选择 DIS 固件文件", style: .secondary, fontSize: 15
    )
    private let writeSelectedDisButton = ActionButton(
        title: "写入所选 DIS 固件", style: .primary, fontSize: 15
    )
    private let selectTftFirmwareButton = ActionButton(
        title: "选择 TFT 固件文件", style: .secondary, fontSize: 15
    )
    private let writeSelectedTftButton = ActionButton(
        title: "写入所选 TFT 固件", style: .primary, fontSize: 15
    )
    private let disconnectButton = ActionButton(
        title: "断开车辆连接", style: .secondary, fontSize: 15
    )
    private let reportView = UITextView()

    private let homeNavItem = NavItemButton(title: "⌂\n首页")
    private let operationNavItem = NavItemButton(title: "▣\n操作")

    private weak var operationAnchor: UIView?

    // MARK: - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Palette.shell
        // A DIS write runs ~2.5 minutes and a TFT write ~140 seconds; without
        // this the screen locks and the BLE link is suspended mid-transfer.
        UIApplication.shared.isIdleTimerDisabled = true
        buildInterface()
        // Android initialises the log with "READY" and only then lets the
        // firmware selector append "FIRMWARE PROFILE: …".
        reportView.text = "READY"
        updateFirmwareSelector()
        refreshControls()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        UIApplication.shared.isIdleTimerDisabled = false
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        #if DEBUG
        // Screenshot hooks for simulator walkthroughs (no-op in Release):
        // `-uiDismissDisclaimer 1` skips the modal, `-uiScrollFraction 0.75`
        // parks the page so the lower half can be inspected headlessly.
        if UserDefaults.standard.object(forKey: "uiScrollFraction") != nil {
            let fraction = UserDefaults.standard.double(forKey: "uiScrollFraction")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                guard let self else { return }
                self.view.layoutIfNeeded()
                self.scrollView.layoutIfNeeded()
                let maxY = max(0, self.scrollView.contentSize.height - self.scrollView.bounds.height)
                self.scrollView.setContentOffset(CGPoint(x: 0, y: maxY * CGFloat(fraction)), animated: false)
                self.appendReport("[UI] scroll \(Int(self.scrollView.contentOffset.y)) / \(Int(maxY))")
            }
        }
        if UserDefaults.standard.bool(forKey: "uiDismissDisclaimer") {
            hasShownDisclaimer = true
        }
        // `-uiTap 扫描` / `-uiTap 固件型号` drives one control so the
        // resulting states (scan failure, firmware list) can be captured too.
        if let tap = UserDefaults.standard.string(forKey: "uiTap") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                self?.performDebugTap(tap)
            }
        }
        if hasShownDisclaimer { return }
        #endif
        if !hasShownDisclaimer {
            hasShownDisclaimer = true
            // Android posted this 260 ms after the content view was inflated so
            // the dialog would not race the entrance animation.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.26) { [weak self] in
                self?.showStartupDisclaimer()
            }
        }
    }

    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

    // MARK: - Interface

    private func buildInterface() {
        let background = GradientView()
        background.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(background)

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.alwaysBounceVertical = true
        scrollView.showsVerticalScrollIndicator = false
        scrollView.backgroundColor = .clear
        // Android keeps the scroll content below the status bar and colours the
        // bar with the shell background (rgb(5,6,9)); pinning to the safe area
        // reproduces that instead of letting content slide under the clock.
        scrollView.contentInsetAdjustmentBehavior = .never
        view.addSubview(scrollView)

        contentStack.axis = .vertical
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(contentStack)

        let nav = makeBottomNavigation()

        // Android paints the status bar a flat rgb(5,6,9) above the gradient,
        // so the area behind the clock should not continue the gradient.
        let statusBarFill = UIView()
        statusBarFill.translatesAutoresizingMaskIntoConstraints = false
        statusBarFill.backgroundColor = Palette.shell
        view.addSubview(statusBarFill)

        NSLayoutConstraint.activate([
            background.topAnchor.constraint(equalTo: view.topAnchor),
            background.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            background.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            background.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            statusBarFill.topAnchor.constraint(equalTo: view.topAnchor),
            statusBarFill.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            statusBarFill.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            statusBarFill.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),

            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: nav.topAnchor),

            contentStack.topAnchor.constraint(
                equalTo: scrollView.contentLayoutGuide.topAnchor,
                constant: Metrics.screenPadding
            ),
            contentStack.leadingAnchor.constraint(
                equalTo: scrollView.contentLayoutGuide.leadingAnchor,
                constant: Metrics.screenPadding
            ),
            contentStack.trailingAnchor.constraint(
                equalTo: scrollView.contentLayoutGuide.trailingAnchor,
                constant: -Metrics.screenPadding
            ),
            contentStack.bottomAnchor.constraint(
                equalTo: scrollView.contentLayoutGuide.bottomAnchor,
                constant: -32
            ),
            contentStack.widthAnchor.constraint(
                equalTo: scrollView.frameLayoutGuide.widthAnchor,
                constant: -Metrics.screenPadding * 2
            ),
        ])

        appendHeader()
        appendDeviceCard()
        appendStatusCard()
        appendConnectionSection()
        appendSelectorSection()
        appendOperationSection()
        appendAdvancedSection()
        appendCustomSection()
        appendManageSection()
        appendLogSection()
    }

    private func appendHeader() {
        let title = UILabel()
        title.text = "操作"
        title.font = UIFont.bold(29)
        title.textColor = Palette.title

        let subtitle = UILabel()
        subtitle.text = "完成握手后可操作仪表"
        subtitle.font = UIFont.regular(14)
        subtitle.textColor = Palette.secondary

        let text = UIStackView(arrangedSubviews: [title, subtitle])
        text.axis = .vertical
        text.spacing = 4
        text.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let menu = UIControl()
        menu.translatesAutoresizingMaskIntoConstraints = false
        menu.backgroundColor = Colors.menuFill
        menu.layer.cornerRadius = 16
        menu.layer.cornerCurve = .continuous
        menu.layer.borderWidth = 1
        menu.layer.borderColor = Colors.menuBorder.cgColor
        menu.addTarget(self, action: #selector(showQuickMenu), for: .touchUpInside)
        menu.accessibilityLabel = "快捷菜单"

        let glyph = UILabel()
        glyph.text = "☰"
        glyph.font = UIFont.regular(22)
        glyph.textColor = Colors.menuGlyph
        glyph.isUserInteractionEnabled = false
        glyph.translatesAutoresizingMaskIntoConstraints = false
        menu.addSubview(glyph)

        NSLayoutConstraint.activate([
            menu.widthAnchor.constraint(equalToConstant: Layout.menuButtonSide),
            menu.heightAnchor.constraint(equalToConstant: Layout.menuButtonSide),
            glyph.centerXAnchor.constraint(equalTo: menu.centerXAnchor),
            glyph.centerYAnchor.constraint(equalTo: menu.centerYAnchor),
        ])

        let header = UIStackView(arrangedSubviews: [text, menu])
        header.axis = .horizontal
        header.alignment = .center
        header.spacing = 12
        contentStack.addArrangedSubview(header)
    }

    private func appendDeviceCard() {
        let card = CardView(
            fill: Palette.cardBackground,
            stroke: Palette.cardBorder,
            radius: Metrics.cardRadius,
            padding: UIEdgeInsets(top: 18, left: 18, bottom: 18, right: 18)
        )

        let iconHolder = UIView()
        iconHolder.translatesAutoresizingMaskIntoConstraints = false
        iconHolder.backgroundColor = Palette.iconBackground
        iconHolder.layer.cornerRadius = 18
        iconHolder.layer.cornerCurve = .continuous
        iconHolder.layer.borderWidth = 1
        iconHolder.layer.borderColor = Palette.iconBorder.cgColor

        let icon = UIImageView(image: UIImage(named: "app_icon_eye"))
        icon.contentMode = .scaleAspectFit
        icon.translatesAutoresizingMaskIntoConstraints = false
        iconHolder.addSubview(icon)

        NSLayoutConstraint.activate([
            iconHolder.widthAnchor.constraint(equalToConstant: Layout.deviceIconSide),
            iconHolder.heightAnchor.constraint(equalToConstant: Layout.deviceIconSide),
            icon.topAnchor.constraint(equalTo: iconHolder.topAnchor, constant: 10),
            icon.leadingAnchor.constraint(equalTo: iconHolder.leadingAnchor, constant: 10),
            icon.trailingAnchor.constraint(equalTo: iconHolder.trailingAnchor, constant: -10),
            icon.bottomAnchor.constraint(equalTo: iconHolder.bottomAnchor, constant: -10),
        ])

        let caption = UILabel()
        caption.text = "当前设备"
        caption.font = UIFont.regular(12)
        caption.textColor = Palette.secondary

        deviceNameView.text = "等待选择车辆"
        deviceNameView.font = UIFont.bold(20)
        deviceNameView.textColor = Palette.title
        deviceNameView.numberOfLines = 0

        deviceMetaView.text = "扫描后显示车辆信息"
        deviceMetaView.font = UIFont.regular(12)
        deviceMetaView.textColor = Palette.secondary
        deviceMetaView.numberOfLines = 0

        let text = UIStackView(arrangedSubviews: [caption, deviceNameView, deviceMetaView])
        text.axis = .vertical
        text.spacing = 4
        text.setCustomSpacing(3, after: deviceNameView)

        connectionPillView.font = UIFont.bold(12)
        connectionPillView.textAlignment = .center
        connectionPillView.layer.cornerRadius = 18
        connectionPillView.layer.cornerCurve = .continuous
        connectionPillView.layer.borderWidth = 1
        connectionPillView.setContentHuggingPriority(.required, for: .horizontal)
        connectionPillView.setContentCompressionResistancePriority(.required, for: .horizontal)

        let row = UIStackView(arrangedSubviews: [iconHolder, text, connectionPillView])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 15
        card.append(row)
        renderConnectionPill(connected: false, authenticated: false)

        contentStack.setCustomSpacing(Layout.sectionTop, after: contentStack.arrangedSubviews.last!)
        contentStack.addArrangedSubview(card)
    }

    private func appendStatusCard() {
        statusDotView.text = "●"
        statusDotView.font = UIFont.regular(12)
        statusDotView.textColor = Colors.statusDotIdle
        statusDotView.setContentHuggingPriority(.required, for: .horizontal)

        operationStateView.text = "等待连接车辆"
        operationStateView.font = UIFont.bold(13)
        operationStateView.textColor = Palette.body
        operationStateView.numberOfLines = 0

        let checkGlyph = UILabel()
        checkGlyph.text = "☑"
        checkGlyph.font = UIFont.regular(13)
        checkGlyph.textColor = Palette.accent

        let checkText = UILabel()
        checkText.text = "完成后自动重启"
        checkText.font = UIFont.regular(12)
        checkText.textColor = Colors.autoRestart

        let check = UIStackView(arrangedSubviews: [checkGlyph, checkText])
        check.axis = .horizontal
        check.spacing = 5
        check.isAccessibilityElement = true
        check.accessibilityLabel = "完成后自动重启，已选中"

        let statusLine = UIStackView(
            arrangedSubviews: [statusDotView, operationStateView, check]
        )
        statusLine.axis = .horizontal
        statusLine.alignment = .center
        statusLine.spacing = 9

        buildProgressGroup()

        let stack = UIStackView(arrangedSubviews: [statusLine, progressContainer])
        stack.axis = .vertical
        stack.spacing = 15

        let card = CardView(
            fill: Palette.panelBackground,
            stroke: Palette.panelBorder,
            radius: Metrics.panelRadius,
            padding: UIEdgeInsets(top: 17, left: 18, bottom: 17, right: 18)
        )
        card.append(stack)

        contentStack.setCustomSpacing(16, after: contentStack.arrangedSubviews.last!)
        contentStack.addArrangedSubview(card)
    }

    private func buildProgressGroup() {
        progressFileNameView.text = "firmware.bin"
        progressFileNameView.font = UIFont.regular(12)
        progressFileNameView.textColor = Colors.progressFile
        progressFileNameView.numberOfLines = 0

        progressPercentView.text = "0%"
        progressPercentView.font = UIFont.bold(12)
        progressPercentView.textColor = Palette.accent
        progressPercentView.setContentHuggingPriority(.required, for: .horizontal)

        let header = UIStackView(arrangedSubviews: [progressFileNameView, progressPercentView])
        header.axis = .horizontal
        header.alignment = .center
        header.spacing = 8

        progressBar.progress = 0
        progressBar.trackTintColor = Palette.track
        progressBar.progressTintColor = Palette.accent
        progressBar.translatesAutoresizingMaskIntoConstraints = false
        progressBar.heightAnchor.constraint(
            equalToConstant: Layout.progressBarHeight
        ).isActive = true
        progressBar.layer.cornerRadius = Layout.progressBarHeight / 2
        progressBar.clipsToBounds = true

        progressDetailView.text = "准备写入"
        progressDetailView.font = UIFont.regular(11)
        progressDetailView.textColor = Colors.scanNote
        progressDetailView.numberOfLines = 0

        progressContainer.axis = .vertical
        progressContainer.spacing = 0
        progressContainer.addArrangedSubview(header)
        progressContainer.addArrangedSubview(progressBar)
        progressContainer.addArrangedSubview(progressDetailView)
        progressContainer.setCustomSpacing(9, after: header)
        progressContainer.setCustomSpacing(8, after: progressBar)
        progressContainer.isHidden = true
    }

    private func appendSection(_ title: String) -> UIView {
        let label = SectionLabel(title)
        contentStack.setCustomSpacing(Layout.sectionTop, after: contentStack.arrangedSubviews.last!)
        contentStack.addArrangedSubview(label)
        contentStack.setCustomSpacing(Layout.sectionBottom, after: label)
        return label
    }

    private func appendConnectionSection() {
        _ = appendSection("连接与认证")

        scanButton.addTarget(self, action: #selector(startFilteredScan), for: .touchUpInside)
        unfilteredScanButton.addTarget(
            self, action: #selector(startUnfilteredScan), for: .touchUpInside
        )
        pairButton.addTarget(self, action: #selector(confirmPairing), for: .touchUpInside)

        let twoColumn = UIStackView(arrangedSubviews: [scanButton, unfilteredScanButton])
        twoColumn.axis = .horizontal
        twoColumn.distribution = .fillEqually
        twoColumn.spacing = 10
        twoColumn.heightAnchor.constraint(
            equalToConstant: Layout.twoColumnHeight
        ).isActive = true

        let scanNote = UILabel()
        scanNote.setParagraph(
            "车型名称按车辆 SN 前四位匹配；无过滤扫描会显示全部 BLE 广播，不会自动连接。",
            font: UIFont.regular(11),
            color: Colors.scanNote,
            lineSpacing: 2
        )

        let card = CardView(
            fill: Palette.panelBackground,
            stroke: Palette.panelBorder,
            radius: Metrics.panelRadius,
            padding: UIEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        )
        card.append(twoColumn, margin: 8)
        card.append(pairButton, height: Layout.actionHeight, margin: 8)
        card.append(scanNote, margin: 0)
        contentStack.addArrangedSubview(card)
    }

    private func appendSelectorSection() {
        _ = appendSection("固件型号")

        firmwareSelector.addTarget(
            self, action: #selector(showFirmwarePicker), for: .touchUpInside
        )
        firmwareSelector.heightAnchor.constraint(
            equalToConstant: Layout.selectorHeight
        ).isActive = true

        let card = CardView(
            fill: Palette.panelBackground,
            stroke: Palette.panelBorder,
            radius: Metrics.panelRadius,
            padding: UIEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        )
        card.append(firmwareSelector)
        contentStack.addArrangedSubview(card)
    }

    private func appendOperationSection() {
        let anchor = appendSection("操作列表")
        operationAnchor = anchor

        operationModelView.setParagraph(
            "当前固件方案 · \(selectedFirmware.rawValue)\n以下操作用于恢复所选型号的原厂固件",
            font: UIFont.regular(12),
            color: Palette.tertiary,
            lineSpacing: 3
        )

        disStockButton.addTarget(self, action: #selector(confirmDisStockOta), for: .touchUpInside)
        tftStockButton.addTarget(self, action: #selector(confirmTftOta), for: .touchUpInside)

        let card = CardView(
            fill: Palette.operationBackground,
            stroke: Palette.operationBorder,
            radius: Metrics.operationRadius,
            padding: UIEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        )
        let headerInset = UIView()
        headerInset.translatesAutoresizingMaskIntoConstraints = false
        operationModelView.translatesAutoresizingMaskIntoConstraints = false
        headerInset.addSubview(operationModelView)
        NSLayoutConstraint.activate([
            operationModelView.topAnchor.constraint(equalTo: headerInset.topAnchor, constant: 12),
            operationModelView.leadingAnchor.constraint(
                equalTo: headerInset.leadingAnchor, constant: 8
            ),
            operationModelView.trailingAnchor.constraint(
                equalTo: headerInset.trailingAnchor, constant: -8
            ),
            operationModelView.bottomAnchor.constraint(
                equalTo: headerInset.bottomAnchor, constant: -8
            ),
        ])
        card.append(headerInset, margin: 8)
        card.append(disStockButton, height: Layout.operationHeight, margin: 8)
        card.append(HairlineView.inset(16), height: 1, margin: 0)
        card.append(tftStockButton, height: Layout.operationHeight)
        contentStack.addArrangedSubview(card)
    }

    private func appendAdvancedSection() {
        _ = appendSection("固件列表")

        disSpeedButton.addTarget(self, action: #selector(confirmDisSpeedOta), for: .touchUpInside)
        disUnlockVoltageButton.addTarget(
            self, action: #selector(confirmDisUnlockVoltageOta), for: .touchUpInside
        )
        disStockVoltageButton.addTarget(
            self, action: #selector(confirmDisStockVoltageOta), for: .touchUpInside
        )

        thirdPartyNoticeView.setParagraph(
            "第三方用户上传固件",
            font: UIFont.regular(10),
            color: Colors.thirdPartyNotice,
            lineSpacing: 0
        )
        thirdPartyNoticeView.isHidden = true

        let card = CardView(
            fill: Palette.panelBackground,
            stroke: Palette.panelBorder,
            radius: Metrics.panelRadius,
            padding: UIEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        )
        card.append(disSpeedButton, height: Layout.operationHeight, margin: 8)
        card.append(thirdPartyNoticeView, margin: 0)
        card.append(disUnlockVoltageButton, height: Layout.operationHeight, margin: 8)
        card.append(HairlineView.inset(16), height: 1, margin: 0)
        card.append(disStockVoltageButton, height: Layout.operationHeight)
        contentStack.addArrangedSubview(card)
    }

    private func appendCustomSection() {
        _ = appendSection("自定义固件文件")

        customFirmwareInfo.setParagraph(
            "尚未选择固件文件。",
            font: UIFont.regular(12),
            color: Palette.tertiary,
            lineSpacing: 3
        )

        selectDisFirmwareButton.addTarget(
            self, action: #selector(chooseDisFirmware), for: .touchUpInside
        )
        writeSelectedDisButton.addTarget(
            self, action: #selector(confirmSelectedDisOta), for: .touchUpInside
        )
        selectTftFirmwareButton.addTarget(
            self, action: #selector(chooseTftFirmware), for: .touchUpInside
        )
        writeSelectedTftButton.addTarget(
            self, action: #selector(confirmSelectedTftOta), for: .touchUpInside
        )

        let card = CardView(
            fill: Palette.panelBackground,
            stroke: Palette.panelBorder,
            radius: Metrics.panelRadius,
            padding: UIEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        )
        card.append(customFirmwareInfo, margin: 10)
        card.append(selectDisFirmwareButton, height: Layout.actionHeight, margin: 8)
        card.append(writeSelectedDisButton, height: Layout.actionHeight, margin: 8)
        card.append(selectTftFirmwareButton, height: Layout.actionHeight, margin: 8)
        card.append(writeSelectedTftButton, height: Layout.actionHeight)
        contentStack.addArrangedSubview(card)
    }

    private func appendManageSection() {
        _ = appendSection("连接管理")
        disconnectButton.addTarget(self, action: #selector(disconnectVehicle), for: .touchUpInside)
        contentStack.addArrangedSubview(disconnectButton)
        disconnectButton.heightAnchor.constraint(
            equalToConstant: Layout.actionHeight
        ).isActive = true
    }

    private func appendLogSection() {
        _ = appendSection("运行记录")

        reportView.isEditable = false
        reportView.isSelectable = true
        reportView.backgroundColor = Palette.logBackground
        reportView.textColor = Palette.logText
        reportView.font = UIFont.mono(12)
        reportView.textContainerInset = UIEdgeInsets(top: 16, left: 12, bottom: 16, right: 12)
        reportView.layer.cornerRadius = Metrics.logRadius
        reportView.layer.cornerCurve = .continuous
        reportView.layer.borderWidth = 1
        reportView.layer.borderColor = Palette.logBorder.cgColor
        reportView.translatesAutoresizingMaskIntoConstraints = false
        reportView.heightAnchor.constraint(
            greaterThanOrEqualToConstant: Layout.reportMinHeight
        ).isActive = true

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        reportView.typingAttributes = [
            .font: UIFont.mono(12),
            .foregroundColor: Palette.logText,
            .paragraphStyle: paragraph,
        ]
        contentStack.addArrangedSubview(reportView)
    }

    private func makeBottomNavigation() -> UIView {
        let bar = UIView()
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.backgroundColor = Palette.navBackground
        bar.layer.borderWidth = 1
        bar.layer.borderColor = Palette.navBorder.cgColor
        view.addSubview(bar)

        homeNavItem.addTarget(self, action: #selector(scrollToTop), for: .touchUpInside)
        operationNavItem.addTarget(self, action: #selector(scrollToOperations), for: .touchUpInside)
        homeNavItem.isActive = true

        let row = UIStackView(arrangedSubviews: [homeNavItem, operationNavItem])
        row.axis = .horizontal
        row.distribution = .fillEqually
        row.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(row)

        NSLayoutConstraint.activate([
            bar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bar.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            row.topAnchor.constraint(equalTo: bar.topAnchor, constant: 8),
            row.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
            row.bottomAnchor.constraint(
                equalTo: bar.safeAreaLayoutGuide.bottomAnchor
            ),
            row.heightAnchor.constraint(equalToConstant: 54),
        ])
        return bar
    }

    // MARK: - Connection pill / controls

    private func renderConnectionPill(connected: Bool, authenticated: Bool) {
        connectionPillView.text = authenticated
            ? "已握手"
            : (connected ? "已连接" : "未连接")
        connectionPillView.textColor = connected ? Palette.accent : Palette.secondary
        connectionPillView.backgroundColor = connected
            ? Palette.pillConnectedBackground
            : Palette.pillIdleBackground
        connectionPillView.layer.borderColor = (
            connected ? Palette.pillConnectedBorder : Palette.pillIdleBorder
        ).cgColor

    }

    private var hasTftFirmwareForSelection: Bool { selectedFirmware.hasTftFirmware }

    private func refreshControls() {
        let authenticated = connected && client.isAuthenticated
        let busy = otaInProgress || lightCommandInProgress

        renderConnectionPill(connected: connected, authenticated: authenticated)
        statusDotView.textColor = connected ? Palette.accent : Colors.statusDotIdle

        if !otaInProgress {
            operationStateView.text = authenticated
                ? "可操作 · 已握手"
                : (connected ? "已连接 · 等待握手" : "等待连接车辆")
        }

        if !connected {
            // Android resets the identity block whenever the link is down.
            deviceNameView.text = "等待选择车辆"
            deviceMetaView.text = "扫描后显示车辆信息"
        } else if modelName == nil && deviceNameView.text == "等待选择车辆" {
            deviceNameView.text = "Ninebot 车辆"
        }

        if connected {
            if authenticated {
                deviceMetaView.text = "SN \(client.maskedSerial()) · BLE 已认证"
            } else {
                deviceMetaView.text = "BLE 已连接 · 正在读取车辆身份"
            }
        }

        let canScan = !connected && !busy && !scanning
        scanButton.isEnabled = canScan
        unfilteredScanButton.isEnabled = canScan
        disconnectButton.isEnabled = connected
        firmwareSelector.isEnabled = !busy

        let canWrite = connected && authenticated && !busy
        disStockButton.isEnabled = canWrite
        disSpeedButton.isEnabled = canWrite
        disUnlockVoltageButton.isEnabled = canWrite
        disStockVoltageButton.isEnabled = canWrite
        selectDisFirmwareButton.isEnabled = canWrite
        selectTftFirmwareButton.isEnabled = canWrite
        tftStockButton.isEnabled = canWrite && hasTftFirmwareForSelection
        writeSelectedDisButton.isEnabled = canWrite && selectedDisFirmware != nil
        writeSelectedTftButton.isEnabled = canWrite && selectedTftFirmware != nil

        if !connected {
            otaInProgress = false
            lightCommandInProgress = false
            pairingInProgress = false
        }
    }

    private func updateConnectionUi(_ connectedValue: Bool) {
        connected = connectedValue
        refreshControls()
    }

    // MARK: - Status / progress / log

    private func status(_ message: String) {
        operationStateView.text = message
    }

    private func appendReport(_ text: String) {
        let existing = reportView.text ?? ""
        reportView.text = existing.isEmpty ? text : existing + "\n" + text
        let end = (reportView.text as NSString).length
        reportView.scrollRangeToVisible(NSRange(location: end, length: 0))
    }

    private static let byteFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.groupingSeparator = ","
        return formatter
    }()

    private func showOtaProgress(fileName: String, size: Int) {
        let bytes = Self.byteFormatter.string(from: NSNumber(value: size)) ?? "\(size)"
        progressFileNameView.text = "\(fileName) · \(bytes) B"
        progressPercentView.text = "0%"
        progressBar.progress = 0
        progressDetailView.text = "固件已校验，准备写入"
        progressDetailView.textColor = Colors.scanNote
        progressContainer.isHidden = false
    }

    private func updateOtaProgress(
        channel: String, percent: Int, packetIndex: Int, packetCount: Int
    ) {
        let clamped = min(100, max(0, percent))
        progressPercentView.text = "\(clamped)%"
        progressBar.setProgress(Float(clamped) / 100, animated: false)
        progressDetailView.text = "\(channel) · \(packetIndex) / \(packetCount) 块"
    }

    private func finishOtaProgress(success: Bool, detail: String) {
        if success {
            progressPercentView.text = "100%"
            progressBar.setProgress(1, animated: false)
        }
        progressDetailView.text = detail
        progressDetailView.textColor = success ? Colors.progressDone : Palette.accent
    }

    // MARK: - Firmware selector

    private func updateFirmwareSelector() {
        let voltageVariant = selectedFirmware.isMzMixProfile
        let untested = selectedFirmware == .mzMixUntested
        let profile = untested ? "未测试固件" : "时间电压 V1"

        firmwareSelector.value = selectedFirmware.rawValue
        firmwareSelector.isEnabled = !otaInProgress && !lightCommandInProgress

        operationModelView.setParagraph(
            "当前固件方案 · \(selectedFirmware.rawValue)\n以下操作用于恢复所选型号的原厂固件",
            font: UIFont.regular(12),
            color: Palette.tertiary,
            lineSpacing: 3
        )

        let operationProfile = selectedFirmware.operationProfileLabel
        disSpeedButton.title = "DIS · \(operationProfile)\n仅写入速度解锁"
        disStockButton.title = "DIS · \(operationProfile)\n恢复原厂固件"
        thirdPartyNoticeView.isHidden = !selectedFirmware.isThirdPartySpeedProfile

        tftStockButton.title = hasTftFirmwareForSelection
            ? "TFT · 彩屏仪表\n恢复原厂固件 · v341"
            : "TFT · 彩屏仪表\n暂无固件"

        disUnlockVoltageButton.isHidden = !voltageVariant
        disStockVoltageButton.isHidden = !voltageVariant
        disUnlockVoltageButton.title = "DIS · 显示解锁\nMZMIX2024 · \(profile)"
        disStockVoltageButton.title = "DIS · 原厂基线\nMZMIX2024 · \(profile)"

        appendReport("FIRMWARE PROFILE: \(selectedFirmware.rawValue)")
        status("已选择 \(selectedFirmware.rawValue) 固件")
    }

    // MARK: - Scan

    @objc private func startFilteredScan() { startScan(unfiltered: false) }

    @objc private func startUnfilteredScan() { startScan(unfiltered: true) }

    private func startScan(unfiltered: Bool) {
        guard !scanning else {
            status("扫描正在进行，请等待本次扫描结束。")
            return
        }

        activeScanUnfiltered = unfiltered
        scanHits = []
        scanning = true
        status(unfiltered
            ? "无过滤扫描中：正在收集全部 BLE 广播…"
            : "扫描中，请让车辆仪表保持通电…")
        refreshControls()

        scanner.onFinish = { [weak self] hits in self?.finishScan(hits) }
        scanner.onFailure = { [weak self] failure in
            guard let self, self.scanning else { return }
            self.scanning = false
            self.activeScanUnfiltered = false
            self.refreshControls()
            self.status(failure.localizedDescription)
            self.appendReport("[SCAN] failed: \(failure.localizedDescription)")
        }
        scanner.onLog = { [weak self] line in
            self?.appendReport("[SCAN] \(line)")
        }
        scanner.onStateChange = { [weak self] state in
            guard let self else { return }
            self.appendReport("[SCAN] state=\(BluetoothScanner.describe(state))")
            // A radio that flips off mid-scan never reaches finish(); end it
            // now so the buttons come back and the reason is visible.
            if self.scanning, state != .poweredOn, state != .unknown, state != .resetting {
                self.scanning = false
                self.activeScanUnfiltered = false
                self.refreshControls()
                let reason = state == .unauthorized
                    ? "蓝牙权限被系统拒绝，请在设置中允许本应用使用蓝牙。"
                    : "扫描时蓝牙已关闭，请重新开启蓝牙后重试。"
                self.status(reason)
            }
        }

        do {
            try scanner.start(unfiltered: unfiltered)
        } catch {
            scanning = false
            activeScanUnfiltered = false
            refreshControls()
            status(error.localizedDescription)
        }
    }

    private func finishScan(_ hits: [ScanHit]) {
        guard scanning else { return }
        let unfiltered = activeScanUnfiltered
        scanning = false
        activeScanUnfiltered = false
        refreshControls()

        guard !hits.isEmpty else {
            status(unfiltered
                ? "无过滤扫描未发现任何 BLE 广播，请确认距离、蓝牙和定位服务状态。"
                : "没有扫描到具名 BLE 车辆。请缩短距离后重试。")
            return
        }

        var candidates = hits
        if !unfiltered {
            candidates = hits.filter(\.isVehicleCandidate)
            if candidates.isEmpty {
                // The strict rule needs a 15-character advertised name, but the
                // handshake serial is 14 and CoreBluetooth often drops the local
                // name entirely. Fall back to the relaxed rule before giving up,
                // and say which one produced the list.
                let relaxed = hits.filter(\.isLikelyVehicle)
                if !relaxed.isEmpty {
                    candidates = relaxed
                    appendReport("[SCAN] strict filter empty, relaxed matched \(relaxed.count)")
                } else {
                    // Show what was actually seen; otherwise "no vehicle" is
                    // indistinguishable from "the radio returned nothing".
                    let seen = hits
                        .compactMap(\.advertisedName)
                        .filter { !$0.isEmpty }
                        .prefix(3)
                        .joined(separator: ",")
                    if seen.isEmpty {
                        // No local name at all: Encryption2 derives its key from
                        // the advertised name, so these rows are unusable even
                        // though the radio heard something.
                        status("扫描到 \(hits.count) 个未命名广播（车辆未广播车型名称，无法派生密钥）；请靠近仪表后重新扫描。")
                        appendReport("[SCAN] unnamed=\(hits.count) rejected=")
                    } else {
                        status("扫描到 \(hits.count) 个广播，但没有匹配的车型名称：\(seen)")
                        appendReport("[SCAN] rejected=" + seen)
                    }
                    return
                }
            }
        }
        candidates.sort { $0.rssi > $1.rssi }

        if !unfiltered && candidates.count == 1 {
            status("Target vehicle found; connecting...")
            connect(candidates[0])
            return
        }

        status(unfiltered
            ? "无过滤扫描完成，请人工选择 BLE 设备（不会自动连接）。"
            : "扫描完成，请选择车辆。")

        let sheet = UIAlertController(
            title: unfiltered ? "选择 BLE 设备（无过滤）" : "选择 Ninebot 车辆",
            message: nil,
            preferredStyle: .actionSheet
        )
        for hit in candidates {
            sheet.addAction(UIAlertAction(title: hit.inventoryLabel, style: .default) {
                [weak self] _ in
                self?.connect(hit)
            })
        }
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
        if let popover = sheet.popoverPresentationController {
            popover.sourceView = view
            popover.sourceRect = CGRect(
                x: view.bounds.midX, y: view.bounds.maxY - 80, width: 1, height: 1
            )
        }
        present(sheet, animated: true)
    }

    private func connect(_ hit: ScanHit) {
        currentIdentity = nil
        selectedAddress = hit.peripheral.identifier.uuidString
        selectedFirmware = FirmwareLibrary.profile(
            forSerial: hit.advertisedName, current: selectedFirmware
        )
        updateFirmwareSelector()

        modelName = hit.modelLabel == nil ? nil : VehicleModelCatalog.displayName(hit.advertisedName)
        if let modelName {
            deviceNameView.text = modelName
        } else if let name = hit.advertisedName, !name.isEmpty {
            deviceNameView.text = name
        } else {
            deviceNameView.text = "Ninebot 车辆"
        }
        deviceMetaView.text = "\(hit.advertisedName ?? selectedAddress ?? "") · 正在连接"

        connected = true
        status("正在连接 \(modelName ?? hit.advertisedName ?? "(unnamed)")")
        refreshControls()

        client.connect(peripheral: hit.peripheral, advertisedName: hit.advertisedName)
    }

    // MARK: - Pairing

    @objc private func confirmPairing() {
        guard currentIdentity != nil else {
            status("尚未读取到车辆身份。")
            return
        }
        let sheet = UIAlertController(
            title: "确认临时配对",
            message: "配对会更新车辆保存的 BLE 密钥。请在 60 秒内按下车辆按键确认。\n本机将使用 iOS Keychain 加密保存新密钥。",
            preferredStyle: .alert
        )
        sheet.addAction(UIAlertAction(title: "开始配对", style: .default) { [weak self] _ in
            self?.executePairing()
        })
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(sheet, animated: true)
    }

    private func executePairing() {
        guard let identity = currentIdentity else { return }
        pairingInProgress = true
        refreshControls()
        status("正在准备配对…")

        client.pair(identity: identity) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let key):
                self.keyStore.store(key: key, for: self.selectedAddress)
                self.appendReport("Pairing key: saved with iOS Keychain")
                self.status("配对及车辆认证成功。")
            case .failure(let error):
                self.status("配对失败：\(error.localizedDescription)")
                self.pairButton.isEnabled = self.currentIdentity != nil
            }
            self.refreshControls()
        }
    }

    // MARK: - OTA confirmation chain

    private func requireAuthenticated() -> Bool {
        guard connected && client.isAuthenticated else {
            status("车辆尚未完成 Encryption2 认证。")
            return false
        }
        guard !otaInProgress else {
            status("已有固件操作正在执行。")
            return false
        }
        return true
    }

    private func confirm(
        title: String,
        message: String,
        confirmTitle: String = "继续",
        action: @escaping () -> Void
    ) {
        let sheet = UIAlertController(title: title, message: message, preferredStyle: .alert)
        sheet.addAction(UIAlertAction(title: confirmTitle, style: .destructive) { _ in action() })
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(sheet, animated: true)
    }

    private func showFinalFirmwareConfirmation(target: String, write: @escaping () -> Void) {
        confirm(
            title: "二次确认",
            message: "即将向 \(target) 写入固件。\n\n再次确认继续写入。",
            confirmTitle: "确认写入",
            action: write
        )
    }

    @objc private func confirmDisStockOta() {
        guard requireAuthenticated() else { return }
        confirm(
            title: "确认恢复固件",
            message: "目标：DIS 板 0x01\n\n写入期间保持车辆上电，不要锁车或断开蓝牙。"
        ) { [weak self] in
            self?.showFinalFirmwareConfirmation(target: "DIS 板 0x01") {
                self?.executeDisOta(stock: true, voltage: false)
            }
        }
    }

    @objc private func confirmDisSpeedOta() {
        guard requireAuthenticated() else { return }
        confirm(
            title: "确认写入速度解锁固件",
            message: "目标：DIS 板 0x01\n\n此固件只解除仪表速度显示上限，不包含时间电压、灯条或其他显示修改。\n\n写入期间保持车辆上电，不要锁车或断开蓝牙。"
        ) { [weak self] in
            guard let self else { return }
            self.showFinalFirmwareConfirmation(target: "DIS 板 0x01") {
                self.startBundledDisOta(asset: FirmwareLibrary.speedAsset(for: self.selectedFirmware),
                                        kind: self.selectedFirmware.rawValue + " 速度解锁固件")
            }
        }
    }

    @objc private func confirmDisUnlockVoltageOta() { confirmDisVoltageOta(stock: false) }

    @objc private func confirmDisStockVoltageOta() { confirmDisVoltageOta(stock: true) }

    private func confirmDisVoltageOta(stock: Bool) {
        guard requireAuthenticated() else { return }
        confirm(
            title: stock ? "确认恢复固件" : "确认写入固件",
            message: "目标：DIS 板 0x01\n\n写入期间保持车辆上电，不要锁车或断开蓝牙。"
        ) { [weak self] in
            self?.showFinalFirmwareConfirmation(target: "DIS 板 0x01") {
                self?.executeDisOta(stock: stock, voltage: true)
            }
        }
    }

    @objc private func confirmTftOta() {
        guard requireAuthenticated() else { return }
        guard hasTftFirmwareForSelection else {
            status("当前固件型号暂无 TFT 固件。")
            return
        }
        confirm(
            title: "确认恢复固件",
            message: "目标：TFT 板 0x23\n\n写入期间保持车辆上电，不要锁车或断开蓝牙。"
        ) { [weak self] in
            self?.showFinalFirmwareConfirmation(target: "TFT 板 0x23") {
                self?.startBundledTftOta()
            }
        }
    }

    // MARK: - OTA execution

    private func executeDisOta(stock: Bool, voltage: Bool) {
        let asset: FirmwareAsset
        do {
            asset = voltage
                ? try FirmwareLibrary.voltageAsset(for: selectedFirmware, stock: stock)
                : FirmwareLibrary.stockAsset(for: selectedFirmware)
        } catch {
            otaInProgress = false
            refreshControls()
            status(error.localizedDescription)
            return
        }
        let kind = voltage ? "DIS 时间电压固件" : "DIS 原厂固件"
        startBundledDisOta(asset: asset, kind: kind)
    }

    private func startBundledDisOta(asset: FirmwareAsset, kind: String) {
        otaInProgress = true
        refreshControls()
        status("正在读取并校验内置 \(kind) 固件…")
        appendReport("[DIS OTA] loading \(kind)")

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            do {
                let firmware = try FirmwareLibrary.loadBundled(asset)
                DispatchQueue.main.async {
                    self.runDisOta(firmware: firmware, kind: kind)
                }
            } catch {
                DispatchQueue.main.async {
                    self.finishDisOtaWithError(error)
                }
            }
        }
    }

    private func startBundledTftOta() {
        let asset = FirmwareLibrary.tftStock
        let kind = "TFT 原厂固件"
        otaInProgress = true
        refreshControls()
        status("正在读取并校验内置 \(kind) 固件…")
        appendReport("[TFT OTA] loading \(kind)")

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            do {
                let firmware = try FirmwareLibrary.loadBundled(asset)
                DispatchQueue.main.async {
                    self.runTftOta(firmware: firmware, kind: kind)
                }
            } catch {
                DispatchQueue.main.async {
                    self.finishTftOtaWithError(error)
                }
            }
        }
    }

    private func runDisOta(firmware: Data, kind: String) {
        showOtaProgress(fileName: kind + ".bin", size: firmware.count)
        status("DIS OTA：\(kind)，准备 IAP BEGIN…")
        appendReport("""

        [DIS OTA] firmware verified
        kind=\(kind)
        profile=\(selectedFirmware.rawValue)
        size=\(firmware.count)
        target=0x01
        trans_mode=1
        """)

        let listener = OtaProgressBridge(
            onStage: { [weak self] message in
                self?.status(message)
                self?.appendReport("[DIS OTA] \(message)")
            },
            onProgress: { [weak self] percent, index, count in
                self?.updateOtaProgress(
                    channel: "DIS OTA", percent: percent, packetIndex: index, packetCount: count
                )
                self?.status("DIS OTA \(percent)%  (\(index)/\(count))")
            },
            onFinished: { [weak self] error in
                guard let self else { return }
                if let error {
                    self.finishDisOtaWithError(error)
                } else {
                    self.otaInProgress = false
                    self.refreshControls()
                    self.finishOtaProgress(success: true, detail: "完成 · IAP CRC 已通过")
                    self.status("DIS OTA 完成：IAP CRC 已通过。")
                    self.appendReport("[DIS OTA] completed: \(kind)")
                }
            }
        )

        do {
            try client.startDisOta(firmware: firmware, listener: listener)
        } catch {
            finishDisOtaWithError(error)
        }
    }

    private func runTftOta(firmware: Data, kind: String) {
        showOtaProgress(fileName: kind + ".bin", size: firmware.count)
        status("TFT OTA：\(kind)，准备 IAP BEGIN…")
        appendReport("""

        [TFT OTA] firmware verified
        kind=\(kind)
        size=\(firmware.count)
        target=0x23
        trans_mode=5
        """)

        let listener = OtaProgressBridge(
            onStage: { [weak self] message in
                self?.status(message)
                self?.appendReport("[TFT OTA] \(message)")
            },
            onProgress: { [weak self] percent, index, count in
                self?.updateOtaProgress(
                    channel: "TFT OTA", percent: percent, packetIndex: index, packetCount: count
                )
                self?.status("TFT OTA \(percent)%  (\(index)/\(count))")
            },
            onFinished: { [weak self] error in
                guard let self else { return }
                if let error {
                    self.finishTftOtaWithError(error)
                } else {
                    self.otaInProgress = false
                    self.refreshControls()
                    self.finishOtaProgress(success: true, detail: "完成 · IAP RESET 已发送")
                    self.status("TFT OTA 完成，IAP RESET 已发送。")
                    self.appendReport("[TFT OTA] completed: \(kind)")
                }
            }
        )

        do {
            try client.startTftOta(firmware: firmware, listener: listener)
        } catch {
            finishTftOtaWithError(error)
        }
    }

    private func finishDisOtaWithError(_ error: Error) {
        otaInProgress = false
        refreshControls()
        let message = Self.rootMessage(error)
        finishOtaProgress(success: false, detail: "失败 · " + message)
        status("DIS OTA 失败：" + message)
        appendReport("[DIS OTA] failed: " + message)
    }

    private func finishTftOtaWithError(_ error: Error) {
        otaInProgress = false
        refreshControls()
        let message = Self.rootMessage(error)
        finishOtaProgress(success: false, detail: "失败 · " + message)
        status("TFT OTA 失败：" + message)
        appendReport("[TFT OTA] failed: " + message)
    }

    private static func rootMessage(_ error: Error) -> String {
        var value = error as NSError
        while let next = value.userInfo[NSUnderlyingErrorKey] as? NSError {
            value = next
        }
        return value.localizedDescription
    }

    // MARK: - Custom firmware files

    @objc private func chooseDisFirmware() { chooseFirmwareFile(tft: false) }

    @objc private func chooseTftFirmware() { chooseFirmwareFile(tft: true) }

    private func chooseFirmwareFile(tft: Bool) {
        guard !otaInProgress, !lightCommandInProgress else {
            status("已有固件操作正在执行。")
            return
        }
        // Android used ACTION_OPEN_DOCUMENT with type */*.
        let picker = UIDocumentPickerViewController(
            forOpeningContentTypes: [.item], asCopy: true
        )
        picker.delegate = self
        picker.allowsMultipleSelection = false
        if tft { picker.restorationIdentifier = "tft" } else { picker.restorationIdentifier = "dis" }
        present(picker, animated: true)
    }

    private func loadFirmwareFile(url: URL, tft: Bool) {
        status(tft ? "正在读取 TFT 固件文件…" : "正在读取 DIS 固件文件…")
        let name = url.lastPathComponent

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            do {
                let result = try FirmwareLibrary.loadPicked(url: url, isTft: tft)
                let recommendation = FirmwareLibrary.recommendedLabel(result.digest)
                DispatchQueue.main.async {
                    let picked = PickedFirmware(
                        data: result.data, name: name, sha256: result.digest
                    )
                    if tft {
                        self.selectedTftFirmware = picked
                    } else {
                        self.selectedDisFirmware = picked
                    }
                    self.updateCustomFirmwareInfo()
                    self.refreshControls()
                    self.status(
                        "已选择 " + name
                        + (recommendation == nil
                            ? "（自定义固件）"
                            : "（推荐：\(recommendation!)）")
                    )
                    self.appendReport("""

                    [CUSTOM FW] target=\(tft ? "TFT 0x23" : "DIS 0x01")
                    name=\(name)
                    size=\(result.data.count)
                    sha256=\(result.digest)
                    match=\(recommendation ?? "custom")
                    """)
                }
            } catch {
                DispatchQueue.main.async {
                    self.status("固件文件读取失败：" + Self.rootMessage(error))
                }
            }
        }
    }

    private func updateCustomFirmwareInfo() {
        func describe(_ label: String, _ picked: PickedFirmware?) -> String {
            guard let picked else { return "\(label)：未选择" }
            let recommendation = FirmwareLibrary.recommendedLabel(picked.sha256)
            let type = recommendation == nil
                ? "类型：自定义固件"
                : "类型：推荐固件（\(recommendation!)）"
            return "\(label)：\(picked.name)\n\(type)"
        }
        let text = describe("DIS", selectedDisFirmware)
            + "\n\n"
            + describe("TFT", selectedTftFirmware)
        customFirmwareInfo.setParagraph(
            text,
            font: UIFont.regular(12),
            color: Palette.tertiary,
            lineSpacing: 3
        )
    }

    @objc private func confirmSelectedDisOta() { confirmSelectedFirmwareOta(tft: false) }

    @objc private func confirmSelectedTftOta() { confirmSelectedFirmwareOta(tft: true) }

    private func confirmSelectedFirmwareOta(tft: Bool) {
        guard requireAuthenticated() else { return }
        guard let picked = tft ? selectedTftFirmware : selectedDisFirmware else {
            status(tft ? "请先选择 TFT 固件文件。" : "请先选择 DIS 固件文件。")
            return
        }
        let target = tft ? "TFT 板 0x23" : "DIS 板 0x01"
        confirm(
            title: "确认写入固件",
            message: "目标：\(target)\n文件：\(picked.name)\n\n写入期间保持车辆上电，不要锁车或断开蓝牙。"
        ) { [weak self] in
            guard let self else { return }
            self.showFinalFirmwareConfirmation(target: target) {
                self.otaInProgress = true
                self.refreshControls()
                if tft {
                    self.runTftOta(firmware: picked.data, kind: "TFT 固件")
                } else {
                    self.runDisOta(firmware: picked.data, kind: "DIS 固件")
                }
            }
        }
    }

    // MARK: - Light bar (kept from the Android build; its entry point is the
    // quick menu because the original never wired one up)

    private func showHandleLightColorPicker() {
        guard !otaInProgress, !lightCommandInProgress else {
            status("已有固件或灯条操作正在执行。")
            return
        }
        let picker = ColorPickerViewController(initialColor: lastHandleLightColor)
        picker.onSend = { [weak self] color in
            self?.sendHandleLightColor(color)
        }
        present(picker, animated: true)
    }

    private func sendHandleLightColor(_ color: UIColor) {
        guard connected && client.isAuthenticated else {
            status("车辆尚未完成 Encryption2 认证。")
            return
        }
        guard !otaInProgress, !lightCommandInProgress else {
            status("已有固件或灯条操作正在执行。")
            return
        }

        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        color.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        let r = UInt8((red * 255).rounded())
        let g = UInt8((green * 255).rounded())
        let b = UInt8((blue * 255).rounded())
        let white: UInt8 = (r == 255 && g == 255 && b == 255) ? 255 : 0

        let payload = Data([r, g, b, white])
        lastHandleLightColor = color
        lightCommandInProgress = true
        refreshControls()

        let hex = color.hexString
        status("正在将两侧 RGB 灯条设为 \(hex)…")
        appendReport("""

        [RGB] handle light = \(hex)
        [RGB] RGB1 index=142 bytes=\(Self.toHexSpaced(payload))
        [RGB] RGB2 index=157 bytes=\(Self.toHexSpaced(payload))
        """)

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            var failure: Error?
            do {
                try self.client.setHandleRgbColors(rgb1: payload, rgb2: payload)
            } catch {
                failure = error
            }
            DispatchQueue.main.async {
                self.lightCommandInProgress = false
                self.refreshControls()
                if let failure {
                    let message = Self.rootMessage(failure)
                    self.status("RGB 灯条写入失败：" + message)
                    self.appendReport("[RGB] failed: " + message)
                } else {
                    self.status("\(hex) 灯条指令已发送；请观察仪表两侧 RGB 灯条。")
                    self.appendReport("[RGB] sent successfully")
                }
            }
        }
    }

    private static func toHexSpaced(_ data: Data) -> String {
        data.map { String(format: "%02X", $0) }.joined(separator: " ")
    }

    // MARK: - Dialogs

    private func showStartupDisclaimer() {
        let sheet = UIAlertController(
            title: "免责声明",
            message: "本工具用于个人设备调试与固件维护。固件写入可能导致仪表失效、车辆不可用或失去保修。\n\n写入前请确认车辆型号、仪表方案和固件版本完全匹配。标注为“第三方用户上传固件”的文件由使用者自行确认来源、完整性和适用性。因选错型号或写入不匹配固件造成的后果，由使用者自行承担。",
            preferredStyle: .alert
        )
        sheet.addAction(UIAlertAction(title: "我已知晓并继续", style: .default))
        sheet.addAction(UIAlertAction(title: "退出", style: .cancel) { _ in
            // `NSXPCConnection.suspend` is a private selector (App Review
            // rejection, and it no longer resolves on recent iOS). Closing the
            // scene and terminating is the supported equivalent for a
            // sideloaded debugging tool.
            UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .forEach { scene in
                    UIApplication.shared.requestSceneSessionDestruction(
                        scene.session,
                        options: nil,
                        errorHandler: nil
                    )
                }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { exit(0) }
        })
        present(sheet, animated: true)
    }

    @objc private func showQuickMenu() {
        let sheet = UIAlertController(
            title: "九号调试",
            message: "DIS 与 TFT 仪表固件写入工具\n\n请先完成车辆握手，再执行写入操作。",
            preferredStyle: .actionSheet
        )
        sheet.addAction(UIAlertAction(title: "返回顶部", style: .default) { [weak self] _ in
            self?.scrollToTop()
        })
        sheet.addAction(UIAlertAction(title: "RGB 灯条调色盘", style: .default) { [weak self] _ in
            self?.showHandleLightColorPicker()
        })
        sheet.addAction(UIAlertAction(title: "关闭", style: .cancel))
        if let popover = sheet.popoverPresentationController {
            popover.sourceView = view
            popover.sourceRect = CGRect(
                x: view.bounds.maxX - 40, y: 60, width: 1, height: 1
            )
        }
        present(sheet, animated: true)
    }

    @objc private func showFirmwarePicker() {
        guard !otaInProgress else { return }
        let picker = FirmwarePickerViewController(current: selectedFirmware)
        picker.anchorView = firmwareSelector
        picker.onSelect = { [weak self] profile in
            guard let self, profile != self.selectedFirmware else { return }
            self.selectedFirmware = profile
            self.updateFirmwareSelector()
            self.refreshControls()
        }
        present(picker, animated: true)
    }

    // MARK: - Navigation / disconnect

    @objc private func scrollToTop() {
        homeNavItem.isActive = true
        operationNavItem.isActive = false
        scrollView.setContentOffset(
            CGPoint(x: 0, y: -scrollView.adjustedContentInset.top), animated: true
        )
    }

    @objc private func scrollToOperations() {
        guard let anchor = operationAnchor else { return }
        homeNavItem.isActive = false
        operationNavItem.isActive = true
        let frame = anchor.convert(anchor.bounds, to: scrollView)
        scrollView.setContentOffset(
            CGPoint(x: 0, y: frame.minY - scrollView.adjustedContentInset.top - 8),
            animated: true
        )
    }

    @objc private func disconnectVehicle() {
        client.disconnect()
        connected = false
        currentIdentity = nil
        refreshControls()
    }
}

// MARK: - VehicleBleClient.Listener

extension VehicleHandshakeViewController: VehicleBleClient.Listener {

    func onStatus(_ message: String) {
        DispatchQueue.main.async { self.status(message) }
    }

    func onLog(_ message: String) {
        DispatchQueue.main.async { self.appendReport(message) }
    }

    func onIdentity(_ identity: VehicleIdentity) {
        DispatchQueue.main.async {
            self.currentIdentity = identity
            self.refreshControls()
            self.appendReport("""

            Vehicle identity
            serial=\(self.client.maskedSerial())
            saved_key_on_vehicle=\(identity.savedKey)
            auth_param_length=\(identity.authParameter.count)
            """)

            if self.pairingInProgress {
                self.status("已重新读取车辆身份，继续等待配对确认…")
                return
            }
            self.status(identity.savedKey
                ? "车辆已有 BLE 密码；请使用临时配对重新认证。"
                : "车辆尚未保存 BLE 密码；请点击“开始临时配对”。")
            self.pairButton.isEnabled = true
        }
    }

    func onAuthenticated() {
        DispatchQueue.main.async {
            self.pairingInProgress = false
            self.pairButton.isEnabled = false
            self.refreshControls()
            self.status("车辆认证成功，可以写入仪表固件。")
            self.appendReport("""

            AUTHENTICATION: OK
            [DIS OTA / ROLLBACK] READY
            [TFT OTA / ROLLBACK] READY
            """)
        }
    }

    func onDisconnected(_ reason: String) {
        DispatchQueue.main.async {
            self.otaInProgress = false
            self.connected = false
            self.currentIdentity = nil
            self.refreshControls()
            self.status(reason)
        }
    }
}

// MARK: - Document picker

extension VehicleHandshakeViewController: UIDocumentPickerDelegate {

    func documentPicker(
        _ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]
    ) {
        guard let url = urls.first else { return }
        let tft = controller.restorationIdentifier == "tft"
        loadFirmwareFile(url: url, tft: tft)
    }
}

// MARK: - OTA listener bridge

/// Adapts the three callbacks to closures so each OTA run can build a fresh
/// listener without another class per board.
private final class OtaProgressBridge: OtaListener {
    private let onStageHandler: (String) -> Void
    private let onProgressHandler: (Int, Int, Int) -> Void
    private let onFinishedHandler: (Error?) -> Void

    init(
        onStage: @escaping (String) -> Void,
        onProgress: @escaping (Int, Int, Int) -> Void,
        onFinished: @escaping (Error?) -> Void
    ) {
        onStageHandler = onStage
        onProgressHandler = onProgress
        onFinishedHandler = onFinished
    }

    /// The OTA runner invokes these from `DispatchQueue.global`, while every
    /// handler touches UIKit (labels, progress view, text view scrolling). The
    /// Android original wraps each call in `runOnUiThread`; hop here once so the
    /// behaviour matches and no UI is mutated off the main thread.
    func onStage(_ message: String) {
        DispatchQueue.main.async { [onStageHandler] in onStageHandler(message) }
    }

    func onProgress(percent: Int, packetIndex: Int, packetCount: Int) {
        DispatchQueue.main.async { [onProgressHandler] in
            onProgressHandler(percent, packetIndex, packetCount)
        }
    }

    func onFinished(error: Error?) {
        DispatchQueue.main.async { [onFinishedHandler] in onFinishedHandler(error) }
    }
}

// MARK: - Gradient backdrop

/// `GradientDrawable` with `TL_BR` orientation: light at the top-left corner,
/// warm at the bottom-right.
private final class GradientView: UIView {
    override class var layerClass: AnyClass { CAGradientLayer.self }

    override init(frame: CGRect) {
        super.init(frame: frame)
        guard let gradient = layer as? CAGradientLayer else { return }
        gradient.colors = [
            Palette.gradientTop.cgColor,
            Palette.gradientMid.cgColor,
            Palette.gradientBottom.cgColor,
        ]
        gradient.locations = [0, 0.45, 1]
        gradient.startPoint = CGPoint(x: 0, y: 0)
        gradient.endPoint = CGPoint(x: 1, y: 1)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

// MARK: - Firmware selector

/// `createFirmwareDropdown()`: an outlined box with the hint "固件型号", the
/// current profile in bold and a chevron that opens the popup.
private final class FirmwareSelectorView: UIControl {

    private let hint = UILabel()
    private let valueLabel = UILabel()
    private let chevron = UIImageView(image: AppIcons.dropdownArrow)

    var value: String {
        get { valueLabel.text ?? "" }
        set { valueLabel.text = newValue }
    }

    override var isEnabled: Bool {
        didSet { alpha = isEnabled ? 1 : 0.55 }
    }

    override var isHighlighted: Bool {
        didSet {
            layer.borderColor = (
                isHighlighted ? Palette.accent : UIColor(rgb: 0x373D4B)
            ).cgColor
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        backgroundColor = UIColor(rgb: 0x11141B)
        layer.cornerRadius = 16
        layer.cornerCurve = .continuous
        layer.borderWidth = 1
        layer.borderColor = UIColor(rgb: 0x373D4B).cgColor

        hint.text = "固件型号"
        hint.font = UIFont.regular(11)
        hint.textColor = Palette.secondary
        hint.isUserInteractionEnabled = false

        valueLabel.font = UIFont.bold(15)
        valueLabel.textColor = Palette.title
        valueLabel.isUserInteractionEnabled = false

        chevron.contentMode = .scaleAspectFit
        chevron.tintColor = UIColor(rgb: 0xBEC7D3)
        chevron.isUserInteractionEnabled = false
        chevron.translatesAutoresizingMaskIntoConstraints = false

        let text = UIStackView(arrangedSubviews: [hint, valueLabel])
        text.axis = .vertical
        text.spacing = 1
        text.isUserInteractionEnabled = false
        text.translatesAutoresizingMaskIntoConstraints = false

        addSubview(text)
        addSubview(chevron)

        NSLayoutConstraint.activate([
            text.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            text.centerYAnchor.constraint(equalTo: centerYAnchor),
            text.trailingAnchor.constraint(
                lessThanOrEqualTo: chevron.leadingAnchor, constant: -8
            ),
            chevron.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            chevron.centerYAnchor.constraint(equalTo: centerYAnchor),
            chevron.widthAnchor.constraint(equalToConstant: 20),
            chevron.heightAnchor.constraint(equalToConstant: 20),
        ])

        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var accessibilityLabel: String? {
        get { "固件型号 \(value)" }
        set {}
    }
}

// MARK: - Bottom navigation item

/// `createNavigationItem()` + `styleNavigationItem()`.
private final class NavItemButton: UIControl {

    private let label = UILabel()

    var isActive = false {
        didSet { applyStyle() }
    }

    init(title: String) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        layer.cornerRadius = 14
        layer.cornerCurve = .continuous
        layer.borderWidth = 1

        label.attributedText = NSAttributedString(
            string: title,
            attributes: [
                .font: UIFont.regular(12),
                .paragraphStyle: {
                    let paragraph = NSMutableParagraphStyle()
                    paragraph.lineSpacing = 3
                    paragraph.alignment = .center
                    return paragraph
                }(),
            ]
        )
        label.numberOfLines = 0
        label.textAlignment = .center
        label.isUserInteractionEnabled = false
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)

        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 10),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -10),
        ])

        isAccessibilityElement = true
        accessibilityLabel = title.replacingOccurrences(of: "\n", with: " ")
        accessibilityTraits = .button
        applyStyle()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func applyStyle() {
        label.textColor = isActive ? Palette.accent : Palette.secondary
        backgroundColor = isActive ? UIColor(rgb: 0x23161A) : .clear
        layer.borderColor = (
            isActive ? UIColor(rgb: 0x583139) : UIColor.clear
        ).cgColor
    }
}

#if DEBUG
extension VehicleHandshakeViewController {
    /// Simulator-only driver used by the `-uiTap` launch argument so states that
    /// normally need a finger (scan failure, firmware sheet, quick menu) can be
    /// captured headlessly. Never compiled into Release.
    fileprivate func performDebugTap(_ name: String) {
        switch name {
        case "扫描":
            startFilteredScan()
        case "无过滤扫描":
            startUnfilteredScan()
        case "固件型号":
            showFirmwarePicker()
        case "菜单":
            showQuickMenu()
        case "免责声明":
            showStartupDisclaimer()
        case "灯条":
            showHandleLightColorPicker()
        default:
            appendReport("[UI] unknown tap target \(name)")
        }
    }
}
#endif
