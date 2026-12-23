import CoreGraphics

/// The bundled hints: 26 in all. `anyone` ones are a move any number of guests can do together and
/// show while the group size is unknown; `single` ones are for a lone guest, `group` ones for two or
/// more. Every pool (kind × audience) has at least 4, so a 3-Shot Session never repeats inside it.
enum PoseHintCatalog {
    static let all: [PoseHint] = [
        // Anyone
        handsUp, sillyFace, peaceSign, thumbsUp, surprised,
        shimmy, wave, jazzHands, raiseTheRoof,
        // Single
        superhero, flex, thinker, modelPose, fingerGuns,
        discoPoint, runInPlace, airGuitar, robot,
        // Group
        hugYourNeighbour, leanIn, highFive, whosTheStar,
        kickLine, startAWave, swayTogether, jumpTogether,
    ]

    static var anyone: [PoseHint] { all.filter { $0.audience == .anyone } }

    static func hints(kind: PoseHint.Kind, audience: PoseHint.Audience? = nil) -> [PoseHint] {
        all.filter { $0.kind == kind && (audience == nil || $0.audience == audience) }
    }

    /// The `index`th anyone hint of `kind`, wrapping around (previews). Nil if there are none.
    static func hint(kind: PoseHint.Kind, index: Int) -> PoseHint? {
        let pool = hints(kind: kind, audience: .anyone)
        guard !pool.isEmpty else { return nil }
        return pool[((index % pool.count) + pool.count) % pool.count]
    }

    private static func pose(_ edit: (inout StickPose) -> Void) -> StickPose {
        var p = StickPose.standing
        edit(&p)
        return p
    }

    private static func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

    // MARK: Anyone: poses

    static let handsUp = PoseHint(
        id: "anyone.handsUp", kind: .pose, audience: .anyone, title: "Hands up!", loop: 1.6,
        keyframes: [
            [pose { $0.leftHand = pt(0.30, 0.40); $0.leftElbow = pt(0.36, 0.42)
                    $0.rightHand = pt(0.70, 0.40); $0.rightElbow = pt(0.64, 0.42) }],
            [pose { $0.leftHand = pt(0.28, 0.02); $0.leftElbow = pt(0.34, 0.22)
                    $0.rightHand = pt(0.72, 0.02); $0.rightElbow = pt(0.66, 0.22) }],
        ], keyIndex: 1)

    /// Fingers waggling at the ears, head tilting side to side.
    static let sillyFace = PoseHint(
        id: "anyone.sillyFace", kind: .pose, audience: .anyone, title: "Silly face!", loop: 1.0,
        keyframes: [
            [pose { $0.head = pt(0.47, 0.12)
                    $0.leftElbow = pt(0.26, 0.20); $0.leftHand = pt(0.34, 0.09); $0.leftHandShape = .open
                    $0.rightElbow = pt(0.72, 0.20); $0.rightHand = pt(0.62, 0.09); $0.rightHandShape = .open }],
            [pose { $0.head = pt(0.53, 0.12)
                    $0.leftElbow = pt(0.28, 0.22); $0.leftHand = pt(0.38, 0.10); $0.leftHandShape = .open
                    $0.rightElbow = pt(0.74, 0.22); $0.rightHand = pt(0.66, 0.10); $0.rightHandShape = .open }],
        ], keyIndex: 0)

    static let peaceSign = PoseHint(
        id: "anyone.peaceSign", kind: .pose, audience: .anyone, title: "Peace sign!", loop: 1.4,
        keyframes: [
            [pose { $0.head = pt(0.52, 0.12)
                    $0.rightElbow = pt(0.70, 0.32); $0.rightHand = pt(0.66, 0.12); $0.rightHandShape = .peace
                    $0.leftElbow = pt(0.30, 0.40); $0.leftHand = pt(0.42, 0.54) }],
            [pose { $0.head = pt(0.53, 0.12)
                    $0.rightElbow = pt(0.73, 0.30); $0.rightHand = pt(0.70, 0.10); $0.rightHandShape = .peace
                    $0.leftElbow = pt(0.30, 0.40); $0.leftHand = pt(0.42, 0.54) }],
        ], keyIndex: 0)

