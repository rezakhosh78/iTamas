import AudioToolbox
import SwiftUI
import UIKit

@MainActor
final class SMSChatSoundCoordinator {
    static let shared = SMSChatSoundCoordinator()
    private var lastOutgoingSoundAt: Date = .distantPast

    func playOutgoingSendSound() {
        lastOutgoingSoundAt = Date()
        AudioServicesPlaySystemSound(1004)
    }

    func shouldPlayOutgoingTimelineSound() -> Bool {
        Date().timeIntervalSince(lastOutgoingSoundAt) > 1.8
    }

    func playIncomingReceiveSound() {
        AudioServicesPlaySystemSound(1003)
    }
}

struct SMSConversationTimelineView: UIViewControllerRepresentable {
    let messages: [SMSMessage]
    let simNames: [String: String]
    var defaultSIMName: String? = nil
    let selection: SMSMessageSelection
    let locale: Locale
    var topExtraInset: CGFloat = 0
    var bottomExtraInset: CGFloat = 0
    let onBeginSelection: (String) -> Void
    let onToggleSelection: (String) -> Void
    let onBeginTextSelection: () -> Void
    var onSendTapback: ((SMSTapbackValue, String) -> Void)? = nil

    func makeUIViewController(context: Context) -> SMSConversationTimelineController {
        SMSConversationTimelineController(presentation: self)
    }

    func updateUIViewController(_ controller: SMSConversationTimelineController, context: Context) {
        controller.update(self)
    }
}

