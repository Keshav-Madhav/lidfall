import AppKit
import MetalKit
import SceneKit
import simd

/// Lidfall's MacBook in 3D: a 14-inch MacBook Pro (M5) in Space Black, built to Apple's published size, seen from the
/// front left and a little above, with a lid that turns on its hinge and a screen that takes a live texture. One
/// SceneKit scene serves the window's preview (an SCNView, drawn only while the lid moves) and the offline renders
/// (SCNRenderer snapshots) for the site and the review pages.
///
/// Every length is in millimetres. Apple's specs: 31.26 cm wide, 22.12 cm deep, 1.55 cm high closed (the feet aside).
/// Measured off Apple's front image of the 14-inch MacBook Pro M5 (used only to measure, never shipped): the base's
/// front is 11.3 mm high, so the lid is 3.9 mm with 0.3 mm between them shut; the feet stand 1.5 mm proud. The lid's
/// face: a 1.9 mm aluminium rim round black glass, the screen 301.6 x 195.9 mm with 5.5 mm of glass at the sides and
/// 5.6 mm at the top, its top corners continuous curves 4.2 mm long; the notch 36.9 x 6.4 mm, its lower corners
/// 2.7 mm; the lid's own corners continuous curves 11 mm long (exponent 2.35), which the base shares.
final class MacBookModel {
    enum Dim {
        static let width = 312.6, depth = 221.2
        static let baseT = 11.3, lidT = 3.9, gap = 0.3, foot = 1.5, footDia = 20.0
        static let cornerA = 11.0, cornerN = 2.35
        static let topR = 0.8, bottomR = 2.6
        static var deckY: Double { foot + baseT }
        static var front: Double { depth / 2 }
        static var back: Double { -depth / 2 }
        // the lid
        static let lidLen = 217.6, lidFrontR = 0.6, lidBackR = 1.3, rim = 1.9
        static let screenW = 301.6, screenH = 195.9, bezelTop = 5.6, glassBelow = 3.4
        static let screenCornerA = 4.2, screenCornerN = 2.3
        static let notchW = 36.9, notchH = 6.4, notchCornerA = 2.7, notchFillet = 0.8, lensBelow = 1.6
        // the hinge: shut, the lid lies 0.3 mm over the deck with its top edge flush with the front
        static let hingeZ = -108.2
        static var hingeY: Double { deckY - 1.6 }
        static let lidL0 = 1.0, lidT0 = 1.9          // the lid's bottom end and its screen face, from the axis (its end dips below
                                                   // the deck's back edge as it opens: no gap to see through at the hinge)
        // the deck
        static let pitch = 18.6, keyGap = 2.6, wellMargin = 1.8, wellFromBack = 10.5, wellDepth = 0.95, keyDrop = 0.06
        static let padW = 130.0, padD = 78.5, padFromFront = 10.0
        static let scoopHalf = 25.5
        static let grilleW = 10.0
    }

    let scene = SCNScene()
    /// The MacBook and its table (its shadows): turned round as a whole for the window's turntable, while the camera and
    /// the studio's lights stay where they are, so it is lit from every side as it is from the front.
    let stand = SCNNode()
    /// Turns on the hinge: `angle` is the lid's opening, 0 shut, 90 upright.
    let lid = SCNNode()
    /// The screen's material: set `screen.diffuse.contents` to an image or an sRGB MTLTexture (a view of the effect's
    /// target as .bgra8Unorm_srgb), the picture the right way up.
    let screen: SCNMaterial
    let cameraNode = SCNNode()
    /// The lid's own frame: x across, y up its face from its bottom end, z out of the glass.
    let lidBody = SCNNode()
    let keyLight = SCNNode()
    let boxLight = SCNNode()
    var angle: Double = 110 { didSet { pose(); lightKeys() } }
    /// The keyboard's backlight, 0 off to 1: a warm white through the legends and round the keys' edges.
    var backlight: Double = 1 { didSet { lightKeys() } }
    // (keys and the well a clear step blacker than the aluminium: little of the room in them)
    private let keyTop = MacBookModel.pbr(1, 1, 1, metal: 0.6, rough: 0.7)
    private let wellFloor = MacBookModel.pbr(0.0, 0.0, 0.0, metal: 1.0, rough: 0.8)
    private let keySide = MacBookModel.pbr(0.015, 0.015, 0.017, metal: 0.6, rough: 0.7)
    /// A faint pool of the site's blue on the table round the MacBook (hide it on a plain background).
    let floorGlow = SCNNode()
    /// The backlight as the lid has it now: `backlight`, dimmed to nothing as the lid comes down.
    var backlightLevel: Double { backlight * min(1, max(0, (angle - 6) / 16)) }       // (off as the lid comes down, as a real one goes dark)
    /// With `timedBacklight`, the keys' backlight reaches their shader as the time the scene is drawn at (Scene draws it at
    /// `MacBookModel.clock + backlightLevel`), not as their materials' emission intensity: SceneKit uploads a changed
    /// material with a blit encoder, each frame it changes, and a process that blits keeps about 60 MB more of the GPU
    /// driver's memory for as long as it does, measured (the window's demo dims the keys at the bottom of every fold, so
    /// it kept them for good). The same light either way: the pictures match value for value (`--check scenediff`).
    let timedBacklight: Bool
    /// The time Scene draws its first frame at. SceneKit gives shaders the time since the first frame drawn at a time other
    /// than zero (`scn_frame.time`); the keys' shader takes a time counted from zero (`clock` or more) as well, in case
    /// that ever changes.
    static let clock = 4.0
    private func lightKeys() {
        guard !timedBacklight else { return }
        let b = backlightLevel
        keyTop.emission.intensity = CGFloat(0.56 * b)
        wellFloor.emission.intensity = CGFloat(0.2 * b)
        keySide.emission.intensity = CGFloat(0.12 * b)
    }

    /// How fine the textures are: 1 for the offline pictures (the site, stills 2400 px wide), less for the settings
    /// window, whose MacBook is about 400 points wide. The window's look is the same (its textures are read at smaller
    /// mipmap levels anyway); its process stays small and the scene is made faster.
    let detail: Double
    /// (drawn on a background of its own, with the faint pool of blue on its table; the window draws its card instead)
    private let hasBackground: Bool

    /// `timedBacklight`: the keys' backlight comes from the time the scene is drawn at (see `timedBacklight`).
    init(background: Any? = nil, detail: Double = 1, timedBacklight: Bool = false) {
        (self.detail, self.timedBacklight, hasBackground) = (detail, timedBacklight, background != nil)
        screen = SCNMaterial()
        build()
        lightKeys()
        if let background { scene.background.contents = background } else { scene.background.contents = NSColor.clear }
        pose()
    }

    /// A point on the lid (its own frame: see `lidBody`) where it is now, in the scene.
    func lidPoint(_ x: Double, _ y: Double, _ z: Double = 0) -> SIMD3<Double> {
        SIMD3<Double>(lidBody.simdConvertPosition(SIMD3<Float>(Float(x), Float(y), Float(z)), to: nil))
    }

    /// The shade under a closing lid, on the deck, keys and trackpad (the room's light doesn't know the lid is there).
    private let underLid = SCNMaterial()
    /// (it fades in with its node's opacity: a material's transparency changed each frame is a blit each frame, as the
    /// backlight's intensity was, see `timedBacklight`)
    private let underLidNode = SCNNode()

    private func pose() {
        lid.eulerAngles = SCNVector3(CGFloat((90 - angle) * .pi / 180), 0, 0)
        underLidNode.opacity = CGFloat(0.62 * min(1, max(0, (55 - angle) / 47)))
    }

    // MARK: camera

    /// The three-quarter view: from the front left (`azimuth` degrees round from straight ahead), `elevation` above the
    /// deck. Fits the whole MacBook, its lid anywhere from shut to `maxAngle`, into a picture `size` (pixels) with
    /// `margin` (a fraction of the picture) clear all round, and returns where the MacBook's parts fall.
    func frame(size: CGSize, azimuth: Double = 34, elevation: Double = 22, distance: Double = 1150, margin: Double = 0.06, marginY: Double? = nil,
               maxAngle: Double = 130, focus: SIMD3<Double>? = nil, zoom: Double = 1) {
        place(MacBookModel.view(size: size, azimuth: azimuth, elevation: elevation, distance: distance, margin: margin, marginY: marginY,
                                maxAngle: maxAngle, focus: focus, zoom: zoom))
    }

    /// Puts the camera where `v` says.
    func place(_ v: View) {
        let cam = cameraNode.camera ?? SCNCamera()
        cam.fieldOfView = CGFloat(v.fov)
        cam.projectionDirection = .vertical
        cam.zNear = 200
        cam.zFar = 4000
        cam.wantsHDR = false
        cameraNode.camera = cam
        cameraNode.simdPosition = SIMD3<Float>(v.eye)
        cameraNode.simdLook(at: SIMD3<Float>(v.target), up: SIMD3<Float>(0, 1, 0), localFront: SIMD3<Float>(0, 0, -1))
        if cameraNode.parent == nil { scene.rootNode.addChildNode(cameraNode) }
    }

    /// A camera: where it is, what it looks at, its vertical field of view (degrees), and the picture's size (pixels).
    struct View {
        var eye: SIMD3<Double>, target: SIMD3<Double>, fov: Double, size: CGSize
        /// Where a point of the scene falls on the picture, in pixels from its top left (as SceneKit draws it).
        func project(_ p: SIMD3<Double>) -> CGPoint {
            let f = simd_normalize(target - eye), r = simd_normalize(simd_cross(f, SIMD3(0, 1, 0))), u = simd_cross(r, f)
            let d = p - eye, z = simd_dot(d, f), k = Double(size.height) / 2 / tan(fov * .pi / 360)
            return CGPoint(x: Double(size.width) / 2 + simd_dot(d, r) / z * k, y: Double(size.height) / 2 - simd_dot(d, u) / z * k)
        }
    }

    /// The three-quarter view (see `frame`), worked out without a scene.
    static func view(size: CGSize, azimuth: Double = 34, elevation: Double = 22, distance: Double = 1150, margin: Double = 0.06, marginY: Double? = nil,
                     maxAngle: Double = 130, focus: SIMD3<Double>? = nil, zoom: Double = 1) -> View {
        let az = azimuth * .pi / 180, el = elevation * .pi / 180
        let dir = SIMD3(-sin(az) * cos(el), sin(el), cos(az) * cos(el))
        var target = focus ?? SIMD3(0, 40, -10)
        let eye = target + dir * distance
        let pts = focus == nil ? MacBookModel.extent(maxAngle: maxAngle) : []
        let aspect = Double(size.width / size.height)
        var fov = 30.0
        for _ in 0..<8 {
            let f = simd_normalize(target - eye), r = simd_normalize(simd_cross(f, SIMD3(0, 1, 0))), u = simd_cross(r, f)
            if pts.isEmpty { break }
            var lo = SIMD2(Double.infinity, Double.infinity), hi = -lo
            for p in pts { let d = p - eye, z = simd_dot(d, f); let s = SIMD2(simd_dot(d, r) / z, simd_dot(d, u) / z); lo = simd_min(lo, s); hi = simd_max(hi, s) }
            let c = (lo + hi) / 2, half = (hi - lo) / 2
            // aim at the middle of what's seen
            let dist = simd_length(target - eye)
            target += (r * c.x + u * c.y) * dist
            let need = max(half.y / (1 - 2 * (marginY ?? margin)), half.x / aspect / (1 - 2 * margin))
            fov = 2 * atan(need) * 180 / .pi
        }
        if focus != nil { fov = 2 * atan(tan(15 * .pi / 180) / zoom) * 180 / .pi }
        return View(eye: eye, target: target, fov: fov, size: size)
    }

    /// A point on the lid's face (x across from its middle, y up from its bottom end; z out of the glass) with the lid at
    /// `angle`, in the scene, without moving the lid.
    static func lidPoint(_ x: Double, _ y: Double, _ z: Double = 0, angle: Double) -> SIMD3<Double> {
        let t = angle * .pi / 180
        let L = SIMD3(0, sin(t), cos(t)), N = SIMD3(0, -cos(t), sin(t)), axis = SIMD3(0, Dim.hingeY, Dim.hingeZ)
        return axis + SIMD3(x, 0, 0) + L * (Dim.lidL0 + y) + N * (z - Dim.lidT0)
    }

    /// Every point the MacBook reaches: its base and feet, and its lid's outline (front and back faces) from shut to `maxAngle`.
    static func extent(maxAngle: Double) -> [SIMD3<Double>] {
        var pts: [SIMD3<Double>] = []
        let w = Dim.width / 2, d = Dim.depth / 2
        for x in [-w, w] { for z in [-d, d] { pts.append(SIMD3(x, 0, z)); pts.append(SIMD3(x, Dim.deckY, z)) } }
        for a in stride(from: 0.0, through: maxAngle, by: 2) {
            let t = a * .pi / 180
            let L = SIMD3(0, sin(t), cos(t)), N = SIMD3(0, -cos(t), sin(t)), axis = SIMD3(0, Dim.hingeY, Dim.hingeZ)
            for x in [-w, w] { for l in [Dim.lidL0, Dim.lidL0 + Dim.lidLen] { for th in [Dim.lidT0, Dim.lidT0 + Dim.lidT] {
                pts.append(axis + SIMD3(x, 0, 0) + L * l - N * th)
            } } }
        }
        return pts
    }

    // MARK: building

