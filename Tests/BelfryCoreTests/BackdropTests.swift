import Foundation
import XCTest
@testable import BelfryCore

/// A community's own backdrop (UI-87, SPEC 19.81; server docs/branding.md §2): the GET answer,
/// the auto forms, the POST body, the host check, the errors.
final class BackdropTests: XCTestCase {
    let sha1 = String(repeating: "a", count: 64)
    let sha2 = String(repeating: "b", count: 64)
    let sha3 = String(repeating: "c", count: 64)
    let steward = String(repeating: "d", count: 64)

    func file(_ sha: String, _ type: String = "image/jpeg", host: String = "blossom.x.org") -> [String: Any] {
        ["url": "https://\(host)/\(sha).jpg", "sha256": sha, "type": type, "size": 812_345, "w": 2400, "h": 1500]
    }

    func form(_ sha: String, auto: Bool = false, from: String? = nil, veil: Double = 0, type: String = "image/jpeg", host: String = "blossom.x.org") -> [String: Any] {
        var f = file(sha, type, host: host)
        f["auto"] = auto
        if let from { f["from"] = from }
        f["veil"] = veil
        return f
    }

    /// The answer of board branding/backdrop-picture: one upload (light, wide), three made from it.
    var picture: [String: Any] {
        ["kind": "picture", "by": steward, "at": 1_765_900_000, "veil": 0.45,
         "light": ["wide": form(sha1), "tall": form(sha1, auto: true, from: "light.wide")],
         "dark": ["wide": form(sha1, auto: true, from: "light.wide", veil: 0.45), "tall": form(sha1, auto: true, from: "light.wide", veil: 0.45)],
         "fallback": NSNull(), "page": NSNull()]
    }

    func testPictureParses() throws {
        let b = try XCTUnwrap(Backdrop.parse(picture))
        XCTAssertEqual(b.kind, .picture)
        XCTAssertEqual(b.by, steward)
        XCTAssertEqual(b.at, 1_765_900_000)
        XCTAssertEqual(b.forms.count, 4)
        XCTAssertFalse(b.drawsBelfry)
        XCTAssertTrue(b.hasPicture)
        let lw = try XCTUnwrap(b.form(.lightWide))
        XCTAssertFalse(lw.auto); XCTAssertNil(lw.from); XCTAssertEqual(lw.veil, 0)
        XCTAssertEqual(lw.file.w, 2400); XCTAssertEqual(lw.file.h, 1500); XCTAssertEqual(lw.file.size, 812_345)
        let lt = try XCTUnwrap(b.form(dark: false, tall: true))
        XCTAssertTrue(lt.auto); XCTAssertEqual(lt.from, .lightWide); XCTAssertEqual(lt.veil, 0)
        let dt = try XCTUnwrap(b.form(.darkTall))
        XCTAssertTrue(dt.auto); XCTAssertEqual(dt.from, .lightWide); XCTAssertEqual(dt.veil, 0.45, accuracy: 0.0001)
        XCTAssertEqual(b.own, [.lightWide: lw.file])
        XCTAssertNil(b.fallback); XCTAssertNil(b.page)
    }

    func testDrawingAndNone() {
        XCTAssertEqual(Backdrop.parse(["kind": "drawing"])?.kind, .drawing)
        XCTAssertTrue(Backdrop.parse(["kind": "drawing"])!.drawsBelfry)
        let none = Backdrop.parse(["kind": "none", "by": steward, "at": 5])
        XCTAssertEqual(none?.kind, BackdropKind.none)
        XCTAssertEqual(none?.by, steward)
        XCTAssertFalse(none!.drawsBelfry)
        XCTAssertFalse(none!.hasPicture)
        XCTAssertNil(Backdrop.parse(nil))
        XCTAssertNil(Backdrop.parse("picture"))
        // an unknown kind: Belfry's drawing
        XCTAssertEqual(Backdrop.parse(["kind": "hologram"])?.kind, .drawing)
        // a key that isn't one is never kept
        XCTAssertNil(Backdrop.parse(["kind": "none", "by": "npub1xyz"])?.by)
    }

