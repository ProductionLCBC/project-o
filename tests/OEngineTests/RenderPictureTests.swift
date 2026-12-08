import XCTest
import CoreGraphics
import ImageIO
import OCore
import OFormats
@testable import OEngine

/// Spec 11 §3 — the `render` query's pictures, on the GPU: "`render` draws a
/// picture for an editor's canvas", "so that what an editor shows is what the
/// engine draws". Each subject, its size, and what a layout reports. The
/// thumbnail job's own drawing, asked directly (the queue and the API are
/// `RenderQueueTests` and `ApiRenderTests`).
final class RenderPictureTests: XCTestCase {
    typealias E = EngineFixtures
    typealias S = StageFixtures

    var metal: MetalBackend!
    var folder: URL!
    var library: Library!
    var machine: Machine!

    override func setUpWithError() throws {
        metal = try MetalHarness.backend()
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("oengine-render-\(UUID().uuidString)")
        library = try E.library()
        machine = try E.spikeMachine()
        // Preset 20: a body box across the top fifth, a `title` box across the bottom fifth and a body box at +1 in the middle.
        library.presets.append(S.preset(20, "Canvas", boxes: [
            S.body(0, y: 0.0, size: 0.2), S.body(0, y: 0.8, name: "title", size: 0.2), S.body(1, y: 0.4, size: 0.2),
        ]))
    }