final class SMSConversationTimelineController: UIViewController, UICollectionViewDataSource,
    UICollectionViewDelegateFlowLayout, UIGestureRecognizerDelegate {
    private var presentation: SMSConversationTimelineView
    private var items: [SMSTimelineItem] = []
    private var receivedTapbacks: [String: SMSResolvedTapback] = [:]
    private var headers: [String: SMSTimelineHeader] = [:]
    private var heights: [String: (width: CGFloat, selecting: Bool, hasTapback: Bool, showsStatus: Bool, height: CGFloat)] = [:]
    private var collection: UICollectionView!
    private var flowLayout: UICollectionViewFlowLayout!
    private weak var tapbackOverlay: SMSMessageLongPressOverlay?
    private let scrollToBottomButton = SMSScrollToBottomButton()
    private var scrollToBottomBottomConstraint: NSLayoutConstraint?
    private var scrollToBottomVisible = false
    private let scrollEdgeHaptic = UIImpactFeedbackGenerator(style: .soft)
    private let timeRevealHaptic = UISelectionFeedbackGenerator()
    private let messageFeedbackHaptic = UIImpactFeedbackGenerator(style: .light)
    private var triggeredScrollEdgeHaptic = false
    private var triggeredTimeRevealHaptic = false
    private var observers: [NSObjectProtocol] = []
    private let emptyLabel: UILabel = {
        let label = UILabel()
        label.font = .preferredFont(forTextStyle: .body)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .secondaryLabel
        label.textAlignment = .center
        label.numberOfLines = 0
        label.isAccessibilityElement = true
        return label
    }()
    private var selectedTextID: String?
    private enum MenuAction { case text(String), more(String) }
    private var pendingMenuAction: MenuAction?
    private var outsideTap: UITapGestureRecognizer?
    private var initializedPosition = false
    private var previousCollectionSize: CGSize = .zero
    private var applyingGeometryChange = false
    private var sizeAnchor: Anchor?
    private var restoringPosition = false
    private struct Anchor {
        let id: String?
        let distance: CGFloat
        let bottom: Bool
        let nearBottom: Bool
    }

    init(presentation: SMSConversationTimelineView) {
        self.presentation = presentation
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError(L10n.t("init(coder:) has not been implemented")) }

    private static let chatCanvasColor = UIColor { trait in
        trait.userInterfaceStyle == .dark ? .black : .white
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Self.chatCanvasColor
        let layout = UICollectionViewFlowLayout()
        layout.minimumLineSpacing = 0
        layout.minimumInteritemSpacing = 0
        flowLayout = layout
        collection = UICollectionView(frame: .zero, collectionViewLayout: layout)
        collection.backgroundColor = Self.chatCanvasColor
        collection.semanticContentAttribute = .forceLeftToRight
        collection.alwaysBounceVertical = true
        collection.decelerationRate = .normal
        collection.contentInsetAdjustmentBehavior = .always
        collection.contentInset = UIEdgeInsets(
            top: presentation.topExtraInset,
            left: 0,
            bottom: presentation.bottomExtraInset,
            right: 0
        )
        collection.verticalScrollIndicatorInsets = collection.contentInset
        collection.keyboardDismissMode = .interactive
        collection.allowsSelection = false
        let reveal = UIPanGestureRecognizer(target: self, action: #selector(revealTimes(_:)))
        reveal.delegate = self
        collection.addGestureRecognizer(reveal)
        collection.panGestureRecognizer.require(toFail: reveal)
        collection.dataSource = self
        collection.delegate = self
        collection.register(SMSConversationCell.self, forCellWithReuseIdentifier: "message")
        collection.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(collection)
        // Pin edge-to-edge so scrolled bubbles pass behind the Liquid Glass header & composer bar
        // while adjustedContentInset keeps resting messages cleanly inside the safe area.
        NSLayoutConstraint.activate([
            collection.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collection.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collection.topAnchor.constraint(equalTo: view.topAnchor),
            collection.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        scrollToBottomButton.translatesAutoresizingMaskIntoConstraints = false
        scrollToBottomButton.alpha = 0
        scrollToBottomButton.isHidden = true
        scrollToBottomButton.onTap = { [weak self] in
            self?.handleScrollToBottomTap()
        }
        view.addSubview(scrollToBottomButton)
        let bottomConstraint = scrollToBottomButton.bottomAnchor.constraint(
            equalTo: view.safeAreaLayoutGuide.bottomAnchor,
            constant: -(presentation.bottomExtraInset + 10)
        )
        scrollToBottomBottomConstraint = bottomConstraint
        NSLayoutConstraint.activate([
            scrollToBottomButton.widthAnchor.constraint(equalToConstant: 40),
            scrollToBottomButton.heightAnchor.constraint(equalToConstant: 40),
            scrollToBottomButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            bottomConstraint
        ])
        let tap = UITapGestureRecognizer(target: self, action: #selector(tappedElsewhere(_:)))
        tap.cancelsTouchesInView = false
        tap.delegate = self
        outsideTap = tap
        let center = NotificationCenter.default
        for name in [UIApplication.willEnterForegroundNotification, UIApplication.significantTimeChangeNotification,
                     NSNotification.Name.NSCalendarDayChanged, NSNotification.Name.NSSystemTimeZoneDidChange] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.refreshDates()
            })
        }
        observers.append(center.addObserver(forName: UIContentSizeCategory.didChangeNotification,
                                            object: nil, queue: .main) { [weak self] _ in
            self?.refreshMetrics()
        })
        for name in [UITextField.textDidBeginEditingNotification, UITextView.textDidBeginEditingNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                guard let self, self.selectedTextID != nil,
                      let editor = note.object as? UIView,
                      let window = self.viewIfLoaded?.window, editor.window === window,
                      editor is UITextField || (editor as? UITextView)?.isEditable == true else { return }
                self.endTextSelection()
            })
        }
        rebuildItems()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if let outsideTap { view.window?.addGestureRecognizer(outsideTap) }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        dismissTapbackPicker(animated: false)
        endTextSelection()
        if let outsideTap { outsideTap.view?.removeGestureRecognizer(outsideTap) }
    }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    func update(_ value: SMSConversationTimelineView) {
        let old = presentation
        presentation = value
        guard isViewLoaded else { return }
        let contentChanged = old.messages != value.messages
        let localeChanged = old.locale != value.locale
        let simNamesChanged = old.simNames != value.simNames || old.defaultSIMName != value.defaultSIMName
        let selectionChanged = old.selection != value.selection
        let insetsChanged = old.topExtraInset != value.topExtraInset || old.bottomExtraInset != value.bottomExtraInset
        if insetsChanged {
            let distanceBefore = collection.contentSize.height - collection.contentOffset.y
                - collection.bounds.height + collection.adjustedContentInset.bottom
            let wasNearBottom = initializedPosition && !restoringPosition && distanceBefore < 80
            let newInsets = UIEdgeInsets(top: value.topExtraInset, left: 0, bottom: value.bottomExtraInset, right: 0)
            collection.contentInset = newInsets
            collection.verticalScrollIndicatorInsets = newInsets
            scrollToBottomBottomConstraint?.constant = -(value.bottomExtraInset + 10)
            if wasNearBottom && !contentChanged && !value.selection.isSelecting && selectedTextID == nil {
                if !UIAccessibility.isReduceMotionEnabled {
                    UIView.animate(withDuration: 0.18, delay: 0, options: [.beginFromCurrentState, .curveEaseOut]) {
                        self.view.layoutIfNeeded()
                        self.scrollToBottom()
                    }
                } else {
                    view.layoutIfNeeded()
                    scrollToBottom()
                }
            } else {
                UIView.animate(withDuration: 0.18, delay: 0, options: [.beginFromCurrentState, .curveEaseOut]) {
                    self.view.layoutIfNeeded()
                }
                updateScrollToBottomButton(animated: true)
            }
        }
        guard contentChanged || localeChanged || simNamesChanged || selectionChanged else { return }
        let anchor = captureAnchor()
        let previousLastID = items.last?.id
        if contentChanged || localeChanged || simNamesChanged || value.selection.isSelecting {
            endTextSelection()
        }
        if contentChanged || localeChanged || simNamesChanged {
            heights.removeAll(keepingCapacity: true)
            flowLayout.invalidateLayout()
            rebuildItems()
            collection.reloadData()
        } else {
            // Selection changes do not recreate attributed strings or date formatters.
            for case let cell as SMSConversationCell in collection.visibleCells {
                guard let id = cell.messageID else { continue }
                cell.updateSelection(isSelecting: value.selection.isSelecting,
                                     selected: value.selection.selectedIDs.contains(id))
            }
            if old.selection.isSelecting != value.selection.isSelecting {
                heights.removeAll(keepingCapacity: true)
                flowLayout.invalidateLayout()
            }
        }
        collection.layoutIfNeeded()
        let previousMessageIDs = Set(old.messages.map(\.id))
        let newMessages = value.messages.filter { !previousMessageIDs.contains($0.id) }
        let appended = previousLastID != items.last?.id
        let hasImportedBatch = newMessages.contains { $0.importedFromAndroid == true }
        if initializedPosition && !newMessages.isEmpty && !hasImportedBatch,
           let newest = newMessages.max(by: { $0.timestamp < $1.timestamp }),
           UIApplication.shared.applicationState == .active {
            if newest.isOutgoing {
                if SMSTapbackResolver.parse(newest.content) == nil,
                   SMSChatSoundCoordinator.shared.shouldPlayOutgoingTimelineSound() {
                    SMSChatSoundCoordinator.shared.playOutgoingSendSound()
                }
                if SMSSendVibrationPreference.isEnabled() {
                    messageFeedbackHaptic.impactOccurred(intensity: 0.85)
                }
            } else {
                SMSChatSoundCoordinator.shared.playIncomingReceiveSound()
                messageFeedbackHaptic.impactOccurred(intensity: 0.55)
            }
        }
        if contentChanged && appended && anchor.nearBottom && !value.selection.isSelecting && selectedTextID == nil {
            scrollToBottom()
            if !UIAccessibility.isReduceMotionEnabled,
               let index = items.indices.last,
               let cell = collection.cellForItem(at: IndexPath(item: index, section: 0)) as? SMSConversationCell {
                let outgoing = items[index].message.isOutgoing
                let startShiftX: CGFloat = outgoing ? 12 : -12
                cell.transform = CGAffineTransform(translationX: startShiftX, y: 26).scaledBy(x: 0.86, y: 0.86)
                cell.alpha = 0
                UIView.animate(withDuration: 0.36, delay: 0,
                               usingSpringWithDamping: 0.76, initialSpringVelocity: 0.42,
                               options: [.beginFromCurrentState, .allowUserInteraction]) {
                    cell.transform = .identity
                    cell.alpha = 1
                }
                cell.animateStatusReveal()
            }
        } else {
            restore(anchor)
        }
        updateScrollToBottomButton(animated: true)
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        guard !applyingGeometryChange else { return }
        // Capture before constraints resize the collection, including changes
        // caused by a side bar with no change to the parent view's bounds.
        if initializedPosition, sizeAnchor == nil {
            sizeAnchor = captureAnchor()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard !applyingGeometryChange else { return }
        let size = collection.bounds.size
        guard size.width > 0, size.height > 0 else { return }
        let changed = size != previousCollectionSize
        let widthChanged = size.width != previousCollectionSize.width
        let anchor = sizeAnchor
        previousCollectionSize = size
        sizeAnchor = nil
        guard !initializedPosition || changed else { return }

        applyingGeometryChange = true
        defer { applyingGeometryChange = false }
        if widthChanged {
            heights.removeAll(keepingCapacity: true)
            flowLayout.invalidateLayout()
        }
        collection.layoutIfNeeded()
        if !initializedPosition {
            initializedPosition = true
            scrollToBottom()
        } else if let anchor {
            restore(anchor)
        }
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        view.setNeedsLayout()
    }

    private func rebuildItems() {
        let resolved = SMSTapbackResolver.resolve(presentation.messages)
        receivedTapbacks = resolved.tapbacks
        items = SMSConversationPresentation.timeline(resolved.visibleMessages)
        emptyLabel.text = L10n.t("No Messages")
        emptyLabel.accessibilityLanguage = presentation.locale.identifier
        collection.backgroundView = items.isEmpty ? emptyLabel : nil
        headers.removeAll(keepingCapacity: true)
        heights.removeAll(keepingCapacity: true)
        let now = Date()
        let fallbackSIM: String? = {
            let trimmed = presentation.defaultSIMName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return trimmed.isEmpty ? nil : trimmed
        }()
        var lastExplicitSIM: String? = nil
        var lastShownSIM: String? = nil
        for item in items {
            let explicitSIM = simName(for: item.message)
            if let explicitSIM {
                lastExplicitSIM = explicitSIM
            }
            let currentSIM = explicitSIM ?? lastExplicitSIM ?? fallbackSIM
            let simChanged = currentSIM != nil && lastShownSIM != nil && currentSIM != lastShownSIM
            let showCarrier = currentSIM != nil && (item.showsTimestamp || lastShownSIM == nil || simChanged)
            if item.showsTimestamp || showCarrier {
                let timestampText = item.showsTimestamp
                    ? SMSConversationPresentation.timestamp(item.message.timestamp,
                                                            relativeTo: now, locale: presentation.locale)
                    : nil
                let carrierText: String?
                if showCarrier, let currentSIM {
                    carrierText = currentSIM
                    lastShownSIM = currentSIM
                } else {
                    carrierText = nil
                }
                if timestampText != nil || carrierText != nil {
                    headers[item.id] = SMSTimelineHeader(timestamp: timestampText, carrier: carrierText)
                }
            }
        }
    }

    private func refreshDates() {
        guard isViewLoaded else { return }
        let anchor = captureAnchor()
        endTextSelection()
        rebuildItems()
        heights.removeAll(keepingCapacity: true)
        flowLayout.invalidateLayout()
        collection.reloadData()
        collection.layoutIfNeeded()
        restore(anchor)
    }

    private func refreshMetrics() {
        guard isViewLoaded else { return }
        let anchor = captureAnchor()
        endTextSelection()
        heights.removeAll(keepingCapacity: true)
        flowLayout.invalidateLayout()
        collection.reloadData()
        collection.layoutIfNeeded()
        restore(anchor)
    }

    private func captureAnchor() -> Anchor {
        let distanceToBottom = collection.contentSize.height - collection.contentOffset.y - collection.bounds.height
            + collection.adjustedContentInset.bottom
        let canFollow = selectedTextID == nil && !presentation.selection.isSelecting
        let bottom = distanceToBottom <= 1 && canFollow
        let nearBottom = distanceToBottom < 80 && canFollow
        let first = collection.indexPathsForVisibleItems.sorted().first
        guard let first, items.indices.contains(first.item),
              let frame = collection.layoutAttributesForItem(at: first)?.frame else {
            return Anchor(id: nil, distance: 0, bottom: bottom, nearBottom: nearBottom)
        }
        return Anchor(id: items[first.item].id, distance: frame.minY - collection.contentOffset.y,
                      bottom: bottom, nearBottom: nearBottom)
    }

    private func restore(_ anchor: Anchor) {
        guard !restoringPosition else { return }
        restoringPosition = true
        defer { restoringPosition = false }
        if anchor.bottom && !presentation.selection.isSelecting && selectedTextID == nil {
            scrollToBottom()
        } else if let id = anchor.id, let index = items.firstIndex(where: { $0.id == id }),
                  let frame = collection.layoutAttributesForItem(at: IndexPath(item: index, section: 0))?.frame {
            setOffset(frame.minY - anchor.distance)
        }
    }

    private func setOffset(_ y: CGFloat) {
        let minimum = -collection.adjustedContentInset.top
        let maximum = max(minimum, collection.contentSize.height - collection.bounds.height + collection.adjustedContentInset.bottom)
        collection.setContentOffset(CGPoint(x: 0, y: min(maximum, max(minimum, y))), animated: false)
    }

    private func scrollToBottom() {
        setOffset(collection.contentSize.height - collection.bounds.height + collection.adjustedContentInset.bottom)
        updateScrollToBottomButton(animated: false)
    }

    private func handleScrollToBottomTap() {
        messageFeedbackHaptic.impactOccurred(intensity: 0.65)
        let minimum = -collection.adjustedContentInset.top
        let maximum = max(minimum, collection.contentSize.height - collection.bounds.height + collection.adjustedContentInset.bottom)
        collection.setContentOffset(CGPoint(x: 0, y: maximum), animated: !UIAccessibility.isReduceMotionEnabled)
        updateScrollToBottomButton(animated: true)
    }

    private func updateScrollToBottomButton(animated: Bool) {
        guard isViewLoaded, collection.bounds.height > 0 else { return }
        let distanceToBottom = collection.contentSize.height - collection.contentOffset.y
            - collection.bounds.height + collection.adjustedContentInset.bottom
        let shouldShow = distanceToBottom > 180 && !presentation.selection.isSelecting
        guard shouldShow != scrollToBottomVisible else { return }
        scrollToBottomVisible = shouldShow
        if shouldShow {
            scrollToBottomButton.isHidden = false
            if animated && !UIAccessibility.isReduceMotionEnabled {
                scrollToBottomButton.transform = CGAffineTransform(scaleX: 0.72, y: 0.72).translatedBy(x: 0, y: 10)
                UIView.animate(withDuration: 0.28, delay: 0, usingSpringWithDamping: 0.78,
                               initialSpringVelocity: 0.4, options: [.beginFromCurrentState, .allowUserInteraction]) {
                    self.scrollToBottomButton.alpha = 1
                    self.scrollToBottomButton.transform = .identity
                }
            } else {
                scrollToBottomButton.alpha = 1
                scrollToBottomButton.transform = .identity
            }
        } else {
            if animated && !UIAccessibility.isReduceMotionEnabled {
                UIView.animate(withDuration: 0.18, delay: 0, options: [.beginFromCurrentState, .curveEaseIn]) {
                    self.scrollToBottomButton.alpha = 0
                    self.scrollToBottomButton.transform = CGAffineTransform(scaleX: 0.76, y: 0.76)
                } completion: { _ in
                    if !self.scrollToBottomVisible {
                        self.scrollToBottomButton.isHidden = true
                        self.scrollToBottomButton.transform = .identity
                    }
                }
            } else {
                scrollToBottomButton.alpha = 0
                scrollToBottomButton.isHidden = true
                scrollToBottomButton.transform = .identity
            }
        }
    }

    private func statusText(for index: Int) -> String? {
        guard index == items.indices.last,
              items.indices.contains(index),
              items[index].message.isOutgoing else { return nil }
        return L10n.effectiveLanguage == .fa ? "ارسال شد" : "Sent"
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { items.count }

    private func effectiveTapback(for messageID: String) -> SMSResolvedTapback? {
        if let local = SMSTapbackStore.shared.value(for: messageID) {
            return SMSResolvedTapback(value: local, fromContact: false)
        }
        return receivedTapbacks[messageID]
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "message", for: indexPath) as! SMSConversationCell
        let item = items[indexPath.item]
        let reaction = effectiveTapback(for: item.id)
        let status = statusText(for: indexPath.item)
        cell.configure(item, header: headers[item.id], statusText: status, locale: presentation.locale,
                       isSelecting: presentation.selection.isSelecting,
                       selected: presentation.selection.selectedIDs.contains(item.id),
                       tapback: reaction)
        cell.onCopy = { [weak self] in self?.copyMessage(item.id) }
        cell.onSelectText = { [weak self] in self?.beginTextSelection(item.id) }
        cell.onMore = { [weak self] in self?.beginMessageSelection(item.id) }
        cell.onToggle = { [weak self] in self?.presentation.onToggleSelection(item.id) }
        cell.onReact = { [weak self] value in self?.applyTapback(value, to: item.id) }
        cell.onRequestTapbackPicker = { [weak self, weak cell] in
            guard let self, let cell else { return }
            self.presentTapbackPicker(for: item.id, sourceCell: cell)
        }
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout,
                        sizeForItemAt indexPath: IndexPath) -> CGSize {
        let item = items[indexPath.item]
        let width = collectionView.bounds.width
        let hasTapback = effectiveTapback(for: item.id) != nil
        let showsStatus = statusText(for: indexPath.item) != nil
        if let cached = heights[item.id], cached.width == width,
           cached.selecting == presentation.selection.isSelecting,
           cached.hasTapback == hasTapback,
           cached.showsStatus == showsStatus {
            return CGSize(width: width, height: cached.height)
        }
        let height = SMSConversationCell.height(for: item, header: headers[item.id], hasStatus: showsStatus, width: width,
                                               selecting: presentation.selection.isSelecting,
                                               hasTapback: hasTapback)
        heights[item.id] = (width, presentation.selection.isSelecting, hasTapback, showsStatus, height)
        return CGSize(width: width, height: height)
    }

    private func simName(for message: SMSMessage) -> String? {
        guard let key = message.simSlot?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else { return nil }
        if let mapped = presentation.simNames[key] { return mapped }
        if let mapped = presentation.simNames.first(where: { $0.key.caseInsensitiveCompare(key) == .orderedSame })?.value {
            return mapped
        }
        return key
    }


    func collectionView(_ collectionView: UICollectionView,
                        contextMenuConfigurationForItemAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
        guard tapbackOverlay == nil, !presentation.selection.isSelecting, selectedTextID == nil,
              let cell = collectionView.cellForItem(at: indexPath) as? SMSConversationCell,
              cell.bubble.bubblePath().contains(collectionView.convert(point, to: cell.bubble)) else { return nil }
        endTextSelection()
        let id = items[indexPath.item].id
        return UIContextMenuConfiguration(identifier: id as NSString, previewProvider: nil) { [weak self] _ in
            guard let self else { return nil }
            let currentReaction = SMSTapbackStore.shared.reaction(for: id)
            let reactionMenu = SMSTapbackReaction.contextMenu(current: currentReaction) { [weak self] reaction in
                self?.applyTapback(.standard(reaction), to: id)
            }
            var menuItems: [UIMenuElement] = [reactionMenu]
            if let msg = self.items.first(where: { $0.id == id })?.message,
               let otp = SMSVerificationCodeExtractor.preferred(body: msg.content, hint: msg.code) {
                menuItems.append(UIAction(
                    title: dashboardText("Copy Code · \(otp)", "کپی کد · \(otp)"),
                    image: UIImage(systemName: "number.circle")
                ) { _ in
                    UIPasteboard.general.string = otp
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                })
            }
            menuItems += [
                UIAction(title: dashboardText("Copy", "کپی"), image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in
                    self?.copyMessage(id)
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                },
                UIAction(title: dashboardText("Select", "انتخاب متن"), image: UIImage(systemName: "selection.pin.in.out")) { [weak self] _ in
                    self?.pendingMenuAction = .text(id)
                },
                UIAction(title: dashboardText("More…", "بیشتر…"), image: UIImage(systemName: "ellipsis.circle")) { [weak self] _ in
                    self?.pendingMenuAction = .more(id)
                }
            ]
            return UIMenu(children: menuItems)
        }
    }

    func collectionView(_ collectionView: UICollectionView, previewForHighlightingContextMenuWithConfiguration configuration: UIContextMenuConfiguration) -> UITargetedPreview? {
        preview(configuration)
    }

    func collectionView(_ collectionView: UICollectionView, previewForDismissingContextMenuWithConfiguration configuration: UIContextMenuConfiguration) -> UITargetedPreview? {
        preview(configuration)
    }

    private func preview(_ configuration: UIContextMenuConfiguration) -> UITargetedPreview? {
        guard let id = configuration.identifier as? String,
              let index = items.firstIndex(where: { $0.id == id }),
              let cell = collection.cellForItem(at: IndexPath(item: index, section: 0)) as? SMSConversationCell else { return nil }
        let parameters = UIPreviewParameters()
        parameters.backgroundColor = .clear
        parameters.visiblePath = cell.bubble.bubblePath()
        return UITargetedPreview(view: cell.bubble, parameters: parameters)
    }

    func collectionView(_ collectionView: UICollectionView, willEndContextMenuInteraction configuration: UIContextMenuConfiguration,
                        animator: UIContextMenuInteractionAnimating?) {
        let finish = { [weak self] in
            guard let self else { return }
            let action = self.pendingMenuAction
            self.pendingMenuAction = nil
            switch action {
            case .text(let id): self.beginTextSelection(id)
            case .more(let id): self.beginMessageSelection(id)
            case nil: break
            }
        }
        if let animator { animator.addCompletion(finish) } else { finish() }
    }

    private func copyMessage(_ id: String) {
        guard let message = items.first(where: { $0.id == id })?.message else { return }
        UIPasteboard.general.string = message.content
    }

    private func beginMessageSelection(_ id: String) {
        guard items.contains(where: { $0.id == id }) else { return }
        endTextSelection()
        presentation.onBeginSelection(id)
    }

    private func beginTextSelection(_ id: String) {
        guard !presentation.selection.isSelecting,
              let index = items.firstIndex(where: { $0.id == id }),
              let cell = collection.cellForItem(at: IndexPath(item: index, section: 0)) as? SMSConversationCell,
              cell.messageID == id else { return }
        endTextSelection()
        presentation.onBeginTextSelection()
        selectedTextID = id
        cell.beginTextSelection()
    }

    private func endTextSelection() {
        selectedTextID = nil
        for case let cell as SMSConversationCell in collection.visibleCells { cell.endTextSelection() }
    }

    private func presentTapbackPicker(for messageID: String, sourceCell: SMSConversationCell) {
        guard tapbackOverlay == nil, !presentation.selection.isSelecting, selectedTextID == nil else { return }
        endTextSelection()
        UIImpactFeedbackGenerator(style: .medium).impactOccurred(intensity: 0.85)
        let hostView = view.window ?? view!
        let bubbleRect = sourceCell.bubble.convert(sourceCell.bubble.bounds, to: hostView)
        let bubbleSnapshot = sourceCell.bubble.snapshotView(afterScreenUpdates: false)
        let item = items.first(where: { $0.id == messageID })
        let outgoing = item?.message.isOutgoing ?? false
        let current = SMSTapbackStore.shared.value(for: messageID)
        let otpCode: String? = item.flatMap {
            let msg = $0.message
            return SMSVerificationCodeExtractor.preferred(body: msg.content, hint: msg.code)
        }

        var actions: [SMSLongPressMenuAction] = []
        if let otp = otpCode {
            actions.append(SMSLongPressMenuAction(
                title: dashboardText("Copy Code · \(otp)", "کپی کد · \(otp)"),
                symbol: "number.circle"
            ) {
                UIPasteboard.general.string = otp
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            })
        }
        actions.append(SMSLongPressMenuAction(
            title: dashboardText("Copy", "کپی"),
            symbol: "doc.on.doc"
        ) { [weak self] in
            self?.copyMessage(messageID)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        })
        actions.append(SMSLongPressMenuAction(
            title: dashboardText("Select", "انتخاب متن"),
            symbol: "selection.pin.in.out"
        ) { [weak self] in
            self?.beginTextSelection(messageID)
        })
        actions.append(SMSLongPressMenuAction(
            title: dashboardText("More…", "بیشتر…"),
            symbol: "ellipsis.circle"
        ) { [weak self] in
            self?.beginMessageSelection(messageID)
        })

        sourceCell.setHiddenForLongPressLift(true)

        let overlay = SMSMessageLongPressOverlay(
            frame: hostView.bounds,
            anchorRect: bubbleRect,
            bubbleSnapshot: bubbleSnapshot,
            outgoing: outgoing,
            currentSelection: current,
            actions: actions
        )
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        overlay.onSelectReaction = { [weak self] selectedValue in
            // Let the blur & lifted bubble settle back (~160ms), then pop the emoji badge onto the message!
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(165)) { [weak self] in
                self?.applyTapback(selectedValue, to: messageID)
            }
        }
        overlay.onDismiss = { [weak self, weak overlay, weak sourceCell] in
            sourceCell?.setHiddenForLongPressLift(false)
            if self?.tapbackOverlay === overlay { self?.tapbackOverlay = nil }
        }
        hostView.addSubview(overlay)
        tapbackOverlay = overlay
        overlay.presentAnimated()
    }

    private func dismissTapbackPicker(animated: Bool) {
        tapbackOverlay?.dismiss(animated: animated)
        tapbackOverlay = nil
    }

    private func applyTapback(_ value: SMSTapbackValue, to messageID: String) {
        let hadTapback = effectiveTapback(for: messageID) != nil
        let addedLocal = SMSTapbackStore.shared.toggle(value, for: messageID)
        let updated = effectiveTapback(for: messageID)
        let hasTapbackNow = updated != nil
        UIImpactFeedbackGenerator(style: .light).impactOccurred(intensity: 0.75)
        guard let index = items.firstIndex(where: { $0.id == messageID }) else { return }
        if let addedLocal {
            presentation.onSendTapback?(addedLocal, items[index].message.content)
        }
        let indexPath = IndexPath(item: index, section: 0)
        if hadTapback != hasTapbackNow {
            let anchor = captureAnchor()
            heights.removeValue(forKey: messageID)
            flowLayout.invalidateLayout()
            collection.performBatchUpdates({
                collection.reloadItems(at: [indexPath])
            }, completion: { [weak self] _ in
                guard let self else { return }
                self.restore(anchor)
                if let updated,
                   let cell = self.collection.cellForItem(at: indexPath) as? SMSConversationCell {
                    cell.setTapback(updated, animated: true)
                }
            })
        } else if let cell = collection.cellForItem(at: indexPath) as? SMSConversationCell {
            cell.setTapback(updated, animated: true)
        }
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        endTextSelection()
        dismissTapbackPicker(animated: true)
        triggeredScrollEdgeHaptic = false
        scrollEdgeHaptic.prepare()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        updateScrollToBottomButton(animated: true)
        guard scrollView.isDragging, !triggeredScrollEdgeHaptic else { return }
        let minY = -scrollView.adjustedContentInset.top
        let maxY = max(minY, scrollView.contentSize.height - scrollView.bounds.height + scrollView.adjustedContentInset.bottom)
        let pullOverscroll: CGFloat = 28
        if scrollView.contentOffset.y < minY - pullOverscroll || scrollView.contentOffset.y > maxY + pullOverscroll {
            triggeredScrollEdgeHaptic = true
            scrollEdgeHaptic.impactOccurred(intensity: 0.45)
        }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        updateScrollToBottomButton(animated: true)
    }

    func collectionView(_ collectionView: UICollectionView, didEndDisplaying cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        if let cell = cell as? SMSConversationCell, cell.messageID == selectedTextID { endTextSelection() }
    }

    @objc private func tappedElsewhere(_ recognizer: UITapGestureRecognizer) {
        guard let id = selectedTextID else { return }
        let point = recognizer.location(in: collection)
        if let path = collection.indexPathForItem(at: point),
           let cell = collection.cellForItem(at: path) as? SMSConversationCell,
           cell.messageID == id, cell.bubble.frame.contains(collection.convert(point, to: cell.contentView)) { return }
        endTextSelection()
    }

    @objc private func revealTimes(_ pan: UIPanGestureRecognizer) {
        if pan.state == .began {
            triggeredTimeRevealHaptic = false
            timeRevealHaptic.prepare()
        }
        let moving = pan.state == .began || pan.state == .changed
        let isRTL = L10n.effectiveLanguage == .fa
        let deltaX = pan.translation(in: collection).x
        let directional = isRTL ? deltaX : -deltaX
        let amount = moving ? min(1, max(0, directional / 56)) : 0
        if moving && amount >= 0.72 && !triggeredTimeRevealHaptic {
            triggeredTimeRevealHaptic = true
            timeRevealHaptic.selectionChanged()
        }
        let changes = {
            for case let cell as SMSConversationCell in self.collection.visibleCells { cell.revealTime(amount) }
        }
        if moving {
            changes()
        } else {
            triggeredTimeRevealHaptic = false
            UIView.animate(withDuration: 0.32, delay: 0, usingSpringWithDamping: 0.82,
                           initialSpringVelocity: 0.2, options: [.beginFromCurrentState, .allowUserInteraction],
                           animations: changes)
        }
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
        let velocity = pan.velocity(in: collection)
        let isRTL = L10n.effectiveLanguage == .fa
        // Opposite direction of full-screen swipe-back:
        // Persian (RTL): Right->Left pops back, so Left->Right reveals message timestamps.
        // English (LTR): Left->Right pops back, so Right->Left reveals message timestamps.
        let matchesTimeRevealDirection = isRTL
            ? (velocity.x > abs(velocity.y) * 1.15)
            : (velocity.x < -abs(velocity.y) * 1.15)
        return matchesTimeRevealDirection && !presentation.selection.isSelecting && selectedTextID == nil
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer is UIPanGestureRecognizer {
            return !presentation.selection.isSelecting && selectedTextID == nil
        }
        guard !presentation.selection.isSelecting, let id = selectedTextID else { return false }
        if let index = items.firstIndex(where: { $0.id == id }),
           let cell = collection.cellForItem(at: IndexPath(item: index, section: 0)) as? SMSConversationCell,
           cell.containsTextSelectionTouch(touch) { return false }
        return true
    }
}

