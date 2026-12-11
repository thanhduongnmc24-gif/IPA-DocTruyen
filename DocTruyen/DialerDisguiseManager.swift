import AudioToolbox
import SwiftUI
import UIKit

@MainActor
final class DialerDisguiseManager: ObservableObject {
    static let shared = DialerDisguiseManager()
    static let didActivateNotification = Notification.Name("DocTruyenDialerDisguiseDidActivate")

    private let enabledKey = "DOC_TRUYEN_DISGUISE_ENABLED"
    private let unlockCodeKey = "DOC_TRUYEN_DISGUISE_UNLOCK_CODE"
    private let autoUnlockKey = "DOC_TRUYEN_DISGUISE_AUTO_UNLOCK"
    private let lockOnLaunchKey = "DOC_TRUYEN_DISGUISE_LOCK_ON_LAUNCH"
    private let pauseYouTubeKey = "DOC_TRUYEN_DISGUISE_PAUSE_YOUTUBE"
    private let simBadgeKey = "DOC_TRUYEN_DISGUISE_SIM_BADGE"

    @Published var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: enabledKey)
            if !isEnabled && isLocked {
                unlock()
            }
        }
    }

    @Published var unlockCode: String {
        didSet {
            let cleaned = Self.sanitizeCode(unlockCode)
            if cleaned != unlockCode {
                unlockCode = cleaned
                return
            }
            if !cleaned.isEmpty {
                UserDefaults.standard.set(cleaned, forKey: unlockCodeKey)
            }
        }
    }

    @Published var autoUnlockOnMatch: Bool {
        didSet {
            UserDefaults.standard.set(autoUnlockOnMatch, forKey: autoUnlockKey)
        }
    }

    @Published var lockOnLaunch: Bool {
        didSet {
            UserDefaults.standard.set(lockOnLaunch, forKey: lockOnLaunchKey)
        }
    }

    @Published var pauseYouTubeOnDisguise: Bool {
        didSet {
            UserDefaults.standard.set(pauseYouTubeOnDisguise, forKey: pauseYouTubeKey)
        }
    }

    @Published var simBadgeText: String {
        didSet {
            let trimmed = String(simBadgeText.trimmingCharacters(in: .whitespacesAndNewlines).prefix(2)).uppercased()
            UserDefaults.standard.set(trimmed.isEmpty ? "V" : trimmed, forKey: simBadgeKey)
        }
    }

    @Published var isLocked: Bool = false
    @Published var enteredDigits: String = ""

    private init() {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: enabledKey) == nil {
            defaults.set(true, forKey: enabledKey)
        }
        if defaults.object(forKey: autoUnlockKey) == nil {
            defaults.set(true, forKey: autoUnlockKey)
        }
        if defaults.object(forKey: lockOnLaunchKey) == nil {
            defaults.set(false, forKey: lockOnLaunchKey)
        }
        if defaults.object(forKey: pauseYouTubeKey) == nil {
            defaults.set(true, forKey: pauseYouTubeKey)
        }

        self.isEnabled = defaults.bool(forKey: enabledKey)
        let savedCode = Self.sanitizeCode(defaults.string(forKey: unlockCodeKey) ?? "1234")
        self.unlockCode = savedCode.isEmpty ? "1234" : savedCode
        self.autoUnlockOnMatch = defaults.bool(forKey: autoUnlockKey)
        self.lockOnLaunch = defaults.bool(forKey: lockOnLaunchKey)
        self.pauseYouTubeOnDisguise = defaults.bool(forKey: pauseYouTubeKey)
        let savedBadge = defaults.string(forKey: simBadgeKey) ?? "V"
        self.simBadgeText = savedBadge.isEmpty ? "V" : savedBadge
    }

    var effectiveUnlockCode: String {
        let cleaned = Self.sanitizeCode(unlockCode)
        return cleaned.isEmpty ? "1234" : cleaned
    }

    static func sanitizeCode(_ raw: String) -> String {
        let allowed = Set("0123456789*#")
        return String(raw.filter { allowed.contains($0) }.prefix(16))
    }

    func activateDisguise(force: Bool = false) {
        guard force || isEnabled else { return }
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder),
            to: nil,
            from: nil,
            for: nil
        )
        enteredDigits = ""
        isLocked = true
        DialerCoverWindowController.shared.show()
        NotificationCenter.default.post(name: Self.didActivateNotification, object: nil)
    }

    func activateOnLaunchIfNeeded() {
        guard isEnabled && lockOnLaunch else { return }
        DispatchQueue.main.async {
            self.activateDisguise(force: true)
        }
    }

    func unlock() {
        enteredDigits = ""
        isLocked = false
        DialerCoverWindowController.shared.hide()
    }

    func appendKey(_ symbol: String) {
        let generator = UIImpactFeedbackGenerator(style: .light)
        generator.impactOccurred()
        playDTMFTone(for: symbol)

        if enteredDigits.count >= 20 {
            enteredDigits.removeFirst()
        }
        enteredDigits.append(symbol)

        if autoUnlockOnMatch && enteredDigits == effectiveUnlockCode {
            let successGen = UINotificationFeedbackGenerator()
            successGen.notificationOccurred(.success)
            unlock()
        }
    }

    func appendPlusSign() {
        let generator = UIImpactFeedbackGenerator(style: .medium)
        generator.impactOccurred()
        playDTMFTone(for: "0")

        if enteredDigits.hasSuffix("0") {
            enteredDigits.removeLast()
        }
        if enteredDigits.count >= 20 {
            enteredDigits.removeFirst()
        }
        enteredDigits.append("+")
    }

    func deleteLastDigit() {
        guard !enteredDigits.isEmpty else { return }
        let generator = UIImpactFeedbackGenerator(style: .light)
        generator.impactOccurred()
        enteredDigits.removeLast()
    }

    func clearDigits() {
        guard !enteredDigits.isEmpty else { return }
        enteredDigits = ""
    }

    func pressCallButton() {
        let generator = UIImpactFeedbackGenerator(style: .medium)
        generator.impactOccurred()

        if enteredDigits == effectiveUnlockCode {
            let successGen = UINotificationFeedbackGenerator()
            successGen.notificationOccurred(.success)
            unlock()
            return
        }

        let dialable = enteredDigits.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !dialable.isEmpty else { return }

        let encoded = dialable
            .replacingOccurrences(of: "#", with: "%23")
            .replacingOccurrences(of: " ", with: "")
        if let url = URL(string: "tel://\(encoded)") {
            UIApplication.shared.open(url, options: [:], completionHandler: nil)
        }
    }

    private func playDTMFTone(for symbol: String) {
        let soundMap: [String: SystemSoundID] = [
            "0": 1200, "1": 1201, "2": 1202, "3": 1203,
            "4": 1204, "5": 1205, "6": 1206, "7": 1207,
            "8": 1208, "9": 1209, "*": 1210, "#": 1211
        ]
        if let sid = soundMap[symbol] {
            AudioServicesPlaySystemSound(sid)
        }
    }
}

