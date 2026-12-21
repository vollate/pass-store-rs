import AuthenticationServices
import LocalAuthentication
import UIKit

final class CredentialProviderViewController: ASCredentialProviderViewController {
  private let navigationBar = UINavigationBar()
  private let searchBar = UISearchBar()
  private let tableView = UITableView(frame: .zero, style: .insetGrouped)
  private var candidates: [ParsAutofillIosCandidate] = []
  private var listState: ParsAutofillStoredState?
  private var services: [String] = []
  private var searchTask: Task<Void, Never>?
  private var emptyMessage: String?
  private var focusWhenVisible = false
  private var passphraseAttempts = 0
  private static let maxPassphraseAttempts = 3

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .systemGroupedBackground
    searchBar.delegate = self
    searchBar.searchBarStyle = .minimal
    searchBar.placeholder = NSLocalizedString("autofill_search_hint", comment: "Search field")
    searchBar.autocapitalizationType = .none
    searchBar.autocorrectionType = .no
    tableView.dataSource = self
    tableView.delegate = self
    tableView.keyboardDismissMode = .onDrag
    for item in [navigationBar, searchBar, tableView] {
      item.translatesAutoresizingMaskIntoConstraints = false
      item.isHidden = true
      view.addSubview(item)
      NSLayoutConstraint.activate([
        item.leadingAnchor.constraint(equalTo: view.leadingAnchor),
        item.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      ])
    }
    NSLayoutConstraint.activate([
      navigationBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      searchBar.topAnchor.constraint(equalTo: navigationBar.bottomAnchor),
      tableView.topAnchor.constraint(equalTo: searchBar.bottomAnchor),
      tableView.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
    ])
  }

  override func prepareCredentialList(for serviceIdentifiers: [ASCredentialServiceIdentifier]) {
    guard let state = ParsAutofillSharedState.loadState(),
      state.storeRoot != nil, FileManager.default.fileExists(atPath: state.indexPath)
    else {
      cancel(code: .credentialIdentityNotFound)
      return
    }
    loadViewIfNeeded()
    listState = state
    services = serviceIdentifiers.map(\.identifier)
    let item = UINavigationItem(title: NSLocalizedString("autofill_search_title", comment: "Picker title"))
    if let target = serviceIdentifiers.first {
      let host = target.type == .URL ? URLComponents(string: target.identifier)?.host : target.identifier
      if let host, !host.isEmpty {
        item.title = String(format: NSLocalizedString("autofill_fill_for", comment: "Destination host"), host)
      }
    }
    item.rightBarButtonItem = UIBarButtonItem(
      title: NSLocalizedString("autofill_cancel", comment: "Dismisses the picker"),
      style: .plain, target: self, action: #selector(cancelSelection))
    navigationBar.items = [item]
    navigationBar.isHidden = false
    searchBar.isHidden = false
    tableView.isHidden = false
    searchBar.text = ""
    search("")
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    if focusWhenVisible {
      focusWhenVisible = false
      searchBar.becomeFirstResponder()
    }
  }

  @objc private func cancelSelection() {
    cancel(code: .userCanceled)
  }

  override func provideCredentialWithoutUserInteraction(
    for credentialIdentity: ASPasswordCredentialIdentity
  ) {
    cancel(code: .userInteractionRequired)
  }

  override func prepareInterfaceToProvideCredential(
    for credentialIdentity: ASPasswordCredentialIdentity
  ) {
    guard let identifier = credentialIdentity.recordIdentifier,
      let parsed = ParsAutofillSharedState.parseRecordIdentifier(identifier)
    else {
      cancel(code: .credentialIdentityNotFound)
      return
    }
    authenticateAndComplete(path: parsed.path, generation: parsed.generation)
  }

  private func search(_ text: String) {
    guard let state = listState, let generation = state.generation else { return }
    let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let targets = services
    searchTask?.cancel()
    focusWhenVisible = false
    emptyMessage = nil
    candidates = []
    tableView.reloadData()

    searchTask = Task { [weak self] in
      if !query.isEmpty { try? await Task.sleep(nanoseconds: 180_000_000) }
      guard !Task.isCancelled else { return }
      let results = await Task.detached {
        ParsAutofillSharedState.performIfCurrent(
          generation: generation,
          load: { ParsAutofillSharedState.loadState() },
          operation: {
            ParsAutofillNative.listCandidates(
              indexPath: state.indexPath, services: targets, search: query)
          })
      }.value
      guard let self, !Task.isCancelled else { return }
      guard let results, ParsAutofillSharedState.samePublication(state, ParsAutofillSharedState.loadState()) else {
        self.cancel(code: .credentialIdentityNotFound)
        return
      }
      self.candidates = results
      if results.isEmpty {
        self.emptyMessage = NSLocalizedString("autofill_no_matches", comment: "Empty password list")
        if query.isEmpty {
          if self.view.window == nil {
            self.focusWhenVisible = true
          } else {
            self.searchBar.becomeFirstResponder()
          }
        }
      }
      self.tableView.reloadData()
    }
  }

  /// Autofill is not the app lock: it never asks for the Pars gesture or the
  /// device passcode. Biometrics only release the stored PGP passphrase when
  /// biometric unlock is enabled, as in the app; otherwise the passphrase is typed.
  private func authenticateAndComplete(path: String, generation: String) {
    guard ParsAutofillSharedState.loadState()?.generation == generation else {
      cancel(code: .credentialIdentityNotFound)
      return
    }
    let context = LAContext()
    context.localizedFallbackTitle = NSLocalizedString(
      "autofill_biometric_use_passphrase", comment: "Switches from biometrics to typing")
    var error: NSError?
    guard ParsAutofillSharedState.loadPassphrase() != nil,
      context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
    else {
      promptForPassphrase(path: path, generation: generation, rejected: false)
      return
    }
    context.evaluatePolicy(
      .deviceOwnerAuthenticationWithBiometrics,
      localizedReason: NSLocalizedString(
        "autofill_authentication_reason",
        comment: "Reason shown before filling the selected password")
    ) { [weak self] success, error in
      DispatchQueue.main.async {
        guard let self else { return }
        if success {
          self.complete(path: path, generation: generation, useStoredPassphrase: true)
          return
        }
        switch (error as? LAError)?.code {
        case .userCancel, .systemCancel, .appCancel:
          self.cancel(code: .userCanceled)
        default:
          self.promptForPassphrase(path: path, generation: generation, rejected: false)
        }
      }
    }
  }

  private func complete(
    path: String,
    generation: String,
    passphrase: String? = nil,
    useStoredPassphrase: Bool = false
  ) {
    let resolution: ParsAutofillIosResolution? = ParsAutofillSharedState.performIfCurrent(
      generation: generation,
      load: { ParsAutofillSharedState.loadState() },
      operation: {
        guard let state = ParsAutofillSharedState.loadState(), let root = state.storeRoot else {
          return nil
        }
        return ParsAutofillNative.resolveCredential(
          configPath: state.configPath,
          indexPath: state.indexPath,
          root: root,
          path: path,
          passphrase: useStoredPassphrase ? ParsAutofillSharedState.loadPassphrase() : passphrase)
      })
    guard let resolution else {
      cancel(code: .credentialIdentityNotFound)
      return
    }
    switch resolution {
    case .resolved(let credential):
      deliver(credential: credential, generation: generation)
    case .passphraseRequired:
      promptForPassphrase(path: path, generation: generation, rejected: passphrase != nil)
    case .unavailable:
      cancel(code: .credentialIdentityNotFound)
    }
  }

  /// Mirrors the Vault's passphrase step: title, entry path, one field. Input is
  /// used for this single decryption and never persisted.
  private func promptForPassphrase(path: String, generation: String, rejected: Bool) {
    guard passphraseAttempts < Self.maxPassphraseAttempts else {
      cancel(code: .failed)
      return
    }
    passphraseAttempts += 1
    let message =
      rejected
      ? "\(path)\n\n" + NSLocalizedString(
        "autofill_passphrase_rejected", comment: "Shown after a passphrase failed to decrypt")
      : path
    let alert = UIAlertController(
      title: NSLocalizedString(
        "autofill_passphrase_title", comment: "Title of the PGP passphrase prompt"),
      message: message,
      preferredStyle: .alert)
    alert.addTextField { field in
      field.isSecureTextEntry = true
      field.textContentType = .password
      field.placeholder = NSLocalizedString(
        "autofill_passphrase_hint", comment: "Placeholder of the PGP passphrase field")
    }
    alert.addAction(
      UIAlertAction(
        title: NSLocalizedString("autofill_cancel", comment: "Dismisses the passphrase prompt"),
        style: .cancel
      ) { [weak self] _ in
        self?.cancel(code: .userCanceled)
      })
    alert.addAction(
      UIAlertAction(
        title: NSLocalizedString("autofill_passphrase_unlock", comment: "Confirms the passphrase"),
        style: .default
      ) { [weak self] _ in
        self?.complete(
          path: path,
          generation: generation,
          passphrase: alert.textFields?.first?.text ?? "")
      })
    present(alert, animated: true)
  }

  private func deliver(credential: ParsAutofillIosCredential, generation: String) {
    let passwordCredential = ASPasswordCredential(
      user: credential.username,
      password: credential.password)
    let _: Bool? = ParsAutofillSharedState.performIfCurrent(
      generation: generation,
      load: { ParsAutofillSharedState.loadState() },
      operation: {
        guard let state = ParsAutofillSharedState.loadState() else { return nil }
        return ParsAutofillNative.recordCompletion(
          indexPath: state.indexPath,
          path: credential.path) ? true : nil
      })
    guard ParsAutofillSharedState.loadState()?.generation == generation else {
      cancel(code: .credentialIdentityNotFound)
      return
    }
    extensionContext.completeRequest(
      withSelectedCredential: passwordCredential,
      completionHandler: nil)
  }

  private func cancel(code: ASExtensionError.Code) {
    searchTask?.cancel()
    extensionContext.cancelRequest(
      withError: NSError(
        domain: ASExtensionErrorDomain,
        code: code.rawValue))
  }
}

