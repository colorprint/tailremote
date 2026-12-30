import AppKit
import CoreImage.CIFilterBuiltins
import QuartzCore

// MARK: - QR Code Generator

enum QRCodeImage {
    private static let context = CIContext()

    static func make(from string: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = string.data(using: .utf8)!
        filter.correctionLevel = "L"
        guard let output = filter.outputImage else { return nil }
        let extent = output.extent.integral
        let n = Int(extent.width)
        guard n >= 21, n == Int(extent.height) else { return nil }

        // Render 1-pixel-per-module bitmap (top-down RGBA8) to read module matrix.
        var pixels = [UInt8](repeating: 255, count: n * n * 4)
        context.render(
            output,
            toBitmap: &pixels,
            rowBytes: n * 4,
            bounds: extent,
            format: .RGBA8,
            colorSpace: CGColorSpaceCreateDeviceRGB()
        )

        // Crop CoreImage's outer quiet zone to the active QR module bounds.
        var minX = n, maxX = -1, minY = n, maxY = -1
        for y in 0..<n {
            for x in 0..<n where pixels[(y * n + x) * 4] < 128 {
                if x < minX { minX = x }
                if x > maxX { maxX = x }
                if y < minY { minY = y }
                if y > maxY { maxY = y }
            }
        }
        let q = maxX - minX + 1
        guard q >= 21, q == (maxY - minY + 1) else { return nil }

        let canvasSize: CGFloat = 352 // 4x of 88pt
        let m = canvasSize / CGFloat(q)
        guard let cgCtx = CGContext(
            data: nil,
            width: Int(canvasSize),
            height: Int(canvasSize),
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        cgCtx.setAllowsAntialiasing(true)
        cgCtx.setShouldAntialias(true)
        let fg = CGColor(srgbRed: 0.11, green: 0.11, blue: 0.13, alpha: 1.0)
        cgCtx.setFillColor(fg)
        cgCtx.setStrokeColor(fg)

        // CIContext.render writes top-down (y=0 is top row).
        // After cropping to [minX...maxX, minY...maxY], the three 7x7 finder patterns
        // sit at top-left (0,0), top-right (q-7,0), and bottom-left (0,q-7).
        func isFinder(_ x: Int, _ y: Int) -> Bool {
            (x < 7 && y < 7) || (x >= q - 7 && y < 7) || (x < 7 && y >= q - 7)
        }

        // Draw non-finder modules cleanly (CGContext is bottom-up, so flip Y).
        let overlap: CGFloat = 0.25
        for y in 0..<q {
            for x in 0..<q {
                if isFinder(x, y) { continue }
                let sx = minX + x
                let sy = minY + y
                if pixels[(sy * n + sx) * 4] < 128 {
                    let rect = CGRect(
                        x: CGFloat(x) * m - overlap * 0.5,
                        y: CGFloat(q - 1 - y) * m - overlap * 0.5,
                        width: m + overlap,
                        height: m + overlap
                    )
                    cgCtx.fill(rect)
                }
            }
        }

        // Draw the three 7x7 finder patterns with only the outer-facing corner rounded.
        enum OuterCorner { case topLeft, topRight, bottomLeft }
        func oneCornerPath(_ r: CGRect, corner: OuterCorner, radius: CGFloat) -> CGPath {
            let p = CGMutablePath()
            let tl: CGFloat = corner == .topLeft ? radius : 0
            let tr: CGFloat = corner == .topRight ? radius : 0
            let bl: CGFloat = corner == .bottomLeft ? radius : 0
            p.move(to: CGPoint(x: r.minX + tl, y: r.maxY))
            p.addArc(tangent1End: CGPoint(x: r.maxX, y: r.maxY), tangent2End: CGPoint(x: r.maxX, y: r.minY), radius: tr)
            p.addArc(tangent1End: CGPoint(x: r.maxX, y: r.minY), tangent2End: CGPoint(x: r.minX, y: r.minY), radius: 0)
            p.addArc(tangent1End: CGPoint(x: r.minX, y: r.minY), tangent2End: CGPoint(x: r.minX, y: r.maxY), radius: bl)
            p.addArc(tangent1End: CGPoint(x: r.minX, y: r.maxY), tangent2End: CGPoint(x: r.maxX, y: r.maxY), radius: tl)
            p.closeSubpath()
            return p
        }

        let finders: [(Int, Int, OuterCorner)] = [
            (0, 0, .topLeft),
            (q - 7, 0, .topRight),
            (0, q - 7, .bottomLeft),
        ]
        cgCtx.setLineJoin(.miter)
        for (fx, fy, corner) in finders {
            let bx = CGFloat(fx) * m
            let by = CGFloat(q - fy - 7) * m
            let ringRect = CGRect(x: bx + 0.5 * m, y: by + 0.5 * m, width: 6 * m, height: 6 * m)
            cgCtx.setLineWidth(m)
            cgCtx.addPath(oneCornerPath(ringRect, corner: corner, radius: 2.0 * m))
            cgCtx.strokePath()

            let coreRect = CGRect(x: bx + 2 * m, y: by + 2 * m, width: 3 * m, height: 3 * m)
            cgCtx.addPath(oneCornerPath(coreRect, corner: corner, radius: 1.0 * m))
            cgCtx.fillPath()
        }

        guard let cg = cgCtx.makeImage() else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: canvasSize, height: canvasSize))
    }

    @MainActor
    static func makeCrispView(image: NSImage? = nil) -> NSView {
        let view = NSView()
        view.wantsLayer = true
        view.translatesAutoresizingMaskIntoConstraints = false
        view.layer?.magnificationFilter = .linear
        view.layer?.minificationFilter = .trilinear
        view.layer?.contentsGravity = .resizeAspect
        setCrispImage(image, on: view)
        return view
    }

    @MainActor
    static func setCrispImage(_ image: NSImage?, on view: NSView) {
        view.layer?.contents = image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }
}

