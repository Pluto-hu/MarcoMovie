// Copyright (C) 2026 Pilipala. SPDX-License-Identifier: GPL-3.0-only
import MarcoIOSCore
import UIKit

/// A single login session attached to Software Update. Closing or refreshing
/// the sheet invalidates the previous poll before it can commit credentials.
@MainActor
final class UpdateDriveLoginViewController: UIViewController {
    struct Client {
        let start: @MainActor (String) async throws -> NetdiskQrSession
        let poll: @MainActor (NetdiskQrSession) async -> NetdiskPollResult
    }

    private let provider: NetdiskProvider
    private let guidance: String
    private var launchOnReady: Bool
    private let client: Client
    private let save: (String) throws -> Void
    private let onSuccess: () -> Void
    private var request: Task<Void, Never>?
    private let code = UIImageView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let hint = UILabel()
    private let openButton = UIButton(type: .system)
    private var session: NetdiskQrSession?

    init(provider: NetdiskProvider, client: Client, guidance: String, launchOnReady: Bool,
         save: @escaping (String) throws -> Void,
         onSuccess: @escaping () -> Void) {
        self.provider = provider
        self.guidance = guidance
        self.launchOnReady = launchOnReady
        self.client = client
        self.save = save
        self.onSuccess = onSuccess
        super.init(nibName: nil, bundle: nil)
        title = provider.displayName + "扫码登录"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
    deinit { request?.cancel() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.accessibilityIdentifier = "marco.update.login." + provider.rawValue
        view.backgroundColor = .systemBackground
        navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .close, target: self, action: #selector(closeLogin))
        navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .refresh, target: self, action: #selector(refreshCode))
        navigationItem.rightBarButtonItem?.accessibilityLabel = "刷新二维码"

        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        code.accessibilityIdentifier = "marco.update.qr"
        code.contentMode = .scaleAspectFit
        code.layer.magnificationFilter = .nearest
        code.layer.minificationFilter = .nearest
        code.backgroundColor = .white
        code.addSubview(spinner)
        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.color = .darkGray
        hint.font = .preferredFont(forTextStyle: .body)
        hint.adjustsFontForContentSizeCategory = true
        hint.textColor = .secondaryLabel
        hint.textAlignment = .center
        hint.numberOfLines = 0
        openButton.setTitle("打开" + provider.displayName + "授权", for: .normal)
        openButton.titleLabel?.font = .preferredFont(forTextStyle: .headline)
        openButton.addTarget(self, action: #selector(openDrive), for: .touchUpInside)
        let notice = UILabel()
        notice.accessibilityIdentifier = "marco.update.login.guidance"
        notice.font = .preferredFont(forTextStyle: .subheadline)
        notice.adjustsFontForContentSizeCategory = true
        notice.textColor = .label
        notice.numberOfLines = 0
        notice.textAlignment = .center
        notice.text = guidance
        let content = UIStackView(arrangedSubviews: [notice, code, hint, openButton])
        notice.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
        content.axis = .vertical
        content.alignment = .center
        content.spacing = 12
        content.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(content)
        let safe = view.safeAreaLayoutGuide
        let preferredWidth = code.widthAnchor.constraint(equalToConstant: 184)
        preferredWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: safe.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: safe.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 20),
            content.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -20),
            content.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16),
            content.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -16),
            content.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -40),
            code.widthAnchor.constraint(lessThanOrEqualTo: content.widthAnchor), preferredWidth,
            code.heightAnchor.constraint(equalTo: code.widthAnchor),
            spinner.centerXAnchor.constraint(equalTo: code.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: code.centerYAnchor),
            openButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
        ])
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if request == nil { refreshCode() }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        request?.cancel()
        request = nil
    }

    @objc private func closeLogin() {
        request?.cancel()
        dismiss(animated: true)
    }

    private func reset(_ text: String) {
        spinner.stopAnimating()
        hint.text = text
        session = nil
        code.image = nil
        openButton.isHidden = true
    }

    @objc private func refreshCode() {
        request?.cancel()
        reset("正在获取登录二维码…")
        spinner.startAnimating()
        let key = provider.rawValue
        request = Task { @MainActor [weak self, client] in
            do {
                let login = try await client.start(key)
                try Task.checkCancellation()
                guard login.driveKey == key, let qr = MarcoQrCodeGenerator.image(for: login.qrUrl) else {
                    self?.reset("二维码不可用，请点右上角刷新。")
                    return
                }
                self?.spinner.stopAnimating()
                self?.code.image = qr
                self?.session = login
                self?.openButton.isHidden = false
                let prompt = key == "quark" ? "请使用夸克 App 扫码确认登录" : "请使用百度网盘 App 扫码确认登录"
                self?.hint.text = prompt
                if self?.launchOnReady == true && UIApplication.shared.applicationState == .active {
                    self?.launchOnReady = false
                    self?.openDriveIfAvailable()
                }
                for _ in 0..<90 {
                    try await Task.sleep(nanoseconds: 2_000_000_000)
                    guard UIApplication.shared.applicationState == .active else { continue }
                    let result = await client.poll(login)
                    try Task.checkCancellation()
                    guard let self, self.viewIfLoaded?.window != nil, !self.isBeingDismissed,
                          self.navigationController?.isBeingDismissed != true else { return }
                    switch result.state {
                    case .waiting: self.hint.text = prompt
                    case .scanned: self.hint.text = "已扫码，请在网盘 App 内确认。"
                    case .error: self.hint.text = "暂时无法确认登录，正在重试…"
                    case .expired:
                        self.reset("二维码已失效，请点右上角刷新。")
                        return
                    case .confirmed:
                        let value = NetdiskSessionValidator.normalizeCredential(driveKey: key, rawCredential: result.credential)
                        guard NetdiskSessionValidator.isUsable(driveKey: key, credential: value) else {
                            self.reset("登录凭证无效，请刷新二维码后重试。")
                            return
                        }
                        do { try self.save(value) } catch {
                            self.reset("未能保存登录状态，请返回更新页重试。")
                            return
                        }
                        MarcoHaptics.success()
                        self.dismiss(animated: true, completion: self.onSuccess)
                        return
                    }
                }
                self?.reset("二维码已超时，请点右上角刷新。")
            } catch {
                guard !Task.isCancelled else { return }
                self?.reset("暂时无法获取二维码，请检查网络后点右上角刷新。")
            }
        }
    }

    @objc private func openDrive() { openDriveIfAvailable(manual: true) }

    private func openDriveIfAvailable(manual: Bool = false) {
        guard let session else { return }
        let links = NetdiskService.buildNativeAppDeepLinks(driveKey: provider.rawValue, qrContent: session.qrUrl,
                                                          isTablet: traitCollection.userInterfaceIdiom == .pad)
        let app = UIApplication.shared
        let urls = links.compactMap { URL(string: $0) }
        let available = urls.first { app.canOpenURL($0) && ($0.query != nil || manual) }
        guard let url = available ?? (manual ? urls.first : nil) else { return }
        app.open(url, options: [:]) { [weak self] opened in
            if !opened { self?.hint.text = "无法打开网盘 App，请使用另一台设备扫码。" }
        }
    }
}