/// Context-bound codes used only for bubble highlighting; no backend field is required.
enum SMSCodeHighlight {
    static func containsPersianOrArabic(_ text: String) -> Bool {
        text.unicodeScalars.contains { $0.value >= 0x0600 && $0.value <= 0x06FF }
    }

    static func paragraphStyle(for text: String) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        if containsPersianOrArabic(text) {
            style.baseWritingDirection = .rightToLeft
            style.alignment = .right
        } else {
            style.baseWritingDirection = .natural
            style.alignment = .natural
        }
        return style
    }

    private static let lightCodeBackground = UIColor(red: 1, green: 0.90, blue: 0.58, alpha: 1)
    private static let darkCodeBackground = UIColor(red: 0.37, green: 0.25, blue: 0.08, alpha: 1)
    private static let incomingCodeBackground = UIColor { traits in
        traits.userInterfaceStyle == .dark ? SMSCodeHighlight.darkCodeBackground : SMSCodeHighlight.lightCodeBackground
    }

    static func renderedBody(in text: String, outgoing: Bool) -> (text: NSAttributedString, code: String)? {
        guard let match = match(in: text) else { return nil }
        let attributed = NSMutableAttributedString(string: text, attributes: [
            .font: UIFont.preferredFont(forTextStyle: .body),
            .foregroundColor: outgoing ? UIColor.white : UIColor.label,
            .paragraphStyle: paragraphStyle(for: text)
        ])
        attributed.addAttributes([.font: UIFont.preferredFont(forTextStyle: .headline),
            .backgroundColor: outgoing ? darkCodeBackground : incomingCodeBackground,
            .link: URL(string: "airsim-code://copy/" + match.code)!], range: match.range)
        return (attributed, match.code)
    }
    static func match(in text: String) -> (code: String, range: NSRange)? {
        SMSVerificationCodeExtractor.match(in: text)
    }
}

private struct SMSTimelineHeader: Equatable {
    let timestamp: String?
    let carrier: String?
}

private final class SMSConversationCell: UICollectionViewCell, UIEditMenuInteractionDelegate, UITextViewDelegate, UIContextMenuInteractionDelegate {
    private(set) var messageID: String?
    let bubble = SMSBubbleView()
    private let tapbackBadge = SMSTapbackBadgeView()
    private let body = SMSReadOnlyTextView()
    private let dateLabel = UILabel()
    private let detailLabel = UILabel()
    private let simLabel = UILabel()
    private let check = UIImageView()
    private var item: SMSTimelineItem?
    private var currentHeader: SMSTimelineHeader?
    private var currentTapback: SMSResolvedTapback?
    private var highlightedCode: String?
    private var selecting = false
    private var measuredWidth: CGFloat = 0
    private var measuredSelecting = false
    private var measuredHasTapback = false
    private var measuredHeader: SMSTimelineHeader? = nil
    private var measuredBubbleWidth: CGFloat = 0
    private var measuredDateHeight: CGFloat = 0
    private lazy var editMenu = UIEditMenuInteraction(delegate: self)
    private lazy var selectionTap = UITapGestureRecognizer(target: self, action: #selector(toggleFromTap(_:)))
    private lazy var bubbleDoubleTap: UITapGestureRecognizer = {
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        tap.numberOfTapsRequired = 2
        return tap
    }()
    private lazy var bubbleLongPress: UILongPressGestureRecognizer = {
        let lp = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
        lp.minimumPressDuration = 0.28
        lp.cancelsTouchesInView = true
        return lp
    }()
    var onCopy: (() -> Void)?
    var onSelectText: (() -> Void)?
    var onMore: (() -> Void)?
    var onToggle: (() -> Void)?
    var onReact: ((SMSTapbackValue) -> Void)?
    var onRequestTapbackPicker: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        semanticContentAttribute = .forceLeftToRight
        contentView.semanticContentAttribute = .forceLeftToRight
        clipsToBounds = false
        contentView.clipsToBounds = false
        contentView.addSubview(dateLabel)
        contentView.addSubview(bubble)
        bubble.addSubview(body)
        contentView.addSubview(tapbackBadge)
        contentView.addSubview(detailLabel)
        contentView.addSubview(simLabel)
        contentView.addSubview(check)
        tapbackBadge.isHidden = true
        tapbackBadge.onTap = { [weak self] in self?.onRequestTapbackPicker?() }
        dateLabel.font = UIFont.systemFont(ofSize: 12, weight: .medium)
        dateLabel.adjustsFontForContentSizeCategory = true
        dateLabel.textColor = .secondaryLabel
        dateLabel.textAlignment = .center
        dateLabel.numberOfLines = 0
        detailLabel.font = UIFont.preferredFont(forTextStyle: .caption2)
        detailLabel.adjustsFontForContentSizeCategory = true
        detailLabel.textColor = .secondaryLabel
        simLabel.font = UIFont.systemFont(ofSize: 11.5, weight: .semibold)
        simLabel.adjustsFontForContentSizeCategory = true
        simLabel.textColor = .secondaryLabel
        simLabel.numberOfLines = 1
        body.backgroundColor = .clear
        body.delegate = self
        body.isEditable = false
        body.isSelectable = true
        body.isScrollEnabled = false
        body.textContainerInset = .zero
        body.textContainer.lineFragmentPadding = 0
        body.dataDetectorTypes = [.link, .phoneNumber]
        body.adjustsFontForContentSizeCategory = true
        body.addInteraction(editMenu)
        bubble.addGestureRecognizer(bubbleDoubleTap)
        bubble.addGestureRecognizer(bubbleLongPress)
        check.contentMode = .scaleAspectFit
        isAccessibilityElement = false
        contentView.addGestureRecognizer(selectionTap)
        selectionTap.isEnabled = false
    }

    required init?(coder: NSCoder) { fatalError(L10n.t("init(coder:) has not been implemented")) }

    override func prepareForReuse() {
        super.prepareForReuse()
        endTextSelection()
        messageID = nil
        item = nil
        currentHeader = nil
        dateLabel.attributedText = nil
        dateLabel.text = nil
        currentTapback = nil
        bubble.alpha = 1
        bubble.transform = .identity
        tapbackBadge.isHidden = true
        tapbackBadge.alpha = 1
        tapbackBadge.transform = .identity
        highlightedCode = nil
        pendingContextAction = nil
        onCopy = nil
        onSelectText = nil
        onMore = nil
        onToggle = nil
        onReact = nil
        onRequestTapbackPicker = nil
    }

