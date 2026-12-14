import SwiftUI
import UIKit

@MainActor
final class Game2048Engine: ObservableObject {
    enum Direction {
        case up, down, left, right
    }

    private struct SavedSnapshot: Codable {
        var grid: [[Int]]
        var score: Int
        var hasWon: Bool
        var keepPlayingAfterWin: Bool
    }

    private let stateKey = "DOC_TRUYEN_2048_STATE_V1"
    private let highScoreKey = "DOC_TRUYEN_2048_HIGH_SCORE_V1"

    @Published var grid: [[Int]] = Array(repeating: Array(repeating: 0, count: 4), count: 4)
    @Published var score: Int = 0
    @Published var highScore: Int = 0
    @Published var isGameOver: Bool = false
    @Published var showWinBanner: Bool = false
    @Published var canUndo: Bool = false
    @Published var lastSpawnedPos: (Int, Int)? = nil
    @Published var mergedPositions: Set<String> = []

    private var hasWon: Bool = false
    private var keepPlayingAfterWin: Bool = false
    private var previousGrid: [[Int]]?
    private var previousScore: Int = 0

    init() {
        highScore = UserDefaults.standard.integer(forKey: highScoreKey)
        if !loadSavedGame() {
            startNewGame(withHaptic: false)
        }
    }

    func startNewGame(withHaptic: Bool = true) {
        grid = Array(repeating: Array(repeating: 0, count: 4), count: 4)
        score = 0
        isGameOver = false
        hasWon = false
        keepPlayingAfterWin = false
        showWinBanner = false
        previousGrid = nil
        previousScore = 0
        canUndo = false
        mergedPositions.removeAll()
        lastSpawnedPos = nil

        spawnRandomTile()
        spawnRandomTile()
        saveCurrentGame()

        if withHaptic {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        }
    }

    func continueAfterWin() {
        keepPlayingAfterWin = true
        showWinBanner = false
        saveCurrentGame()
    }

