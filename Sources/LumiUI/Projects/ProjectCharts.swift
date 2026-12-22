import SwiftUI
import Charts
import LumiKit

// Swift Charts for the project views (SPEC-PROJECTS §4.3, §4.6):
// burndown (remaining vs ideal, today rule), burn-up (done vs scope) and
// velocity (done points per closed sprint, average rule). A L("projects.chart.table")
// toggle shows the same numbers as text (accessibility, web parity).

struct PMChartFrame<Chart: View, Table: View>: View {
    let title: String
    let legend: [(String, Color, Bool)]
    @ViewBuilder var chart: Chart
    @ViewBuilder var table: Table
    @State private var asTable = false
    @Environment(\.theme) private var theme

    var body: some View {
        let ramp = theme.ramp
        VStack(alignment: .leading, spacing: LumiSpace.sp2) {
            HStack(spacing: LumiSpace.sp3) {
                Text(title).font(.system(size: LumiType.xs, weight: .semibold)).foregroundStyle(ramp.ink1)
                ForEach(legend.indices, id: \.self) { i in
                    HStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 1).fill(legend[i].1).frame(width: 12, height: legend[i].2 ? 2 : 1.4)
                        Text(legend[i].0).font(.system(size: LumiType.xxs)).foregroundStyle(ramp.ink2)
                    }
                }
                Spacer()
                Button(asTable ? L("projects.chart.chart") : L("projects.chart.table")) { asTable.toggle() }
                    .buttonStyle(.plain)
                    .font(.system(size: LumiType.xxs, weight: .medium))
                    .foregroundStyle(ramp.ink2)
            }
            if asTable { table } else { chart }
        }
        .padding(LumiSpace.sp4)
        .background(RoundedRectangle(cornerRadius: LumiRadius.lg, style: .continuous).fill(ramp.surface1))
        .overlay(RoundedRectangle(cornerRadius: LumiRadius.lg, style: .continuous).strokeBorder(ramp.hairlineSoft, lineWidth: 1))
    }
}

/// Rows of numbers (the charts' table form).
struct PMNumberTable: View {
    let header: [String]
    let rows: [[String]]
    @Environment(\.theme) private var theme

    var body: some View {
        let ramp = theme.ramp
        ScrollView {
            Grid(alignment: .leading, horizontalSpacing: LumiSpace.sp5, verticalSpacing: 4) {
                GridRow { ForEach(header, id: \.self) { Text($0).font(.system(size: LumiType.xxs, weight: .semibold)).foregroundStyle(ramp.ink3) } }
                ForEach(rows.indices, id: \.self) { i in
                    GridRow { ForEach(rows[i].indices, id: \.self) { j in Text(rows[i][j]).font(.system(size: LumiType.xs).monospacedDigit()) } }
                }
            }
            .foregroundStyle(ramp.ink1)
        }
    }
}

/// Burndown: remaining points per day against the ideal line.
public struct BurndownChart: View {
    let points: [SprintStatusRead.BurnPoint]
    let today: String
    let title: String
    @Environment(\.theme) private var theme

    public init(points: [SprintStatusRead.BurnPoint], today: String, title: String = L("projects.chart.burndown")) {
        self.points = points
        self.today = today
        self.title = title
    }

