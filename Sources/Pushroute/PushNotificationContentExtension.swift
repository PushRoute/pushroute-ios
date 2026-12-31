#if canImport(UIKit) && canImport(UserNotificationsUI) && !os(tvOS) && !os(watchOS)
import UIKit
import UserNotifications
import UserNotificationsUI

/// The base class of the app's notification content extension, which draws the `carousel` of a message. A person
/// swipes through the pictures without opening the app, and a tap opens the link of the one they see.
///
///     final class NotificationViewController: PushNotificationContentExtension {}
///
/// Its `Info.plist` names the category `push.carousel` and says that the person may touch it: see the README. It needs
/// the same keychain group as the app, to tell it which picture was tapped.
open class PushNotificationContentExtension: UIViewController, UNNotificationContentExtension, UIScrollViewDelegate {
    /// The same as in `PushNotificationServiceExtension`.
    open var keychainAccessGroup: String? { nil }

    /// The same as in `PushNotificationServiceExtension`.
    open var replySendTitle: String { SendTitle.current }

    private let scroll = UIScrollView()
    private let dots = UIPageControl()
    private var pages: [CarouselPage] = []
    private var message: PushMessage?
    private var loading: Task<Void, Never>?
    /// The width that the pages were put for.
    private var laidOut: CGFloat = 0

    private var isRightToLeft: Bool { view.effectiveUserInterfaceLayoutDirection == .rightToLeft }

    override open func viewDidLoad() {
        super.viewDidLoad()
        scroll.isPagingEnabled = true
        scroll.showsHorizontalScrollIndicator = false
        scroll.delegate = self
        dots.currentPageIndicatorTintColor = .label
        dots.pageIndicatorTintColor = .tertiaryLabel
        dots.addTarget(self, action: #selector(turned), for: .valueChanged)
        view.addSubview(scroll)
        view.addSubview(dots)
        scroll.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
    }

    /// Called again when another message comes while this one is open: the newest takes its place.
    open func didReceive(_ notification: UNNotification) {
        guard let received = PushMessage(userInfo: notification.request.content.userInfo, identifier: notification.request.identifier) else { return }
        loadViewIfNeeded()
        message = received
        // The category is one for every carousel, so the buttons are put here.
        extensionContext?.notificationActions = received.buttons.map { $0.action(sendTitle: replySendTitle) }
        pages.forEach { $0.removeFromSuperview() }
        pages = received.carousel.map(CarouselPage.init)
        pages.enumerated().forEach { index, page in
            page.onActivate = { [weak self] in self?.open(index) }
            scroll.addSubview(page)
        }
        dots.numberOfPages = pages.count
        dots.currentPage = 0
        laidOut = 0
        view.setNeedsLayout()

        loading?.cancel()
        let addresses = received.carousel.map(\.image)
        loading = Task { [weak self] in
            // One at a time: an extension that takes too much memory is ended.
            for (index, address) in addresses.enumerated() {
                let picture = await CarouselPictures.fetch(address)
                guard !Task.isCancelled, let self else { return }
                if let picture { self.pages[index].picture.image = UIImage(cgImage: picture.image) }
            }
        }
    }

    override open func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let width = view.bounds.width
        guard width > 0, !pages.isEmpty else { return }
        let caption = pages.map { $0.captionHeight(width: width) }.max() ?? 0
        let (picture, below) = ((width * 0.6).rounded(), dots.intrinsicContentSize.height)
        scroll.frame = CGRect(x: 0, y: 0, width: width, height: picture + caption)
        dots.frame = CGRect(x: 0, y: picture + caption, width: width, height: below)
        for (index, page) in pages.enumerated() {
            page.pictureHeight = picture
            page.frame = CGRect(x: CGFloat(place(index)) * width, y: 0, width: width, height: picture + caption)
        }
        scroll.contentSize = CGSize(width: width * CGFloat(pages.count), height: picture + caption)
        preferredContentSize = CGSize(width: width, height: picture + caption + below)
        guard laidOut != width else { return }
        laidOut = width
        scroll.contentOffset.x = CGFloat(place(dots.currentPage)) * width
    }

    /// The first one is on the right in a language that is read from there.
    private func place(_ index: Int) -> Int { isRightToLeft ? pages.count - 1 - index : index }

    open func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard laidOut > 0, !pages.isEmpty, scrollView.isDragging || scrollView.isDecelerating else { return }
        let shown = Int((scrollView.contentOffset.x / laidOut).rounded())
        dots.currentPage = place(min(max(shown, 0), pages.count - 1))
    }

    @objc private func turned() {
        scroll.setContentOffset(CGPoint(x: CGFloat(place(dots.currentPage)) * laidOut, y: 0), animated: !UIAccessibility.isReduceMotionEnabled)
    }

    @objc private func tapped() { open(dots.currentPage) }

    /// The app gets the tap as one on the notification, and finds which picture it was in the keychain.
    private func open(_ index: Int) {
        guard let message else { return }
        KeychainChoiceStore(accessGroup: keychainAccessGroup)
            .save(PictureChoice(message: message.id, index: index, at: Date().timeIntervalSince1970))
        extensionContext?.performNotificationDefaultAction()
    }
}

private enum CarouselPictures {
    /// Off the main thread, and no larger than what is shown.
    static func fetch(_ address: URL) async -> InAppPicture? {
        guard let file = await MediaDownloader().fetch(address, .image) else { return nil }
        defer { try? FileManager.default.removeItem(at: file.url) }
        return InAppPicture(file.url, side: 900)
    }
}

/// One picture with its title. For the screen reader it is one button.
private final class CarouselPage: UIView {
    let picture = UIImageView()
    var pictureHeight: CGFloat = 0
    var onActivate: () -> Void = {}
    private let title = UILabel()
    private static let margin = CGSize(width: 16, height: 8)

    init(_ one: PushPicture) {
        super.init(frame: .zero)
        picture.contentMode = .scaleAspectFill
        picture.clipsToBounds = true
        picture.backgroundColor = .secondarySystemFill
        title.text = one.title
        title.font = .preferredFont(forTextStyle: .subheadline)
        title.adjustsFontForContentSizeCategory = true
        title.numberOfLines = 2
        addSubview(picture)
        addSubview(title)
        isAccessibilityElement = true
        accessibilityTraits = [.image, .button]
        accessibilityLabel = one.title
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func captionHeight(width: CGFloat) -> CGFloat {
        guard title.text != nil else { return 0 }
        let room = CGSize(width: width - 2 * Self.margin.width, height: .greatestFiniteMagnitude)
        return title.sizeThatFits(room).height.rounded(.up) + 2 * Self.margin.height
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        picture.frame = CGRect(x: 0, y: 0, width: bounds.width, height: pictureHeight)
        title.frame = CGRect(x: 0, y: pictureHeight, width: bounds.width, height: bounds.height - pictureHeight)
            .insetBy(dx: Self.margin.width, dy: title.text == nil ? 0 : Self.margin.height)
    }

    override func accessibilityActivate() -> Bool {
        onActivate()
        return true
    }
}
#endif
