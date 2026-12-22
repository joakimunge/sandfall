import Foundation

/// Cell materials. Plain constants keep the hot loops cheap.
enum Material {
    static let empty: UInt8 = 0
    static let sand: UInt8 = 1
    static let water: UInt8 = 2
    static let stone: UInt8 = 3
    static let lava: UInt8 = 4
    static let steam: UInt8 = 5
    static let seed: UInt8 = 6
    static let plant: UInt8 = 7
    static let flower: UInt8 = 8
    static let fire: UInt8 = 9
}

/// Small, fast xorshift generator so every world can be reproduced from a seed.
struct RNG {
    private var state: UInt64

    init(seed: UInt64) { state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed }

    @inline(__always) mutating func next() -> UInt64 {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return state
    }

    @inline(__always) mutating func int(_ n: Int) -> Int { Int(next() % UInt64(max(1, n))) }
    @inline(__always) mutating func unit() -> Double { Double(next() >> 11) * (1.0 / 9_007_199_254_740_992.0) }
    @inline(__always) mutating func chance(_ p: Double) -> Bool { unit() < p }
    @inline(__always) mutating func coin() -> Bool { next() & 1 == 0 }
}

/// A falling-sand world. Row 0 is the top; gravity points to higher rows.
///
/// The world cycles through two phases: `build`, where pourers drop sand, water,
/// lava and seeds from the top, and `drain`, where the ledges crumble and
/// everything slides out through the floor before a new world begins.
final class SandWorld {
    enum Phase: String { case build, drain }

    let width: Int
    let height: Int
    let count: Int
    /// BGRA pixels (0xAARRGGBB as little-endian UInt32), one per cell, filled by `render()`.
    let pixels: UnsafeMutablePointer<UInt32>

    private(set) var phase: Phase = .build
    private(set) var fill: Double = 0
    private(set) var worldsMade = 0

    private let kind: UnsafeMutablePointer<UInt8>
    private let shade: UnsafeMutablePointer<UInt8>
    private let life: UnsafeMutablePointer<UInt8>
    private let stamp: UnsafeMutablePointer<UInt8>
    private let backdrop: UnsafeMutablePointer<UInt32>
    private var rng: RNG
    private var stampValue: UInt8 = 0
    private var time = 0
    private var phaseTime = 0
    private var emitters: [Emitter] = []
    private var drainHoles: [Int] = []
    private let colors = Palette()

    /// Frames are 60 per second in the saver.
    private static let maxBuildFrames = 60 * 60 * 6
    private static let maxDrainFrames = 60 * 150
    private static let fullFill = 0.42

    init(width: Int, height: Int, seed: UInt64) {
        let w = max(16, width)
        let h = max(16, height)
        self.width = w
        self.height = h
        count = w * h
        kind = .allocate(capacity: count)
        shade = .allocate(capacity: count)
        life = .allocate(capacity: count)
        stamp = .allocate(capacity: count)
        backdrop = .allocate(capacity: count)
        pixels = .allocate(capacity: count)
        kind.initialize(repeating: 0, count: count)
        shade.initialize(repeating: 0, count: count)
        life.initialize(repeating: 0, count: count)
        stamp.initialize(repeating: 0, count: count)
        backdrop.initialize(repeating: 0, count: count)
        pixels.initialize(repeating: 0, count: count)
        rng = RNG(seed: seed)
        newWorld()
    }

    deinit {
        kind.deallocate()
        shade.deallocate()
        life.deallocate()
        stamp.deallocate()
        backdrop.deallocate()
        pixels.deallocate()
    }

    // MARK: - World setup

    private func newWorld() {
        kind.update(repeating: 0, count: count)
        shade.update(repeating: 0, count: count)
        life.update(repeating: 0, count: count)
        makeBackdrop()
        makeLedges()
        makeEmitters()
        phase = .build
        phaseTime = 0
        worldsMade += 1
    }

