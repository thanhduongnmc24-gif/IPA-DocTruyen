import SwiftUI
import UIKit

@MainActor
final class SpaceShooterGameEngine: ObservableObject {
    static let pauseNotification = Notification.Name("DocTruyenGamePause")

    enum GameState {
        case ready
        case playing
        case paused
        case gameOver
    }

    enum EnemyKind {
        case scout
        case cruiser
        case meteor
    }

    enum PowerUpKind {
        case weapon
        case shield
        case heart
    }

    struct Star {
        var x: CGFloat
        var y: CGFloat
        var speed: CGFloat
        var size: CGFloat
        var opacity: Double
    }

    struct Bullet {
        var x: CGFloat
        var y: CGFloat
        var vx: CGFloat
        var vy: CGFloat
    }

    struct Enemy {
        var x: CGFloat
        var y: CGFloat
        var vx: CGFloat
        var vy: CGFloat
        var radius: CGFloat
        var hp: Int
        var maxHp: Int
        var kind: EnemyKind
    }

    struct PowerUp {
        var x: CGFloat
        var y: CGFloat
        var vy: CGFloat
        var kind: PowerUpKind
    }

    struct Spark {
        var x: CGFloat
        var y: CGFloat
        var vx: CGFloat
        var vy: CGFloat
        var life: Double
        var maxLife: Double
        var color: Color
    }

    private let highScoreKey = "DOC_TRUYEN_GAME_HIGH_SCORE_V1"

    @Published var state: GameState = .ready
    @Published var score: Int = 0
    @Published var highScore: Int = 0
    @Published var lives: Int = 3
    @Published var weaponLevel: Int = 1
    @Published var hasShield: Bool = false
    @Published var wave: Int = 1
    @Published var renderTick: Int = 0

    var arenaSize: CGSize = CGSize(width: 390, height: 680)
    var playerX: CGFloat = 195
    var playerY: CGFloat = 560
    var invulnerableTimer: Double = 0

    var stars: [Star] = []
    var bullets: [Bullet] = []
    var enemies: [Enemy] = []
    var powerUps: [PowerUp] = []
    var sparks: [Spark] = []

    private var fireCooldown: Double = 0
    private var spawnCooldown: Double = 0.6
    private var lastUpdateDate: Date?

    init() {
        highScore = UserDefaults.standard.integer(forKey: highScoreKey)
        seedStars(in: arenaSize)
    }

    func updateArenaSize(_ size: CGSize) {
        guard size.width > 50, size.height > 100 else { return }
        let wasDefault = (stars.isEmpty || abs(arenaSize.width - size.width) > 40)
        arenaSize = size
        if state == .ready {
            playerX = size.width * 0.5
            playerY = size.height * 0.80
        } else {
            playerX = min(max(playerX, 26), size.width - 26)
            playerY = min(max(playerY, size.height * 0.35), size.height - 46)
        }
        if wasDefault {
            seedStars(in: size)
        }
    }

    private func seedStars(in size: CGSize) {
        stars = (0..<52).map { idx in
            let fast = idx % 3 == 0
            return Star(
                x: CGFloat.random(in: 0...max(size.width, 320)),
                y: CGFloat.random(in: 0...max(size.height, 600)),
                speed: fast ? CGFloat.random(in: 110...190) : CGFloat.random(in: 35...85),
                size: fast ? CGFloat.random(in: 1.8...3.0) : CGFloat.random(in: 1.0...1.8),
                opacity: fast ? 0.78 : 0.38
            )
        }
    }