@MainActor
private struct QRCodeBadge {
    static let badgeSize: CGFloat = 88

    let view = ThemedView()
    private let qrView = QRCodeImage.makeCrispView()
    private var currentURL: String?

    init() {
        view.pinSize(width: Self.badgeSize, height: Self.badgeSize)
        view.layer?.cornerRadius = 8
        view.layer?.cornerCurve = .continuous
        view.addSubview(qrView)
        qrView.pinCenter(in: view)
        let qrWidth = qrView.widthAnchor.constraint(equalToConstant: Self.badgeSize)
        let qrHeight = qrView.heightAnchor.constraint(equalToConstant: Self.badgeSize)
        NSLayoutConstraint.activate([qrWidth, qrHeight])
        view.onAppearance = { container, dark in
            container.layer?.backgroundColor = dark ? NSColor.white.cgColor : nil
            let size: CGFloat = dark ? (Self.badgeSize - 8) : Self.badgeSize
            qrWidth.constant = size
            qrHeight.constant = size
        }
    }

    mutating func update(url: String?) {
        if let url {
            if url != currentURL {
                currentURL = url
                let image = QRCodeImage.make(from: url)
                QRCodeImage.setCrispImage(image, on: qrView)
                view.isHidden = (image == nil)
            }
        } else {
            currentURL = nil
            QRCodeImage.setCrispImage(nil, on: qrView)
            view.isHidden = true
        }
    }
}

@MainActor
private func configureShareCopyButton(_ button: ModernButton, copied: Bool, lang: AppLanguage) {
    button.variant = copied ? .success : .primary
    button.setStableWidth(
        forTitles: [lang.t("share.copyLink"), lang.t("share.copied")],
        leadingSymbols: ["link", "checkmark"]
    )
    button.configure(
        title: copied ? lang.t("share.copied") : lang.t("share.copyLink"),
        leadingSymbol: copied ? "checkmark" : "link"
    )
}

@MainActor
func configureAICopyButton(_ button: ModernButton, copied: Bool, lang: AppLanguage) {
    button.variant = copied ? .success : .secondary
    button.configure(
        title: copied ? lang.t("ai.copied") : lang.t("ai.copy"),
        leadingSymbol: copied ? "checkmark" : "doc.on.doc"
    )
}

// MARK: - Port Editor Popover

final class PortEditorViewController: NSViewController {
    private let initialPort: UInt16
    private let onApplyPort: (UInt16, @escaping @MainActor (String?) -> Void) -> Void
    private let onDismiss: () -> Void

    private let titleLabel = HubTheme.makeLabel("", size: 12.5, weight: .semibold)
    private let textField = NSTextField()
    private let applyButton = ModernButton(variant: .primary, compact: true)
    private let footnoteLabel = HubTheme.makeLabel("", size: 11, color: .secondaryLabelColor, singleLine: false)
    private var isApplying = false
    private var applyGen: UInt64 = 0

    init(
        initialPort: UInt16,
        onApplyPort: @escaping (UInt16, @escaping @MainActor (String?) -> Void) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.initialPort = initialPort
        self.onApplyPort = onApplyPort
        self.onDismiss = onDismiss
        super.init(nibName: nil, bundle: nil)
    }

    required convenience init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let lang = AppLanguage.shared
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.stringValue = lang.t("direct.portTitle")

