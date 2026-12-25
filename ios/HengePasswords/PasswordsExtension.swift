// SPDX-License-Identifier: GPL-2.0-or-later
import AuthenticationServices
import UIKit

/// What makes iOS offer Zereth where the Passwords app exports its passwords (Export Data to Another App): only an app
/// with a credential provider that says it supports Credential Exchange is listed there. The passwords themselves come
/// to the app (BureauPasswords), which fills them in the desk's pages. This has none to give to other apps: turned on
/// in Settings › AutoFill & Passwords, it says so.
final class PasswordsExtension: ASCredentialProviderViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        let label = UILabel()
        label.text = "Zereth fills passwords in the pages of its own desk. In other apps, use Apple’s Passwords."
        label.numberOfLines = 0
        label.textAlignment = .center
        label.font = .preferredFont(forTextStyle: .body)
        let button = UIButton(configuration: .borderedProminent(), primaryAction: UIAction(title: "OK") { [weak self] _ in
            self?.cancel(.userCanceled)
        })
        let stack = UIStackView(arrangedSubviews: [label, button])
        stack.axis = .vertical
        stack.spacing = 20
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            stack.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor, constant: -12),
        ])
    }

    override func prepareCredentialList(for serviceIdentifiers: [ASCredentialServiceIdentifier]) {}

    override func provideCredentialWithoutUserInteraction(for credentialRequest: any ASCredentialRequest) {
        cancel(.credentialIdentityNotFound)
    }

    override func prepareInterfaceToProvideCredential(for credentialRequest: any ASCredentialRequest) {}

    private func cancel(_ code: ASExtensionError.Code) {
        extensionContext.cancelRequest(withError: ASExtensionError(code))
    }
}
