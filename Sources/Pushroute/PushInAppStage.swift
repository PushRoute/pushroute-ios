#if os(iOS)
import StoreKit
import UIKit

extension PushCore {
    /// Connects the messages inside the app with the screen. In the service extension there is none.
    @MainActor func startInApp() {
        guard let application = ApplePushSystem.application, inApp.stage == nil else { return }
        inApp.stage = InAppWindowStage()
        let center = NotificationCenter.default
        // The observers live as long as the app, like the SDK.
        _ = center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.inApp.appIsActive() }
        }
        _ = center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.inApp.appIsAway() }
        }
        if application.applicationState == .active { inApp.appIsActive() }
    }
}

/// Draws each message in a window of its own, over the one of the app: it works the same with
/// UIKit and SwiftUI, and touches nothing of the app.
@MainActor final class InAppWindowStage: InAppStage {
    private var window: InAppWindow?

    func show(_ campaign: InAppCampaign, image: InAppPicture?, ended: @escaping @MainActor (PushInAppButton?) -> Void) -> Bool {
        let scenes = ApplePushSystem.application?.connectedScenes.compactMap { $0 as? UIWindowScene } ?? []
        guard window == nil, let scene = scenes.first(where: { $0.activationState == .foregroundActive && $0.session.role == .windowApplication }),
              // The app has drawn nothing yet.
              let below = scene.windows.first(where: \.isKeyWindow) ?? scene.windows.first(where: { !$0.isHidden }) else { return false }
        let controller = InAppViewController(campaign, image, below: below) { [weak self] button in
            self?.window?.isHidden = true
            self?.window = nil
            ended(button)
        }
        let window = InAppWindow(windowScene: scene)
        window.isModal = campaign.form != .banner
        window.windowLevel = UIWindow.Level(UIWindow.Level.alert.rawValue - 1)
        window.backgroundColor = .clear
        // As the app looks, which may not be as the system does.
        window.overrideUserInterfaceStyle = below.traitCollection.userInterfaceStyle
        window.rootViewController = controller
        window.isHidden = false
        self.window = window
        if window.isModal { below.endEditing(true) }
        return true
    }

    func askForReview() -> Bool {
        let scenes = ApplePushSystem.application?.connectedScenes.compactMap { $0 as? UIWindowScene } ?? []
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive && $0.session.role == .windowApplication }) else { return false }
        if #available(iOS 16, *) {
            AppStore.requestReview(in: scene)
        } else {
            SKStoreReviewController.requestReview(in: scene)
        }
        return true
    }

    func dismiss() { (window?.rootViewController as? InAppViewController)?.end(nil) }
}

final class InAppWindow: UIWindow {
    /// False: what is touched outside of the message is of the app.
    var isModal = true

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let hit = super.hitTest(point, with: event) else { return nil }
        return !isModal && (hit === self || hit === rootViewController?.view) ? nil : hit
    }
}

final class InAppViewController: UIViewController {
    private let campaign: InAppCampaign
    private let image: InAppPicture?
    private weak var below: UIWindow?
    private var ended: (@MainActor (PushInAppButton?) -> Void)?
    private let box = UIView()
    private let titleLabel = UILabel()
    private let scroll = UIScrollView()
    private var row: UIStackView?
    private var tallest: NSLayoutConstraint?
    private var isBanner: Bool { campaign.form == .banner }

    init(_ campaign: InAppCampaign, _ image: InAppPicture?, below: UIWindow, ended: @escaping @MainActor (PushInAppButton?) -> Void) {
        (self.campaign, self.image, self.below, self.ended) = (campaign, image, below, ended)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    // As the screen behind: a message must not turn an app that does not turn.
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        below?.rootViewController?.supportedInterfaceOrientations ?? .all
    }
    override var prefersStatusBarHidden: Bool { below?.rootViewController?.prefersStatusBarHidden ?? false }
    override var preferredStatusBarStyle: UIStatusBarStyle {
        guard campaign.form == .full else { return below?.rootViewController?.preferredStatusBarStyle ?? .default }
        let back = palette(traitCollection).background
        return 0.299 * back.red + 0.587 * back.green + 0.114 * back.blue > 0.5 ? .darkContent : .lightContent
    }