        textField.translatesAutoresizingMaskIntoConstraints = false
        textField.bezelStyle = .roundedBezel
        textField.font = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)
        textField.placeholderString = "7444"
        textField.stringValue = String(initialPort)
        textField.target = self
        textField.action = #selector(submitDraftAction(_:))
        (textField.cell as? NSTextFieldCell)?.sendsActionOnEndEditing = false
        textField.pinSize(width: 96)

        applyButton.configure(title: lang.t("direct.portApply"))
        applyButton.onClick = { [weak self] in self?.submitDraft() }

        let inputRow = HubTheme.makeStack([textField, applyButton], orientation: .horizontal, alignment: .centerY, spacing: 8)
        footnoteLabel.stringValue = lang.t("direct.portHint")
        footnoteLabel.preferredMaxLayoutWidth = 196

        let stack = HubTheme.makeStack([titleLabel, inputRow, footnoteLabel], orientation: .vertical, alignment: .leading, spacing: 10)
        container.addSubview(stack)
        container.pinSize(width: 224)
        stack.pinEdges(to: container, inset: 14)

        self.view = container
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        applyGen &+= 1
    }

    func setError(_ message: String?) {
        if let message {
            footnoteLabel.stringValue = message
            footnoteLabel.textColor = .systemOrange
        } else {
            footnoteLabel.stringValue = AppLanguage.shared.t("direct.portHint")
            footnoteLabel.textColor = .secondaryLabelColor
        }
    }

    @objc private func submitDraftAction(_ sender: Any?) {
        submitDraft()
    }

    private func submitDraft() {
        guard !isApplying else { return }
        let lang = AppLanguage.shared
        let trimmed = textField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let num = Int(trimmed), (1024...65535).contains(num),
              num != Int(TSAccess.localPort), num != TSAccess.remotePort else {
            setError(lang.t("direct.portInvalid"))
            return
        }
        isApplying = true
        applyButton.isEnabled = false
        applyGen &+= 1
        let gen = applyGen
        onApplyPort(UInt16(num)) { [weak self] err in
            guard let self else { return }
            self.isApplying = false
            self.applyButton.isEnabled = true
            guard self.applyGen == gen, self.isViewLoaded, self.view.window != nil else { return }
            if let err {
                self.setError(err)
            } else {
                self.setError(nil)
                self.onDismiss()
            }
        }
    }
}

// MARK: - Access Code Editor Popover

final class AccessCodeEditorViewController: NSViewController {
    private let initialCode: String
    private let onRequestSetCode: (String) -> Void
    private let onRequestRotateCode: () -> Void
    private let onDismiss: () -> Void

    private let titleLabel = HubTheme.makeLabel("", size: 12.5, weight: .semibold)
    private let textField = NSTextField()
    private let applyButton = ModernButton(variant: .primary, compact: true)
    private let footnoteLabel = HubTheme.makeLabel("", size: 11, color: .secondaryLabelColor, singleLine: false)
    private let generateButton = ModernButton(variant: .secondary, compact: true)

    init(
        initialCode: String,
        onRequestSetCode: @escaping (String) -> Void,
        onRequestRotateCode: @escaping () -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.initialCode = initialCode
        self.onRequestSetCode = onRequestSetCode
        self.onRequestRotateCode = onRequestRotateCode
        self.onDismiss = onDismiss
        super.init(nibName: nil, bundle: nil)
    }

    required convenience init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let lang = AppLanguage.shared
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.stringValue = lang.t("tsAuth.popoverTitle")