    static let thumbsUp = PoseHint(
        id: "anyone.thumbsUp", kind: .pose, audience: .anyone, title: "Thumbs up!", loop: 1.2,
        keyframes: [
            [pose { $0.leftElbow = pt(0.34, 0.38); $0.leftHand = pt(0.26, 0.24); $0.leftHandShape = .thumbUp
                    $0.rightElbow = pt(0.66, 0.38); $0.rightHand = pt(0.74, 0.24); $0.rightHandShape = .thumbUp }],
            [pose { $0.leftElbow = pt(0.33, 0.36); $0.leftHand = pt(0.25, 0.20); $0.leftHandShape = .thumbUp
                    $0.rightElbow = pt(0.67, 0.36); $0.rightHand = pt(0.75, 0.20); $0.rightHandShape = .thumbUp }],
        ], keyIndex: 0)

    /// Hands on cheeks, mouth open, knees knocking.
    static let surprised = PoseHint(
        id: "anyone.surprised", kind: .pose, audience: .anyone, title: "Surprised!", loop: 1.4,
        keyframes: [
            [pose { $0.leftElbow = pt(0.36, 0.36); $0.leftHand = pt(0.42, 0.17)
                    $0.rightElbow = pt(0.64, 0.36); $0.rightHand = pt(0.58, 0.17); $0.mouthOpen = true }],
            [pose { $0.head = pt(0.5, 0.10)
                    $0.leftElbow = pt(0.35, 0.34); $0.leftHand = pt(0.41, 0.15)
                    $0.rightElbow = pt(0.65, 0.34); $0.rightHand = pt(0.59, 0.15)
                    $0.leftKnee = pt(0.47, 0.75); $0.rightKnee = pt(0.53, 0.75); $0.mouthOpen = true }],
        ], keyIndex: 1)

    // MARK: Anyone: dances

    static let shimmy = PoseHint(
        id: "anyone.shimmy", kind: .dance, audience: .anyone, title: "Shimmy!", loop: 1.0,
        keyframes: [
            [pose { $0.leftElbow = pt(0.28, 0.44); $0.leftHand = pt(0.22, 0.58)
                    $0.rightElbow = pt(0.70, 0.36); $0.rightHand = pt(0.76, 0.22) }
                 .shifted(x: -0.05)],
            [pose { $0.leftElbow = pt(0.30, 0.36); $0.leftHand = pt(0.24, 0.22)
                    $0.rightElbow = pt(0.72, 0.44); $0.rightHand = pt(0.78, 0.58) }
                 .shifted(x: 0.05)],
        ], keyIndex: 0)

    static let wave = PoseHint(
        id: "anyone.wave", kind: .dance, audience: .anyone, title: "Wave your arms!", loop: 1.2,
        keyframes: [
            [pose { $0.leftElbow = pt(0.24, 0.22); $0.leftHand = pt(0.14, 0.04)
                    $0.rightElbow = pt(0.76, 0.22); $0.rightHand = pt(0.86, 0.04) }],
            [pose { $0.leftElbow = pt(0.28, 0.22); $0.leftHand = pt(0.36, 0.02)
                    $0.rightElbow = pt(0.72, 0.22); $0.rightHand = pt(0.64, 0.02) }],
        ], keyIndex: 0)

    /// Arms out, fingers spread and shaking, knees bent.
    static let jazzHands = PoseHint(
        id: "anyone.jazzHands", kind: .dance, audience: .anyone, title: "Jazz hands!", loop: 0.7,
        keyframes: [
            [pose { $0.leftElbow = pt(0.32, 0.36); $0.leftHand = pt(0.17, 0.28); $0.leftHandShape = .open
                    $0.rightElbow = pt(0.68, 0.36); $0.rightHand = pt(0.83, 0.28); $0.rightHandShape = .open
                    $0.leftKnee = pt(0.40, 0.74); $0.leftFoot = pt(0.36, 0.95)
                    $0.rightKnee = pt(0.60, 0.74); $0.rightFoot = pt(0.64, 0.95) }],
            [pose { $0.head = pt(0.5, 0.11)
                    $0.leftElbow = pt(0.32, 0.33); $0.leftHand = pt(0.16, 0.22); $0.leftHandShape = .open
                    $0.rightElbow = pt(0.68, 0.33); $0.rightHand = pt(0.84, 0.22); $0.rightHandShape = .open
                    $0.leftKnee = pt(0.40, 0.74); $0.leftFoot = pt(0.36, 0.95)
                    $0.rightKnee = pt(0.60, 0.74); $0.rightFoot = pt(0.64, 0.95) }],
        ], keyIndex: 1)

