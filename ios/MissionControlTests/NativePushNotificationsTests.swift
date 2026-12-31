import XCTest
@testable import MissionControl

final class NativePushNotificationsTests: XCTestCase {
    func testPushSettingsDefaultToOffAndHideTaskNames() throws {
        let suiteName = UUID().uuidString
        let defaults = InMemoryDefaults.isolated()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = NativePushPreferenceStore(defaults: defaults)

        XCTAssertFalse(store.deviceEnabled)
        XCTAssertEqual(store.connectionSettings(environmentID: "connection"), NativePushConnectionSettings())
        XCTAssertFalse(store.connectionSettings(environmentID: "connection").enabled)
        XCTAssertFalse(store.connectionSettings(environmentID: "connection").showTaskNames)

        let preferences = NativePushNotificationPreferences()
        XCTAssertTrue(preferences.finished)
        XCTAssertTrue(preferences.stuck)
        XCTAssertTrue(preferences.needsApproval)
        XCTAssertTrue(preferences.failed)
        XCTAssertFalse(preferences.timeSensitiveApproval)
    }

    func testConnectionSettingsSaveEachKindAndTaskNameChoice() throws {
        let suiteName = UUID().uuidString
        let defaults = InMemoryDefaults.isolated()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = NativePushPreferenceStore(defaults: defaults)
        var settings = NativePushConnectionSettings()
        settings.enabled = true
        settings.preferences.setEnabled(false, for: .stuck)
        settings.preferences.setEnabled(false, for: .failed)
        settings.preferences.timeSensitiveApproval = true
        settings.showTaskNames = true

        store.saveConnectionSettings(settings, environmentID: "connection")

        XCTAssertEqual(store.connectionSettings(environmentID: "connection"), settings)
        XCTAssertFalse(store.connectionSettings(environmentID: "connection").preferences.isEnabled(for: .stuck))
        XCTAssertTrue(store.connectionSettings(environmentID: "connection").showTaskNames)
    }