// MARK: - Cài đặt nhanh ngụy trang (dùng ở màn hình chọn app)

struct DisguiseQuickSettingsSheet: View {
    @ObservedObject private var disguiseManager = DialerDisguiseManager.shared
    @Environment(\.dismiss) private var dismiss
    @State private var showUnlockCodePlain: Bool = true

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Bật ngụy trang khi khóa / chuyển app", isOn: $disguiseManager.isEnabled)
                        .font(.subheadline)

                    if disguiseManager.isEnabled {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Label("Mã bấm để mở khóa", systemImage: "lock.shield.fill")
                                    .font(.subheadline.weight(.semibold))
                                Spacer()
                                Button(showUnlockCodePlain ? "Ẩn" : "Hiện") {
                                    showUnlockCodePlain.toggle()
                                }
                                .font(.caption.weight(.semibold))
                            }

                            if showUnlockCodePlain {
                                TextField("Ví dụ: 1234 hoặc *123#", text: $disguiseManager.unlockCode)
                                    .keyboardType(.phonePad)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .font(.system(.body, design: .monospaced).weight(.semibold))
                                    .padding(8)
                                    .background(Color(.secondarySystemBackground))
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                            } else {
                                SecureField("Ví dụ: 1234 hoặc *123#", text: $disguiseManager.unlockCode)
                                    .keyboardType(.phonePad)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .font(.system(.body, design: .monospaced).weight(.semibold))
                                    .padding(8)
                                    .background(Color(.secondarySystemBackground))
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                            }

