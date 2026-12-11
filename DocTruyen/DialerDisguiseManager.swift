import AudioToolbox
import Contacts
import SwiftUI
import UIKit

// MARK: - Dữ liệu Cuộc gọi gần đây & Danh bạ

struct DialerRecentCall: Identifiable, Codable, Equatable {
    let id: UUID
    let displayName: String
    let phoneNumber: String
    let date: Date
    let label: String

    init(id: UUID = UUID(), displayName: String, phoneNumber: String, date: Date = Date(), label: String = "di động") {
        self.id = id
        self.displayName = displayName
        self.phoneNumber = phoneNumber
        self.date = date
        self.label = label
    }
}

struct DialerContactItem: Identifiable, Equatable {
    let id: String
    let fullName: String
    let phoneNumber: String
    let label: String
}

@MainActor
final class DialerContactsStore: ObservableObject {
    static let shared = DialerContactsStore()

    @Published var contacts: [DialerContactItem] = []
    @Published var authorizationStatus: CNAuthorizationStatus = CNContactStore.authorizationStatus(for: .contacts)
    @Published var isLoading: Bool = false

    private let store = CNContactStore()

    private init() {}

    func refreshIfAuthorized() {
        authorizationStatus = CNContactStore.authorizationStatus(for: .contacts)
        if authorizationStatus == .authorized {
            loadContacts()
        }
    }

    func requestAccessAndLoad() {
        let current = CNContactStore.authorizationStatus(for: .contacts)
        authorizationStatus = current
        if current == .authorized {
            loadContacts()
            return
        }
        if current == .notDetermined {
            store.requestAccess(for: .contacts) { [weak self] granted, _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.authorizationStatus = CNContactStore.authorizationStatus(for: .contacts)
                    if granted {
                        self.loadContacts()
                    }
                }
            }
        }
    }

    func loadContacts() {
        guard !isLoading else { return }
        isLoading = true

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let keys: [CNKeyDescriptor] = [
                CNContactGivenNameKey as CNKeyDescriptor,
                CNContactFamilyNameKey as CNKeyDescriptor,
                CNContactMiddleNameKey as CNKeyDescriptor,
                CNContactOrganizationNameKey as CNKeyDescriptor,
                CNContactPhoneNumbersKey as CNKeyDescriptor
            ]
            let request = CNContactFetchRequest(keysToFetch: keys)
            request.sortOrder = .givenName

            var loaded: [DialerContactItem] = []
            try? self.store.enumerateContacts(with: request) { contact, _ in
                guard let firstPhone = contact.phoneNumbers.first else { return }
                let rawNum = firstPhone.value.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !rawNum.isEmpty else { return }

                let nameParts = [contact.familyName, contact.middleName, contact.givenName]
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                let fullName: String
                if !nameParts.isEmpty {
                    fullName = nameParts.joined(separator: " ")
                } else if !contact.organizationName.isEmpty {
                    fullName = contact.organizationName
                } else {
                    fullName = rawNum
                }

                let localizedLabel = CNLabeledValue<NSString>.localizedString(forLabel: firstPhone.label ?? "")
                loaded.append(
                    DialerContactItem(
                        id: contact.identifier,
                        fullName: fullName,
                        phoneNumber: rawNum,
                        label: localizedLabel.isEmpty ? "di động" : localizedLabel
                    )
                )
            }

            loaded.sort { $0.fullName.localizedCaseInsensitiveCompare($1.fullName) == .orderedAscending }

            Task { @MainActor in
                self.contacts = loaded
                self.isLoading = false
            }
        }
    }

    func lookupName(for phoneNumber: String) -> String? {
        let targetDigits = phoneNumber.filter { $0.isNumber }
        guard targetDigits.count >= 6 else { return nil }
        for c in contacts {
            let digits = c.phoneNumber.filter { $0.isNumber }
            if digits == targetDigits || digits.hasSuffix(targetDigits) || targetDigits.hasSuffix(digits) {
                return c.fullName
            }
        }
        return nil
    }
}

// MARK: - Trình quản lý ngụy trang bàn phím

@MainActor
final class DialerDisguiseManager: ObservableObject {
    static let shared = DialerDisguiseManager()
    static let didActivateNotification = Notification.Name("DocTruyenDialerDisguiseDidActivate")
    static let didUnlockNotification = Notification.Name("DocTruyenDialerDisguiseDidUnlock")

    private let enabledKey = "DOC_TRUYEN_DISGUISE_ENABLED"
    private let unlockCodeKey = "DOC_TRUYEN_DISGUISE_UNLOCK_CODE"
    private let lockOnLaunchKey = "DOC_TRUYEN_DISGUISE_LOCK_ON_LAUNCH"
    private let pauseYouTubeKey = "DOC_TRUYEN_DISGUISE_PAUSE_YOUTUBE"
    private let simBadgeKey = "DOC_TRUYEN_DISGUISE_SIM_BADGE"
    private let recentCallsKey = "DOC_TRUYEN_DISGUISE_RECENT_CALLS_V1"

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
    @Published var recentCalls: [DialerRecentCall] = []

