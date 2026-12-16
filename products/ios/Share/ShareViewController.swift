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
                do {
                    for (index, provider) in pictures.enumerated() {
                        message.text = "Keeping picture \(index + 1) of \(pictures.count)…"
                        let filename = provider.suggestedName
                        try await withCheckedThrowingContinuation { (reply: CheckedContinuation<Void, Error>) in
                            provider.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) { url, error in
                                do {
                                    guard let url else { throw error ?? CocoaError(.fileReadUnknown) }
                                    try inbox.copy(url, to: staging, index: index, suggestedName: filename)
                                    reply.resume()
                                } catch { reply.resume(throwing: error) }
                            }
                        }
                    }
                    try inbox.finish(staging)
                } catch {
                    try FileManager.default.removeItem(at: staging)
                    throw error
                }
                saved = true
                message.text = "Saved on this device. Open Planet Journal to choose a planet and use your pictures."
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
