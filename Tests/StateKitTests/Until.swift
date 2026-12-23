import Testing

/// Waits up to a second for a background task to make the condition true.
@MainActor func until(_ condition: () -> Bool) async throws {
    for _ in 0..<100 where !condition() {
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(condition())
}