    /// Never half of one: a missing form, fallback or page, or a wrong type, reads as drawing.
    func testAMissingPartIsDrawing() {
        var p = picture
        p["dark"] = ["wide": form(sha1, auto: true, from: "light.wide", veil: 0.45)]
        XCTAssertEqual(Backdrop.parse(p)?.kind, .drawing)
        XCTAssertEqual(Backdrop.parse(p)?.by, steward)

        var bad = picture
        bad["light"] = ["wide": ["url": "http://blossom.x.org/a.jpg", "sha256": sha1, "type": "image/jpeg"], "tall": form(sha1, auto: true, from: "light.wide")]
        XCTAssertEqual(Backdrop.parse(bad)?.kind, .drawing)

        var wrongType = picture
        wrongType["kind"] = "video" // the forms are pictures: not a video
        XCTAssertEqual(Backdrop.parse(wrongType)?.kind, .drawing)

        // a video without its still
        let v: [String: Any] = [
            "kind": "video",
            "light": ["wide": form(sha2, type: "video/mp4"), "tall": form(sha2, auto: true, from: "light.wide", type: "video/mp4")],
            "dark": ["wide": form(sha2, auto: true, from: "light.wide", veil: 0.45, type: "video/mp4"),
                     "tall": form(sha2, auto: true, from: "light.wide", veil: 0.45, type: "video/mp4")],
        ]
        XCTAssertEqual(Backdrop.parse(v)?.kind, .drawing)
        var withStill = v
        withStill["fallback"] = file(sha3)
        let ok = Backdrop.parse(withStill)
        XCTAssertEqual(ok?.kind, .video)
        XCTAssertEqual(ok?.fallback?.sha256, sha3)
        XCTAssertTrue(ok!.form(.lightTall)!.isVideo)
    }

    func testLiveNeedsPageAndPicture() throws {
        var l = picture
        l["kind"] = "live"
        XCTAssertEqual(Backdrop.parse(l)?.kind, .drawing) // no fallback, no page
        l["fallback"] = file(sha1)
        XCTAssertEqual(Backdrop.parse(l)?.kind, .drawing) // no page
        l["page"] = ["url": "https://belfry.x.org/api/v1/backdrop/page/\(sha2).html", "sha256": sha2, "type": "text/html", "size": 4000, "name": "../../valley-live.html"]
        let b = try XCTUnwrap(Backdrop.parse(l))
        XCTAssertEqual(b.kind, .live)
        XCTAssertEqual(b.page?.name, "valley-live.html")
        XCTAssertEqual(BackdropWords.summary(b), "Live page · valley-live.html")
    }