    /// Palms up, pushing the ceiling.
    static let raiseTheRoof = PoseHint(
        id: "anyone.raiseTheRoof", kind: .dance, audience: .anyone, title: "Raise the roof!", loop: 0.8,
        keyframes: [
            [pose { $0.leftElbow = pt(0.32, 0.20); $0.leftHand = pt(0.31, 0.05); $0.leftHandShape = .palm
                    $0.rightElbow = pt(0.68, 0.20); $0.rightHand = pt(0.69, 0.05); $0.rightHandShape = .palm }],
            [pose { $0.head = pt(0.5, 0.13)
                    $0.leftElbow = pt(0.31, 0.30); $0.leftHand = pt(0.31, 0.14); $0.leftHandShape = .palm
                    $0.rightElbow = pt(0.69, 0.30); $0.rightHand = pt(0.69, 0.14); $0.rightHandShape = .palm }],
        ], keyIndex: 0)

    // MARK: Single guest: poses

    static let superhero = PoseHint(
        id: "single.superhero", kind: .pose, audience: .single, title: "Superhero!", loop: 1.8,
        keyframes: [
            [pose { $0.leftElbow = pt(0.30, 0.40); $0.leftHand = pt(0.43, 0.54)
                    $0.rightElbow = pt(0.70, 0.40); $0.rightHand = pt(0.57, 0.54)
                    $0.leftKnee = pt(0.40, 0.75); $0.leftFoot = pt(0.34, 0.95)
                    $0.rightKnee = pt(0.60, 0.75); $0.rightFoot = pt(0.66, 0.95) }],
            [pose { $0.head = pt(0.5, 0.10)
                    $0.leftElbow = pt(0.24, 0.38); $0.leftHand = pt(0.42, 0.54)
                    $0.rightElbow = pt(0.76, 0.38); $0.rightHand = pt(0.58, 0.54)
                    $0.leftKnee = pt(0.38, 0.75); $0.leftFoot = pt(0.30, 0.95)
                    $0.rightKnee = pt(0.62, 0.75); $0.rightFoot = pt(0.70, 0.95) }],
        ], keyIndex: 1)

    /// A solo show-off.
    static let flex = PoseHint(
        id: "single.flex", kind: .pose, audience: .single, title: "Flex!", loop: 1.6,
        keyframes: [
            [pose { $0.leftElbow = pt(0.28, 0.34); $0.leftHand = pt(0.30, 0.16)
                    $0.rightElbow = pt(0.72, 0.34); $0.rightHand = pt(0.70, 0.16) }],
            [pose { $0.leftElbow = pt(0.28, 0.40); $0.leftHand = pt(0.32, 0.24)
                    $0.rightElbow = pt(0.72, 0.40); $0.rightHand = pt(0.68, 0.24) }],
        ], keyIndex: 0)

    /// Chin on a hand, the other arm across the waist under its elbow, head tilted.
    static let thinker = PoseHint(
        id: "single.thinker", kind: .pose, audience: .single, title: "The thinker", loop: 2.0,
        keyframes: [
            // The chin hand's elbow sticks out wide, so the triangle reads from across the room.
            [pose { $0.head = pt(0.47, 0.13)
                    $0.rightElbow = pt(0.70, 0.36); $0.rightHand = pt(0.54, 0.21)
                    $0.leftElbow = pt(0.40, 0.44); $0.leftHand = pt(0.66, 0.40)
                    $0.leftKnee = pt(0.47, 0.75); $0.leftFoot = pt(0.58, 0.95) }],
            [pose { $0.head = pt(0.45, 0.14)
                    $0.rightElbow = pt(0.70, 0.37); $0.rightHand = pt(0.53, 0.22)
                    $0.leftElbow = pt(0.40, 0.45); $0.leftHand = pt(0.66, 0.41)
                    $0.leftKnee = pt(0.47, 0.75); $0.leftFoot = pt(0.58, 0.95) }],
        ], keyIndex: 0)

