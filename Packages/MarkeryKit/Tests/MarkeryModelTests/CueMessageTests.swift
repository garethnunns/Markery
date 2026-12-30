import Foundation
import Testing

@testable import MarkeryModel

@Test func cueMessagesAreRead() throws {
    #expect(
        CueMessage("note 1 60 127")?.ready(number: nil, name: "") == .note(channel: 0, note: 60, velocity: 127))
    #expect(
        CueMessage("control 16 7 0")?.ready(number: nil, name: "") == .control(channel: 15, controller: 7, value: 0))
    let program = try #require(CueMessage("program 2 {number}"))
    #expect(program.ready(number: "12", name: "") == .program(channel: 1, program: 12))
    #expect(program.ready(number: nil, name: "") == nil && program.ready(number: "", name: "") == nil)
    #expect(program.ready(number: "3.5", name: "") == nil && program.ready(number: "128", name: "") == nil)
    for wrong in [
        "", "note", "note 0 60 127", "note 17 60 127", "note 1 60", "note 1 128 1", "note 1  60", "note 1 60 127 1",
        "note {number} 60 127", "osc", "osc cue", "osc \"/cue\"", "osc /cue \"open", "osc /cue \"a\"b", "sysex 1 2",
    ] {
        #expect(CueMessage(wrong) == nil, "\(wrong)")
    }
    for kind in CueMessage.Kind.allCases { #expect(CueMessage(kind.example)?.kind == kind) }
}

@Test func oscIsAsTheStandardSays() throws {
    // the two examples in the OSC 1.0 specification
    #expect(
        CueMessage("osc /oscillator/4/frequency 440.0")?.ready(number: nil, name: "")
            == .osc(Array("/oscillator/4/frequency\0,f\0\0".utf8) + [0x43, 0xDC, 0, 0]))
    #expect(
        CueMessage("osc /foo 1000 -1 \"hello\" 1.234 5.678")?.ready(number: nil, name: "")
            == .osc(
                Array("/foo\0\0\0\0,iisff\0\0".utf8) + [0, 0, 3, 0xE8, 0xFF, 0xFF, 0xFF, 0xFF]
                    + Array("hello\0\0\0".utf8) + [0x3F, 0x9D, 0xF3, 0xB6, 0x40, 0xB5, 0xB2, 0x2D]))
    #expect(
        CueMessage("osc /a true false \"7\" \"say \\\"hi\\\"\"")?.ready(number: nil, name: "")
            == .osc(Array("/a\0\0,TFss\0\0\0".utf8) + Array("7\0\0\0say \"hi\"\0\0\0\0".utf8)))
}

@Test func whatAMarkerIsCalledGoesInItsMessage() {
    let message = CueMessage("osc /cue/{number}/{name} {number} {name} \"cue {number}\"")
    #expect(
        message?.ready(number: "3.5", name: "Big hit/2")
            == .osc(
                OSC.packet("/cue/3.5/Big_hit_2", [.float(3.5), .text("Big hit/2"), .text("cue 3.5")])))
    // a name that's a number is still a name
    #expect(CueMessage("osc /a {name}")?.ready(number: nil, name: "7") == .osc(OSC.packet("/a", [.text("7")])))
}
