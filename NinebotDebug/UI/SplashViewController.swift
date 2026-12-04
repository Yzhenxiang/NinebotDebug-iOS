import UIKit

/// Port of `com.reawork.tftpatcher.SplashActivity`.
///
/// Android builds the screen in code (FrameLayout + GradientDrawable + two
/// centred children) and plays one `AnimatorSet` with a shared
/// `DecelerateInterpolator(1.65)`. Here the same hierarchy is expressed with
/// Auto Layout and the same timeline with `UIView.animate`, so the two builds
/// fade and drift at identical speeds.
final class SplashViewController: UIViewController {

    // MARK: - Timeline (seconds, straight from playIntro/fadeIntoMain)

    private enum Timing {
        static let logoAlpha: TimeInterval = 0.92
        static let logoLift: TimeInterval = 1.18
        static let logoScale: TimeInterval = 1.08
        static let brandAlphaDelay: TimeInterval = 0.68
        static let brandAlpha: TimeInterval = 0.76
        static let brandRiseDelay: TimeInterval = 0.68
        static let brandRise: TimeInterval = 0.82
        /// The whole `AnimatorSet` ends with its last-running child (brandRise).
        static let introEnd: TimeInterval = brandRiseDelay + brandRise
        /// `root.postDelayed(..., 330)` before the cross-fade.
        static let holdAfterIntro: TimeInterval = 0.33
        static let fadeOut: TimeInterval = 0.32
    }

    // MARK: - Geometry (dp values rendered 1:1 as points)

    private enum Geometry {
        static let logoSize: CGFloat = 164
        static let logoStartOffset: CGFloat = -8
        static let logoEndOffset: CGFloat = -32
        static let brandStartOffset: CGFloat = 128
        static let brandEndOffset: CGFloat = 112
    }

    // MARK: - Public API

    /// Invoked exactly once, after the splash has faded out — the iOS stand-in
    /// for `startActivity(VehicleHandshakeActivity)`.
    var onFinish: (() -> Void)?

    // MARK: - Views

    private let gradientLayer = CAGradientLayer()

    private lazy var logoView: UIImageView = {
        let view = UIImageView(image: UIImage(named: "app_icon_eye"))
        view.contentMode = .scaleAspectFit
        view.translatesAutoresizingMaskIntoConstraints = false
        view.alpha = 0
        view.transform = CGAffineTransform(scaleX: 0.92, y: 0.92)
        view.isAccessibilityElement = false
        return view
    }()

    private lazy var brandLabel: UILabel = {
        let label = UILabel()
        label.numberOfLines = 1
        label.textAlignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        label.alpha = 0
        label.attributedText = Self.makeBrandText()
        label.layer.shadowColor = UIColor(rgb: 0x781420).cgColor
        label.layer.shadowOpacity = 1
        label.layer.shadowRadius = 12
        label.layer.shadowOffset = CGSize(width: 0, height: 2)
        label.layer.masksToBounds = false
        return label
    }()

    // MARK: - Animated constraints

    private var logoCenterY: NSLayoutConstraint?
    private var brandCenterY: NSLayoutConstraint?

    // MARK: - State

    private var hasStartedIntro = false
    private var hasFinished = false

    // MARK: - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()

        // Android tints the status and navigation bars rgb(3, 4, 6); the closest
        // UIKit equivalent is the surface revealed around the gradient.
        view.backgroundColor = UIColor(rgb: 0x030406)

        gradientLayer.colors = [
            UIColor(rgb: 0x010204).cgColor,
            UIColor(rgb: 0x06070A).cgColor,
            UIColor(rgb: 0x12060A).cgColor
        ]
        gradientLayer.locations = [0, 0.55, 1]
        gradientLayer.startPoint = CGPoint(x: 0, y: 0)
        gradientLayer.endPoint = CGPoint(x: 1, y: 1)
        view.layer.insertSublayer(gradientLayer, at: 0)

        view.addSubview(logoView)
        view.addSubview(brandLabel)