    private func makeBackdrop() {
        for y in 0..<height {
            let t = Double(y) / Double(height - 1)
            let base = mix(Palette.skyTop, Palette.skyBottom, t)
            let row = y * width
            for x in 0..<width { backdrop[row + x] = base }
        }
        // A few faint stars in the upper sky.
        let stars = count / 2600
        for _ in 0..<stars {
            let x = rng.int(width)
            let y = rng.int(height * 55 / 100)
            let i = y * width + x
            let strength = 0.12 + rng.unit() * 0.3
            backdrop[i] = blend(rgb(235, 232, 255), over: backdrop[i], alpha: strength)
        }
    }

    private func makeLedges() {
        let ledges = 2 + rng.int(4)
        for _ in 0..<ledges {
            let length = width * (12 + rng.int(18)) / 100
            let x0 = rng.int(max(1, width - length))
            let y0 = height * (30 + rng.int(48)) / 100
            let thickness = 2 + rng.int(3)
            let slope = (rng.unit() - 0.5) * 0.3
            for dx in 0..<length {
                let y = y0 + Int(Double(dx) * slope)
                let edge = min(dx, length - 1 - dx)
                let t = min(thickness, 1 + edge / 2)
                for dy in 0..<t {
                    let yy = y + dy
                    guard yy >= 0, yy < height - 2 else { continue }
                    set(yy * width + x0 + dx, Material.stone, shade: UInt8(rng.int(32)))
                }
            }
        }
    }

    private func makeEmitters() {
        let n = 2 + width / 220
        emitters = (0..<n).map { _ in
            Emitter(x: rng.unit() * Double(width), velocity: (rng.unit() - 0.5) * 0.6, timer: rng.int(240))
        }
    }

    // MARK: - Simulation

    func step() {
        time &+= 1
        phaseTime += 1
        stampValue = stampValue == 255 ? 1 : stampValue + 1

        switch phase {
        case .build: runEmitters()
        case .drain: drainStep()
        }

        let w = width
        let leftToRight = time & 1 == 0
        for y in stride(from: height - 1, through: 0, by: -1) {
            let row = y * w
            for xi in 0..<w {
                let x = leftToRight ? xi : w - 1 - xi
                let i = row + x
                let m = kind[i]
                if m == Material.empty || m == Material.stone || m == Material.flower || stamp[i] == stampValue {
                    continue
                }
                switch m {
                case Material.sand:
                    if !updatePowder(x, y, i) { soak(x, y, i) }
                case Material.seed:
                    if !updatePowder(x, y, i) { trySprout(x, y, i) }
                case Material.water: updateLiquid(x, y, i, reach: 4)
                case Material.lava: updateLava(x, y, i)
                case Material.steam: updateSteam(x, y, i)
                case Material.fire: updateFire(x, y, i)
                case Material.plant: updatePlant(x, y, i)
                default: break
                }
            }
        }

        if time % 30 == 0 { updatePhase() }
    }

    @inline(__always) private func set(_ i: Int, _ m: UInt8, shade s: UInt8 = 0, life l: UInt8 = 0) {
        kind[i] = m
        shade[i] = s
        life[i] = l
        stamp[i] = stampValue
    }

    @inline(__always) private func move(_ a: Int, _ b: Int) {
        let k = kind[b], s = shade[b], l = life[b]
        kind[b] = kind[a]
        shade[b] = shade[a]
        life[b] = life[a]
        kind[a] = k
        shade[a] = s
        life[a] = l
        stamp[b] = stampValue
    }

    @inline(__always) private func isOpen(_ k: UInt8) -> Bool {
        k == Material.empty || k == Material.steam || k == Material.fire
    }

    @inline(__always) private func canFall(into k: UInt8, sinkChance: Double) -> Bool {
        if isOpen(k) { return true }
        return k == Material.water && rng.chance(sinkChance)
    }

    /// Sand and seeds: fall, slide diagonally, sink slowly through water.
    private func updatePowder(_ x: Int, _ y: Int, _ i: Int) -> Bool {
        guard y < height - 1 else { return false }
        let below = i + width
        if canFall(into: kind[below], sinkChance: 0.5) { move(i, below); return true }
        let d = rng.coin() ? 1 : -1
        if x + d >= 0, x + d < width, canFall(into: kind[below + d], sinkChance: 0.25) {
            move(i, below + d)
            return true
        }
        if x - d >= 0, x - d < width, canFall(into: kind[below - d], sinkChance: 0.25) {
            move(i, below - d)
            return true
        }
        return false
    }