                            Text("Chỉ gồm số 0–9, * hoặc #. Nếu bỏ trống sẽ dùng mặc định 1234.")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 2)

                        Toggle("Tự mở ngay khi bấm đúng mã", isOn: $disguiseManager.autoUnlockOnMatch)
                            .font(.subheadline)

                        Toggle("Hiện bàn phím ngay khi vừa mở app", isOn: $disguiseManager.lockOnLaunch)
                            .font(.subheadline)

                        Toggle("Tự tạm dừng YouTube / TikTok khi ẩn app", isOn: $disguiseManager.pauseYouTubeOnDisguise)
                            .font(.subheadline)

                        Button {
                            disguiseManager.activateDisguise(force: true)
                        } label: {
                            Label("Thử giao diện bàn phím ngay", systemImage: "phone.fill")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .tint(.green)
                    }
                } header: {
                    Text("Ngụy trang bàn phím")
                } footer: {
                    if disguiseManager.isEnabled {
                        Text(disguiseManager.autoUnlockOnMatch
                             ? "Bấm đúng mã (\(disguiseManager.effectiveUnlockCode)) để mở lại. Nếu bấm số điện thoại khác rồi bấm nút Gọi xanh, máy sẽ thực hiện cuộc gọi thật."
                             : "Bấm đúng mã rồi bấm nút Gọi xanh để mở lại. Nếu bấm số điện thoại khác rồi bấm nút Gọi xanh, máy sẽ thực hiện cuộc gọi thật.")
                    }
                }
            }
            .navigationTitle("Cài đặt ngụy trang")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Xong") {
                        dismiss()
                    }
                    .fontWeight(.bold)
                }
            }
        }
    }
}

// MARK: - Cửa sổ phủ toàn màn hình (che cả sheet, YouTube, TikTok và ăn ngay vào ảnh đa nhiệm)

@MainActor
final class DialerCoverWindowController {
    static let shared = DialerCoverWindowController()

    private var coverWindow: UIWindow?

    private init() {}

    func show() {
        guard let windowScene = activeWindowScene() else { return }

        if let existing = coverWindow, existing.windowScene === windowScene {
            existing.isHidden = false
            existing.makeKeyAndVisible()
            existing.layoutIfNeeded()
            return
        }

        let window = UIWindow(windowScene: windowScene)
        window.windowLevel = .alert + 1
        window.backgroundColor = .white
        window.overrideUserInterfaceStyle = .light

        let host = UIHostingController(rootView: DialerDisguiseOverlayView())
        host.view.backgroundColor = .white
        window.rootViewController = host
        window.isHidden = false
        window.makeKeyAndVisible()
        window.layoutIfNeeded()

        coverWindow = window
    }

    func hide() {
        guard let window = coverWindow else { return }
        window.isHidden = true

        if let mainWindow = window.windowScene?.windows.first(where: { $0 !== window && !$0.isHidden }) {
            mainWindow.makeKey()
        }
    }

    private func activeWindowScene() -> UIWindowScene? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first(where: { $0.activationState == .foregroundActive })
            ?? scenes.first(where: { $0.activationState == .foregroundInactive })
            ?? scenes.first
    }
}

// MARK: - Giao diện bàn phím gọi điện iOS (gọi được số thật + âm thanh phím DTMF)

struct DialerDisguiseOverlayView: View {
    @ObservedObject private var manager = DialerDisguiseManager.shared

    private struct KeypadKey: Identifiable {
        let id: String
        let primary: String
        let secondary: String
        let isSymbol: Bool
    }