    func undo() {
        guard let prev = previousGrid else { return }
        withAnimation(.spring(response: 0.16, dampingFraction: 0.84)) {
            grid = prev
            score = previousScore
            isGameOver = false
            previousGrid = nil
            canUndo = false
            mergedPositions.removeAll()
            lastSpawnedPos = nil
        }
        saveCurrentGame()
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    func move(_ direction: Direction) {
        guard !isGameOver, !showWinBanner else { return }

        let oldGrid = grid
        let oldScore = score
        var newGrid = grid
        var gained = 0
        var newMerged: Set<String> = []

        switch direction {
        case .left:
            for r in 0..<4 {
                let res = slideAndMerge(line: newGrid[r])
                newGrid[r] = res.line
                gained += res.gained
                for c in res.mergedIndices {
                    newMerged.insert("\(r)-\(c)")
                }
            }
        case .right:
            for r in 0..<4 {
                let res = slideAndMerge(line: newGrid[r].reversed())
                newGrid[r] = res.line.reversed()
                gained += res.gained
                for idx in res.mergedIndices {
                    newMerged.insert("\(r)-\(3 - idx)")
                }
            }
        case .up:
            for c in 0..<4 {
                let col = (0..<4).map { newGrid[$0][c] }
                let res = slideAndMerge(line: col)
                for r in 0..<4 { newGrid[r][c] = res.line[r] }
                gained += res.gained
                for r in res.mergedIndices {
                    newMerged.insert("\(r)-\(c)")
                }
            }
        case .down:
            for c in 0..<4 {
                let col = (0..<4).reversed().map { newGrid[$0][c] }
                let res = slideAndMerge(line: col)
                let restored = Array(res.line.reversed())
                for r in 0..<4 { newGrid[r][c] = restored[r] }
                gained += res.gained
                for idx in res.mergedIndices {
                    newMerged.insert("\(3 - idx)-\(c)")
                }
            }
        }

        guard newGrid != oldGrid else { return }

        previousGrid = oldGrid
        previousScore = oldScore
        canUndo = true

        withAnimation(.spring(response: 0.16, dampingFraction: 0.84)) {
            grid = newGrid
            score += gained
            mergedPositions = newMerged
            if score > highScore {
                highScore = score
                UserDefaults.standard.set(highScore, forKey: highScoreKey)
            }
            spawnRandomTile()
        }

        if !hasWon && contains2048() {
            hasWon = true
            if !keepPlayingAfterWin {
                showWinBanner = true
            }
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        } else if !canMoveAnyDirection() {
            isGameOver = true
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
        } else if gained > 0 {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        } else {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }

        saveCurrentGame()
    }

    private func slideAndMerge(line: [Int]) -> (line: [Int], gained: Int, mergedIndices: [Int]) {
        let nonZero = line.filter { $0 != 0 }
        var result: [Int] = []
        var mergedIndices: [Int] = []
        var gained = 0
        var i = 0

        while i < nonZero.count {
            if i + 1 < nonZero.count && nonZero[i] == nonZero[i + 1] {
                let val = nonZero[i] * 2
                mergedIndices.append(result.count)
                result.append(val)
                gained += val
                i += 2
            } else {
                result.append(nonZero[i])
                i += 1
            }
        }

        while result.count < 4 {
            result.append(0)
        }
        return (result, gained, mergedIndices)
    }

    private func spawnRandomTile() {
        var empty: [(Int, Int)] = []
        for r in 0..<4 {
            for c in 0..<4 where grid[r][c] == 0 {
                empty.append((r, c))
            }
        }
        guard let pick = empty.randomElement() else {
            lastSpawnedPos = nil
            return
        }
        grid[pick.0][pick.1] = (Int.random(in: 0..<10) == 0) ? 4 : 2
        lastSpawnedPos = pick
    }

    private func contains2048() -> Bool {
        for r in 0..<4 {
            for c in 0..<4 where grid[r][c] >= 2048 {
                return true
            }
        }
        return false
    }

    private func canMoveAnyDirection() -> Bool {
        for r in 0..<4 {
            for c in 0..<4 {
                let val = grid[r][c]
                if val == 0 { return true }
                if r + 1 < 4 && grid[r + 1][c] == val { return true }
                if c + 1 < 4 && grid[r][c + 1] == val { return true }
            }
        }
        return false
    }

    private func saveCurrentGame() {
        let snap = SavedSnapshot(
            grid: grid,
            score: score,
            hasWon: hasWon,
            keepPlayingAfterWin: keepPlayingAfterWin
        )
        if let data = try? JSONEncoder().encode(snap) {
            UserDefaults.standard.set(data, forKey: stateKey)
        }
    }

    private func loadSavedGame() -> Bool {
        guard let data = UserDefaults.standard.data(forKey: stateKey),
              let snap = try? JSONDecoder().decode(SavedSnapshot.self, from: data),
              snap.grid.count == 4,
              snap.grid.allSatisfy({ $0.count == 4 }) else {
            return false
        }
        let totalCells = snap.grid.flatMap { $0 }.reduce(0, +)
        guard totalCells > 0 else { return false }

        grid = snap.grid
        score = snap.score
        hasWon = snap.hasWon
        keepPlayingAfterWin = snap.keepPlayingAfterWin
        isGameOver = !canMoveAnyDirection()
        showWinBanner = false
        return true
    }
}

struct AntiSleepGameView: View {
    @StateObject private var engine = Game2048Engine()
    @ObservedObject private var router = AppHubRouter.shared
    @ObservedObject private var disguiseManager = DialerDisguiseManager.shared
    @State private var showResetConfirm: Bool = false

    var body: some View {
        VStack(spacing: 0) {
            topControlBar

            ScrollView(showsIndicators: false) {
                VStack(spacing: 18) {
                    headerScoreSection
                        .padding(.top, 14)

                    boardSection

                    actionButtonsRow

                    Text("Vuốt lên, xuống, trái, phải để gộp các ô giống nhau thành 2048")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.55))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 12)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
        }
        .background(Color(red: 0.09, green: 0.09, blue: 0.11).ignoresSafeArea())
        .preferredColorScheme(.dark)
        .confirmationDialog("Chơi ván 2048 mới?", isPresented: $showResetConfirm, titleVisibility: .visible) {
            Button("Bắt đầu ván mới", role: .destructive) {
                engine.startNewGame()
            }
            Button("Hủy", role: .cancel) {}
        }
    }