    private func palette(_ traits: UITraitCollection) -> InAppCampaign.Palette {
        traits.userInterfaceStyle == .dark ? campaign.dark : campaign.light
    }

    private func color(_ part: KeyPath<InAppCampaign.Palette, InAppColor>) -> UIColor {
        let (light, dark) = (campaign.light, campaign.dark)
        return UIColor { traits in
            let color = (traits.userInterfaceStyle == .dark ? dark : light)[keyPath: part]
            return UIColor(red: color.red, green: color.green, blue: color.blue, alpha: 1)
        }
    }

    // MARK: Drawing

    override func viewDidLoad() {
        super.viewDidLoad()
        box.backgroundColor = color(\.background)
        box.accessibilityViewIsModal = !isBanner
        box.accessibilityIdentifier = "pushroute.inapp"
        box.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(box)

        let texts = UIStackView(arrangedSubviews: [titleLabel])
        texts.axis = .vertical
        texts.spacing = isBanner ? 2 : 8
        titleLabel.accessibilityTraits = .header
        write(campaign.title, in: titleLabel, style: isBanner ? .headline : .title2, isBold: true)
        if !campaign.body.isEmpty {
            let body = UILabel()
            write(campaign.body, in: body, style: isBanner ? .subheadline : .body, isBold: false)
            texts.addArrangedSubview(body)
        }

        // What does not fit, as with very large texts or a phone on its side, moves.
        scroll.alwaysBounceVertical = false
        let content = UIStackView()
        content.axis = isBanner ? .horizontal : .vertical
        content.alignment = isBanner ? .top : .fill
        content.spacing = isBanner ? 12 : 20
        if let picture = picture() { content.addArrangedSubview(picture) }
        content.addArrangedSubview(texts)
        let buttons = buttons()
        let column = UIStackView(arrangedSubviews: [scroll] + (buttons.map { [$0] } ?? []))
        column.axis = .vertical
        column.spacing = isBanner ? 12 : 20
        for inner in [content, column] as [UIView] { inner.translatesAutoresizingMaskIntoConstraints = false }
        scroll.addSubview(content)
        box.addSubview(column)

        var cross = UIButton.Configuration.plain()
        cross.image = UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold))
        // The system's own takes the colours of the system, which may not show over these.
        cross.baseForegroundColor = color(\.text)
        let close = UIButton(configuration: cross, primaryAction: UIAction { [weak self] _ in self?.end(nil) })
        // It has the name in the language of the phone.
        close.accessibilityLabel = UIButton(type: .close).accessibilityLabel ?? "Close"
        close.accessibilityIdentifier = "pushroute.inapp.close"
        close.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(close)

        let inside = campaign.form == .full ? view.safeAreaLayoutGuide : box.layoutMarginsGuide
        let margin: CGFloat = campaign.form == .full ? 24 : 0
        box.directionalLayoutMargins = isBanner
            ? NSDirectionalEdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16)
            : NSDirectionalEdgeInsets(top: 24, leading: 24, bottom: 24, trailing: 24)
        box.insetsLayoutMarginsFromSafeArea = false
        let asTallAsItIs = scroll.heightAnchor.constraint(equalTo: content.heightAnchor)
        asTallAsItIs.priority = campaign.form == .full ? .defaultLow : .defaultHigh
        // The button to close has the corner for itself: beside a banner, above anything else.
        let room: CGFloat = isBanner ? 36 : 0
        let above: CGFloat = isBanner ? 0 : 24
        NSLayoutConstraint.activate([
            column.topAnchor.constraint(equalTo: inside.topAnchor, constant: margin + above),
            column.bottomAnchor.constraint(equalTo: inside.bottomAnchor, constant: -margin),
            column.leadingAnchor.constraint(equalTo: inside.leadingAnchor, constant: margin),
            column.trailingAnchor.constraint(equalTo: inside.trailingAnchor, constant: -margin),
            content.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            content.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            content.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -room),
            asTallAsItIs,
            close.widthAnchor.constraint(equalToConstant: 44), close.heightAnchor.constraint(equalToConstant: 44),
            close.topAnchor.constraint(equalTo: campaign.form == .full ? view.safeAreaLayoutGuide.topAnchor : box.topAnchor, constant: 4),
            close.trailingAnchor.constraint(equalTo: campaign.form == .full ? view.safeAreaLayoutGuide.trailingAnchor : box.trailingAnchor, constant: -4),
        ])
        place()
    }

    /// Where the box goes in the screen.
    private func place() {
        let safe = view.safeAreaLayoutGuide
        guard campaign.form != .full else {
            NSLayoutConstraint.activate([
                box.topAnchor.constraint(equalTo: view.topAnchor), box.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                box.leadingAnchor.constraint(equalTo: view.leadingAnchor), box.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            ])
            return
        }
        box.layer.cornerRadius = 20
        box.layer.cornerCurve = .continuous
        let gap: CGFloat = isBanner ? 12 : 24
        let wide = box.widthAnchor.constraint(equalTo: safe.widthAnchor, constant: -2 * gap)
        wide.priority = .defaultHigh
        var where_ = [
            wide, box.widthAnchor.constraint(lessThanOrEqualToConstant: isBanner ? 520 : 400),
            box.widthAnchor.constraint(lessThanOrEqualTo: safe.widthAnchor, constant: -2 * gap),
            box.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
        ]
        if isBanner {
            box.layer.shadowColor = UIColor.black.cgColor
            (box.layer.shadowOpacity, box.layer.shadowRadius, box.layer.shadowOffset) = (0.25, 16, CGSize(width: 0, height: 4))
            box.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(dragged)))
            where_ += [
                // The app stays in sight.
                box.heightAnchor.constraint(lessThanOrEqualTo: safe.heightAnchor, multiplier: 0.6),
                campaign.position == .top
                    ? box.topAnchor.constraint(equalTo: safe.topAnchor, constant: 8)
                    : box.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -8),
            ]
        } else {
            // Not a gesture: a control that VoiceOver leaves out, since the button to close says it.
            let shade = UIControl(frame: view.bounds, primaryAction: UIAction { [weak self] _ in self?.end(nil) })
            shade.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            shade.backgroundColor = UIColor.black.withAlphaComponent(0.5)
            view.insertSubview(shade, belowSubview: box)
            where_ += [
                box.centerYAnchor.constraint(equalTo: safe.centerYAnchor),
                box.heightAnchor.constraint(lessThanOrEqualTo: safe.heightAnchor, constant: -2 * gap),
            ]
        }
        NSLayoutConstraint.activate(where_)
    }

    private func write(_ text: String, in label: UILabel, style: UIFont.TextStyle, isBold: Bool) {
        let plain = UIFontDescriptor.preferredFontDescriptor(withTextStyle: style, compatibleWith: UITraitCollection(preferredContentSizeCategory: .large))
        let font = isBold ? UIFont(descriptor: plain.withSymbolicTraits(.traitBold) ?? plain, size: 0) : UIFont(descriptor: plain, size: 0)
        label.text = text
        label.font = UIFontMetrics(forTextStyle: style).scaledFont(for: font)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = color(\.text)
        label.numberOfLines = 0
        label.textAlignment = isBanner ? .natural : .center
        label.setContentCompressionResistancePriority(.required, for: .vertical)
    }

    private func picture() -> UIView? {
        guard let image else { return nil }
        let view = UIImageView(image: UIImage(cgImage: image.image))
        view.layer.cornerRadius = 10
        view.clipsToBounds = true
        view.accessibilityIgnoresInvertColors = true
        view.isAccessibilityElement = campaign.imageAlt?.isEmpty == false
        view.accessibilityLabel = campaign.imageAlt
        view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        if isBanner {
            view.contentMode = .scaleAspectFill
            NSLayoutConstraint.activate([view.widthAnchor.constraint(equalToConstant: 56), view.heightAnchor.constraint(equalToConstant: 56)])
        } else {
            view.contentMode = .scaleAspectFit
            let shape = view.heightAnchor.constraint(equalTo: view.widthAnchor, multiplier: CGFloat(image.image.height) / CGFloat(max(image.image.width, 1)))
            shape.priority = .defaultHigh
            // A tall one leaves room for the text.
            let tallest = view.heightAnchor.constraint(lessThanOrEqualToConstant: 280)
            self.tallest = tallest
            NSLayoutConstraint.activate([shape, tallest])
        }
        return view
    }

    /// The first one is what is hoped for; the other is quieter.
    private func buttons() -> UIView? {
        guard !campaign.buttons.isEmpty else { return nil }
        let all = campaign.buttons.enumerated().map { place, button -> UIButton in
            var look = place == 0 ? UIButton.Configuration.filled() : .bordered()
            look.baseBackgroundColor = place == 0 ? color(\.button) : .clear
            look.baseForegroundColor = place == 0 ? color(\.buttonText) : color(\.text)
            if place > 0 {
                look.background.strokeColor = color(\.text).withAlphaComponent(0.35)
                look.background.strokeWidth = 1
            }
            look.cornerStyle = .large
            look.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 14)
            look.titleAlignment = .center
            look.title = button.text
            look.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
                var bold = attributes
                bold.font = UIFont.preferredFont(forTextStyle: .headline)
                return bold
            }
            let view = UIButton(configuration: look, primaryAction: UIAction { [weak self] _ in self?.end(button) })
            view.accessibilityIdentifier = "pushroute.inapp.button.\(button.id)"
            view.titleLabel?.numberOfLines = 0
            view.setContentCompressionResistancePriority(.required, for: .vertical)
            // In a full screen what grows is the room of the text.
            view.setContentHuggingPriority(.required, for: .vertical)
            view.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            return view
        }
        let row = UIStackView(arrangedSubviews: all)
        row.spacing = 10
        row.distribution = .fillEqually
        self.row = row
        turnButtons()
        return row
    }

    /// Beside each other in a banner and on a phone on its side, but not when the texts are large.
    private func turnButtons() {
        let isLow = isBanner || view.bounds.width > view.bounds.height
        let axis: NSLayoutConstraint.Axis = isLow && !traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? .horizontal : .vertical
        if row?.axis != axis { row?.axis = axis }
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        turnButtons()
        let size = view.bounds.size
        // And so does any on a phone on its side.
        let most = min(280, size.height * (size.width > size.height ? 0.25 : 0.35)).rounded()
        if tallest?.constant != most { tallest?.constant = most }
    }

    // MARK: Coming and going

    private var away: CGAffineTransform {
        guard !UIAccessibility.isReduceMotionEnabled else { return .identity }
        switch campaign.form {
        case .banner: return CGAffineTransform(translationX: 0, y: campaign.position == .top ? -160 : 160)
        case .card: return CGAffineTransform(scaleX: 0.92, y: 0.92)
        case .full: return CGAffineTransform(translationX: 0, y: 60)
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        view.alpha = 0
        box.transform = away
        UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
            self.view.alpha = 1
            self.box.transform = .identity
        } completion: { _ in
            // So that it is seen that there is more.
            if self.scroll.contentSize.height > self.scroll.bounds.height + 1 { self.scroll.flashScrollIndicators() }
            // A banner does not take who listens away from what they were doing.
            if self.isBanner {
                UIAccessibility.post(notification: .announcement, argument: "\(self.campaign.title). \(self.campaign.body)")
            } else {
                UIAccessibility.post(notification: .screenChanged, argument: self.titleLabel)
            }
        }
    }

    /// Once: a second press on the way out does nothing.
    func end(_ button: PushInAppButton?) {
        guard let ended else { return }
        self.ended = nil
        view.isUserInteractionEnabled = false
        UIView.animate(withDuration: 0.2) {
            self.view.alpha = 0
            self.box.transform = self.away
        } completion: { _ in ended(button) }
    }

    /// The gesture of VoiceOver to leave.
    override func accessibilityPerformEscape() -> Bool {
        end(nil)
        return true
    }

    @objc private func dragged(_ gesture: UIPanGestureRecognizer) {
        let toEdge = (campaign.position == .top ? -1 : 1) * gesture.translation(in: view).y
        switch gesture.state {
        case .changed: box.transform = CGAffineTransform(translationX: 0, y: (campaign.position == .top ? -1 : 1) * max(toEdge, 0))
        case .ended where toEdge > 40: end(nil)
        case .ended, .cancelled: UIView.animate(withDuration: 0.2) { self.box.transform = .identity }
        default: break
        }
    }
}
#else
extension PushCore {
    /// Messages inside the app are drawn on iOS.
    @MainActor func startInApp() {}
}
#endif