        let logoCenterY = logoView.centerYAnchor.constraint(
            equalTo: view.centerYAnchor,
            constant: Geometry.logoStartOffset
        )
        let brandCenterY = brandLabel.centerYAnchor.constraint(
            equalTo: view.centerYAnchor,
            constant: Geometry.brandStartOffset
        )
        self.logoCenterY = logoCenterY
        self.brandCenterY = brandCenterY

        NSLayoutConstraint.activate([
            logoView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            logoCenterY,
            logoView.widthAnchor.constraint(equalToConstant: Geometry.logoSize),
            logoView.heightAnchor.constraint(equalToConstant: Geometry.logoSize),

            brandLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            brandCenterY,
            brandLabel.leadingAnchor.constraint(
                greaterThanOrEqualTo: view.safeAreaLayoutGuide.leadingAnchor,
                constant: Metrics.screenPadding
            ),
            brandLabel.trailingAnchor.constraint(
                lessThanOrEqualTo: view.safeAreaLayoutGuide.trailingAnchor,
                constant: -Metrics.screenPadding
            )
        ])
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()

        // The gradient is a bare layer, so it has to follow the view bounds by
        // hand (Android's GradientDrawable does this on its own).
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradientLayer.frame = view.bounds
        CATransaction.commit()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        startIntroIfNeeded()
    }

    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

    // MARK: - Intro (playIntro)

    private func startIntroIfNeeded() {
        guard !hasStartedIntro else { return }
        hasStartedIntro = true

        // The Android build animates every property from one AnimationSet, so
        // all six tracks start together and each decelerates across its own
        // duration. Six matching UIView.animate calls reproduce that.
        UIView.animate(
            withDuration: Timing.logoAlpha,
            delay: 0,
            options: [.curveEaseOut, .beginFromCurrentState]
        ) {
            self.logoView.alpha = 1
        }

        UIView.animate(
            withDuration: Timing.logoLift,
            delay: 0,
            options: [.curveEaseOut, .beginFromCurrentState]
        ) {
            self.logoCenterY?.constant = Geometry.logoEndOffset
            self.view.layoutIfNeeded()
        }

        UIView.animate(
            withDuration: Timing.logoScale,
            delay: 0,
            options: [.curveEaseOut, .beginFromCurrentState]
        ) {
            self.logoView.transform = .identity
        }

        UIView.animate(
            withDuration: Timing.brandAlpha,
            delay: Timing.brandAlphaDelay,
            options: [.curveEaseOut, .beginFromCurrentState]
        ) {
            self.brandLabel.alpha = 1
        }

        UIView.animate(
            withDuration: Timing.brandRise,
            delay: Timing.brandRiseDelay,
            options: [.curveEaseOut, .beginFromCurrentState]
        ) {
            self.brandCenterY?.constant = Geometry.brandEndOffset
            self.view.layoutIfNeeded()
        }

        scheduleFadeOut()
    }

    private func scheduleFadeOut() {
        let delay = Timing.introEnd + Timing.holdAfterIntro
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.fadeIntoMain()
        }
    }

    // MARK: - Outro (fadeIntoMain / openMain)

    private func fadeIntoMain() {
        // If the window is already gone there is nothing left to animate, but
        // the hand-off still has to happen exactly once.
        guard view.window != nil else {
            finish()
            return
        }

        UIView.animate(
            withDuration: Timing.fadeOut,
            delay: 0,
            options: [.curveEaseOut, .beginFromCurrentState]
        ) {
            self.view.alpha = 0
        } completion: { _ in
            self.finish()
        }
    }

    private func finish() {
        guard !hasFinished else { return }
        hasFinished = true
        onFinish?()
    }

    // MARK: - Text

    private static func makeBrandText() -> NSAttributedString {
        let fontSize: CGFloat = 18
        // Android: `setLetterSpacing(0.24f)` — 0.24 em, i.e. 0.24 × font size.
        let kern = fontSize * 0.24
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center

        return NSAttributedString(
            string: "恶世科技",
            attributes: [
                .font: UIFont.systemFont(ofSize: fontSize, weight: .ultraLight),
                .foregroundColor: UIColor(rgb: 0xE1E6ED),
                .kern: kern,
                .paragraphStyle: paragraph
            ]
        )
    }
}