    /// A hand behind the head, the other on a popped hip, one knee in.
    static let modelPose = PoseHint(
        id: "single.model", kind: .pose, audience: .single, title: "Model pose!", loop: 1.8,
        keyframes: [
            [pose { $0.head = pt(0.47, 0.12); $0.neck = pt(0.49, 0.22); $0.hip = pt(0.54, 0.55)
                    $0.leftElbow = pt(0.32, 0.12); $0.leftHand = pt(0.42, 0.04)
                    $0.rightElbow = pt(0.68, 0.36); $0.rightHand = pt(0.58, 0.52)
                    $0.leftKnee = pt(0.50, 0.75); $0.leftFoot = pt(0.46, 0.95)
                    $0.rightKnee = pt(0.60, 0.74); $0.rightFoot = pt(0.52, 0.94) }],
            [pose { $0.head = pt(0.46, 0.12); $0.neck = pt(0.49, 0.22); $0.hip = pt(0.56, 0.55)
                    $0.leftElbow = pt(0.32, 0.12); $0.leftHand = pt(0.42, 0.04)
                    $0.rightElbow = pt(0.70, 0.36); $0.rightHand = pt(0.60, 0.52)
                    $0.leftKnee = pt(0.51, 0.75); $0.leftFoot = pt(0.46, 0.95)
                    $0.rightKnee = pt(0.62, 0.74); $0.rightFoot = pt(0.54, 0.94) }],
        ], keyIndex: 0)

    /// Both finger guns pointing the same way, with a little recoil.
    static let fingerGuns = PoseHint(
        id: "single.fingerGuns", kind: .pose, audience: .single, title: "Finger guns!", loop: 1.0,
        keyframes: [
            [pose { $0.head = pt(0.52, 0.12)
                    $0.leftElbow = pt(0.38, 0.38); $0.leftHand = pt(0.54, 0.32); $0.leftHandShape = .gun
                    $0.rightElbow = pt(0.68, 0.28); $0.rightHand = pt(0.86, 0.24); $0.rightHandShape = .gun }],
            [pose { $0.head = pt(0.53, 0.12)
                    $0.leftElbow = pt(0.38, 0.37); $0.leftHand = pt(0.55, 0.27); $0.leftHandShape = .gun
                    $0.rightElbow = pt(0.68, 0.26); $0.rightHand = pt(0.85, 0.18); $0.rightHandShape = .gun }],
        ], keyIndex: 0)

    // MARK: Single guest: dances

    static let discoPoint = PoseHint(
        id: "single.disco", kind: .dance, audience: .single, title: "Disco point!", loop: 1.2,
        keyframes: [
            [pose { $0.rightElbow = pt(0.66, 0.30); $0.rightHand = pt(0.84, 0.06)
                    $0.leftElbow = pt(0.30, 0.40); $0.leftHand = pt(0.42, 0.54) }
                 .shifted(x: 0.04)],
            [pose { $0.leftElbow = pt(0.34, 0.30); $0.leftHand = pt(0.16, 0.06)
                    $0.rightElbow = pt(0.70, 0.40); $0.rightHand = pt(0.58, 0.54) }
                 .shifted(x: -0.04)],
        ], keyIndex: 0)