    private var headerScoreSection: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("2048")
                    .font(.system(size: 38, weight: .black, design: .rounded))
                    .foregroundStyle(Color(red: 0.98, green: 0.78, blue: 0.28))
                Text("Tự lưu ván chơi khi chuyển app")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.58))
            }

            Spacer()

            scoreBox(title: "ĐIỂM", value: engine.score, accent: Color.white)
            scoreBox(title: "KỶ LỤC", value: engine.highScore, accent: Color(red: 0.98, green: 0.78, blue: 0.28))
        }
    }

    private func scoreBox(title: String, value: Int, accent: Color) -> some View {
        VStack(spacing: 2) {
            Text(title)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(Color.white.opacity(0.55))
            Text("\(value)")
                .font(.system(size: 19, weight: .black, design: .rounded))
                .foregroundStyle(accent)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(minWidth: 78)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color.white.opacity(0.08))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.white.opacity(0.10), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var boardSection: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, 400)
            let spacing: CGFloat = 10
            let padding: CGFloat = 10
            let tileSide = (side - padding * 2 - spacing * 3) / 4

            ZStack {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color(red: 0.16, green: 0.15, blue: 0.18))
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .stroke(Color.white.opacity(0.08), lineWidth: 1)
                    )

                VStack(spacing: spacing) {
                    ForEach(0..<4, id: \.self) { row in
                        HStack(spacing: spacing) {
                            ForEach(0..<4, id: \.self) { col in
                                tileCell(
                                    value: engine.grid[row][col],
                                    row: row,
                                    col: col,
                                    size: tileSide
                                )
                            }
                        }
                    }
                }
                .padding(padding)

                if engine.showWinBanner {
                    winOverlay
                } else if engine.isGameOver {
                    gameOverOverlay
                }
            }
            .frame(width: side, height: side)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 22, coordinateSpace: .local)
                    .onEnded { value in
                        let dx = value.translation.width
                        let dy = value.translation.height
                        if abs(dx) > abs(dy) {
                            engine.move(dx > 0 ? .right : .left)
                        } else {
                            engine.move(dy > 0 ? .down : .up)
                        }
                    }
            )
        }
        .aspectRatio(1, contentMode: .fit)
        .frame(maxWidth: 400)
    }

    private func tileCell(value: Int, row: Int, col: Int, size: CGFloat) -> some View {
        let isMerged = engine.mergedPositions.contains("\(row)-\(col)")
        let isSpawned = (engine.lastSpawnedPos?.0 == row && engine.lastSpawnedPos?.1 == col)
        let style = tileStyle(for: value)

        return ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(style.bg)
                .shadow(
                    color: value >= 2048 ? Color.yellow.opacity(0.42) : Color.clear,
                    radius: value >= 2048 ? 10 : 0
                )

            if value > 0 {
                Text("\(value)")
                    .font(.system(size: tileFontSize(for: value, cellSize: size), weight: .black, design: .rounded))
                    .foregroundStyle(style.fg)
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
            }
        }
        .frame(width: size, height: size)
        .scaleEffect(isMerged ? 1.06 : (isSpawned ? 0.96 : 1.0))
        .animation(.spring(response: 0.16, dampingFraction: 0.72), value: value)
    }

    private var actionButtonsRow: some View {
        HStack(spacing: 12) {
            Button {
                engine.undo()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.system(size: 14, weight: .bold))
                    Text("Hoàn tác")
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(engine.canUndo ? Color.white.opacity(0.14) : Color.white.opacity(0.05))
                .foregroundStyle(engine.canUndo ? Color.white : Color.white.opacity(0.32))
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .disabled(!engine.canUndo)

            Button {
                if engine.score > 0 && !engine.isGameOver {
                    showResetConfirm = true
                } else {
                    engine.startNewGame()
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 14, weight: .bold))
                    Text("Chơi mới")
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(Color(red: 0.94, green: 0.56, blue: 0.18))
                .foregroundStyle(Color.white)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
        }
        .frame(maxWidth: 400)
    }

    private var winOverlay: some View {
        VStack(spacing: 12) {
            Text("CHÚC MỪNG 2048!")
                .font(.system(size: 24, weight: .black, design: .rounded))
                .foregroundStyle(Color(red: 1.0, green: 0.84, blue: 0.25))

            Text("Anh hai đã ghép thành công ô 2048")
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.85))

            HStack(spacing: 10) {
                Button {
                    engine.continueAfterWin()
                } label: {
                    Text("Chơi tiếp")
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                        .padding(.horizontal, 18)
                        .padding(.vertical, 10)
                        .background(Color.green)
                        .foregroundStyle(Color.white)
                        .clipShape(Capsule())
                }

                Button {
                    engine.startNewGame()
                } label: {
                    Text("Ván mới")
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                        .padding(.horizontal, 18)
                        .padding(.vertical, 10)
                        .background(Color.white.opacity(0.18))
                        .foregroundStyle(Color.white)
                        .clipShape(Capsule())
                }
            }
            .padding(.top, 4)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.opacity(0.76))
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var gameOverOverlay: some View {
        VStack(spacing: 12) {
            Text("HẾT NƯỚC ĐI")
                .font(.system(size: 24, weight: .black, design: .rounded))
                .foregroundStyle(Color(red: 1.0, green: 0.36, blue: 0.42))

            Text("Điểm: \(engine.score) • Kỷ lục: \(engine.highScore)")
                .font(.system(size: 14, weight: .semibold, design: .rounded))
                .foregroundStyle(Color.white.opacity(0.88))

            HStack(spacing: 10) {
                if engine.canUndo {
                    Button {
                        engine.undo()
                    } label: {
                        Text("Lùi 1 bước")
                            .font(.system(size: 14, weight: .bold, design: .rounded))
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background(Color.white.opacity(0.18))
                            .foregroundStyle(Color.white)
                            .clipShape(Capsule())
                    }
                }

                Button {
                    engine.startNewGame()
                } label: {
                    Text("Chơi lại")
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                        .padding(.horizontal, 20)
                        .padding(.vertical, 10)
                        .background(Color(red: 0.94, green: 0.56, blue: 0.18))
                        .foregroundStyle(Color.white)
                        .clipShape(Capsule())
                }
            }
            .padding(.top, 4)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.opacity(0.76))
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func tileFontSize(for value: Int, cellSize: CGFloat) -> CGFloat {
        switch value {
        case 0..<100: return cellSize * 0.42
        case 100..<1000: return cellSize * 0.34
        case 1000..<10000: return cellSize * 0.27
        default: return cellSize * 0.22
        }
    }

    private func tileStyle(for value: Int) -> (bg: Color, fg: Color) {
        switch value {
        case 0:
            return (Color.white.opacity(0.06), Color.clear)
        case 2:
            return (Color(red: 0.93, green: 0.89, blue: 0.85), Color(red: 0.28, green: 0.25, blue: 0.22))
        case 4:
            return (Color(red: 0.93, green: 0.87, blue: 0.78), Color(red: 0.28, green: 0.25, blue: 0.22))
        case 8:
            return (Color(red: 0.95, green: 0.69, blue: 0.47), Color.white)
        case 16:
            return (Color(red: 0.96, green: 0.58, blue: 0.39), Color.white)
        case 32:
            return (Color(red: 0.96, green: 0.48, blue: 0.37), Color.white)
        case 64:
            return (Color(red: 0.96, green: 0.37, blue: 0.23), Color.white)
        case 128:
            return (Color(red: 0.93, green: 0.81, blue: 0.45), Color.white)
        case 256:
            return (Color(red: 0.93, green: 0.80, blue: 0.38), Color.white)
        case 512:
            return (Color(red: 0.93, green: 0.78, blue: 0.31), Color.white)
        case 1024:
            return (Color(red: 0.93, green: 0.77, blue: 0.25), Color.white)
        case 2048:
            return (Color(red: 0.93, green: 0.76, blue: 0.18), Color.white)
        default:
            return (Color(red: 0.58, green: 0.24, blue: 0.92), Color.white)
        }
    }

    private var topControlBar: some View {
        HStack(spacing: 6) {
            Menu {
                Button { router.switchTo(.reader) } label: { Label("Đọc Truyện AI", systemImage: "book.fill") }
                Button { router.switchTo(.youtube) } label: { Label("YouTube", systemImage: "play.rectangle.fill") }
                Button { router.switchTo(.tiktok) } label: { Label("TikTok", systemImage: "music.note") }
                Button { router.switchTo(.facebook) } label: { Label("Facebook", systemImage: "f.circle.fill") }
                Divider()
                Button { router.switchTo(.hub) } label: { Label("Màn hình chọn ứng dụng", systemImage: "square.grid.2x2.fill") }
            } label: {
                Image(systemName: "square.grid.2x2.fill")
                    .font(.system(size: 13, weight: .bold))
                    .frame(width: 28, height: 28)
                    .background(Color.white.opacity(0.14))
                    .foregroundStyle(Color.white)
                    .clipShape(Circle())
            }

            Button {
                router.switchTo(.reader)
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "book.fill")
                        .font(.system(size: 10, weight: .bold))
                    Text("Truyện")
                        .font(.system(size: 11, weight: .bold))
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(Color.orange.opacity(0.92))
                .foregroundStyle(Color.white)
                .clipShape(Capsule())
            }

            Spacer(minLength: 4)

            Text("2048")
                .font(.system(size: 13, weight: .bold, design: .rounded))
                .foregroundStyle(Color.white.opacity(0.88))

            Spacer(minLength: 4)

            Button {
                disguiseManager.activateDisguise(force: true)
            } label: {
                Image(systemName: "phone.fill")
                    .font(.system(size: 12, weight: .bold))
                    .frame(width: 28, height: 28)
                    .background(Color(red: 0.20, green: 0.78, blue: 0.35))
                    .foregroundStyle(Color.white)
                    .clipShape(Circle())
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color(red: 0.08, green: 0.08, blue: 0.10))
        .overlay(
            Rectangle()
                .fill(Color.white.opacity(0.10))
                .frame(height: 0.5),
            alignment: .bottom
        )
    }
}
