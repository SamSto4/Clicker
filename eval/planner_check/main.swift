// Offline checks for the link to Ezra's Planner (EzraCore/EzraPlannerAPI.swift and
// EzraPlannerClient.swift). No network: every request is answered in-process by a stub URLProtocol.
//
//   cd <the Clicker repo>
//   swiftc -O -o /tmp/planner_check eval/planner_check/main.swift leanring-buddy/EzraCore/*.swift \
//     leanring-buddy/EzraPlannerClient.swift && /tmp/planner_check
//
// Exit code 0 when every check passes.

import Foundation

var passed = 0
var failures: [String] = []
func check(_ name: String, _ condition: Bool, _ detail: @autoclosure () -> String = "") {
    if condition { passed += 1 } else { failures.append(name + (detail().isEmpty ? "" : " — " + detail())) }
}

// MARK: - Which words are a plan

func planText(_ transcript: String) -> String? { EzraPlanIntent.match(transcript: transcript)?.planText }
func form(_ transcript: String) -> EzraPlanIntentMatch.Form? { EzraPlanIntent.match(transcript: transcript)?.form }

let positives: [(String, String, EzraPlanIntentMatch.Form)] = [
    ("remind me dentist Tuesday 4pm", "remind me dentist Tuesday 4pm", .remindMe),
    ("Remind me I have the dentist on Tuesday at 4.", "Remind me I have the dentist on Tuesday at 4", .remindMe),
    ("ezra, remind me to call Mom tomorrow", "remind me to call Mom tomorrow", .remindMe),
    ("hey ezra remind me to buy protein powder", "remind me to buy protein powder", .remindMe),
    ("please remind me about the Dentist on friday", "remind me about the Dentist on friday", .remindMe),
    ("add gym tomorrow at 6:30pm to my planner", "gym tomorrow at 6:30pm", .addToPlanner),
    ("Put the Dentist on Tuesday at 4 on my calendar.", "the Dentist on Tuesday at 4", .addToPlanner),
    ("ezra, add karate on tuesday 4:30-6pm to my schedule", "karate on tuesday 4:30-6pm", .addToPlanner),
    ("I have the dentist on Tuesday at 4", "the dentist on Tuesday at 4", .iHave),
    ("i've got karate tomorrow at 5pm", "karate tomorrow at 5pm", .iHave),
    ("I have  two  spaces  dinner tonight", "two  spaces  dinner tonight", .iHave),
]
for (transcript, expected, expectedForm) in positives {
    check("plan: \(transcript)", planText(transcript) == expected, "got \(planText(transcript) ?? "nil")")
    check("form: \(transcript)", form(transcript) == expectedForm)
}

let negatives = [
    "ezra, add a week view to my planner",        // coding work for the agents, no day or time
    "add a dark mode toggle to the calendar",       // the same
    "i have an error on line 4",
    "I have a question about tomorrow at 4",
    "i have to leave at 5pm",
    "remind me how to undo in xcode",
    "remind me what i said yesterday",
    "remind me in 10 minutes to check the oven",    // a timer
    "remind me in an hour to stretch",
    "remind me to call mom and book a table",       // two requests
    "remind me to call mom if it rains",
    "remind me about it",
    "remind me",
    "what's on my calendar tomorrow?",
    "open my calendar",
    "set a timer for 10 minutes",
    "ezra, build a planner page",
    "remind me to call mom tomorrow?",
    "remind me to call mom\nand book a table",
]
for transcript in negatives {
    check("not a plan: \(transcript)", EzraPlanIntent.match(transcript: transcript) == nil, "got \(planText(transcript) ?? "")")
}

// MARK: - When Ezra is not running (Sam's decision of 30 Nov 2026)

func decision(_ transcript: String, _ running: Bool?) -> EzraPlannerOfflineDecision? {
    EzraPlanIntent.match(transcript: transcript).map { EzraPlannerOfflineDecision.decide(planMatch: $0, isEzraRunning: running) }
}
check("running: send", decision("remind me dentist Tuesday 4pm", true) == .sendToPlanner)
check("not read yet: try the add", decision("remind me dentist Tuesday 4pm", nil) == .sendToPlanner)
check("off + time: say so", decision("remind me dentist Tuesday 4pm", false) == .sayEzraIsNotRunning)
check("off + day: say so", decision("add gym tomorrow at 6pm to my planner", false) == .sayEzraIsNotRunning)
check("off + i have: say so", decision("I have the dentist on Tuesday at 4", false) == .sayEzraIsNotRunning)
check("off + no day or time: model as before", decision("remind me to call mom", false) == .goOnToTheModel)
check("a timer is never a plan", decision("remind me in 10 minutes to check the oven", false) == nil)
check("a question is never a plan", decision("remind me how to undo in xcode", false) == nil)
check("the sentence", EzraPlannerWords.ezraIsNotRunningSentence == "Ezra isn't running, so I didn't save that. Open Ezra Studio and try again.")

