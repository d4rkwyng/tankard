import Testing

@MainActor
struct WaitUntilTests {
    /// A slow runner can use up the time in a few looks (PR 162's CI run).
    @Test func looksAgainAfterTheTimeIsUp() async {
        var looks = 0
        let held = await waitUntil(timeout: .zero) {
            looks += 1
            return looks == 5
        }
        #expect(held && looks == 5, "gave up after \(looks) looks")
    }

    @Test func aConditionThatNeverHoldsStillEnds() async {
        #expect(await waitUntil(timeout: .zero) { false } == false)
    }
}