extension CredentialProviderViewController: UISearchBarDelegate {
  func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
    search(searchText)
  }

  func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
    searchBar.resignFirstResponder()
  }
}

extension CredentialProviderViewController: UITableViewDataSource, UITableViewDelegate {
  func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
    emptyMessage
  }

  func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
    candidates.count
  }

  func tableView(
    _ tableView: UITableView,
    cellForRowAt indexPath: IndexPath
  ) -> UITableViewCell {
    let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
    let candidate = candidates[indexPath.row]
    var content = cell.defaultContentConfiguration()
    content.text = candidate.path
    content.secondaryText = candidate.username
    cell.contentConfiguration = content
    cell.accessoryType = .disclosureIndicator
    return cell
  }

  func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    tableView.deselectRow(at: indexPath, animated: true)
    guard candidates.indices.contains(indexPath.row) else { return }
    let path = candidates[indexPath.row].path
    guard let state = listState, let generation = state.generation,
      ParsAutofillSharedState.samePublication(state, ParsAutofillSharedState.loadState())
    else {
      cancel(code: .credentialIdentityNotFound)
      return
    }
    searchTask?.cancel()
    view.endEditing(true)
    tableView.allowsSelection = false
    searchBar.isUserInteractionEnabled = false
    authenticateAndComplete(path: path, generation: generation)
  }
}
