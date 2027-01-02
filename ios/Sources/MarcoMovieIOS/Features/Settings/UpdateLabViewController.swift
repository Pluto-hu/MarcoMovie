// Copyright (C) 2026 Pilipala. SPDX-License-Identifier: GPL-3.0-only
#if MARCO_OTA_TEST
import UIKit
import UniformTypeIdentifiers
import MarcoIOSCore

/// This screen never assigns an IPA to the installer or changes the app's public update channel.
final class UpdateLabViewController: MarcoBaseSettingsTableController, UIDocumentPickerDelegate {
    private var lab = try? UpdateLab()
    private var task: Task<Void, Never>?
    private var attempt = UUID()
    private var history = [String]()
    private var outcomes = [UpdateLab.Route:String]()
    private var titleText = "等待测试"
    private var resultColor = UIColor.label
    private var lastTime: TimeInterval = 0
    private var lastBytes: Int64 = 0
    private var transferText = ""
    private let icons = ["icloud.and.arrow.down", "bolt.fill", "arrow.triangle.branch",
                         "arrow.clockwise.circle"]
    private var logged: Bool {
        NetdiskSessionValidator.isUsable(driveKey: "quark", credential: store.storage.netdiskCredential(for: "quark"))
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if isMovingFromParent || isBeingDismissed { task?.cancel() }
    }
    deinit { task?.cancel() }