    override func tearDown() {
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    func service() throws -> ThumbnailService {
        let log = EngineLog(category: "test-render")
        return try ThumbnailService(library: library, machine: machine, media: E.media, backend: metal,
                                    posters: ImagePosterProvider(backend: metal, media: E.media, log: log),
                                    variables: VariableProvider(settings: machine.settings, wallClock: HeadlessEngine.fixedWallClock),
                                    cacheFolder: folder, log: log)
    }

    func draw(_ service: ThumbnailService, _ subject: RenderSubject, width: Int = 480, geometry: MachineGeometry? = nil,
              file: StaticString = #filePath, line: UInt = #line) throws -> RenderDrawn {
        let job = RenderQueue.Job(connection: 1, id: .number(1), fileID: "1", request: RenderRequest(canvas: "test", width: width, subject: subject),
                                  library: library, machine: machine, geometry: geometry ?? MachineGeometry(library: library, machine: machine),
                                  answer: { _ in })
        switch service.draw(job) {
        case .success(let drawn): return drawn
        case .failure(let rejection):
            XCTFail("\(rejection.reason): \(rejection.message)", file: file, line: line)
            throw rejection
        }
    }

    /// A PNG's pixels as 8-bit RGBA rows, top row first.
    struct Picture {
        var width: Int
        var height: Int
        var bytes: [UInt8]

        init(_ png: Data) throws {
            let source = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil))
            let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
            width = image.width
            height = image.height
            bytes = [UInt8](repeating: 0, count: width * height * 4)
            let space = CGColorSpaceCreateDeviceRGB()
            let context = try XCTUnwrap(CGContext(data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }

        /// How many pixels of the band from `top` to `bottom` (fractions of the height) are lit.
        func lit(_ top: Double, _ bottom: Double) -> Int {
            var count = 0
            for y in Int(top * Double(height))..<Int(bottom * Double(height)) {
                for x in 0..<width {
                    let i = (y * width + x) * 4
                    if Int(bytes[i]) + Int(bytes[i + 1]) + Int(bytes[i + 2]) > 90 { count += 1 }
                }
            }
            return count
        }

        func differs(from other: Picture) -> Int {
            guard width == other.width, height == other.height else { return Int.max }
            var count = 0
            for i in stride(from: 0, to: bytes.count, by: 4) {
                let red = abs(Int(bytes[i]) - Int(other.bytes[i]))
                let green = abs(Int(bytes[i + 1]) - Int(other.bytes[i + 1]))
                let blue = abs(Int(bytes[i + 2]) - Int(other.bytes[i + 2]))
                if red > 2 || green > 2 || blue > 2 { count += 1 }
            }
            return count
        }
    }

    func textSample(_ body: String, next: [String] = [], list: List? = nil, cue: UUID? = nil) -> RenderSample {
        RenderSample(content: .text(fields: ["body": body]), next: next.map { .text(fields: ["body": $0]) }, list: list, cue: cue)
    }

    // MARK: - A cue

    /// "The cue's projected state on that stack, Spec 3 §7's cue view, as the thumbnail job draws it (Spec 4 §10)".
    func test_aCueIsThePictureItsThumbnailIsAtAnyWidthAndOnAnyStack() throws {
        let service = try service()
        let list = try XCTUnwrap(library.list(number: 42))
        let stack1 = try XCTUnwrap(machine.stack(1))
        let drawn = try draw(service, .cue(list: list, index: 1, stack: stack1))
        XCTAssertEqual(drawn.size, PixelSize(width: 480, height: 270))
        let picture = try Picture(drawn.png)
        XCTAssertEqual(picture.width, 480)
        XCTAssertEqual(picture.height, 270)
        // The thumbnail of the same cue, on the thumbnail stack at 480 wide, is the same picture.
        let thumbnail = try Picture(try Data(contentsOf: service.render(cue: 2, of: list).url))
        XCTAssertEqual(picture.differs(from: thumbnail), 0)
        XCTAssertGreaterThan(picture.lit(0, 1), 0, "it draws something")
        XCTAssertFalse(drawn.missing)

        // Twice as wide, in the same shape.
        let wide = try draw(service, .cue(list: list, index: 1, stack: stack1), width: 960)
        XCTAssertEqual(wide.size, PixelSize(width: 960, height: 540))
        XCTAssertEqual(try Picture(wide.png).width, 960)
        // Another stack is another picture.
        let stack2 = try XCTUnwrap(machine.stack(2))
        let other = try Picture(try draw(service, .cue(list: list, index: 1, stack: stack2)).png)
        XCTAssertGreaterThan(other.differs(from: picture), 0)
    }

    /// "The height follows the stack's size ... the size its stack pass and
    /// preview use at that moment ..., so a picture's shape is the screen's."
    /// Spec 11 §3 as corrected 2026-11-24 — "the channels `hide` lists by number draw nothing (§4's hidden rows; a
    /// number no channel has is ignored)".
    func test_aCuesHiddenChannelsDrawNothing() throws {
        let service = try service()
        let list = try XCTUnwrap(library.list(number: 42))
        let stack1 = try XCTUnwrap(machine.stack(1))
        let whole = try Picture(try draw(service, .cue(list: list, index: 1, stack: stack1)).png)
        // Cue 2 holds cue 1's background on channel 1 and writes its lyric on channel 2.
        let noLyric = try Picture(try draw(service, .cue(list: list, index: 1, stack: stack1, hide: [2])).png)
        XCTAssertGreaterThan(noLyric.differs(from: whole), 0, "the lyric is gone")
        let neither = try Picture(try draw(service, .cue(list: list, index: 1, stack: stack1, hide: [1, 2, 99])).png)
        XCTAssertEqual(neither.lit(0, 1), 0, "with both hidden nothing is drawn, and channel 99 is ignored")
        XCTAssertEqual(try Picture(try draw(service, .cue(list: list, index: 1, stack: stack1, hide: [99])).png).differs(from: whole), 0)
    }

    /// Spec 11 §3 as corrected 2026-12-06 (Area 24) — "a hidden channel's content is emptied and its slot draws as a
    /// muted one does (Spec 6 §2, §3), so its static boxes, a `[Time]` box among them, draw nothing either".
    func test_aHiddenChannelsStaticBoxesDrawNothing() throws {
        let service = try service()
        let list = try XCTUnwrap(library.list(number: 42))
        // The confidence stack: channel 2 through a body box and a +1 body box, channel 3 through the Clock preset's
        // static [Time] box, which draws whatever the channel holds (Spec 6 §3).
        let stack2 = try XCTUnwrap(machine.stack(2))
        XCTAssertTrue(stack2.slots.contains { $0.channel == 3 })
        let clockOnly = try Picture(try draw(service, .cue(list: list, index: 1, stack: stack2, hide: [2])).png)
        XCTAssertGreaterThan(clockOnly.lit(0, 1), 0, "with the words hidden, the clock still draws")
        let nothing = try Picture(try draw(service, .cue(list: list, index: 1, stack: stack2, hide: [2, 3])).png)
        XCTAssertEqual(nothing.lit(0, 1), 0, "with channel 3 hidden too, its [Time] box draws nothing")
    }

    /// The same rule in the states drawn and the pass made from them: a hidden channel holds nothing, nothing goes out
    /// from it mid-transition, and its slot is muted.
    func test_hidingAChannelEmptiesItsContentAndWhatGoesOutAndMutesItsSlot() throws {
        let service = try service()
        let list = try XCTUnwrap(library.list(number: 42))
        let roots = (library: service.library, machine: service.machine)
        var states = service.projectedStates(of: list, through: 1, roots: roots)
        // Channel 1 mid-transition: the background going out under itself.
        let media = try XCTUnwrap(states[1].channels[1]?.content.media)
        states[1].channels[1]?.outgoing = [OutgoingInstance(instance: media, endsAtFrame: 30)]
        let hidden = ThumbnailService.hiding([1, 99], in: states)
        XCTAssertEqual(hidden[1].channels[1]?.content, .empty)
        XCTAssertEqual(hidden[1].channels[1]?.outgoing, [], "neither side of a transition draws")
        XCTAssertEqual(hidden[1].channels[2], states[1].channels[2], "the other channels are as they were")
        XCTAssertNil(hidden[1].channels[99], "a number no channel has is ignored")
        let stack2 = try XCTUnwrap(machine.stack(2))
        let pass = service.stackPass(states: hidden, index: 1, roots: roots, list: list, stack: stack2, size: PixelSize(width: 480, height: 270),
                                     target: TextureHandle.none, hidden: [3])
        let clock = pass.boxes.filter { $0.channel == 3 }
        XCTAssertFalse(clock.isEmpty, "the clock's box is resolved")
        XCTAssertTrue(clock.allSatisfy { $0.opacity == 0 }, "and drawn at no opacity, as a muted slot's")
    }

    func test_aPicturesShapeIsItsStacksAtThatMoment() throws {
        let service = try service()
        let list = try XCTUnwrap(library.list(number: 42))
        let stack1 = try XCTUnwrap(machine.stack(1))
        // Stack 1 is on a 2560 by 1080 wall just now.
        var wide = machine!
        wide.outputs[0].format.width = 2560
        let geometry = MachineGeometry(library: library, machine: wide)
        XCTAssertEqual(geometry.stackSize(1), PixelSize(width: 2560, height: 1080))
        let drawn = try draw(service, .cue(list: list, index: 0, stack: stack1), width: 640, geometry: geometry)
        XCTAssertEqual(drawn.size, PixelSize(width: 640, height: 270))
    }

    // MARK: - A layout with a sample

    func test_aLayoutDrawsItsSampleInItsBoxes() throws {
        let service = try service()
        let preset = try XCTUnwrap(library.preset(20))
        let stack = try XCTUnwrap(machine.stack(1))
        let text = try Picture(try draw(service, .layout(preset: preset, layout: .any, stack: stack, sample: textSample("Amazing grace"))).png)
        XCTAssertGreaterThan(text.lit(0.0, 0.2), 50, "the body box, across the top")
        XCTAssertEqual(text.lit(0.4, 0.6), 0, "the +1 box has nothing next to draw")
        XCTAssertEqual(text.lit(0.8, 1.0), 0, "the title box: the sample has no title, and no list to fall back to")

        // "`next`, up to three more contents for boxes at +1 to +3".
        let next = try Picture(try draw(service, .layout(preset: preset, layout: .any, stack: stack, sample: textSample("Amazing grace", next: ["how sweet"]))).png)
        XCTAssertGreaterThan(next.lit(0.4, 0.6), 50)

        // "Field boxes draw the text's fields, falling back to that list's metadata (Spec 6 §3)".
        let list = try XCTUnwrap(library.list(number: 42))
        XCTAssertFalse(list.title.isEmpty)
        let from = try Picture(try draw(service, .layout(preset: preset, layout: .any, stack: stack,
                                                         sample: textSample("Amazing grace", list: list, cue: list.cues[0].uuid))).png)
        XCTAssertGreaterThan(from.lit(0.8, 1.0), 50, "the list's title")

        // Nothing on the channel: nothing drawn.
        let empty = try Picture(try draw(service, .layout(preset: preset, layout: .any, stack: stack, sample: RenderSample())).png)
        XCTAssertEqual(empty.lit(0, 1), 0)
    }

    /// "a stack's own layout at that stack's size and number, the `*` layout
    /// at the size and number of the stack `stack` names".
    func test_aStacksOwnLayoutAndTheStarLayoutAreToldApart() throws {
        var preset = S.preset(21, "Two", boxes: [S.body(0, y: 0.0, size: 0.2)])
        preset.layouts[.stack(2)] = Layout(boxes: [S.body(0, y: 0.8, size: 0.2)])
        library.presets.append(preset)
        let service = try service()
        let stack2 = try XCTUnwrap(machine.stack(2))
        // The `*` layout drawn for stack 2 is the `*` layout, though the preset has one of stack 2's own.
        let star = try Picture(try draw(service, .layout(preset: preset, layout: .any, stack: stack2, sample: textSample("Amazing grace"))).png)
        XCTAssertGreaterThan(star.lit(0.0, 0.2), 50)
        XCTAssertEqual(star.lit(0.8, 1.0), 0)
        let own = try Picture(try draw(service, .layout(preset: preset, layout: .stack(2), stack: stack2, sample: textSample("Amazing grace"))).png)
        XCTAssertEqual(own.lit(0.0, 0.2), 0)
        XCTAssertGreaterThan(own.lit(0.8, 1.0), 50)
    }

    /// "`overflow` lists each text box whose sample text overflows (Spec 6
    /// §4) as `{ "box": 2, "offset": 0, "linesCut": 2 }`, and `fallbackFonts`
    /// each box whose font fell back to `fallbackFont`, with the font's name.
    /// Boxes are numbered by their place in the layout, from 0."
    func test_aLayoutReportsOverflowAndFallbackFonts() throws {
        var cut = S.body(0, y: 0.5, size: 0.3)
        cut.fit = .text(TextFit(policy: .maxLines, maxLines: 2, minSize: 12))
        var strange = S.body(0, y: 0.0, size: 0.2)
        strange.textStyle?.values.font = "NoSuchFont-Bold"
        let preset = S.preset(22, "Reports", boxes: [strange, cut])
        library.presets.append(preset)
        let service = try service()
        let stack = try XCTUnwrap(machine.stack(1))
        let lines = "one\ntwo\nthree\nfour\nfive"
        let drawn = try draw(service, .layout(preset: preset, layout: .any, stack: stack, sample: textSample(lines)))
        XCTAssertEqual(drawn.overflow.count, 1, "\(drawn.overflow)")
        let overflow = try XCTUnwrap(drawn.overflow.first?.objectValue)
        XCTAssertEqual(overflow["box"], .number(1))
        XCTAssertEqual(overflow["offset"], .number(0))
        XCTAssertEqual(overflow["linesCut"], .number(3), "five lines, two kept")
        XCTAssertTrue(drawn.fallbackFonts.contains(.object(["box": .number(0), "font": .string("NoSuchFont-Bold")])), "\(drawn.fallbackFonts)")
        XCTAssertFalse(drawn.fallbackFonts.contains { $0.objectValue?["box"] == .number(1) }, "the second box's own font drew it")

        // Text that fits reports nothing.
        let fits = try draw(service, .layout(preset: preset, layout: .any, stack: stack, sample: textSample("one")))
        XCTAssertEqual(fits.overflow, [])
    }

    /// "pixel boxes draw the media as its poster or still"; "a media item
    /// whose file is missing draws nothing for the pixel boxes, and the
    /// answer says `missing: true`."
    func test_aMediaSampleDrawsItsPosterAndAMissingFileSaysSo() throws {
        let preset = S.preset(23, "Pixels", boxes: [S.pixels(0)])
        library.presets.append(preset)
        let service = try service()
        let stack = try XCTUnwrap(machine.stack(1))
        let dawn = try draw(service, .layout(preset: preset, layout: .any, stack: stack, sample: RenderSample(content: .media(MediaContent(ref: E.dawn)))))
        XCTAssertFalse(dawn.missing)
        XCTAssertGreaterThan(try Picture(dawn.png).lit(0, 1), 1000, "the poster fills the box")
        let gone = try draw(service, .layout(preset: preset, layout: .any, stack: stack, sample: RenderSample(content: .media(MediaContent(ref: E.mountains)))))
        XCTAssertTrue(gone.missing, "the fixture's mountains item has no file")
        XCTAssertEqual(try Picture(gone.png).lit(0, 1), 0)
    }

    /// Spec 11 §3 as corrected 2026-11-24 — "the test pattern, which the engine draws itself at the stack's size, so a
    /// box's fit, crop and place read at once"; "it ships in the engine's code".
    func test_thePatternSampleFillsAPixelBoxAtTheStacksSize() throws {
        let preset = S.preset(24, "Pattern", boxes: [S.pixels(0)])
        library.presets.append(preset)
        let service = try service()
        let stack = try XCTUnwrap(machine.stack(1))
        let drawn = try draw(service, .layout(preset: preset, layout: .any, stack: stack, sample: RenderSample(content: TestPattern.content)), width: 640)
        XCTAssertFalse(drawn.missing, "the pattern is never a missing file")
        let picture = try Picture(drawn.png)
        XCTAssertGreaterThan(picture.lit(0, 1), 1000, "the pattern fills the box")
        // The color bars across its middle: a saturated yellow and a saturated blue among them.
        func some(_ test: (Int, Int, Int) -> Bool) -> Bool {
            stride(from: 0, to: picture.bytes.count, by: 4).contains { test(Int(picture.bytes[$0]), Int(picture.bytes[$0 + 1]), Int(picture.bytes[$0 + 2])) }
        }
        XCTAssertTrue(some { r, g, b in r > 150 && g > 150 && b < 60 }, "a yellow bar")
        XCTAssertTrue(some { r, g, b in r < 60 && g < 60 && b > 150 }, "a blue bar")
        // A second picture of the same size draws the same.
        let again = try Picture(try draw(service, .layout(preset: preset, layout: .any, stack: stack, sample: RenderSample(content: TestPattern.content)), width: 640).png)
        XCTAssertEqual(again.differs(from: picture), 0)
    }

    // MARK: - A grade

    /// "The item's poster or still through the grade, or as it is when `grade` is null, over black"; "the item's for a grade".
    func test_aMediaItemAsItIsAndThroughAGrade() throws {
        var dim = try XCTUnwrap(library.grades.first)
        dim.number = 40
        dim.uuid = UUID()
        dim.brightness = -0.6
        library.grades.append(dim)
        let service = try service()
        let entry = try XCTUnwrap(MediaResolver.resolve(E.dawn, library: library, machine: machine)?.entry)
        let plain = try draw(service, .grade(nil, media: E.dawn), width: 320)
        let height = Int((320 * Double(entry.height ?? 9) / Double(entry.width ?? 16)).rounded())
        XCTAssertEqual(plain.size, PixelSize(width: 320, height: height), "the item's shape")
        XCTAssertFalse(plain.missing)
        let asItIs = try Picture(plain.png)
        XCTAssertGreaterThan(asItIs.lit(0, 1), 1000)
        let graded = try Picture(try draw(service, .grade(dim, media: E.dawn), width: 320).png)
        XCTAssertGreaterThan(graded.differs(from: asItIs), 1000, "the grade changes the picture")
        XCTAssertLessThan(graded.lit(0, 1), asItIs.lit(0, 1), "darker")

        let gone = try draw(service, .grade(nil, media: E.mountains), width: 320)
        XCTAssertTrue(gone.missing)
        XCTAssertEqual(try Picture(gone.png).lit(0, 1), 0)
        XCTAssertTrue(try draw(service, .grade(nil, media: E.mountains, atMs: 500), width: 320).missing, "at a time too")
    }

    /// Spec 11 §3 as corrected 2026-11-26 (G-43) — "A grade's values ... draw a grade being edited as it would draw
    /// with them, editing nothing": read from a request, the same picture as the stored grade with those values.
    func test_aGradesValuesDrawAsTheStoredGradeWithThem() throws {
        // The identity's values but for three, as the request's are.
        let warm = Grade(number: 41, label: "Warmer", saturation: 1.6, brightness: -0.3, tint: Color(r: 1, g: 0.6, b: 0.2, a: 0.4))
        library.grades.append(warm)
        let service = try service()
        let values: JSONValue = .object(["brightness": .number(-0.3), "saturation": .number(1.6),
                                         "tint": .object(["r": .number(1), "g": .number(0.6), "b": .number(0.2), "a": .number(0.4)])])
        let request = try RenderRequest.parse(["canvas": .string("grade"), "width": .number(320),
                                               "subject": .object(["kind": .string("grade"), "grade": values, "media": .string(E.dawn)])],
                                              library: library, machine: machine).get()
        let draft = try Picture(try draw(service, request.subject, width: 320).png)
        let stored = try Picture(try draw(service, .grade(warm, media: E.dawn), width: 320).png)
        XCTAssertEqual(draft.differs(from: stored), 0)
        let plain = try Picture(try draw(service, .grade(nil, media: E.dawn), width: 320).png)
        XCTAssertGreaterThan(draft.differs(from: plain), 1000)
    }

    /// G-43 — "for a video with `atMs`, its frame at that time from the item's start, ... where a still ignores it";
    /// "one reader the job keeps open, reading forward": a later time reads on, an earlier one starts another.
    func test_aVideosFrameAtATimeFromTheKeptReaderAndAStillAtAnyTime() throws {
        try MetalHarness.skipOnHostedRunner("AVFoundation decoding")
        let service = try service()
        let first = try draw(service, .grade(nil, media: E.dawn, atMs: 0), width: 320)
        let poster = try draw(service, .grade(nil, media: E.dawn), width: 320)
        XCTAssertEqual(first.size, poster.size, "the item's shape")
        XCTAssertGreaterThan(try Picture(first.png).lit(0, 1), 1000)
        XCTAssertEqual(service.gradeFrames.opened, 1)
        _ = try draw(service, .grade(nil, media: E.dawn, atMs: 900), width: 320)
        _ = try draw(service, .grade(nil, media: E.dawn, atMs: 1800), width: 320)
        XCTAssertEqual(service.gradeFrames.opened, 1, "reading forward")
        _ = try draw(service, .grade(nil, media: E.dawn, atMs: 300), width: 320)
        XCTAssertEqual(service.gradeFrames.opened, 2, "an earlier time starts another")
        let end = try draw(service, .grade(nil, media: E.dawn, atMs: 600_000), width: 320)
        XCTAssertGreaterThan(try Picture(end.png).lit(0, 1), 1000, "its last frame past its end")

        let still = try Picture(try draw(service, .grade(nil, media: E.cross), width: 320).png)
        let stillLater = try Picture(try draw(service, .grade(nil, media: E.cross, atMs: 1500), width: 320).png)
        XCTAssertEqual(stillLater.differs(from: still), 0, "a still ignores it")
        XCTAssertEqual(service.gradeFrames.opened, 3, "a still opens no reader")
    }

    /// Spec 11 §3 as corrected 2026-12-07 (G-106) — a video's frame at a time names where it and the next frame start;
    /// a still, a picture without `atMs` and a missing file name none; a video no frame of which can be decoded says
    /// `poster: true`, the poster standing in.
    func test_aVideosFrameAtATimeIsNamedAndAPosterStandInSaysSo() throws {
        try MetalHarness.skipOnHostedRunner("AVFoundation decoding")
        let service = try service()
        let rate = Double(try XCTUnwrap(try AssetLoading.loaded(E.mediaRoot.appendingPathComponent("backgrounds/dawn.mp4"))
            .tracks(withMediaType: .video).first).nominalFrameRate)
        let frameMs = 1000 / rate
        for atMs in [0, 450, 900] {
            let drawn = try draw(service, .grade(nil, media: E.dawn, atMs: atMs), width: 320)
            let frame = try XCTUnwrap(drawn.frame, "at \(atMs)")
            XCTAssertLessThanOrEqual(frame.startMs, Double(atMs) + 0.001, "the frame showing then starts at or before it")
            let next = try XCTUnwrap(frame.nextMs, "at \(atMs)")
            XCTAssertGreaterThan(next, Double(atMs), "and the next after it")
            XCTAssertEqual(next - frame.startMs, frameMs, accuracy: 0.5, "a frame apart")
            XCTAssertFalse(drawn.poster)
        }
        for subject in [RenderSubject.grade(nil, media: E.dawn), .grade(nil, media: E.cross, atMs: 500), .grade(nil, media: E.mountains, atMs: 500)] {
            let drawn = try draw(service, subject, width: 320)
            XCTAssertNil(drawn.frame, "\(subject)")
            XCTAssertFalse(drawn.poster, "\(subject)")
        }

        // The same item, its file replaced by bytes that aren't a video.
        let media = folder.appendingPathComponent("media")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: E.mediaRoot, to: media)
        try Data("not a video".utf8).write(to: media.appendingPathComponent("backgrounds/dawn.mp4"))
        let folders = MediaFolders(mediaRoot: media, machineMedia: E.machineMediaRoot)
        let log = EngineLog(category: "test-render")
        let broken = try ThumbnailService(library: library, machine: machine, media: folders, backend: metal,
                                          posters: ImagePosterProvider(backend: metal, media: folders, log: log),
                                          variables: VariableProvider(settings: machine.settings, wallClock: HeadlessEngine.fixedWallClock),
                                          cacheFolder: folder.appendingPathComponent("cache"), log: log)
        let stood = try draw(broken, .grade(nil, media: E.dawn, atMs: 450), width: 320)
        XCTAssertTrue(stood.poster, "no frame could be decoded")
        XCTAssertNil(stood.frame)
    }