        textField.translatesAutoresizingMaskIntoConstraints = false
        textField.bezelStyle = .roundedBezel
        textField.font = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)
        textField.placeholderString = "482910"
        textField.stringValue = initialCode
        textField.target = self
        textField.action = #selector(submitDraftAction(_:))
        (textField.cell as? NSTextFieldCell)?.sendsActionOnEndEditing = false
        textField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        textField.widthAnchor.constraint(greaterThanOrEqualToConstant: 110).isActive = true

        applyButton.setContentHuggingPriority(.required, for: .horizontal)
        applyButton.configure(title: lang.t("direct.portApply"))
        applyButton.onClick = { [weak self] in self?.submitDraft() }

        let inputRow = HubTheme.makeStack([textField, applyButton], orientation: .horizontal, alignment: .centerY, spacing: 8)
        footnoteLabel.stringValue = lang.t("tsAuth.popoverHint")
        footnoteLabel.preferredMaxLayoutWidth = 212

        generateButton.configure(title: lang.t("tsAuth.generateBtn"))
        generateButton.onClick = { [weak self] in
            guard let self else { return }
            let rotate = self.onRequestRotateCode
            self.onDismiss()
            DispatchQueue.main.async { rotate() }
        }

        let stack = HubTheme.makeStack(
            [titleLabel, inputRow, footnoteLabel, HubTheme.makeDivider(alpha: 0.45), generateButton],
            orientation: .vertical,
            alignment: .width,
            spacing: 10
        )
        container.addSubview(stack)
        container.pinSize(width: 240)
        stack.pinEdges(to: container, inset: 14)

        self.view = container
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        textField.selectText(nil)
    }

    private func setError(_ message: String?) {
        if let message {
            footnoteLabel.stringValue = message
            footnoteLabel.textColor = .systemOrange
        } else {
            footnoteLabel.stringValue = AppLanguage.shared.t("tsAuth.popoverHint")
            footnoteLabel.textColor = .secondaryLabelColor
        }
    }

    @objc private func submitDraftAction(_ sender: Any?) {
        submitDraft()
    }

    private func submitDraft() {
        guard let normalized = DirectNetworkConfig.normalizedCustomToken(textField.stringValue) else {
            setError(AppLanguage.shared.t("tsAuth.invalidCode"))
            return
        }
        if normalized == initialCode {
            onDismiss()
            return
        }
        let setCode = onRequestSetCode
        onDismiss()
        DispatchQueue.main.async { setCode(normalized) }
    }
}

// MARK: - Tailscale Share Card

@MainActor
final class TailscaleShareCard: NSObject {
    let view = NSView()
    var onCopyLink: (() -> Void)? {
        get { copyButton.onClick }
        set { copyButton.onClick = newValue }
    }
    var onCopyErrorForAI: (() -> Void)? {
        get { aiCopyButton.onClick }
        set { aiCopyButton.onClick = newValue }
    }
    var onToggleTailscaleAuth: ((Bool) -> Void)?
    var onCopyAccessCode: (() -> Void)?
    var onSetAccessCode: ((String) -> Void)?
    var onRotateAccessCode: (() -> Void)?

    private let deviceNameLabel = HubTheme.makeLabel("", size: 15, weight: .semibold)
    private let subtitleLabel = InlineLinkLabel(size: 12.5)
    private let tailscaleActionButton = ModernButton(variant: .secondary, compact: true)
    private let aiCopyButton = ModernButton(variant: .secondary, compact: true, title: AppLanguage.shared.t("ai.copy"))
    private let copyButton = ModernButton(variant: .primary, compact: false)
    private let accessCheckbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let codePill = HubActionControl()
    private let codeLabel = HubTheme.makeLabel("", size: 12, weight: .medium, monospaced: true)
    private let rotateCodeButton = ModernButton(variant: .icon, compact: true, leadingSymbol: "ellipsis")
    private var qrBadge = QRCodeBadge()
    private var codeCopiedState = false
    private var currentToken = ""
    private var codePopover: NSPopover?

