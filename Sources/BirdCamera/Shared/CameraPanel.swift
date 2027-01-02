import BirdCameraCore
import SwiftUI

extension CaptureMode {
    var title: String { switch self { case .photo: "Photos"; case .video: "Videos"; case .timelapse: "Timelapse" } }
    var startTitle: String { "Start \(title)" }
    var explanation: String {
        switch self {
        case .photo: "One photo each time something moves."
        case .video: "About 15 seconds each time something moves. Uses more battery and space."
        case .timelapse: "One photo at regular intervals, whether or not something moves."
        }
    }
}

/// The camera's own settings, from the Adjust button.
struct CameraPanel<Extra: View>: View {
    @Environment(AppModel.self) private var model
    @ViewBuilder var extra: Extra

    var body: some View {
        Form {
            Section {
                Picker("Capture", selection: Binding(get: { model.mode }, set: { model.choose($0) })) {
                    ForEach(CaptureMode.allCases, id: \.self) { Text($0.title) }
                }
                .pickerStyle(.segmented).labelsHidden().disabled(model.changingCapture)
                if model.mode == .timelapse, model.settings != nil {
                    Picker("One photo every", selection: setting(\.timelapse.interval)) {
                        ForEach(intervals, id: \.self) { Text(captureInterval($0)) }
                    }
                }
            } footer: { Text(model.mode.explanation).frame(maxWidth: .infinity, alignment: .leading) }

            if let settings = model.settings {
                Section {
                    Picker("Sensitivity", selection: setting(\.sensitivity)) {
                        Text("Low").tag(CameraSettings.Sensitivity.less)
                        Text("Normal").tag(CameraSettings.Sensitivity.normal)
                        Text("High").tag(CameraSettings.Sensitivity.more)
                    }
                    .labelledSegments("Sensitivity").disabled(model.mode == .timelapse)
                    Toggle("Turn the picture upside down", isOn: setting(\.rotation))
                }
                Section {
                    Picker("Exposure", selection: setting(\.isManual)) { Text("Automatic").tag(false); Text("Manual").tag(true) }
                        .labelledSegments("Exposure")
                    if settings.isManual {
                        Picker("Shutter speed", selection: setting(\.shutterFraction)) {
                            ForEach(CameraSettings.shutterFractions, id: \.self) { Text(verbatim: "1/\($0) s") }
                        }
                        Picker("ISO", selection: setting(\.exposure.iso)) {
                            ForEach(isoValues, id: \.self) { Text(verbatim: $0 == 0 ? "Automatic" : "\($0)") }
                        }
                    }
                } footer: {
                    if settings.isManual { Text("Fast speeds freeze the wings but need sunlight. Use Live View to judge.").frame(maxWidth: .infinity, alignment: .leading) }
                }
            } else if model.link == .online {
                Section { HStack { ProgressView().controlSize(.small); Text("Asking the camera…").foregroundStyle(.secondary) } }
            } else if model.link == .offline {
                Section { Label("\(model.status). The other settings appear when the camera answers.", systemImage: "wifi.exclamationmark").foregroundStyle(.secondary) }
            } else {
                Section { HStack { ProgressView().controlSize(.small); Text(model.status).foregroundStyle(.secondary) } }
            }
            CardSection()
            extra
        }
        .formStyle(.grouped)
        #if os(macOS)
        .frame(width: 380).fixedSize(horizontal: false, vertical: true)
        #endif
        .task(id: Need(isOnline: model.link == .online, isMissing: model.settings == nil)) { await model.loadSettings() }
    }

    /// Also when the camera comes back while this is open.
    private struct Need: Equatable { let isOnline, isMissing: Bool }

    private func setting<Value>(_ path: WritableKeyPath<CameraSettings, Value>) -> Binding<Value> {
        Binding(get: { (model.settings ?? CameraSettings())[keyPath: path] },
                set: { value in
                    guard var new = model.settings else { return }
                    new[keyPath: path] = value
                    model.apply(new)
                })
    }

    /// The camera's own page can set values that aren't in these lists.
    private var intervals: [Int] { Set(CameraSettings.intervals + [model.settings?.timelapse.interval ?? 30]).sorted() }
    private var isoValues: [Int] { Set(CameraSettings.isoValues + [model.settings?.exposure.iso ?? 100]).sorted() }
}

private extension View {
    /// iOS drops the label of a segmented picker in a form.
    @ViewBuilder func labelledSegments(_ title: LocalizedStringKey) -> some View {
        #if os(macOS)
        pickerStyle(.segmented)
        #else
        modifier(Segments(title: title))
        #endif
    }
}

#if os(iOS)
/// At the largest text sizes the segments no longer fit next to their label: a menu does.
private struct Segments: ViewModifier {
    let title: LocalizedStringKey
    @Environment(\.dynamicTypeSize) private var size

    func body(content: Content) -> some View {
        if size.isAccessibilitySize { content.pickerStyle(.menu) } else {
            LabeledContent(title) { content.pickerStyle(.segmented).labelsHidden().fixedSize() }
        }
    }
}
#endif

private func captureInterval(_ seconds: Int) -> String {
    Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide))
}
