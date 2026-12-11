import SwiftUI

struct SettingsView: View {
    let engine: GridPlaybackEngine
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Swipe Up and Down", selection: Binding(
                        get: { engine.leftSwipeGestureMode },
                        set: { engine.setLeftSwipeGestureMode($0) }
                    )) {
                        ForEach(VerticalSwipeGestureMode.allCases, id: \.self) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                } header: {
                    Text("Gestures — Left Side")
                } footer: {
                    Text("Click and drag up or down on the left side of the window.")
                }

                Section {
                    Picker("Swipe Up and Down", selection: Binding(
                        get: { engine.rightSwipeGestureMode },
                        set: { engine.setRightSwipeGestureMode($0) }
                    )) {
                        ForEach(VerticalSwipeGestureMode.allCases, id: \.self) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                } header: {
                    Text("Gestures — Right Side")
                } footer: {
                    Text("Click and drag up or down on the right side of the window.")
                }

                Section {
                    Toggle("Pinch to Zoom", isOn: Binding(
                        get: { engine.isPinchToZoomEnabled },
                        set: { engine.setPinchToZoomEnabled($0) }
                    ))
                } header: {
                    Text("Zoom")
                } footer: {
                    Text("Zoom in on the entire screen with a trackpad pinch and drag to pan.")
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Settings")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .frame(minWidth: 440, minHeight: 360)
    }
}