    override init() {
        super.init()
        let iconBadge = IconBadge(
            size: 40,
            cornerRadius: 11,
            symbol: HostController.localDeviceType == "desktop" ? "desktopcomputer" : "laptopcomputer",
            symbolSize: 18,
            symbolWeight: .medium,
            tone: .accent
        )
        view.translatesAutoresizingMaskIntoConstraints = false
        deviceNameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let titleStack = HubTheme.makeStack([deviceNameLabel, subtitleLabel], orientation: .vertical, alignment: .leading, spacing: 2)
        let headerRow = HubTheme.makeStack([iconBadge.view, titleStack], orientation: .horizontal, alignment: .centerY, spacing: 12)

        aiCopyButton.isHidden = true

        let leftStack = HubTheme.makeStack([headerRow, tailscaleActionButton, aiCopyButton, copyButton], orientation: .vertical, alignment: .leading, spacing: 12)
        let spacer = HubTheme.makeSpacer(minWidth: 8, priority: .init(1))
        let mainRow = HubTheme.makeStack([leftStack, spacer, qrBadge.view], orientation: .horizontal, alignment: .centerY, spacing: 14)

        accessCheckbox.translatesAutoresizingMaskIntoConstraints = false
        accessCheckbox.target = self
        accessCheckbox.action = #selector(accessToggled(_:))
        accessCheckbox.setContentHuggingPriority(.required, for: .horizontal)

        codePill.wantsLayer = true
        codePill.translatesAutoresizingMaskIntoConstraints = false
        codePill.tracksHover = true
        codePill.layer?.cornerRadius = 8
        codePill.layer?.cornerCurve = .continuous
        codePill.layer?.borderWidth = 1
        codePill.focusRingCornerRadius = 8
        codeLabel.alignment = .center
        codeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        codePill.addSubview(codeLabel)
        codeLabel.pinEdges(to: codePill, horizontal: 10, vertical: 0)
        codePill.pinSize(width: 92, height: 28)
        codePill.onAppearance = { [weak self] ctrl, dark, hovering in
            guard let layer = ctrl.layer else { return }
            if self?.codeCopiedState == true {
                layer.backgroundColor = NSColor.systemGreen.withAlphaComponent(dark ? 0.24 : 0.14).cgColor
                layer.borderColor = NSColor.systemGreen.withAlphaComponent(0.65).cgColor
            } else if dark {
                layer.backgroundColor = NSColor.white.withAlphaComponent(hovering ? 0.12 : 0.07).cgColor
                layer.borderColor = NSColor.white.withAlphaComponent(hovering ? 0.24 : 0.14).cgColor
            } else {
                layer.backgroundColor = NSColor.labelColor.withAlphaComponent(hovering ? 0.09 : 0.05).cgColor
                layer.borderColor = NSColor.labelColor.withAlphaComponent(hovering ? 0.20 : 0.12).cgColor
            }
        }
        codePill.onClick = { [weak self] in self?.onCopyAccessCode?() }

        rotateCodeButton.setContentHuggingPriority(.required, for: .horizontal)
        rotateCodeButton.onClick = { [weak self] in self?.toggleCodePopover() }

        let accessRow = HubTheme.makeStack(
            [accessCheckbox, HubTheme.makeSpacer(minWidth: 8, priority: .init(1)), codePill, rotateCodeButton],
            orientation: .horizontal,
            alignment: .centerY,
            spacing: 6
        )

        let rootStack = HubTheme.makeStack(
            [mainRow, HubTheme.makeDivider(alpha: 0.45), accessRow],
            orientation: .vertical,
            alignment: .width,
            spacing: 12
        )
        view.addSubview(rootStack)
        rootStack.pinEdges(to: view)
    }

    @objc private func accessToggled(_ sender: NSButton) {
        onToggleTailscaleAuth?(sender.state == .on)
    }

    func update(state: HubState, lang: AppLanguage) {
        let httpsRequired = state.networkError?.contains("login.tailscale.com/admin/dns") == true
        let notInstalled = state.networkError == TSAccess.AccessError.notInstalled.errorDescription
        let showAI = state.networkError.map { !AITroubleshoot.isSimpleTailscalePrerequisite($0) } ?? false

        deviceNameLabel.stringValue = state.deviceName
        if let error = state.networkError {
            let tunRequired = error == TSAccess.AccessError.tunRequired.errorDescription
            if notInstalled, let downloadURL = URL(string: "https://tailscale.com/download/mac") {
                subtitleLabel.setInlineLink(
                    prefix: lang.t("tailscale.notInstalled"),
                    prefixColor: .systemOrange,
                    linkText: lang.t("tailscale.getTailscale"),
                    url: downloadURL
                )
            } else if httpsRequired {
                subtitleLabel.setPlainText(lang.t("tailscale.httpsRequired"), color: .systemOrange)
            } else {
                let text = tunRequired ? lang.t("tailscale.tunRequired") : (showAI ? lang.t("ai.tailscaleFailed") : error)
                subtitleLabel.setPlainText(text, color: .systemOrange)
            }
        } else if state.remoteURL != nil {
            subtitleLabel.setPlainText(lang.t("share.scanOrCopy"), color: .secondaryLabelColor)
        } else {
            subtitleLabel.setPlainText(lang.t("share.connecting"), color: .secondaryLabelColor)
        }

        tailscaleActionButton.isHidden = !httpsRequired
        if httpsRequired {
            tailscaleActionButton.configure(title: lang.t("tailscale.openConsole"), leadingSymbol: "arrow.up.right")
            tailscaleActionButton.onClick = {
                if let url = URL(string: "https://login.tailscale.com/admin/dns") {
                    NSWorkspace.shared.open(url)
                }
            }
        }

        aiCopyButton.isHidden = !showAI
        if showAI {
            configureAICopyButton(aiCopyButton, copied: state.aiCopiedTarget == .tailscale, lang: lang)
        }

        let hasURL = state.remoteURL != nil
        copyButton.isHidden = !hasURL
        if hasURL {
            configureShareCopyButton(copyButton, copied: state.copied, lang: lang)
        }
        qrBadge.update(url: state.remoteURL)

        accessCheckbox.attributedTitle = NSAttributedString(
            string: lang.t("tsAuth.label"),
            attributes: [
                .font: NSFont.systemFont(ofSize: 12.5),
                .foregroundColor: NSColor.labelColor
            ]
        )
        accessCheckbox.state = state.tailscaleAuth ? .on : .off
        accessCheckbox.toolTip = lang.t("tsAuth.tooltip")

        currentToken = state.directToken
        let showCode = state.tailscaleAuth && !state.directToken.isEmpty
        codePill.isHidden = !showCode
        rotateCodeButton.isHidden = !showCode
        if !showCode {
            closeCodePopover()
        }
        if showCode {
            let formatted = state.directToken.count == 6
                ? "\(state.directToken.prefix(3)) \(state.directToken.suffix(3))"
                : state.directToken
            codeCopiedState = state.codeCopied
            codeLabel.stringValue = state.codeCopied ? lang.t("share.copied") : formatted
            codeLabel.textColor = state.codeCopied ? .systemGreen : .labelColor
            codePill.toolTip = lang.t("tsAuth.copyCode")
            codePill.customAccessibilityLabel = state.codeCopied ? lang.t("share.copied") : "\(lang.t("tsAuth.label")) \(state.directToken)"
            codePill.refreshAppearance()
            let rotateHelp = lang.t("tsAuth.rotateHelp")
            rotateCodeButton.toolTip = rotateHelp
            rotateCodeButton.customAccessibilityLabel = rotateHelp
        }
    }