    func configure(_ item: SMSTimelineItem, header: SMSTimelineHeader?, statusText: String?, locale: Locale,
                   isSelecting: Bool, selected: Bool, tapback: SMSResolvedTapback? = nil) {
        endTextSelection()
        self.item = item
        self.currentHeader = header
        measuredWidth = 0
        messageID = item.id
        let emojiOnly = SMSEmojiClassifier.isEmojiOnly(item.message.content)
        body.attributedText = nil
        body.font = emojiOnly ? UIFont.systemFont(ofSize: 44) : UIFont.preferredFont(forTextStyle: .body)
        body.text = item.message.content
        body.textAlignment = emojiOnly ? (item.message.isOutgoing ? .right : .left) : .natural
        body.accessibilityLanguage = locale.identifier
        let outgoing = item.message.isOutgoing
        body.accessibilityHint = outgoing ? L10n.t("Sent") : nil
        body.textColor = outgoing ? .white : .label
        highlightedCode = nil
        if !emojiOnly, let highlighted = SMSCodeHighlight.renderedBody(in: item.message.content, outgoing: outgoing) {
            body.attributedText = highlighted.text
            highlightedCode = highlighted.code
        } else if !emojiOnly, SMSCodeHighlight.containsPersianOrArabic(item.message.content) {
            body.attributedText = NSAttributedString(string: item.message.content, attributes: [
                .font: UIFont.preferredFont(forTextStyle: .body),
                .foregroundColor: outgoing ? UIColor.white : UIColor.label,
                .paragraphStyle: SMSCodeHighlight.paragraphStyle(for: item.message.content)
            ])
        }
        // UITextView applies link styling to the tap-to-copy code.
        let linkColor: UIColor = outgoing ? .white : (highlightedCode == nil ? .link : .label)
        body.linkTextAttributes = [.foregroundColor: linkColor,
                                   .underlineStyle: NSUnderlineStyle.single.rawValue]
        bubble.isEmojiOnly = emojiOnly
        bubble.outgoing = outgoing
        bubble.hasTail = !emojiOnly && item.showsTail
        let attributedHeader = Self.attributedHeader(for: header)
        dateLabel.attributedText = attributedHeader
        dateLabel.isHidden = attributedHeader == nil
        simLabel.text = statusText
        simLabel.isHidden = statusText == nil
        simLabel.textAlignment = outgoing ? .right : .left
        detailLabel.text = iTamasTime24H.timeString(item.message.timestamp)
        detailLabel.textAlignment = .right
        setTapback(tapback, animated: false)
        revealTime(0)
        updateSelection(isSelecting: isSelecting, selected: selected)
    }

    func setTapback(_ reaction: SMSResolvedTapback?, animated: Bool) {
        currentTapback = reaction
        guard let reaction else {
            if animated, !tapbackBadge.isHidden, !UIAccessibility.isReduceMotionEnabled {
                UIView.animate(withDuration: 0.16, animations: {
                    self.tapbackBadge.transform = CGAffineTransform(scaleX: 0.2, y: 0.2)
                    self.tapbackBadge.alpha = 0
                }, completion: { _ in
                    if self.currentTapback == nil {
                        self.tapbackBadge.isHidden = true
                        self.tapbackBadge.transform = .identity
                        self.tapbackBadge.alpha = 1
                    }
                })
            } else {
                tapbackBadge.isHidden = true
                tapbackBadge.transform = .identity
                tapbackBadge.alpha = 1
            }
            return
        }
        tapbackBadge.configure(tapback: reaction, onOutgoingBubble: bubble.outgoing)
        tapbackBadge.isHidden = false
        tapbackBadge.alpha = 1
        setNeedsLayout()
        layoutIfNeeded()
        if animated {
            tapbackBadge.animatePopIn()
        }
    }

    func setHiddenForLongPressLift(_ hidden: Bool) {
        bubble.alpha = hidden ? 0 : 1
        tapbackBadge.alpha = hidden ? 0 : 1
    }

    @objc private func handleLongPress(_ recognizer: UILongPressGestureRecognizer) {
        guard !selecting, !body.textSelectionEnabled else { return }
        switch recognizer.state {
        case .began:
            let loc = recognizer.location(in: bubble)
            guard bubble.bubblePath().contains(loc) else { return }
            onRequestTapbackPicker?()
        default:
            break
        }
    }

    func animateStatusReveal() {
        guard !simLabel.isHidden, !UIAccessibility.isReduceMotionEnabled else { return }
        simLabel.alpha = 0
        simLabel.transform = CGAffineTransform(translationX: 0, y: -4)
        UIView.animate(withDuration: 0.28, delay: 0.14, options: [.curveEaseOut]) {
            self.simLabel.alpha = 1
            self.simLabel.transform = .identity
        }
    }

    func revealTime(_ amount: CGFloat) {
        let shift: CGFloat = bubble.outgoing ? -56 * amount : 0
        bubble.transform = CGAffineTransform(translationX: shift, y: 0)
        tapbackBadge.transform = CGAffineTransform(translationX: shift, y: 0)
        simLabel.transform = CGAffineTransform(translationX: shift, y: 0)
        detailLabel.alpha = amount
    }

    func updateSelection(isSelecting: Bool, selected: Bool) {
        selecting = isSelecting
        selectionTap.isEnabled = isSelecting
        check.isHidden = !isSelecting
        check.image = UIImage(systemName: selected ? "checkmark.circle.fill" : "circle")
        check.tintColor = selected ? .systemBlue : .systemGray3
        body.isUserInteractionEnabled = !isSelecting
        body.isAccessibilityElement = !isSelecting
        isAccessibilityElement = isSelecting
        if isSelecting {
            endTextSelection()
            accessibilityLabel = [dateLabel.attributedText?.string, body.text, detailLabel.text].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
            accessibilityTraits = selected ? [.button, .selected] : .button
            accessibilityCustomActions = [UIAccessibilityCustomAction(name: L10n.t(selected ? L10n.t("Cancel Selection") : L10n.t("Select Message"))) { [weak self] _ in self?.onToggle?(); return true }]
        } else {
            accessibilityCustomActions = nil
            body.accessibilityCustomActions = [
                UIAccessibilityCustomAction(name: L10n.t("Copy")) { [weak self] _ in self?.onCopy?(); return true },
                UIAccessibilityCustomAction(name: L10n.t("Select")) { [weak self] _ in self?.onSelectText?(); return true },
                UIAccessibilityCustomAction(name: L10n.t("More…")) { [weak self] _ in self?.onMore?(); return true }
            ]
        }
        setNeedsLayout()
    }

    func textView(_ textView: UITextView, shouldInteractWith URL: URL,
                  in characterRange: NSRange, interaction: UITextItemInteraction) -> Bool {
        guard URL.scheme == "airsim-code", let code = highlightedCode,
              URL.lastPathComponent == code else { return true }
        UIPasteboard.general.string = code
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        return false
    }

    @available(iOS 17.0, *)
    func textView(_ textView: UITextView, menuConfigurationFor textItem: UITextItem,
                  defaultMenu: UIMenu) -> UITextItem.MenuConfiguration? {
        if case .link(let url) = textItem.content, url.scheme == "airsim-code", let code = highlightedCode {
            let menu = UIMenu(children: [
                UIAction(title: dashboardText("Copy Code · \(code)", "کپی کد · \(code)"),
                         image: UIImage(systemName: "doc.on.doc")) { _ in
                    UIPasteboard.general.string = code
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                },
                UIAction(title: dashboardText("Copy Message", "کپی کل پیام"),
                         image: UIImage(systemName: "doc.on.clipboard")) { [weak self] _ in
                    self?.onCopy?()
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                }
            ])
            return UITextItem.MenuConfiguration(menu: menu)
        }
        return nil
    }

    private var pendingContextAction: (() -> Void)?

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        guard !selecting, !body.textSelectionEnabled, bubble.bubblePath().contains(location) else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            guard let self else { return nil }
            var actions: [UIMenuElement] = [
                SMSTapbackReaction.contextMenu(current: self.currentTapback?.standardReaction) { [weak self] reaction in
                    self?.onReact?(.standard(reaction))
                }
            ]
            if let code = self.highlightedCode {
                actions.append(UIAction(title: dashboardText("Copy Code · \(code)", "کپی کد · \(code)"), image: UIImage(systemName: "number.circle")) { _ in
                    UIPasteboard.general.string = code
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                })
            }
            actions += [
                UIAction(title: dashboardText("Copy", "کپی"), image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in
                    self?.onCopy?()
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                },
                UIAction(title: dashboardText("Select", "انتخاب متن"), image: UIImage(systemName: "selection.pin.in.out")) { [weak self] _ in self?.pendingContextAction = self?.onSelectText },
                UIAction(title: dashboardText("More…", "بیشتر…"), image: UIImage(systemName: "ellipsis.circle")) { [weak self] _ in self?.pendingContextAction = self?.onMore }
            ]
            return UIMenu(children: actions)
        }
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, willEndFor configuration: UIContextMenuConfiguration,
                                animator: (any UIContextMenuInteractionAnimating)?) {
        let action = pendingContextAction
        pendingContextAction = nil
        if let animator { animator.addCompletion { action?() } } else { action?() }
    }

    @objc private func toggleFromTap(_ recognizer: UITapGestureRecognizer) {
        guard selecting, recognizer.location(in: contentView).y >= bubble.frame.minY else { return }
        onToggle?()
    }

    @objc private func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
        guard !selecting, !body.textSelectionEnabled else { return }
        onRequestTapbackPicker?()
    }

    override func accessibilityActivate() -> Bool {
        guard selecting else { return super.accessibilityActivate() }
        onToggle?()
        return true
    }

    private static func bubbleWidth(for text: String, width: CGFloat, selecting: Bool, highlightedBody: NSAttributedString?) -> CGFloat {
        let emojiOnly = SMSEmojiClassifier.isEmojiOnly(text)
        let maximum = max(40, min(width * 0.78, width - (selecting ? 72 : 36)))
        let font = emojiOnly ? UIFont.systemFont(ofSize: 44) : UIFont.preferredFont(forTextStyle: .body)
        let horizontalPad: CGFloat = emojiOnly ? 12 : 34
        let size = CGSize(width: maximum - horizontalPad, height: .greatestFiniteMagnitude)
        let options: NSStringDrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
        let rect = highlightedBody?.boundingRect(with: size, options: options, context: nil)
            ?? (text as NSString).boundingRect(with: size, options: options, attributes: [.font: font], context: nil)
        return min(maximum, max(emojiOnly ? 48 : 46, ceil(rect.width) + horizontalPad))
    }

    private static func attributedHeader(for header: SMSTimelineHeader?) -> NSAttributedString? {
        guard let header else { return nil }
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineSpacing = 2.5
        let result = NSMutableAttributedString()
        if let timestamp = header.timestamp, !timestamp.isEmpty {
            result.append(NSAttributedString(string: timestamp, attributes: [
                .font: UIFont.systemFont(ofSize: 12, weight: .medium),
                .foregroundColor: UIColor.secondaryLabel,
                .paragraphStyle: paragraph
            ]))
        }
        if let carrier = header.carrier, !carrier.isEmpty {
            if result.length > 0 {
                result.append(NSAttributedString(string: "\n", attributes: [
                    .font: UIFont.systemFont(ofSize: 12, weight: .medium),
                    .paragraphStyle: paragraph
                ]))
            }
            result.append(NSAttributedString(string: carrier, attributes: [
                .font: UIFont.systemFont(ofSize: 11, weight: .semibold),
                .foregroundColor: UIColor.secondaryLabel,
                .paragraphStyle: paragraph
            ]))
        }
        return result.length > 0 ? result : nil
    }

    private static func dateHeight(for header: SMSTimelineHeader?, width: CGFloat) -> CGFloat {
        guard let attributed = attributedHeader(for: header) else { return 0 }
        let rect = attributed.boundingRect(with: CGSize(width: max(1, width - 48), height: .greatestFiniteMagnitude),
                                           options: [.usesLineFragmentOrigin, .usesFontLeading],
                                           context: nil)
        return ceil(rect.height) + 26
    }

    static func height(for item: SMSTimelineItem, header: SMSTimelineHeader?, hasStatus: Bool, width: CGFloat,
                       selecting: Bool, hasTapback: Bool = false) -> CGFloat {
        let emojiOnly = SMSEmojiClassifier.isEmojiOnly(item.message.content)
        let highlightedBody = emojiOnly ? nil : SMSCodeHighlight.renderedBody(
            in: item.message.content, outgoing: item.message.isOutgoing
        )?.text
        let bubbleWidth = Self.bubbleWidth(for: item.message.content, width: width, selecting: selecting,
                                           highlightedBody: highlightedBody)
        let font = emojiOnly ? UIFont.systemFont(ofSize: 44) : UIFont.preferredFont(forTextStyle: .body)
        let horizontalPad: CGFloat = emojiOnly ? 12 : 34
        let verticalPad: CGFloat = emojiOnly ? 6 : 18
        let size = CGSize(width: max(1, bubbleWidth - horizontalPad), height: .greatestFiniteMagnitude)
        let options: NSStringDrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
        let rect = highlightedBody?.boundingRect(with: size, options: options, context: nil)
            ?? (item.message.content as NSString).boundingRect(with: size, options: options, attributes: [.font: font], context: nil)
        let dateHeight = Self.dateHeight(for: header, width: width)
        let tapbackTopSpace: CGFloat = hasTapback ? 16 : 0
        let simHeight: CGFloat = hasStatus ? 19 : 0
        let detailHeight: CGFloat = 0
        return dateHeight + tapbackTopSpace + max(font.lineHeight, ceil(rect.height)) + verticalPad + simHeight + detailHeight + (item.showsTail ? 10 : 3)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let item else { return }
        let width = contentView.bounds.width
        let hasTapback = currentTapback != nil
        if measuredWidth != width || measuredSelecting != selecting || measuredHasTapback != hasTapback || measuredHeader != currentHeader {
            measuredWidth = width
            measuredSelecting = selecting
            measuredHasTapback = hasTapback
            measuredHeader = currentHeader
            measuredBubbleWidth = Self.bubbleWidth(for: item.message.content, width: width, selecting: selecting,
                                                   highlightedBody: highlightedCode == nil ? nil : body.attributedText)
            measuredDateHeight = Self.dateHeight(for: currentHeader, width: width)
        }
        let dateHeight = measuredDateHeight
        let tapbackTopSpace: CGFloat = hasTapback ? 16 : 0
        let bubbleY = dateHeight + tapbackTopSpace
        dateLabel.frame = CGRect(x: 24, y: 6, width: max(0, width - 48), height: max(0, dateHeight - 12))
        let bubbleWidth = measuredBubbleWidth
        let simHeight: CGFloat = simLabel.isHidden ? 0 : 19
        let bottom: CGFloat = item.showsTail ? 10 : 3
        let bubbleHeight = max(24, contentView.bounds.height - bubbleY - simHeight - bottom)
        let emojiOnly = SMSEmojiClassifier.isEmojiOnly(item.message.content)
        let sideInset: CGFloat = emojiOnly ? 14 : 11
        let left: CGFloat = selecting ? 48 : sideInset
        let x = item.message.isOutgoing ? max(left, width - sideInset - bubbleWidth) : left
        bubble.frame = CGRect(x: x, y: bubbleY, width: bubbleWidth, height: bubbleHeight)
        if emojiOnly {
            body.frame = bubble.bounds.inset(by: UIEdgeInsets(top: 3, left: 6, bottom: 3, right: 6))
        } else {
            let tailPad: CGFloat = 5
            body.frame = bubble.bounds.inset(by: UIEdgeInsets(
                top: 9,
                left: 14 + (item.message.isOutgoing ? 0 : tailPad),
                bottom: 9,
                right: 14 + (item.message.isOutgoing ? tailPad : 0)
            ))
        }
        if hasTapback {
            let badgeSize: CGFloat = 34
            let badgeX: CGFloat = item.message.isOutgoing
                ? max(selecting ? 44 : 4, bubble.frame.minX - 13)
                : min(width - badgeSize - 4, bubble.frame.maxX - 20)
            let badgeY = bubble.frame.minY - 14
            tapbackBadge.bounds = CGRect(x: 0, y: 0, width: badgeSize, height: badgeSize)
            tapbackBadge.center = CGPoint(x: badgeX + badgeSize / 2, y: badgeY + badgeSize / 2)
        }
        let statusWidth = max(bubble.frame.width, 140)
        let statusX = item.message.isOutgoing
            ? max(16, bubble.frame.maxX - 6 - statusWidth)
            : bubble.frame.minX + 6
        simLabel.frame = CGRect(x: statusX, y: bubble.frame.maxY + 3,
                                width: statusWidth, height: max(0, simHeight - 3))
        // Pin timestamps to the right edge for both incoming and outgoing bubbles (iOS Messages style).
        detailLabel.frame = CGRect(x: max(0, width - 58),
                                   y: bubbleY, width: 46, height: bubbleHeight)
        check.frame = CGRect(x: 12, y: bubble.frame.midY - 12, width: 24, height: 24)
    }

    func containsTextSelectionTouch(_ touch: UITouch) -> Bool {
        guard let touchedView = touch.view else { return false }
        return touchedView.isDescendant(of: body)
    }

    func beginTextSelection() {
        guard !selecting else { return }
        body.textSelectionEnabled = true
        body.becomeFirstResponder()
        body.selectAll(nil)
        let range = body.selectedTextRange
        let rect = range.map { body.firstRect(for: $0) } ?? body.bounds
        editMenu.presentEditMenu(with: UIEditMenuConfiguration(identifier: messageID as NSString?, sourcePoint: CGPoint(x: rect.midX, y: rect.minY)))
    }

    func endTextSelection() {
        editMenu.dismissMenu()
        body.selectedTextRange = nil
        body.resignFirstResponder()
        body.textSelectionEnabled = false
    }

    func editMenuInteraction(_ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration,
                             suggestedActions: [UIMenuElement]) -> UIMenu? {
        guard body.textSelectionEnabled else { return nil }
        return UIMenu(children: suggestedActions)
    }
}

