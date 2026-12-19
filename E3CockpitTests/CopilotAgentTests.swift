import SwiftData
import XCTest
@testable import E3Cockpit

@MainActor
private final class FakeAgent: CopilotAgentHost {
    var commands: [CopilotCommand] = []
    func run(_ command: CopilotCommand) async -> CopilotCommandResult {
        commands.append(command)
        return .done("Done.")
    }
    func show(place: StopNode) {}
    func controllerSettings() async -> ScooterControllerSettings? {
        .init(kickStartMPH: 2, tractionControl: true, recoveryLevel: "Medium")
    }
}

final class CopilotAgentTests: XCTestCase {
    func testPlainRequestsBecomeCommandsWithoutTheModel() {
        let expected: [(String, CopilotCommand)] = [
            ("Turn off my scooter", .powerOff),
            ("can you lock the scooter please", .lock),
            ("Unlock it", .unlock),
            ("turn my scooter on", .powerOn),
            ("turn on the deck lights", .deckLights(true)),
            ("lights off", .deckLights(false)),
            ("set the lights to rainbow", .lightEffect(.rainbow, nil)),
            ("Navigate to Kroger", .navigate("kroger")),
            ("take me to the nearest H-E-B", .navigate("h e b")),
            ("open settings", .open(.settings)),
            ("show me the battery health", .open(.battery)),
            ("switch to kilometers", .units(metric: true))
        ]
        for (text, command) in expected {
            XCTAssertEqual(CopilotCommandParser.parse(text), [.command(command)], text)
        }
        XCTAssertEqual(CopilotCommandParser.parse("lock my scooter and turn off the lights"),
                       [.command(.lock), .command(.deckLights(false))])
    }

    func testFullReportPhrasings() {
        for text in ["full scooter telemetry", "Show me all my scooter stats", "Full scooter report",
                     "how's my scooter doing?", "what's my scooter status", "tell me everything about my scooter"] {
            XCTAssertEqual(CopilotCommandParser.parse(text), [.scooterReport], text)
        }
    }

    func testAmbiguousOrNegatedRequestsGoToTheModel() {
        for text in ["don't turn off my scooter", "is my scooter locked?", "turn it off",
                     "navigate to kroger and lock my scooter after I get there", "release",
                     "how far can I go?", "find somewhere new to eat", "what is a good lock to buy"] {
            XCTAssertNil(CopilotCommandParser.parse(text), text)
        }
    }

    func testModelCannotActOnWhatTheRiderDidNotAsk() {
        XCTAssertTrue(CopilotCommandParser.riderAsked(.unlock, in: "unlock it when you're ready"))
        XCTAssertFalse(CopilotCommandParser.riderAsked(.unlock, in: "what's on my calendar"))
        XCTAssertFalse(CopilotCommandParser.riderAsked(.powerOff, in: "don't shut it off"))
        XCTAssertFalse(CopilotCommandParser.riderAsked(.lock, in: "is it safe to lock here?"))
    }

    @MainActor
    func testUnaskedToolCallShowsAConfirmButtonInstead() async {
        let ride = CockpitRide()
        let agent = FakeAgent()
        ride.agent = agent
        let handlers = CopilotToolHandlers(ride: ride)

        handlers.beginTurn(query: "what's on my schedule")
        let blocked = await handlers.controlScooter(.init(action: "unlock", certainty: "inferred"))
        XCTAssertFalse(blocked.success)
        XCTAssertTrue(agent.commands.isEmpty)
        guard case .confirm(.unlock) = handlers.cards.first?.card else { return XCTFail("Expected a confirm card") }

        handlers.beginTurn(query: "let me back onto my ride")
        let allowed = await handlers.controlScooter(.init(action: "unlock", certainty: "asked"))
        XCTAssertTrue(allowed.success)
        XCTAssertEqual(agent.commands, [.unlock])

        let bad = await handlers.controlScooter(.init(action: "kick_start_speed_mph", value: "40", certainty: "asked"))
        // After reading a calendar, the rider's own words must back a change.
        handlers.readOutsideText = true
        handlers.beginTurn(query: "what's on my schedule")
        let injected = await handlers.controlScooter(.init(action: "unlock", certainty: "asked"))
        XCTAssertFalse(injected.success)
        XCTAssertEqual(agent.commands, [.unlock])
        XCTAssertFalse(bad.success)
    }

    @MainActor
    func testReportShowsReadingsAndNeverInventsMissingOnes() async {
        let ride = CockpitRide()
        let agent = FakeAgent()
        ride.agent = agent
        ride.data.connected = true
        ride.data.telemetry.stateOfChargePercent = .measured(64, at: .now)
        ride.data.telemetry.isScooterAwake = .measured(true, at: .now)
        let handlers = CopilotToolHandlers(ride: ride)
        let report = await handlers.attachScooterReport()
        XCTAssertEqual(report.battery.value, 64)
        let rows = report.sections.flatMap(\.rows)
        XCTAssertNil(rows.first { $0.label == "Voltage" }?.value.value)
        XCTAssertEqual(rows.first { $0.label == "Energy recovery" }?.value.value, "Medium")
    }

    @MainActor
    func testCommandsRefuseWhileMoving() async {
        let ride = CockpitRide()
        let agent = FakeAgent()
        ride.agent = agent
        ride.data.connected = true
        ride.data.telemetry.speedMPH = .measured(8, at: .now)
        let result = await CopilotToolHandlers(ride: ride).execute(.powerOff)
        XCTAssertFalse(result.success)
        XCTAssertTrue(agent.commands.isEmpty)
    }

    @MainActor
    func testLocalRequestRunsAndReplies() async throws {
        let ride = CockpitRide()
        let agent = FakeAgent()
        ride.agent = agent
        let service = MobilityCopilotService(handlers: CopilotToolHandlers(ride: ride))
        let entry = await service.handleLocally([.command(.lock)], query: "lock my scooter")
        XCTAssertEqual(agent.commands, [.lock])
        XCTAssertEqual(entry.cards.count, 1)
        XCTAssertTrue(entry.message.text.isEmpty)
    }
}
