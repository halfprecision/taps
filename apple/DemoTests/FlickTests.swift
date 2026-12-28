import CoreGraphics
import Foundation
import Testing
import TapsCore

@Suite("Flick: look, geometry and motion")
@MainActor
struct FlickTests {
    @Test func combinationsTexturesAndDefaults() {
        var combinations = Set<FlickLook>()
        for color in FlickColor.allCases {
            for mood in FlickMood.allCases {
                for ears in FlickEars.allCases {
                    for detail in FlickDetail.allCases {
                        combinations.insert(
                            FlickLook(color: color, mood: mood, ears: ears, detail: detail)
                        )
                    }
                }
            }
        }
        #expect(FlickColor.allCases.count == 8)
        #expect(FlickMood.allCases.count == 5)
        #expect(FlickEars.allCases.count == 3)
        #expect(FlickDetail.allCases.count == 4)
        #expect(FlickTexture.allCases.count == 3)
        #expect(FlickLook.combinationCount == 480)
        #expect(combinations.count == 480)
        #expect(Set(combinations.map(\.texture)).count == 1)
        let expectedDefaults = FlickLook(
            color: .ink,
            mood: .open,
            ears: .out,
            detail: .bare,
            texture: .matte
        )
        let defaultsMatch: Bool = FlickLook.defaults == expectedDefaults
        #expect(defaultsMatch)
        #expect(FlickState.allCases.count == 8)
        let colorTitles: [String] = FlickColor.allCases.map(\.title)
        let expectedColorTitles: [String] = [
            "Honey", "Sorbet", "Petal", "Iris", "Lagoon", "Pool", "Fern", "Ink",
        ]
        #expect(colorTitles == expectedColorTitles)
        #expect(FlickMood.allCases.map(\.title) == ["Open", "Curious", "Happy", "Wink", "Rest"])
        #expect(FlickEars.allCases.map(\.title) == ["Out", "Flop", "Up"])
        #expect(FlickDetail.allCases.map(\.title) == ["Bare", "Dots", "Clips", "Dip"])
    }

