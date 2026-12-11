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
    let isMissed: Bool

    init(
        id: UUID = UUID(),
        displayName: String,
        phoneNumber: String,
        date: Date = Date(),
        label: String = "di động",
        isMissed: Bool = false
    ) {
        self.id = id
        self.displayName = displayName
        self.phoneNumber = phoneNumber
        self.date = date
        self.label = label
        self.isMissed = isMissed
    }
}

struct DialerContactItem: Identifiable, Equatable {
    let id: String
    let fullName: String
    let phoneNumber: String
    let label: String
    let initials: String
    let sortSection: String
    let thumbnailData: Data?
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
                CNContactPhoneNumbersKey as CNKeyDescriptor,
                CNContactThumbnailImageDataKey as CNKeyDescriptor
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
                let initials = Self.makeInitials(from: fullName)
                let section = Self.makeSectionKey(from: fullName)

                loaded.append(
                    DialerContactItem(
                        id: contact.identifier,
                        fullName: fullName,
                        phoneNumber: rawNum,
                        label: localizedLabel.isEmpty ? "di động" : localizedLabel,
                        initials: initials,
                        sortSection: section,
                        thumbnailData: contact.thumbnailImageData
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

    func lookupContact(for phoneNumber: String) -> DialerContactItem? {
        let targetDigits = phoneNumber.filter { $0.isNumber }
        guard targetDigits.count >= 6 else { return nil }
        for c in contacts {
            let digits = c.phoneNumber.filter { $0.isNumber }
            if digits == targetDigits || digits.hasSuffix(targetDigits) || targetDigits.hasSuffix(digits) {
                return c
            }
        }
        return nil
    }

    nonisolated static func makeInitials(from name: String) -> String {
        let words = name.split(separator: " ").filter { !$0.isEmpty }
        guard let first = words.first else { return "#" }
        let firstChar = String(first.prefix(1)).uppercased()
        if words.count >= 2, let second = words.dropFirst().first {
            let secondChar = String(second.prefix(1)).uppercased()
            if firstChar.count == 1 && first.count == 1 && secondChar.rangeOfCharacter(from: .letters) != nil {
                return firstChar + secondChar
            }
        }
        return firstChar
    }

    nonisolated static func makeSectionKey(from name: String) -> String {
        guard let firstChar = name.trimmingCharacters(in: .whitespacesAndNewlines).first else { return "#" }
        let upper = String(firstChar).uppercased()
        let allowed = Set(["A", "Ă", "Â", "B", "C", "D", "Đ", "E", "Ê", "F", "G", "H", "I", "J", "K", "L", "M", "N", "O", "Ô", "Ơ", "P", "Q", "R", "S", "T", "U", "Ư", "V", "W", "X", "Y", "Z"])
        if allowed.contains(upper) { return upper }
        let folded = upper.folding(options: .diacriticInsensitive, locale: Locale(identifier: "vi_VN"))
        if let f = folded.first, allowed.contains(String(f)) {
            return String(f)
        }
        return "#"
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
    private let myCardNameKey = "DOC_TRUYEN_DISGUISE_MY_CARD_NAME"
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

    @Published var myCardName: String {
        didSet {
            UserDefaults.standard.set(myCardName, forKey: myCardNameKey)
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
        self.myCardName = defaults.string(forKey: myCardNameKey) ?? "Thẻ của tôi"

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

    func attemptSecretDoubleTapUnlock() {
        guard enteredDigits == effectiveUnlockCode else { return }
        let successGen = UINotificationFeedbackGenerator()
        successGen.notificationOccurred(.success)
        unlock()
    }

    func pressCallButton() {
        let generator = UIImpactFeedbackGenerator(style: .medium)
        generator.impactOccurred()

        let dialable = enteredDigits.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !dialable.isEmpty else { return }

        let matched = DialerContactsStore.shared.lookupContact(for: dialable)
        placeRealCall(
            phoneNumber: dialable,
            displayName: matched?.fullName ?? dialable,
            label: matched?.label ?? "di động"
        )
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

    func removeRecentCall(_ id: UUID) {
        recentCalls.removeAll { $0.id == id }
        saveRecentCalls()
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

// MARK: - Cài đặt nhanh ngụy trang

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

                        VStack(alignment: .leading, spacing: 4) {
                            Text("Tên hiển thị Thẻ của tôi (tab Danh bạ):")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            TextField("Nhập tên hiển thị...", text: $disguiseManager.myCardName)
                                .font(.subheadline)
                                .padding(8)
                                .background(Color(.secondarySystemBackground))
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                        }

                        Toggle("Hiện bàn phím ngay khi vừa mở app", isOn: $disguiseManager.lockOnLaunch)
                            .font(.subheadline)

                        Toggle("Tự tạm dừng video khi ẩn app", isOn: $disguiseManager.pauseYouTubeOnDisguise)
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

// MARK: - Giao diện Điện thoại iOS 26 (Cuộc gọi / Liên hệ / Bàn phím)

struct DialerDisguiseOverlayView: View {
    enum DialerTab {
        case recents
        case contacts
        case keypad
    }

    @ObservedObject private var manager = DialerDisguiseManager.shared
    @ObservedObject private var contactsStore = DialerContactsStore.shared
    @State private var selectedTab: DialerTab = .keypad
    @State private var showSearchBar: Bool = false
    @State private var contactSearchText: String = ""
    @State private var recentFilterMissedOnly: Bool = false
    @State private var isEditingRecents: Bool = false

    private let vietnameseIndexLetters: [String] = [
        "A", "Ă", "Â", "B", "C", "D", "Đ", "E", "Ê", "F", "G", "H", "I", "J",
        "K", "L", "M", "N", "O", "Ô", "Ơ", "P", "Q", "R", "S", "T", "U", "Ư",
        "V", "W", "X", "Y", "Z", "#"
    ]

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

            Group {
                switch selectedTab {
                case .keypad:
                    keypadTabContent
                        .padding(.bottom, 80)
                case .contacts:
                    contactsTabContent
                case .recents:
                    recentsTabContent
                }
            }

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

            Color.white.opacity(0.001)
                .frame(width: keySize + 14, height: keySize)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) {
                    manager.attemptSecretDoubleTapUnlock()
                }
        }
    }

    // MARK: - Tab Cuộc gọi (Thiết kế chuẩn iOS 26 giống ảnh mẫu)
    private var recentsTabContent: some View {
        let visibleCalls = recentFilterMissedOnly
            ? manager.recentCalls.filter { $0.isMissed }
            : manager.recentCalls

        return VStack(spacing: 0) {
            HStack {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        isEditingRecents.toggle()
                    }
                } label: {
                    Text(isEditingRecents ? "Xong" : "Sửa")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(Color.black)
                        .padding(.horizontal, 18)
                        .frame(height: 44)
                        .background(Color.white)
                        .clipShape(Capsule())
                        .overlay(Capsule().stroke(Color.black.opacity(0.04), lineWidth: 0.6))
                        .shadow(color: Color.black.opacity(0.07), radius: 10, x: 0, y: 3)
                }
                .buttonStyle(.plain)

                Spacer()

                Text("Cuộc gọi")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Color.black)

                Spacer()

                Menu {
                    Button {
                        recentFilterMissedOnly = false
                    } label: {
                        Label("Tất cả cuộc gọi", systemImage: recentFilterMissedOnly ? "circle" : "checkmark")
                    }
                    Button {
                        recentFilterMissedOnly = true
                    } label: {
                        Label("Cuộc gọi nhỡ", systemImage: recentFilterMissedOnly ? "checkmark" : "circle")
                    }
                    if !manager.recentCalls.isEmpty {
                        Divider()
                        Button(role: .destructive) {
                            manager.clearRecentCalls()
                            isEditingRecents = false
                        } label: {
                            Label("Xóa tất cả lịch sử", systemImage: "trash")
                        }
                    }
                } label: {
                    Image(systemName: "line.3.horizontal.decrease")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(recentFilterMissedOnly ? Color.blue : Color.black)
                        .frame(width: 44, height: 44)
                        .background(Color.white)
                        .clipShape(Circle())
                        .overlay(Circle().stroke(Color.black.opacity(0.04), lineWidth: 0.6))
                        .shadow(color: Color.black.opacity(0.07), radius: 10, x: 0, y: 3)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 12)

            if visibleCalls.isEmpty {
                Spacer()
                VStack(spacing: 10) {
                    Image(systemName: "clock.fill")
                        .font(.system(size: 36))
                        .foregroundStyle(Color(white: 0.80))
                    Text(recentFilterMissedOnly ? "Không có cuộc gọi nhỡ" : "Chưa có cuộc gọi gần đây")
                        .font(.subheadline)
                        .foregroundStyle(Color.secondary)
                }
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(visibleCalls) { call in
                            recentCallRow(call)
                            Divider()
                                .padding(.leading, 74)
                        }
                    }
                    .padding(.bottom, 96)
                }
            }
        }
    }

    private func recentCallRow(_ call: DialerRecentCall) -> some View {
        let matchedContact = contactsStore.lookupContact(for: call.phoneNumber)
        let initials = matchedContact?.initials ?? DialerContactsStore.makeInitials(from: call.displayName)

        return HStack(spacing: 12) {
            if isEditingRecents {
                Button {
                    withAnimation {
                        manager.removeRecentCall(call.id)
                    }
                } label: {
                    Image(systemName: "minus.circle.fill")
                        .font(.system(size: 21))
                        .foregroundStyle(Color.red)
                }
                .buttonStyle(.plain)
            }

            avatarView(initials: initials, thumbnailData: matchedContact?.thumbnailData, size: 46)

            Button {
                manager.placeRealCall(
                    phoneNumber: call.phoneNumber,
                    displayName: call.displayName,
                    label: call.label
                )
            } label: {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(call.displayName)
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(call.isMissed ? Color.red : Color.black)
                            .lineLimit(1)

                        HStack(spacing: 4) {
                            Image(systemName: call.isMissed ? "arrow.down.left" : "arrow.up.right")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Color(white: 0.56))

                            Text(manager.simBadgeText.isEmpty ? "V" : manager.simBadgeText)
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(Color.white)
                                .frame(width: 14, height: 14)
                                .background(Color(white: 0.62))
                                .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))

                            Text(call.label)
                                .font(.system(size: 14))
                                .foregroundStyle(Color(white: 0.52))
                                .lineLimit(1)
                        }
                    }