    func toggleCodePopover() {
        if let popover = codePopover, popover.isShown {
            popover.close()
            return
        }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = AccessCodeEditorViewController(
            initialCode: currentToken,
            onRequestSetCode: { [weak self] code in self?.onSetAccessCode?(code) },
            onRequestRotateCode: { [weak self] in self?.onRotateAccessCode?() },
            onDismiss: { [weak popover] in popover?.close() }
        )
        popover.show(relativeTo: rotateCodeButton.bounds, of: rotateCodeButton, preferredEdge: .maxY)
        codePopover = popover
    }

    func closeCodePopover() {
        codePopover?.close()
    }
}

// MARK: - Direct Share Card

@MainActor
final class DirectShareCard: NSObject {
    let view = NSView()
    var onToggleEnabled: ((Bool) -> Void)?
    var onSelectAddress: ((String) -> Void)?
    var onCopyLink: (() -> Void)?
    var onSetAccessCode: ((String) -> Void)?
    var onRotateToken: (() -> Void)?
    var onSetPort: ((UInt16, @escaping @MainActor (String?) -> Void) -> Void)?
    var onCopyErrorForAI: (() -> Void)? {
        get { aiCopyButton.onClick }
        set { aiCopyButton.onClick = newValue }
    }

    private let iconBadge = IconBadge(
        size: 40,
        cornerRadius: 11,
        symbol: "network",
        symbolSize: 18,
        symbolWeight: .medium,
        tone: .accent
    )
    private let titleLabel = HubTheme.makeLabel("", size: 15, weight: .semibold)
    let portPill = HubActionControl()
    private let portLabel = HubTheme.makeLabel("", size: 11, weight: .medium, monospaced: true, color: .secondaryLabelColor)
    private let subtitleLabel = HubTheme.makeLabel("", size: 12.5, color: .secondaryLabelColor)
    private let enableSwitch = NSSwitch()

    private let expandedStack = HubTheme.makeStack(orientation: .vertical, alignment: .width, spacing: 16)
    private let noInterfaceLabel = HubTheme.makeLabel("", size: 12, color: .secondaryLabelColor)
    private let interfacePicker = HubActionControl()
    private let interfaceLabel = HubTheme.makeLabel("", size: 12.5, weight: .medium, monospaced: true)
    private let interfaceChevron = HubTheme.makeSymbolView("chevron.up.down", size: 10, weight: .semibold, tint: .secondaryLabelColor)
    private let copyButton = ModernButton(variant: .primary, compact: false)
    private let rotateButton = ModernButton(variant: .icon, compact: false, leadingSymbol: "ellipsis")
    private let aiCopyButton = ModernButton(variant: .secondary, compact: true, title: AppLanguage.shared.t("ai.copy"))
    private let aiRow = HubTheme.makeStack(orientation: .horizontal, alignment: .centerY, spacing: 8)
    private var qrBadge = QRCodeBadge()

    private var currentInterfaces: [DirectNetworkInterface] = []
    private var selectedInterfaceAddress: String?
    private var currentPort: UInt16 = DirectNetworkConfig.defaultPort
    private var currentToken = ""
    private var portPopover: NSPopover?
    private var codePopover: NSPopover?