    private let rows: [[KeypadKey]] = [
        [
            KeypadKey(id: "1", primary: "1", secondary: "", isSymbol: false),
            KeypadKey(id: "2", primary: "2", secondary: "A B C", isSymbol: false),
            KeypadKey(id: "3", primary: "3", secondary: "D E F", isSymbol: false)
        ],
        [
            KeypadKey(id: "4", primary: "4", secondary: "G H I", isSymbol: false),
            KeypadKey(id: "5", primary: "5", secondary: "J K L", isSymbol: false),
            KeypadKey(id: "6", primary: "6", secondary: "M N O", isSymbol: false)
        ],
        [
            KeypadKey(id: "7", primary: "7", secondary: "P Q R S", isSymbol: false),
            KeypadKey(id: "8", primary: "8", secondary: "T U V", isSymbol: false),
            KeypadKey(id: "9", primary: "9", secondary: "W X Y Z", isSymbol: false)
        ],
        [
            KeypadKey(id: "*", primary: "*", secondary: "", isSymbol: true),
            KeypadKey(id: "0", primary: "0", secondary: "+", isSymbol: false),
            KeypadKey(id: "#", primary: "#", secondary: "", isSymbol: true)
        ]
    ]

    var body: some View {
        GeometryReader { proxy in
            let safeWidth = proxy.size.width
            let safeHeight = proxy.size.height
            let keySize: CGFloat = min(max(safeWidth * 0.205, 68), 82)
            let horizontalSpacing: CGFloat = min(max(safeWidth * 0.068, 18), 30)
            let verticalSpacing: CGFloat = min(max(safeHeight * 0.020, 12), 18)

            ZStack {
                Color.white
                    .ignoresSafeArea()

                VStack(spacing: 0) {
                    topSimBar
                        .padding(.top, 8)
                        .padding(.horizontal, 18)

                    Spacer(minLength: 12)

                    enteredNumberDisplay
                        .frame(height: 54)
                        .padding(.horizontal, 28)

                    Spacer(minLength: 14)

                    VStack(spacing: verticalSpacing) {
                        ForEach(0..<rows.count, id: \.self) { rowIndex in
                            HStack(spacing: horizontalSpacing) {
                                ForEach(rows[rowIndex]) { item in
                                    keypadButton(item: item, size: keySize)
                                }
                            }
                        }

                        callActionRow(keySize: keySize, horizontalSpacing: horizontalSpacing)
                            .padding(.top, 4)
                    }

                    Spacer(minLength: 20)

                    bottomFloatingNavigationBar
                        .padding(.horizontal, 18)
                        .padding(.bottom, 10)
                }
            }
        }
        .preferredColorScheme(.light)
    }

