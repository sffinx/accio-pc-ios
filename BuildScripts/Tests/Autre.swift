import ActivityKit
import SwiftUI
import WidgetKit

// L’autre application de test représente une lecture audio.
@main struct Lecture: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: SessionAccio.self) { _ in
            Label("Lecture", systemImage: "waveform").foregroundStyle(.orange).padding()
        } dynamicIsland: { _ in
            DynamicIsland {
                DynamicIslandExpandedRegion(.center) { Text("Lecture") }
            } compactLeading: {
                Image(systemName: "headphones").foregroundStyle(.orange)
            } compactTrailing: {
                Image(systemName: "waveform").foregroundStyle(.orange)
            } minimal: {
                Image(systemName: "waveform").foregroundStyle(.orange)
            }
        }
    }
}