    override func numberOfSections(in tableView: UITableView) -> Int { 4 }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        [4, 1, UpdateLab.Route.allCases.count, 2][section]
    }
    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        ["测试准备", "本次结果", "真实下载", "本地检查"][section]
    }
    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch section {
        case 0: return "内置模拟只使用本机样本。真实下载和手动导入使用 0.9.4 正式包，只校验，不安装。"
        case 2: return "自动降级从赞助镜像切换到已登录的夸克。夸克转存至 /MarcoMovie更新测试，保留网盘文件。"
        case 3: return "可选。导入原始测试 ZIP 后，用其中的正式包再跑一遍模拟。\n" + (lab?.file ?? "")
        default: return nil
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt path: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        cell.backgroundColor = MarcoColors.cardSurface
        cell.textLabel?.font = .preferredFont(forTextStyle: .body)
        cell.textLabel?.numberOfLines = 0
        cell.detailTextLabel?.font = .preferredFont(forTextStyle: .footnote)
        cell.detailTextLabel?.numberOfLines = 0
        cell.detailTextLabel?.textColor = .secondaryLabel
        cell.accessibilityIdentifier = "marco.lab.\(path.section).\(path.row)"
        let row = path.row
        switch path.section {
        case 0 where row == 0:
            cell.imageView?.image = UIImage(systemName: "checkmark.seal")
            cell.textLabel?.text = "本机模拟全流程"
            cell.detailTextLabel?.text = "一键运行 5 项测试，无需选文件、登录或联网"
            cell.accessibilityIdentifier = "marco.lab.builtin"
        case 0:
            let row = path.row - 1
            cell.imageView?.image = UIImage(systemName: ["qrcode", "link", "key.fill"][row])
            cell.textLabel?.text = ["夸克网盘", "测试包分享链接", "赞助密钥"][row]
            cell.detailTextLabel?.text = [
                logged ? "已登录 · 轻点重新扫码" : "扫码登录",
                lab?.hasShare == true ? "已配置 · 轻点更换" : "填写含测试 ZIP 的夸克分享",
                DevicePasses.shared.currentSponsor != nil ? "本机验签通过" : "粘贴并验证"
            ][row]
            cell.accessoryType = .disclosureIndicator
        case 1:
            cell.selectionStyle = .none
            updateResult(cell)
        case 2:
            let route = UpdateLab.Route.allCases[row]
            cell.imageView?.image = UIImage(systemName: icons[row])
            cell.textLabel?.text = route.rawValue
            cell.detailTextLabel?.text = outcomes[route]
        default:
            cell.imageView?.image = UIImage(systemName: row == 0 ? "doc.zipper" : "trash")
            cell.textLabel?.text = row == 0 ? "导入 ZIP 运行模拟" : "清理测试缓存"
        }
        if task != nil && path.section != 1 {
            cell.isUserInteractionEnabled = false
            cell.contentView.alpha = 0.45
        }
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt path: IndexPath) {
        tableView.deselectRow(at: path, animated: true)
        guard task == nil else { return }
        switch (path.section, path.row) {
        case (0, 0): start(nil)
        case (0, 1):
            let service = store.netdiskService
            presentUpdateLogin(.quark, client: .init(
                start: { try await service.startQrSession(driveKey: $0) },
                poll: { await service.pollQrSession($0) }
            )) { [weak self] in self?.tableView.reloadData() }
        case (0, 2): editShare()
        case (0, 3): sponsorDialog()
        case (2, let row):
            let route = UpdateLab.Route.allCases[row]
            if route == .drive && !logged {
                showMessage(title: "请先登录夸克", message: "轻点「测试准备」里的夸克网盘扫码登录。")
            } else if route == .drive && lab?.hasShare != true {
                editShare()
            } else if (route == .sponsor || route == .resume) && DevicePasses.shared.currentSponsor == nil {
                sponsorDialog()
            } else if route == .automatic && (DevicePasses.shared.currentSponsor == nil || !logged || lab?.hasShare != true) {
                showMessage(title: "请先配置加速线路", message: "请填写赞助密钥，并登录夸克、填写测试包分享链接。")
            } else if route != .drive {
                let alert = UIAlertController(title: "连接赞助镜像", message: "将使用本机密钥发起真实请求，可能占用设备名额和下载次数。", preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "开始测试", style: .default) { [weak self] _ in self?.start(route) })
                alert.addAction(UIAlertAction(title: "取消", style: .cancel))
                present(alert, animated: true)
            } else { start(route) }
        case (3, 0):
            // Some container/file-provider combinations report ZIPs as generic data and
            // cannot grant in-place file access. Import a copy and validate its contents.
            let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.data], asCopy: true)
            picker.allowsMultipleSelection = false
            picker.delegate = self
            present(picker, animated: true)
        case (3, 1):
            do {
                try UpdateLab.clear()
                showMessage(title: "测试缓存已清理", message: "已保留正式安装包、网盘文件和登录信息。")
            } catch { showMessage(title: "清理失败", message: "请稍后重试。") }
        default: break
        }
    }

    private func editShare() {
        let archive = (lab?.file ?? "").replacingOccurrences(of: ".ipa", with: "-ota.zip")
        let alert = UIAlertController(title: "测试包分享链接", message: "使用另一个夸克账号分享以下文件，保留原文件名。\n\(archive)", preferredStyle: .alert)
        alert.addTextField { field in
            field.placeholder = "夸克分享链接"
            field.keyboardType = .URL
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
        }
        alert.addTextField { $0.placeholder = "提取码（可选）"; $0.isSecureTextEntry = true }
        alert.addAction(UIAlertAction(title: "保存", style: .default) { [weak self, weak alert] _ in
            guard let self, let fields = alert?.textFields else { return }
            do {
                let updated = try UpdateLab(share: fields[0].text ?? "", passcode: fields[1].text ?? "")
                guard updated.hasShare else { throw URLError(.badURL) }
                self.lab = updated
                self.tableView.reloadData()
            } catch { self.showMessage(title: "链接无效", message: "请仅粘贴夸克网盘的 HTTPS 分享链接。") }
        })
        if lab?.hasShare == true {
            alert.addAction(UIAlertAction(title: "清除链接", style: .destructive) { [weak self] _ in
                self?.lab = try? UpdateLab()
                self?.tableView.reloadData()
            })
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(alert, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first, url.isFileURL else {
            showMessage(title: "导入失败", message: "未收到本地文件，可直接使用本机模拟全流程。")
            return
        }
        start(nil, archive: url)
    }

    private func start(_ route: UpdateLab.Route?, archive: URL? = nil) {
        guard task == nil, let lab else { return }
        let id = UUID()
        attempt = id
        let service = store.appUpdateService
        let storage = store.storage
        let label = route?.rawValue ?? (archive == nil ? "本机模拟" : "导入包模拟")
        titleText = label + " · 进行中"
        resultColor = .label
        history.removeAll()
        lastTime = ProcessInfo.processInfo.systemUptime
        lastBytes = 0
        transferText = ""
        navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .cancel, target: self, action: #selector(stop))
        task = Task { [weak self] in
            do {
                let result: String
                if let route {
                    result = try await lab.run(route, service: service, storage: storage,
                        event: { [weak self] line in
                            Task { @MainActor [weak self] in self?.append(line, id: id) }
                        }, progress: { [weak self] sample in
                            Task { @MainActor [weak self] in self?.receive(sample, id: id) }
                        })
                } else {
                    let event: @Sendable (String) -> Void = { [weak self] line in
                        Task { @MainActor [weak self] in self?.append(line, id: id) }
                    }
                    if let archive {
                        let offline = try UpdateLab(share: "https://pan.quark.cn/s/offline")
                        try await offline.simulate(archive: archive, event: event)
                    } else {
                        try await UpdateLab.simulateBuiltIn(event: event)
                    }
                    result = label + " · 5 项通过"
                }
                try Task.checkCancellation()
                self?.finish(route, text: result, ok: true)
            } catch {
                let message: String
                if Task.isCancelled { message = "已取消" }
                else if let error = error as? URLError { message = "网络错误 \(error.errorCode)" }
                else if case MarcoError.invalidFormat(let reason) = error { message = reason }
                else if route == nil { message = "请检查文件是否已下载到本机、版本是否匹配，或选用内置模拟。" }
                else { message = "未完成，请检查上一步响应及账号状态" }
                self?.finish(route, text: label + " · " + message, ok: false)
            }
        }
        tableView.reloadData()
        tableView.scrollToRow(at: IndexPath(row: 0, section: 1), at: .middle, animated: false)
    }

    @objc private func stop() { task?.cancel() }

    private func append(_ text: String, id: UUID) {
        guard id == attempt else { return }
        history.append(text)
        if history.count > 12 { history.removeFirst() }
        refreshResult()
    }
    private func receive(_ sample: UpdateDownloadProgress, id: UUID) {
        guard id == attempt, task != nil else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let dt = now - lastTime
        guard dt > 0.35 || sample.isVerifyingSha256 else { return }
        let speed = Double(max(0, sample.bytesWritten - lastBytes)) / max(dt, 0.001) / 1_048_576
        transferText = String(format: "%.0f%% · %.1f MB · %.1f MB/s", (sample.fractionCompleted ?? 0) * 100,
                              Double(sample.bytesWritten) / 1_048_576, speed)
        lastTime = now
        lastBytes = sample.bytesWritten
        refreshResult()
    }
    private func updateResult(_ cell: UITableViewCell) {
        cell.textLabel?.text = titleText
        cell.textLabel?.textColor = resultColor
        cell.detailTextLabel?.text = (history + [transferText]).filter { !$0.isEmpty }.joined(separator: "\n")
    }
    private func refreshResult() {
        if let cell = tableView.cellForRow(at: IndexPath(row: 0, section: 1)) {
            updateResult(cell)
            UIView.performWithoutAnimation { tableView.performBatchUpdates(nil) }
        }
    }
    private func finish(_ route: UpdateLab.Route?, text: String, ok: Bool) {
        task = nil
        navigationItem.rightBarButtonItem = nil
        titleText = text
        resultColor = ok ? MarcoColors.success : MarcoColors.destructive
        if let route { outcomes[route] = text }
        transferText = ok ? (route == nil ? "本机模拟完成 · 未连接真实服务" : "文件大小和 SHA-256 一致 · 已清理本机测试文件") : ""
        tableView.reloadData()
    }
}
#endif
