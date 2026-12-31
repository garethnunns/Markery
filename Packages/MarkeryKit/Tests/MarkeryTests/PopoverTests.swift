import SwiftUI
import Testing

@testable import Markery

@MainActor @Test func aTallFormStopsAtItsLimit() {
    func height(_ rows: Int) -> Double {
        let form = Form { ForEach(0..<rows, id: \.self) { Text("Row \($0)") } }.formStyle(.grouped).frame(width: 300)
        return NSHostingView(rootView: AtMost(height: 400) { form }).fittingSize.height
    }
    #expect(height(60) == 400)
    #expect((40..<400).contains(height(2)))
}