private final class SMSReadOnlyTextView: UITextView {
    var textSelectionEnabled = false
    override var canBecomeFirstResponder: Bool { textSelectionEnabled }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer is UILongPressGestureRecognizer && !textSelectionEnabled { return false }
        if let tap = gestureRecognizer as? UITapGestureRecognizer,
           tap.numberOfTapsRequired > 1 && !textSelectionEnabled { return false }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        guard textSelectionEnabled else { return false }
        return super.canPerformAction(action, withSender: sender)
    }
}

/// Detects 1..3 emoji-only messages (e.g. 🙏😊, 🥰💞) so they render bubble-less at large size like iOS Messages.
private enum SMSEmojiClassifier {
    static func isEmojiOnly(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        var count = 0
        for char in trimmed {
            if char.isWhitespace { continue }
            guard isEmojiCharacter(char) else { return false }
            count += 1
            if count > 3 { return false }
        }
        return count >= 1 && count <= 3
    }

    private static func isEmojiCharacter(_ char: Character) -> Bool {
        let scalars = char.unicodeScalars
        guard !scalars.isEmpty else { return false }
        if scalars.contains(where: { $0.properties.isEmojiPresentation }) { return true }
        if scalars.count > 1, scalars.contains(where: { $0.value == 0xFE0F }),
           scalars.contains(where: { $0.properties.isEmoji }) { return true }
        return false
    }
}


private final class SMSBubbleView: UIView {
    var outgoing = false { didSet { if oldValue != outgoing { needsPath = true; setNeedsLayout() } } }
    var hasTail = false { didSet { if oldValue != hasTail { needsPath = true; setNeedsLayout() } } }
    var isEmojiOnly = false { didSet { if oldValue != isEmojiOnly { needsPath = true; setNeedsLayout() } } }
    private let gradientLayer = CAGradientLayer()
    private let maskLayer = CAShapeLayer()
    private var needsPath = true

    override init(frame: CGRect) {
        super.init(frame: frame)
        let noAnim: [String: any CAAction] = [
            "path": NSNull(), "fillColor": NSNull(), "bounds": NSNull(),
            "position": NSNull(), "colors": NSNull(), "hidden": NSNull()
        ]
        maskLayer.actions = noAnim
        gradientLayer.actions = noAnim
        gradientLayer.startPoint = CGPoint(x: 0.5, y: 0.0)
        gradientLayer.endPoint = CGPoint(x: 0.5, y: 1.0)
        gradientLayer.mask = maskLayer
        layer.insertSublayer(gradientLayer, at: 0)
    }

    required init?(coder: NSCoder) { fatalError(L10n.t("init(coder:) has not been implemented")) }

    func bubblePath() -> UIBezierPath {
        if isEmojiOnly { return UIBezierPath(rect: bounds) }
        // Keep identical body inset across grouped bubbles so edges align vertically like iOS Messages.
        let inset: CGFloat = 5
        let rect = bounds.inset(by: UIEdgeInsets(top: 0, left: outgoing ? 0 : inset, bottom: 0, right: outgoing ? inset : 0))
        let path = UIBezierPath(roundedRect: rect, cornerRadius: min(19, rect.height / 2))
        if hasTail {
            let tail = UIBezierPath()
            if outgoing {
                tail.move(to: CGPoint(x: rect.maxX - 12, y: rect.maxY - 15))
                tail.addQuadCurve(to: CGPoint(x: bounds.maxX, y: rect.maxY), controlPoint: CGPoint(x: rect.maxX - 1, y: rect.maxY - 1))
                tail.addQuadCurve(to: CGPoint(x: rect.maxX - 18, y: rect.maxY - 5), controlPoint: CGPoint(x: rect.maxX - 8, y: rect.maxY + 1))
            } else {
                tail.move(to: CGPoint(x: rect.minX + 12, y: rect.maxY - 15))
                tail.addQuadCurve(to: CGPoint(x: 0, y: rect.maxY), controlPoint: CGPoint(x: rect.minX + 1, y: rect.maxY - 1))
                tail.addQuadCurve(to: CGPoint(x: rect.minX + 18, y: rect.maxY - 5), controlPoint: CGPoint(x: rect.minX + 8, y: rect.maxY + 1))
            }
            tail.close()
            path.append(outgoing ? tail : tail.reversing())
        }
        return path
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if needsPath || gradientLayer.frame != bounds {
            gradientLayer.isHidden = isEmojiOnly
            gradientLayer.frame = bounds
            maskLayer.frame = bounds
            if !isEmojiOnly {
                maskLayer.path = bubblePath().cgPath
                let dark = traitCollection.userInterfaceStyle == .dark
                if outgoing {
                    // Exact iOS Messages SMS green sampled from Day screenshot & Night recording
                    let top = (dark ? UIColor(red: 0.212, green: 0.894, blue: 0.318, alpha: 1)   // #36E451
                                    : UIColor(red: 0.259, green: 0.839, blue: 0.408, alpha: 1)).cgColor // #42D668
                    let bottom = (dark ? UIColor(red: 0.200, green: 0.824, blue: 0.298, alpha: 1) // #33D24C
                                       : UIColor(red: 0.275, green: 0.816, blue: 0.427, alpha: 1)).cgColor // #46D06D
                    gradientLayer.colors = [top, bottom]
                } else {
                    // Exact iOS Messages incoming gray (#212024 in Dark Mode, #E9E9E9 in Light Mode)
                    let gray = (dark ? UIColor(red: 0.129, green: 0.125, blue: 0.141, alpha: 1)
                                     : UIColor(red: 0.914, green: 0.914, blue: 0.914, alpha: 1)).cgColor
                    gradientLayer.colors = [gray, gray]
                }
            }
            needsPath = false
        }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
            needsPath = true
            setNeedsLayout()
        }
    }
}


// MARK: - iOS Messages Tapback Reactions (Love, Like, Dislike, Laugh, Emphasize, Question)

enum SMSTapbackReaction: String, CaseIterable {
    case love
    case like
    case dislike
    case laugh
    case emphasize
    case question

    var symbolName: String? {
        switch self {
        case .love: return "heart.fill"
        case .like: return "hand.thumbsup.fill"
        case .dislike: return "hand.thumbsdown.fill"
        case .laugh: return nil
        case .emphasize: return "exclamationmark.2"
        case .question: return "questionmark"
        }
    }

    var emojiGlyph: String? {
        self == .laugh ? "😂" : nil
    }

    var badgeGlyphColor: UIColor {
        switch self {
        case .love:
            // Vivid pink heart on the green circular Tapback badge (matches iOS 18/26 Messages)
            return UIColor(red: 1.0, green: 0.32, blue: 0.56, alpha: 1.0)
        case .like, .dislike, .emphasize, .question, .laugh:
            return .white
        }
    }

    var pickerTintColor: UIColor {
        switch self {
        case .love: return UIColor(red: 1.0, green: 0.25, blue: 0.51, alpha: 1.0)
        case .like: return UIColor(red: 0.04, green: 0.52, blue: 1.0, alpha: 1.0)
        case .dislike: return UIColor(red: 0.96, green: 0.30, blue: 0.28, alpha: 1.0)
        case .laugh: return UIColor(red: 1.0, green: 0.62, blue: 0.04, alpha: 1.0)
        case .emphasize: return UIColor(red: 0.98, green: 0.36, blue: 0.24, alpha: 1.0)
        case .question: return UIColor(red: 0.55, green: 0.38, blue: 0.98, alpha: 1.0)
        }
    }

    var menuTitle: String {
        let fa = L10n.effectiveLanguage == .fa
        switch self {
        case .love: return fa ? "قلب" : "Love"
        case .like: return fa ? "لایک" : "Like"
        case .dislike: return fa ? "دیسلایک" : "Dislike"
        case .laugh: return fa ? "خنده" : "Laugh"
        case .emphasize: return fa ? "تأکید" : "Emphasize"
        case .question: return fa ? "سؤال" : "Question"
        }
    }

    var menuImage: UIImage? {
        if let symbolName {
            let config = UIImage.SymbolConfiguration(pointSize: 16, weight: .bold)
            let base = UIImage(systemName: symbolName, withConfiguration: config)
            if self == .love {
                return base?.withTintColor(pickerTintColor, renderingMode: .alwaysOriginal)
            }
            return base
        }
        return UIImage(systemName: "face.smiling.inverse")
    }

    @MainActor
    static func contextMenu(current: SMSTapbackReaction?, onSelect: @escaping (SMSTapbackReaction) -> Void) -> UIMenu {
        let actions = allCases.map { reaction in
            UIAction(
                title: reaction.menuTitle,
                image: reaction.menuImage,
                state: current == reaction ? .on : .off
            ) { _ in
                onSelect(reaction)
            }
        }
        if #available(iOS 16.0, *) {
            return UIMenu(title: "", options: .displayInline, preferredElementSize: .small, children: actions)
        } else {
            return UIMenu(title: "", options: .displayInline, children: actions)
        }
    }
}

@MainActor
final class SMSTapbackStore {
    static let shared = SMSTapbackStore()
    private let key = "itamas.sms.tapbacks.v1"
    private var reactions: [String: String]

    private init() {
        reactions = (UserDefaults.standard.dictionary(forKey: key) as? [String: String]) ?? [:]
    }

    func value(for messageID: String) -> SMSTapbackValue? {
        guard let raw = reactions[messageID] else { return nil }
        if raw.hasPrefix("emoji:") {
            let emoji = String(raw.dropFirst(6))
            return emoji.isEmpty ? nil : .customEmoji(emoji)
        }
        return SMSTapbackReaction(rawValue: raw).map { .standard($0) }
    }

    func reaction(for messageID: String) -> SMSTapbackReaction? {
        guard case let .standard(r) = value(for: messageID) else { return nil }
        return r
    }

    private func encode(_ val: SMSTapbackValue) -> String {
        switch val {
        case let .standard(r): return r.rawValue
        case let .customEmoji(e): return "emoji:\(e)"
        }
    }

    @discardableResult
    func toggle(_ val: SMSTapbackValue, for messageID: String) -> SMSTapbackValue? {
        let encoded = encode(val)
        let updated: SMSTapbackValue?
        if reactions[messageID] == encoded {
            reactions.removeValue(forKey: messageID)
            updated = nil
        } else {
            reactions[messageID] = encoded
            updated = val
            if reactions.count > 2000 {
                let overflow = reactions.count - 1800
                for staleKey in reactions.keys.prefix(overflow) {
                    reactions.removeValue(forKey: staleKey)
                }
            }
        }
        UserDefaults.standard.set(reactions, forKey: key)
        return updated
    }

