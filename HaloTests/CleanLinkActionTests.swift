import Testing
@testable import Halo

@MainActor
@Suite("Clean copied link (F-067)")
struct CleanLinkActionTests {
    @Test("Removes tracking and keeps everything else")
    func cleans() {
        #expect(CleanLinkAction.clean("https://a.com/p?id=1%262&utm_source=x&fbclid=y#top") == "https://a.com/p?id=1%262#top")
        #expect(CleanLinkAction.clean("https://youtu.be/abc?si=123") == "https://youtu.be/abc")
        #expect(CleanLinkAction.clean("https://a.com/?si=keep") == "https://a.com/?si=keep")
    }

    @Test("Ignores text that is not a web link")
    func notALink() {
        #expect(CleanLinkAction.clean("hello") == nil)
        #expect(CleanLinkAction.clean("mailto:a@b.com") == nil)
    }
}