                    Spacer(minLength: 4)

                    Text(formatCallDate(call.date))
                        .font(.system(size: 15))
                        .foregroundStyle(Color(white: 0.52))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                manager.placeRealCall(
                    phoneNumber: call.phoneNumber,
                    displayName: call.displayName,
                    label: call.label
                )
            } label: {
                Image(systemName: "phone.fill")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Color(red: 0.0, green: 0.48, blue: 1.0))
                    .frame(width: 42, height: 42)
                    .background(Color(white: 0.95))
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    // MARK: - Tab Danh bạ / Liên hệ (Thiết kế chuẩn iOS 26 giống ảnh mẫu)
    private var contactsTabContent: some View {
        let filteredContacts: [DialerContactItem] = {
            let q = contactSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
            if q.isEmpty { return contactsStore.contacts }
            return contactsStore.contacts.filter {
                $0.fullName.localizedCaseInsensitiveContains(q)
                    || $0.phoneNumber.localizedCaseInsensitiveContains(q)
            }
        }()

        let groupedDict = Dictionary(grouping: filteredContacts, by: { $0.sortSection })
        let sortedSections = vietnameseIndexLetters.filter { groupedDict[$0] != nil }

        return VStack(spacing: 0) {
            HStack {
                Button {
                    selectedTab = .recents
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(Color.black)
                        .frame(width: 44, height: 44)
                        .background(Color.white)
                        .clipShape(Circle())
                        .overlay(Circle().stroke(Color.black.opacity(0.04), lineWidth: 0.6))
                        .shadow(color: Color.black.opacity(0.07), radius: 10, x: 0, y: 3)
                }
                .buttonStyle(.plain)

                Spacer()

                Text("Liên hệ")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Color.black)

                Spacer()

                Button {
                    contactsStore.loadContacts()
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 19, weight: .medium))
                        .foregroundStyle(Color.black)
                        .frame(width: 44, height: 44)
                        .background(Color.white)
                        .clipShape(Circle())
                        .overlay(Circle().stroke(Color.black.opacity(0.04), lineWidth: 0.6))
                        .shadow(color: Color.black.opacity(0.07), radius: 10, x: 0, y: 3)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 8)

            if showSearchBar {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(Color.secondary)
                    TextField("Tìm kiếm liên hệ", text: $contactSearchText)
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
                    Button("Hủy") {
                        contactSearchText = ""
                        showSearchBar = false
                    }
                    .font(.subheadline)
                    .foregroundStyle(Color.blue)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color(white: 0.94))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
            }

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
            } else if contactsStore.isLoading && contactsStore.contacts.isEmpty {
                Spacer()
                ProgressView("Đang tải liên hệ...")
                Spacer()
            } else {
                ScrollViewReader { scrollProxy in
                    ZStack(alignment: .trailing) {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 0) {
                                // Thẻ của tôi
                                if contactSearchText.isEmpty {
                                    HStack(spacing: 12) {
                                        avatarView(
                                            initials: DialerContactsStore.makeInitials(from: manager.myCardName),
                                            thumbnailData: nil,
                                            size: 44
                                        )
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(manager.myCardName.isEmpty ? "Thẻ của tôi" : manager.myCardName)
                                                .font(.system(size: 18, weight: .semibold))
                                                .foregroundStyle(Color.black)
                                            Text("Thẻ của tôi")
                                                .font(.system(size: 14))
                                                .foregroundStyle(Color(white: 0.54))
                                        }
                                        Spacer()
                                    }
                                    .padding(.horizontal, 18)
                                    .padding(.vertical, 10)
                                }

                                ForEach(sortedSections, id: \.self) { section in
                                    VStack(alignment: .leading, spacing: 0) {
                                        Text(section)
                                            .font(.system(size: 14, weight: .medium))
                                            .foregroundStyle(Color(white: 0.54))
                                            .padding(.horizontal, 18)
                                            .padding(.top, 10)
                                            .padding(.bottom, 6)
                                            .id(section)

                                        Divider()
                                            .padding(.leading, 18)
                                            .padding(.trailing, 24)

                                        ForEach(groupedDict[section] ?? []) { item in
                                            Button {
                                                manager.placeRealCall(
                                                    phoneNumber: item.phoneNumber,
                                                    displayName: item.fullName,
                                                    label: item.label
                                                )
                                            } label: {
                                                HStack(spacing: 12) {
                                                    avatarView(initials: item.initials, thumbnailData: item.thumbnailData, size: 42)

                                                    Text(item.fullName)
                                                        .font(.system(size: 17, weight: .semibold))
                                                        .foregroundStyle(Color.black)
                                                        .lineLimit(1)

                                                    Spacer(minLength: 20)
                                                }
                                                .padding(.horizontal, 18)
                                                .padding(.vertical, 9)
                                                .contentShape(Rectangle())
                                            }
                                            .buttonStyle(.plain)

                                            Divider()
                                                .padding(.leading, 72)
                                                .padding(.trailing, 24)
                                        }
                                    }
                                }
                            }
                            .padding(.bottom, 96)
                        }

                        // Thanh chữ cái A-Z bên phải giống iOS
                        VStack(spacing: 0.5) {
                            ForEach(vietnameseIndexLetters, id: \.self) { letter in
                                Button {
                                    if groupedDict[letter] != nil {
                                        withAnimation(.easeOut(duration: 0.15)) {
                                            scrollProxy.scrollTo(letter, anchor: .top)
                                        }
                                    }
                                } label: {
                                    Text(letter)
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(Color(red: 0.0, green: 0.48, blue: 1.0))
                                        .frame(width: 18, height: 14)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.trailing, 2)
                        .padding(.bottom, 70)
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

    // MARK: - Avatar tròn xanh tím giống iOS 26
    private func avatarView(initials: String, thumbnailData: Data?, size: CGFloat) -> some View {
        Group {
            if let data = thumbnailData, let uiImg = UIImage(data: data) {
                Image(uiImage: uiImg)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .clipShape(Circle())
            } else {
                ZStack {
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color(red: 0.62, green: 0.68, blue: 0.84),
                                    Color(red: 0.44, green: 0.50, blue: 0.72)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .frame(width: size, height: size)

                    Text(initials)
                        .font(.system(size: size * 0.42, weight: .semibold, design: .rounded))
                        .foregroundStyle(Color.white)
                }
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
            .background(Color.white.opacity(0.96))
            .clipShape(Capsule())
            .overlay(
                Capsule()
                    .stroke(Color.black.opacity(0.05), lineWidth: 0.6)
            )
            .shadow(color: Color.black.opacity(0.10), radius: 14, x: 0, y: 4)

            Button {
                selectedTab = .contacts
                showSearchBar = true
                if contactsStore.authorizationStatus == .notDetermined {
                    contactsStore.requestAccessAndLoad()
                }
            } label: {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 21, weight: .medium))
                    .foregroundStyle(Color.black)
                    .frame(width: 60, height: 60)
                    .background(Color.white.opacity(0.96))
                    .clipShape(Circle())
                    .overlay(
                        Circle()
                            .stroke(Color.black.opacity(0.05), lineWidth: 0.6)
                    )
                    .shadow(color: Color.black.opacity(0.10), radius: 14, x: 0, y: 4)
            }
            .buttonStyle(.plain)
        }
    }

    private func tabPillButton(icon: String, title: String, tab: DialerTab) -> some View {
        let isSelected = (selectedTab == tab)
        let tint: Color = isSelected ? Color(red: 0.0, green: 0.48, blue: 1.0) : Color.black

        return Button {
            selectedTab = tab
            if tab != .contacts {
                showSearchBar = false
            }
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
        let cal = Calendar.current
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "vi_VN")
        if cal.isDateInToday(date) {
            formatter.dateFormat = "HH:mm"
            return formatter.string(from: date)
        } else if cal.isDateInYesterday(date) {
            return "Hôm qua"
        } else if let days = cal.dateComponents([.day], from: date, to: Date()).day, days < 7 {
            formatter.dateFormat = "EEEE"
            return formatter.string(from: date).capitalized
        } else {
            formatter.dateFormat = "dd/MM/yy"
            return formatter.string(from: date)
        }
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