    @discardableResult
    func toggle(_ reaction: SMSTapbackReaction, for messageID: String) -> SMSTapbackReaction? {
        guard case let .standard(r) = toggle(.standard(reaction), for: messageID) else { return nil }
        return r
    }
}

enum SMSTapbackValue: Equatable {
    case standard(SMSTapbackReaction)
    case customEmoji(String)

    static func fromEmoji(_ emoji: String) -> SMSTapbackValue {
        let cleaned = emoji.trimmingCharacters(in: .whitespacesAndNewlines)
        switch cleaned {
        case "❤️", "❤", "♥️", "♥", "🩷", "💗", "💖":
            return .standard(.love)
        case "👍", "👍🏻", "👍🏼", "👍🏽", "👍🏾", "👍🏿":
            return .standard(.like)
        case "👎", "👎🏻", "👎🏼", "👎🏽", "👎🏾", "👎🏿":
            return .standard(.dislike)
        case "😂", "🤣", "😆":
            return .standard(.laugh)
        case "‼️", "‼", "❗", "❗️":
            return .standard(.emphasize)
        case "❓", "❔":
            return .standard(.question)
        default:
            return .customEmoji(cleaned)
        }
    }
}

struct SMSResolvedTapback: Equatable {
    let value: SMSTapbackValue
    let fromContact: Bool

    var standardReaction: SMSTapbackReaction? {
        if case let .standard(r) = value { return r }
        return nil
    }
}

/// Parses incoming/outgoing SMS reaction texts from iOS Messages and Android Google Messages
/// (English & Persian) and attaches them onto the referenced target message bubble.
enum SMSTapbackResolver {
    enum Action: Equatable {
        case add(SMSTapbackValue, quote: String)
        case remove(quote: String)
    }

    struct Result {
        let visibleMessages: [SMSMessage]
        let tapbacks: [String: SMSResolvedTapback]
    }

    static func composeOutgoingSMS(value: SMSTapbackValue, targetContent: String) -> String {
        let trimmed = targetContent
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\n", with: " ")
        guard !trimmed.isEmpty else { return "" }
        let quote: String
        if trimmed.count > 48 {
            quote = String(trimmed.prefix(48)).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
        } else {
            quote = trimmed
        }
        switch value {
        case let .customEmoji(emoji):
            return "Reacted \(emoji) to “\(quote)”"
        case let .standard(reaction):
            let prefix: String
            switch reaction {
            case .love: prefix = "Loved"
            case .like: prefix = "Liked"
            case .dislike: prefix = "Disliked"
            case .laugh: prefix = "Laughed at"
            case .emphasize: prefix = "Emphasized"
            case .question: prefix = "Questioned"
            }
            return "\(prefix) “\(quote)”"
        }
    }

    static func composeOutgoingSMS(reaction: SMSTapbackReaction, targetContent: String) -> String {
        composeOutgoingSMS(value: .standard(reaction), targetContent: targetContent)
    }

    static func parse(_ raw: String) -> Action? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count >= 4, text.count <= 600 else { return nil }

        // 1. iOS English removal patterns: `Removed a heart from "..."`, `Removed 😍 from "..."`
        let lower = text.lowercased()
        if lower.hasPrefix("removed "), let quote = extractTrailingQuote(from: text, marker: " from ") {
            return .remove(quote: quote)
        }
        // Persian removal patterns: `حذف واکنش ... از «...»` / `حذف 😍 از «...»`
        if (text.hasPrefix("حذف ") || text.contains("حذف شد")), let quote = extractAnyQuote(from: text) {
            if text.contains("واکنش") || text.contains("پسند") || text.contains("قلب") || text.hasPrefix("حذف ") {
                return .remove(quote: quote)
            }
        }

        // 2. iOS Standard English Tapbacks
        let iosPrefixes: [(String, SMSTapbackReaction)] = [
            ("Loved ", .love),
            ("Liked ", .like),
            ("Disliked ", .dislike),
            ("Laughed at ", .laugh),
            ("Emphasized ", .emphasize),
            ("Questioned ", .question),
        ]
        for (prefix, reaction) in iosPrefixes {
            if text.hasPrefix(prefix) {
                let rest = String(text.dropFirst(prefix.count))
                if let quote = unwrapExactQuote(rest) {
                    return .add(.standard(reaction), quote: quote)
                }
            }
        }

        // 3. iOS 18+ / Android arbitrary emoji reaction: `Reacted <emoji> to "..."` / `Reacted with <emoji> to "..."`
        for prefix in ["Reacted with ", "Reacted "] {
            if text.hasPrefix(prefix) {
                let rest = String(text.dropFirst(prefix.count))
                if let (emoji, quote) = splitEmojiAndQuote(rest, separator: " to ") {
                    return .add(.fromEmoji(emoji), quote: quote)
                }
            }
        }

        // 4. Google Messages Android universal format: `<emoji> to "..."` / `<emoji> to “...”` / `<emoji> to «...»`
        if let (emoji, quote) = splitEmojiAndQuote(text, separator: " to ") {
            return .add(.fromEmoji(emoji), quote: quote)
        }

        // 5. Persian iOS / Android Tapback & emoji reaction formats
        if let quote = extractAnyQuote(from: text) {
            if (text.hasPrefix("عاشق ") && text.hasSuffix(" شد")) || text.contains("دوست داشت") {
                return .add(.standard(.love), quote: quote)
            }
            if text.contains("نپسندید") || text.contains("دیسلایک") {
                return .add(.standard(.dislike), quote: quote)
            }
            if text.contains("پسندید") || text.contains("لایک کرد") {
                return .add(.standard(.like), quote: quote)
            }
            if text.hasPrefix("به ") && text.contains("خندید") {
                return .add(.standard(.laugh), quote: quote)
            }
            if text.contains("تأکید کرد") || text.contains("تاکید کرد") {
                return .add(.standard(.emphasize), quote: quote)
            }
            if text.contains("سؤال پرسید") || text.contains("سوال پرسید") {
                return .add(.standard(.question), quote: quote)
            }
            for sep in [" به ", " روی "] {
                if let (prefixPart, quotePart) = splitBeforeSeparator(text, separator: sep),
                   let unwrapped = unwrapExactQuote(quotePart.replacingOccurrences(of: " واکنش نشان داد", with: "")) {
                    let candidate = prefixPart
                        .replacingOccurrences(of: "واکنش ", with: "")
                        .replacingOccurrences(of: "با ", with: "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if isSingleEmojiToken(candidate) {
                        return .add(.fromEmoji(candidate), quote: unwrapped)
                    }
                }
            }
        }

        return nil
    }

    static func resolve(_ messages: [SMSMessage]) -> Result {
        let ordered = messages.sorted {
            if $0.timestamp != $1.timestamp { return $0.timestamp < $1.timestamp }
            return $0.id < $1.id
        }
        var visible: [SMSMessage] = []
        visible.reserveCapacity(ordered.count)
        var tapbacks: [String: SMSResolvedTapback] = [:]

        for message in ordered {
            if let action = parse(message.content),
               let target = findTarget(for: action, in: visible) {
                switch action {
                case let .add(value, _):
                    tapbacks[target.id] = SMSResolvedTapback(value: value, fromContact: !message.isOutgoing)
                case .remove:
                    tapbacks.removeValue(forKey: target.id)
                }
                continue
            }
            visible.append(message)
        }
        return Result(visibleMessages: visible, tapbacks: tapbacks)
    }

    private static func findTarget(for action: Action, in candidates: [SMSMessage]) -> SMSMessage? {
        let rawQuote: String
        switch action {
        case let .add(_, quote): rawQuote = quote
        case let .remove(quote): rawQuote = quote
        }
        let needle = normalize(rawQuote)
        guard !needle.isEmpty else { return nil }

        let isTruncated = needle.hasSuffix("…") || needle.hasSuffix("...")
        let trimmedPrefix: String
        if needle.hasSuffix("…") {
            trimmedPrefix = String(needle.dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        } else if needle.hasSuffix("...") {
            trimmedPrefix = String(needle.dropLast(3)).trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            trimmedPrefix = needle
        }

        for candidate in candidates.reversed() {
            if normalize(candidate.content) == needle {
                return candidate
            }
        }
        if isTruncated, trimmedPrefix.count >= 3 {
            for candidate in candidates.reversed() {
                if normalize(candidate.content).hasPrefix(trimmedPrefix) {
                    return candidate
                }
            }
        }
        return nil
    }

    private static func normalize(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\u{200C}", with: " ")
    }

    private static func unwrapExactQuote(_ raw: String) -> String? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let pairs: [(Character, Character)] = [
            ("\"", "\""),
            ("“", "”"),
            ("”", "”"),
            ("«", "»"),
            ("'", "'"),
            ("‘", "’"),
        ]
        for (open, close) in pairs {
            if s.count >= 2, s.first == open, s.last == close {
                let inner = String(s.dropFirst().dropLast())
                return inner.isEmpty ? nil : inner
            }
        }
        return nil
    }

    private static func extractAnyQuote(from text: String) -> String? {
        let pairs: [(Character, Character)] = [
            ("«", "»"),
            ("“", "”"),
            ("\"", "\""),
        ]
        for (open, close) in pairs {
            if let first = text.firstIndex(of: open),
               let last = text.lastIndex(of: close),
               first < last {
                let inner = String(text[text.index(after: first)..<last])
                if !inner.isEmpty { return inner }
            }
        }
        return nil
    }

    private static func extractTrailingQuote(from text: String, marker: String) -> String? {
        guard let range = text.range(of: marker, options: [.caseInsensitive, .backwards]) else { return nil }
        return unwrapExactQuote(String(text[range.upperBound...]))
    }

    private static func splitBeforeSeparator(_ text: String, separator: String) -> (String, String)? {
        guard let range = text.range(of: separator) else { return nil }
        return (String(text[..<range.lowerBound]), String(text[range.upperBound...]))
    }

    private static func splitEmojiAndQuote(_ text: String, separator: String) -> (String, String)? {
        guard let (left, right) = splitBeforeSeparator(text, separator: separator) else { return nil }
        let emoji = left.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isSingleEmojiToken(emoji), let quote = unwrapExactQuote(right) else { return nil }
        return (emoji, quote)
    }

    private static func isSingleEmojiToken(_ token: String) -> Bool {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count == 1, let ch = trimmed.first else { return false }
        let scalars = ch.unicodeScalars
        let hasEmoji = scalars.contains { $0.properties.isEmojiPresentation || $0.properties.isEmoji }
        let isPlainASCII = scalars.count == 1 && scalars.first!.isASCII
        return hasEmoji && !isPlainASCII
    }
}

/// Circular Tapback badge with cutout border + two trailing thought-bubble dots (matches iOS 26 Messages).
private final class SMSTapbackBadgeView: UIView {
    var onTap: (() -> Void)?
    private var tapback: SMSResolvedTapback = SMSResolvedTapback(value: .standard(.love), fromContact: false)
    private var onOutgoingBubble = false

    private let borderLayer = CAShapeLayer()
    private let fillGradient = CAGradientLayer()
    private let fillMask = CAShapeLayer()
    private let iconView = UIImageView()
    private let emojiLabel = UILabel()
    private var needsShapeRebuild = true

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        clipsToBounds = false
        let noAnim: [String: any CAAction] = [
            "path": NSNull(), "fillColor": NSNull(), "strokeColor": NSNull(),
            "bounds": NSNull(), "position": NSNull(), "colors": NSNull()
        ]
        borderLayer.actions = noAnim
        fillMask.actions = noAnim
        fillGradient.actions = noAnim
        fillGradient.startPoint = CGPoint(x: 0.5, y: 0.0)
        fillGradient.endPoint = CGPoint(x: 0.5, y: 1.0)
        fillGradient.mask = fillMask

        layer.addSublayer(borderLayer)
        layer.addSublayer(fillGradient)

        iconView.contentMode = .scaleAspectFit
        addSubview(iconView)
        emojiLabel.textAlignment = .center
        emojiLabel.numberOfLines = 2
        emojiLabel.font = UIFont.systemFont(ofSize: 15)
        addSubview(emojiLabel)

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
        addGestureRecognizer(tap)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func handleTap() {
        onTap?()
    }

    func configure(tapback: SMSResolvedTapback, onOutgoingBubble: Bool) {
        self.tapback = tapback
        self.onOutgoingBubble = onOutgoingBubble
        emojiLabel.attributedText = nil
        switch tapback.value {
        case let .customEmoji(emoji):
            iconView.isHidden = true
            emojiLabel.isHidden = false
            emojiLabel.font = UIFont.systemFont(ofSize: 15)
            emojiLabel.text = emoji
        case let .standard(reaction):
            switch reaction {
            case .love:
                emojiLabel.isHidden = true
                iconView.isHidden = false
                let config = UIImage.SymbolConfiguration(pointSize: 14.5, weight: .bold)
                iconView.image = UIImage(systemName: "heart.fill", withConfiguration: config)
                iconView.tintColor = UIColor(red: 1.0, green: 0.30, blue: 0.54, alpha: 1.0)
            case .like:
                // Full-color yellow 👍 matching the iOS 18/26 Messages Tapback badge in the video
                iconView.isHidden = true
                emojiLabel.isHidden = false
                emojiLabel.font = UIFont.systemFont(ofSize: 15)
                emojiLabel.text = "👍"
            case .dislike:
                iconView.isHidden = true
                emojiLabel.isHidden = false
                emojiLabel.font = UIFont.systemFont(ofSize: 15)
                emojiLabel.text = "👎"
            case .laugh:
                iconView.isHidden = true
                emojiLabel.isHidden = false
                let color: UIColor = tapback.fromContact
                    ? UIColor(red: 0.16, green: 0.71, blue: 1.0, alpha: 1.0)
                    : .white
                let para = NSMutableParagraphStyle()
                para.alignment = .center
                para.maximumLineHeight = 8.5
                emojiLabel.attributedText = NSAttributedString(
                    string: "HA\nHA",
                    attributes: [
                        .font: UIFont.systemFont(ofSize: 8.5, weight: .black),
                        .foregroundColor: color,
                        .paragraphStyle: para
                    ]
                )
            case .emphasize:
                emojiLabel.isHidden = true
                iconView.isHidden = false
                let config = UIImage.SymbolConfiguration(pointSize: 13.5, weight: .heavy)
                iconView.image = UIImage(systemName: "exclamationmark.2", withConfiguration: config)
                iconView.tintColor = tapback.fromContact
                    ? UIColor(red: 1.0, green: 0.23, blue: 0.19, alpha: 1.0)
                    : .white
            case .question:
                emojiLabel.isHidden = true
                iconView.isHidden = false
                let config = UIImage.SymbolConfiguration(pointSize: 13.5, weight: .heavy)
                iconView.image = UIImage(systemName: "questionmark", withConfiguration: config)
                iconView.tintColor = tapback.fromContact
                    ? UIColor(red: 0.62, green: 0.51, blue: 1.0, alpha: 1.0)
                    : .white
            }
        }
        needsShapeRebuild = true
        setNeedsLayout()
    }

