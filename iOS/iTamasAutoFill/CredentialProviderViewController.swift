import UIKit
import AuthenticationServices

final class CredentialProviderViewController: ASCredentialProviderViewController {
    private var finishing = false
    private var services: [ASCredentialServiceIdentifier] = []
    private var showingList = false

    override func provideCredentialWithoutUserInteraction(for credentialRequest: any ASCredentialRequest) {
        provide(credentialRequest)
    }

    override func prepareInterfaceToProvideCredential(for credentialRequest: any ASCredentialRequest) {
        provide(credentialRequest)
    }

    private func provide(_ request: any ASCredentialRequest) {
        guard request.type == .oneTimeCode,
              let identity = request.credentialIdentity as? ASOneTimeCodeCredentialIdentity,
              let key = identity.recordIdentifier,
              let entry = OTPBridge.entries().first(where: { $0.key == key }),
              let host = entry.domain, host == identity.serviceIdentifier.identifier.lowercased()
        else { cancel(.credentialIdentityNotFound); return }
        finish(entry)
    }

    override func prepareOneTimeCodeCredentialList(for serviceIdentifiers: [ASCredentialServiceIdentifier]) {
        services = serviceIdentifiers
        showingList = true
        render()
    }

    private func matches(_ item: OTPBridge.Entry) -> Bool {
        guard let host = item.domain else { return true }
        return services.contains { service in
            let value = service.type == .URL ? URL(string: service.identifier)?.host : service.identifier
            return value?.lowercased() == host
        }
    }

    private func render() {
        view.backgroundColor = .systemBackground
        view.subviews.forEach { $0.removeFromSuperview() }
        let fa = Locale.preferredLanguages.first?.hasPrefix("fa") == true
        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        scroll.addSubview(stack)
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: safe.topAnchor), scroll.bottomAnchor.constraint(equalTo: safe.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: safe.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -16),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -16),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -32)
        ])
        let header = UILabel()
        header.font = .preferredFont(forTextStyle: .headline)
        header.numberOfLines = 0
        let entries = OTPBridge.entries().filter { matches($0) }
        header.text = entries.isEmpty ? (fa ? "کد فعالی در iTamas نیست" : "No recent iTamas codes")
            : (fa ? "کد تأیید را انتخاب کنید" : "Choose a verification code")
        stack.addArrangedSubview(header)
        for entry in entries {
            var config = UIButton.Configuration.tinted()
            config.title = entry.sender + "  ·  " + entry.code
            config.subtitle = [entry.domain, DateFormatter.localizedString(from: entry.date, dateStyle: .none, timeStyle: .medium)]
                .compactMap { $0 }.joined(separator: "  ·  ")
            let button = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in
                self?.finish(entry)
            })
            stack.addArrangedSubview(button)
        }
        let reload = UIButton(type: .system)
        reload.setTitle(fa ? "به‌روزرسانی" : "Refresh", for: .normal)
        reload.addAction(UIAction { [weak self] _ in self?.render() }, for: .touchUpInside)
        stack.addArrangedSubview(reload)
        let close = UIButton(type: .system)
        close.setTitle(fa ? "لغو" : "Cancel", for: .normal)
        close.addAction(UIAction { [weak self] _ in self?.cancel(.userCanceled) }, for: .touchUpInside)
        stack.addArrangedSubview(close)
    }

    private func finish(_ item: OTPBridge.Entry) {
        guard !finishing else { return }
        guard OTPBridge.entries().contains(item) else {
            if showingList { render() } else { cancel(.credentialIdentityNotFound) }
            return
        }
        finishing = true
        extensionContext.completeOneTimeCodeRequest(using: ASOneTimeCodeCredential(code: item.code)) { expired in
            OTPBridge.completed(item, expired: expired)
        }
    }

    private func cancel(_ reason: ASExtensionError.Code) {
        guard !finishing else { return }
        finishing = true
        extensionContext.cancelRequest(withError: NSError(domain: ASExtensionErrorDomain, code: reason.rawValue))
    }
}