    func testRegistrationAndRemovalRequestShapes() throws {
        let preferences = NativePushNotificationPreferences()
        let deviceToken = Data([0x0A, 0xB1, 0x2C]).map { String(format: "%02x", $0) }.joined()
        let registration = NativePushRegistrationBody(
            deviceToken: deviceToken,
            platform: .ios,
            topic: "com.hybridcloudworks.missioncontrol",
            preferences: preferences,
            showTaskNames: false)
        let registrationObject = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(registration)) as? [String: Any])

        XCTAssertEqual(
            Set(registrationObject.keys),
            Set(["device_token", "platform", "topic", "preferences", "show_task_names"]))
        XCTAssertEqual(registrationObject["device_token"] as? String, deviceToken)
        XCTAssertEqual(registrationObject["platform"] as? String, "ios")
        XCTAssertEqual(registrationObject["topic"] as? String, "com.hybridcloudworks.missioncontrol")
        XCTAssertEqual(registrationObject["show_task_names"] as? Bool, false)
        let preferenceObject = try XCTUnwrap(registrationObject["preferences"] as? [String: Bool])
        XCTAssertEqual(
            Set(preferenceObject.keys),
            Set(["finished", "stuck", "needs_approval", "failed", "time_sensitive_approval"]))

        let removal = NativePushUnregistrationBody(
            deviceToken: registration.deviceToken,
            platform: .visionOS,
            topic: "com.hybridcloudworks.missioncontrol.vision")
        let removalObject = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(removal)) as? [String: Any])
        XCTAssertEqual(Set(removalObject.keys), Set(["device_token", "platform", "topic"]))
        XCTAssertEqual(removalObject["platform"] as? String, "visionos")

        XCTAssertEqual(NativePushRegistrationClient.route, "/api/push/subscription")
        XCTAssertEqual(NativePushRegistrationClient.registerMethod, "PUT")
        XCTAssertEqual(NativePushRegistrationClient.unregisterMethod, "DELETE")
        let registeredResponse = try JSONDecoder().decode(
            NativePushRegistrationResponse.self,
            from: Data(#"{"registered":true}"#.utf8))
        let removedResponse = try JSONDecoder().decode(
            NativePushRegistrationResponse.self,
            from: Data(#"{"registered":false}"#.utf8))
        XCTAssertEqual(registeredResponse, NativePushRegistrationResponse(registered: true))
        let sendingResponse = try JSONDecoder().decode(
            NativePushRegistrationResponse.self,
            from: Data(#"{"registered":true,"sending":true}"#.utf8))
        XCTAssertEqual(sendingResponse.sending, true)
        XCTAssertNil(registeredResponse.sending)
        XCTAssertEqual(removedResponse, NativePushRegistrationResponse(registered: false))
    }

    func testPayloadParsesEveryEventKindAndLeavesTaskLinkOptional() {
        for kind in NativePushNotificationKind.allCases {
            let payload = NativePushPayload.parse(
                userInfo: [
                    "agent_id": "storm",
                    "event_kind": kind.rawValue,
                    "task_id": "task-1",
                ],
                title: "Storm finished a task",
                body: "The task is complete.")

            XCTAssertEqual(payload?.agentID, "storm")
            XCTAssertEqual(payload?.kind, kind)
            XCTAssertEqual(payload?.taskID, "task-1")
            XCTAssertEqual(payload?.title, "Storm finished a task")
        }

        let withoutTask = NativePushPayload.parse(
            userInfo: ["agent_id": "storm", "event_kind": "finished"],
            title: "Storm finished a task",
            body: "The task is complete.")
        XCTAssertNil(withoutTask?.taskID)
    }

    func testPayloadRejectsMissingRequiredFieldsAndUnknownKinds() {
        XCTAssertNil(NativePushPayload.parse(
            userInfo: ["event_kind": "finished"],
            title: "Update",
            body: ""))
        XCTAssertNil(NativePushPayload.parse(
            userInfo: ["agent_id": "storm"],
            title: "Update",
            body: ""))
        XCTAssertNil(NativePushPayload.parse(
            userInfo: ["agent_id": "storm", "event_kind": "unknown"],
            title: "Update",
            body: ""))
        XCTAssertNil(NativePushPayload.parse(
            userInfo: ["agent_id": " ", "event_kind": "finished"],
            title: "Update",
            body: ""))
    }

    func testTapUsesAgentWhenTaskLinkIsMissingAndKeepsDemoSafe() {
        let payload = NativePushPayload(
            agentID: "storm",
            kind: .finished,
            taskID: nil,
            title: "Storm finished a task",
            body: "The task is complete.")
        let destination = NativePushTapDestination(payload: payload)

        XCTAssertEqual(destination.agentID, "storm")
        XCTAssertEqual(
            NativePushTapRoute.resolve(
                taskID: destination.taskID,
                agentID: destination.agentID,
                isDemo: false),
            .agent("storm"))
        XCTAssertEqual(
            NativePushTapRoute.resolve(taskID: "task-1", agentID: "storm", isDemo: false),
            .task("task-1"))
        XCTAssertEqual(
            NativePushTapRoute.resolve(taskID: nil, agentID: "storm", isDemo: true),
            .demo)
        XCTAssertEqual(
            NativePushTapRoute.resolve(taskID: nil, agentID: nil, isDemo: false),
            .noLink)
    }

    func testUnknownAgentPayloadUsesBundledFallbackPicture() throws {
        let payload = try XCTUnwrap(NativePushPayload.parse(
            userInfo: ["agent_id": "new-agent", "event_kind": "finished", "task_id": "task-1"],
            title: "An agent finished a task",
            body: "The task is complete."))
        XCTAssertEqual(payload.agentID, "new-agent")
        XCTAssertEqual(NativeAgentPictureCatalog.assetName(forAgentID: "thor"), "agent-thor")
        XCTAssertEqual(NativeAgentPictureCatalog.assetName(forAgentID: "new-agent"), "agent-fallback")
        XCTAssertEqual(NativeAgentPictureCatalog.assetName(forAgentID: ""), "agent-fallback")
        XCTAssertEqual(
            NativeAgentPictureCatalog.knownAgentIDs,
            Set(AgentRoster.profiles.map(\.callsign)))

        let bundle = Bundle(for: NativePushNotificationsTests.self)
        for agentID in NativeAgentPictureCatalog.knownAgentIDs {
            let picture = try XCTUnwrap(
                NativeAgentPictureCatalog.pictureURL(forAgentID: agentID, in: bundle))
            XCTAssertEqual(picture.lastPathComponent, "agent-\(agentID).png")
        }
        let fallback = try XCTUnwrap(
            NativeAgentPictureCatalog.pictureURL(forAgentID: payload.agentID, in: bundle))
        XCTAssertEqual(fallback.lastPathComponent, "agent-fallback.png")
    }

    func testPermissionAndRegistrationLabelsStayHonest() {
        XCTAssertEqual(
            NativePushPermissionState(authorizationStatus: .notDetermined),
            .notAsked)
        XCTAssertEqual(
            NativePushPermissionState(authorizationStatus: .authorized),
            .allowed)
        XCTAssertEqual(
            NativePushPermissionState(authorizationStatus: .denied),
            .off)

        XCTAssertEqual(NativePushRegistrationState.demo.label, "Demo never sends notifications.")
        XCTAssertEqual(
            NativePushRegistrationState.unsupported.label,
            "This connection can’t send notifications yet.")
        XCTAssertEqual(
            NativePushRegistrationState.registered.label,
            "Notifications are on for this connection.")
        XCTAssertEqual(
            NativePushRegistrationState.waitingForSender.label,
            "This device is ready. The computer isn’t set up to send notifications yet.")
        XCTAssertEqual(
            NativePushRegistrationState.needsDevicePermission.label,
            "Allow notifications on this device first.")
    }
}