    private init() {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: enabledKey) == nil {
            defaults.set(true, forKey: enabledKey)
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
        self.lockOnLaunch = defaults.bool(forKey: lockOnLaunchKey)
        self.pauseYouTubeOnDisguise = defaults.bool(forKey: pauseYouTubeKey)
        let savedBadge = defaults.string(forKey: simBadgeKey) ?? "V"
        self.simBadgeText = savedBadge.isEmpty ? "V" : savedBadge

        if let data = defaults.data(forKey: recentCallsKey),
           let decoded = try? JSONDecoder().decode([DialerRecentCall].self, from: data) {
            self.recentCalls = decoded
        }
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
        NotificationCenter.default.post(name: Self.didUnlockNotification, object: nil)
    }

    func appendKey(_ symbol: String) {
        let generator = UIImpactFeedbackGenerator(style: .light)
        generator.impactOccurred()
        playDTMFTone(for: symbol)

        if enteredDigits.count >= 20 {
            enteredDigits.removeFirst()
        }
        enteredDigits.append(symbol)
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

    /// Chạm 2 lần vào khoảng trống bên phải nút Gọi xanh: nếu đã gõ đúng mã thì mở khóa vào app
    func attemptSecretDoubleTapUnlock() {
        guard enteredDigits == effectiveUnlockCode else { return }
        let successGen = UINotificationFeedbackGenerator()
        successGen.notificationOccurred(.success)
        unlock()
    }

    /// Nút Gọi xanh: luôn thực hiện gọi điện thật (không tự mở app để tránh người khác bấm nhầm)
    func pressCallButton() {
        let generator = UIImpactFeedbackGenerator(style: .medium)
        generator.impactOccurred()

        let dialable = enteredDigits.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !dialable.isEmpty else { return }

        let matchedName = DialerContactsStore.shared.lookupName(for: dialable) ?? dialable
        placeRealCall(phoneNumber: dialable, displayName: matchedName)
    }

    func placeRealCall(phoneNumber: String, displayName: String, label: String = "di động") {
        let clean = phoneNumber.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }

        let entry = DialerRecentCall(displayName: displayName, phoneNumber: clean, date: Date(), label: label)
        recentCalls.insert(entry, at: 0)
        if recentCalls.count > 100 {
            recentCalls = Array(recentCalls.prefix(100))
        }
        saveRecentCalls()

        let encoded = clean
            .replacingOccurrences(of: "#", with: "%23")
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: "(", with: "")
            .replacingOccurrences(of: ")", with: "")
        if let url = URL(string: "tel://\(encoded)") {
            UIApplication.shared.open(url, options: [:], completionHandler: nil)
        }
    }

    func clearRecentCalls() {
        recentCalls.removeAll()
        saveRecentCalls()
    }

    private func saveRecentCalls() {
        if let data = try? JSONEncoder().encode(recentCalls) {
            UserDefaults.standard.set(data, forKey: recentCallsKey)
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
                        Text("Gõ đúng mã (\(disguiseManager.effectiveUnlockCode)) trên bàn phím rồi chạm 2 lần vào khoảng trống bên phải nút Gọi xanh để vào app. Bấm nút Gọi xanh luôn gọi số thật.")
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

// MARK: - Cửa sổ phủ toàn màn hình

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

// MARK: - Giao diện Điện thoại iOS (Cuộc gọi / Danh bạ / Bàn phím / Tìm kiếm)

struct DialerDisguiseOverlayView: View {
    enum DialerTab {
        case recents
        case contacts
        case keypad
    }

    @ObservedObject private var manager = DialerDisguiseManager.shared
    @ObservedObject private var contactsStore = DialerContactsStore.shared
    @State private var selectedTab: DialerTab = .keypad
    @State private var contactSearchText: String = ""
    @State private var recentFilterMissedOnly: Bool = false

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
        ZStack(alignment: .bottom) {
            Color.white
                .ignoresSafeArea()

            VStack(spacing: 0) {
                switch selectedTab {
                case .keypad:
                    keypadTabContent
                case .contacts:
                    contactsTabContent
                case .recents:
                    recentsTabContent
                }
            }
            .padding(.bottom, 80)

            bottomFloatingNavigationBar
                .padding(.horizontal, 18)
                .padding(.bottom, 10)
        }
        .preferredColorScheme(.light)
        .onAppear {
            contactsStore.refreshIfAuthorized()
        }
    }

    // MARK: - Tab Bàn phím
    private var keypadTabContent: some View {
        GeometryReader { proxy in
            let safeWidth = proxy.size.width
            let safeHeight = proxy.size.height
            let keySize: CGFloat = min(max(safeWidth * 0.205, 66), 80)
            let horizontalSpacing: CGFloat = min(max(safeWidth * 0.068, 18), 30)
            let verticalSpacing: CGFloat = min(max(safeHeight * 0.020, 12), 18)

            VStack(spacing: 0) {
                topSimBar
                    .padding(.top, 8)
                    .padding(.horizontal, 18)

                Spacer(minLength: 10)

                enteredNumberDisplay
                    .frame(height: 54)
                    .padding(.horizontal, 20)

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

                Spacer(minLength: 10)
            }
        }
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
        HStack(spacing: 8) {
            Color.clear
                .frame(width: 34, height: 34)

            Text(manager.enteredDigits)
                .font(.system(size: 36, weight: .regular, design: .default))
                .foregroundStyle(Color.black)
                .lineLimit(1)
                .minimumScaleFactor(0.45)
                .frame(maxWidth: .infinity, alignment: .center)

            if !manager.enteredDigits.isEmpty {
                Button {
                    manager.deleteLastDigit()
                } label: {
                    Image(systemName: "delete.left.fill")
                        .font(.system(size: 22, weight: .regular))
                        .foregroundStyle(Color(white: 0.72))
                        .frame(width: 34, height: 34)
                }
                .buttonStyle(.plain)
                .simultaneousGesture(
                    LongPressGesture(minimumDuration: 0.5).onEnded { _ in
                        manager.clearDigits()
                    }
                )
            } else {
                Color.clear
                    .frame(width: 34, height: 34)
            }
        }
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

            // Khoảng không bên phải nút Gọi: gõ đúng mã rồi chạm 2 lần vào đây để mở khóa
            Color.white.opacity(0.001)
                .frame(width: keySize + 14, height: keySize)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) {
                    manager.attemptSecretDoubleTapUnlock()
                }
        }
    }

    // MARK: - Tab Cuộc gọi gần đây
    private var recentsTabContent: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("", selection: $recentFilterMissedOnly) {
                    Text("Tất cả").tag(false)
                    Text("Gọi nhỡ").tag(true)
                }
                .pickerStyle(.segmented)
                .frame(width: 180)

                Spacer()

                if !manager.recentCalls.isEmpty {
                    Button("Xóa") {
                        manager.clearRecentCalls()
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.blue)
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 10)
            .padding(.bottom, 8)

            HStack {
                Text("Gần đây")
                    .font(.system(size: 30, weight: .bold))
                    .foregroundStyle(Color.black)
                Spacer()
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 8)

            Divider()

            if recentFilterMissedOnly || manager.recentCalls.isEmpty {
                Spacer()
                VStack(spacing: 8) {
                    Image(systemName: "phone.fill")
                        .font(.system(size: 34))
                        .foregroundStyle(Color(white: 0.78))
                    Text(recentFilterMissedOnly ? "Không có cuộc gọi nhỡ" : "Chưa có cuộc gọi gần đây")
                        .font(.subheadline)
                        .foregroundStyle(Color.secondary)
                }
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(manager.recentCalls) { call in
                            Button {
                                manager.placeRealCall(
                                    phoneNumber: call.phoneNumber,
                                    displayName: call.displayName,
                                    label: call.label
                                )
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "phone.arrow.up.right.fill")
                                        .font(.system(size: 13))
                                        .foregroundStyle(Color(white: 0.62))
                                        .frame(width: 18)

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(call.displayName)
                                            .font(.system(size: 16, weight: .semibold))
                                            .foregroundStyle(Color.black)
                                            .lineLimit(1)
                                        Text(call.label)
                                            .font(.system(size: 13))
                                            .foregroundStyle(Color.secondary)
                                    }

                                    Spacer()

                                    Text(formatCallDate(call.date))
                                        .font(.system(size: 13))
                                        .foregroundStyle(Color.secondary)
                                }
                                .padding(.horizontal, 18)
                                .padding(.vertical, 11)
                            }
                            .buttonStyle(.plain)

                            Divider()
                                .padding(.leading, 48)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Tab Danh bạ
    private var contactsTabContent: some View {
        let filteredContacts: [DialerContactItem] = {
            let q = contactSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
            if q.isEmpty { return contactsStore.contacts }
            return contactsStore.contacts.filter {
                $0.fullName.localizedCaseInsensitiveContains(q)
                    || $0.phoneNumber.localizedCaseInsensitiveContains(q)
            }
        }()

        return VStack(spacing: 0) {
            HStack {
                Text("Danh bạ")
                    .font(.system(size: 30, weight: .bold))
                    .foregroundStyle(Color.black)
                Spacer()
                if contactsStore.authorizationStatus == .authorized {
                    Button {
                        contactsStore.loadContacts()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Color.blue)
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 10)
            .padding(.bottom, 8)

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(Color.secondary)
                TextField("Tìm kiếm danh bạ", text: $contactSearchText)
                    .font(.subheadline)
                    .foregroundStyle(Color.black)
                if !contactSearchText.isEmpty {
                    Button {
                        contactSearchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(Color.secondary)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color(white: 0.94))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .padding(.horizontal, 18)
            .padding(.bottom, 10)

            Divider()

            if contactsStore.authorizationStatus != .authorized {
                Spacer()
                VStack(spacing: 12) {
                    Image(systemName: "person.crop.circle.badge.checkmark")
                        .font(.system(size: 40))
                        .foregroundStyle(Color.blue)
                    Text("Cho phép truy cập Danh bạ để xem và gọi trực tiếp")
                        .font(.subheadline)
                        .foregroundStyle(Color.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)

                    Button {
                        if contactsStore.authorizationStatus == .notDetermined {
                            contactsStore.requestAccessAndLoad()
                        } else if let settingsUrl = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(settingsUrl)
                        }
                    } label: {
                        Text(contactsStore.authorizationStatus == .notDetermined ? "Cho phép Danh bạ" : "Mở Cài đặt")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 18)
                            .padding(.vertical, 9)
                    }
                    .buttonStyle(.borderedProminent)
                }
                Spacer()
            } else if contactsStore.isLoading {
                Spacer()
                ProgressView("Đang tải danh bạ...")
                Spacer()
            } else if filteredContacts.isEmpty {
                Spacer()
                Text("Không tìm thấy liên hệ")
                    .font(.subheadline)
                    .foregroundStyle(Color.secondary)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(filteredContacts) { item in
                            Button {
                                manager.placeRealCall(
                                    phoneNumber: item.phoneNumber,
                                    displayName: item.fullName,
                                    label: item.label
                                )
                            } label: {
                                HStack(spacing: 12) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.fullName)
                                            .font(.system(size: 16, weight: .semibold))
                                            .foregroundStyle(Color.black)
                                            .lineLimit(1)
                                        Text(item.phoneNumber)
                                            .font(.system(size: 13))
                                            .foregroundStyle(Color.secondary)
                                    }

                                    Spacer()

                                    Image(systemName: "phone.fill")
                                        .font(.system(size: 14))
                                        .foregroundStyle(Color(red: 0.20, green: 0.78, blue: 0.35))
                                        .frame(width: 32, height: 32)
                                        .background(Color(red: 0.20, green: 0.78, blue: 0.35).opacity(0.12))
                                        .clipShape(Circle())
                                }
                                .padding(.horizontal, 18)
                                .padding(.vertical, 10)
                            }
                            .buttonStyle(.plain)

                            Divider()
                                .padding(.leading, 18)
                        }
                    }
                }
            }
        }
        .onAppear {
            if contactsStore.authorizationStatus == .notDetermined {
                contactsStore.requestAccessAndLoad()
            } else if contactsStore.authorizationStatus == .authorized && contactsStore.contacts.isEmpty {
                contactsStore.loadContacts()
            }
        }
    }

    // MARK: - Thanh điều hướng nổi phía dưới
    private var bottomFloatingNavigationBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 0) {
                tabPillButton(icon: "clock.fill", title: "Cuộc gọi", tab: .recents)
                tabPillButton(icon: "person.crop.circle.fill", title: "Danh bạ", tab: .contacts)
                tabPillButton(icon: "circle.grid.3x3.fill", title: "Bàn phím", tab: .keypad)
            }
            .padding(4)
            .background(Color.white)
            .clipShape(Capsule())
            .overlay(
                Capsule()
                    .stroke(Color.black.opacity(0.04), lineWidth: 0.6)
            )
            .shadow(color: Color.black.opacity(0.08), radius: 14, x: 0, y: 4)

            Button {
                selectedTab = .contacts
                if contactsStore.authorizationStatus == .notDetermined {
                    contactsStore.requestAccessAndLoad()
                }
            } label: {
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
            .buttonStyle(.plain)
        }
    }

    private func tabPillButton(icon: String, title: String, tab: DialerTab) -> some View {
        let isSelected = (selectedTab == tab)
        let tint: Color = isSelected ? Color(red: 0.0, green: 0.48, blue: 1.0) : Color.black

        return Button {
            selectedTab = tab
            if tab == .contacts && contactsStore.authorizationStatus == .notDetermined {
                contactsStore.requestAccessAndLoad()
            }
        } label: {
            VStack(spacing: 3) {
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
        .buttonStyle(.plain)
    }

    private func formatCallDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        if Calendar.current.isDateInToday(date) {
            formatter.dateFormat = "HH:mm"
        } else {
            formatter.dateFormat = "dd/MM"
        }
        return formatter.string(from: date)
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