    /// Resting sand darkens when water touches it and slowly dries afterwards.
    private func soak(_ x: Int, _ y: Int, _ i: Int) {
        let wet = (y > 0 && kind[i - width] == Material.water)
            || (x > 0 && kind[i - 1] == Material.water)
            || (x < width - 1 && kind[i + 1] == Material.water)
        if wet {
            life[i] = 255
        } else if life[i] > 0, time & 3 == 0 {
            life[i] -= 1
        }
    }

    private func updateLiquid(_ x: Int, _ y: Int, _ i: Int, reach: Int) {
        if y < height - 1 {
            let below = i + width
            if isOpen(kind[below]) { move(i, below); return }
            let d = rng.coin() ? 1 : -1
            if x + d >= 0, x + d < width, isOpen(kind[below + d]) { move(i, below + d); return }
            if x - d >= 0, x - d < width, isOpen(kind[below - d]) { move(i, below - d); return }
        }
        let d = rng.coin() ? 1 : -1
        var target = -1
        var nx = x
        for _ in 0..<reach {
            nx += d
            if nx < 0 || nx >= width { break }
            let j = i + (nx - x)
            if isOpen(kind[j]) { target = j } else { break }
        }
        if target >= 0 { move(i, target) }
    }

    private static let dx4 = [0, 0, -1, 1]
    private static let dy4 = [-1, 1, 0, 0]

    private func updateLava(_ x: Int, _ y: Int, _ i: Int) {
        var n = 0
        while n < 4 {
            let nx = x + Self.dx4[n]
            let ny = y + Self.dy4[n]
            n += 1
            guard nx >= 0, nx < width, ny >= 0, ny < height else { continue }
            let j = ny * width + nx
            let k = kind[j]
            if k == Material.water {
                set(i, Material.stone, shade: 0x80 | UInt8(rng.int(32)))
                set(j, Material.steam, life: UInt8(80 + rng.int(120)))
                return
            }
            if k == Material.plant || k == Material.flower || k == Material.seed {
                set(j, Material.fire, life: UInt8(20 + rng.int(40)))
            }
        }
        if rng.chance(0.0003) {
            set(i, Material.stone, shade: 0x80 | UInt8(rng.int(32)))
            return
        }
        if rng.chance(0.35) { updateLiquid(x, y, i, reach: 1) }
    }

    private func updateSteam(_ x: Int, _ y: Int, _ i: Int) {
        let l = life[i]
        if l <= 1 {
            // Some steam condenses back into rain.
            if rng.chance(0.3) { set(i, Material.water, shade: UInt8(rng.int(256))) } else { kind[i] = Material.empty }
            return
        }
        life[i] = y == 0 ? (l > 6 ? l - 6 : 1) : l - 1
        guard y > 0 else { return }
        let up = i - width
        let k = kind[up]
        if k == Material.empty || (k == Material.water && rng.coin()) { move(i, up); return }
        let d = rng.coin() ? 1 : -1
        if x + d >= 0, x + d < width, kind[up + d] == Material.empty { move(i, up + d); return }
        if x - d >= 0, x - d < width, kind[up - d] == Material.empty { move(i, up - d); return }
        if x + d >= 0, x + d < width, kind[i + d] == Material.empty, rng.coin() { move(i, i + d) }
    }

    private func updateFire(_ x: Int, _ y: Int, _ i: Int) {
        let l = life[i]
        if l <= 1 {
            if rng.chance(0.2) { set(i, Material.steam, life: UInt8(30 + rng.int(30))) } else { kind[i] = Material.empty }
            return
        }
        life[i] = l - 1
        for dy in -1...1 {
            let ny = y + dy
            guard ny >= 0, ny < height else { continue }
            for dx in -1...1 {
                let nx = x + dx
                guard nx >= 0, nx < width, dx != 0 || dy != 0 else { continue }
                let j = ny * width + nx
                let k = kind[j]
                if k == Material.water {
                    set(i, Material.steam, life: UInt8(60 + rng.int(60)))
                    return
                }
                if k == Material.plant || k == Material.flower || k == Material.seed, rng.chance(0.06) {
                    set(j, Material.fire, life: UInt8(20 + rng.int(30)))
                }
            }
        }
        if y > 0, kind[i - width] == Material.empty, rng.chance(0.25) { move(i, i - width) }
    }

