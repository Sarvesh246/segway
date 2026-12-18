import XCTest
@testable import E3Cockpit

@MainActor
private final class MockSpeechService: NavigationSpeaking {
    var isSpeaking = false
    private(set) var spoken: [(text: String, priority: SpeechPriority)] = []
    private(set) var stopCount = 0

    func speak(_ text: String, priority: SpeechPriority, settings: NavigationAudioSettings) {
        guard settings.mode != .muted else { return }
        if settings.mode == .alertsOnly && priority == .normal { return }
        spoken.append((text, priority))
    }

    func stopImmediately() {
        stopCount += 1
        isSpeaking = false
    }
}

final class SpokenNavigationTests: XCTestCase {
    func testPolicyThresholdsAndDeduplication() {
        var policy = ManeuverAnnouncementPolicy()
        let p1 = GeoCoordinate(latitude: 30.615, longitude: -96.342)
        let p2 = GeoCoordinate(latitude: 30.616, longitude: -96.342)
        let steps = [
            TripEngine.Path.Step(instruction: "Turn right onto College Ave", end: p1),
            TripEngine.Path.Step(instruction: "Turn left onto Main St", end: p2)
        ]

        // At 15 mph (~6.7 m/s), advance threshold is ~120 m, prepare ~47 m, immediate ~18 m.
        let adv = policy.nextAnnouncement(stepIndex: 0, steps: steps, distanceToStepMeters: 115, speedMPH: 15, metric: false)
        XCTAssertNotNil(adv)
        XCTAssertTrue(adv?.text.contains("turn right") == true)

        // Repeating at same distance (traffic light) must NOT repeat.
        XCTAssertNil(policy.nextAnnouncement(stepIndex: 0, steps: steps, distanceToStepMeters: 114, speedMPH: 0, metric: false))

        let prep = policy.nextAnnouncement(stepIndex: 0, steps: steps, distanceToStepMeters: 40, speedMPH: 15, metric: false)
        XCTAssertNotNil(prep)

        let imm = policy.nextAnnouncement(stepIndex: 0, steps: steps, distanceToStepMeters: 15, speedMPH: 15, metric: false)
        XCTAssertEqual(imm?.priority, .immediate)
        XCTAssertEqual(imm?.text, "Turn right onto College Ave, then in 350 feet, turn left onto Main St.")
    }

    func testCloselySpacedTurnsCombineIntoSinglePrompt() {
        var policy = ManeuverAnnouncementPolicy()
        let p1 = GeoCoordinate(latitude: 30.6150, longitude: -96.3420)
        let p2 = p1.offset(meters: 35, bearingDegrees: 90)
        let steps = [
            TripEngine.Path.Step(instruction: "Turn right onto Oak St", end: p1),
            TripEngine.Path.Step(instruction: "Turn left onto Pine St", end: p2)
        ]
        let imm = policy.nextAnnouncement(stepIndex: 0, steps: steps, distanceToStepMeters: 12, speedMPH: 10, metric: false)
        XCTAssertEqual(imm?.text, "Turn right onto Oak St, then turn left onto Pine St.")
    }

    func testOffRouteAndGPSLossDoNotChatter() {
        var policy = ManeuverAnnouncementPolicy()
        XCTAssertEqual(policy.offRoutePrompt(), "You're off the route.")
        XCTAssertNil(policy.offRoutePrompt())
        XCTAssertEqual(policy.clearOffRoute(), "Back on route.")
        XCTAssertNil(policy.clearOffRoute())
        XCTAssertEqual(policy.offRoutePrompt(), "You're off the route.")

        XCTAssertNotNil(policy.gpsLostPrompt())
        XCTAssertNil(policy.gpsLostPrompt())
        XCTAssertEqual(policy.gpsRestored(), "GPS signal restored.")
        XCTAssertNil(policy.gpsRestored())
        XCTAssertNotNil(policy.gpsLostPrompt())
    }

    func testBackToBackLookaheadRackAndLegPrompts() {
        var policy = ManeuverAnnouncementPolicy()
        let p1 = GeoCoordinate(latitude: 30.6150, longitude: -96.3420)
        let p2 = p1.offset(meters: 110, bearingDegrees: 90)
        let steps = [
            TripEngine.Path.Step(instruction: "Turn right onto Oak St", end: p1),
            TripEngine.Path.Step(instruction: "Turn left onto Pine St", end: p2)
        ]
        let imm = policy.nextAnnouncement(stepIndex: 0, steps: steps, distanceToStepMeters: 12, speedMPH: 10, metric: false)
        XCTAssertEqual(imm?.text.hasPrefix("Turn right onto Oak St, then in "), true)
        XCTAssertEqual(imm?.text.hasSuffix(", turn left onto Pine St."), true)

        XCTAssertEqual(
            policy.rackReachedPrompt(rackName: "North Rack", destination: "Evans Library", firstWalkInstruction: "Walk west"),
            "Park at North Rack, then walk to Evans Library. Walk west"
        )
        XCTAssertEqual(
            policy.legStartedPrompt(destination: "North Rack", returningToRack: true, firstInstruction: nil),
            "Walking back to North Rack."
        )
        XCTAssertEqual(
            policy.legStartedPrompt(destination: "Commons", returningToRack: false, firstInstruction: "Head south"),
            "Next stop: Commons. Head south"
        )
    }

    @MainActor
    func testCoordinatorStartRepeatAndEnd() {
        let defaults = UserDefaults.standard
        defaults.set(VoiceGuidanceMode.full.rawValue, forKey: "nav.audio.mode")
        let mock = MockSpeechService()
        let coord = NavigationAnnouncementCoordinator(speaker: mock)
        let routeID = UUID()
        let step = TripEngine.Path.Step(instruction: "Head north on University Dr",
                                        end: GeoCoordinate(latitude: 30.616, longitude: -96.342))

        coord.startRoute(routeID: routeID, destination: "Evans Library", firstInstruction: step.instruction)
        XCTAssertEqual(mock.spoken.count, 1)
        XCTAssertTrue(mock.spoken[0].text.contains("Evans Library"))

        coord.repeatCurrentInstruction()
        XCTAssertEqual(mock.spoken.count, 2)
        XCTAssertEqual(mock.spoken[1].priority, .immediate)

        coord.endRoute()
        XCTAssertEqual(mock.stopCount, 2)
        XCTAssertNil(coord.lastSpokenText)
    }

    func testAudioSettingsPersistenceRoundTrip() {
        let suite = UserDefaults(suiteName: "SpokenNavigationTests.\(UUID().uuidString)")!
        let saved = NavigationAudioSettings(mode: .alertsOnly, voiceIdentifier: "test.voice",
                                            speechRate: 0.54, duckOtherAudio: false, metric: true)
        saved.save(to: suite)
        let loaded = NavigationAudioSettings.load(from: suite)
        XCTAssertEqual(loaded.mode, .alertsOnly)
        XCTAssertEqual(loaded.voiceIdentifier, "test.voice")
        XCTAssertEqual(loaded.speechRate, 0.54, accuracy: 0.001)
        XCTAssertFalse(loaded.duckOtherAudio)
    }
}
