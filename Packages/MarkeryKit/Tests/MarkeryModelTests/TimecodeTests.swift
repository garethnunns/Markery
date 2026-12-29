import Testing

@testable import MarkeryModel

@Test func ticksAreExactAtAllRates() {
    for rate in [44_100, 48_000, 88_200, 96_000, 176_400, 192_000] {
        #expect(Ticks.perSecond % Int64(rate) == 0)
        #expect(Ticks(samples: 12_345_677, rate: rate).samples(rate: rate) == 12_345_677)
    }
    #expect(Ticks.perSecond * 1001 % 30_000 == 0)
    #expect(Ticks(-1).samples(rate: 48_000) == -1)
}

@Test func dropFrameSkipsTwoLabelsAMinuteButNotTheTenth() {
    let rate = TimecodeRate.fps2997Drop
    #expect(Timecode(frame: 1_799, rate: rate).description == "00:00:59;29")
    #expect(Timecode(frame: 1_800, rate: rate).description == "00:01:00;02")
    #expect(Timecode(frame: 17_981, rate: rate).description == "00:09:59;29")
    #expect(Timecode(frame: 17_982, rate: rate).description == "00:10:00;00")
    #expect(Timecode("00:01:00;00", rate: rate) == nil)
    #expect(Timecode("00:10:00;00", rate: rate)?.frame == 17_982)
}

@Test(arguments: TimecodeRate.allCases)
func labelsReadBack(rate: TimecodeRate) {
    // a prime step, so it lands on all kinds of frame across the day
    let wrong = stride(from: Int64(0), to: rate.framesPerDay, by: 97).first { frame in
        let timecode = Timecode(frame: frame, rate: rate)
        return Timecode(timecode.description, rate: rate) != timecode
            || Timecode(at: timecode.time, rate: rate) != timecode
    }
    #expect(wrong == nil)
    #expect(Timecode(frame: rate.framesPerDay, rate: rate).description.hasPrefix("00:00:00"))
}

@Test func nonsenseIsNotTimecode() {
    for text in ["", "1:2:3", "25:00:00:00", "00:60:00:00", "00:00:00:25", "aa:00:00:00", "00:00:00:-1"] {
        #expect(Timecode(text, rate: .fps25) == nil)
    }
}
