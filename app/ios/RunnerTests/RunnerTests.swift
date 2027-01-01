import Foundation
import Testing
@testable import Runner

struct RunnerTests {
  @Test func speechResumesOnceForAnApprovedSystemPause() {
    var interruption = SpeechInterruption.idle
    #expect(!interruption.ended(shouldResume: true))
    interruption = .pausing
    #expect(!interruption.changed(phase: "paused"))
    #expect(interruption.ended(shouldResume: true))
    #expect(!interruption.ended(shouldResume: true))

    // The platform can finish a short interruption before Flutter confirms pause.
    interruption = .pausing
    #expect(!interruption.ended(shouldResume: true))
    #expect(interruption.changed(phase: "paused"))
    #expect(!interruption.changed(phase: "paused"))
  }

  @Test func speechDoesNotResumeAfterDismissalOrReplacement() {
    for phase in ["idle", "failed", "preparing", "speaking", "paused"] {
      var interruption = SpeechInterruption.pausing
      #expect(!interruption.changed(phase: "paused"))
      #expect(!interruption.changed(phase: phase))
      #expect(!interruption.ended(shouldResume: true))
    }
    var denied = SpeechInterruption.pausing
    #expect(!denied.ended(shouldResume: false))
    #expect(!denied.changed(phase: "paused"))
    #expect(!denied.ended(shouldResume: true))
    var stopped = SpeechInterruption.pausing
    #expect(!stopped.ended(shouldResume: true))
    #expect(!stopped.changed(phase: "idle"))
    #expect(!stopped.changed(phase: "paused"))
  }

  @Test func allowsHttpAndHttpsOriginsWhileBlockingInvalidSchemesAndCredentials() throws {
    let approved = try #require(URL(string: "https://library.example/reader"))
    for allowed in ["https://library.example:443/page", "http://library.example/page",
                    "https://library.example:8443/page", "https://api.library.example/",
                    "http://127.0.0.1:8080/page"] {
      #expect(SessionView.allows(URL(string: allowed), approved: approved))
    }
    for blocked in ["https://a@library.example/", "file:///etc/hosts", "javascript:alert(1)"] {
      #expect(!SessionView.allows(URL(string: blocked), approved: approved))
    }
  }

  @Test func renderedCaptureMatchesOnlyTheRequestedDocument() throws {
    let root = try #require(URL(string: "https://library.example:443"))
    let canonical = try #require(URL(string: "https://library.example/"))
    #expect(SessionView.requestedPage(canonical, approved: root))
    #expect(!SessionView.requestedPage(canonical, approved: nil))
    let selected = try #require(URL(string: "https://library.example/a%2Fb?id=1%262"))
    #expect(SessionView.requestedPage(selected, approved: selected))
    for different in ["https://library.example/a/b?id=1%262", "https://library.example/a%2Fb?id=1&2",
                      "https://library.example/a%2Fb?id=2", "https://library.example/a%2Fb?id=1%262#login",
                      "https://other.example/a%2Fb?id=1%262", "https://library.example:8443/a%2Fb?id=1%262",
                      "http://library.example/a%2Fb?id=1%262", "https://library.example/login"] {
      let other = try #require(URL(string: different))
      #expect(!SessionView.requestedPage(other, approved: selected))
    }
  }

  @Test func exportsOnlyApplicableCookiesWithoutWideningHostScope() throws {
    let current = try #require(URL(string: "https://library.example/page/1"))
    func cookie(_ name: String, domain: String, path: String) throws -> HTTPCookie {
      try #require(HTTPCookie(properties: [
        .name: name, .value: "sample", .secure: "TRUE", .domain: domain, .path: path
      ]))
    }
    let cookies = try [
      cookie("visible", domain: "library.example", path: "/page"),
      cookie("sibling", domain: "api.library.example", path: "/"),
      cookie("mismatch", domain: "library.example", path: "/pag"),
    ]
    let result = try #require(SessionView.applicable(cookies, to: current))
    #expect(result.count == 1)
    #expect(result.first?["name"] as? String == "visible")
    #expect(result.first?["domain"] as? String == "library.example")
  }

  @Test func cookieOverflowIsDistinctFromAnEmptyStore() throws {
    let page = try #require(URL(string: "https://library.example/"))
    let cookies = try (0...128).map { index in
      try #require(HTTPCookie(properties: [
        .name: "item-\(index)", .value: "sample", .domain: "library.example", .path: "/"
      ]))
    }
    #expect(SessionView.applicable([], to: page)?.count == 0)
    #expect(SessionView.applicable(Array(cookies.prefix(128)), to: page)?.count == 128)
    #expect(SessionView.applicable(cookies, to: page) == nil)
  }
}
