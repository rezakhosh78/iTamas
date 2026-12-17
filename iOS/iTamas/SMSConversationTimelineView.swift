import AudioToolbox
import SwiftUI
import UIKit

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
    private var headers: [String: SMSTimelineHeader] = [:]
    private var heights: [String: (width: CGFloat, selecting: Bool, hasTapback: Bool, showsStatus: Bool, height: CGFloat)] = [:]
    private var collection: UICollectionView!
    private var springLayout: SMSSpringFlowLayout!
    private weak var tapbackOverlay: SMSTapbackPickerOverlay?
    private let scrollToBottomButton = SMSScrollToBottomButton()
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
        let layout = SMSSpringFlowLayout()
        layout.minimumLineSpacing = 0
        layout.minimumInteritemSpacing = 0
        springLayout = layout
        collection = UICollectionView(frame: .zero, collectionViewLayout: layout)
        collection.backgroundColor = Self.chatCanvasColor
        collection.semanticContentAttribute = .forceLeftToRight
        collection.alwaysBounceVertical = true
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
        NSLayoutConstraint.activate([
            scrollToBottomButton.widthAnchor.constraint(equalToConstant: 40),
            scrollToBottomButton.heightAnchor.constraint(equalToConstant: 40),
            scrollToBottomButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            scrollToBottomButton.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -(presentation.bottomExtraInset + 10))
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
        let insetsChanged = old.topExtraInset != value.topExtraInset || old.bottomExtraInset != value.bottomExtraInset
        if insetsChanged {
            let newInsets = UIEdgeInsets(top: value.topExtraInset, left: 0, bottom: value.bottomExtraInset, right: 0)
            collection.contentInset = newInsets
            collection.verticalScrollIndicatorInsets = newInsets
        }
        let contentChanged = old.messages != value.messages
        let localeChanged = old.locale != value.locale
        let simNamesChanged = old.simNames != value.simNames || old.defaultSIMName != value.defaultSIMName
        let selectionChanged = old.selection != value.selection
        guard contentChanged || localeChanged || simNamesChanged || selectionChanged else { return }
        let anchor = captureAnchor()
        let previousLastID = items.last?.id
        if contentChanged || localeChanged || simNamesChanged || value.selection.isSelecting {
            endTextSelection()
        }
        if contentChanged || localeChanged || simNamesChanged {
            heights.removeAll(keepingCapacity: true)
            springLayout.resetDynamics()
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
                springLayout.resetDynamics()
            }
        }
        collection.layoutIfNeeded()
        let appended = previousLastID != items.last?.id
        let previousMessageIDs = Set(old.messages.map(\.id))
        if appended && previousLastID != nil && old.messages.count < value.messages.count,
           let message = value.messages.last, message.importedFromAndroid != true,
           !value.messages.contains(where: { $0.importedFromAndroid == true && !previousMessageIDs.contains($0.id) }),
           UIApplication.shared.applicationState == .active {
            AudioServicesPlaySystemSound(message.isOutgoing ? 1004 : 1003)
            messageFeedbackHaptic.impactOccurred(intensity: message.isOutgoing ? 0.85 : 0.55)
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
            springLayout.resetDynamics()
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
        items = SMSConversationPresentation.timeline(presentation.messages)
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
        springLayout.resetDynamics()
        collection.reloadData()
        collection.layoutIfNeeded()
        restore(anchor)
    }

    private func refreshMetrics() {
        guard isViewLoaded else { return }
        let anchor = captureAnchor()
        endTextSelection()
        heights.removeAll(keepingCapacity: true)
        springLayout.resetDynamics()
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
        springLayout.resetDynamics()
        collection.setContentOffset(CGPoint(x: 0, y: min(maximum, max(minimum, y))), animated: false)
        springLayout.resetDynamics()
    }

    private func scrollToBottom() {
        setOffset(collection.contentSize.height - collection.bounds.height + collection.adjustedContentInset.bottom)
        updateScrollToBottomButton(animated: false)
    }

    private func handleScrollToBottomTap() {
        messageFeedbackHaptic.impactOccurred(intensity: 0.65)
        let minimum = -collection.adjustedContentInset.top
        let maximum = max(minimum, collection.contentSize.height - collection.bounds.height + collection.adjustedContentInset.bottom)
        springLayout.resetDynamics()
        collection.setContentOffset(CGPoint(x: 0, y: maximum), animated: !UIAccessibility.isReduceMotionEnabled)
        updateScrollToBottomButton(animated: true)
    }

    private func updateScrollToBottomButton(animated: Bool) {
        guard isViewLoaded, collection.bounds.height > 0 else { return }
        let distanceToBottom = collection.contentSize.height - collection.contentOffset.y
            - collection.bounds.height + collection.adjustedContentInset.bottom
        let shouldShow = distanceToBottom > 260 && !presentation.selection.isSelecting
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

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "message", for: indexPath) as! SMSConversationCell
        let item = items[indexPath.item]
        let reaction = SMSTapbackStore.shared.reaction(for: item.id)
        let status = statusText(for: indexPath.item)
        cell.configure(item, header: headers[item.id], statusText: status, locale: presentation.locale,
                       isSelecting: presentation.selection.isSelecting,
                       selected: presentation.selection.selectedIDs.contains(item.id),
                       tapback: reaction)
        cell.onCopy = { [weak self] in self?.copyMessage(item.id) }
        cell.onSelectText = { [weak self] in self?.beginTextSelection(item.id) }
        cell.onMore = { [weak self] in self?.beginMessageSelection(item.id) }
        cell.onToggle = { [weak self] in self?.presentation.onToggleSelection(item.id) }
        cell.onReact = { [weak self] reaction in self?.applyTapback(reaction, to: item.id) }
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
        let hasTapback = SMSTapbackStore.shared.reaction(for: item.id) != nil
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
        guard !presentation.selection.isSelecting, selectedTextID == nil,
              let cell = collectionView.cellForItem(at: indexPath) as? SMSConversationCell,
              cell.bubble.bubblePath().contains(collectionView.convert(point, to: cell.bubble)) else { return nil }
        endTextSelection()
        let id = items[indexPath.item].id
        return UIContextMenuConfiguration(identifier: id as NSString, previewProvider: nil) { [weak self] _ in
            guard let self else { return nil }
            let currentReaction = SMSTapbackStore.shared.reaction(for: id)
            let reactionMenu = SMSTapbackReaction.contextMenu(current: currentReaction) { [weak self] reaction in
                self?.applyTapback(reaction, to: id)
            }
            var menuItems: [UIMenuElement] = [reactionMenu]
            if let msg = self.items.first(where: { $0.id == id })?.message,
               let otp = msg.code.flatMap({ $0.isEmpty ? nil : $0 }) ?? SMSVerificationCodeExtractor.extract(from: msg.content) {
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
        guard !presentation.selection.isSelecting, selectedTextID == nil else { return }
        messageFeedbackHaptic.impactOccurred(intensity: 0.7)
        dismissTapbackPicker(animated: false)
        let hostView = view.window ?? view!
        let bubbleRect = sourceCell.bubble.convert(sourceCell.bubble.bounds, to: hostView)
        let current = SMSTapbackStore.shared.reaction(for: messageID)
        let outgoing = items.first(where: { $0.id == messageID })?.message.isOutgoing ?? false
        let overlay = SMSTapbackPickerOverlay(
            frame: hostView.bounds,
            anchorRect: bubbleRect,
            outgoing: outgoing,
            currentReaction: current
        )
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        overlay.onSelect = { [weak self] reaction in
            self?.applyTapback(reaction, to: messageID)
        }
        overlay.onDismiss = { [weak self, weak overlay] in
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

    private func applyTapback(_ reaction: SMSTapbackReaction, to messageID: String) {
        let hadTapback = SMSTapbackStore.shared.reaction(for: messageID) != nil
        let updated = SMSTapbackStore.shared.toggle(reaction, for: messageID)
        let hasTapbackNow = updated != nil
        let feedback = UIImpactFeedbackGenerator(style: .light)
        feedback.impactOccurred()
        guard let index = items.firstIndex(where: { $0.id == messageID }) else { return }
        let indexPath = IndexPath(item: index, section: 0)
        if hadTapback != hasTapbackNow {
            let anchor = captureAnchor()
            heights.removeValue(forKey: messageID)
            springLayout.resetDynamics()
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
        let amount = moving ? min(1, max(0, -pan.translation(in: collection).x / 56)) : 0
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
        return velocity.x < -abs(velocity.y) && !presentation.selection.isSelecting && selectedTextID == nil
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer is UIPanGestureRecognizer {
            // Leave the navigation edge available to the system back gesture.
            let point = touch.location(in: view)
            if view.effectiveUserInterfaceLayoutDirection == .rightToLeft {
                return point.x < view.bounds.maxX - 24
            }
            return point.x > view.bounds.minX + 24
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
    static func renderedBody(in text: String, outgoing: Bool) -> (text: NSAttributedString, code: String)? {
        guard let match = match(in: text) else { return nil }
        let attributed = NSMutableAttributedString(string: text, attributes: [
            .font: UIFont.preferredFont(forTextStyle: .body), .foregroundColor: outgoing ? UIColor.white : UIColor.label])
        attributed.addAttributes([.font: UIFont.preferredFont(forTextStyle: .headline),
            .backgroundColor: UIColor.systemYellow.withAlphaComponent(0.22),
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
    private var currentTapback: SMSTapbackReaction?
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
    var onCopy: (() -> Void)?
    var onSelectText: (() -> Void)?
    var onMore: (() -> Void)?
    var onToggle: (() -> Void)?
    var onReact: ((SMSTapbackReaction) -> Void)?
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
        bubble.addInteraction(UIContextMenuInteraction(delegate: self))
        bubble.addGestureRecognizer(bubbleDoubleTap)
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
        tapbackBadge.isHidden = true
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
                   isSelecting: Bool, selected: Bool, tapback: SMSTapbackReaction? = nil) {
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
        }
        body.linkTextAttributes = [.foregroundColor: outgoing ? UIColor.white : UIColor.link,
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

    func setTapback(_ reaction: SMSTapbackReaction?, animated: Bool) {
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
        tapbackBadge.configure(reaction: reaction, onOutgoingBubble: bubble.outgoing)
        tapbackBadge.isHidden = false
        tapbackBadge.alpha = 1
        setNeedsLayout()
        layoutIfNeeded()
        if animated {
            tapbackBadge.animatePopIn()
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
            return UITextItem.MenuConfiguration(preview: nil, menu: menu)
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
                SMSTapbackReaction.contextMenu(current: self.currentTapback) { [weak self] reaction in
                    self?.onReact?(reaction)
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

    private static func bubbleWidth(for text: String, width: CGFloat, selecting: Bool) -> CGFloat {
        let emojiOnly = SMSEmojiClassifier.isEmojiOnly(text)
        let maximum = max(40, min(width * 0.78, width - (selecting ? 72 : 36)))
        let font = emojiOnly ? UIFont.systemFont(ofSize: 44) : UIFont.preferredFont(forTextStyle: .body)
        let horizontalPad: CGFloat = emojiOnly ? 12 : 34
        let rect = (text as NSString).boundingRect(with: CGSize(width: maximum - horizontalPad, height: .greatestFiniteMagnitude),
                                                  options: [.usesLineFragmentOrigin, .usesFontLeading],
                                                  attributes: [.font: font], context: nil)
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
        let bubbleWidth = Self.bubbleWidth(for: item.message.content, width: width, selecting: selecting)
        let font = emojiOnly ? UIFont.systemFont(ofSize: 44) : UIFont.preferredFont(forTextStyle: .body)
        let horizontalPad: CGFloat = emojiOnly ? 12 : 34
        let verticalPad: CGFloat = emojiOnly ? 6 : 18
        let rect = (item.message.content as NSString).boundingRect(with: CGSize(width: max(1, bubbleWidth - horizontalPad), height: .greatestFiniteMagnitude),
                                                                  options: [.usesLineFragmentOrigin, .usesFontLeading],
                                                                  attributes: [.font: font], context: nil)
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
            measuredBubbleWidth = Self.bubbleWidth(for: item.message.content, width: width, selecting: selecting)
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

/// Real Apple Messages-style springy scroll physics via UIDynamicAnimator + UIAttachmentBehavior.
private final class SMSSpringFlowLayout: UICollectionViewFlowLayout {
    private var dynamicAnimator: UIDynamicAnimator?
    private var visibleIndexPaths: Set<IndexPath> = []
    private var latestDelta: CGFloat = 0

    func resetDynamics() {
        dynamicAnimator?.removeAllBehaviors()
        visibleIndexPaths.removeAll(keepingCapacity: true)
        latestDelta = 0
        invalidateLayout()
    }

    override func prepare() {
        super.prepare()
        guard let collectionView else { return }
        if UIAccessibility.isReduceMotionEnabled {
            if let animator = dynamicAnimator, !animator.behaviors.isEmpty {
                animator.removeAllBehaviors()
                visibleIndexPaths.removeAll(keepingCapacity: true)
            }
            return
        }
        let animator = dynamicAnimator ?? {
            let created = UIDynamicAnimator(collectionViewLayout: self)
            dynamicAnimator = created
            return created
        }()
        let visibleRect = CGRect(origin: collectionView.bounds.origin, size: collectionView.frame.size)
            .insetBy(dx: -100, dy: -220)
        let itemsInRect = super.layoutAttributesForElements(in: visibleRect) ?? []
        let activePaths = Set(itemsInRect.map(\.indexPath))

        for behavior in animator.behaviors {
            guard let attachment = behavior as? UIAttachmentBehavior,
                  let item = attachment.items.first as? UICollectionViewLayoutAttributes,
                  !activePaths.contains(item.indexPath) else { continue }
            animator.removeBehavior(attachment)
            visibleIndexPaths.remove(item.indexPath)
        }

        let touchLocation = collectionView.panGestureRecognizer.location(in: collectionView)
        for item in itemsInRect where !visibleIndexPaths.contains(item.indexPath) {
            let copied = item.copy() as! UICollectionViewLayoutAttributes
            let behavior = UIAttachmentBehavior(item: copied, attachedToAnchor: copied.center)
            behavior.length = 0
            behavior.damping = 0.86
            behavior.frequency = 1.65
            if latestDelta != 0, touchLocation != .zero {
                let yDist = abs(touchLocation.y - behavior.anchorPoint.y)
                let xDist = abs(touchLocation.x - behavior.anchorPoint.x)
                let resistance = min(0.85, (yDist + xDist * 0.25) / 1450.0)
                var center = copied.center
                center.y += latestDelta < 0
                    ? max(latestDelta, latestDelta * resistance)
                    : min(latestDelta, latestDelta * resistance)
                copied.center = center
            }
            animator.addBehavior(behavior)
            visibleIndexPaths.insert(copied.indexPath)
        }
    }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        if !UIAccessibility.isReduceMotionEnabled,
           let items = dynamicAnimator?.items(in: rect) as? [UICollectionViewLayoutAttributes],
           !items.isEmpty {
            return items
        }
        return super.layoutAttributesForElements(in: rect)
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        if !UIAccessibility.isReduceMotionEnabled,
           let item = dynamicAnimator?.layoutAttributesForCell(at: indexPath) {
            return item
        }
        return super.layoutAttributesForItem(at: indexPath)
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool {
        guard let scrollView = collectionView,
              !UIAccessibility.isReduceMotionEnabled,
              let animator = dynamicAnimator else {
            return super.shouldInvalidateLayout(forBoundsChange: newBounds)
        }
        if abs(newBounds.width - scrollView.bounds.width) > 0.5 {
            resetDynamics()
            return true
        }
        let delta = newBounds.origin.y - scrollView.bounds.origin.y
        latestDelta = delta
        let touchLocation = scrollView.panGestureRecognizer.location(in: scrollView)
        for behavior in animator.behaviors {
            guard let spring = behavior as? UIAttachmentBehavior,
                  let item = spring.items.first as? UICollectionViewLayoutAttributes else { continue }
            let yDist = abs(touchLocation.y - spring.anchorPoint.y)
            let xDist = abs(touchLocation.x - spring.anchorPoint.x)
            let resistance = min(0.85, (yDist + xDist * 0.25) / 1450.0)
            var center = item.center
            center.y += delta < 0
                ? max(delta, delta * resistance)
                : min(delta, delta * resistance)
            item.center = center
            animator.updateItem(usingCurrentState: item)
        }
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
                    let top = (dark ? UIColor(red: 0.188, green: 0.820, blue: 0.345, alpha: 1)
                                    : UIColor(red: 0.204, green: 0.878, blue: 0.345, alpha: 1)).cgColor
                    let bottom = (dark ? UIColor(red: 0.118, green: 0.725, blue: 0.267, alpha: 1)
                                       : UIColor(red: 0.133, green: 0.765, blue: 0.282, alpha: 1)).cgColor
                    gradientLayer.colors = [top, bottom]
                } else {
                    let gray = (dark ? UIColor(red: 0.149, green: 0.149, blue: 0.161, alpha: 1)
                                     : UIColor(red: 0.914, green: 0.914, blue: 0.922, alpha: 1)).cgColor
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

    func reaction(for messageID: String) -> SMSTapbackReaction? {
        guard let raw = reactions[messageID] else { return nil }
        return SMSTapbackReaction(rawValue: raw)
    }

    @discardableResult
    func toggle(_ reaction: SMSTapbackReaction, for messageID: String) -> SMSTapbackReaction? {
        let updated: SMSTapbackReaction?
        if reactions[messageID] == reaction.rawValue {
            reactions.removeValue(forKey: messageID)
            updated = nil
        } else {
            reactions[messageID] = reaction.rawValue
            updated = reaction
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
}

/// Circular green Tapback badge with cutout border + two trailing thought-bubble dots (matches iOS 26 Messages).
private final class SMSTapbackBadgeView: UIView {
    var onTap: (() -> Void)?
    private var reaction: SMSTapbackReaction = .love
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
        emojiLabel.font = UIFont.systemFont(ofSize: 14.5)
        addSubview(emojiLabel)

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
        addGestureRecognizer(tap)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func handleTap() {
        onTap?()
    }

    func configure(reaction: SMSTapbackReaction, onOutgoingBubble: Bool) {
        self.reaction = reaction
        self.onOutgoingBubble = onOutgoingBubble
        if let emoji = reaction.emojiGlyph {
            iconView.isHidden = true
            emojiLabel.isHidden = false
            emojiLabel.text = emoji
        } else if let symbol = reaction.symbolName {
            emojiLabel.isHidden = true
            iconView.isHidden = false
            let weight: UIImage.SymbolWeight = (reaction == .emphasize || reaction == .question) ? .heavy : .bold
            let size: CGFloat = reaction == .love ? 14.5 : 13.5
            let config = UIImage.SymbolConfiguration(pointSize: size, weight: weight)
            iconView.image = UIImage(systemName: symbol, withConfiguration: config)
            iconView.tintColor = reaction.badgeGlyphColor
        }
        needsShapeRebuild = true
        setNeedsLayout()
    }

    func animatePopIn() {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        transform = CGAffineTransform(scaleX: 0.18, y: 0.18)
        UIView.animate(withDuration: 0.44, delay: 0,
                       usingSpringWithDamping: 0.56, initialSpringVelocity: 0.75,
                       options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.transform = .identity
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
            let topGreen = (dark ? UIColor(red: 0.21, green: 0.85, blue: 0.37, alpha: 1)
                                 : UIColor(red: 0.22, green: 0.88, blue: 0.37, alpha: 1)).cgColor
            let bottomGreen = (dark ? UIColor(red: 0.13, green: 0.73, blue: 0.28, alpha: 1)
                                    : UIColor(red: 0.14, green: 0.77, blue: 0.29, alpha: 1)).cgColor
            fillGradient.colors = [topGreen, bottomGreen]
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

/// Floating iOS 26 Liquid Glass Tapback reaction bar displayed above a double-tapped message bubble.
private final class SMSTapbackPickerOverlay: UIView {
    var onSelect: ((SMSTapbackReaction) -> Void)?
    var onDismiss: (() -> Void)?

    private let dimView = UIView()
    private let pillContainer = UIView()
    private let blurView = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterial))
    private let stackView = UIStackView()
    private var reactionButtons: [UIButton] = []
    private let anchorRect: CGRect
    private let outgoing: Bool
    private let currentReaction: SMSTapbackReaction?
    private var dismissing = false

    init(frame: CGRect, anchorRect: CGRect, outgoing: Bool, currentReaction: SMSTapbackReaction?) {
        self.anchorRect = anchorRect
        self.outgoing = outgoing
        self.currentReaction = currentReaction
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setup() {
        semanticContentAttribute = .forceLeftToRight
        let dark = traitCollection.userInterfaceStyle == .dark

        dimView.frame = bounds
        dimView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        dimView.backgroundColor = UIColor.black.withAlphaComponent(dark ? 0.44 : 0.16)
        dimView.alpha = 0
        dimView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleBackdropTap)))
        addSubview(dimView)

        let pillWidth: CGFloat = 282
        let pillHeight: CGFloat = 52
        let safeTop = safeAreaInsets.top + 96
        let desiredX: CGFloat = outgoing
            ? (anchorRect.maxX - pillWidth)
            : anchorRect.minX
        let clampedX = max(14, min(bounds.width - pillWidth - 14, desiredX))
        let aboveY = anchorRect.minY - pillHeight - 12
        let pillY = aboveY >= safeTop ? aboveY : min(bounds.height - pillHeight - 90, anchorRect.maxY + 12)

        pillContainer.frame = CGRect(x: clampedX, y: pillY, width: pillWidth, height: pillHeight)
        pillContainer.layer.cornerRadius = pillHeight / 2
        pillContainer.layer.shadowColor = UIColor.black.cgColor
        pillContainer.layer.shadowOpacity = dark ? 0.45 : 0.18
        pillContainer.layer.shadowRadius = 18
        pillContainer.layer.shadowOffset = CGSize(width: 0, height: 8)
        pillContainer.alpha = 0
        addSubview(pillContainer)

        blurView.frame = pillContainer.bounds
        blurView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        blurView.layer.cornerRadius = pillHeight / 2
        blurView.clipsToBounds = true
        blurView.layer.borderWidth = 0.8
        blurView.layer.borderColor = (dark ? UIColor.white.withAlphaComponent(0.24)
                                           : UIColor.black.withAlphaComponent(0.08)).cgColor
        pillContainer.addSubview(blurView)

        stackView.axis = .horizontal
        stackView.distribution = .fillEqually
        stackView.alignment = .center
        stackView.spacing = 2
        stackView.frame = blurView.contentView.bounds.insetBy(dx: 8, dy: 4)
        stackView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        blurView.contentView.addSubview(stackView)

        for (idx, reaction) in SMSTapbackReaction.allCases.enumerated() {
            let button = UIButton(type: .system)
            button.tag = idx
            button.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                button.widthAnchor.constraint(equalToConstant: 40),
                button.heightAnchor.constraint(equalToConstant: 40)
            ])
            let isSelected = (reaction == currentReaction)
            button.layer.cornerRadius = 20
            button.backgroundColor = isSelected
                ? UIColor(red: 0.19, green: 0.82, blue: 0.35, alpha: 1.0)
                : .clear
            if let emoji = reaction.emojiGlyph {
                button.setTitle(emoji, for: .normal)
                button.titleLabel?.font = UIFont.systemFont(ofSize: 22)
            } else if let symbol = reaction.symbolName {
                let weight: UIImage.SymbolWeight = (reaction == .emphasize || reaction == .question) ? .heavy : .bold
                let config = UIImage.SymbolConfiguration(pointSize: 18, weight: weight)
                button.setImage(UIImage(systemName: symbol, withConfiguration: config), for: .normal)
                button.tintColor = isSelected ? reaction.badgeGlyphColor : reaction.pickerTintColor
            }
            button.accessibilityLabel = reaction.menuTitle
            button.addTarget(self, action: #selector(handleReactionTap(_:)), for: .touchUpInside)
            stackView.addArrangedSubview(button)
            reactionButtons.append(button)
        }
    }

    func presentAnimated() {
        let reduced = UIAccessibility.isReduceMotionEnabled
        if reduced {
            dimView.alpha = 1
            pillContainer.alpha = 1
            return
        }
        pillContainer.transform = CGAffineTransform(scaleX: 0.72, y: 0.72).translatedBy(x: 0, y: 12)
        for btn in reactionButtons {
            btn.transform = CGAffineTransform(scaleX: 0.25, y: 0.25)
            btn.alpha = 0
        }
        UIView.animate(withDuration: 0.28, delay: 0, usingSpringWithDamping: 0.76,
                       initialSpringVelocity: 0.5, options: [.allowUserInteraction]) {
            self.dimView.alpha = 1
            self.pillContainer.alpha = 1
            self.pillContainer.transform = .identity
        }
        for (idx, btn) in reactionButtons.enumerated() {
            UIView.animate(withDuration: 0.36, delay: 0.025 * Double(idx),
                           usingSpringWithDamping: 0.64, initialSpringVelocity: 0.65,
                           options: [.allowUserInteraction]) {
                btn.transform = .identity
                btn.alpha = 1
            }
        }
    }

    func dismiss(animated: Bool) {
        guard !dismissing else { return }
        dismissing = true
        let finish = {
            self.removeFromSuperview()
            self.onDismiss?()
        }
        guard animated, !UIAccessibility.isReduceMotionEnabled else {
            finish()
            return
        }
        UIView.animate(withDuration: 0.16, delay: 0, options: [.curveEaseIn]) {
            self.dimView.alpha = 0
            self.pillContainer.alpha = 0
            self.pillContainer.transform = CGAffineTransform(scaleX: 0.82, y: 0.82)
        } completion: { _ in
            finish()
        }
    }

    @objc private func handleBackdropTap() {
        dismiss(animated: true)
    }

    @objc private func handleReactionTap(_ sender: UIButton) {
        let all = SMSTapbackReaction.allCases
        guard all.indices.contains(sender.tag) else { return }
        let chosen = all[sender.tag]
        onSelect?(chosen)
        dismiss(animated: true)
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