    func startNewGame() {
        score = 0
        lives = 3
        weaponLevel = 1
        hasShield = false
        wave = 1
        invulnerableTimer = 0
        fireCooldown = 0
        spawnCooldown = 0.45
        bullets.removeAll()
        enemies.removeAll()
        powerUps.removeAll()
        sparks.removeAll()
        playerX = arenaSize.width * 0.5
        playerY = arenaSize.height * 0.80
        lastUpdateDate = Date()
        state = .playing
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    func pauseGame() {
        if state == .playing {
            state = .paused
            lastUpdateDate = nil
        }
    }

    func resumeGame() {
        if state == .paused {
            lastUpdateDate = Date()
            state = .playing
        }
    }

    func movePlayer(to point: CGPoint) {
        guard state == .playing else { return }
        let marginX: CGFloat = 24
        let minY: CGFloat = arenaSize.height * 0.25
        let maxY: CGFloat = arenaSize.height - 44
        playerX = min(max(point.x, marginX), arenaSize.width - marginX)
        playerY = min(max(point.y - 36, minY), maxY)
    }

    func tick(now: Date) {
        let dt: Double
        if let last = lastUpdateDate {
            dt = min(max(now.timeIntervalSince(last), 0.001), 0.04)
        } else {
            dt = 1.0 / 60.0
        }
        lastUpdateDate = now

        // Luôn cho sao trôi nhẹ cho sống động
        for i in stars.indices {
            stars[i].y += stars[i].speed * CGFloat(dt) * (state == .playing ? 1.0 : 0.35)
            if stars[i].y > arenaSize.height + 6 {
                stars[i].y = -4
                stars[i].x = CGFloat.random(in: 0...max(arenaSize.width, 320))
            }
        }

        guard state == .playing else {
            renderTick &+= 1
            return
        }

        if invulnerableTimer > 0 {
            invulnerableTimer = max(0, invulnerableTimer - dt)
        }

        wave = max(1, (score / 400) + 1)

        // Tự động bắn đạn laser
        fireCooldown -= dt
        if fireCooldown <= 0 {
            firePlayerBullets()
            let baseRate = max(0.11, 0.20 - Double(wave - 1) * 0.008)
            fireCooldown = (weaponLevel >= 3) ? baseRate * 0.88 : baseRate
        }

        // Sinh địch theo từng đợt tăng dần tốc độ
        spawnCooldown -= dt
        if spawnCooldown <= 0 {
            spawnEnemy()
            let minGap = max(0.24, 0.78 - Double(wave - 1) * 0.055)
            spawnCooldown = Double.random(in: minGap...(minGap + 0.28))
        }

        // Cập nhật đạn
        for i in bullets.indices {
            bullets[i].x += bullets[i].vx * CGFloat(dt)
            bullets[i].y += bullets[i].vy * CGFloat(dt)
        }
        bullets.removeAll { $0.y < -20 || $0.x < -20 || $0.x > arenaSize.width + 20 }

        // Cập nhật địch
        for i in enemies.indices {
            enemies[i].x += enemies[i].vx * CGFloat(dt)
            enemies[i].y += enemies[i].vy * CGFloat(dt)
            if enemies[i].x < enemies[i].radius && enemies[i].vx < 0 {
                enemies[i].vx = -enemies[i].vx
            } else if enemies[i].x > arenaSize.width - enemies[i].radius && enemies[i].vx > 0 {
                enemies[i].vx = -enemies[i].vx
            }
        }
        enemies.removeAll { $0.y > arenaSize.height + 50 }

        // Cập nhật vật phẩm nâng cấp
        for i in powerUps.indices {
            powerUps[i].y += powerUps[i].vy * CGFloat(dt)
        }
        powerUps.removeAll { $0.y > arenaSize.height + 30 }

        // Cập nhật tia nổ
        for i in sparks.indices {
            sparks[i].x += sparks[i].vx * CGFloat(dt)
            sparks[i].y += sparks[i].vy * CGFloat(dt)
            sparks[i].life -= dt
        }
        sparks.removeAll { $0.life <= 0 }

        resolveCollisions()
        renderTick &+= 1
    }

    private func firePlayerBullets() {
        let speed: CGFloat = -660
        switch weaponLevel {
        case 1:
            bullets.append(Bullet(x: playerX, y: playerY - 22, vx: 0, vy: speed))
        case 2:
            bullets.append(Bullet(x: playerX - 11, y: playerY - 18, vx: 0, vy: speed))
            bullets.append(Bullet(x: playerX + 11, y: playerY - 18, vx: 0, vy: speed))
        default:
            bullets.append(Bullet(x: playerX, y: playerY - 24, vx: 0, vy: speed))
            bullets.append(Bullet(x: playerX - 12, y: playerY - 16, vx: -90, vy: speed * 0.96))
            bullets.append(Bullet(x: playerX + 12, y: playerY - 16, vx: 90, vy: speed * 0.96))
        }
    }

    private func spawnEnemy() {
        let roll = Int.random(in: 0..<100)
        let speedBoost = CGFloat(min(wave - 1, 10)) * 22
        let x = CGFloat.random(in: 28...max(arenaSize.width - 28, 60))

        if roll < 52 {
            enemies.append(
                Enemy(
                    x: x,
                    y: -26,
                    vx: CGFloat.random(in: -45...45),
                    vy: CGFloat.random(in: 170...245) + speedBoost,
                    radius: 17,
                    hp: 1,
                    maxHp: 1,
                    kind: .scout
                )
            )
        } else if roll < 80 {
            let hp = 2 + (wave / 4)
            enemies.append(
                Enemy(
                    x: x,
                    y: -30,
                    vx: CGFloat.random(in: -70...70),
                    vy: CGFloat.random(in: 135...195) + speedBoost * 0.85,
                    radius: 21,
                    hp: hp,
                    maxHp: hp,
                    kind: .meteor
                )
            )
        } else {
            let hp = 3 + (wave / 3)
            enemies.append(
                Enemy(
                    x: x,
                    y: -36,
                    vx: CGFloat.random(in: -30...30),
                    vy: CGFloat.random(in: 105...150) + speedBoost * 0.65,
                    radius: 25,
                    hp: hp,
                    maxHp: hp,
                    kind: .cruiser
                )
            )
        }
    }

    private func resolveCollisions() {
        // 1. Đạn bắn trúng địch
        var usedBulletIndices = Set<Int>()
        var destroyedEnemyIndices = Set<Int>()

        for eIdx in enemies.indices {
            let enemy = enemies[eIdx]
            for bIdx in bullets.indices where !usedBulletIndices.contains(bIdx) {
                let b = bullets[bIdx]
                let dx = b.x - enemy.x
                let dy = b.y - enemy.y
                let hitDist = enemy.radius + 7
                if dx * dx + dy * dy <= hitDist * hitDist {
                    usedBulletIndices.insert(bIdx)
                    enemies[eIdx].hp -= 1
                    spawnSparks(at: CGPoint(x: b.x, y: b.y), count: 4, color: Color.cyan)

                    if enemies[eIdx].hp <= 0 {
                        destroyedEnemyIndices.insert(eIdx)
                        let reward: Int
                        let burstColor: Color
                        switch enemy.kind {
                        case .scout:
                            reward = 15
                            burstColor = Color.pink
                        case .meteor:
                            reward = 25
                            burstColor = Color.orange
                        case .cruiser:
                            reward = 50
                            burstColor = Color.yellow
                        }
                        addScore(reward)
                        spawnSparks(at: CGPoint(x: enemy.x, y: enemy.y), count: 14, color: burstColor)
                        maybeDropPowerUp(from: enemy)
                        break
                    }
                }
            }
        }

        if !usedBulletIndices.isEmpty {
            bullets = bullets.enumerated().compactMap { usedBulletIndices.contains($0.offset) ? nil : $0.element }
        }
        if !destroyedEnemyIndices.isEmpty {
            enemies = enemies.enumerated().compactMap { destroyedEnemyIndices.contains($0.offset) ? nil : $0.element }
        }

        // 2. Nhặt vật phẩm nâng cấp
        var collectedPowerUps = Set<Int>()
        for pIdx in powerUps.indices {
            let p = powerUps[pIdx]
            let dx = p.x - playerX
            let dy = p.y - playerY
            if dx * dx + dy * dy <= 34 * 34 {
                collectedPowerUps.insert(pIdx)
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                switch p.kind {
                case .weapon:
                    if weaponLevel < 3 {
                        weaponLevel += 1
                    } else {
                        addScore(100)
                    }
                    spawnSparks(at: CGPoint(x: playerX, y: playerY), count: 12, color: Color.cyan)
                case .shield:
                    hasShield = true
                    spawnSparks(at: CGPoint(x: playerX, y: playerY), count: 12, color: Color.green)
                case .heart:
                    if lives < 3 {
                        lives += 1
                    } else {
                        addScore(80)
                    }
                    spawnSparks(at: CGPoint(x: playerX, y: playerY), count: 12, color: Color.pink)
                }
            }
        }
        if !collectedPowerUps.isEmpty {
            powerUps = powerUps.enumerated().compactMap { collectedPowerUps.contains($0.offset) ? nil : $0.element }
        }

        // 3. Địch va chạm phi thuyền người chơi
        if invulnerableTimer <= 0 {
            for eIdx in enemies.indices {
                let e = enemies[eIdx]
                let dx = e.x - playerX
                let dy = e.y - playerY
                let crashDist = e.radius + 16
                if dx * dx + dy * dy <= crashDist * crashDist {
                    enemies.remove(at: eIdx)
                    spawnSparks(at: CGPoint(x: playerX, y: playerY), count: 20, color: Color.red)
                    handlePlayerHit()
                    break
                }
            }
        }
    }

    private func maybeDropPowerUp(from enemy: Enemy) {
        let chance = (enemy.kind == .cruiser) ? 45 : 10
        guard Int.random(in: 0..<100) < chance else { return }
        let kindRoll = Int.random(in: 0..<100)
        let kind: PowerUpKind
        if kindRoll < 50 {
            kind = .weapon
        } else if kindRoll < 80 {
            kind = .shield
        } else {
            kind = .heart
        }
        powerUps.append(PowerUp(x: enemy.x, y: enemy.y, vy: 135, kind: kind))
    }

    private func handlePlayerHit() {
        if hasShield {
            hasShield = false
            invulnerableTimer = 1.1
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            return
        }

        lives -= 1
        weaponLevel = max(1, weaponLevel - 1)
        invulnerableTimer = 1.6
        UINotificationFeedbackGenerator().notificationOccurred(.error)

        if lives <= 0 {
            state = .gameOver
            lastUpdateDate = nil
        }
    }

    private func addScore(_ delta: Int) {
        score += delta
        if score > highScore {
            highScore = score
            UserDefaults.standard.set(highScore, forKey: highScoreKey)
        }
    }

    private func spawnSparks(at point: CGPoint, count: Int, color: Color) {
        for _ in 0..<count {
            let angle = Double.random(in: 0...(Double.pi * 2))
            let speed = Double.random(in: 55...230)
            let life = Double.random(in: 0.22...0.48)
            sparks.append(
                Spark(
                    x: point.x,
                    y: point.y,
                    vx: CGFloat(cos(angle) * speed),
                    vy: CGFloat(sin(angle) * speed),
                    life: life,
                    maxLife: life,
                    color: color
                )
            )
        }
    }
}

struct AntiSleepGameView: View {
    @StateObject private var engine = SpaceShooterGameEngine()
    @ObservedObject private var router = AppHubRouter.shared
    @ObservedObject private var disguiseManager = DialerDisguiseManager.shared