    private func build() {
        let root = scene.rootNode
        root.addChildNode(stand)
        let fine = detail >= 1
        scene.lightingEnvironment.contents = fine ? MacBookModel.environment(width: 2048) : MacBookModel.windowRoom.light
        scene.lightingEnvironment.intensity = 1.45
        // materials
        let aluRough = 0.3
        let alu = MacBookModel.pbr(0.106, 0.111, 0.13, metal: 0.75, rough: aluRough)
        // (the window's edges a little less glossy: their roundings are a pixel or two across there, and a sharp highlight
        // on them broke into dots, to critics)
        let edge = fine ? alu : MacBookModel.pbr(0.106, 0.111, 0.13, metal: 0.75, rough: 0.5)
        let aluInner = MacBookModel.pbr(0.13, 0.132, 0.138, metal: 0.6, rough: 0.42)
        let black = MacBookModel.pbr(0.012, 0.012, 0.014, metal: 0, rough: 0.85)
        keySide.emission.contents = tex(MacBookModel.skirtGlow(), mipmapped: false)        // (the backlight at each key's foot)
        if timedBacklight {
            let read = "float t = scn_frame.time; _surface.emission.rgb *= clamp(t >= 2.0 ? t - \(MacBookModel.clock) : t, 0.0, 1.0);"
            for (m, k) in [(keyTop, 0.56), (wellFloor, 0.2), (keySide, 0.12)] { m.emission.intensity = CGFloat(k); m.shaderModifiers = [.surface: read] }
        }
        keyTop.diffuse.contents = tex(MacBookModel.pot(MacBookModel.legends(glow: false, s: 14 * detail)))
        keyTop.emission.contents = tex(MacBookModel.pot(MacBookModel.legends(glow: true, s: 14 * detail)), srgb: false)
        MacBookModel.crisp(keyTop.diffuse); MacBookModel.crisp(keyTop.emission)
        wellFloor.emission.contents = tex(MacBookModel.pot(MacBookModel.backlightSpill(s: 12 * detail)))
        MacBookModel.crisp(wellFloor.emission)
        let pad = MacBookModel.pbr(0.1, 0.105, 0.124, metal: 0.75, rough: 0.27)       // (glass: the deck's tone, glossier)
        let rubber = MacBookModel.pbr(0.025, 0.025, 0.027, metal: 0, rough: 0.95)
        let grille = MacBookModel.pbr(1, 1, 1, metal: 0.75, rough: aluRough)     // (the deck's own finish round the holes)
        let gt = MacBookModel.grilleTextures(s: max(8, 24 * detail))
        grille.diffuse.contents = tex(MacBookModel.pot(gt.0))
        grille.metalness.contents = tex(MacBookModel.pot(gt.1), srgb: false)
        MacBookModel.crisp(grille.diffuse); MacBookModel.crisp(grille.metalness)
        // (no anisotropy: seen edge-on the holes blur into an even darker strip instead of beating into stripes)
        grille.diffuse.maxAnisotropy = 1; grille.metalness.maxAnisotropy = 1

        // the base
        let base = SCNNode()
        stand.addChildNode(base)
        let o = Outline.rounded(Dim.width, Dim.depth, a: Dim.cornerA, e: Dim.cornerN, corner: 0.35, straight: 5, dense: { p in
            p.y < -Dim.depth / 2 + 0.01 && abs(p.x) < Dim.scoopHalf + 3   // (the front edge's middle: the scoop)
        }, denseStep: 0.2)
        base.addChildNode(node(MacBookModel.baseShell(o), edge))
        base.addChildNode(node(MacBookModel.deckTop(o), alu))
        base.addChildNode(node(MacBookModel.baseBottom(o), alu))
        // the keyboard, in its well
        let kb = MacBookModel.keyboard()
        base.addChildNode(node(MacBookModel.hole(kb.well, a: 3.2, depth: Dim.wellDepth, edge: 0.22), aluInner))
        base.addChildNode(node(MacBookModel.floor(kb.well, a: 3.2, y: Dim.deckY - Dim.wellDepth, uvRect: kb.well), wellFloor))
        base.addChildNode(node(kb.sides, keySide))
        base.addChildNode(node(kb.tops, keyTop))
        // Touch ID: a glossy black button in a satin ring, unlit
        let touchTop = MacBookModel.pbr(1, 1, 1, metal: 1.0, rough: 0.45)        // (black glass in a thin metal ring, no backlight)
        touchTop.diffuse.contents = tex(MacBookModel.touchRing(), mipmapped: false)
        base.addChildNode(node(kb.touchSides, keySide))
        base.addChildNode(node(kb.touchTop, touchTop))
        // the trackpad: glass, a hair below the deck in its opening
        let padRect = MacBookModel.padRect
        base.addChildNode(node(MacBookModel.hole(padRect, a: 6.0, depth: 0.9, edge: 0.15), aluInner))
        base.addChildNode(node(MacBookModel.floor(padRect, a: 6.0, y: Dim.deckY - 0.9), black))
        base.addChildNode(node(MacBookModel.slab(padRect.insetBy(dx: 0.22, dy: 0.22), a: 5.8, top: Dim.deckY - 0.06, bottom: Dim.deckY - 0.9, edge: 0.3), pad))
        // the speaker grilles beside the keys
        for s in [-1.0, 1.0] {
            let cx = s * (kb.well.maxX + (Dim.width / 2 - kb.well.maxX) * 0.42)
            let r = CGRect(x: cx - Dim.grilleW / 2, y: kb.well.minY, width: Dim.grilleW, height: kb.well.height)
            base.addChildNode(node(MacBookModel.decal(r, y: Dim.deckY + 0.02), grille))
        }
        // the feet, and the ports on the sides
        for x in [-131.0, 131.0] { for z in [-86.0, 86.0] { base.addChildNode(node(MacBookModel.foot(x: x, z: z), rubber)) } }
        let port = SCNMaterial()
        port.lightingModel = .physicallyBased
        port.metalness.contents = 0.3; port.roughness.contents = 0.5
        port.writesToDepthBuffer = false
        for (mesh, img) in MacBookModel.ports() {
            let m = port.copy() as! SCNMaterial
            let t = tex(img, bilinear: true)              // (one picture for both: the transparency is its alpha, never sRGB-coded)
            m.diffuse.contents = t
            m.transparent.contents = t
            m.transparencyMode = .aOne
            m.blendMode = .alpha
            MacBookModel.crisp(m.diffuse); MacBookModel.crisp(m.transparent)
            let n = node(mesh, m); n.renderingOrder = 3
            base.addChildNode(n)
        }

        // the lid
        lid.simdPosition = SIMD3<Float>(0, Float(Dim.hingeY), Float(Dim.hingeZ))
        stand.addChildNode(lid)
        let body = lidBody
        body.simdPosition = SIMD3<Float>(0, Float(Dim.lidL0), Float(-Dim.lidT0))
        lid.addChildNode(body)
        let lo = Outline.rounded(Dim.width, Dim.lidLen, a: Dim.cornerA, e: Dim.cornerN, corner: 0.35, straight: 5)
        let lidOutline = lo.shifted(SIMD2(0, Dim.lidLen / 2))       // (its bottom end at y = 0)
        // (the window's lid back a touch lighter and softer, a satin Space Black: turned round to face you it was a black
        // slab against the dark card, to critics; it never shows from the three-quarter view, so that view is as it was)
        let back = fine ? edge : MacBookModel.pbr(0.16, 0.165, 0.185, metal: 0.45, rough: 0.5)
        body.addChildNode(node(MacBookModel.lidShell(lidOutline, withBack: false), edge))
        body.addChildNode(node(MacBookModel.lidBack(lidOutline), back))
        // the hinge's cover: a dark round spine along the lid's bottom end, that turns with it
        let spine = MacBookModel.pbr(0.05, 0.05, 0.053, metal: 0.6, rough: 0.4)
        body.addChildNode(node(MacBookModel.barrel(x0: -Dim.width / 2 + 9, x1: Dim.width / 2 - 9, y: Dim.lidT / 2 + 0.05, z: -Dim.lidT / 2, r: Dim.lidT / 2), spine))
        // (unlit, like the screen and its notch: the glass's shine comes from the sheen over all three)
        let glass = SCNMaterial()
        glass.lightingModel = .constant
        glass.diffuse.contents = tex(MacBookModel.glassShade(), mipmapped: false)
        let glassRing = lidOutline.inset(Dim.rim)
        body.addChildNode(node(MacBookModel.fan(glassRing, z: 0, uv: true), glass))
        // the screen: the live picture, cut to its shape (rounded top corners, the notch) by a mask
        screen.lightingModel = .constant
        screen.diffuse.contents = NSColor.black
        // (a lit panel's black is a breath lighter than the glass round it: with none, an effect's dark read as a wide
        // bezel, to critics)
        screen.emission.contents = NSColor(white: 0.022, alpha: 1)
        screen.multiply.contents = fine ? MacBookModel.screenMask() : MacBookModel.windowMask ?? {
            let t = tex(MacBookModel.screenMask(width: Int(4096 * detail)), srgb: false, gray: true)
            MacBookModel.windowMask = t
            return t
        }()
        MacBookModel.crisp(screen.multiply)
        screen.diffuse.mipFilter = .linear
        screen.diffuse.maxAnisotropy = 16
        let sx = Dim.screenW / 2, sTop = Dim.lidLen - Dim.bezelTop, sBottom = sTop - Dim.screenH
        body.addChildNode(node(MacBookModel.quad([SIMD3(-sx, sBottom, 0.05), SIMD3(sx, sBottom, 0.05), SIMD3(sx, sTop, 0.05), SIMD3(-sx, sTop, 0.05)], n: SIMD3(0, 0, 1)), screen))
        // the camera in the notch
        let lensRing = SCNMaterial(); lensRing.lightingModel = .constant; lensRing.diffuse.contents = NSColor(srgbRed: 0.075, green: 0.075, blue: 0.09, alpha: 1)
        let lens = SCNMaterial(); lens.lightingModel = .constant; lens.diffuse.contents = NSColor(srgbRed: 0.05, green: 0.055, blue: 0.13, alpha: 1)
        body.addChildNode(node(MacBookModel.disc(c: SIMD3(0, sTop - Dim.lensBelow, 0.07), r: 0.55), lensRing))
        body.addChildNode(node(MacBookModel.disc(c: SIMD3(0, sTop - Dim.lensBelow, 0.08), r: 0.42), lens))
        // the glass's reflection, over everything on the lid's face
        // (its own reflection, designed: dark, a soft diagonal sweep and a faint sky, stronger at grazing angles; the
        // room's lighting is for the aluminium, and the glass took a grey wash from its table and cards)
        let sheen = SCNMaterial()
        sheen.lightingModel = .constant
        sheen.diffuse.contents = NSColor.black
        sheen.reflective.contents = fine ? MacBookModel.glassEnvironment(width: 1024) : MacBookModel.windowRoom.glass
        sheen.reflective.intensity = 0.36
        sheen.fresnelExponent = 0.5
        sheen.blendMode = .add
        sheen.writesToDepthBuffer = false
        let sheenNode = node(MacBookModel.fan(glassRing, z: 0.1, uv: false), sheen)
        sheenNode.renderingOrder = 10
        body.addChildNode(sheenNode)

        underLid.lightingModel = .constant
        underLid.diffuse.contents = tex(MacBookModel.underLidShade(), mipmapped: false)
        underLid.transparent.contents = underLid.diffuse.contents
        underLid.transparencyMode = .aOne
        underLid.blendMode = .alpha
        underLid.writesToDepthBuffer = false
        underLidNode.geometry = MacBookModel.quad([SIMD3(-Dim.width / 2 + 2, Dim.deckY + 0.06, Dim.front - 2), SIMD3(Dim.width / 2 - 2, Dim.deckY + 0.06, Dim.front - 2),
                                                   SIMD3(Dim.width / 2 - 2, Dim.deckY + 0.06, Dim.back + 2), SIMD3(-Dim.width / 2 + 2, Dim.deckY + 0.06, Dim.back + 2)], n: SIMD3(0, 1, 0), uv: true).geometry(underLid, device: buffers)
        underLidNode.renderingOrder = 6
        stand.addChildNode(underLidNode)
        // a dark line where the lid meets the deck at the back
        let hingeShade = SCNMaterial()
        hingeShade.lightingModel = .constant
        hingeShade.diffuse.contents = tex(MacBookModel.hingeShade(), mipmapped: false)
        hingeShade.transparent.contents = hingeShade.diffuse.contents
        hingeShade.transparencyMode = .aOne
        hingeShade.blendMode = .alpha
        hingeShade.writesToDepthBuffer = false
        let hs = node(MacBookModel.quad([SIMD3(-Dim.width / 2 + 8, Dim.deckY + 0.05, Dim.back + 5), SIMD3(Dim.width / 2 - 8, Dim.deckY + 0.05, Dim.back + 5),
                                         SIMD3(Dim.width / 2 - 8, Dim.deckY + 0.05, Dim.back + 0.2), SIMD3(-Dim.width / 2 + 8, Dim.deckY + 0.05, Dim.back + 0.2)], n: SIMD3(0, 1, 0), uv: true), hingeShade)
        hs.renderingOrder = 6
        stand.addChildNode(hs)

        // light: a soft key from above for the shadows, and the shadow on the table
        let l = SCNLight()
        l.type = .directional
        l.intensity = 260
        l.color = NSColor(srgbRed: 0.93, green: 0.95, blue: 1, alpha: 1)
        l.castsShadow = true
        l.shadowMode = .deferred
        // (a smaller map for the window, its blur radius in its texels halved to match: the same softness on the table)
        l.shadowMapSize = fine ? CGSize(width: 4096, height: 4096) : CGSize(width: 2048, height: 2048)
        l.shadowSampleCount = 32
        l.shadowRadius = fine ? 32 : 16
        l.shadowColor = NSColor(white: 0, alpha: 0.32)
        l.automaticallyAdjustsShadowProjection = false
        l.maximumShadowDistance = 5000
        l.orthographicScale = 440
        l.zNear = 1; l.zFar = 3000
        l.shadowBias = 2
        keyLight.light = l
        keyLight.simdPosition = SIMD3<Float>(-70, 1000, 180)
        keyLight.simdLook(at: SIMD3<Float>(0, 0, -20), up: SIMD3<Float>(0, 1, 0), localFront: SIMD3<Float>(0, 0, -1))
        root.addChildNode(keyLight)
        // a broad soft box close above and behind on the right: its reflection lies across the deck and the lid's back
        // as a gradient, as a studio light near the subject does (the room alone is too far away to vary across them)
        let box = SCNLight()
        box.type = .area
        box.areaType = .rectangle
        box.areaExtents = simd_float3(380, 150, 1)
        box.intensity = 8500
        box.color = NSColor(srgbRed: 0.95, green: 0.96, blue: 1, alpha: 1)
        box.drawsArea = false
        boxLight.light = box
        boxLight.simdPosition = SIMD3<Float>(420, 330, -680)
        boxLight.simdLook(at: SIMD3<Float>(0, 0, 0), up: SIMD3<Float>(0, 1, 0), localFront: SIMD3<Float>(0, 0, -1))
        root.addChildNode(boxLight)

        let fm = SCNMaterial(); fm.lightingModel = .shadowOnly
        let fn: SCNNode
        if buffers != nil {
            fn = node(MacBookModel.quad([SIMD3(-1500, 0, 1500), SIMD3(1500, 0, 1500), SIMD3(1500, 0, -1500), SIMD3(-1500, 0, -1500)], n: SIMD3(0, 1, 0), uv: true), fm)
        } else {
            let floor = SCNPlane(width: 3000, height: 3000)
            floor.materials = [fm]
            fn = SCNNode(geometry: floor)
            fn.eulerAngles.x = -.pi / 2
        }
        stand.addChildNode(fn)
        // a soft dark contact shadow under the base
        let ao = SCNMaterial()
        ao.lightingModel = .constant
        ao.diffuse.contents = tex(MacBookModel.contactShadow())
        ao.writesToDepthBuffer = false
        ao.blendMode = .alpha
        ao.transparent.contents = ao.diffuse.contents
        ao.transparencyMode = .aOne
        let aoNode = node(MacBookModel.quad([SIMD3(-190, 0.05, 140), SIMD3(190, 0.05, 140), SIMD3(190, 0.05, -140), SIMD3(-190, 0.05, -140)], n: SIMD3(0, 1, 0), uv: true), ao)
        aoNode.renderingOrder = 5        // (after the background, which SceneKit draws after the opaque parts)
        stand.addChildNode(aoNode)
        let glow = SCNMaterial()
        glow.lightingModel = .constant
        glow.diffuse.contents = hasBackground ? MacBookModel.floorPool() : nil
        glow.writesToDepthBuffer = false
        glow.blendMode = .alpha
        glow.transparent.contents = glow.diffuse.contents
        glow.transparencyMode = .aOne
        floorGlow.geometry = MacBookModel.quad([SIMD3(-700, 0.02, 520), SIMD3(700, 0.02, 520), SIMD3(700, 0.02, -520), SIMD3(-700, 0.02, -520)], n: SIMD3(0, 1, 0), uv: true).geometry(glow)
        floorGlow.renderingOrder = 4
        stand.addChildNode(floorGlow)
    }

