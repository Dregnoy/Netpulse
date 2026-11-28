import SwiftUI
import WidgetKit

@main
struct NetPulseWidgetBundle: WidgetBundle {
    var body: some Widget {
        NetPulseStatusWidget()
        NetPulseLiveActivityWidget()
    }
}