    /// Spec 8 §5 and Spec 11 §3 as corrected 2026-12-07 (Area 26) — "The item's picture is its thumbnail frame when it has
    /// one, else its poster ... what draws the item in a cue's thumbnail and in `render`'s pictures"; "until it is there
    /// ... the poster stands in". Dawn with a thumbnail frame at 1250 ms whose PNG is solid red; a cue's thumbnail too.
    func test_theItemsPictureIsItsThumbnailFrameOnceItIsThere() throws {
        let hex = String(E.dawn.dropFirst(7))
        let media = folder.appendingPathComponent("media")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: E.mediaRoot, to: media)
        let folders = MediaFolders(mediaRoot: media, machineMedia: E.machineMediaRoot)
        let i = try XCTUnwrap(library.mediaIndex.position(of: E.dawn))
        library.mediaIndex.entries[i].defaults.thumbnailMs = 1250
        let log = EngineLog(category: "test-render")
        func service() throws -> ThumbnailService {
            try ThumbnailService(library: library, machine: machine, media: folders, backend: metal,
                                 posters: ImagePosterProvider(backend: metal, media: folders, log: log),
                                 variables: VariableProvider(settings: machine.settings, wallClock: HeadlessEngine.fixedWallClock),
                                 cacheFolder: folder.appendingPathComponent("cache-\(UUID().uuidString)"), log: log)
        }
        func redness(_ drawn: RenderDrawn) throws -> Double {
            let picture = try Picture(drawn.png)
            var red = 0
            for p in stride(from: 0, to: picture.bytes.count, by: 4) where picture.bytes[p] > 200 && picture.bytes[p + 1] < 60 && picture.bytes[p + 2] < 60 { red += 1 }
            return Double(red) / Double(picture.width * picture.height)
        }
        // Not there yet: the poster stands in.
        let before = try redness(try draw(try service(), .grade(nil, media: E.dawn), width: 320))
        XCTAssertLessThan(before, 0.1, "the poster, not a red picture")
        // There: the picture.
        let width = 64, height = 36
        let red = Data((0..<(width * height)).flatMap { _ in [UInt8(0), 0, 255, 255] })
        try ThumbnailCache.png(bgra8: red, width: width, height: height).write(to: media.appendingPathComponent(".posters/\(hex)-1250.png"))
        let after = try service()
        XCTAssertGreaterThan(try redness(try draw(after, .grade(nil, media: E.dawn), width: 320)), 0.9, "the thumbnail frame")
        // The fixture list's first cue writes dawn on the background: its thumbnail draws the item's picture.
        let list = try XCTUnwrap(library.list(number: 42))
        let thumbnail = try after.render(cue: 1, of: list)
        let picture = try Picture(try Data(contentsOf: thumbnail.url))
        var reds = 0
        for p in stride(from: 0, to: picture.bytes.count, by: 4) where picture.bytes[p] > 200 && picture.bytes[p + 1] < 60 && picture.bytes[p + 2] < 60 { reds += 1 }
        XCTAssertGreaterThan(reds, picture.width * picture.height / 10, "the cue's thumbnail draws the item's picture")
    }

    /// Spec 4 §10 as corrected 2026-12-08 (Area 26) — "A pixel box at offset 0 draws that picture through its channel's
    /// grade, as its channel pass would on air (§7, stage 2) ... so a grade on a cue shows in its thumbnail"; Spec 11 §3 —
    /// `render`'s picture of a cue is "as the thumbnail job draws it". List 42's first cue writes dawn on channel 1;
    /// with a dark grade on that write, its thumbnail is darker than without, and `render`'s picture of it the same.
    func test_aCuesThumbnailDrawsItsChannelsGrade() throws {
        var dark = try XCTUnwrap(library.grades.first)
        dark.number = 40
        dark.uuid = UUID()
        dark.brightness = -0.8
        library.grades.append(dark)
        let service = try service()
        let plainList = try XCTUnwrap(library.list(number: 42))
        let plain = try Picture(try Data(contentsOf: service.render(cue: 1, of: plainList).url))
        var list = plainList
        guard case .channelWrite(var write) = list.cues[0].commands[0].command else { return XCTFail("cue 1 writes dawn") }
        write.riders.grade = GradeRider(ref: 40, scope: .once)
        list.cues[0].commands[0].command = .channelWrite(write)
        let graded = try Picture(try Data(contentsOf: service.render(cue: 1, of: list).url))
        XCTAssertGreaterThan(graded.differs(from: plain), 1000, "the grade changes the thumbnail")
        XCTAssertLessThan(graded.lit(0, 1), plain.lit(0, 1), "darker")
        let stack = try XCTUnwrap(machine.stack(machine.settings.thumbnailStack))
        let drawn = try Picture(try draw(service, .cue(list: list, index: 0, stack: stack)).png)
        XCTAssertEqual(drawn.differs(from: graded), 0, "render's picture of the cue is its thumbnail, grade and all")
    }

    // MARK: - The thumbnail job after an edit

    /// Spec 11 §6 — the thumbnail stack is edited like any other: the job
    /// reads it at each render, and a thumbnail's version follows it.
    func test_theThumbnailJobFollowsAnEditOfItsStack() throws {
        let service = try service()
        let list = try XCTUnwrap(library.list(number: 42))
        let before = try service.render(cue: 2, of: list)
        XCTAssertEqual(before.outcome, .rendered)
        XCTAssertEqual(try service.render(cue: 2, of: list).outcome, .cached)

        // Channel 2's slot leaves the thumbnail stack.
        var edited = machine!
        edited.stacks[0].slots.removeAll { $0.channel == 2 }
        service.update(library: library, machine: edited)
        let after = try service.render(cue: 2, of: list)
        XCTAssertEqual(after.outcome, .rendered, "the stack changed, so the version did")
        XCTAssertNotEqual(after.version, before.version)

        // The stack's shape changes: thumbnails are 480 wide in the new shape.
        edited.outputs[0].format.width = 2560
        service.update(library: library, machine: edited)
        XCTAssertEqual(service.size, PixelSize(width: 480, height: 203))
        let reshaped = try service.render(cue: 2, of: list)
        XCTAssertEqual(reshaped.size, PixelSize(width: 480, height: 203))
        XCTAssertEqual(reshaped.frame?.height, 203)

        // The thumbnail stack is deleted: nothing to draw on, and no trap.
        edited.stacks.removeAll { $0.number == edited.settings.thumbnailStack }
        service.update(library: library, machine: edited)
        XCTAssertThrowsError(try service.render(cue: 1, of: list)) { error in
            XCTAssertEqual(error as? ThumbnailError, .noSuchStack(1))
        }
    }

    /// Spec 11 §3 — "ahead of thumbnails": work asked for while a list is
    /// being warmed is taken before the rest of that list's thumbnails.
    func test_renderWorkIsTakenAheadOfThumbnails() throws {
        let service = try service()
        let list = try XCTUnwrap(library.list(number: 42))
        XCTAssertGreaterThanOrEqual(list.cues.count, 3)
        let order = Order()
        service.onWritten = { result, _ in order.add("thumbnail") }
        service.warm(list: list)
        service.performAhead { order.add("render") }
        service.waitUntilIdle()
        let seen = order.all
        XCTAssertEqual(seen.filter { $0 == "thumbnail" }.count, list.cues.count)
        let place = try XCTUnwrap(seen.firstIndex(of: "render"))
        XCTAssertLessThan(place, seen.count - 1, "before the last thumbnails of the list: \(seen)")
    }

    /// Spec 11 §3 as corrected 2026-11-26 (G-43) — "While pictures keep coming, thumbnails still come: between two
    /// thumbnails the job draws the pictures that were waiting, not those asked for meanwhile." A canvas that plays
    /// asks for its next picture as soon as one is drawn; the list's thumbnails don't wait for it to stop.
    func test_thumbnailsStillComeWhilePicturesKeepComing() throws {
        let service = try service()
        let list = try XCTUnwrap(library.list(number: 42))
        XCTAssertGreaterThanOrEqual(list.cues.count, 3)
        let order = Order()
        service.onWritten = { _, _ in order.add("thumbnail") }
        let playing = Playing(service: service, order: order, pictures: 30)
        service.warm(list: list)
        playing.next()
        // Each picture's next turn is put on the queue as it asks: wait for them all.
        let deadline = Date().addingTimeInterval(30)
        while order.all.filter({ $0 == "render" }).count < 30, Date() < deadline { service.waitUntilIdle() }
        let seen = order.all
        XCTAssertEqual(seen.filter { $0 == "thumbnail" }.count, list.cues.count)
        XCTAssertEqual(seen.filter { $0 == "render" }.count, 30)
        let lastThumbnail = try XCTUnwrap(seen.lastIndex(of: "thumbnail"))
        let lastPicture = try XCTUnwrap(seen.lastIndex(of: "render"))
        XCTAssertLessThan(lastThumbnail, lastPicture, "the thumbnails came while the pictures did: \(seen)")
    }

    /// A canvas that plays: each picture, once drawn, asks for the next.
    final class Playing: @unchecked Sendable {
        let service: ThumbnailService
        let order: Order
        private let lock = NSLock()
        private var left: Int

        init(service: ThumbnailService, order: Order, pictures: Int) {
            self.service = service
            self.order = order
            left = pictures
        }

        func next() {
            service.performAhead { [self] in
                order.add("render")
                lock.lock()
                left -= 1
                let more = left > 0
                lock.unlock()
                if more { next() }
            }
        }
    }

    final class Order: @unchecked Sendable {
        private let lock = NSLock()
        private var seen: [String] = []

        func add(_ what: String) {
            lock.lock()
            seen.append(what)
            lock.unlock()
        }

        var all: [String] {
            lock.lock()
            defer { lock.unlock() }
            return seen
        }
    }
}