    private func node(_ m: Mesh, _ mat: SCNMaterial) -> SCNNode { SCNNode(geometry: m.geometry(mat, device: buffers)) }
    /// The window's geometry is drawn from Metal buffers of its own (see Mesh.geometry); the offline pictures' as before.
    private lazy var buffers: MTLDevice? = detail < 1 ? MTLCreateSystemDefaultDevice() : nil

    /// A picture for a material. As it is for the offline pictures (detail 1: as the owner approved them); for the window,
    /// a texture of its own made here with its mipmap levels drawn on the CPU, so the process keeps no second copy of
    /// the picture (SceneKit keeps a picture's pixels besides its texture: 20 MB for each of the larger ones) and no
    /// blit encoder is ever made (the first one costs a process about 60 MB of driver memory).
    /// `mipmapped: false` for the pictures SceneKit drew without (no mipmap filter); `bilinear` for those it made
    /// mipmaps for itself, made as the GPU makes them (see below), so they look as they did.
    /// `gray`: a grey picture kept as one channel (a quarter of the memory), read back as grey (r, r, r, 1).
    private func tex(_ img: CGImage, srgb: Bool = true, mipmapped: Bool = true, bilinear: Bool = false, gray: Bool = false) -> Any {
        guard detail < 1, let dev = MTLCreateSystemDefaultDevice() else { return img }
        let w = img.width, h = img.height
        let levels = mipmapped ? Int(log2(Double(max(w, h)))) + 1 : 1
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: gray ? .r8Unorm : srgb ? .rgba8Unorm_srgb : .rgba8Unorm, width: w, height: h, mipmapped: mipmapped)
        if gray { d.swizzle = MTLTextureSwizzleChannels(red: .red, green: .red, blue: .red, alpha: .one) }
        d.usage = .shaderRead
        d.storageMode = .shared
        guard let t = dev.makeTexture(descriptor: d),
              let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), let base = c.data else { return img }
        c.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        func put(_ px: UnsafeRawPointer, _ lw: Int, _ lh: Int, _ level: Int) {
            guard gray else { return t.replace(region: MTLRegionMake2D(0, 0, lw, lh), mipmapLevel: level, withBytes: px, bytesPerRow: lw * 4) }
            let rgba = px.assumingMemoryBound(to: UInt8.self)
            let r = [UInt8](unsafeUninitializedCapacity: lw * lh) { b, n in for i in 0..<(lw * lh) { b[i] = rgba[i * 4] }; n = lw * lh }
            t.replace(region: MTLRegionMake2D(0, 0, lw, lh), mipmapLevel: level, withBytes: r, bytesPerRow: lw)
        }
        put(base, w, h, 0)
        // each level the average of 2 x 2 texels of the one above, in linear light for colour (as the GPU's own mipmaps
        // are: averaged as stored, thin lit legends came out dimmer)
        let toLinear: [Float] = (0..<256).map { let v = Float($0) / 255; return srgb ? (v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)) : v }
        func encode(_ v: Float) -> UInt8 {
            let x = max(0, min(1, v)), e = srgb ? (x <= 0.0031308 ? x * 12.92 : 1.055 * pow(x, 1 / 2.4) - 0.055) : x
            return UInt8((e * 255).rounded())
        }
        var cur = [UInt8](UnsafeBufferPointer(start: base.assumingMemoryBound(to: UInt8.self), count: w * h * 4))
        var cw = w, ch = h
        for k in 1..<levels {
            let lw = max(1, cw / 2), lh = max(1, ch / 2)
            var next = [UInt8](repeating: 0, count: lw * lh * 4)
            if bilinear {
                // (one bilinear sample of the level above at each texel's centre, as the GPU's generateMipmaps does: for an
                // odd size it weighs in the texels a box of 2 x 2 would skip)
                func axis(_ i: Int, _ n: Int, _ m: Int) -> (Int, Int, Float) {
                    let u = (Float(i) + 0.5) * Float(n) / Float(m) - 0.5, i0 = max(0, Int(u.rounded(.down)))
                    return (min(n - 1, i0), min(n - 1, i0 + 1), max(0, min(1, u - Float(i0))))
                }
                for y in 0..<lh { let (y0, y1, fy) = axis(y, ch, lh); for x in 0..<lw { let (x0, x1, fx) = axis(x, cw, lw); for q in 0..<4 {
                    let a = cur[(y0 * cw + x0) * 4 + q], b = cur[(y0 * cw + x1) * 4 + q], c = cur[(y1 * cw + x0) * 4 + q], d = cur[(y1 * cw + x1) * 4 + q]
                    let wa = (1 - fx) * (1 - fy), wb = fx * (1 - fy), wc = (1 - fx) * fy, wd = fx * fy
                    if q == 3 { next[(y * lw + x) * 4 + q] = UInt8(max(0, min(255, (Float(a) * wa + Float(b) * wb + Float(c) * wc + Float(d) * wd).rounded()))); continue }
                    next[(y * lw + x) * 4 + q] = encode(toLinear[Int(a)] * wa + toLinear[Int(b)] * wb + toLinear[Int(c)] * wc + toLinear[Int(d)] * wd)
                } } }
                put(next, lw, lh, k)
                (cur, cw, ch) = (next, lw, lh)
                continue
            }
            for y in 0..<lh { for x in 0..<lw { for q in 0..<4 {
                let x0 = min(cw - 1, 2 * x), x1 = min(cw - 1, 2 * x + 1), y0 = min(ch - 1, 2 * y), y1 = min(ch - 1, 2 * y + 1)
                let a = cur[(y0 * cw + x0) * 4 + q], b = cur[(y0 * cw + x1) * 4 + q], c = cur[(y1 * cw + x0) * 4 + q], d = cur[(y1 * cw + x1) * 4 + q]
                if q == 3 { next[(y * lw + x) * 4 + q] = UInt8((Int(a) + Int(b) + Int(c) + Int(d) + 2) / 4); continue }
                next[(y * lw + x) * 4 + q] = encode((toLinear[Int(a)] + toLinear[Int(b)] + toLinear[Int(c)] + toLinear[Int(d)]) / 4)
            } } }
            put(next, lw, lh, k)
            (cur, cw, ch) = (next, lw, lh)
        }
        return t
    }

    static func pbr(_ r: Double, _ g: Double, _ b: Double, metal: Double, rough: Double) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = NSColor(srgbRed: r, green: g, blue: b, alpha: 1)
        m.metalness.contents = metal
        m.roughness.contents = rough
        return m
    }

    /// A picture as a texture with its whole mipmap chain built by the GPU (SceneKit leaves odd-sized pictures without
    /// one, and fine detail like the grille's holes then beats against the pixels instead of averaging out).
    static func mipped(_ img: CGImage, srgb: Bool = true) -> Any {
        guard let dev = MTLCreateSystemDefaultDevice() else { return img }
        let opts: [MTKTextureLoader.Option: Any] = [.generateMipmaps: true, .SRGB: srgb, .textureStorageMode: MTLStorageMode.private.rawValue,
                                                     .textureUsage: MTLTextureUsage.shaderRead.rawValue]
        return (try? MTKTextureLoader(device: dev).newTexture(cgImage: img, options: opts)) ?? img
    }

    /// A picture resampled to the next power-of-two size (SceneKit builds a full mipmap chain for those).
    static func pot(_ img: CGImage) -> CGImage {
        func p2(_ v: Int) -> Int { var n = 1; while n < v { n *= 2 }; return n }
        let W = p2(img.width), H = p2(img.height)
        if W == img.width && H == img.height { return img }
        let c = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.interpolationQuality = .high
        c.draw(img, in: CGRect(x: 0, y: 0, width: W, height: H))
        return c.makeImage()!
    }

    static func crisp(_ p: SCNMaterialProperty) {
        p.mipFilter = .linear
        p.minificationFilter = .linear
        p.magnificationFilter = .linear
        p.maxAnisotropy = 16
        p.wrapS = .clamp; p.wrapT = .clamp
    }

    // MARK: the base's parts

    /// The base's sides: from the deck's flat (6.5 mm in from the edge) over a 0.6 mm top edge, down the side, round a
    /// 2.6 mm bottom edge to the underside. The front edge's middle has the thumb scoop, a shallow dish (below).
    static func baseShell(_ o: Outline) -> Mesh {
        let top = Dim.deckY, bot = Dim.foot, r1 = Dim.topR, r2 = Dim.bottomR
        var prof: [ProfilePt] = []
        for d in stride(from: 6.5, to: r1 + 0.01, by: -0.3) { prof.append(ProfilePt(off: -d, h: top, nOff: 0, nH: 1)) }
        for k in 0...8 { let f = Double(k) / 8 * .pi / 2; let phi = .pi / 2 - f; prof.append(ProfilePt(off: -r1 + r1 * cos(phi), h: top - r1 + r1 * sin(phi), nOff: cos(phi), nH: sin(phi))) }
        var y = top - r1 - 0.3
        while y > top - 4.9 { prof.append(ProfilePt(off: 0, h: y, nOff: 1, nH: 0)); y -= 0.3 }
        while y > bot + r2 + 0.2 { prof.append(ProfilePt(off: 0, h: y, nOff: 1, nH: 0)); y -= 1.2 }
        for k in 0...12 { let phi = -Double(k) / 12 * .pi / 2; prof.append(ProfilePt(off: -r2 + r2 * cos(phi), h: bot + r2 + r2 * sin(phi), nOff: cos(phi), nH: sin(phi))) }
        for d in [3.6, 5.0, 6.5] { prof.append(ProfilePt(off: -d, h: bot, nOff: 0, nH: -1)) }
        // the scoop: a dish machined into the front edge's middle, an ellipsoid (49.9 mm across, 12 mm in section, its
        // centre above and in front of the edge) taken out of it: 50 mm wide where it meets the edge, 1.8 mm down the
        // front and 2.8 mm back into the deck at its middle, its sides arcs. Points inside the ellipsoid are pushed out to
        // its surface along lines from its centre, so they keep their order (no folds) and the face is one smooth curve.
        let C = SIMD3(0.0, top + 9.09, Dim.front + 5.02), EA = 49.9, EB = 12.0
        func dish(_ p: SIMD3<Double>) -> SIMD3<Double>? {
            let q = p - C
            let r = ((q.x / EA) * (q.x / EA) + (q.y / EB) * (q.y / EB) + (q.z / EB) * (q.z / EB)).squareRoot()
            return r < 1 && r > 1e-6 ? C + q / r : nil
        }
        var columns: [[ProfilePt]] = []
        var numeric = Set<Int>()
        var moved: [Int: [SIMD3<Double>?]] = [:]
        for (i, p) in o.p.enumerated() {
            columns.append(prof)
            let onFront = o.n[i].y < -0.999 && abs(p.y + Dim.depth / 2) < 0.01 && abs(p.x) < Dim.scoopHalf + 1
            guard onFront else { continue }
            let col: [SIMD3<Double>?] = prof.map { q in dish(SIMD3(p.x + o.n[i].x * q.off, q.h, -(p.y + o.n[i].y * q.off))) }
            if col.contains(where: { $0 != nil }) { moved[i] = col; numeric.insert(i) }
        }
        return band(o, columns, numeric: numeric, override: moved) { p, n, q in
            (SIMD3(p.x + n.x * q.off, q.h, -(p.y + n.y * q.off)), SIMD3(n.x * q.nOff, q.nH, -n.y * q.nOff))
        }
    }

    /// The deck's flat top: inside the shell's inner ring, with openings for the keyboard and the trackpad.
    static func deckTop(_ o: Outline) -> Mesh {
        let ring = o.inset(6.5)
        let kb = keyboard().well
        // (the openings' outlines where their rounded edges meet the deck)
        let holes = [Outline.rect(kb, a: 3.2, e: 2.3).inset(-0.22), Outline.rect(padRect, a: 6.0, e: 2.3).inset(-0.15)]
        return Triangulate.withHoles(outer: ring.p.map { SIMD2($0.x, -$0.y) }, holes: holes.map { $0.p }, y: Dim.deckY, up: true)
    }

    static func baseBottom(_ o: Outline) -> Mesh {
        let ring = o.inset(6.5)
        return fan(ring.p.map { SIMD3($0.x, Dim.foot, -$0.y) }, n: SIMD3(0, -1, 0))
    }

    /// The trackpad's opening, in world x and z (CGRect: x, y = z).
    static var padRect: CGRect {
        CGRect(x: -Dim.padW / 2, y: Dim.front - Dim.padFromFront - Dim.padD, width: Dim.padW, height: Dim.padD)
    }

    /// An opening's walls: from the deck over a small rounded edge, straight down `depth`. `r` in world x, z.
    static func hole(_ r: CGRect, a: Double, depth: Double, edge: Double) -> Mesh {
        let o = Outline.rect(r, a: a, e: 2.3)
        var prof: [ProfilePt] = []
        for k in 0...5 { let phi = Double(k) / 5 * .pi / 2; prof.append(ProfilePt(off: edge - edge * sin(phi), h: Dim.deckY - edge + edge * cos(phi), nOff: -sin(phi), nH: cos(phi))) }
        prof.append(ProfilePt(off: 0, h: Dim.deckY - depth, nOff: -1, nH: 0))
        return band(o, Array(repeating: prof, count: o.p.count), numeric: []) { p, n, q in
            (SIMD3(p.x + n.x * q.off, q.h, p.y + n.y * q.off), SIMD3(n.x * q.nOff, q.nH, n.y * q.nOff))
        }
    }

    static func floor(_ r: CGRect, a: Double, y: Double, uvRect: CGRect? = nil) -> Mesh {
        var m = fan(Outline.rect(r, a: a, e: 2.3).p.map { SIMD3($0.x, y, $0.y) }, n: SIMD3(0, 1, 0))
        if let u = uvRect { for k in m.p.indices { m.t[k] = SIMD2<Float>(Float((Double(m.p[k].x) - u.minX) / u.width), Float((Double(m.p[k].z) - u.minY) / u.height)) } }
        return m
    }

    /// A rounded slab (a key, the trackpad): a flat top, a rounded top edge, straight sides down to `bottom`.
    static func slab(_ r: CGRect, a: Double, top: Double, bottom: Double, edge: Double, uv: ((Double, Double) -> SIMD2<Double>)? = nil, split: Bool = false) -> Mesh {
        let parts = slabParts(r, a: a, top: top, bottom: bottom, edge: edge, uv: uv)
        return parts.sides.merged(with: parts.top)
    }

    static func slabParts(_ r: CGRect, a: Double, top: Double, bottom: Double, edge: Double, uv: ((Double, Double) -> SIMD2<Double>)? = nil, cornerStep: Double = 0.35) -> (sides: Mesh, top: Mesh) {
        let o = Outline.rect(r, a: a, e: 2.3, corner: cornerStep)
        var prof: [ProfilePt] = []
        let steps = 5
        for k in 0...steps { let phi = .pi / 2 - Double(k) / Double(steps) * .pi / 2; prof.append(ProfilePt(off: -edge + edge * cos(phi), h: top - edge + edge * sin(phi), nOff: cos(phi), nH: sin(phi))) }
        prof.append(ProfilePt(off: 0, h: bottom, nOff: 1, nH: 0))
        let sides = band(o, Array(repeating: prof, count: o.p.count), numeric: []) { p, n, q in
            (SIMD3(p.x + n.x * q.off, q.h, p.y + n.y * q.off), SIMD3(n.x * q.nOff, q.nH, n.y * q.nOff))
        }
        let ring = o.inset(edge).p.map { SIMD3($0.x, top, $0.y) }
        var t = fan(ring, n: SIMD3(0, 1, 0))
        if let uv { for k in t.p.indices { t.t[k] = SIMD2<Float>(uv(Double(t.p[k].x), Double(t.p[k].z))) } }
        return (sides, t)
    }

    /// A flat rectangle on the deck (`r` in world x, z), its texture the right way round seen from the front.
    static func decal(_ r: CGRect, y: Double) -> Mesh {
        quad([SIMD3(r.minX, y, r.maxY), SIMD3(r.maxX, y, r.maxY), SIMD3(r.maxX, y, r.minY), SIMD3(r.minX, y, r.minY)], n: SIMD3(0, 1, 0), uv: true)
    }

    static func foot(x: Double, z: Double) -> Mesh {
        let r = Dim.footDia / 2, h = Dim.foot
        let o = Outline.circle(r: r, step: 0.6)
        var prof: [ProfilePt] = [ProfilePt(off: 0, h: h + 0.2, nOff: 1, nH: 0), ProfilePt(off: 0, h: 0.7, nOff: 1, nH: 0)]
        for k in 1...6 { let phi = -Double(k) / 6 * .pi / 2; prof.append(ProfilePt(off: -0.7 + 0.7 * cos(phi), h: 0.7 + 0.7 * sin(phi), nOff: cos(phi), nH: sin(phi))) }
        var m = band(o, Array(repeating: prof, count: o.p.count), numeric: []) { p, n, q in
            (SIMD3(x + p.x + n.x * q.off, q.h, z + p.y + n.y * q.off), SIMD3(n.x * q.nOff, q.nH, n.y * q.nOff))
        }
        m = m.merged(with: fan(o.inset(0.7).p.map { SIMD3(x + $0.x, 0, z + $0.y) }, n: SIMD3(0, -1, 0)))
        return m
    }

    /// The ports: left, MagSafe 3, two Thunderbolt, the headphone jack; right, HDMI, Thunderbolt, the SD card slot. Each
    /// is a picture on the side (40 pixels a millimetre) that gives it depth: a lit chamfer round the opening, the dark
    /// inside with its lower wall catching a little light, a USB-C port's tongue, MagSafe's contacts.
    static func ports() -> [(Mesh, CGImage)] {
        enum Kind { case magsafe, usbc, jack, hdmi, sd }
        var out: [(Mesh, CGImage)] = []
        let yc = Dim.foot + Dim.baseT * 0.53, b = Dim.back
        func port(_ side: Double, _ zc: Double, _ len: Double, _ h: Double, _ kind: Kind) {
            let m = 0.5, L = len + 2 * m, Hh = h + 2 * m
            let x = side * (Dim.width / 2 + 0.03)
            // (seen from its own side, the picture's left is toward the back on the left side, the front on the right)
            let z0 = side < 0 ? zc - L / 2 : zc + L / 2, z1 = side < 0 ? zc + L / 2 : zc - L / 2
            let mesh = quad([SIMD3(x, yc - Hh / 2, z0), SIMD3(x, yc - Hh / 2, z1), SIMD3(x, yc + Hh / 2, z1), SIMD3(x, yc + Hh / 2, z0)], n: SIMD3(side, 0, 0), uv: true)
            let k = 40.0, W = Int(L * k), H = Int(Hh * k)
            let cs = CGColorSpace(name: CGColorSpace.sRGB)!
            let c = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            c.scaleBy(x: CGFloat(k), y: CGFloat(k))                  // millimetres, y up
            let open = CGRect(x: m, y: m, width: len, height: h)
            let rad = kind == .jack ? h / 2 : kind == .sd ? 0.5 : kind == .hdmi ? 0.8 : h / 2
            func rr(_ r: CGRect, _ q: Double) -> CGPath { CGPath(roundedRect: r, cornerWidth: min(q, r.width / 2), cornerHeight: min(q, r.height / 2), transform: nil) }
            // the chamfer: a thin bright ring, brighter along the top (lit from above)
            let ring = open.insetBy(dx: -0.28, dy: -0.28)
            let g = CGGradient(colorsSpace: cs, colors: [CGColor(srgbRed: 0.1, green: 0.1, blue: 0.11, alpha: 1), CGColor(srgbRed: 0.19, green: 0.19, blue: 0.2, alpha: 1)] as CFArray, locations: [0.3, 1])!
            c.saveGState(); c.addPath(rr(ring, rad + 0.28)); c.clip()
            c.drawLinearGradient(g, start: CGPoint(x: 0, y: ring.minY), end: CGPoint(x: 0, y: ring.maxY), options: [])
            c.restoreGState()
            // the inside: black, its lower wall a little lit
            c.saveGState(); c.addPath(rr(open, rad)); c.clip()
            let gi = CGGradient(colorsSpace: cs, colors: [CGColor(srgbRed: 0.05, green: 0.05, blue: 0.055, alpha: 1), CGColor(srgbRed: 0.0, green: 0.0, blue: 0.0, alpha: 1)] as CFArray, locations: [0, 0.4])!
            c.drawLinearGradient(gi, start: CGPoint(x: 0, y: open.minY), end: CGPoint(x: 0, y: open.maxY), options: [])
            switch kind {
            case .usbc:      // the tongue
                let t = CGRect(x: open.midX - len * 0.36, y: open.midY - 0.33, width: len * 0.72, height: 0.66)
                c.setFillColor(CGColor(srgbRed: 0.055, green: 0.055, blue: 0.06, alpha: 1)); c.addPath(rr(t, 0.3)); c.fillPath()
                c.setFillColor(CGColor(srgbRed: 0.16, green: 0.16, blue: 0.17, alpha: 1)); c.fill(CGRect(x: t.minX + 0.3, y: t.maxY - 0.1, width: t.width - 0.6, height: 0.1))
            case .magsafe:   // five contacts along the bottom
                for i in 0..<5 { let px = open.midX + Double(i - 2) * 1.5
                    c.setFillColor(CGColor(srgbRed: 0.35, green: 0.29, blue: 0.16, alpha: 1)); c.fillEllipse(in: CGRect(x: px - 0.32, y: open.minY + 0.55, width: 0.64, height: 0.5)) }
            case .jack:
                c.setFillColor(CGColor(srgbRed: 0.0, green: 0.0, blue: 0.0, alpha: 1)); c.fillEllipse(in: open.insetBy(dx: 0.6, dy: 0.6))
            default: break
            }
            c.restoreGState()
            out.append((mesh, c.makeImage()!))
        }
        port(-1, b + 26, 15.0, 3.0, .magsafe); port(-1, b + 45, 8.4, 2.6, .usbc); port(-1, b + 60, 8.4, 2.6, .usbc); port(-1, b + 100, 3.6, 3.6, .jack)
        port(1, b + 27, 14.2, 4.4, .hdmi); port(1, b + 46, 8.4, 2.6, .usbc); port(1, b + 76, 24.5, 2.3, .sd)
        return out
    }

    // MARK: the keyboard

    struct Keyboard { var well: CGRect; var sides: Mesh; var tops: Mesh; var touchSides: Mesh; var touchTop: Mesh }
    private static var keyboardCache: Keyboard?

    /// The US keyboard of the 14-inch MacBook Pro: six rows on an 18.6 mm pitch, keys 16 mm across with rounded
    /// corners, a full-height function row with Touch ID, the inverted-T arrows. Every key is one mesh (sides, and tops
    /// whose texture carries the legends).
    static func keyboard() -> Keyboard {
        if let k = keyboardCache { return k }
        let keys = keyLayout()
        let kx0 = keys.map { $0.r.minX }.min()!, kx1 = keys.map { $0.r.maxX }.max()!
        let kz0 = keys.map { $0.r.minY }.min()!, kz1 = keys.map { $0.r.maxY }.max()!
        let well = CGRect(x: kx0 - Dim.wellMargin, y: kz0 - Dim.wellMargin, width: kx1 - kx0 + 2 * Dim.wellMargin, height: kz1 - kz0 + 2 * Dim.wellMargin)
        var sides = Mesh(), tops = Mesh(), touchSides = Mesh(), touchTop = Mesh()
        let top = Dim.deckY - Dim.keyDrop, bottom = Dim.deckY - Dim.wellDepth
        for k in keys {
            var p = slabParts(k.r, a: 2.1, top: top, bottom: bottom, edge: 0.45, uv: { x, z in SIMD2((x - kx0) / (kx1 - kx0), (z - kz0) / (kz1 - kz0)) }, cornerStep: 0.45)
            // (the sides' texture runs down them: the backlight glows at their foot)
            for i in p.sides.p.indices { p.sides.t[i] = SIMD2<Float>(0.5, Float((top - Double(p.sides.p[i].y)) / (top - bottom))) }
            if case .touchID = k.legend {
                for i in p.top.p.indices { p.top.t[i] = SIMD2<Float>(Float((Double(p.top.p[i].x) - k.r.minX) / k.r.width), Float((Double(p.top.p[i].z) - k.r.minY) / k.r.height)) }
                touchSides = p.sides; touchTop = p.top; continue
            }
            sides.append(p.sides); tops.append(p.top)
        }
        let k = Keyboard(well: well, sides: sides, tops: tops, touchSides: touchSides, touchTop: touchTop)
        keyboardCache = k
        return k
    }

    enum Legend { case none, touchID, center(String), two(String, String), word(String, String?, Bool), icon(Int) }
    struct Key { var r: CGRect; var legend: Legend }

    static func keyLayout() -> [Key] {
        let p = Dim.pitch, g = Dim.keyGap
        let gridX = -14.5 * p / 2
        let gridZ = Dim.back + Dim.wellFromBack + Dim.wellMargin - g / 2
        var keys: [Key] = []
        func row(_ r: Int, _ items: [(Double, Legend)]) {
            var u = 0.0
            for (w, l) in items {
                keys.append(Key(r: CGRect(x: gridX + u * p + g / 2, y: gridZ + Double(r) * p + g / 2, width: w * p - g, height: p - g), legend: l))
                u += w
            }
        }
        var f: [(Double, Legend)] = [(1.5, .word("esc", nil, true))]
        for i in 1...12 { f.append((1, .icon(i))) }
        f.append((1, .touchID))
        row(0, f)
        let nums: [(String, String)] = [("~", "`"), ("!", "1"), ("@", "2"), ("#", "3"), ("$", "4"), ("%", "5"), ("^", "6"), ("&", "7"), ("*", "8"), ("(", "9"), (")", "0"), ("_", "–"), ("+", "=")]
        row(1, nums.map { (1, .two($0.0, $0.1)) } + [(1.5, .word("delete", nil, false))])
        row(2, [(1.5, .word("tab", nil, true))] + "QWERTYUIOP".map { (1, .center(String($0))) } + [(1, .two("{", "[")), (1, .two("}", "]")), (1, .two("|", "\\"))])
        row(3, [(1.75, .word("caps lock", nil, true))] + "ASDFGHJKL".map { (1, .center(String($0))) } + [(1, .two(":", ";")), (1, .two("\"", "'")), (1.75, .word("return", nil, false))])
        row(4, [(2.25, .word("shift", "⇧", true))] + "ZXCVBNM".map { (1, .center(String($0))) } + [(1, .two("<", ",")), (1, .two(">", ".")), (1, .two("?", "/")), (2.25, .word("shift", "⇧", false))])
        row(5, [(1, .word("fn", "globe", true)), (1, .word("control", "⌃", true)), (1, .word("option", "⌥", true)), (1.25, .word("command", "⌘", true)),
                (5, .none), (1.25, .word("command", "⌘", false)), (1, .word("option", "⌥", false))])
        // the inverted T
        let z5 = gridZ + 5 * p, half = p / 2
        let ax = gridX + 11.5 * p
        keys.append(Key(r: CGRect(x: ax + g / 2, y: z5 + half + 0.45, width: p - g, height: half - 0.45 - g / 2), legend: .center("◀")))
        keys.append(Key(r: CGRect(x: ax + p + g / 2, y: z5 + g / 2, width: p - g, height: half - 0.45 - g / 2), legend: .center("▲")))
        keys.append(Key(r: CGRect(x: ax + p + g / 2, y: z5 + half + 0.45, width: p - g, height: half - 0.45 - g / 2), legend: .center("▼")))
        keys.append(Key(r: CGRect(x: ax + 2 * p + g / 2, y: z5 + half + 0.45, width: p - g, height: half - 0.45 - g / 2), legend: .center("▶")))
        return keys
    }

    /// The key tops' picture: black, the legends a light grey (unlit), laid out as the keys are, 14 pixels a millimetre.
    static func legends(glow: Bool, s: Double = 14) -> CGImage {
        let keys = keyLayout()
        let kx0 = keys.map { $0.r.minX }.min()!, kx1 = keys.map { $0.r.maxX }.max()!
        let kz0 = keys.map { $0.r.minY }.min()!, kz1 = keys.map { $0.r.maxY }.max()!
        let W = Int((kx1 - kx0) * s), H = Int((kz1 - kz0) * s)
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let c = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        // (lit: the legends' light alone, warm white on black, for the emission; unlit: the key's black and its grey ink)
        c.setFillColor(glow ? CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1) : CGColor(srgbRed: 0.02, green: 0.02, blue: 0.022, alpha: 1))
        c.fill(CGRect(x: 0, y: 0, width: W, height: H))
        c.translateBy(x: 0, y: CGFloat(H)); c.scaleBy(x: 1, y: -1)        // y down, as z runs toward the front
        if glow { c.setShadow(offset: .zero, blur: 4 * s / 14, color: CGColor(srgbRed: 1, green: 0.9, blue: 0.75, alpha: 0.7)) }     // (a faint bloom round the lit legends)
        let ns = NSGraphicsContext(cgContext: c, flipped: true)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ns
        let ink = glow ? NSColor(srgbRed: 0.95, green: 0.91, blue: 0.84, alpha: 1) : NSColor(srgbRed: 0.6, green: 0.6, blue: 0.61, alpha: 1)
        func font(_ mm: Double, _ weight: NSFont.Weight = .regular) -> NSFont {
            let size = CGFloat(mm * s)
            return NSFont(name: "HelveticaNeue-Medium", size: size) ?? .systemFont(ofSize: size, weight: weight)     // (medium: holds up small)
        }
        func text(_ t: String, _ f: NSFont, at p: CGPoint, align: Int) {      // align: -1 left, 0 centre, 1 right (p: baseline point)
            let a = NSAttributedString(string: t, attributes: [.font: f, .foregroundColor: ink])
            let w = a.size().width
            let x = align < 0 ? p.x : align == 0 ? p.x - w / 2 : p.x - w
            a.draw(at: CGPoint(x: x, y: p.y - f.ascender))
        }
        for k in keys {
            let r = CGRect(x: (k.r.minX - kx0) * s, y: (k.r.minY - kz0) * s, width: k.r.width * s, height: k.r.height * s)
            let pad = 1.6 * s
            switch k.legend {
            case .none, .touchID: break
            case .center(let t):
                let f = font(t.count == 1 && t.unicodeScalars.first!.value < 128 ? 3.9 : 2.6)
                text(t, f, at: CGPoint(x: r.midX, y: r.midY + f.capHeight / 2), align: 0)
            case .two(let a, let b):
                let f = font(3.1)
                text(a, f, at: CGPoint(x: r.midX, y: r.midY - 0.55 * s), align: 0)
                text(b, f, at: CGPoint(x: r.midX, y: r.midY + 0.55 * s + f.capHeight), align: 0)
            case .word(let w, let sym, let left):
                let f = font(2.05)
                if sym == "globe" {        // (fn: the word at the top right, the globe at the bottom left)
                    text(w, f, at: CGPoint(x: r.maxX - pad, y: r.minY + pad + f.capHeight), align: 1)
                    globe(c, CGPoint(x: r.minX + pad + 1.3 * s, y: r.maxY - pad - 1.3 * s), 1.3 * s, ink)
                    break
                }
                // (the right-hand modifiers' words sit toward the space bar, under their symbol)
                let modifier = ["control", "option", "command"].contains(w)
                let wordLeft = left || modifier
                text(w, f, at: CGPoint(x: wordLeft ? r.minX + pad : r.maxX - pad, y: r.maxY - pad), align: wordLeft ? -1 : 1)
                if let sym {
                    let fs = font(3.0), outer = w == "shift"          // (shift: its arrow on the outer side, above the word)
                    let symLeft = outer ? left : !left
                    text(sym, fs, at: CGPoint(x: symLeft ? r.minX + pad : r.maxX - pad, y: r.minY + pad + fs.capHeight), align: symLeft ? -1 : 1)
                }
                if w == "caps lock" && !glow { c.setFillColor(CGColor(srgbRed: 0.2, green: 0.2, blue: 0.21, alpha: 1)); c.fillEllipse(in: CGRect(x: r.minX + pad, y: r.minY + pad, width: 1.1 * s, height: 1.1 * s)) }
            case .icon(let i): icon(c, i, CGPoint(x: r.midX, y: r.midY - 0.9 * s), s, ink)
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        return c.makeImage()!
    }

    /// The backlight's spill: light escaping round each key into the gaps, a soft warm halo on the well's floor (the keys
    /// themselves cover the middle). Laid over the well, 10 pixels a millimetre.
    static func backlightSpill(s: Double = 12) -> CGImage {
        let well = keyboard().well
        let W = Int(well.width * s), H = Int(well.height * s)
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let c = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: W, height: H))
        c.translateBy(x: 0, y: CGFloat(H)); c.scaleBy(x: 1, y: -1)
        // the light that escapes round each key: brightest at its edge, gone a millimetre out; where two keys' light
        // meets it doesn't add up (lighten), so the middle of a gap stays dark
        c.setBlendMode(.lighten)
        for k in keyLayout() {
            if case .touchID = k.legend { continue }
            for i in stride(from: 14, through: 0, by: -1) {
                let g = 2.0 * Double(i) / 14, v = 0.7 * pow(1 - Double(i) / 14, 2.4)
                // (the light leaks most at a key's front edge, the side you look at)
                let r = CGRect(x: (k.r.minX - well.minX - g) * s, y: (k.r.minY - well.minY - g * 0.55 + 0.25) * s, width: (k.r.width + 2 * g) * s, height: (k.r.height + g * 1.55) * s)
                c.setFillColor(CGColor(srgbRed: v, green: v * 0.96, blue: v * 0.9, alpha: 1))
                c.addPath(CGPath(roundedRect: r, cornerWidth: (2.1 + g) * s, cornerHeight: (2.1 + g) * s, transform: nil)); c.fillPath()
            }
        }
        return c.makeImage()!
    }

    /// Touch ID's top: black, a thin satin ring just inside its edge.
    static func touchRing() -> CGImage {
        let W = 256, H = 256
        let c = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: W, height: H))
        c.setFillColor(CGColor(srgbRed: 0.012, green: 0.012, blue: 0.014, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: W, height: H))
        c.setStrokeColor(CGColor(srgbRed: 0.15, green: 0.15, blue: 0.16, alpha: 1)); c.setLineWidth(12)
        c.addPath(CGPath(roundedRect: CGRect(x: 14, y: 14, width: W - 28, height: H - 28), cornerWidth: 30, cornerHeight: 30, transform: nil)); c.strokePath()
        return c.makeImage()!
    }

    /// The keys' sides: dark, a warm glow at their foot where the backlight spills out (v 0 at the top, 1 at the foot).
    static func skirtGlow() -> CGImage {
        let H = 64
        let c = CGContext(data: nil, width: 2, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        for row in 0..<H {
            let v = Double(row) / Double(H - 1), g = pow(max(0, (v - 0.45) / 0.55), 2)
            c.setFillColor(CGColor(srgbRed: g, green: g * 0.96, blue: g * 0.9, alpha: 1))
            c.fill(CGRect(x: 0, y: H - 1 - row, width: 2, height: 1))
        }
        return c.makeImage()!
    }

    /// A faint pool of the site's blue on the table, under the MacBook, fading out (1400 x 1040 mm).
    static func floorPool() -> CGImage {
        let W = 700, H = 520
        let c = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: [CGColor(srgbRed: 0.42, green: 0.5, blue: 0.9, alpha: 0.16), CGColor(srgbRed: 0.42, green: 0.5, blue: 0.9, alpha: 0)] as CFArray, locations: [0, 1])!
        c.saveGState()
        c.translateBy(x: CGFloat(W) / 2, y: CGFloat(H) / 2); c.scaleBy(x: 1, y: CGFloat(H) / CGFloat(W))
        c.drawRadialGradient(g, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: CGFloat(W) / 2, options: [])
        c.restoreGState()
        return c.makeImage()!
    }

    private static func globe(_ c: CGContext, _ p: CGPoint, _ r: Double, _ ink: NSColor) {
        c.setStrokeColor(ink.cgColor); c.setLineWidth(0.13 * r * 1.6)
        c.strokeEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
        c.strokeEllipse(in: CGRect(x: p.x - r * 0.45, y: p.y - r, width: r * 0.9, height: 2 * r))
        c.move(to: CGPoint(x: p.x - r, y: p.y)); c.addLine(to: CGPoint(x: p.x + r, y: p.y)); c.strokePath()
    }

    /// The function row's pictures, drawn small: brightness down and up, Mission Control, Spotlight, Dictation, Do Not
    /// Disturb, back, play, forward, mute, volume down and up.
    private static func icon(_ c: CGContext, _ i: Int, _ p: CGPoint, _ s: Double, _ ink: NSColor) {
        c.saveGState()
        c.setStrokeColor(ink.cgColor); c.setFillColor(ink.cgColor)
        c.setLineWidth(0.28 * s); c.setLineCap(.round); c.setLineJoin(.round)
        let u = s   // a millimetre
        switch i {
        case 1, 2:
            let r = (i == 1 ? 0.75 : 0.9) * u, ray = (i == 1 ? 0.45 : 0.75) * u
            c.fillEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
            for k in 0..<8 { let a = Double(k) * .pi / 4; c.move(to: CGPoint(x: p.x + cos(a) * (r + 0.45 * u), y: p.y + sin(a) * (r + 0.45 * u))); c.addLine(to: CGPoint(x: p.x + cos(a) * (r + 0.45 * u + ray), y: p.y + sin(a) * (r + 0.45 * u + ray))) }
            c.strokePath()
        case 3:
            c.setLineWidth(0.22 * u)
            for (dx, dy, w, h) in [(-1.9, -1.3, 1.6, 1.1), (0.3, -1.3, 1.6, 1.1), (-1.9, 0.2, 3.8, 1.1)] { c.stroke(CGRect(x: p.x + dx * u, y: p.y + dy * u, width: w * u, height: h * u)) }
        case 4:
            c.strokeEllipse(in: CGRect(x: p.x - 1.2 * u, y: p.y - 1.3 * u, width: 1.9 * u, height: 1.9 * u))
            c.move(to: CGPoint(x: p.x + 0.45 * u, y: p.y + 0.4 * u)); c.addLine(to: CGPoint(x: p.x + 1.3 * u, y: p.y + 1.3 * u)); c.strokePath()
        case 5:
            c.addPath(CGPath(roundedRect: CGRect(x: p.x - 0.55 * u, y: p.y - 1.5 * u, width: 1.1 * u, height: 2.0 * u), cornerWidth: 0.55 * u, cornerHeight: 0.55 * u, transform: nil)); c.fillPath()
            c.addArc(center: CGPoint(x: p.x, y: p.y - 0.2 * u), radius: 1.05 * u, startAngle: 0, endAngle: .pi, clockwise: false); c.strokePath()
            c.move(to: CGPoint(x: p.x, y: p.y + 0.85 * u)); c.addLine(to: CGPoint(x: p.x, y: p.y + 1.4 * u)); c.strokePath()
        case 6:
            let m = CGMutablePath()
            m.addArc(center: p, radius: 1.3 * u, startAngle: 0, endAngle: 2 * .pi, clockwise: false)
            m.addArc(center: CGPoint(x: p.x + 0.62 * u, y: p.y - 0.42 * u), radius: 1.12 * u, startAngle: 0, endAngle: 2 * .pi, clockwise: false)
            c.addPath(m); c.fillPath(using: .evenOdd)
        case 7, 9:
            let d: Double = i == 7 ? -1 : 1
            for k in 0..<2 { let x0 = p.x + d * (Double(k) * 1.1 - 1.1) * u
                c.move(to: CGPoint(x: x0, y: p.y - 0.8 * u)); c.addLine(to: CGPoint(x: x0 + d * 1.1 * u, y: p.y)); c.addLine(to: CGPoint(x: x0, y: p.y + 0.8 * u)); c.closePath() }
            c.fillPath()
        case 8:
            c.move(to: CGPoint(x: p.x - 1.5 * u, y: p.y - 0.8 * u)); c.addLine(to: CGPoint(x: p.x - 0.3 * u, y: p.y)); c.addLine(to: CGPoint(x: p.x - 1.5 * u, y: p.y + 0.8 * u)); c.closePath(); c.fillPath()
            c.fill(CGRect(x: p.x + 0.2 * u, y: p.y - 0.8 * u, width: 0.4 * u, height: 1.6 * u)); c.fill(CGRect(x: p.x + 0.9 * u, y: p.y - 0.8 * u, width: 0.4 * u, height: 1.6 * u))
        default:
            // a speaker, and its waves
            let x0 = p.x - 1.4 * u
            c.move(to: CGPoint(x: x0, y: p.y - 0.45 * u)); c.addLine(to: CGPoint(x: x0 + 0.55 * u, y: p.y - 0.45 * u)); c.addLine(to: CGPoint(x: x0 + 1.25 * u, y: p.y - 1.05 * u))
            c.addLine(to: CGPoint(x: x0 + 1.25 * u, y: p.y + 1.05 * u)); c.addLine(to: CGPoint(x: x0 + 0.55 * u, y: p.y + 0.45 * u)); c.addLine(to: CGPoint(x: x0, y: p.y + 0.45 * u)); c.closePath(); c.fillPath()
            let waves = i == 10 ? 0 : i == 11 ? 1 : 3
            c.setLineWidth(0.22 * u)
            for k in 0..<waves { c.addArc(center: CGPoint(x: x0 + 1.3 * u, y: p.y), radius: (0.6 + Double(k) * 0.55) * u, startAngle: -.pi / 3.2, endAngle: .pi / 3.2, clockwise: false); c.strokePath() }
        }
        c.restoreGState()
    }

    // MARK: the lid's parts

    /// The lid's shell: the rim round the glass (flat 1 mm, then a 0.9 mm edge), its sides, a 1.8 mm edge to its back.
    static func lidShell(_ o: Outline, withBack: Bool = true) -> Mesh {
        let t = Dim.lidT, rf = Dim.lidFrontR, rb = Dim.lidBackR
        var prof: [ProfilePt] = [ProfilePt(off: -Dim.rim, h: 0, nOff: 0, nH: 1), ProfilePt(off: -1.4, h: 0, nOff: 0, nH: 1)]
        for k in 0...7 { let phi = .pi / 2 - Double(k) / 7 * .pi / 2; prof.append(ProfilePt(off: -rf + rf * cos(phi), h: -rf + rf * sin(phi), nOff: cos(phi), nH: sin(phi))) }
        prof.append(ProfilePt(off: 0, h: -(t - rb), nOff: 1, nH: 0))
        for k in 0...10 { let phi = -Double(k) / 10 * .pi / 2; prof.append(ProfilePt(off: -rb + rb * cos(phi), h: -(t - rb) + rb * sin(phi), nOff: cos(phi), nH: sin(phi))) }
        for d in [2.6, 4.0, 6.0] { prof.append(ProfilePt(off: -d, h: -t, nOff: 0, nH: -1)) }
        var m = band(o, Array(repeating: prof, count: o.p.count), numeric: []) { p, n, q in
            (SIMD3(p.x + n.x * q.off, p.y + n.y * q.off, q.h), SIMD3(n.x * q.nOff, n.y * q.nOff, q.nH))
        }
        if withBack { m = m.merged(with: lidBack(o)) }
        return m
    }

    /// The lid's flat back, inside its rounded edge.
    static func lidBack(_ o: Outline) -> Mesh { fan(o.inset(6.0).p.map { SIMD3($0.x, $0.y, -Dim.lidT) }, n: SIMD3(0, 0, -1)) }

    /// The black glass: pure black round the screen; below it, from 3.4 mm under the screen to the hinge, the darker
    /// grey of the hinge's cover seen through it, as Apple's picture shows.
    static func glassShade() -> CGImage {
        let H = 1024
        let c = CGContext(data: nil, width: 4, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let chinTop = Dim.bezelTop + Dim.screenH + Dim.glassBelow          // from the lid's top
        for row in 0..<H {
            let fromTop = (Double(row) + 0.5) / Double(H) * Dim.lidLen
            var v = 0.006
            if fromTop > chinTop { let t = min(1, (fromTop - chinTop) / (Dim.lidLen - chinTop)); v = 0.075 - 0.05 * t }
            c.setFillColor(CGColor(srgbRed: v, green: v, blue: v * 1.04, alpha: 1))
            c.fill(CGRect(x: 0, y: H - row - 1, width: 4, height: 1))
        }
        return c.makeImage()!
    }

    /// The screen's shape, white on black: its top corners rounded, the notch with its lower corners rounded and its top
    /// corners flared into the glass. 4096 pixels across (13.6 a millimetre).
    static func screenMask(width W: Int = 4096) -> CGImage {
        let H = Int((Double(W) * Dim.screenH / Dim.screenW).rounded())
        let k = Double(W) / Dim.screenW
        let c = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        c.setFillColor(gray: 0, alpha: 1); c.fill(CGRect(x: 0, y: 0, width: W, height: H))
        c.translateBy(x: 0, y: CGFloat(H)); c.scaleBy(x: k, y: -k)          // millimetres, y down from the screen's top left
        let w = Dim.screenW, h = Dim.screenH
        let path = CGMutablePath()
        func corner(_ cx: Double, _ cy: Double, _ a: Double, _ e: Double, _ from: Double, _ to: Double) {
            for i in 0...48 { let th = from + (to - from) * Double(i) / 48; let co = cos(th), si = sin(th)
                path.addLine(to: CGPoint(x: cx + a * (co < 0 ? -1 : 1) * pow(abs(co), 2 / e), y: cy + a * (si < 0 ? -1 : 1) * pow(abs(si), 2 / e))) }
        }
        let a = Dim.screenCornerA, e = Dim.screenCornerN, nw = Dim.notchW / 2, nh = Dim.notchH, na = Dim.notchCornerA, fl = Dim.notchFillet
        path.move(to: CGPoint(x: 0, y: h))
        path.addLine(to: CGPoint(x: 0, y: a))
        corner(a, a, a, e, .pi, 1.5 * .pi)                                   // top left (y down: angles run the other way)
        path.addLine(to: CGPoint(x: w / 2 - nw - fl, y: 0))
        path.addArc(center: CGPoint(x: w / 2 - nw - fl, y: fl), radius: fl, startAngle: -.pi / 2, endAngle: 0, clockwise: false)
        path.addLine(to: CGPoint(x: w / 2 - nw, y: nh - na))
        corner(w / 2 - nw + na, nh - na, na, e, .pi, .pi / 2)
        path.addLine(to: CGPoint(x: w / 2 + nw - na, y: nh))
        corner(w / 2 + nw - na, nh - na, na, e, .pi / 2, 0)
        path.addLine(to: CGPoint(x: w / 2 + nw, y: fl))
        path.addArc(center: CGPoint(x: w / 2 + nw + fl, y: fl), radius: fl, startAngle: .pi, endAngle: 1.5 * .pi, clockwise: false)
        path.addLine(to: CGPoint(x: w - a, y: 0))
        corner(w - a, a, a, e, 1.5 * .pi, 2 * .pi)
        path.addLine(to: CGPoint(x: w, y: h))
        path.closeSubpath()
        c.addPath(path)
        c.setFillColor(gray: 1, alpha: 1)
        c.fillPath()
        return c.makeImage()!
    }

    /// The grille: rows of 0.55 mm holes, 0.95 mm apart, offset row to row; the aluminium's own colour round them.
    static func grilleTextures(s: Double = 24) -> (CGImage, CGImage) {
        let W = Int(Dim.grilleW * s), H = Int(keyboard().well.height * s)
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        func make(_ bg: Double, _ hole: Double) -> CGImage {
            let c = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            c.setFillColor(CGColor(srgbRed: bg, green: bg * 1.047, blue: bg * 1.226, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: W, height: H))
            let pitch = 0.9, r = 0.3
            var row = 0
            var y = 1.2
            while y < Double(H) / s - 1.2 {
                var x = 0.9 + (row % 2 == 0 ? 0 : pitch / 2)
                while x < Dim.grilleW - 0.85 {
                    // (soft-edged holes: less fine detail to beat against the pixels)
                    let g = CGGradient(colorsSpace: cs, colors: [CGColor(srgbRed: hole, green: hole, blue: hole, alpha: 0.85), CGColor(srgbRed: hole, green: hole, blue: hole, alpha: 0)] as CFArray, locations: [0.25, 1])!
                    c.drawRadialGradient(g, startCenter: CGPoint(x: x * s, y: y * s), startRadius: 0, endCenter: CGPoint(x: x * s, y: y * s), endRadius: r * s * 1.25, options: [])
                    x += pitch
                }
                y += pitch * 0.866; row += 1
            }
            return c.makeImage()!
        }
        // (metalness as a grey image: the aluminium's 0.62 round the holes, 0 in them)
        return (make(0.106, 0.0), make(0.75, 1.0))
    }

    /// The line of shade at the deck's back edge under the lid: dark at the edge, gone 5 mm forward, fading at the ends.
    static func hingeShade() -> CGImage {
        let W = 512, H = 32
        let c = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        for row in 0..<H {      // (row 0 of the picture: the back edge)
            let t = Double(row) / Double(H - 1)
            for col in 0..<W {
                let e = min(1, min(Double(col), Double(W - 1 - col)) / 30)
                c.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.6 * pow(1 - t, 2.2) * e))
                c.fill(CGRect(x: col, y: H - 1 - row, width: 1, height: 1))
            }
        }
        return c.makeImage()!
    }

    /// The shade under a closing lid: darkest at the hinge, lighter toward the front, the deck's rounded corners.
    static func underLidShade() -> CGImage {
        let W = 616, H = 434      // 2 px a millimetre
        let c = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.addPath(CGPath(roundedRect: CGRect(x: 4, y: 4, width: W - 8, height: H - 8), cornerWidth: 18, cornerHeight: 18, transform: nil)); c.clip()
        let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: [CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1), CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.45)] as CFArray, locations: [0, 1])!
        c.drawLinearGradient(g, start: CGPoint(x: 0, y: H), end: CGPoint(x: 0, y: 0), options: [])     // (image top: the back)
        return c.makeImage()!
    }

    /// A soft shadow where the base meets the table: the footprint, blurred.
    static func contactShadow() -> CGImage {
        let k = 2.0, W = Int(380 * k), H = Int(280 * k)      // 380 x 280 mm
        let c = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        func layer(_ grow: Double, _ alpha: Double) {
            let w = Dim.width + 2 * grow, d = Dim.depth + 2 * grow
            let r = CGRect(x: (Double(W) - w * k) / 2, y: (Double(H) - d * k) / 2, width: w * k, height: d * k)
            let rad = max(1, (Dim.cornerA * 0.8 + grow) * k)
            c.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0.01, alpha: alpha))
            c.addPath(CGPath(roundedRect: r, cornerWidth: rad, cornerHeight: rad, transform: nil)); c.fillPath()
        }
        // a wide soft falloff, fading to nothing 42 mm out: rings half a millimetre apart, each as dark as the falloff
        // needs there over the rings outside it (30 even rings of 3.8% left a step at the outermost one, a line on the
        // window's light card); then a tight dark core right at the edge (the 1.5 mm gap under the base)
        var have = 0.0
        for d in stride(from: 42.0, through: 2, by: -0.5) {
            let want = 0.69 * pow(1 - (d - 2) / 40, 2.2)
            if want > have { layer(d, (want - have) / (1 - have)); have = want }
        }
        for i in 0..<14 { let t = Double(i) / 13; layer(-4 + 5.5 * (1 - t), 0.11) }
        return c.makeImage()!
    }

    /// The window's two pictures of the room, made once a process: its scene is made again each time the window is seen
    /// after a while hidden, and SceneKit keeps the pictures it was given (a new pair each time grew the process by
    /// about 2.5 MB a time); it also saves the 80 ms they take.
    static let windowRoom = (light: environment(width: 1024), glass: glassEnvironment(width: 512))
    /// The window's screen mask, made once a process too (drawn from a grey picture each time, the process grew by the
    /// 2.7 MB of its colour-converted copy every time).
    private static var windowMask: Any?

    /// What the lid's glass reflects: near black, a faint brighter sky above, and a soft diagonal sweep of light that
    /// crosses the screen at the angles the lid is usually open at.
    static func glassEnvironment(width W: Int = 1024) -> CGImage {
        let H = W / 2
        var px = [UInt8](repeating: 255, count: W * H * 4)
        for row in 0..<H {
            let lat = .pi / 2 - .pi * (Double(row) + 0.5) / Double(H)
            for col in 0..<W {
                let phi = 2 * .pi * (Double(col) + 0.5) / Double(W)
                let d = SIMD3(cos(phi) * cos(lat), sin(lat), sin(phi) * cos(lat))
                var v = 0.03 + (d.y > 0 ? 0.09 * pow(d.y, 0.6) : 0.0)
                // the sweep: a soft band, tilted, toward the front right
                let c = simd_normalize(SIMD3(0.58, 0.32, 0.75)), right = simd_normalize(simd_cross(SIMD3(0, 1, 0), c)), up = simd_cross(c, right)
                let dc = simd_dot(d, c)
                if dc > 0 {
                    let x0 = atan2(simd_dot(d, right), dc), y0 = atan2(simd_dot(d, up), dc), t = 0.6
                    let x = x0 * cos(t) - y0 * sin(t), y = x0 * sin(t) + y0 * cos(t)
                    v += 0.55 * exp(-pow(x / 0.09, 2)) * exp(-pow(y / 0.7, 4))
                }
                let b = UInt8(max(0, min(1, pow(v, 1 / 2.2))) * 255)
                let i = (row * W + col) * 4
                px[i] = b; px[i + 1] = b; px[i + 2] = UInt8(min(255, Double(b) * 1.03))
            }
        }
        let ctx = CGContext(data: &px, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        return ctx.makeImage()!
    }

    /// The studio: a dim blue-black room, a broad soft box overhead, a long soft strip behind on the right (the deck's
    /// sheen and the edges' highlights), a soft panel in front on the right (the glass's reflection), and a dark floor.
    static func environment(width W: Int = 2048) -> CGImage {
        let H = W / 2
        var px = [UInt8](repeating: 255, count: W * H * 4)
        func box(_ d: SIMD3<Double>, center: SIMD3<Double>, halfW: Double, halfH: Double, soft: Double, tilt: Double = 0) -> Double {
            // a rectangle on the sphere around `center`, in angles; soft edges
            let c = simd_normalize(center)
            let right = simd_normalize(simd_cross(SIMD3(0, 1, 0), c).x == 0 && simd_cross(SIMD3(0, 1, 0), c).z == 0 ? SIMD3(1, 0, 0) : simd_cross(SIMD3(0, 1, 0), c))
            let up = simd_cross(c, right)
            let dc = simd_dot(d, c)
            if dc <= 0 { return 0 }
            let x0 = atan2(simd_dot(d, right), dc), y0 = atan2(simd_dot(d, up), dc)
            let x = x0 * cos(tilt) - y0 * sin(tilt), y = x0 * sin(tilt) + y0 * cos(tilt)
            func edge(_ v: Double, _ h: Double) -> Double { let t = (h - abs(v)) / soft; return t >= 1 ? 1 : t <= -1 ? 0 : 0.5 + 0.5 * sin(t * .pi / 2) }
            return edge(x, halfW) * edge(y, halfH)
        }
        // (dithered by half a level: the soft boxes' long gradients banded into rings where the lid's back mirrors them,
        // seen from behind, to critics)
        func toSRGB(_ v: Double, _ n: Double = 0) -> UInt8 { let c = max(0, min(1, v)); let s = c <= 0.0031308 ? 12.92 * c : 1.055 * pow(c, 1 / 2.4) - 0.055; return UInt8(max(0, min(255, (s * 255 + n).rounded()))) }
        for row in 0..<H {
            let lat = .pi / 2 - .pi * (Double(row) + 0.5) / Double(H)
            for col in 0..<W {
                let phi = 2 * .pi * (Double(col) + 0.5) / Double(W)
                let d = SIMD3(cos(phi) * cos(lat), sin(lat), sin(phi) * cos(lat))
                // the room: a dark neutral grey with a hint of the site's blue, lighter toward the horizon; the floor a
                // touch lighter near the horizon (a table catching the light), so the sides show soft reflections
                var c: SIMD3<Double>
                if d.y >= 0 { let t = pow(1 - d.y, 3); c = SIMD3(0.010, 0.011, 0.015) + SIMD3(0.022, 0.024, 0.032) * t }
                else { let t = pow(1 + d.y, 4); c = SIMD3(0.008, 0.008, 0.010) + SIMD3(0.05, 0.052, 0.06) * t
                       c += SIMD3(0.3, 0.3, 0.32) * exp(-pow((d.y + 0.3) / 0.18, 2)) }   // (a pale table edge: the sides' soft gradient)
                // a pale card on the table in front, lighting the front and the sides from below
                c += SIMD3(0.2, 0.2, 0.21) * box(d, center: SIMD3(-0.2, -0.35, 0.9), halfW: 1.1, halfH: 0.32, soft: 0.4)
                // overhead soft box: the top edges' highlight
                c += SIMD3(0.85, 0.85, 0.88) * box(d, center: SIMD3(-0.15, 1, 0.25), halfW: 0.75, halfH: 0.6, soft: 0.45)
                // a soft box high on the right: the scoop's curved face and the front edge's rounding catch it
                c += SIMD3(0.75, 0.75, 0.78) * box(d, center: SIMD3(0.5, 0.85, 0.05), halfW: 0.42, halfH: 0.3, soft: 0.25)
                // a broad soft light behind the camera, low: what faces you (the scoop, the lip) catches a little light
                c += SIMD3(0.3, 0.3, 0.32) * box(d, center: SIMD3(-0.52, 0.38, 0.77), halfW: 0.4, halfH: 0.25, soft: 0.3)
                // long strip behind on the right, low: the deck's sheen and the edges
                c += SIMD3(0.16, 0.16, 0.17) * box(d, center: SIMD3(0.55, 0.45, -0.72), halfW: 0.62, halfH: 0.16, soft: 0.25)
                // a rim from behind on the left
                c += SIMD3(0.3, 0.3, 0.32) * box(d, center: SIMD3(-0.8, 0.3, -0.55), halfW: 0.2, halfH: 0.3, soft: 0.2)
                // the tall soft panel in front on the right that the glass shows, as a soft band across the screen
                c += SIMD3(1.0, 1.0, 1.0) * box(d, center: SIMD3(0.58, 0.32, 0.75), halfW: 0.06, halfH: 0.6, soft: 0.1, tilt: 0.6)
                let i = (row * W + col) * 4
                let n = Double((UInt32(truncatingIfNeeded: col &* 73856093 ^ row &* 19349663) >> 5) % 1000) / 1000 - 0.5
                px[i] = toSRGB(c.x, n); px[i + 1] = toSRGB(c.y, n); px[i + 2] = toSRGB(c.z, n)
            }
        }
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(data: &px, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4, space: cs, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        return ctx.makeImage()!
    }

    // MARK: primitives

    static func quad(_ c: [SIMD3<Double>], n: SIMD3<Double>, uv: Bool = true) -> Mesh {
        var m = Mesh()
        let uvs: [SIMD2<Double>] = [SIMD2(0, 1), SIMD2(1, 1), SIMD2(1, 0), SIMD2(0, 0)]
        let i = c.indices.map { m.add(c[$0], n, uv ? uvs[$0] : .zero) }
        m.tri(i[0], i[1], i[2]); m.tri(i[0], i[2], i[3])
        return m
    }

    /// A cylinder along x (its ends closed), axis at (y, z).
    static func barrel(x0: Double, x1: Double, y: Double, z: Double, r: Double) -> Mesh {
        var m = Mesh()
        let n = 48
        var a: [UInt32] = [], b: [UInt32] = []
        for k in 0..<n { let t = Double(k) / Double(n) * 2 * .pi, d = SIMD3(0, cos(t), sin(t))
            a.append(m.add(SIMD3(x0, y, z) + d * r, d)); b.append(m.add(SIMD3(x1, y, z) + d * r, d)) }
        for k in 0..<n { let k2 = (k + 1) % n; m.tri(a[k], b[k], b[k2]); m.tri(a[k], b[k2], a[k2]) }
        for (x, s) in [(x0, -1.0), (x1, 1.0)] {
            m = m.merged(with: fan((0..<n).map { k in let t = Double(k) / Double(n) * 2 * .pi; return SIMD3(x, y + cos(t) * r, z + sin(t) * r) }, n: SIMD3(s, 0, 0)))
        }
        return m
    }

    static func disc(c: SIMD3<Double>, r: Double) -> Mesh {
        var m = Mesh()
        let n = SIMD3(0.0, 0, 1)
        let ci = m.add(c, n)
        var ring: [UInt32] = []
        for k in 0..<40 { let a = Double(k) / 40 * 2 * .pi; ring.append(m.add(c + SIMD3(cos(a) * r, sin(a) * r, 0), n)) }
        for k in 0..<40 { m.tri(ci, ring[k], ring[(k + 1) % 40]) }
        return m
    }

    /// A convex polygon, filled from its middle.
    static func fan(_ ring: [SIMD3<Double>], n: SIMD3<Double>) -> Mesh {
        var m = Mesh()
        let c = ring.reduce(SIMD3<Double>.zero, +) / Double(ring.count)
        let ci = m.add(c, n)
        let r = ring.map { m.add($0, n) }
        for k in r.indices { m.tri(ci, r[k], r[(k + 1) % r.count]) }
        return m
    }

    /// The glass (on the lid, z up out of its face): its texture runs top (v 0) to bottom (v 1) over the lid's length.
    static func fan(_ o: Outline, z: Double, uv: Bool) -> Mesh {
        var m = fan(o.p.map { SIMD3($0.x, $0.y, z) }, n: SIMD3(0, 0, 1))
        if uv { for k in m.p.indices { m.t[k] = SIMD2<Float>(Float((Double(m.p[k].x) + Dim.width / 2) / Dim.width), Float((Dim.lidLen - Double(m.p[k].y)) / Dim.lidLen)) } }
        return m
    }

    /// A band round an outline: one profile per outline point (all the same length), placed by `place`.
    static func band(_ o: Outline, _ cols: [[ProfilePt]], numeric: Set<Int>, override: [Int: [SIMD3<Double>?]] = [:],
                     place: (SIMD2<Double>, SIMD2<Double>, ProfilePt) -> (SIMD3<Double>, SIMD3<Double>)) -> Mesh {
        let nu = o.p.count, nv = cols[0].count
        var P = [SIMD3<Double>](repeating: .zero, count: nu * nv), N = P
        for i in 0..<nu { for j in 0..<nv {
            let (p, n) = place(o.p[i], o.n[i], cols[i][j])
            P[i * nv + j] = override[i]?[j] ?? p; N[i * nv + j] = simd_normalize(n)
        } }
        // where the profile was reshaped (the scoop), normals from the surface itself
        for i in numeric {
            let a = (i + nu - 1) % nu, b = (i + 1) % nu
            for j in 0..<nv {
                let du = P[b * nv + j] - P[a * nv + j]
                let dv = P[i * nv + min(nv - 1, j + 1)] - P[i * nv + max(0, j - 1)]
                var n = simd_cross(du, dv)
                if simd_length(n) < 1e-12 { continue }
                n = simd_normalize(n)
                if simd_dot(n, N[i * nv + j]) < 0 { n = -n }
                N[i * nv + j] = n
            }
        }
        var m = Mesh()
        m.reserve(nu * nv)
        for k in 0..<(nu * nv) { _ = m.add(P[k], N[k]) }
        for i in 0..<nu { let i2 = (i + 1) % nu
            for j in 0..<(nv - 1) {
                let a = UInt32(i * nv + j), b = UInt32(i2 * nv + j), c = UInt32(i2 * nv + j + 1), d = UInt32(i * nv + j + 1)
                m.tri(a, b, c); m.tri(a, c, d)
            }
        }
        return m
    }
}

struct ProfilePt { var off: Double; var h: Double; var nOff: Double; var nH: Double }

/// A closed outline in a plane, with outward normals: rounded rectangles with continuous-curvature (superellipse) corners.
struct Outline {
    var p: [SIMD2<Double>] = []
    var n: [SIMD2<Double>] = []

    func inset(_ d: Double) -> Outline { Outline(p: zip(p, n).map { $0 - $1 * d }, n: n) }
    func shifted(_ v: SIMD2<Double>) -> Outline { Outline(p: p.map { $0 + v }, n: n) }

    /// `r`: x, y as the plane's x and its second axis.
    static func rect(_ r: CGRect, a: Double, e: Double, corner: Double = 0.35) -> Outline {
        rounded(r.width, r.height, a: a, e: e, corner: corner, straight: 1e9).shifted(SIMD2(r.midX, r.midY))
    }

    static func circle(r: Double, step: Double) -> Outline {
        let n = max(24, Int(2 * .pi * r / step))
        var o = Outline()
        for k in 0..<n { let a = Double(k) / Double(n) * 2 * .pi; let d = SIMD2(cos(a), sin(a)); o.p.append(d * r); o.n.append(d) }
        return o
    }

    /// Centred on the origin, `w` by `h`; corners superellipses of extent `a` and exponent `e`, sampled every `corner`
    /// along their length; straight edges every `straight` (every `denseStep` where `dense` says).
    static func rounded(_ w: Double, _ h: Double, a: Double, e: Double, corner: Double, straight: Double,
                        dense: ((SIMD2<Double>) -> Bool)? = nil, denseStep: Double = 0.3) -> Outline {
        var o = Outline()
        let hx = w / 2 - a, hy = h / 2 - a
        func edge(_ from: SIMD2<Double>, _ to: SIMD2<Double>, _ n: SIMD2<Double>) {
            let len = simd_length(to - from)
            var t = 0.0
            while t < len - 1e-9 {
                let p = from + (to - from) * (t / len)
                o.p.append(p); o.n.append(n)
                let next = min(straight, max(denseStep, len))
                var step = dense?(p) == true ? denseStep : next
                if dense != nil, step > denseStep {      // (don't step over a dense stretch)
                    var s = denseStep
                    while s < step { if dense!(from + (to - from) * (min(len, t + s) / len)) { step = s; break }; s += denseStep }
                }
                t += step
            }
        }
        func cornerArc(_ cx: Double, _ cy: Double, _ th0: Double) {
            var pts: [SIMD2<Double>] = [], nrm: [SIMD2<Double>] = [], lens: [Double] = [0]
            let K = 400
            for k in 0...K {
                let th = th0 + Double(k) / Double(K) * .pi / 2
                let co = cos(th), si = sin(th)
                let x = a * (co < 0 ? -1 : 1) * pow(abs(co), 2 / e), y = a * (si < 0 ? -1 : 1) * pow(abs(si), 2 / e)
                pts.append(SIMD2(cx + x, cy + y))
                let g = SIMD2((x < 0 ? -1 : 1) * pow(abs(x) / a, e - 1), (y < 0 ? -1 : 1) * pow(abs(y) / a, e - 1))
                nrm.append(simd_length(g) > 0 ? simd_normalize(g) : SIMD2(co, si))
                if k > 0 { lens.append(lens[k - 1] + simd_length(pts[k] - pts[k - 1])) }
            }
            let total = lens[K], count = max(2, Int((total / corner).rounded()))
            var j = 0
            for s in 0..<count {          // (excluding the arc's end: the next edge starts there)
                let target = total * Double(s) / Double(count)
                while j < K - 1 && lens[j + 1] < target { j += 1 }
                let f = (target - lens[j]) / max(1e-12, lens[j + 1] - lens[j])
                o.p.append(pts[j] + (pts[j + 1] - pts[j]) * f)
                o.n.append(simd_normalize(nrm[j] + (nrm[j + 1] - nrm[j]) * f))
            }
        }
        edge(SIMD2(0, -h / 2), SIMD2(hx, -h / 2), SIMD2(0, -1))
        cornerArc(hx, -hy, -.pi / 2)
        edge(SIMD2(w / 2, -hy), SIMD2(w / 2, hy), SIMD2(1, 0))
        cornerArc(hx, hy, 0)
        edge(SIMD2(hx, h / 2), SIMD2(-hx, h / 2), SIMD2(0, 1))
        cornerArc(-hx, hy, .pi / 2)
        edge(SIMD2(-w / 2, hy), SIMD2(-w / 2, -hy), SIMD2(-1, 0))
        cornerArc(-hx, -hy, .pi)
        edge(SIMD2(-hx, -h / 2), SIMD2(0, -h / 2), SIMD2(0, -1))
        return o
    }
}

/// Triangles for SceneKit, each turned to face the way its vertices' normals point.
struct Mesh {
    var p: [SIMD3<Float>] = [], n: [SIMD3<Float>] = [], t: [SIMD2<Float>] = []
    var i: [UInt32] = []

    mutating func reserve(_ k: Int) { p.reserveCapacity(k); n.reserveCapacity(k); t.reserveCapacity(k) }

    @discardableResult mutating func add(_ pos: SIMD3<Double>, _ nor: SIMD3<Double>, _ uv: SIMD2<Double> = .zero) -> UInt32 {
        p.append(SIMD3<Float>(pos)); n.append(SIMD3<Float>(nor)); t.append(SIMD2<Float>(uv))
        return UInt32(p.count - 1)
    }

    mutating func tri(_ a: UInt32, _ b: UInt32, _ c: UInt32) {
        let pa = SIMD3<Double>(p[Int(a)]), pb = SIMD3<Double>(p[Int(b)]), pc = SIMD3<Double>(p[Int(c)])
        let f = simd_cross(pb - pa, pc - pa)
        if simd_length_squared(f) < 1e-14 { return }
        let s = SIMD3<Double>(n[Int(a)] + n[Int(b)] + n[Int(c)])
        if simd_dot(f, s) < 0 { i += [a, c, b] } else { i += [a, b, c] }
    }

    func merged(with o: Mesh) -> Mesh {
        var m = self
        m.append(o)
        return m
    }

    /// Adds another mesh to this one, in place (merging 78 keys one copy at a time left about 60 MB of freed copies in
    /// the process's footprint).
    mutating func append(_ o: Mesh) {
        let base = UInt32(p.count)
        p += o.p; n += o.n; t += o.t
        i.reserveCapacity(i.count + o.i.count)
        for k in o.i { i.append(k + base) }
    }

    /// With `device`, its vertices and indices are Metal buffers of its own, which SceneKit draws from as they are: no
    /// copy of them kept in memory besides (SceneKit keeps the data it's given, and a copy of its own for the GPU).
    func geometry(_ mat: SCNMaterial, device: MTLDevice? = nil) -> SCNGeometry {
        if let dev = device, !i.isEmpty {
            // position, normal, texture coordinate: 32 bytes a vertex; 16-bit indices where they fit
            var v = [Float](); v.reserveCapacity(p.count * 8)
            for k in p.indices { v.append(contentsOf: [p[k].x, p[k].y, p[k].z, n[k].x, n[k].y, n[k].z, t[k].x, t[k].y]) }
            let short = p.count <= Int(UInt16.max)
            let ib = short ? i.map { UInt16($0) }.withUnsafeBytes { dev.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }
                           : i.withUnsafeBytes { dev.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }
            if let ib, let vb = v.withUnsafeBytes({ dev.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }) {
                let g = SCNGeometry(sources: [SCNGeometrySource(buffer: vb, vertexFormat: .float3, semantic: .vertex, vertexCount: p.count, dataOffset: 0, dataStride: 32),
                                              SCNGeometrySource(buffer: vb, vertexFormat: .float3, semantic: .normal, vertexCount: p.count, dataOffset: 12, dataStride: 32),
                                              SCNGeometrySource(buffer: vb, vertexFormat: .float2, semantic: .texcoord, vertexCount: p.count, dataOffset: 24, dataStride: 32)],
                                    elements: [SCNGeometryElement(buffer: ib, primitiveType: .triangles, primitiveCount: i.count / 3, bytesPerIndex: short ? 2 : 4)])
                g.materials = [mat]
                return g
            }
        }
        let pd = p.withUnsafeBufferPointer { Data(buffer: $0) }, nd = n.withUnsafeBufferPointer { Data(buffer: $0) }, td = t.withUnsafeBufferPointer { Data(buffer: $0) }
        let s3 = MemoryLayout<SIMD3<Float>>.stride, s2 = MemoryLayout<SIMD2<Float>>.stride
        let ps = SCNGeometrySource(data: pd, semantic: .vertex, vectorCount: p.count, usesFloatComponents: true, componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: s3)
        let ns = SCNGeometrySource(data: nd, semantic: .normal, vectorCount: n.count, usesFloatComponents: true, componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: s3)
        let ts = SCNGeometrySource(data: td, semantic: .texcoord, vectorCount: t.count, usesFloatComponents: true, componentsPerVector: 2, bytesPerComponent: 4, dataOffset: 0, dataStride: s2)
        let el = SCNGeometryElement(indices: i, primitiveType: .triangles)
        let g = SCNGeometry(sources: [ps, ns, ts], elements: [el])
        g.materials = [mat]
        return g
    }
}

/// Ear clipping with holes (each bridged to the outline), for the deck's flat top.
enum Triangulate {
    /// `outer` and `holes` in world x, z. A flat face at height `y`, facing up.
    static func withHoles(outer: [SIMD2<Double>], holes: [[SIMD2<Double>]], y: Double, up: Bool) -> Mesh {
        func area(_ q: [SIMD2<Double>]) -> Double { var s = 0.0; for k in q.indices { let a = q[k], b = q[(k + 1) % q.count]; s += a.x * b.y - b.x * a.y }; return s / 2 }
        var poly = area(outer) > 0 ? outer : outer.reversed()
        // holes go the other way round, joined to the outline by a bridge from their rightmost point
        let hs = holes.map { area($0) > 0 ? Array($0.reversed()) : $0 }.sorted { ($0.map(\.x).max() ?? 0) > ($1.map(\.x).max() ?? 0) }
        for h in hs {
            let hi = h.indices.max { h[$0].x < h[$1].x }!
            let hp = h[hi]
            // the nearest outline vertex to the right that the bridge can see
            var best = -1, bestD = Double.infinity
            for k in poly.indices where poly[k].x >= hp.x {
                let d = simd_length_squared(poly[k] - hp)
                if d < bestD && visible(hp, poly[k], poly, h) { bestD = d; best = k }
            }
            if best < 0 { best = poly.indices.min { simd_length_squared(poly[$0] - hp) < simd_length_squared(poly[$1] - hp) }! }
            var merged = Array(poly[...best])
            for k in 0...h.count { merged.append(h[(hi + k) % h.count]) }
            merged += poly[best...]
            poly = merged
        }
        // ear clipping
        var idx = Array(poly.indices)
        var tris: [(Int, Int, Int)] = []
        func cross(_ o: SIMD2<Double>, _ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double { (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x) }
        var guardCount = 0
        while idx.count > 3 && guardCount < 10 * poly.count {
            guardCount += 1
            var clipped = false
            for k in idx.indices {
                let i0 = idx[(k + idx.count - 1) % idx.count], i1 = idx[k], i2 = idx[(k + 1) % idx.count]
                let a = poly[i0], b = poly[i1], c = poly[i2]
                if cross(a, b, c) <= 1e-12 { continue }
                var inside = false
                for j in idx where j != i0 && j != i1 && j != i2 {
                    let p = poly[j]
                    if p == a || p == b || p == c { continue }
                    if cross(a, b, p) >= 0 && cross(b, c, p) >= 0 && cross(c, a, p) >= 0 { inside = true; break }
                }
                if inside { continue }
                tris.append((i0, i1, i2)); idx.remove(at: k); clipped = true; break
            }
            if !clipped { break }
        }
        if idx.count == 3 { tris.append((idx[0], idx[1], idx[2])) }
        var m = Mesh()
        let nrm = SIMD3(0.0, up ? 1 : -1, 0)
        let v = poly.map { m.add(SIMD3($0.x, y, $0.y), nrm) }
        for t in tris { m.tri(v[t.0], v[t.1], v[t.2]) }
        return m
    }

    private static func visible(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ poly: [SIMD2<Double>], _ hole: [SIMD2<Double>]) -> Bool {
        func inter(_ p1: SIMD2<Double>, _ p2: SIMD2<Double>, _ q1: SIMD2<Double>, _ q2: SIMD2<Double>) -> Bool {
            func c(_ o: SIMD2<Double>, _ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double { (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x) }
            let d1 = c(q1, q2, p1), d2 = c(q1, q2, p2), d3 = c(p1, p2, q1), d4 = c(p1, p2, q2)
            return ((d1 > 0 && d2 < 0) || (d1 < 0 && d2 > 0)) && ((d3 > 0 && d4 < 0) || (d3 < 0 && d4 > 0))
        }
        for q in [poly, hole] { for k in q.indices { let p1 = q[k], p2 = q[(k + 1) % q.count]; if p1 == b || p2 == b || p1 == a || p2 == a { continue }; if inter(a, b, p1, p2) { return false } } }
        return true
    }
}