    static let runInPlace = PoseHint(
        id: "single.run", kind: .dance, audience: .single, title: "Run on the spot!", loop: 0.8,
        keyframes: [
            [pose { $0.leftKnee = pt(0.40, 0.62); $0.leftFoot = pt(0.36, 0.80)
                    $0.leftElbow = pt(0.40, 0.42); $0.leftHand = pt(0.46, 0.30)
                    $0.rightElbow = pt(0.60, 0.40); $0.rightHand = pt(0.56, 0.56) }],
            [pose { $0.rightKnee = pt(0.60, 0.62); $0.rightFoot = pt(0.64, 0.80)
                    $0.rightElbow = pt(0.60, 0.42); $0.rightHand = pt(0.54, 0.30)
                    $0.leftElbow = pt(0.40, 0.40); $0.leftHand = pt(0.44, 0.56) }],
        ], keyIndex: 0)

    /// One hand up the neck, the other strumming at the hip, head banging.
    static let airGuitar = PoseHint(
        id: "single.airGuitar", kind: .dance, audience: .single, title: "Air guitar!", loop: 0.8,
        keyframes: [
            [pose { $0.head = pt(0.49, 0.12)
                    $0.leftElbow = pt(0.32, 0.32); $0.leftHand = pt(0.16, 0.30)
                    $0.rightElbow = pt(0.64, 0.40); $0.rightHand = pt(0.54, 0.50)
                    $0.leftKnee = pt(0.38, 0.75); $0.leftFoot = pt(0.32, 0.95)
                    $0.rightKnee = pt(0.62, 0.75); $0.rightFoot = pt(0.68, 0.95) }],
            [pose { $0.head = pt(0.45, 0.15)
                    $0.leftElbow = pt(0.32, 0.30); $0.leftHand = pt(0.16, 0.26)
                    $0.rightElbow = pt(0.65, 0.44); $0.rightHand = pt(0.56, 0.60)
                    $0.leftKnee = pt(0.38, 0.76); $0.leftFoot = pt(0.32, 0.95)
                    $0.rightKnee = pt(0.62, 0.76); $0.rightFoot = pt(0.68, 0.95) }],
        ], keyIndex: 0)

    /// Arms at right angles, flat hands, one up and one down, swapping.
    static let robot = PoseHint(
        id: "single.robot", kind: .dance, audience: .single, title: "The robot!", loop: 1.2,
        keyframes: [
            [pose { $0.head = pt(0.48, 0.12)
                    $0.leftElbow = pt(0.26, 0.23); $0.leftHand = pt(0.26, 0.07); $0.leftHandShape = .palm
                    $0.rightElbow = pt(0.74, 0.23); $0.rightHand = pt(0.74, 0.39); $0.rightHandShape = .palm }],
            [pose { $0.head = pt(0.52, 0.12)
                    $0.leftElbow = pt(0.26, 0.23); $0.leftHand = pt(0.26, 0.39); $0.leftHandShape = .palm
                    $0.rightElbow = pt(0.74, 0.23); $0.rightHand = pt(0.74, 0.07); $0.rightHandShape = .palm }],
        ], keyIndex: 0)

    // MARK: Groups (two or more): poses

    static let hugYourNeighbour = PoseHint(
        id: "group.hug", kind: .pose, audience: .group, title: "Hug a neighbour", loop: 2.0,
        keyframes: [
            [pose { $0.rightElbow = pt(0.70, 0.40); $0.rightHand = pt(0.82, 0.34) },
             pose { $0.leftElbow = pt(0.30, 0.40); $0.leftHand = pt(0.18, 0.34) }],
            [pose { $0.rightElbow = pt(0.72, 0.36); $0.rightHand = pt(0.92, 0.30) }
                 .shifted(x: 0.08),
             pose { $0.leftElbow = pt(0.28, 0.36); $0.leftHand = pt(0.08, 0.30) }
                 .shifted(x: -0.08)],
        ], keyIndex: 1)

    /// Three side by side, arms over each other's shoulders, leaning in.
    private static func arms(shoulderHeight y: CGFloat, outerLean: CGFloat, legs: (StickPose) -> StickPose = { $0 }) -> [StickPose] {
        let left = pose { $0.rightElbow = pt(0.72, y + 0.12); $0.rightHand = pt(0.98, y) }
        let middle = pose { $0.leftElbow = pt(0.28, y + 0.12); $0.leftHand = pt(0.02, y)
                            $0.rightElbow = pt(0.72, y + 0.12); $0.rightHand = pt(0.98, y) }
        let right = pose { $0.leftElbow = pt(0.28, y + 0.12); $0.leftHand = pt(0.02, y) }
        return [legs(left).leaning(outerLean), legs(middle), legs(right).leaning(-outerLean)]
    }

