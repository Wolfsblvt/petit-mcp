import UIKit
import UniformTypeIdentifiers

/// The host already shows the selected pictures. Only report success once the journal can find the batch.
final class ShareViewController: UIViewController {
    private let message = UILabel()
    private let close = UIButton(type: .system)
    private var started = false
    private var saved = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        message.font = .preferredFont(forTextStyle: .headline)
        message.adjustsFontForContentSizeCategory = true
        message.numberOfLines = 0
        message.textAlignment = .center
        close.configuration = .filled()
        close.addTarget(self, action: #selector(finish), for: .touchUpInside)
        close.isHidden = true
        let stack = UIStackView(arrangedSubviews: [message, close])
        stack.axis = .vertical
        stack.spacing = 20
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor),
            stack.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor)
        ])
        preferredContentSize = CGSize(width: 360, height: 240)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !started else { return }
        started = true
        let items = extensionContext?.inputItems.compactMap { $0 as? NSExtensionItem } ?? []
        let pictures = items.flatMap { $0.attachments ?? [] }
            .filter { $0.hasItemConformingToTypeIdentifier(UTType.image.identifier) }
        isModalInPresentation = true
        Task {
            do {
                guard let inbox = SharedScreenshots.device, !pictures.isEmpty else { throw CocoaError(.fileNoSuchFile) }
                let staging = try inbox.begin()
                var accepted = 0
                do {
                    for (index, provider) in pictures.enumerated() {
                        message.text = "Keeping picture \(index + 1) of \(pictures.count)…"
                        let filename = provider.suggestedName
                        let copied = await withCheckedContinuation { (reply: CheckedContinuation<Bool, Never>) in
                            provider.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) { url, error in
                                do {
                                    guard let url else { throw error ?? CocoaError(.fileReadUnknown) }
                                    try inbox.copy(url, to: staging, index: index, suggestedName: filename)
                                    reply.resume(returning: true)
                                } catch { reply.resume(returning: false) }
                            }
                        }
                        if copied { accepted += 1 }
                    }
                    guard accepted > 0 else { throw CocoaError(.fileReadCorruptFile) }
                    try inbox.finish(staging)
                } catch {
                    try FileManager.default.removeItem(at: staging)
                    throw error
                }
                saved = true
                let receipt = accepted == pictures.count ? "Saved on this device."
                    : "Kept \(accepted) of \(pictures.count) pictures. Some couldn’t be opened."
                message.text = receipt + " Open Planet Journal to choose a destination."
            } catch {
                message.text = "Couldn’t keep these pictures. Try again or choose them inside Planet Journal."
            }
            close.setTitle(saved ? "Done" : "Close", for: .normal)
            close.isHidden = false
            isModalInPresentation = false
        }
    }

    @objc private func finish() {
        if saved { extensionContext?.completeRequest(returningItems: nil) }
        else { extensionContext?.cancelRequest(withError: CocoaError(.userCancelled)) }
    }
}