    private func trySprout(_ x: Int, _ y: Int, _ i: Int) {
        guard phase == .build else { return }
        var wet = false
        for dy in -1...2 {
            let ny = y + dy
            guard ny >= 0, ny < height else { continue }
            for dx in -1...1 {
                let nx = x + dx
                guard nx >= 0, nx < width else { continue }
                if kind[ny * width + nx] == Material.water { wet = true }
            }
        }
        if rng.chance(wet ? 0.06 : 0.003) {
            // Bits 5-6 of a plant's shade pick the colour of its flowers.
            let s = UInt8((rng.int(4) << 5) | rng.int(32))
            set(i, Material.plant, shade: s, life: UInt8(10 + rng.int(45)))
        }
    }

    private func updatePlant(_ x: Int, _ y: Int, _ i: Int) {
        let l = life[i]
        guard l > 0, phase == .build else { return }

        var water = -1
        for dy in -1...1 {
            let ny = y + dy
            guard ny >= 0, ny < height else { continue }
            for dx in -1...1 {
                let nx = x + dx
                guard nx >= 0, nx < width else { continue }
                let j = ny * width + nx
                if kind[j] == Material.water { water = j }
            }
        }
        guard rng.chance(water >= 0 ? 0.10 : 0.012) else { return }
        if water >= 0, rng.coin() { kind[water] = Material.empty }
        guard y > 0 else { life[i] = 0; return }

        let r = rng.int(10)
        let dx = r < 6 ? 0 : (r < 8 ? -1 : 1)
        let nx = x + dx
        guard nx >= 0, nx < width else { return }
        let j = i - width + dx
        guard kind[j] == Material.empty else {
            if rng.chance(0.1) { life[i] = 0 }
            return
        }

        let s = shade[i]
        let nextLife = l - 1
        if nextLife == 0, rng.chance(0.6) {
            set(j, Material.flower, shade: (s & 0x60) | UInt8(rng.int(32)))
        } else {
            set(j, Material.plant, shade: (s & 0xE0) | UInt8(rng.int(32)), life: nextLife)
        }
        // An occasional leaf beside the new growth.
        if rng.chance(0.12) {
            let side = rng.coin() ? 1 : -1
            let lx = nx + side
            if lx >= 0, lx < width, kind[j + side] == Material.empty {
                set(j + side, Material.plant, shade: (s & 0xE0) | UInt8(rng.int(32)))
            }
        }
        // Usually only the tip keeps growing; sometimes a stem branches.
        if !rng.chance(0.1) { life[i] = 0 }
    }

    // MARK: - Pourers

    private struct Emitter {
        var x: Double
        var velocity: Double
        var material: UInt8 = Material.sand
        var paletteIndex = 0
        var width = 3
        var density = 0.5
        var timer: Int
        var pouring = false
    }

    private func choose(_ e: inout Emitter) {
        let r = rng.int(100)
        if r < 50 {
            e.material = Material.sand
            e.paletteIndex = rng.int(Palette.sandBases.count - 1)
            e.width = 2 + rng.int(4)
            e.density = 0.55
        } else if r < 72 {
            e.material = Material.water
            if rng.coin() {
                e.width = 20 + rng.int(30) // a light rain shower
                e.density = 0.06
            } else {
                e.width = 2 + rng.int(3)
                e.density = 0.6
            }
        } else if r < 86 {
            e.material = Material.seed
            e.width = 8 + rng.int(10)
            e.density = 0.03
        } else {
            e.material = Material.lava
            e.width = 2 + rng.int(2)
            e.density = 0.5
        }
        e.timer = 300 + rng.int(600)
        e.pouring = true
    }