    public var body: some View {
        let ideal = PMCharts.ideal(points)
        let actual = PMCharts.actual(points, today: today)
        let ramp = theme.ramp
        PMChartFrame(title: title, legend: [(L("projects.chart.remaining"), theme.accent, true), (L("projects.chart.ideal"), ramp.ink3, false)]) {
            if points.isEmpty {
                Text(L("projects.chart.no_dates")).font(.callout).foregroundStyle(ramp.ink3)
                    .frame(maxWidth: .infinity, minHeight: 120)
            } else {
                Chart {
                    ForEach(Array(points.enumerated()), id: \.offset) { i, p in
                        LineMark(x: .value(L("projects.chart.day"), PMChartDay.date(p.date)), y: .value(L("projects.chart.ideal"), ideal[i]), series: .value(L("projects.chart.series"), L("projects.chart.ideal")))
                            .foregroundStyle(ramp.ink3)
                            .lineStyle(StrokeStyle(lineWidth: 1))
                    }
                    ForEach(actual, id: \.date) { p in
                        LineMark(x: .value(L("projects.chart.day"), PMChartDay.date(p.date)), y: .value(L("projects.chart.remaining"), p.remaining), series: .value(L("projects.chart.series"), L("projects.chart.remaining")))
                            .foregroundStyle(theme.accent)
                            .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    }
                    if let last = actual.last {
                        PointMark(x: .value(L("projects.chart.day"), PMChartDay.date(last.date)), y: .value(L("projects.chart.remaining"), last.remaining))
                            .foregroundStyle(theme.accent)
                            .symbolSize(30)
                            .annotation(position: .top, spacing: 4) {
                                Text(PMFormat.est(last.remaining)).font(.system(size: LumiType.xxs, weight: .semibold)).foregroundStyle(ramp.ink1)
                            }
                    }
                    if points.contains(where: { $0.date == today }) {
                        RuleMark(x: .value(L("projects.chart.today"), PMChartDay.date(today)))
                            .foregroundStyle(theme.warning.opacity(0.75))
                            .lineStyle(StrokeStyle(lineWidth: 1))
                            .annotation(position: .top, alignment: .leading, spacing: 2) {
                                Text(L("projects.key.today")).font(.system(size: 9)).foregroundStyle(theme.toneText("warning"))
                            }
                    }
                }
                .pmAxes(theme)
                .frame(minHeight: 160)
            }
        } table: {
            PMNumberTable(header: [L("projects.chart.day"), L("projects.chart.remaining"), L("projects.chart.ideal")],
                          rows: points.enumerated().map { [PMDate.ddmm($1.date), PMFormat.est($1.remaining), PMFormat.est(ideal[$0])] })
        }
    }
}

/// Burn-up: work done against the scope known each day.
public struct BurnUpChart: View {
    let points: [PMCharts.BurnUp]
    let today: String
    let title: String
    @Environment(\.theme) private var theme

    public init(points: [PMCharts.BurnUp], today: String, title: String = L("projects.chart.burnup")) {
        self.points = points
        self.today = today
        self.title = title
    }

    public var body: some View {
        let ramp = theme.ramp
        let actual = points.filter { $0.date <= today }
        PMChartFrame(title: title, legend: [(L("projects.chart.done"), theme.primary, true), (L("projects.chart.scope"), ramp.ink3, false)]) {
            if points.isEmpty {
                Text(L("projects.chart.no_dates")).font(.callout).foregroundStyle(ramp.ink3)
                    .frame(maxWidth: .infinity, minHeight: 120)
            } else {
                Chart {
                    ForEach(points, id: \.date) { p in
                        LineMark(x: .value(L("projects.chart.day"), PMChartDay.date(p.date)), y: .value(L("projects.chart.scope"), p.scope), series: .value(L("projects.chart.series"), L("projects.chart.scope")))
                            .foregroundStyle(ramp.ink3)
                            .interpolationMethod(.stepEnd)
                    }
                    ForEach(actual, id: \.date) { p in
                        LineMark(x: .value(L("projects.chart.day"), PMChartDay.date(p.date)), y: .value(L("projects.chart.done"), p.done), series: .value(L("projects.chart.series"), L("projects.chart.done")))
                            .foregroundStyle(theme.primary)
                            .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round))
                    }
                    if let last = actual.last {
                        PointMark(x: .value(L("projects.chart.day"), PMChartDay.date(last.date)), y: .value(L("projects.chart.done"), last.done))
                            .foregroundStyle(theme.primary)
                            .symbolSize(30)
                            .annotation(position: .top, spacing: 4) {
                                Text(PMFormat.est(last.done)).font(.system(size: LumiType.xxs, weight: .semibold)).foregroundStyle(ramp.ink1)
                            }
                    }
                    if points.contains(where: { $0.date == today }) {
                        RuleMark(x: .value(L("projects.chart.today"), PMChartDay.date(today))).foregroundStyle(theme.warning.opacity(0.75))
                    }
                }
                .pmAxes(theme)
                .frame(minHeight: 160)
            }
        } table: {
            PMNumberTable(header: [L("projects.chart.day"), L("projects.chart.done"), L("projects.chart.scope")], rows: points.map { [PMDate.ddmm($0.date), PMFormat.est($0.done), PMFormat.est($0.scope)] })
        }
    }
}

