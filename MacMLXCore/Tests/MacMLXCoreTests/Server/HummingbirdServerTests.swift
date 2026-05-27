import Foundation
import Testing
@_spi(Tests) @testable import MacMLXCore

// MARK: - HummingbirdServer Tests
//
// Each test starts a server on a unique high port to avoid interference
// when run in parallel. Servers are stopped with `await server.stop()` at
// the end of each test (not fire-and-forget defer) so ports are released
// before the test returns.
//
// Port assignments (19_000 range, spaced by 10 to allow port-retry headroom):
//   healthEndpointReturnsOk             : 19_000
//   modelsEndpointEmptyWhenNoModelLoaded: 19_010
//   modelsEndpointListsLoadedModel      : 19_020
//   chatCompletionsNonStreaming         : 19_030
//   portRetrySucceedsWhenPreferredBusy  : 19_100

@Suite("HummingbirdServer")
struct HummingbirdServerTests {

    // MARK: Helpers

    private func makeServer() -> HummingbirdServer {
        HummingbirdServer(engine: StubInferenceEngine(engineID: .mlxSwift))
    }

    private func get(_ url: URL) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await URLSession.shared.data(from: url)
        let http = try #require(response as? HTTPURLResponse)
        return (data, http)
    }

    private func post(_ url: URL, body: some Encodable) async throws -> (Data, HTTPURLResponse) {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(body)
        let (data, response) = try await URLSession.shared.data(for: req)
        let http = try #require(response as? HTTPURLResponse)
        return (data, http)
    }

    private func postRaw(_ url: URL, jsonObject: Any) async throws -> (Data, HTTPURLResponse) {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: jsonObject)
        let (data, response) = try await URLSession.shared.data(for: req)
        let http = try #require(response as? HTTPURLResponse)
        return (data, http)
    }

    // MARK: Tests

    @Test
    func healthEndpointReturnsOk() async throws {
        let server = makeServer()
        let port = try await server.start(preferredPort: 19_000)

        let url = URL(string: "http://127.0.0.1:\(port)/health")!
        let (data, response) = try await get(url)

        await server.stop()

        #expect(response.statusCode == 200)
        let json = try #require(
            try JSONSerialization.jsonObject(with: data) as? [String: String]
        )
        #expect(json["status"] == "ok")
    }

    @Test
    func modelsEndpointEmptyWhenNoModelLoaded() async throws {
        let server = makeServer()
        let port = try await server.start(preferredPort: 19_010)

        let url = URL(string: "http://127.0.0.1:\(port)/v1/models")!
        let (data, response) = try await get(url)

        await server.stop()

        #expect(response.statusCode == 200)
        let json = try #require(
            try JSONSerialization.jsonObject(with: data) as? [String: Any]
        )
        #expect(json["object"] as? String == "list")
        let dataArray = try #require(json["data"] as? [[String: String]])
        #expect(dataArray.isEmpty)
    }

    @Test
    func modelsEndpointListsLoadedModel() async throws {
        let engine = StubInferenceEngine(engineID: .mlxSwift)
        let model = LocalModel(
            id: "test-model",
            displayName: "Test Model",
            directory: URL(filePath: "/tmp"),
            sizeBytes: 0,
            format: .mlx,
            quantization: nil,
            parameterCount: nil,
            architecture: nil
        )
        try await engine.load(model)

        let server = HummingbirdServer(engine: engine)
        let port = try await server.start(preferredPort: 19_020)

        let url = URL(string: "http://127.0.0.1:\(port)/v1/models")!
        let (data, response) = try await get(url)

        await server.stop()

        #expect(response.statusCode == 200)
        let json = try #require(
            try JSONSerialization.jsonObject(with: data) as? [String: Any]
        )
        let dataArray = try #require(json["data"] as? [[String: Any]])
        #expect(dataArray.count == 1)
        #expect(dataArray[0]["id"] as? String == "test-model")
    }

    @Test
    func chatCompletionsNonStreaming() async throws {
        let engine = StubInferenceEngine(engineID: .mlxSwift)
        let model = LocalModel(
            id: "stub-model",
            displayName: "Stub",
            directory: URL(filePath: "/tmp"),
            sizeBytes: 0,
            format: .mlx,
            quantization: nil,
            parameterCount: nil,
            architecture: nil
        )
        try await engine.load(model)

        let server = HummingbirdServer(engine: engine)
        let port = try await server.start(preferredPort: 19_030)

        let url = URL(string: "http://127.0.0.1:\(port)/v1/chat/completions")!
        let body: [String: Any] = [
            "model": "stub-model",
            "messages": [["role": "user", "content": "Hello"]],
            "stream": false,
        ]
        let (data, response) = try await postRaw(url, jsonObject: body)

        await server.stop()

        #expect(response.statusCode == 200)
        let json = try #require(
            try JSONSerialization.jsonObject(with: data) as? [String: Any]
        )
        #expect(json["object"] as? String == "chat.completion")
        let choices = try #require(json["choices"] as? [[String: Any]])
        #expect(choices.count == 1)
        let message = try #require(choices[0]["message"] as? [String: String])
        let content = try #require(message["content"])
        // StubInferenceEngine yields "stub-" + "response"
        #expect(content == "stub-response")
    }

    // MARK: - Cold-swap (v0.3.3)
    //
    // Port assignments for these tests:
    //   coldSwapLoadsResolvedModel           : 19_200
    //   coldSwapReturns404WhenModelMissing   : 19_210

    /// Helper — build a LocalModel backed by a throwaway path.
    private func fixtureModel(id: String) -> LocalModel {
        LocalModel(
            id: id, displayName: id,
            directory: URL(filePath: "/tmp/\(id)"),
            sizeBytes: 0, format: .mlx,
            quantization: nil, parameterCount: nil, architecture: nil
        )
    }

    @Test
    func coldSwapLoadsResolvedModel() async throws {
        // Engine starts with no model loaded. Resolver knows about "other-model"
        // and can produce a LocalModel for it. A chat request naming
        // "other-model" should trigger a load and succeed.
        let engine = StubInferenceEngine(engineID: .mlxSwift)
        let resolver: HummingbirdServer.ModelResolver = { [fixtureModel] id in
            id == "other-model" ? fixtureModel("other-model") : nil
        }
        let server = HummingbirdServer(engine: engine, modelResolver: resolver)
        let port = try await server.start(preferredPort: 19_200)

        let url = URL(string: "http://127.0.0.1:\(port)/v1/chat/completions")!
        let body: [String: Any] = [
            "model": "other-model",
            "messages": [["role": "user", "content": "Hi"]],
            "stream": false,
        ]
        let (data, response) = try await postRaw(url, jsonObject: body)
        let loaded = await engine.loadedModel?.id

        await server.stop()

        #expect(response.statusCode == 200)
        #expect(loaded == "other-model", "engine should have loaded the resolver's model")
        let json = try #require(
            try JSONSerialization.jsonObject(with: data) as? [String: Any]
        )
        #expect(json["object"] as? String == "chat.completion")
    }

    @Test
    func coldSwapReturns404WhenModelMissing() async throws {
        // Engine starts with no model loaded. Resolver always returns nil
        // (simulates a typo or not-downloaded model). Chat request should
        // come back as OpenAI-style 404 `model_not_found`.
        let engine = StubInferenceEngine(engineID: .mlxSwift)
        let resolver: HummingbirdServer.ModelResolver = { _ in nil }
        let server = HummingbirdServer(engine: engine, modelResolver: resolver)
        let port = try await server.start(preferredPort: 19_210)

        let url = URL(string: "http://127.0.0.1:\(port)/v1/chat/completions")!
        let body: [String: Any] = [
            "model": "never-existed",
            "messages": [["role": "user", "content": "Hi"]],
            "stream": false,
        ]
        let (data, response) = try await postRaw(url, jsonObject: body)

        await server.stop()

        #expect(response.statusCode == 404)
        let json = try #require(
            try JSONSerialization.jsonObject(with: data) as? [String: Any]
        )
        let err = try #require(json["error"] as? [String: Any])
        #expect(err["code"] as? String == "model_not_found")
    }

    // MARK: - B-029 watchdog + lock-release coverage
    //
    // Port assignments:
    //   stalledStreamReturns500WithinWatchdog       : 19_300
    //   lockReleasesAfterWatchdog                   : 19_310

    /// Build a `LocalModel` for the test engine to "have loaded" so
    /// the chat handler doesn't try to cold-swap. The engine is a
    /// stub — directory contents are not inspected.
    private func loadedTestModel(into engine: any InferenceEngine, id: String = "test-model") async throws {
        let model = LocalModel(
            id: id, displayName: id,
            directory: URL(filePath: "/tmp/\(id)"),
            sizeBytes: 0, format: .mlx,
            quantization: nil, parameterCount: nil, architecture: nil
        )
        try await engine.load(model)
    }

    /// B-029 fix #3 — when the upstream stream never yields a chunk,
    /// the watchdog throws `EngineError.stalled`, the server's catch
    /// path emits an `engine_error` 500, and the response returns
    /// well before any client-side timeout.
    @Test
    func stalledStreamReturns500WithinWatchdog() async throws {
        let engine = HangingInferenceEngine()
        try await loadedTestModel(into: engine, id: "hanging-model")

        let server = HummingbirdServer(engine: engine)
        // Test override: 250ms watchdog so the test runs quickly.
        await server.setStreamWatchdogTimeout(.milliseconds(250))

        let port = try await server.start(preferredPort: 19_300)

        let url = URL(string: "http://127.0.0.1:\(port)/v1/chat/completions")!
        let body: [String: Any] = [
            "model": "hanging-model",
            "messages": [["role": "user", "content": "Hello"]],
            "stream": false,
        ]

        let start = ContinuousClock.now
        let (data, response) = try await postRaw(url, jsonObject: body)
        let elapsed = ContinuousClock.now - start

        await server.stop()

        #expect(response.statusCode == 500)
        // Should have come back in well under a few seconds — the
        // 250ms watchdog plus HTTP overhead. 5s upper bound leaves
        // generous CI headroom while still being unmistakeably
        // distinct from "client hung for the full default timeout".
        #expect(elapsed < .seconds(5), "stalled request did not return within watchdog window")

        let json = try #require(
            try JSONSerialization.jsonObject(with: data) as? [String: Any]
        )
        let err = try #require(json["error"] as? [String: Any])
        let message = try #require(err["message"] as? String)
        // EngineError.stalled.errorDescription is the only producer
        // of this substring in the codebase.
        #expect(message.contains("stalled"), "error message should mention stall, got: \(message)")
    }

    /// B-029 — after a stalled request fires the watchdog and the
    /// FIFO lock releases via the handler's `defer { Task { … } }`,
    /// a subsequent request must successfully acquire the lock and
    /// proceed. Uses `SwitchableInferenceEngine` so the second call
    /// returns a normal short response.
    @Test
    func lockReleasesAfterWatchdog() async throws {
        let engine = SwitchableInferenceEngine()
        try await loadedTestModel(into: engine, id: "switchable-model")

        let server = HummingbirdServer(engine: engine)
        await server.setStreamWatchdogTimeout(.milliseconds(150))

        let port = try await server.start(preferredPort: 19_310)
        let url = URL(string: "http://127.0.0.1:\(port)/v1/chat/completions")!
        let body: [String: Any] = [
            "model": "switchable-model",
            "messages": [["role": "user", "content": "Hi"]],
            "stream": false,
        ]

        // First request: hangs, watchdog fires → 500.
        let (_, first) = try await postRaw(url, jsonObject: body)
        #expect(first.statusCode == 500)

        // Second request: must succeed. If the lock weren't released
        // after the watchdog, this would timeout.
        let (data2, second) = try await postRaw(url, jsonObject: body)

        await server.stop()

        #expect(second.statusCode == 200, "second request should succeed after lock release")
        let json = try #require(
            try JSONSerialization.jsonObject(with: data2) as? [String: Any]
        )
        let choices = try #require(json["choices"] as? [[String: Any]])
        let message = try #require(choices.first?["message"] as? [String: String])
        #expect(message["content"] == "recovered", "second request should see the post-stall stream content")

        let observed = await engine.observedCalls
        #expect(observed == 2, "engine should have been invoked twice")
    }

    /// B-029 fix #1 — when the lock is held by a stuck generation and
    /// the acquire-timeout fires, the queued request gets back a 503
    /// Service Unavailable with `server_busy` rather than hanging
    /// forever. Uses a hanging engine to deliberately starve the
    /// lock-holder, plus a very short acquire timeout so the test
    /// exercises the 503 path quickly.
    @Test
    func acquireTimeoutReturns503WhenLockHeld() async throws {
        let engine = HangingInferenceEngine()
        try await loadedTestModel(into: engine, id: "hanging-model")

        let server = HummingbirdServer(engine: engine)
        // Watchdog longer than the acquire-timeout so the first
        // request holds the lock for the full duration the second
        // request is waiting. 1.5s vs 200ms gives us comfortable
        // ordering with no risk of the first request's watchdog
        // firing before the second times out.
        await server.setStreamWatchdogTimeout(.milliseconds(1_500))
        await server.setAcquireLockTimeout(.milliseconds(200))

        let port = try await server.start(preferredPort: 19_320)
        let url = URL(string: "http://127.0.0.1:\(port)/v1/chat/completions")!
        let body: [String: Any] = [
            "model": "hanging-model",
            "messages": [["role": "user", "content": "Hi"]],
            "stream": false,
        ]

        // Kick off the first request — it'll hold the lock for the
        // full 30s watchdog. We don't wait for it. We construct the
        // URLRequest inline so the spawned Task captures only
        // Sendable values (no `self`).
        let firstRequest: URLRequest = {
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
            return req
        }()
        let firstTask = Task {
            _ = try? await URLSession.shared.data(for: firstRequest)
        }

        // Give the first request a moment to acquire the lock. 250ms
        // (rather than a tighter value) keeps the ordering reliable
        // on a contended CI runner. The watchdog is set to 1.5s
        // below so the first request comfortably outlasts this lead.
        try await Task.sleep(for: .milliseconds(250))

        // Second request — should hit the acquire-timeout and 503.
        let start = ContinuousClock.now
        let (data, second) = try await postRaw(url, jsonObject: body)
        let elapsed = ContinuousClock.now - start

        firstTask.cancel()
        await server.stop()

        #expect(second.statusCode == 503, "queued request past lock timeout should 503")
        #expect(elapsed < .seconds(2), "should return well before the watchdog window")

        let json = try #require(
            try JSONSerialization.jsonObject(with: data) as? [String: Any]
        )
        let err = try #require(json["error"] as? [String: Any])
        #expect(err["code"] as? String == "server_busy")
    }

    @Test
    func portRetrySucceedsWhenPreferredPortBusy() async throws {
        // Occupy 19_100.
        let blocker = HummingbirdServer(engine: StubInferenceEngine(engineID: .mlxSwift))
        let occupiedPort = try await blocker.start(preferredPort: 19_100)

        // Start a second server at the same port — it should land on 19_101..19_120.
        let server2 = HummingbirdServer(engine: StubInferenceEngine(engineID: .mlxSwift))
        let actualPort = try await server2.start(preferredPort: occupiedPort)

        // Verify the second server actually serves requests.
        let url = URL(string: "http://127.0.0.1:\(actualPort)/health")!
        let (_, healthResponse) = try await get(url)

        // Stop both servers before assertions to ensure cleanup.
        await server2.stop()
        await blocker.stop()

        #expect(actualPort != occupiedPort)
        #expect(actualPort > occupiedPort)
        #expect(actualPort <= occupiedPort + 20)
        #expect(healthResponse.statusCode == 200)
    }
}