    private func runEmitters() {
        for index in emitters.indices {
            var e = emitters[index]
            e.velocity = max(-0.5, min(0.5, e.velocity + (rng.unit() - 0.5) * 0.04))
            e.x += e.velocity
            if e.x < 0 { e.x = 0; e.velocity = abs(e.velocity) }
            if e.x > Double(width - 1) { e.x = Double(width - 1); e.velocity = -abs(e.velocity) }

            e.timer -= 1
            if e.timer <= 0 {
                if e.pouring {
                    e.pouring = false
                    e.timer = 90 + rng.int(300)
                } else {
                    choose(&e)
                }
            }

            if e.pouring {
                let start = Int(e.x) - e.width / 2
                for col in start..<(start + e.width) where col >= 0 && col < width {
                    guard kind[col] == Material.empty, rng.chance(e.density) else { continue }
                    let s: UInt8 = e.material == Material.sand
                        ? UInt8((e.paletteIndex << 5) | rng.int(32))
                        : UInt8(rng.int(256))
                    set(col, e.material, shade: s)
                }
            }
            emitters[index] = e
        }
    }

    // MARK: - Phases

    private func drainStep() {
        // Holes open in the floor and slowly widen, like an hourglass.
        let floor = (height - 1) * width
        let half = 2 + phaseTime / 24
        for hole in drainHoles {
            for x in max(0, hole - half)...min(width - 1, hole + half) {
                let k = kind[floor + x]
                if k != Material.empty, k != Material.stone, rng.chance(0.7) { kind[floor + x] = Material.empty }
            }
        }
        // Ledges crumble into grey sand; plants shed into seeds.
        let crumbleGrey = (Palette.sandBases.count - 1) << 5
        for _ in 0..<max(1, count / 900) {
            let j = rng.int(count)
            switch kind[j] {
            case Material.stone:
                if rng.coin() { set(j, Material.sand, shade: UInt8(crumbleGrey | rng.int(32))) }
            case Material.plant, Material.flower:
                set(j, Material.seed, shade: UInt8(rng.int(256)))
            default:
                break
            }
        }
    }

    private func updatePhase() {
        var filled = 0
        for i in 0..<count where kind[i] != Material.empty { filled += 1 }
        fill = Double(filled) / Double(count)
        switch phase {
        case .build:
            if fill > Self.fullFill || phaseTime > Self.maxBuildFrames {
                phase = .drain
                phaseTime = 0
                drainHoles = (0..<(1 + rng.int(3))).map { _ in width / 8 + rng.int(width * 3 / 4) }
            }
        case .drain:
            if fill < 0.002 || phaseTime > Self.maxDrainFrames { newWorld() }
        }
    }

    // MARK: - Rendering

    func render() {
        let w = width
        let sand = colors.sand
        let stone = colors.stone
        let water = colors.water
        let lava = colors.lava
        let plant = colors.plant
        let flower = colors.flower
        let seed = colors.seed
        let fire = colors.fire
        let wave = colors.wave
        let tick = time

        for y in 0..<height {
            let row = y * w
            for x in 0..<w {
                let i = row + x
                let s = Int(shade[i])
                let c: UInt32
                switch kind[i] {
                case Material.empty:
                    c = backdrop[i]
                case Material.sand:
                    c = sand[(Int(life[i]) >> 6) << 8 | s]
                case Material.water:
                    c = water[10 + (s & 7) + Int(wave[(x &* 2 &+ y &* 5 &+ tick / 3) & 63])]
                case Material.stone:
                    c = stone[s]
                case Material.lava:
                    c = lava[(s &+ tick / 3 &+ x) & 31]
                case Material.steam:
                    c = blend(Palette.steam, over: backdrop[i], alpha: min(0.7, 0.12 + Double(life[i]) / 220))
                case Material.seed:
                    c = seed[s & 31]
                case Material.plant:
                    c = plant[s & 31]
                case Material.flower:
                    c = flower[s & 0x7F]
                case Material.fire:
                    c = fire[min(63, Int(life[i]))]
                default:
                    c = backdrop[i]
                }
                pixels[i] = c
            }
        }
    }
}

// MARK: - Colours

@inline(__always) func rgb(_ r: Double, _ g: Double, _ b: Double) -> UInt32 {
    @inline(__always) func c(_ v: Double) -> UInt32 { UInt32(max(0, min(255, v.rounded()))) }
    return 0xFF00_0000 | c(r) << 16 | c(g) << 8 | c(b)
}

