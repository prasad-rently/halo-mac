import Foundation
import Testing
@testable import Halo

@MainActor
@Suite("Jira ticket actions (F-064)")
struct JiraTicketActionTests {
    @Test("Finds a ticket key inside other text")
    func key() {
        #expect(JiraTicketAction.ticketKey(in: "see RNT2-48, please") == "RNT2-48")
        #expect(JiraTicketAction.ticketKey(in: "utf-8 and A-1") == nil)
    }

    @Test("Builds links only for https sites")
    func urls() {
        let base = JiraTicketAction.baseURL(from: " acme.atlassian.net/ ")!
        #expect(JiraTicketAction.ticketURL(base: base, key: "AB-1").absoluteString == "https://acme.atlassian.net/browse/AB-1")
        #expect(JiraTicketAction.baseURL(from: "http://acme.atlassian.net") == nil)
        #expect(JiraTicketAction.baseURL(from: "file:///etc/passwd") == nil)
        #expect(JiraTicketAction.myTicketsURL(base: base).absoluteString.contains("currentUser"))
    }
}