    override init() {
        super.init()
        view.translatesAutoresizingMaskIntoConstraints = false

        portPill.wantsLayer = true
        portPill.translatesAutoresizingMaskIntoConstraints = false
        portPill.isPill = true
        portPill.tracksHover = true
        portPill.customAccessibilityLabel = AppLanguage.shared.t("direct.portTitle")
        portLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        portPill.addSubview(portLabel)
        portLabel.pinEdges(to: portPill, horizontal: 7, vertical: 2)
        portPill.hoverLabel = portLabel
        portPill.hoverFill = (.labelColor, 0.06, 0.11)
        portPill.onClick = { [weak self] in self?.togglePortPopover() }

        let titleRow = HubTheme.makeStack([titleLabel, portPill], orientation: .horizontal, alignment: .centerY, spacing: 6)
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let headerTextStack = HubTheme.makeStack([titleRow, subtitleLabel], orientation: .vertical, alignment: .leading, spacing: 2)

        enableSwitch.controlSize = .small
        enableSwitch.translatesAutoresizingMaskIntoConstraints = false
        enableSwitch.target = self
        enableSwitch.action = #selector(switchToggled(_:))

        let topRow = HubTheme.makeStack([iconBadge.view, headerTextStack, HubTheme.makeSpacer(minWidth: 8), enableSwitch], orientation: .horizontal, alignment: .centerY, spacing: 12)

        interfacePicker.wantsLayer = true
        interfacePicker.translatesAutoresizingMaskIntoConstraints = false
        interfacePicker.tracksHover = true
        interfacePicker.customAccessibilityRole = .popUpButton
        interfacePicker.layer?.cornerRadius = 8
        interfacePicker.layer?.cornerCurve = .continuous
        interfacePicker.layer?.borderWidth = 1
        interfacePicker.focusRingCornerRadius = 8
        interfaceLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .medium)
        interfaceLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        interfaceChevron.setContentHuggingPriority(.required, for: .horizontal)
        let pickerStack = HubTheme.makeStack(
            [interfaceLabel, HubTheme.makeSpacer(minWidth: 8, priority: .init(1)), interfaceChevron],
            orientation: .horizontal,
            alignment: .centerY,
            spacing: 6
        )
        interfacePicker.addSubview(pickerStack)
        pickerStack.pinEdges(to: interfacePicker, horizontal: 10, vertical: 0)
        interfacePicker.heightAnchor.constraint(equalToConstant: 34).isActive = true
        interfacePicker.widthAnchor.constraint(lessThanOrEqualToConstant: 230).isActive = true
        interfacePicker.onAppearance = { ctrl, dark, hovering in
            guard let layer = ctrl.layer else { return }
            if dark {
                layer.backgroundColor = NSColor.white.withAlphaComponent(hovering ? 0.11 : 0.07).cgColor
                layer.borderColor = NSColor.white.withAlphaComponent(hovering ? 0.22 : 0.14).cgColor
            } else {
                let base = NSColor.controlBackgroundColor
                let bg = hovering ? (base.blended(withFraction: 0.05, of: .labelColor) ?? base) : base
                layer.backgroundColor = bg.cgColor
                layer.borderColor = NSColor.labelColor.withAlphaComponent(hovering ? 0.18 : 0.11).cgColor
            }
            layer.shadowColor = NSColor.black.withAlphaComponent(0.04).cgColor
            layer.shadowRadius = 2
            layer.shadowOffset = CGSize(width: 0, height: -1)
            layer.shadowOpacity = 1
        }
        interfacePicker.onClick = { [weak self] in self?.showInterfaceMenu() }

        copyButton.onClick = { [weak self] in self?.onCopyLink?() }
        copyButton.setContentHuggingPriority(.defaultLow, for: .horizontal)
        rotateButton.customAccessibilityLabel = AppLanguage.shared.t("tsAuth.rotateHelp")
        rotateButton.setContentHuggingPriority(.required, for: .horizontal)
        rotateButton.onClick = { [weak self] in self?.toggleCodePopover() }

        let buttonRow = HubTheme.makeStack([copyButton, rotateButton], orientation: .horizontal, alignment: .centerY, spacing: 8)
        let leftControls = HubTheme.makeStack([noInterfaceLabel, interfacePicker, buttonRow], orientation: .vertical, alignment: .width, spacing: 12)
        leftControls.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        let bodyRow = HubTheme.makeStack([leftControls, HubTheme.makeSpacer(minWidth: 8, priority: .init(1)), qrBadge.view], orientation: .horizontal, alignment: .centerY, spacing: 14)

        expandedStack.addArrangedSubview(HubTheme.makeDivider(alpha: 0.45))
        expandedStack.addArrangedSubview(bodyRow)

        aiRow.addArrangedSubview(aiCopyButton)
        aiRow.addArrangedSubview(HubTheme.makeSpacer(priority: .init(1)))
        aiRow.isHidden = true