@inline(__always) func channels(_ c: UInt32) -> (Double, Double, Double) {
    (Double((c >> 16) & 0xFF), Double((c >> 8) & 0xFF), Double(c & 0xFF))
}

func mix(_ a: UInt32, _ b: UInt32, _ t: Double) -> UInt32 {
    let (ar, ag, ab) = channels(a)
    let (br, bg, bb) = channels(b)
    return rgb(ar + (br - ar) * t, ag + (bg - ag) * t, ab + (bb - ab) * t)
}

@inline(__always) func blend(_ top: UInt32, over bottom: UInt32, alpha: Double) -> UInt32 {
    mix(bottom, top, alpha)
}

func scaled(_ c: UInt32, _ f: Double) -> UInt32 {
    let (r, g, b) = channels(c)
    return rgb(r * f, g * f, b * f)
}

/// Precomputed colour tables so rendering is a lookup per cell.
private struct Palette {
    static let skyTop = rgb(11, 14, 30)
    static let skyBottom = rgb(32, 27, 52)
    static let steam = rgb(205, 214, 230)

    /// Sand-art colours a pourer picks from. The last one is crumbled ledge stone.
    static let sandBases: [UInt32] = [
        rgb(227, 192, 141), // warm sand
        rgb(214, 128, 92), // terracotta
        rgb(226, 150, 163), // rose
        rgb(166, 150, 214), // lavender
        rgb(104, 180, 170), // teal
        rgb(236, 212, 120), // butter
        rgb(238, 226, 206), // shell
        rgb(120, 124, 140), // crumbled stone
    ]

    static let flowerBases: [UInt32] = [
        rgb(242, 138, 178), // pink
        rgb(246, 213, 92), // yellow
        rgb(244, 240, 232), // white
        rgb(190, 160, 240), // lilac
    ]

    /// Index: wetness level (0-3) << 8 | shade, where shade = palette << 5 | variation.
    let sand: [UInt32]
    /// Index: shade. Below 0x80 is ledge stone, from 0x80 cooled lava.
    let stone: [UInt32]
    let water: [UInt32]
    let lava: [UInt32]
    let plant: [UInt32]
    let flower: [UInt32]
    let seed: [UInt32]
    let fire: [UInt32]
    let wave: [UInt8]

    init() {
        var sand = [UInt32](repeating: 0, count: 4 * 256)
        for level in 0..<4 {
            for s in 0..<256 {
                let p = min((s >> 5) & 7, Palette.sandBases.count - 1)
                let variation = Double(s & 31) / 31
                let dry = scaled(Palette.sandBases[p], 0.86 + variation * 0.22)
                let wet = mix(scaled(dry, 0.62), rgb(40, 60, 110), 0.12)
                sand[level << 8 | s] = mix(dry, wet, Double(level) / 3)
            }
        }
        self.sand = sand

        stone = (0..<256).map { s in
            let v = Double(s & 31) / 31
            return s < 0x80
                ? mix(rgb(62, 68, 90), rgb(84, 90, 112), v)
                : mix(rgb(46, 40, 52), rgb(66, 56, 64), v)
        }
        water = (0..<32).map { i in mix(rgb(36, 92, 182), rgb(112, 176, 238), Double(i) / 31) }
        lava = (0..<32).map { i in
            let t = abs(Double(i) / 16 - 1)
            return mix(rgb(226, 64, 24), rgb(255, 196, 88), t)
        }
        plant = (0..<32).map { i in mix(rgb(54, 128, 74), rgb(118, 192, 98), Double(i) / 31) }
        flower = (0..<128).map { s in
            scaled(Palette.flowerBases[(s >> 5) & 3], 0.88 + Double(s & 31) / 31 * 0.12)
        }
        seed = (0..<32).map { i in mix(rgb(120, 86, 56), rgb(168, 126, 80), Double(i) / 31) }
        fire = (0..<64).map { l in
            let t = Double(l) / 63
            return t < 0.5
                ? mix(rgb(150, 34, 20), rgb(255, 132, 32), t * 2)
                : mix(rgb(255, 132, 32), rgb(255, 232, 150), (t - 0.5) * 2)
        }
        wave = (0..<64).map { k in UInt8(3 + 3 * sin(Double(k) / 64 * 2 * .pi)) }
    }
}