// MARK: - Requests

let base = URL(string: "http://127.0.0.1:8765")!
let addRequest = EzraPlannerRequests.add(planText: "remind me dentist Tuesday 4pm")
check("add is POST /api/plan", addRequest.method == .post && addRequest.path == "/api/plan")
let addBody = (try? JSONSerialization.jsonObject(with: addRequest.jsonBody ?? Data())) as? [String: String]
check("add sends the words as they are, from clicker", addBody == ["text": "remind me dentist Tuesday 4pm", "source": "clicker"])
check("done is PATCH", EzraPlannerRequests.setDone(itemId: "plan_abc", done: true).method == .patch)
check("undo is DELETE", EzraPlannerRequests.remove(itemId: "plan_abc").method == .delete)
check("ids can't change the path", EzraPlannerRequests.remove(itemId: "../../tasks/x").path == "/api/plan/tasksx")
check("plan URL", EzraPlannerRequests.plan(startDay: "2026-12-01", days: 1).url(onBaseURL: base)?.absoluteString
      == "http://127.0.0.1:8765/api/plan?start=2026-12-01&days=1")
check("never off this Mac", addRequest.url(onBaseURL: URL(string: "http://example.com")!) == nil)

// MARK: - Answers (shaped like Ezra's real ones)

let savedJSON = """
{"item": {"id": "plan_1", "kind": "event", "title": "the dentist", "date": "2026-12-01", "start": "16:00:00",
          "end": null, "done": false, "source": "clicker", "note": "", "created_at": "x", "updated_at": "x"},
 "clashes": [{"first": {"id": "plan_1", "kind": "event", "title": "the dentist", "date": "2026-12-01",
              "start": "16:00:00", "end": null, "done": false, "source": "clicker"},
              "second": {"id": "plan_2", "kind": "event", "title": "karate", "date": "2026-12-01",
              "start": "16:30:00", "end": "18:00:00", "done": false, "source": "you"},
              "date": "2026-12-01", "start": "16:30:00", "end": "17:00:00", "assumed_end": ["plan_1"]}]}
"""
let saved = EzraPlannerDecoding.saved(from: Data(savedJSON.utf8))
check("saved decodes", saved?.item.title == "the dentist" && saved?.item.day == "2026-12-01" && saved?.clashes.count == 1)
check("title is kept exactly", EzraPlannerDecoding.item(from: ["id": "plan_9", "title": "Buy <b>milk</b>  ok"])?.title == "Buy <b>milk</b>  ok")

var calendar = Calendar(identifier: .gregorian)
calendar.timeZone = TimeZone(identifier: "Europe/Amsterdam")!
let monday = calendar.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: 9))!
if let saved {
    check("added notice", EzraPlannerWords.addedNotice(saved, today: monday, calendar: calendar) == "added: the dentist, tomorrow 16:00",
          EzraPlannerWords.addedNotice(saved, today: monday, calendar: calendar))
    check("clash notice", EzraPlannerWords.clashNotice(saved.clashes[0], aboutItemId: "plan_1") == "clashes with karate, 16:30–17:00")
    check("spoken", EzraPlannerWords.spokenSentence(saved) == "added to your planner. it clashes with karate.")
}
check("day words", EzraPlannerWords.dayWords("2026-12-04", today: monday, calendar: calendar) == "fri 4 dec",
      EzraPlannerWords.dayWords("2026-12-04", today: monday, calendar: calendar))

func item(_ id: String, _ day: String?, _ start: String?, done: Bool = false) -> EzraPlanItem {
    EzraPlanItem(id: id, kind: "event", title: id, day: day, start: start, end: nil, isDone: done, source: "you")
}
let todayItems = [item("past", "2026-11-30", "08:00:00"), item("later", "2026-11-30", "17:00:00"),
                  item("soon", "2026-11-30", "10:00:00"), item("done", "2026-11-30", "09:30:00", done: true),
                  item("untimed", "2026-11-30", nil), item("tomorrow", "2026-12-01", "09:15:00")]