    func animatePopIn() {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        transform = CGAffineTransform(scaleX: 0.12, y: 0.12).translatedBy(x: 0, y: 6)
        alpha = 0
        UIView.animate(withDuration: 0.46, delay: 0,
                       usingSpringWithDamping: 0.54, initialSpringVelocity: 0.85,
                       options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.transform = .identity
            self.alpha = 1
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.height > 0 else { return }
        let circleSize: CGFloat = 27
        let circleRect = CGRect(
            x: onOutgoingBubble ? bounds.width - circleSize - 2 : 2,
            y: 1,
            width: circleSize,
            height: circleSize
        )
        iconView.frame = circleRect.insetBy(dx: 5.5, dy: 5.5)
        emojiLabel.frame = circleRect

        if needsShapeRebuild || fillGradient.frame != bounds {
            let dark = traitCollection.userInterfaceStyle == .dark
            let cutoutColor = (dark ? UIColor.black : UIColor.white).cgColor
            let path = thoughtBubblePath(circleRect: circleRect)

            borderLayer.frame = bounds
            borderLayer.path = path.cgPath
            borderLayer.fillColor = cutoutColor
            borderLayer.strokeColor = cutoutColor
            borderLayer.lineWidth = 3.2
            borderLayer.lineJoin = .round

            fillGradient.frame = bounds
            fillMask.frame = bounds
            fillMask.path = path.cgPath
            if tapback.fromContact {
                // Incoming contact Tapback pill (authentic iOS neutral gray badge)
                let gray = (dark ? UIColor(red: 0.188, green: 0.188, blue: 0.204, alpha: 1)
                                 : UIColor(red: 0.914, green: 0.914, blue: 0.914, alpha: 1)).cgColor
                fillGradient.colors = [gray, gray]
            } else {
                // Exact vivid iOS SMS green badge matching the outgoing bubble & video recording
                let topGreen = (dark ? UIColor(red: 0.216, green: 0.863, blue: 0.314, alpha: 1)
                                     : UIColor(red: 0.259, green: 0.839, blue: 0.408, alpha: 1)).cgColor
                let bottomGreen = (dark ? UIColor(red: 0.200, green: 0.824, blue: 0.298, alpha: 1)
                                        : UIColor(red: 0.275, green: 0.816, blue: 0.427, alpha: 1)).cgColor
                fillGradient.colors = [topGreen, bottomGreen]
            }
            needsShapeRebuild = false
        }
    }

    private func thoughtBubblePath(circleRect: CGRect) -> UIBezierPath {
        let path = UIBezierPath(ovalIn: circleRect)
        // Two tiny trailing dots curving toward the bubble corner (bottom-right for incoming, bottom-left for outgoing)
        let mediumDotSize: CGFloat = 6.8
        let tinyDotSize: CGFloat = 3.6
        let mediumDot: CGRect
        let tinyDot: CGRect
        if onOutgoingBubble {
            mediumDot = CGRect(x: circleRect.minX - 1.2, y: circleRect.maxY - 5.2,
                               width: mediumDotSize, height: mediumDotSize)
            tinyDot = CGRect(x: circleRect.minX - 4.0, y: circleRect.maxY + 0.4,
                             width: tinyDotSize, height: tinyDotSize)
        } else {
            mediumDot = CGRect(x: circleRect.maxX - mediumDotSize + 1.2, y: circleRect.maxY - 5.2,
                               width: mediumDotSize, height: mediumDotSize)
            tinyDot = CGRect(x: circleRect.maxX - tinyDotSize + 4.0, y: circleRect.maxY + 0.4,
                             width: tinyDotSize, height: tinyDotSize)
        }
        path.append(UIBezierPath(ovalIn: mediumDot))
        path.append(UIBezierPath(ovalIn: tinyDot))
        return path
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
            needsShapeRebuild = true
            setNeedsLayout()
        }
    }
}

private struct SMSLongPressMenuAction {
    let title: String
    let symbol: String
    let handler: () -> Void
}

/// Native-fidelity iOS 18/26 Messages long-press overlay:
/// - Full-screen frosted blur backdrop + subtle scrim
/// - Sharp lifted message bubble floating above the blur
/// - Horizontally scrollable Tapback & Emoji pill above the bubble with 2 trailing thought dots
/// - Frosted glass action menu card below the bubble (Copy Code, Copy, Select, More…)
private final class SMSMessageLongPressOverlay: UIView {
    var onSelectReaction: ((SMSTapbackValue) -> Void)?
    var onDismiss: (() -> Void)?

    private static let extraEmojis: [String] = [
        "😀", "👌", "🤔", "❤️", "😍", "😎", "😂", "🔥", "🙏", "🎉", "😢", "😡", "👏", "💯"
    ]

    private let blurBackdrop = UIVisualEffectView(effect: nil)
    private let dimScrim = UIView()
    private let bubbleWrapper = UIView()
    private let bubbleSnapshot: UIView?