    static let leanIn = PoseHint(
        id: "group.leanIn", kind: .pose, audience: .group, title: "Lean in!", loop: 1.8,
        keyframes: [arms(shoulderHeight: 0.26, outerLean: 0), arms(shoulderHeight: 0.26, outerLean: 0.10)],
        keyIndex: 1)

    /// Two guests, hands meeting up high.
    static let highFive = PoseHint(
        id: "group.highFive", kind: .pose, audience: .group, title: "High five!", loop: 1.2,
        keyframes: [
            [pose { $0.rightElbow = pt(0.70, 0.20); $0.rightHand = pt(0.80, 0.04); $0.rightHandShape = .open },
             pose { $0.leftElbow = pt(0.30, 0.20); $0.leftHand = pt(0.20, 0.04); $0.leftHandShape = .open }],
            [pose { $0.rightElbow = pt(0.70, 0.26); $0.rightHand = pt(0.72, 0.08); $0.rightHandShape = .open },
             pose { $0.leftElbow = pt(0.30, 0.26); $0.leftHand = pt(0.28, 0.08); $0.leftHandShape = .open }],
        ], keyIndex: 0)

    /// The two outside guests point at the one in the middle, who stands proud.
    static let whosTheStar = PoseHint(
        id: "group.star", kind: .pose, audience: .group, title: "Who's the star?", loop: 1.4,
        keyframes: [
            [pose { $0.rightElbow = pt(0.70, 0.30); $0.rightHand = pt(0.88, 0.22); $0.rightHandShape = .point }
                 .leaning(0.03),
             pose { $0.head = pt(0.5, 0.10)
                    $0.leftElbow = pt(0.30, 0.40); $0.leftHand = pt(0.43, 0.54)
                    $0.rightElbow = pt(0.70, 0.40); $0.rightHand = pt(0.57, 0.54) },
             pose { $0.leftElbow = pt(0.30, 0.30); $0.leftHand = pt(0.12, 0.22); $0.leftHandShape = .point }
                 .leaning(-0.03)],
            [pose { $0.rightElbow = pt(0.71, 0.28); $0.rightHand = pt(0.90, 0.18); $0.rightHandShape = .point }
                 .leaning(0.04),
             pose { $0.head = pt(0.5, 0.09)
                    $0.leftElbow = pt(0.28, 0.40); $0.leftHand = pt(0.43, 0.54)
                    $0.rightElbow = pt(0.72, 0.40); $0.rightHand = pt(0.57, 0.54) },
             pose { $0.leftElbow = pt(0.29, 0.28); $0.leftHand = pt(0.10, 0.18); $0.leftHandShape = .point }
                 .leaning(-0.04)],
        ], keyIndex: 0)

    // MARK: Groups (two or more): dances

    static let kickLine = PoseHint(
        id: "group.kickLine", kind: .dance, audience: .group, title: "Kick line!", loop: 1.2,
        keyframes: [
            arms(shoulderHeight: 0.26, outerLean: 0, legs: { p in
                var q = p; q.leftKnee = pt(0.36, 0.72); q.leftFoot = pt(0.20, 0.82); return q }),
            arms(shoulderHeight: 0.26, outerLean: 0, legs: { p in
                var q = p; q.rightKnee = pt(0.64, 0.72); q.rightFoot = pt(0.80, 0.82); return q }),
        ], keyIndex: 0)

    /// A wave of raised arms passing along three guests.
    static let startAWave = PoseHint(
        id: "group.wave", kind: .dance, audience: .group, title: "Start a wave!", loop: 1.8,
        keyframes: (0..<3).map { up in
            (0..<3).map { figure in
                figure == up
                    ? pose { $0.leftHand = pt(0.28, 0.02); $0.leftElbow = pt(0.34, 0.22)
                             $0.rightHand = pt(0.72, 0.02); $0.rightElbow = pt(0.66, 0.22) }
                    : StickPose.standing
            }
        }, keyIndex: 1)