    private var topSimBar: some View {
        HStack(spacing: 5) {
            Text(manager.simBadgeText.isEmpty ? "V" : manager.simBadgeText)
                .font(.system(size: 16, weight: .bold, design: .rounded))
                .foregroundStyle(Color.white)
                .frame(width: 28, height: 28)
                .background(Color(red: 0.08, green: 0.47, blue: 0.96))
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))

            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color(white: 0.56))

            Spacer()
        }
    }

    private var enteredNumberDisplay: some View {
        Text(manager.enteredDigits)
            .font(.system(size: 36, weight: .regular, design: .default))
            .foregroundStyle(Color.black)
            .lineLimit(1)
            .minimumScaleFactor(0.45)
            .frame(maxWidth: .infinity, alignment: .center)
    }

    private func keypadButton(item: KeypadKey, size: CGFloat) -> some View {
        Button {
            manager.appendKey(item.id)
        } label: {
            VStack(spacing: item.id == "0" ? -2 : 0) {
                if item.id == "*" {
                    Text("∗")
                        .font(.system(size: 40, weight: .regular))
                        .foregroundStyle(Color.black)
                } else if item.id == "#" {
                    Text("#")
                        .font(.system(size: 31, weight: .medium))
                        .foregroundStyle(Color.black)
                } else {
                    Text(item.primary)
                        .font(.system(size: 35, weight: .regular))
                        .foregroundStyle(Color.black)
                        .offset(y: item.secondary.isEmpty ? 0 : -1)

                    if !item.secondary.isEmpty {
                        Text(item.secondary)
                            .font(.system(size: item.id == "0" ? 15 : 9.5, weight: .bold))
                            .tracking(item.id == "0" ? 0 : 1.5)
                            .foregroundStyle(Color.black)
                            .offset(y: item.id == "0" ? -2 : -3)
                    }
                }
            }
            .frame(width: size, height: size)
        }
        .buttonStyle(DialerKeyCircleButtonStyle())
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.55).onEnded { _ in
                if item.id == "0" {
                    manager.appendPlusSign()
                }
            }
        )
    }

    private func callActionRow(keySize: CGFloat, horizontalSpacing: CGFloat) -> some View {
        HStack(spacing: horizontalSpacing) {
            Color.clear
                .frame(width: keySize, height: keySize)

            Button {
                manager.pressCallButton()
            } label: {
                Image(systemName: "phone.fill")
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(Color.white)
                    .frame(width: keySize, height: keySize)
                    .background(Color(red: 0.20, green: 0.78, blue: 0.35))
                    .clipShape(Circle())
                    .shadow(color: Color(red: 0.20, green: 0.78, blue: 0.35).opacity(0.24), radius: 10, x: 0, y: 4)
            }
            .buttonStyle(.plain)

            Group {
                if !manager.enteredDigits.isEmpty {
                    Button {
                        manager.deleteLastDigit()
                    } label: {
                        Image(systemName: "delete.left.fill")
                            .font(.system(size: 24, weight: .regular))
                            .foregroundStyle(Color(white: 0.72))
                            .frame(width: keySize, height: keySize)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .simultaneousGesture(
                        LongPressGesture(minimumDuration: 0.5).onEnded { _ in
                            manager.clearDigits()
                        }
                    )
                } else {
                    Color.clear
                        .frame(width: keySize, height: keySize)
                }
            }
        }
    }

    private var bottomFloatingNavigationBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 0) {
                tabPillItem(icon: "clock.fill", title: "Cuộc gọi", isSelected: false)
                tabPillItem(icon: "person.crop.circle.fill", title: "Danh bạ", isSelected: false)
                tabPillItem(icon: "circle.grid.3x3.fill", title: "Bàn phím", isSelected: true)
            }
            .padding(4)
            .background(Color.white)
            .clipShape(Capsule())
            .overlay(
                Capsule()
                    .stroke(Color.black.opacity(0.04), lineWidth: 0.6)
            )
            .shadow(color: Color.black.opacity(0.08), radius: 14, x: 0, y: 4)

            Image(systemName: "magnifyingglass")
                .font(.system(size: 21, weight: .medium))
                .foregroundStyle(Color.black)
                .frame(width: 60, height: 60)
                .background(Color.white)
                .clipShape(Circle())
                .overlay(
                    Circle()
                        .stroke(Color.black.opacity(0.04), lineWidth: 0.6)
                )
                .shadow(color: Color.black.opacity(0.08), radius: 14, x: 0, y: 4)
        }
    }

    private func tabPillItem(icon: String, title: String, isSelected: Bool) -> some View {
        let tint: Color = isSelected ? Color(red: 0.0, green: 0.48, blue: 1.0) : Color.black

        return VStack(spacing: 3) {
            Image(systemName: icon)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(tint)
            Text(title)
                .font(.system(size: 10, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(tint)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 52)
        .background(
            Group {
                if isSelected {
                    Capsule()
                        .fill(Color(white: 0.93))
                } else {
                    Color.clear
                }
            }
        )
    }
}

private struct DialerKeyCircleButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                Circle()
                    .fill(configuration.isPressed ? Color(white: 0.90) : Color.white)
                    .shadow(color: Color.black.opacity(configuration.isPressed ? 0.02 : 0.06), radius: 10, x: 0, y: 3)
            )
            .overlay(
                Circle()
                    .stroke(Color.black.opacity(0.03), lineWidth: 0.5)
            )
            .scaleEffect(configuration.isPressed ? 0.96 : 1.0)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}