    private let pillContainer = UIView()
    private let pillBlur = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterial))
    private let pillScroll = UIScrollView()
    private let pillStack = UIStackView()
    private let thoughtDotLarge = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterial))
    private let thoughtDotSmall = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterial))
    private var reactionButtons: [UIButton] = []
    private var reactionValues: [SMSTapbackValue] = []

    private let menuContainer = UIView()
    private let menuBlur = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterial))
    private let menuStack = UIStackView()

    private let anchorRect: CGRect
    private let outgoing: Bool
    private let currentSelection: SMSTapbackValue?
    private let actions: [SMSLongPressMenuAction]
    private var liftedBubbleFrame: CGRect = .zero
    private var dismissing = false

    init(frame: CGRect,
         anchorRect: CGRect,
         bubbleSnapshot: UIView?,
         outgoing: Bool,
         currentSelection: SMSTapbackValue?,
         actions: [SMSLongPressMenuAction]) {
        self.anchorRect = anchorRect
        self.bubbleSnapshot = bubbleSnapshot
        self.outgoing = outgoing
        self.currentSelection = currentSelection
        self.actions = actions
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setup() {
        semanticContentAttribute = .forceLeftToRight
        let dark = traitCollection.userInterfaceStyle == .dark

        // 1. Frosted full-screen blur + dim scrim
        blurBackdrop.frame = bounds
        blurBackdrop.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(blurBackdrop)

        dimScrim.frame = bounds
        dimScrim.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        dimScrim.backgroundColor = UIColor.black.withAlphaComponent(dark ? 0.36 : 0.14)
        dimScrim.alpha = 0
        dimScrim.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleBackdropTap)))
        addSubview(dimScrim)

        // 2. Compute safe vertical placement so Tapback pill (above) + bubble + Action card (below) all fit!
        let pillHeight: CGFloat = 54
        let pillGap: CGFloat = 14
        let menuGap: CGFloat = 12
        let rowHeight: CGFloat = 46
        let menuHeight: CGFloat = CGFloat(actions.count) * rowHeight
        let safeTop = max(safeAreaInsets.top, 54) + 12
        let safeBottom = max(safeAreaInsets.bottom, 34) + 16
        let minBubbleY = safeTop + pillHeight + pillGap
        let maxBubbleY = max(minBubbleY, bounds.height - safeBottom - menuHeight - menuGap - anchorRect.height)
        let targetBubbleY = min(max(anchorRect.minY, minBubbleY), maxBubbleY)
        liftedBubbleFrame = CGRect(x: anchorRect.minX, y: targetBubbleY, width: anchorRect.width, height: anchorRect.height)

        // 3. Sharp lifted bubble snapshot
        bubbleWrapper.frame = anchorRect
        bubbleWrapper.backgroundColor = .clear
        bubbleWrapper.layer.shadowColor = UIColor.black.cgColor
        bubbleWrapper.layer.shadowOpacity = dark ? 0.45 : 0.18
        bubbleWrapper.layer.shadowRadius = 18
        bubbleWrapper.layer.shadowOffset = CGSize(width: 0, height: 8)
        if let snap = bubbleSnapshot {
            snap.frame = bubbleWrapper.bounds
            snap.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            bubbleWrapper.addSubview(snap)
        }
        addSubview(bubbleWrapper)

        // 4. Horizontally scrollable Tapback & Emoji Pill above the bubble
        let pillWidth = min(bounds.width - 24, 318)
        let desiredPillX: CGFloat = outgoing ? (liftedBubbleFrame.maxX - pillWidth) : liftedBubbleFrame.minX
        let clampedPillX = max(12, min(bounds.width - pillWidth - 12, desiredPillX))
        let pillY = liftedBubbleFrame.minY - pillHeight - pillGap

        // Two trailing glass thought-bubble dots curving from pill toward bubble corner
        let dotBaseX: CGFloat = outgoing
            ? min(clampedPillX + pillWidth - 36, liftedBubbleFrame.maxX - 30)
            : max(clampedPillX + 26, liftedBubbleFrame.minX + 24)
        configureThoughtDot(thoughtDotLarge, size: 11.5, dark: dark)
        thoughtDotLarge.center = CGPoint(x: dotBaseX, y: pillY + pillHeight + 4.5)
        thoughtDotLarge.alpha = 0
        addSubview(thoughtDotLarge)

        configureThoughtDot(thoughtDotSmall, size: 6.5, dark: dark)
        thoughtDotSmall.center = CGPoint(x: dotBaseX + (outgoing ? 7.5 : -7.5), y: pillY + pillHeight + 11.5)
        thoughtDotSmall.alpha = 0
        addSubview(thoughtDotSmall)

        pillContainer.frame = CGRect(x: clampedPillX, y: pillY, width: pillWidth, height: pillHeight)
        pillContainer.layer.cornerRadius = pillHeight / 2
        pillContainer.layer.shadowColor = UIColor.black.cgColor
        pillContainer.layer.shadowOpacity = dark ? 0.50 : 0.18
        pillContainer.layer.shadowRadius = 20
        pillContainer.layer.shadowOffset = CGSize(width: 0, height: 8)
        pillContainer.alpha = 0
        addSubview(pillContainer)

        pillBlur.frame = pillContainer.bounds
        pillBlur.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        pillBlur.layer.cornerRadius = pillHeight / 2
        pillBlur.clipsToBounds = true
        pillBlur.layer.borderWidth = 0.8
        pillBlur.layer.borderColor = (dark ? UIColor.white.withAlphaComponent(0.22)
                                           : UIColor.black.withAlphaComponent(0.08)).cgColor
        pillContainer.addSubview(pillBlur)

        pillScroll.frame = pillBlur.contentView.bounds
        pillScroll.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        pillScroll.showsHorizontalScrollIndicator = false
        pillScroll.alwaysBounceHorizontal = true
        pillScroll.contentInset = UIEdgeInsets(top: 0, left: 8, bottom: 0, right: 8)
        pillBlur.contentView.addSubview(pillScroll)

        pillStack.axis = .horizontal
        pillStack.alignment = .center
        pillStack.spacing = 4
        pillStack.translatesAutoresizingMaskIntoConstraints = false
        pillScroll.addSubview(pillStack)
        NSLayoutConstraint.activate([
            pillStack.topAnchor.constraint(equalTo: pillScroll.contentLayoutGuide.topAnchor),
            pillStack.bottomAnchor.constraint(equalTo: pillScroll.contentLayoutGuide.bottomAnchor),
            pillStack.leadingAnchor.constraint(equalTo: pillScroll.contentLayoutGuide.leadingAnchor),
            pillStack.trailingAnchor.constraint(equalTo: pillScroll.contentLayoutGuide.trailingAnchor),
            pillStack.heightAnchor.constraint(equalTo: pillScroll.frameLayoutGuide.heightAnchor)
        ])

        // Build all 6 iOS 18/26 full-color Tapbacks + scrollable extra emojis
        for std in SMSTapbackReaction.allCases {
            addReactionButton(value: .standard(std), dark: dark)
        }
        for emoji in Self.extraEmojis {
            addReactionButton(value: .customEmoji(emoji), dark: dark)
        }

        // 5. Frosted Glass Action Menu Card below the bubble
        let menuWidth: CGFloat = min(bounds.width - 32, 248)
        let desiredMenuX: CGFloat = outgoing ? (liftedBubbleFrame.maxX - menuWidth) : liftedBubbleFrame.minX
        let clampedMenuX = max(16, min(bounds.width - menuWidth - 16, desiredMenuX))
        let menuY = liftedBubbleFrame.maxY + menuGap

        menuContainer.frame = CGRect(x: clampedMenuX, y: menuY, width: menuWidth, height: menuHeight)
        menuContainer.layer.cornerRadius = 16
        menuContainer.layer.shadowColor = UIColor.black.cgColor
        menuContainer.layer.shadowOpacity = dark ? 0.50 : 0.16
        menuContainer.layer.shadowRadius = 22
        menuContainer.layer.shadowOffset = CGSize(width: 0, height: 10)
        menuContainer.alpha = 0
        addSubview(menuContainer)

        menuBlur.frame = menuContainer.bounds
        menuBlur.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        menuBlur.layer.cornerRadius = 16
        menuBlur.clipsToBounds = true
        menuBlur.layer.borderWidth = 0.7
        menuBlur.layer.borderColor = (dark ? UIColor.white.withAlphaComponent(0.18)
                                           : UIColor.black.withAlphaComponent(0.08)).cgColor
        menuContainer.addSubview(menuBlur)

        menuStack.axis = .vertical
        menuStack.distribution = .fill
        menuStack.frame = menuBlur.contentView.bounds
        menuStack.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        menuBlur.contentView.addSubview(menuStack)

        for (idx, action) in actions.enumerated() {
            let row = makeActionRow(action: action, index: idx, height: rowHeight, dark: dark)
            menuStack.addArrangedSubview(row)
            if idx < actions.count - 1 {
                let sep = UIView()
                sep.backgroundColor = dark ? UIColor.white.withAlphaComponent(0.12) : UIColor.black.withAlphaComponent(0.08)
                sep.translatesAutoresizingMaskIntoConstraints = false
                sep.heightAnchor.constraint(equalToConstant: 0.5).isActive = true
                menuStack.addArrangedSubview(sep)
            }
        }
    }

    private func configureThoughtDot(_ dot: UIVisualEffectView, size: CGFloat, dark: Bool) {
        dot.frame = CGRect(x: 0, y: 0, width: size, height: size)
        dot.layer.cornerRadius = size / 2
        dot.clipsToBounds = true
        dot.layer.borderWidth = 0.6
        dot.layer.borderColor = (dark ? UIColor.white.withAlphaComponent(0.22)
                                      : UIColor.black.withAlphaComponent(0.08)).cgColor
    }

    private func addReactionButton(value: SMSTapbackValue, dark: Bool) {
        let idx = reactionValues.count
        reactionValues.append(value)
        let btn = UIButton(type: .custom)
        btn.tag = idx
        btn.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            btn.widthAnchor.constraint(equalToConstant: 42),
            btn.heightAnchor.constraint(equalToConstant: 42)
        ])
        let isSelected = (currentSelection == value)
        btn.layer.cornerRadius = 21
        btn.backgroundColor = isSelected
            ? (dark ? UIColor(red: 0.18, green: 0.55, blue: 1.0, alpha: 0.35)
                    : UIColor(red: 0.04, green: 0.52, blue: 1.0, alpha: 0.18))
            : .clear

        switch value {
        case let .customEmoji(emoji):
            btn.setTitle(emoji, for: .normal)
            btn.titleLabel?.font = UIFont.systemFont(ofSize: 24)
        case let .standard(std):
            switch std {
            case .love:
                let config = UIImage.SymbolConfiguration(pointSize: 22, weight: .bold)
                let img = UIImage(systemName: "heart.fill", withConfiguration: config)?
                    .withTintColor(UIColor(red: 1.0, green: 0.30, blue: 0.54, alpha: 1.0), renderingMode: .alwaysOriginal)
                btn.setImage(img, for: .normal)
            case .like:
                btn.setTitle("👍", for: .normal)
                btn.titleLabel?.font = UIFont.systemFont(ofSize: 24)
            case .dislike:
                btn.setTitle("👎", for: .normal)
                btn.titleLabel?.font = UIFont.systemFont(ofSize: 24)
            case .laugh:
                let para = NSMutableParagraphStyle()
                para.alignment = .center
                para.maximumLineHeight = 12
                let attr = NSAttributedString(
                    string: "HA\nHA",
                    attributes: [
                        .font: UIFont.systemFont(ofSize: 12.5, weight: .black),
                        .foregroundColor: UIColor(red: 0.16, green: 0.71, blue: 1.0, alpha: 1.0),
                        .paragraphStyle: para
                    ]
                )
                btn.setAttributedTitle(attr, for: .normal)
                btn.titleLabel?.numberOfLines = 2
            case .emphasize:
                let config = UIImage.SymbolConfiguration(pointSize: 21, weight: .heavy)
                let img = UIImage(systemName: "exclamationmark.2", withConfiguration: config)?
                    .withTintColor(UIColor(red: 1.0, green: 0.23, blue: 0.19, alpha: 1.0), renderingMode: .alwaysOriginal)
                btn.setImage(img, for: .normal)
            case .question:
                let config = UIImage.SymbolConfiguration(pointSize: 21, weight: .heavy)
                let img = UIImage(systemName: "questionmark", withConfiguration: config)?
                    .withTintColor(UIColor(red: 0.62, green: 0.51, blue: 1.0, alpha: 1.0), renderingMode: .alwaysOriginal)
                btn.setImage(img, for: .normal)
            }
        }

        btn.addTarget(self, action: #selector(handleReactionTouchDown(_:)), for: .touchDown)
        btn.addTarget(self, action: #selector(handleReactionTouchCancel(_:)), for: [.touchUpOutside, .touchCancel])
        btn.addTarget(self, action: #selector(handleReactionTap(_:)), for: .touchUpInside)
        pillStack.addArrangedSubview(btn)
        reactionButtons.append(btn)
    }

    private func makeActionRow(action: SMSLongPressMenuAction, index: Int, height: CGFloat, dark: Bool) -> UIControl {
        let row = UIControl()
        row.tag = index
        row.translatesAutoresizingMaskIntoConstraints = false
        row.heightAnchor.constraint(equalToConstant: height).isActive = true

        let icon = UIImageView()
        let config = UIImage.SymbolConfiguration(pointSize: 17, weight: .regular)
        icon.image = UIImage(systemName: action.symbol, withConfiguration: config)
        icon.tintColor = .label
        icon.contentMode = .scaleAspectFit
        icon.isUserInteractionEnabled = false
        icon.translatesAutoresizingMaskIntoConstraints = false

        let lbl = UILabel()
        lbl.text = action.title
        lbl.font = UIFont.systemFont(ofSize: 16.5, weight: .regular)
        lbl.textColor = .label
        lbl.isUserInteractionEnabled = false
        lbl.translatesAutoresizingMaskIntoConstraints = false

        row.addSubview(icon)
        row.addSubview(lbl)
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 16),
            icon.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 24),
            icon.heightAnchor.constraint(equalToConstant: 24),
            lbl.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 12),
            lbl.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -16),
            lbl.centerYAnchor.constraint(equalTo: row.centerYAnchor)
        ])

        row.addTarget(self, action: #selector(handleActionTouchDown(_:)), for: .touchDown)
        row.addTarget(self, action: #selector(handleActionTouchUp(_:)), for: [.touchUpOutside, .touchCancel])
        row.addTarget(self, action: #selector(handleActionTap(_:)), for: .touchUpInside)
        return row
    }

    func presentAnimated() {
        let dark = traitCollection.userInterfaceStyle == .dark
        let blurEffect = UIBlurEffect(style: dark ? .systemUltraThinMaterialDark : .systemUltraThinMaterialLight)
        if UIAccessibility.isReduceMotionEnabled {
            blurBackdrop.effect = blurEffect
            dimScrim.alpha = 1
            bubbleWrapper.frame = liftedBubbleFrame
            pillContainer.alpha = 1
            thoughtDotLarge.alpha = 1
            thoughtDotSmall.alpha = 1
            menuContainer.alpha = 1
            return
        }

        pillContainer.transform = CGAffineTransform(scaleX: 0.72, y: 0.72).translatedBy(x: 0, y: 16)
        thoughtDotLarge.transform = CGAffineTransform(scaleX: 0.2, y: 0.2)
        thoughtDotSmall.transform = CGAffineTransform(scaleX: 0.2, y: 0.2)
        menuContainer.transform = CGAffineTransform(scaleX: 0.80, y: 0.80).translatedBy(x: 0, y: -14)
        bubbleWrapper.transform = CGAffineTransform(scaleX: 0.96, y: 0.96)
        for btn in reactionButtons.prefix(8) {
            btn.transform = CGAffineTransform(scaleX: 0.25, y: 0.25)
            btn.alpha = 0
        }

        UIView.animate(withDuration: 0.34, delay: 0, usingSpringWithDamping: 0.78,
                       initialSpringVelocity: 0.55, options: [.allowUserInteraction]) {
            self.blurBackdrop.effect = blurEffect
            self.dimScrim.alpha = 1
            self.bubbleWrapper.frame = self.liftedBubbleFrame
            self.bubbleWrapper.transform = .identity
            self.pillContainer.alpha = 1
            self.pillContainer.transform = .identity
            self.thoughtDotLarge.alpha = 1
            self.thoughtDotLarge.transform = .identity
            self.thoughtDotSmall.alpha = 1
            self.thoughtDotSmall.transform = .identity
            self.menuContainer.alpha = 1
            self.menuContainer.transform = .identity
        }

        for (idx, btn) in reactionButtons.prefix(8).enumerated() {
            UIView.animate(withDuration: 0.38, delay: 0.022 * Double(idx),
                           usingSpringWithDamping: 0.62, initialSpringVelocity: 0.72,
                           options: [.allowUserInteraction]) {
                btn.transform = .identity
                btn.alpha = 1
            }
        }
    }

    func dismiss(animated: Bool, completion: (() -> Void)? = nil) {
        guard !dismissing else { return }
        dismissing = true
        let finish = {
            self.removeFromSuperview()
            self.onDismiss?()
            completion?()
        }
        guard animated, !UIAccessibility.isReduceMotionEnabled else {
            finish()
            return
        }
        UIView.animate(withDuration: 0.20, delay: 0, options: [.curveEaseInOut]) {
            self.blurBackdrop.effect = nil
            self.dimScrim.alpha = 0
            self.bubbleWrapper.frame = self.anchorRect
            self.bubbleWrapper.transform = .identity
            self.pillContainer.alpha = 0
            self.pillContainer.transform = CGAffineTransform(scaleX: 0.78, y: 0.78).translatedBy(x: 0, y: 10)
            self.thoughtDotLarge.alpha = 0
            self.thoughtDotSmall.alpha = 0
            self.menuContainer.alpha = 0
            self.menuContainer.transform = CGAffineTransform(scaleX: 0.84, y: 0.84).translatedBy(x: 0, y: -10)
        } completion: { _ in
            finish()
        }
    }

    @objc private func handleBackdropTap() {
        dismiss(animated: true)
    }

    @objc private func handleReactionTouchDown(_ sender: UIButton) {
        UIImpactFeedbackGenerator(style: .soft).impactOccurred(intensity: 0.5)
        UIView.animate(withDuration: 0.14, delay: 0, usingSpringWithDamping: 0.65, initialSpringVelocity: 0.6) {
            sender.transform = CGAffineTransform(scaleX: 1.26, y: 1.26)
        }
    }

    @objc private func handleReactionTouchCancel(_ sender: UIButton) {
        UIView.animate(withDuration: 0.16) {
            sender.transform = .identity
        }
    }

    @objc private func handleReactionTap(_ sender: UIButton) {
        guard reactionValues.indices.contains(sender.tag) else { return }
        let chosen = reactionValues[sender.tag]
        UIView.animate(withDuration: 0.12) {
            sender.transform = CGAffineTransform(scaleX: 1.32, y: 1.32)
        }
        onSelectReaction?(chosen)
        dismiss(animated: true)
    }

    @objc private func handleActionTouchDown(_ sender: UIControl) {
        let dark = traitCollection.userInterfaceStyle == .dark
        sender.backgroundColor = dark ? UIColor.white.withAlphaComponent(0.10) : UIColor.black.withAlphaComponent(0.06)
    }

    @objc private func handleActionTouchUp(_ sender: UIControl) {
        sender.backgroundColor = .clear
    }

    @objc private func handleActionTap(_ sender: UIControl) {
        sender.backgroundColor = .clear
        guard actions.indices.contains(sender.tag) else { return }
        let chosen = actions[sender.tag]
        dismiss(animated: true) {
            chosen.handler()
        }
    }
}

/// Floating circular Liquid Glass "Scroll to Bottom" (↓) button shown when scrolled up in a chat.
private final class SMSScrollToBottomButton: UIControl {
    var onTap: (() -> Void)?
    private let blurView = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterial))
    private let chevronView = UIImageView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.18
        layer.shadowRadius = 10
        layer.shadowOffset = CGSize(width: 0, height: 4)

        blurView.isUserInteractionEnabled = false
        blurView.clipsToBounds = true
        addSubview(blurView)

        let config = UIImage.SymbolConfiguration(pointSize: 15, weight: .bold)
        chevronView.image = UIImage(systemName: "chevron.down", withConfiguration: config)
        chevronView.tintColor = .label
        chevronView.contentMode = .scaleAspectFit
        chevronView.isUserInteractionEnabled = false
        blurView.contentView.addSubview(chevronView)

        accessibilityLabel = L10n.effectiveLanguage == .fa ? "رفتن به آخرین پیام" : "Scroll to bottom"
        addTarget(self, action: #selector(handleTouchDown), for: .touchDown)
        addTarget(self, action: #selector(handleTouchUp), for: [.touchUpOutside, .touchCancel])
        addTarget(self, action: #selector(handleTap), for: .touchUpInside)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let r = min(bounds.width, bounds.height) / 2
        blurView.frame = bounds
        blurView.layer.cornerRadius = r
        let dark = traitCollection.userInterfaceStyle == .dark
        blurView.layer.borderWidth = 0.8
        blurView.layer.borderColor = (dark ? UIColor.white.withAlphaComponent(0.24)
                                           : UIColor.black.withAlphaComponent(0.09)).cgColor
        layer.shadowOpacity = dark ? 0.42 : 0.16
        chevronView.frame = bounds.insetBy(dx: 11, dy: 11)
    }

    @objc private func handleTouchDown() {
        UIView.animate(withDuration: 0.1) {
            self.transform = CGAffineTransform(scaleX: 0.90, y: 0.90)
        }
    }

    @objc private func handleTouchUp() {
        UIView.animate(withDuration: 0.2, delay: 0, usingSpringWithDamping: 0.72, initialSpringVelocity: 0.4) {
            self.transform = .identity
        }
    }

    @objc private func handleTap() {
        handleTouchUp()
        onTap?()
    }
}
