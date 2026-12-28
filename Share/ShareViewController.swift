// SPDX-License-Identifier: AGPL-3.0-or-later
import UIKit
import UniformTypeIdentifiers

/// Entry "CFDash" in the share menu of Google Maps and Apple Maps: hand over the link, done.
final class ShareViewController: UIViewController {
    private let label = UILabel()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor.black.withAlphaComponent(0.25)
        let card = UIVisualEffectView(effect: UIBlurEffect(style: .systemThickMaterial))
        card.layer.cornerRadius = 22
        card.clipsToBounds = true
        label.text = tr("Handing over route …")
        label.font = .preferredFont(forTextStyle: .headline)
        label.numberOfLines = 0
        label.textAlignment = .center
        for v in [card, label] { v.translatesAutoresizingMaskIntoConstraints = false }
        view.addSubview(card)
        card.contentView.addSubview(label)
        NSLayoutConstraint.activate([
            card.centerXAnchor.constraint(equalTo: view.centerXAnchor), card.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            card.widthAnchor.constraint(equalToConstant: 270),
            label.topAnchor.constraint(equalTo: card.contentView.topAnchor, constant: 26), label.bottomAnchor.constraint(equalTo: card.contentView.bottomAnchor, constant: -26),
            label.leadingAnchor.constraint(equalTo: card.contentView.leadingAnchor, constant: 20), label.trailingAnchor.constraint(equalTo: card.contentView.trailingAnchor, constant: -20),
        ])
        Task { await hand() }
    }

    private func hand() async {
        var parts: [String] = []
        for item in extensionContext?.inputItems as? [NSExtensionItem] ?? [] {
            for p in item.attachments ?? [] {
                if p.hasItemConformingToTypeIdentifier(UTType.url.identifier), let u = try? await p.loadItem(forTypeIdentifier: UTType.url.identifier) as? URL, !u.isFileURL {
                    parts.insert(u.absoluteString, at: 0)
                } else if p.hasItemConformingToTypeIdentifier(UTType.plainText.identifier), let t = try? await p.loadItem(forTypeIdentifier: UTType.plainText.identifier) as? String {
                    parts.append(t)
                }
            }
            if let t = item.attributedContentText?.string { parts.append(t) }
        }
        let text = parts.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return await close(tr("There is no link here.")) }
        Group.store.set(text, forKey: "sharedText")
        // If CFDash is already running it calculates in the background and Google Maps stays open.
        if Group.fresh("alive", within: 5) {
            Group.post(.shared)
            return await close(tr("Route goes to the display"))
        }
        openApp()
        await close(tr("Opening CFDash"))
    }

    private func close(_ message: String) async {
        label.text = message
        try? await Task.sleep(for: .milliseconds(900))
        extensionContext?.completeRequest(returningItems: nil)
    }

    private func openApp() {
        var r: UIResponder? = self
        while let next = r {
            if let app = next as? UIApplication {
                app.open(URL(string: "cfdash://shared")!)
                return
            }
            r = next.next
        }
    }
}