        let rootStack = HubTheme.makeStack([topRow, aiRow, expandedStack], orientation: .vertical, alignment: .width, spacing: 12)
        view.addSubview(rootStack)
        rootStack.pinEdges(to: view)
    }

    func update(state: HubState, lang: AppLanguage) {
        titleLabel.stringValue = lang.t("direct.title")
        currentPort = state.directPort
        currentToken = state.directToken
        portLabel.stringValue = ":\(state.directPort)"
        portPill.customAccessibilityLabel = "\(lang.t("direct.portTitle")) :\(state.directPort)"
        portPill.toolTip = lang.t("direct.portTooltip")
        iconBadge.configure(symbol: "network", tone: state.directEnabled ? .accent : .muted)

        if state.directError != nil {
            subtitleLabel.stringValue = lang.t("ai.directFailed")
            subtitleLabel.textColor = .systemOrange
            aiRow.isHidden = false
            configureAICopyButton(aiCopyButton, copied: state.aiCopiedTarget == .direct, lang: lang)
        } else {
            aiRow.isHidden = true
            if state.directEnabled {
                subtitleLabel.stringValue = lang.t("direct.active")
                subtitleLabel.textColor = .secondaryLabelColor
            } else {
                subtitleLabel.stringValue = lang.t("direct.inactive")
                subtitleLabel.textColor = .secondaryLabelColor
            }
        }

        enableSwitch.state = state.directEnabled ? .on : .off
        expandedStack.isHidden = !state.directEnabled

        if !state.directEnabled {
            codePopover?.close()
            return
        }

        currentInterfaces = state.directInterfaces
        if state.directInterfaces.isEmpty {
            noInterfaceLabel.stringValue = lang.t("direct.noInterface")
            noInterfaceLabel.isHidden = false
            interfacePicker.isHidden = true
            selectedInterfaceAddress = nil
        } else {
            noInterfaceLabel.isHidden = true
            interfacePicker.isHidden = false
            let selected = state.directInterfaces.first(where: { $0.address == state.selectedDirectAddress })
                ?? state.directInterfaces[0]
            selectedInterfaceAddress = selected.address
            interfaceLabel.stringValue = selected.label
            interfacePicker.customAccessibilityLabel = selected.label
            interfaceChevron.isHidden = state.directInterfaces.count <= 1
        }

        let shareURL = state.directShareURL
        configureShareCopyButton(copyButton, copied: state.directCopied, lang: lang)
        copyButton.isEnabled = (shareURL != nil)
        let rotateHelp = lang.t("tsAuth.rotateHelp")
        rotateButton.toolTip = rotateHelp
        rotateButton.customAccessibilityLabel = rotateHelp
        qrBadge.update(url: state.directQRURL)
    }

    @objc private func switchToggled(_ sender: NSSwitch) {
        onToggleEnabled?(sender.state == .on)
    }

    private func showInterfaceMenu() {
        guard !currentInterfaces.isEmpty else { return }
        let menu = NSMenu()
        for iface in currentInterfaces {
            let item = NSMenuItem(title: iface.label, action: #selector(interfaceSelected(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = iface.address
            item.state = (iface.address == selectedInterfaceAddress) ? .on : .off
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: interfacePicker.bounds.maxY + 4), in: interfacePicker)
    }

    @objc private func interfaceSelected(_ sender: NSMenuItem) {
        guard let address = sender.representedObject as? String else { return }
        onSelectAddress?(address)
    }

    func togglePortPopover() {
        codePopover?.close()
        if let popover = portPopover, popover.isShown {
            popover.close()
            return
        }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = PortEditorViewController(
            initialPort: currentPort,
            onApplyPort: { [weak self] port, done in
                guard let self, let handler = self.onSetPort else { done(nil); return }
                handler(port, done)
            },
            onDismiss: { [weak popover] in popover?.close() }
        )
        popover.show(relativeTo: portPill.bounds, of: portPill, preferredEdge: .maxY)
        portPopover = popover
    }

    func toggleCodePopover() {
        portPopover?.close()
        if let popover = codePopover, popover.isShown {
            popover.close()
            return
        }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = AccessCodeEditorViewController(
            initialCode: currentToken,
            onRequestSetCode: { [weak self] code in self?.onSetAccessCode?(code) },
            onRequestRotateCode: { [weak self] in self?.onRotateToken?() },
            onDismiss: { [weak popover] in popover?.close() }
        )
        popover.show(relativeTo: rotateButton.bounds, of: rotateButton, preferredEdge: .maxY)
        codePopover = popover
    }

    func closePortPopover() {
        portPopover?.close()
        codePopover?.close()
    }
}
