import ActivityKit
import SwiftUI
import WidgetKit

@main
struct HomeHubWidgets: WidgetBundle {
    var body: some Widget {
        CalendarWidget()
        LiveWidget()
    }
}

private typealias LiveContext = ActivityViewContext<CalendarActivity>

private func finished(_ context: LiveContext) -> Bool {
    (context.isStale && context.state.underway) || Date() >= context.state.end
}

private struct Countdown: View {
    let context: LiveContext
    var body: some View {
        let s = context.state
        if finished(context) {
            Image(systemName: "checkmark.circle")
        } else if s.underway || context.isStale || Date() >= s.begin {
            Text(timerInterval: s.begin...s.end, countsDown: true).monospacedDigit()
                .multilineTextAlignment(.trailing)
        } else {
            Text(timerInterval: context.attributes.planned...s.begin, countsDown: true)
                .monospacedDigit().multilineTextAlignment(.trailing)
        }
    }
}

private struct Summary: View {
    let context: LiveContext
    var body: some View {
        let s = context.state
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Label(s.title, systemImage: s.trip ? "car.fill" : "calendar")
                    .font(.headline).lineLimit(2)
                Spacer(minLength: 4)
                Countdown(context: context).frame(width: 84).font(.subheadline.bold())
            }
            HStack(spacing: 4) {
                Text(s.begin, style: .time)
                Text("–")
                Text(s.end, style: .time)
                if !s.people.isEmpty { Text("· " + s.people).lineLimit(1) }
                if s.conflict { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityLabel("Пересечение") }
            }.font(.subheadline).foregroundStyle(.secondary)
            if !finished(context) {
                ProgressView(timerInterval: s.begin...s.end, countsDown: false) { EmptyView() } currentValueLabel: { EmptyView() }
                    .tint(s.trip ? .blue : .red)
            }
        }
    }
}

private struct Actions: View {
    let context: LiveContext
    var body: some View {
        HStack {
            if let url = context.attributes.link {
                Link("Календарь", destination: url)
            }
            Spacer()
            if let route = context.state.route, !finished(context) {
                Link(destination: route) { Label("Маршрут", systemImage: "location.fill") }
            }
        }.font(.subheadline.weight(.semibold))
    }
}

struct LiveWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: CalendarActivity.self) { context in
            VStack(spacing: 10) {
                if finished(context) {
                    Label("Событие завершилось", systemImage: "checkmark.circle")
                } else {
                    Summary(context: context)
                    Actions(context: context)
                }
            }
            .padding(16)
            .widgetURL(context.attributes.link)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.center) {
                    if finished(context) { Text("Событие завершилось") }
                    else { Summary(context: context) }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    if !finished(context) { Actions(context: context) }
                }
            } compactLeading: {
                Image(systemName: context.state.trip ? "car.fill" : "calendar")
                    .foregroundStyle(context.state.trip ? Color.cyan : Color.red)
            } compactTrailing: {
                Countdown(context: context).frame(width: 64).font(.caption.bold())
            } minimal: {
                Image(systemName: context.state.trip ? "car.fill" : "calendar")
            }.widgetURL(context.attributes.link)
        }
    }
}