    /// Three guests holding hands up high, swaying together.
    private static let swayRow: [StickPose] = [
        pose { $0.leftElbow = pt(0.32, 0.16); $0.leftHand = pt(0.24, 0.04)
               $0.rightElbow = pt(0.70, 0.16); $0.rightHand = pt(0.81, 0.03) },
        pose { $0.leftElbow = pt(0.30, 0.16); $0.leftHand = pt(0.19, 0.03)
               $0.rightElbow = pt(0.70, 0.16); $0.rightHand = pt(0.81, 0.03) },
        pose { $0.leftElbow = pt(0.30, 0.16); $0.leftHand = pt(0.19, 0.03)
               $0.rightElbow = pt(0.68, 0.16); $0.rightHand = pt(0.76, 0.04) },
    ]

    static let swayTogether = PoseHint(
        id: "group.sway", kind: .dance, audience: .group, title: "Sway together!", loop: 1.6,
        keyframes: [swayRow.map { $0.leaning(-0.06) }, swayRow.map { $0.leaning(0.06) }],
        keyIndex: 0)

    /// Crouch, then a star jump, hands meeting the neighbour's.
    private static let crouch = pose {
        $0.head = pt(0.5, 0.24); $0.neck = pt(0.5, 0.34); $0.hip = pt(0.5, 0.64)
        $0.leftElbow = pt(0.40, 0.50); $0.leftHand = pt(0.32, 0.64)
        $0.rightElbow = pt(0.60, 0.50); $0.rightHand = pt(0.68, 0.64)
        $0.leftKnee = pt(0.36, 0.78); $0.leftFoot = pt(0.42, 0.95)
        $0.rightKnee = pt(0.64, 0.78); $0.rightFoot = pt(0.58, 0.95)
    }
    private static let starJump = pose {
        $0.head = pt(0.5, 0.10); $0.neck = pt(0.5, 0.20); $0.hip = pt(0.5, 0.52)
        $0.leftElbow = pt(0.34, 0.14); $0.leftHand = pt(0.20, 0.06)
        $0.rightElbow = pt(0.66, 0.14); $0.rightHand = pt(0.80, 0.06)
        $0.leftKnee = pt(0.38, 0.70); $0.leftFoot = pt(0.28, 0.86)
        $0.rightKnee = pt(0.62, 0.70); $0.rightFoot = pt(0.72, 0.86)
    }

    static let jumpTogether = PoseHint(
        id: "group.jump", kind: .dance, audience: .group, title: "Jump together!", loop: 1.0,
        keyframes: [Array(repeating: crouch, count: 3), Array(repeating: starJump, count: 3)],
        keyIndex: 1)
}

extension StickPose {
    /// The whole figure moved sideways by `dx` (a fraction of the square).
    func shifted(x dx: CGFloat) -> StickPose {
        mapped { CGPoint(x: $0.x + dx, y: $0.y) }
    }

    /// The upper body (head, neck, arms) moved sideways by `dx`, the hips and legs staying put.
    func leaning(_ dx: CGFloat) -> StickPose {
        var p = self
        func mv(_ q: CGPoint) -> CGPoint { CGPoint(x: q.x + dx, y: q.y) }
        p.head = mv(head); p.neck = mv(neck)
        p.leftHand = mv(leftHand); p.leftElbow = mv(leftElbow)
        p.rightHand = mv(rightHand); p.rightElbow = mv(rightElbow)
        return p
    }

    private func mapped(_ f: (CGPoint) -> CGPoint) -> StickPose {
        var p = self
        p.head = f(head); p.neck = f(neck); p.hip = f(hip)
        p.leftHand = f(leftHand); p.leftElbow = f(leftElbow)
        p.rightHand = f(rightHand); p.rightElbow = f(rightElbow)
        p.leftFoot = f(leftFoot); p.leftKnee = f(leftKnee)
        p.rightFoot = f(rightFoot); p.rightKnee = f(rightKnee)
        return p
    }
}
