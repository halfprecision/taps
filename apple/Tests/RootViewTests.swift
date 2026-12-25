import Testing

struct PlaceholderTests {
    @Test func placeholderCopyIsPresent() {
        let message = "Connect to a Taps server to start chatting."
        #expect(!message.isEmpty)
    }
}