    /// belfry.json `branding.backdrop` and GET /branding's `backdrop` read the same way.
    func testBrandingCarriesIt() {
        let c = BelfryConfig.from(domain: "x.org", document: ["branding": ["backdrop": picture]])
        XCTAssertNotNil(c.branding) // a backdrop alone is a branding
        XCTAssertEqual(c.branding?.backdrop?.kind, .picture)
        XCTAssertEqual(c.backdrop.kind, .picture)
        XCTAssertEqual(BelfryConfig.from(domain: "x.org", document: [:]).backdrop.kind, .drawing)
        // kept in the stored copy
        let data = try! JSONEncoder().encode(c)
        let back = try! JSONDecoder().decode(BelfryConfig.self, from: data)
        XCTAssertEqual(back.branding?.backdrop, c.branding?.backdrop)
        // an older stored copy without it still decodes
        let old = try! JSONDecoder().decode(Branding.self, from: Data(#"{"logo":"","cover":"","primary":"","secondary":"","description":"x"}"#.utf8))
        XCTAssertNil(old.backdrop)
    }

    /// Only the belfry's own names and Blossom are drawn from.
    func testHostCheck() {
        let c = BelfryConfig.defaults(domain: "x.org")
        XCTAssertTrue(c.isOwnURL("https://blossom.x.org/a.jpg"))
        XCTAssertTrue(c.isOwnURL("https://x.org/a.jpg"))
        XCTAssertTrue(c.isOwnURL("https://BELFRY.X.ORG/a.jpg"))
        XCTAssertFalse(c.isOwnURL("http://blossom.x.org/a.jpg"))
        XCTAssertFalse(c.isOwnURL("https://evil.org/a.jpg"))
        XCTAssertFalse(c.isOwnURL("https://x.org.evil.org/a.jpg"))
        XCTAssertFalse(c.isOwnURL("https://notx.org/a.jpg"))
        XCTAssertFalse(c.isOwnURL("https://user@x.org/a.jpg"))
        // a Blossom on another host named by belfry.json counts as its own
        var other = c
        other.blossom = "https://files.example.net"
        XCTAssertTrue(other.isOwnURL("https://files.example.net/a.jpg"))

        var p = picture
        p["dark"] = ["wide": form(sha1, auto: true, from: "light.wide", veil: 0.45),
                     "tall": form(sha1, auto: true, from: "light.wide", veil: 0.45, host: "cdn.elsewhere.com")]
        let cfg = BelfryConfig.from(domain: "x.org", document: ["branding": ["backdrop": p]])
        XCTAssertEqual(cfg.branding?.backdrop?.kind, .picture)
        XCTAssertEqual(cfg.backdrop.kind, .drawing) // one form elsewhere: none of it is drawn
        XCTAssertEqual(BelfryConfig.from(domain: "x.org", document: ["branding": ["backdrop": picture]]).backdrop.kind, .picture)
    }

    /// The server's rule for missing forms, used by the editor's tiles and Preview.
    func testFill() {
        let a = BackdropFile(url: "https://blossom.x.org/a.jpg", sha256: sha1, type: "image/jpeg")
        let d = BackdropFile(url: "https://blossom.x.org/d.jpg", sha256: sha2, type: "image/jpeg")
        let one = Backdrop.fill([.lightWide: a])
        XCTAssertEqual(one.count, 4)
        XCTAssertFalse(one[.lightWide]!.auto)
        XCTAssertEqual(one[.lightTall]!.from, .lightWide); XCTAssertEqual(one[.lightTall]!.veil, 0)
        XCTAssertEqual(one[.darkWide]!.veil, Backdrop.darkVeil)
        XCTAssertEqual(one[.darkTall]!.from, .lightWide)
        // board backdrop-picture-custom: dark tall of its own
        let two = Backdrop.fill([.lightWide: a, .darkTall: d])
        XCTAssertFalse(two[.darkTall]!.auto)
        XCTAssertEqual(two[.darkWide]!.from, .darkTall) // the same mode's other form first
        XCTAssertEqual(two[.darkWide]!.veil, 0)
        XCTAssertEqual(two[.lightTall]!.from, .lightWide)
        // a dark file used in light mode is never lightened
        let dark = Backdrop.fill([.darkWide: d])
        XCTAssertEqual(dark[.lightWide]!.from, .darkWide)
        XCTAssertEqual(dark[.lightWide]!.veil, 0)
        XCTAssertTrue(Backdrop.fill([:]).isEmpty)
    }

    func testSaveBody() throws {
        let body = Backdrop.saveBody(kind: .picture, own: [.lightWide: sha1, .darkTall: sha2], clientId: "c1")
        XCTAssertEqual(body["kind"] as? String, "picture")
        XCTAssertEqual(body["client_id"] as? String, "c1")
        let light = try XCTUnwrap(body["light"] as? [String: Any])
        XCTAssertEqual((light["wide"] as? [String: Any])?["sha256"] as? String, sha1)
        XCTAssertTrue(light["tall"] is NSNull)
        let dark = try XCTUnwrap(body["dark"] as? [String: Any])
        XCTAssertTrue(dark["wide"] is NSNull)
        XCTAssertEqual((dark["tall"] as? [String: Any])?["sha256"] as? String, sha2)
        XCTAssertNil(body["fallback"]); XCTAssertNil(body["page"])
        // it is JSON
        XCTAssertNoThrow(try JSONSerialization.data(withJSONObject: body))

        let live = Backdrop.saveBody(kind: .live, own: [:], fallback: sha3, page: sha2, pageName: "valley-live.html")
        XCTAssertEqual((live["fallback"] as? [String: Any])?["sha256"] as? String, sha3)
        XCTAssertEqual((live["page"] as? [String: Any])?["sha256"] as? String, sha2)
        XCTAssertEqual((live["page"] as? [String: Any])?["name"] as? String, "valley-live.html")
        XCTAssertNil(live["client_id"])

        let video = Backdrop.saveBody(kind: .video, own: [.lightWide: sha1], fallback: sha3)
        XCTAssertEqual((video["fallback"] as? [String: Any])?["sha256"] as? String, sha3)
        XCTAssertNil(video["page"])

        // drawing / none need nothing else
        let none = Backdrop.saveBody(kind: .none, own: [.lightWide: sha1])
        XCTAssertEqual(Set(none.keys), ["kind"])
        XCTAssertNoThrow(try JSONSerialization.data(withJSONObject: live))
    }

    func testMissing() {
        XCTAssertNil(Backdrop.missing(kind: .none, own: [:], fallback: nil, page: nil))
        XCTAssertNotNil(Backdrop.missing(kind: .picture, own: [:], fallback: nil, page: nil))
        XCTAssertNil(Backdrop.missing(kind: .picture, own: [.lightWide: sha1], fallback: nil, page: nil))
        XCTAssertNotNil(Backdrop.missing(kind: .video, own: [.lightWide: sha1], fallback: nil, page: nil))
        XCTAssertNil(Backdrop.missing(kind: .video, own: [.lightWide: sha1], fallback: sha3, page: nil))
        XCTAssertNotNil(Backdrop.missing(kind: .live, own: [:], fallback: sha3, page: nil))
        XCTAssertNil(Backdrop.missing(kind: .live, own: [:], fallback: sha3, page: sha2))
    }

    /// The server's errors are fixed sentences of the app, never its own text.
    func testErrorsMapToPlainWords() {
        func fail(_ status: Int, _ body: [String: Any]?) -> ApiError {
            BelfryAPI.fail(BelfryAPI.Answer(status: status, body: body), BackdropWords.errors, "The backdrop could not be saved just now.")
        }
        XCTAssertEqual(fail(403, ["error": "not_admin", "message": "nope"]).message, "Only stewards of the belfry can change its backdrop.")
        XCTAssertEqual(fail(409, ["error": "not_uploaded"]).message, BackdropWords.errors["not_uploaded"])
        XCTAssertEqual(fail(422, ["error": "unsafe_svg", "message": "<script> at line 3"]).message, BackdropWords.errors["unsafe_svg"])
        XCTAssertEqual(fail(422, ["error": "too_large"]).code, "too_large")
        XCTAssertEqual(fail(503, ["error": "blossom"]).message, BackdropWords.errors["blossom"])
        XCTAssertEqual(fail(500, nil).message, "The backdrop could not be saved just now.")
        XCTAssertEqual(fail(500, ["error": "something_new", "message": "raw server text"]).message, "The backdrop could not be saved just now.")
        for code in ["invalid", "invalid_json", "not_admin", "not_uploaded", "in_progress", "missing", "too_large", "wrong_type", "unsafe_svg", "unsafe_page", "blossom", "no_key"] {
            XCTAssertNotNil(BackdropWords.errors[code], code)
        }
    }

    func testWords() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        XCTAssertEqual(BackdropWords.uploaded(at: 1_765_886_400, name: "Sam Rivera", calendar: cal), "16 Dec · Sam Rivera")
        XCTAssertEqual(BackdropWords.uploaded(at: 1_765_886_400, name: nil, calendar: cal), "16 Dec")
        XCTAssertNil(BackdropWords.uploaded(at: nil, name: "Sam", calendar: cal))
        XCTAssertEqual(BackdropWords.uploadedBy(at: 1_765_886_400, name: "Sam Rivera", calendar: cal), "Uploaded 16 Dec by Sam Rivera")
        XCTAssertEqual(BackdropWords.duration(24.4), "0:24")
        XCTAssertEqual(BackdropWords.duration(30), "0:30")
        XCTAssertEqual(BackdropWords.summary(nil), "Belfry's drawing")
        XCTAssertEqual(BackdropWords.summary(Backdrop.parse(picture)), "Picture · light and dark")
        XCTAssertEqual(BackdropWords.summary(Backdrop(kind: .none)), "None")
        XCTAssertEqual(BackdropSlot.darkTall.words, "Dark · tall")
        XCTAssertEqual(BackdropSlot.lightTall.fillOrder, [.lightTall, .lightWide, .darkTall, .darkWide])
    }
}