/// Velocity: done points per closed sprint, with the average.
public struct VelocityChart: View {
    let sprints: [(name: String, done: Double)]
    let average: Double
    @Environment(\.theme) private var theme

    public init(sprints: [(name: String, done: Double)], average: Double) {
        self.sprints = sprints
        self.average = average
    }

    public var body: some View {
        let ramp = theme.ramp
        PMChartFrame(title: L("projects.chart.velocity"), legend: []) {
            if sprints.isEmpty {
                Text(L("projects.chart.no_velocity")).font(.callout).foregroundStyle(ramp.ink3)
                    .frame(maxWidth: .infinity, minHeight: 120)
            } else {
                Chart {
                    ForEach(Array(sprints.enumerated()), id: \.offset) { _, s in
                        BarMark(x: .value(L("projects.field.sprint"), s.name), y: .value(L("projects.chart.points"), s.done), width: .fixed(26))
                            .foregroundStyle(theme.accent)
                            .clipShape(UnevenRoundedRectangle(topLeadingRadius: 4, topTrailingRadius: 4))
                            .annotation(position: .top, spacing: 4) {
                                Text(PMFormat.est(s.done)).font(.system(size: LumiType.xxs, weight: .semibold)).foregroundStyle(ramp.ink1)
                            }
                    }
                    if average > 0 {
                        RuleMark(y: .value(L("projects.chart.average"), average))
                            .foregroundStyle(ramp.ink3)
                            .lineStyle(StrokeStyle(lineWidth: 1))
                            .annotation(position: .top, alignment: .trailing, spacing: 2) {
                                Text(L("projects.chart.average_n", PMFormat.est(average))).font(.system(size: 9)).foregroundStyle(ramp.ink2)
                            }
                    }
                }
                .chartYAxis { AxisMarks(position: .leading) { _ in AxisGridLine().foregroundStyle(ramp.hairlineSoft); AxisValueLabel().foregroundStyle(ramp.ink3) } }
                .chartXAxis { AxisMarks { _ in AxisValueLabel().foregroundStyle(ramp.ink3) } }
                .frame(minHeight: 170)
            }
        } table: {
            PMNumberTable(header: [L("projects.field.sprint"), L("projects.chart.points")], rows: sprints.map { [$0.name, PMFormat.est($0.done)] } + [[L("projects.chart.average"), PMFormat.est(average)]])
        }
    }
}

enum PMChartDay {
    /// Noon UTC of an ISO day (stable across zones for the x axis).
    static func date(_ iso: String) -> Date {
        Date(timeIntervalSince1970: Double(PMDate.day(iso) ?? 0) * 86_400 + 43_200)
    }
}

extension View {
    func pmAxes(_ theme: ThemeTokens) -> some View {
        let ramp = theme.ramp
        return self
            .chartYAxis { AxisMarks(position: .leading) { _ in AxisGridLine().foregroundStyle(ramp.hairlineSoft); AxisValueLabel().foregroundStyle(ramp.ink3) } }
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 7)) { v in
                    AxisValueLabel {
                        if let d = v.as(Date.self) {
                            Text(PMDate.ddmm(PMDate.iso(Int(d.timeIntervalSince1970 / 86_400)))).font(.system(size: 9))
                        }
                    }
                    .foregroundStyle(ramp.ink3)
                }
            }
    }
}