    var body: some View {
        VStack(spacing: 0) {
            topControlBar

            GeometryReader { proxy in
                ZStack {
                    Color(red: 0.03, green: 0.04, blue: 0.09)

                    let loopPaused = (engine.state != .playing) || disguiseManager.isLocked || (router.activeModule != .game)
                    TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: loopPaused)) { timeline in
                        gameCanvas
                            .onChange(of: timeline.date) { newDate in
                                if !loopPaused {
                                    engine.tick(now: newDate)
                                }
                            }
                    }

                    hudOverlay

                    if engine.state == .ready {
                        readyOverlay
                    } else if engine.state == .paused {
                        pausedOverlay
                    } else if engine.state == .gameOver {
                        gameOverOverlay
                    }
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            engine.movePlayer(to: value.location)
                        }
                )
                .onAppear {
                    engine.updateArenaSize(proxy.size)
                }
                .onChange(of: proxy.size) { newSize in
                    engine.updateArenaSize(newSize)
                }
            }
            .ignoresSafeArea(edges: .bottom)
        }
        .background(Color(red: 0.03, green: 0.04, blue: 0.09).ignoresSafeArea())
        .onReceive(NotificationCenter.default.publisher(for: SpaceShooterGameEngine.pauseNotification)) { _ in
            engine.pauseGame()
        }
        .onReceive(NotificationCenter.default.publisher(for: DialerDisguiseManager.didActivateNotification)) { _ in
            engine.pauseGame()
        }
    }

    private var gameCanvas: some View {
        let _ = engine.renderTick

        return Canvas { context, _ in
            // 1. Nền sao bay
            for star in engine.stars {
                let rect = CGRect(x: star.x, y: star.y, width: star.size, height: star.size)
                context.fill(Path(ellipseIn: rect), with: .color(Color.white.opacity(star.opacity)))
            }

            // 2. Vật phẩm nâng cấp
            for p in engine.powerUps {
                let pColor: Color
                switch p.kind {
                case .weapon: pColor = Color.cyan
                case .shield: pColor = Color.green
                case .heart: pColor = Color.pink
                }
                let outer = CGRect(x: p.x - 13, y: p.y - 13, width: 26, height: 26)
                context.fill(Path(ellipseIn: outer), with: .color(pColor.opacity(0.28)))
                context.stroke(Path(ellipseIn: outer), with: .color(pColor), lineWidth: 2)
                let inner = CGRect(x: p.x - 5, y: p.y - 5, width: 10, height: 10)
                context.fill(Path(ellipseIn: inner), with: .color(Color.white))
            }

            // 3. Đạn laser
            for b in engine.bullets {
                let rect = CGRect(x: b.x - 2.5, y: b.y - 9, width: 5, height: 18)
                context.fill(Path(roundedRect: rect, cornerRadius: 2.5), with: .color(Color.cyan))
            }

            // 4. Địch
            for e in engine.enemies {
                let r = e.radius
                switch e.kind {
                case .scout:
                    var ship = Path()
                    ship.move(to: CGPoint(x: e.x, y: e.y + r))
                    ship.addLine(to: CGPoint(x: e.x - r, y: e.y - r * 0.7))
                    ship.addLine(to: CGPoint(x: e.x, y: e.y - r * 0.25))
                    ship.addLine(to: CGPoint(x: e.x + r, y: e.y - r * 0.7))
                    ship.closeSubpath()
                    context.fill(ship, with: .color(Color(red: 1.0, green: 0.22, blue: 0.45)))
                case .meteor:
                    let rect = CGRect(x: e.x - r, y: e.y - r, width: r * 2, height: r * 2)
                    context.fill(Path(ellipseIn: rect), with: .color(Color(red: 0.96, green: 0.56, blue: 0.18)))
                    context.stroke(Path(ellipseIn: rect), with: .color(Color.yellow.opacity(0.75)), lineWidth: 2)
                case .cruiser:
                    let rect = CGRect(x: e.x - r, y: e.y - r * 0.72, width: r * 2, height: r * 1.44)
                    context.fill(Path(roundedRect: rect, cornerRadius: 8), with: .color(Color(red: 0.75, green: 0.20, blue: 0.95)))
                    context.stroke(Path(roundedRect: rect, cornerRadius: 8), with: .color(Color.white.opacity(0.55)), lineWidth: 1.5)
                }

                if e.maxHp > 1 {
                    let barW: CGFloat = r * 1.6
                    let ratio = CGFloat(max(e.hp, 0)) / CGFloat(e.maxHp)
                    let bgRect = CGRect(x: e.x - barW * 0.5, y: e.y - r - 8, width: barW, height: 3.5)
                    let fgRect = CGRect(x: e.x - barW * 0.5, y: e.y - r - 8, width: barW * ratio, height: 3.5)
                    context.fill(Path(bgRect), with: .color(Color.white.opacity(0.22)))
                    context.fill(Path(fgRect), with: .color(Color.green))
                }
            }

            // 5. Tia lửa nổ
            for s in engine.sparks {
                let alpha = max(0, s.life / max(s.maxLife, 0.01))
                let rect = CGRect(x: s.x - 2.5, y: s.y - 2.5, width: 5, height: 5)
                context.fill(Path(ellipseIn: rect), with: .color(s.color.opacity(alpha)))
            }

            // 6. Chiến cơ của người chơi
            let blinkHide = engine.invulnerableTimer > 0 && Int(engine.invulnerableTimer * 16) % 2 == 0
            if engine.state != .gameOver && !blinkHide {
                let px = engine.playerX
                let py = engine.playerY

                if engine.hasShield {
                    let shieldRect = CGRect(x: px - 30, y: py - 30, width: 60, height: 60)
                    context.fill(Path(ellipseIn: shieldRect), with: .color(Color.green.opacity(0.14)))
                    context.stroke(Path(ellipseIn: shieldRect), with: .color(Color.green.opacity(0.85)), lineWidth: 2)
                }

                // Lửa động cơ
                var flame = Path()
                flame.move(to: CGPoint(x: px - 6, y: py + 15))
                flame.addLine(to: CGPoint(x: px, y: py + 28 + CGFloat(engine.renderTick % 6)))
                flame.addLine(to: CGPoint(x: px + 6, y: py + 15))
                flame.closeSubpath()
                context.fill(flame, with: .color(Color.orange))

                // Thân phi thuyền
                var body = Path()
                body.move(to: CGPoint(x: px, y: py - 24))
                body.addLine(to: CGPoint(x: px - 21, y: py + 16))
                body.addLine(to: CGPoint(x: px - 6, y: py + 11))
                body.addLine(to: CGPoint(x: px, y: py + 18))
                body.addLine(to: CGPoint(x: px + 6, y: py + 11))
                body.addLine(to: CGPoint(x: px + 21, y: py + 16))
                body.closeSubpath()
                context.fill(body, with: .color(Color(red: 0.15, green: 0.85, blue: 1.0)))
                context.stroke(body, with: .color(Color.white), lineWidth: 1.4)
            }
        }
    }

    private var hudOverlay: some View {
        VStack {
            HStack {
                HStack(spacing: 4) {
                    ForEach(0..<3, id: \.self) { i in
                        Image(systemName: i < engine.lives ? "heart.fill" : "heart")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(i < engine.lives ? Color.pink : Color.white.opacity(0.3))
                    }
                    if engine.hasShield {
                        Image(systemName: "shield.fill")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(Color.green)
                            .padding(.leading, 4)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.black.opacity(0.45))
                .clipShape(Capsule())

                Spacer()

                HStack(spacing: 10) {
                    Text("Đợt \(engine.wave)")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Color.cyan)
                    Text("\(engine.score)")
                        .font(.system(size: 15, weight: .heavy, design: .monospaced))
                        .foregroundStyle(Color.white)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.black.opacity(0.45))
                .clipShape(Capsule())
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)

            Spacer()
        }
    }

    private var readyOverlay: some View {
        VStack(spacing: 14) {
            Image(systemName: "airplane.departure")
                .font(.system(size: 46, weight: .bold))
                .foregroundStyle(Color.cyan)

            Text("CHIẾN CƠ ĐÊM")
                .font(.system(size: 26, weight: .black, design: .rounded))
                .foregroundStyle(Color.white)

            Text("Di ngón tay né địch • Tự động bắn laser\nNhặt ngọc xanh để nâng cấp súng 3 tia")
                .font(.subheadline)
                .foregroundStyle(Color.white.opacity(0.75))
                .multilineTextAlignment(.center)

            if engine.highScore > 0 {
                Text("Kỷ lục hiện tại: \(engine.highScore)")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Color.yellow)
            }

            Button {
                engine.startNewGame()
            } label: {
                Text("CHƠI NGAY")
                    .font(.system(size: 16, weight: .black, design: .rounded))
                    .foregroundStyle(Color.black)
                    .padding(.horizontal, 34)
                    .padding(.vertical, 13)
                    .background(Color.cyan)
                    .clipShape(Capsule())
            }
            .padding(.top, 6)
        }
        .padding(24)
        .background(Color.black.opacity(0.68))
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .stroke(Color.cyan.opacity(0.35), lineWidth: 1)
        )
        .padding(.horizontal, 28)
    }

    private var pausedOverlay: some View {
        VStack(spacing: 14) {
            Text("TẠM DỪNG")
                .font(.system(size: 22, weight: .black, design: .rounded))
                .foregroundStyle(Color.white)

            Button {
                engine.resumeGame()
            } label: {
                Text("TIẾP TỤC")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(Color.black)
                    .padding(.horizontal, 30)
                    .padding(.vertical, 11)
                    .background(Color.cyan)
                    .clipShape(Capsule())
            }

            Button {
                engine.startNewGame()
            } label: {
                Text("Chơi lại từ đầu")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.white.opacity(0.75))
            }
        }
        .padding(24)
        .background(Color.black.opacity(0.75))
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private var gameOverOverlay: some View {
        VStack(spacing: 12) {
            Text("HẾT MẠNG!")
                .font(.system(size: 24, weight: .black, design: .rounded))
                .foregroundStyle(Color.pink)

            Text("Điểm: \(engine.score)")
                .font(.system(size: 20, weight: .bold, design: .monospaced))
                .foregroundStyle(Color.white)

            Text("Kỷ lục: \(engine.highScore)")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.yellow)

            Button {
                engine.startNewGame()
            } label: {
                Text("CHƠI LẠI NGAY")
                    .font(.system(size: 15, weight: .black, design: .rounded))
                    .foregroundStyle(Color.black)
                    .padding(.horizontal, 30)
                    .padding(.vertical, 12)
                    .background(Color.cyan)
                    .clipShape(Capsule())
            }
            .padding(.top, 4)
        }
        .padding(26)
        .background(Color.black.opacity(0.78))
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .stroke(Color.pink.opacity(0.4), lineWidth: 1)
        )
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

            if engine.state == .playing || engine.state == .paused {
                Button {
                    if engine.state == .playing {
                        engine.pauseGame()
                    } else {
                        engine.resumeGame()
                    }
                } label: {
                    Image(systemName: engine.state == .playing ? "pause.fill" : "play.fill")
                        .font(.system(size: 12, weight: .bold))
                        .frame(width: 28, height: 28)
                        .background(Color.white.opacity(0.14))
                        .foregroundStyle(Color.white)
                        .clipShape(Circle())
                }
            }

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
        .background(Color(red: 0.05, green: 0.06, blue: 0.11))
        .overlay(
            Rectangle()
                .fill(Color.white.opacity(0.10))
                .frame(height: 0.5),
            alignment: .bottom
        )
    }
}