check("next up today", EzraPlannerWords.nextUpToday(todayItems, now: monday, calendar: calendar)?.id == "soon")
check("next up line", EzraPlannerWords.nextUpLine(item("the dentist", "2026-11-30", "16:00:00")) == "next · 16:00 the dentist")

// MARK: - The client, against a stub (no network)

final class StubProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: ((URLRequest) -> Result<(Int, Data), URLError>)?
    nonisolated(unsafe) static var seen: [URLRequest] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var captured = request
        if captured.httpBody == nil, let stream = request.httpBodyStream {
            stream.open(); var data = Data(); var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable { let n = stream.read(&buffer, maxLength: 4096); if n <= 0 { break }; data.append(buffer, count: n) }
            stream.close(); captured.httpBody = data
        }
        Self.seen.append(captured)
        switch Self.handler?(captured) ?? .failure(URLError(.cannotConnectToHost)) {
        case .success(let (status, body)):
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        case .failure(let error):
            client?.urlProtocol(self, didFailWithError: error)
        }
    }
    override func stopLoading() {}
}

let configuration = URLSessionConfiguration.ephemeral
configuration.protocolClasses = [StubProtocol.self]
let client = EzraPlannerClient(baseURL: base, sessionConfiguration: configuration)

let done = DispatchSemaphore(value: 0)
Task {
    StubProtocol.handler = { _ in .success((201, Data(savedJSON.utf8))) }
    let added = await client.add(planText: "remind me dentist Tuesday 4pm")
    check("client add succeeds", (try? added.get())?.item.id == "plan_1")
    let sent = StubProtocol.seen.last
    check("client sends the header", sent?.value(forHTTPHeaderField: "x-ezra-client") == "ezra-mac-app")
    check("client posts to this Mac", sent?.url?.host == "127.0.0.1" && sent?.httpMethod == "POST")
    let sentBody = (try? JSONSerialization.jsonObject(with: sent?.httpBody ?? Data())) as? [String: String]
    check("client sends the raw words", sentBody?["text"] == "remind me dentist Tuesday 4pm", "\(String(describing: sentBody))")

    StubProtocol.handler = { _ in .success((400, Data(#"{"detail": "Couldn't find what this is about."}"#.utf8))) }
    let refused = await client.add(planText: "remind me tomorrow")
    check("400 is refused with Ezra's words", refused == .failure(.refused(statusCode: 400, detail: "Couldn't find what this is about.")))

    StubProtocol.handler = { _ in .failure(URLError(.cannotConnectToHost)) }
    check("no server is 'ezra is off'", await client.add(planText: "x") == .failure(.ezraIsOff))
    check("reads when off say so", await client.fetchToday(now: monday) == .failure(.ezraIsOff))

    StubProtocol.handler = { _ in .failure(URLError(.timedOut)) }
    check("a timeout is 'no answer' (may be saved)", await client.add(planText: "x") == .failure(.noAnswer))

    StubProtocol.handler = { _ in .success((200, Data("not json".utf8))) }
    check("garbage is unreadable", await client.add(planText: "x") == .failure(.unreadableAnswer))

    StubProtocol.handler = { request in
        request.httpMethod == "DELETE" ? .success((200, Data(#"{"removed": {"id": "plan_1", "title": "the dentist"}}"#.utf8)))
            : .success((500, Data()))
    }
    check("undo removes", (try? await client.remove(itemId: "plan_1").get())?.id == "plan_1")

    StubProtocol.handler = { _ in .success((200, Data(#"{"items": [], "clashes": []}"#.utf8))) }
    let today = await client.fetchToday(now: monday)
    check("today reads", (try? today.get()) == EzraPlanSnapshot(items: [], clashes: []))
    check("today asks for one day", StubProtocol.seen.last?.url?.query == "start=2026-11-30&days=1",
          StubProtocol.seen.last?.url?.query ?? "")

    let before = StubProtocol.seen.count
    let offMac = EzraPlannerClient(baseURL: URL(string: "http://192.168.1.5:8765")!, sessionConfiguration: configuration)
    check("never sends off this Mac", await offMac.add(planText: "x") == .failure(.ezraIsOff) && StubProtocol.seen.count == before)
    done.signal()
}
done.wait()

print("planner checks: \(passed) passed, \(failures.count) failed")
for failure in failures { print("  ✗ \(failure)") }
exit(failures.isEmpty ? 0 : 1)