    @Test func codableRoundTripPerFieldFallbackAndStore() throws {
        let look = FlickLook(
            color: .lagoon,
            mood: .wink,
            ears: .up,
            detail: .clips,
            texture: .plush
        )
        let data = try JSONEncoder().encode(look)
        let decoded = try JSONDecoder().decode(FlickLook.self, from: data)
        #expect(decoded == look)
        let partial = Data(#"{"color":"fern","mood":"nonsense","ears":"flop","detail":"dip","texture":"velvet"}"#.utf8)
        let partialDecoded = try JSONDecoder().decode(FlickLook.self, from: partial)
        #expect(partialDecoded.color == .fern)
        #expect(partialDecoded.mood == FlickLook.defaults.mood)
        #expect(partialDecoded.ears == .flop)
        #expect(partialDecoded.detail == .dip)
        #expect(partialDecoded.texture == FlickLook.defaults.texture)
        let minimal = Data(#"{"ears":"up"}"#.utf8)
        let minimalDecoded = try JSONDecoder().decode(FlickLook.self, from: minimal)
        #expect(minimalDecoded == FlickLook(ears: .up))

        let suite = "taps.flick.tests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else {
            Issue.record("Could not create defaults")
            return
        }
        defaults.removePersistentDomain(forName: suite)
        defaults.set("pool", forKey: FlickStore.colorKey)
        defaults.set("unknown", forKey: FlickStore.moodKey)
        defaults.set("flop", forKey: FlickStore.earsKey)
        defaults.set("dots", forKey: FlickStore.detailKey)
        defaults.set("paper", forKey: FlickStore.textureKey)
        let store = FlickStore(storage: DemoFlickStorage(defaults: defaults))
        #expect(store.look.color == .pool)
        #expect(store.look.mood == .open)
        #expect(store.look.ears == .flop)
        #expect(store.look.detail == .dots)
        #expect(store.look.texture == .paper)
        store.setColor(.honey)
        store.setMood(.happy)
        store.setEars(.up)
        store.setDetail(.clips)
        store.setTexture(.plush)
        let reloaded = FlickStore(storage: DemoFlickStorage(defaults: defaults))
        let expectedReloadedLook = FlickLook(
            color: .honey,
            mood: .happy,
            ears: .up,
            detail: .clips,
            texture: .plush
        )
        let reloadedMatches: Bool = reloaded.look == expectedReloadedLook
        #expect(reloadedMatches)
        reloaded.restoreDefaults()
        #expect(reloaded.look == .defaults)
        #expect(FlickStore(storage: DemoFlickStorage(defaults: defaults)).look == .defaults)
        defaults.removePersistentDomain(forName: suite)
    }

    @Test func statesOverrideEveryMoodAndIdleReturnsIt() {
        for color in FlickColor.allCases {
            for state in FlickState.allCases where state != .idle {
                var expressions = Set<FlickExpression>()
                for mood in FlickMood.allCases {
                    let look = FlickLook(color: color, mood: mood)
                    let expression = look.expression(for: state)
                    #expect(expression == .live(state))
                    #expect(expression.mood == nil)
                    #expect(expression.state == state)
                    expressions.insert(expression)
                }
                #expect(expressions.count == 1)
            }
            for mood in FlickMood.allCases {
                let look = FlickLook(color: color, mood: mood, ears: .flop)
                #expect(look.expression(for: .idle) == .personal(mood: mood, ears: .flop))
                #expect(look.expression(for: .idle).mood == mood)
                #expect(look.expression(for: .idle).state == nil)
            }
        }
        for mood in FlickMood.allCases {
            #expect(FlickLook(mood: mood).expression(for: .idle).mood == mood)
        }
    }

    @Test func smallSizesForcePaperWithoutAccessory() {
        for texture in FlickTexture.allCases {
            for detail in FlickDetail.allCases {
                let look = FlickLook(color: .iris, mood: .curious, ears: .up, detail: detail, texture: texture)
                for width in [CGFloat(16), 20, 28, 32] {
                    let plan = look.renderPlan(width: width)
                    #expect(plan.texture == .paper)
                    #expect(plan.detail == .bare)
                    #expect(!plan.showsAccessory)
                    #expect(!plan.isMonochrome)
                }
                let large = look.renderPlan(width: 72)
                #expect(large.texture == texture)
                #expect(large.detail == detail)
                #expect(large.showsAccessory == (detail != .bare))
                let monochrome = look.renderPlan(width: 120, monochrome: true)
                #expect(monochrome.texture == .paper)
                #expect(!monochrome.showsAccessory)
                #expect(monochrome.isMonochrome)
                let tinted = look.renderPlan(width: 120, tinted: true)
                #expect(tinted.texture == .paper)
                #expect(tinted.detail == .bare)
                #expect(tinted.isMonochrome)
            }
        }
        #expect(FlickLook(detail: .dots, texture: .plush).renderPlan(width: 33).texture == .plush)
        #expect(FlickLook(detail: .dots, texture: .plush).renderPlan(width: 32.5).texture == .plush)
    }

    @Test func outlinesStayContinuousClosedAndPerkAdjustsEars() {
        #expect(FlickGeometry.outlines.count == 3)
        for outline in FlickGeometry.outlines {
            #expect(outline.count == 9)
            assertClosed(outline)
            let count = outline.count
            #expect(outline[count - 1].to == outline[0].from)
        }
        let out = FlickGeometry.outline(for: .out)
        #expect(out[3].control1 == CGPoint(x: 51, y: 32))
        #expect(out[3].control2 == CGPoint(x: 163.0 / 3.0, y: 97.0 / 3.0))
        #expect(out[3].to == CGPoint(x: 57, y: 33))
        let flop = FlickGeometry.outline(for: .flop)
        #expect(flop[5].control1 == CGPoint(x: 87, y: 113.0 / 3.0))
        #expect(flop[5].control2 == CGPoint(x: 248.0 / 3.0, y: 125.0 / 3.0))
        #expect(flop[5].to == CGPoint(x: 72, y: 43))
        for first in FlickEars.allCases {
            for second in FlickEars.allCases {
                for progress in [CGFloat(0), 0.25, 0.5, 0.75, 1] {
                    let blended = FlickGeometry.interpolated(ears: first, to: second, progress: progress)
                    #expect(blended.count == 9)
                    assertClosed(blended)
                }
            }
        }
        let perked = FlickGeometry.perked(out, perk: 1)
        #expect(perked.count == 9)
        assertClosed(perked)
        #expect(perked[4].control1 == CGPoint(x: 59, y: 8))
        #expect(perked[4].control2 == CGPoint(x: 75.5, y: 6))
        #expect(perked[4].to == CGPoint(x: 81, y: 17))
        #expect(perked[5].from == perked[4].to)
        #expect(perked[5].control1 == CGPoint(x: 86.5, y: 29))
        #expect(perked[5].control2 == CGPoint(x: 76, y: 34))
        #expect(perked[5].to == CGPoint(x: 72, y: 42))
        #expect(FlickGeometry.perked(out, perk: 0) == out)
    }

    private func assertClosed(_ outline: [FlickCubic]) {
        for index in outline.indices {
            let previous = outline[(index + outline.count - 1) % outline.count]
            #expect(outline[index].from == previous.to)
        }
    }

    @Test func eyeAndAccessoryGeometryAndContrast() {
        #expect(FlickGeometry.eyeShapes(gaze: 0, gazeY: 0, blink: 0).count == 2)
        let openEyes = FlickGeometry.eyeShapes(gaze: 0, gazeY: 0, blink: 0)
        let blinkEyes = FlickGeometry.eyeShapes(gaze: 0, gazeY: 0, blink: 1)
        #expect(openEyes[0].size.height > blinkEyes[0].size.height)
        let moved = FlickGeometry.eyeShapes(gaze: 3, gazeY: -2, blink: 0)
        #expect(moved[0].center.x > openEyes[0].center.x)
        #expect(moved[0].center.y < openEyes[0].center.y)
        #expect(FlickGeometry.dotCircles().count == 3)
        #expect(FlickGeometry.dotCircles()[0].center == CGPoint(x: 62, y: 66))
        #expect(FlickGeometry.dotCircles()[1].center.x != FlickGeometry.dotCircles()[2].center.x)
        #expect(FlickGeometry.clipSegments(for: .out).count == 2)
        #expect(FlickGeometry.clipSegments(for: .flop).count == 2)
        #expect(FlickGeometry.clipSegments(for: .up).count == 2)
        #expect(FlickGeometry.dipOutline.count == 3)

        var minimum = Double.greatestFiniteMagnitude
        for color in FlickColor.allCases {
            for scheme in InterfaceColorScheme.allCases {
                let eye = FlickPalette.eye(for: color, scheme: scheme)
                let body = FlickPalette.bodyFill(for: color, scheme: scheme)
                let ratio = InterfaceStyle.contrastRatio(eye, body)
                #expect(ratio >= 3)
                minimum = min(minimum, ratio)
                #expect(FlickPalette.stops(for: color, scheme: scheme).count == 4)
            }
        }
        #expect(minimum >= 3)
        #expect(FlickPalette.tile.dark != FlickPalette.tile.light)
    }

    @Test func poseBoundsStayInFrame() {
        for ears in FlickEars.allCases {
            for detail in FlickDetail.allCases {
                let look = FlickLook(ears: ears, detail: detail)
                var poses: [FlickPose] = FlickState.allCases.map { FlickPose.target(for: $0) }
                poses.append(FlickPose(scaleX: 1.065, scaleY: 0.885))
                poses.append(FlickPose(scaleX: 1, scaleY: 1, lift: -4))
                poses.append(FlickPose(gaze: FlickGeometry.glanceDistance, blink: 1, happy: 1))
                for pose in poses {
                    let bounds = FlickGeometry.poseBounds(look: look, pose: pose)
                    #expect(bounds.minX >= 0)
                    #expect(bounds.minY >= 0)
                    #expect(bounds.maxX <= 100)
                    #expect(bounds.maxY <= 100)
                }
            }
        }
    }

    @Test func glanceTimingDistanceAndBlinkInterrupt() {
        #expect(abs(FlickGeometry.glanceDistance - 100 * 56 / 815) < 0.000001)
        var performer = FlickPerformer()
        let idle = performer.sample(at: 0)
        #expect(idle.pose == .still)
        #expect(idle.isStill)
        performer.receive(.glance, at: 0)
        #expect(performer.sample(at: 0.2).pose.gaze > 0)
        #expect(performer.sample(at: 0.2).pose.gaze < FlickGeometry.glanceDistance)
        #expect(abs(performer.sample(at: 0.35).pose.gaze - FlickGeometry.glanceDistance) < 0.0001)
        #expect(abs(performer.sample(at: 0.6).pose.gaze - FlickGeometry.glanceDistance) < 0.0001)
        #expect(abs(performer.sample(at: 0.94).pose.gaze - FlickGeometry.glanceDistance) < 0.0001)
        #expect(abs(performer.sample(at: 0.95).pose.gaze - FlickGeometry.glanceDistance) < 0.0001)
        #expect(performer.sample(at: 1.1).pose.gaze < FlickGeometry.glanceDistance)
        #expect(performer.sample(at: 1.1).pose.gaze > 0)
        #expect(abs(performer.sample(at: 1.30).pose.gaze) < 0.0001)
        #expect(performer.sample(at: 1.30).isStill)
        #expect(performer.sample(at: 1.31).isStill)

        var blinking = FlickPerformer()
        blinking.receive(.glance, at: 0)
        let beforeBlink = blinking.sample(at: 0.2)
        blinking.receive(.blink, at: 0.2)
        let atBlink = blinking.sample(at: 0.2)
        #expect(atBlink.pose.gaze == beforeBlink.pose.gaze)
        #expect(atBlink.velocity.gaze == beforeBlink.velocity.gaze)
        #expect(blinking.sample(at: 0.35).pose.blink == 1)
        #expect(abs(blinking.sample(at: 0.5).pose.blink) < 0.0001)
        let lateGazeBefore = blinking.sample(at: 0.94).pose.gaze
        let lateGazeAt = blinking.sample(at: 0.95).pose.gaze
        let lateGazeAfter = blinking.sample(at: 0.96).pose.gaze
        #expect(abs(lateGazeBefore) < 0.0001)
        #expect(abs(lateGazeAt) < 0.0001)
        #expect(abs(lateGazeAfter) < 0.0001)
    }

    @Test func donePlaysOnceRetargetContinuousAndStillOverTime() {
        var performer = FlickPerformer()
        let target = FlickPose.target(for: .done)
        #expect(target.happy == 1)
        performer.receive(.state(.done), at: 0)
        let mid = performer.sample(at: 0.2)
        #expect(!mid.isStill)
        #expect(performer.sample(at: 0.2).pose.scaleY < 1.05)
        let settled = performer.sample(at: 1.2)
        #expect(settled.pose == target)
        #expect(settled.isStill)
        #expect(performer.sample(at: 3.0).pose == target)
        #expect(performer.sample(at: 60.0).isStill)

        var retargeting = FlickPerformer()
        retargeting.receive(.state(.thinking), at: 0)
        let before = retargeting.sample(at: 0.2)
        retargeting.receive(.state(.needsInput), at: 0.2)
        let atEvent = retargeting.sample(at: 0.2)
        #expect(atEvent.pose == before.pose)
        #expect(atEvent.velocity == before.velocity)
        let afterEvent = retargeting.sample(at: 0.2001)
        #expect(afterEvent.pose.tilt != before.pose.tilt)
        let targetNeeds = FlickPose.target(for: .needsInput)
        #expect(retargeting.sample(at: 1.5).pose == targetNeeds)
        #expect(retargeting.sample(at: 1.5).isStill)

        var idle = FlickPerformer()
        for second in 0...60 {
            let sample = idle.sample(at: TimeInterval(second))
            #expect(sample.pose == .still)
            #expect(sample.isStill)
        }
        var quiet = FlickPerformer()
        quiet.receive(.state(.done), at: 0)
        let parked = quiet.sample(at: 2)
        #expect(parked.isStill)
        for second in 2...60 {
            let sample = quiet.sample(at: TimeInterval(second))
            #expect(sample.pose == parked.pose)
            #expect(sample.isStill)
        }
    }

    @Test func reduceMotionFreezesEveryEventAndStopsRunningMotion() {
        let states = FlickState.allCases
        for state in states {
            var performer = FlickPerformer(reduceMotion: true)
            performer.receive(.state(state), at: 0)
            let sample = performer.sample(at: 0)
            #expect(sample.pose == FlickPose.target(for: state))
            #expect(sample.isStill)
            #expect(performer.sample(at: 30).pose == sample.pose)
        }
        for kind in [
            FlickEventKind.glance,
            FlickEventKind.blink,
            FlickEventKind.squish,
        ] {
            var performer = FlickPerformer(reduceMotion: true)
            performer.receive(kind, at: 0)
            let sample = performer.sample(at: 0)
            #expect(sample.pose == .still)
            #expect(sample.isStill)
            #expect(performer.sample(at: 1).pose == .still)
        }
        var running = FlickPerformer()
        running.receive(.state(.done), at: 0)
        let moving = running.sample(at: 0.2)
        #expect(!moving.isStill)
        running.setReduceMotion(true, at: 0.2)
        let frozen = running.sample(at: 0.2)
        #expect(frozen.pose == FlickPose.target(for: .done))
        #expect(frozen.isStill)
        #expect(running.sample(at: 1.0).pose == frozen.pose)
        #expect(running.sample(at: 1.0).isStill)
        var glancing = FlickPerformer()
        glancing.receive(.glance, at: 0)
        #expect(glancing.sample(at: 0.2).pose.gaze > 0)
        glancing.setReduceMotion(true, at: 0.2)
        #expect(glancing.sample(at: 0.2).pose == .still)
        #expect(glancing.sample(at: 0.2).isStill)
    }

    @Test func onlyConfirmedSuccessMapsToDone() {
        let outcomes: [DecisionOutcome] = [
            .approvedReady,
            .approvedRunning,
            .succeeded,
            .failed,
            .skipped,
            .unknown,
            .denied,
            .choice(optionId: "o", label: "Option"),
            .expired,
            .canceled,
        ]
        for outcome in outcomes {
            let state = FlickState.forOutcome(outcome)
            if outcome == .succeeded {
                #expect(state == .done)
            } else {
                #expect(state != .done)
            }
        }
        let base = Approval(
            id: "q",
            botId: DemoSeed.botID,
            chatId: "c-main",
            kind: .action,
            title: "Send?",
            actionLabel: "Send",
            status: .pending,
            createdAt: Date(timeIntervalSince1970: 10),
            expiresAt: Date(timeIntervalSince1970: 100)
        )
        for (status, execution) in [
            (ApprovalStatus.approved, ApprovalExecution.ready),
            (.approved, .running),
            (.approved, .failed),
            (.approved, .skipped),
            (.approved, .unknown),
            (.approved, .none),
            (.denied, .none),
            (.expired, .none),
            (.canceled, .none),
            (.pending, .none),
        ] {
            let approval = Approval(
                id: base.id,
                botId: base.botId,
                chatId: base.chatId,
                taskId: base.taskId,
                kind: base.kind,
                title: base.title,
                detail: base.detail,
                facts: base.facts,
                factsCut: base.factsCut,
                connectorId: base.connectorId,
                connectorName: base.connectorName,
                toolName: base.toolName,
                actionLabel: base.actionLabel,
                risk: base.risk,
                options: base.options,
                recommendedOptionId: base.recommendedOptionId,
                selectedOptionId: base.selectedOptionId,
                status: status,
                execution: execution,
                createdAt: base.createdAt,
                expiresAt: base.expiresAt,
                answeredAt: nil
            )
            #expect(FlickState.forApproval(approval) != .done)
        }
        let succeeded = Approval(
            id: base.id,
            botId: base.botId,
            chatId: base.chatId,
            taskId: base.taskId,
            kind: base.kind,
            title: base.title,
            detail: base.detail,
            facts: base.facts,
            factsCut: base.factsCut,
            connectorId: base.connectorId,
            connectorName: base.connectorName,
            toolName: base.toolName,
            actionLabel: base.actionLabel,
            risk: base.risk,
            options: base.options,
            recommendedOptionId: base.recommendedOptionId,
            selectedOptionId: base.selectedOptionId,
            status: .approved,
            execution: .succeeded,
            createdAt: base.createdAt,
            expiresAt: base.expiresAt,
            answeredAt: nil
        )
        #expect(FlickState.forApproval(succeeded) == .done)
    }
    @Test func earsBlendWithSettleAndReturnForReducedMotion() {
        let up = FlickGeometry.outline(for: .up)
        let flop = FlickGeometry.outline(for: .flop)
        let transition = FlickEarTransition(
            from: up,
            to: flop,
            startTime: 0,
            duration: InteractionMotion.settle.duration,
            reduceMotion: false
        )
        #expect(transition.cubics(at: 0) == up)
        #expect(transition.cubics(at: 0.34) == flop)
        let mid = transition.cubics(at: 0.17)
        #expect(mid.count == 9)
        #expect(mid != up)
        #expect(mid != flop)
        for index in mid.indices {
            let previous = mid[(index + mid.count - 1) % mid.count]
            #expect(mid[index].from == previous.to)
        }
        #expect(!transition.isStill(at: 0.17))
        #expect(transition.isStill(at: 0.34))
        let reduced = FlickEarTransition(
            from: up,
            to: flop,
            startTime: 0,
            duration: InteractionMotion.settle.duration,
            reduceMotion: true
        )
        #expect(reduced.cubics(at: 0) == flop)
        #expect(reduced.isStill(at: 0))
        let perked = FlickGeometry.outline(base: flop, pose: FlickPose(perk: 1))
        #expect(perked.count == 9)
        #expect(perked != flop)
    }

    @Test func plushTransformPlacesEarsInUpperHalf() {
        let size = 200
        let origin = FlickGeometry.plushContextPoint(CGPoint(x: 0, y: 0), pixelSize: size)
        let bottom = FlickGeometry.plushContextPoint(CGPoint(x: 100, y: 100), pixelSize: size)
        #expect(origin == CGPoint(x: 0, y: CGFloat(size)))
        #expect(bottom == CGPoint(x: CGFloat(size), y: 0))
        for ears in FlickEars.allCases {
            let outline = FlickGeometry.outline(for: ears)
            for segmentIndex in 1...5 {
                let segment = outline[segmentIndex]
                let points = [
                    segment.from,
                    segment.control1,
                    segment.control2,
                    segment.to,
                ]
                for point in points {
                    let mapped = FlickGeometry.plushContextPoint(point, pixelSize: 100)
                    #expect(mapped.y > 50)
                }
            }
        }
    }

    @Test func finishedSegmentsArePrunedAndPendingReturnsCancel() {
        var performer = FlickPerformer()
        performer.receive(.state(.done), at: 0)
        #expect(performer.retainedSegmentCount > 0)
        _ = performer.sample(at: 2)
        performer.prune(at: 2)
        #expect(performer.retainedSegmentCount == 0)
        #expect(performer.sample(at: 2).isStill)
        #expect(performer.sample(at: 2).pose == FlickPose.target(for: .done))
        performer.receive(.glance, at: 2)
        #expect(performer.retainedSegmentCount > 0)
        _ = performer.sample(at: 4)
        performer.prune(at: 4)
        #expect(performer.retainedSegmentCount == 0)
        #expect(performer.sample(at: 4).isStill)

        var cancelled = FlickPerformer()
        cancelled.receive(.glance, at: 0)
        cancelled.cancelPendingReturns(at: 0.1)
        let after = cancelled.sample(at: 1.5)
        #expect(abs(after.pose.gaze - FlickGeometry.glanceDistance) < 0.001)
        #expect(after.isStill)
    }

    @Test func firstAppearanceUsesStillStatePose() {
        var performer = FlickPerformer()
        performer.setInitialState(.needsInput)
        let sample = performer.sample(at: 0)
        #expect(sample.pose == FlickPose.target(for: .needsInput))
        #expect(sample.isStill)
        #expect(performer.sample(at: 10).pose == sample.pose)
        #expect(performer.retainedSegmentCount == 0)
    }


    @Test func previewOverridesMoodUntilCleared() {
        var preview = FlickPreview()
        #expect(preview.displayedState == .idle)
        #expect(!preview.isOverriding)
        #expect(preview.note == nil)
        let previewButtonTitles: [String] = FlickPreview.buttonStates.map(\.title)
        let expectedPreviewButtonTitles: [String] = [
            "Listening",
            "Thinking",
            "Working",
            "Done",
            "Needs you",
            "Offline",
            "Away",
            "Idle",
        ]
        #expect(previewButtonTitles == expectedPreviewButtonTitles)
        preview.select(.done)
        #expect(preview.displayedState == .done)
        #expect(preview.isOverriding)
        let doneNote = preview.note ?? ""
        #expect(doneNote.contains("Done"))
        #expect(doneNote.contains("overrides"))
        preview.select(.listening)
        #expect(preview.displayedState == .listening)
        #expect(preview.note?.contains("Listening") == true)
        preview.select(.idle)
        #expect(preview.state == nil)
        #expect(preview.displayedState == .idle)
        #expect(preview.note == nil)
        preview.select(.away)
        preview.clear()
        #expect(preview.state == nil)
        #expect(!preview.isOverriding)
    }
}
