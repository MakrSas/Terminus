import SwiftUI
import SpriteKit
import CoreMotion

extension GlowColor {
    var color: Color {
        switch self {
        case .white: return .white
        case .violet: return Color(red: 0.63, green: 0.40, blue: 1)
        case .blue: return Color(red: 0.18, green: 0.57, blue: 1)
        case .mint: return Color(red: 0.20, green: 0.94, blue: 0.71)
        case .amber: return Color(red: 1, green: 0.66, blue: 0.24)
        }
    }
}

struct ClockPreview: View {
    let settings: TweakSettings
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let time = context.date.formatted(
                .dateTime.hour(settings.clock24Hour ? .twoDigits(amPM: .omitted) : .defaultDigits(amPM: .abbreviated))
                    .minute(.twoDigits)
            )
            let font: Font = {
                switch settings.clockStyle {
                case .classic: return .system(size: 62, weight: .light)
                case .rounded: return .system(size: 62, weight: .semibold, design: .rounded)
                case .monospaced: return .system(size: 54, weight: .medium, design: .monospaced)
                case .outline: return .system(size: 62, weight: .ultraLight, design: .rounded)
                }
            }()
            VStack(spacing: 4) {
                Text(context.date.formatted(.dateTime.weekday(.wide).day().month(.wide)))
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white.opacity(0.82))
                Text(time)
                    .font(font)
                    .monospacedDigit()
                    .foregroundStyle(settings.clockColor.color)
                    .minimumScaleFactor(0.55)
                    .lineLimit(1)
            }
            .padding(22)
            .frame(maxWidth: .infinity, minHeight: 150)
            .background {
                LinearGradient(colors: [Color(red: 0.16, green: 0.13, blue: 0.32),
                                        Color(red: 0.36, green: 0.25, blue: 0.53),
                                        Color(red: 0.10, green: 0.14, blue: 0.27)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 24))
        .accessibilityLabel("Предпросмотр часов")
    }
}

struct IslandPreview: View {
    let settings: TweakSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !settings.glowAnimated || reduceMotion)) { context in
            let phase = context.date.timeIntervalSinceReferenceDate
            let opacity = settings.glowAnimated && !reduceMotion ? 0.72 + 0.28 * sin(phase * 2) : 1.0
            let color = settings.glowColor.color
            ZStack {
                Capsule()
                    .stroke(color, lineWidth: 3 + settings.glowStrength * 5)
                    .blur(radius: 5 + settings.glowStrength * 9)
                    .opacity(settings.glowStrength * opacity)
                    .padding(28)
                Capsule()
                    .strokeBorder(color.opacity(settings.glowStrength * opacity), lineWidth: 2)
                    .background(.black, in: Capsule())
                    .padding(31)
            }
            .frame(maxWidth: .infinity, minHeight: 115)
            .background(Color(red: 0.07, green: 0.08, blue: 0.13))
        }
        .clipShape(RoundedRectangle(cornerRadius: 24))
        .accessibilityLabel("Предпросмотр свечения острова")
    }
}

final class GravityScene: SKScene {
    private let motion = CMMotionManager()
    private var selected: SKNode?
    private var lastTouch: CGPoint?
    private var lastTouchTime: TimeInterval = 0
    var settings = TweakSettings() {
        didSet { updatePhysics() }
    }

    override func didMove(to view: SKView) {
        backgroundColor = UIColor(red: 0.09, green: 0.11, blue: 0.18, alpha: 1)
        scaleMode = .resizeFill
        resetTiles()
        if motion.isDeviceMotionAvailable {
            motion.deviceMotionUpdateInterval = 1 / 30
            motion.startDeviceMotionUpdates()
        }
    }

    override func willMove(from view: SKView) {
        motion.stopDeviceMotionUpdates()
        selected = nil
    }

    override func didChangeSize(_ oldSize: CGSize) {
        updateBoundary()
    }

    private func updateBoundary() {
        guard size.width > 0, size.height > 0 else { return }
        physicsBody = SKPhysicsBody(edgeLoopFrom: CGRect(origin: .zero, size: size))
        physicsBody?.friction = 0.35
    }

    func resetTiles() {
        children.forEach { $0.removeFromParent() }
        selected = nil
        updateBoundary()
        guard size.width > 0, size.height > 0 else { return }
        let symbols = ["camera.fill", "music.note", "star.fill", "heart.fill",
                       "cloud.fill", "bolt.fill", "moon.fill", "sun.max.fill",
                       "paperplane.fill", "leaf.fill", "sparkles", "globe"]
        let side = min(43.0, max(24, (size.width - 30) / 5))
        let colors: [UIColor] = [.systemPurple, .systemBlue, .systemPink, .systemTeal, .systemOrange]
        for (index, symbol) in symbols.enumerated() {
            let tile = SKShapeNode(rectOf: CGSize(width: side, height: side), cornerRadius: side * 0.25)
            tile.fillColor = colors[index % colors.count]
            tile.strokeColor = .clear
            tile.position = CGPoint(x: size.width * (CGFloat(index % 4) + 0.5) / 4,
                                    y: size.height - side / 2 - 12 - CGFloat(index / 4) * (side + 9))
            if let image = UIImage(systemName: symbol) {
                let icon = SKSpriteNode(texture: SKTexture(image: image.withTintColor(.white, renderingMode: .alwaysOriginal)))
                icon.size = CGSize(width: side * 0.46, height: side * 0.46)
                tile.addChild(icon)
            }
            tile.physicsBody = SKPhysicsBody(rectangleOf: CGSize(width: side, height: side))
            tile.physicsBody?.allowsRotation = true
            tile.physicsBody?.linearDamping = 0.15
            addChild(tile)
        }
        updatePhysics()
    }

    private func updatePhysics() {
        for node in children {
            node.physicsBody?.restitution = CGFloat(settings.bounce)
            node.physicsBody?.friction = 0.35
        }
    }

    override func update(_ currentTime: TimeInterval) {
        let strength = CGFloat(2 + 13 * settings.gravityStrength)
        let gravity = settings.tiltEnabled ? motion.deviceMotion?.gravity : nil
        physicsWorld.gravity = CGVector(dx: CGFloat(gravity?.x ?? 0) * strength,
                                        dy: CGFloat(gravity?.y ?? -1) * strength)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = touches.first else { return }
        let point = touch.location(in: self)
        var node: SKNode? = atPoint(point)
        while let current = node, current.parent !== self { node = current.parent }
        guard let tile = node, tile !== self, tile.physicsBody != nil else { return }
        selected = tile
        tile.physicsBody?.isDynamic = false
        lastTouch = point
        lastTouchTime = touch.timestamp
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = touches.first, let tile = selected else { return }
        let point = touch.location(in: self)
        tile.position = point
        lastTouch = point
        lastTouchTime = touch.timestamp
    }

    private func release() {
        selected?.physicsBody?.isDynamic = true
        selected = nil
        lastTouch = nil
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { release() }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { release() }
}

struct GravityPreview: View {
    let settings: TweakSettings
    @State private var scene = GravityScene(size: CGSize(width: 320, height: 300))
    var body: some View {
        VStack {
            SpriteView(scene: scene)
                .frame(height: 300)
                .clipShape(RoundedRectangle(cornerRadius: 24))
                .onAppear { scene.settings = settings }
                .onChange(of: settings) { _, value in scene.settings = value }
            Button("Вернуть значки на место", systemImage: "arrow.counterclockwise") {
                scene.resetTiles()
            }
            .font(.subheadline)
        }
    }
}
