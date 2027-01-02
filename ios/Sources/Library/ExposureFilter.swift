import SwiftUI

/// How a photo was taken, in numbers that can be filtered by.
enum ExposureNumber: String, CaseIterable {
    case iso = "ISO", aperture = "Aperture", shutter = "Shutter speed", compensation = "Exposure compensation", focalLength = "Focal length"

    /// As photographers write it. Files can say ƒ/2.8 as 2.83, and 1/60 s as 1/59.7.
    func value(of exposure: PhotoLibrary.Exposure) -> Double? {
        switch self {
        case .iso: exposure.iso.flatMap { $0 > 0 ? Double($0) : nil }
        case .aperture: exposure.aperture.flatMap { $0 > 0 ? ($0 * 10).rounded() / 10 : nil }
        case .shutter: exposure.seconds.flatMap { $0 > 0 ? $0 < 0.3 ? 1 / (1 / $0).rounded() : ($0 * 10).rounded() / 10 : nil }
        // Cameras count in thirds or halves.
        case .compensation: exposure.compensation.map { ($0 * 6).rounded() / 6 }
        case .focalLength: exposure.focalLength.flatMap { $0 >= 1 ? $0.rounded() : nil }
        }
    }

    /// Such as "ISO 200–800".
    func name(_ range: ClosedRange<Double>) -> String { self == .iso ? "ISO \(value(range))" : value(range) }

    /// The same where its name is already beside it.
    func value(_ range: ClosedRange<Double>) -> String {
        let (low, high) = (number(range.lowerBound), number(range.upperBound))
        let numbers = low == high ? low : self == .compensation ? "\(low) – \(high)" : "\(low)–\(high)"
        return switch self {
        case .iso: numbers
        case .aperture: "ƒ/\(numbers)"
        case .shutter: "\(numbers) s"
        case .compensation: "\(numbers) EV"
        case .focalLength: "\(numbers) mm"
        }
    }

    private func number(_ value: Double) -> String {
        if self == .shutter, value < 0.3 { return "1/\(Int((1 / value).rounded()))" }
        // ISO without the dot of thousands, as on cameras.
        let text = value.formatted(.number.precision(.fractionLength(0...1)).grouping(.never))
        return self == .compensation && value > 0 ? "+\(text)" : text
    }
}

/// What a filter is called, and what is chosen.
struct FilterLabel: View {
    let title: String
    /// Nil when it takes every photo.
    let value: String?

    var body: some View {
        LabeledContent {
            Text(value ?? "Any".translated).lineLimit(1).foregroundStyle(value == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
        } label: {
            Text(title)
        }
    }
}

/// A number in the filters, and below it two wheels for the lowest and the highest while it's open.
struct ExposureRows: View {
    let number: ExposureNumber
    /// Every number there is a photo of.
    let stops: [Double]
    /// Nil takes every photo, also the ones that don't say.
    @Binding var range: ClosedRange<Double>?
    @Binding var open: ExposureNumber?

    private var low: Double { range.flatMap { range in stops.first { $0 >= range.lowerBound } } ?? stops[0] }
    private var high: Double { max(low, range.flatMap { range in stops.last { $0 <= range.upperBound } } ?? stops[stops.count - 1]) }

    var body: some View {
        Button { withAnimation(.snappy) { open = open == number ? nil : number } } label: {
            FilterLabel(title: number.rawValue.translated, value: range == nil ? nil : number.value(low...high)).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("Filter: \(number.rawValue)")
        if open == number {
            HStack(spacing: 0) {
                // The other one moves along when they would cross.
                wheel("From", Binding { low } set: { choose($0, max($0, high)) })
                wheel("To", Binding { high } set: { choose(min(low, $0), $0) })
            }
            .id(number)
        }
    }

    private func wheel(_ title: LocalizedStringKey, _ value: Binding<Double>) -> some View {
        VStack(spacing: 0) {
            Text(title).font(.subheadline).foregroundStyle(.secondary).accessibilityHidden(true)
            Picker(title, selection: value) {
                ForEach(stops, id: \.self) { Text(number.value($0...$0)) }
            }
            .pickerStyle(.wheel)
            .frame(height: 130)
        }
        .frame(maxWidth: .infinity)
    }

    private func choose(_ low: Double, _ high: Double) {
        range = low == stops.first && high == stops.last ? nil : low...high
    }
}
