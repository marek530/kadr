import SwiftUI

struct SettingsScreen: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var model: CameraModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Camera") {
                    Toggle("Grid", isOn: $settings.showsGrid)
                    Toggle("Automatic exposure adjustment", isOn: $settings.autoExposure)
                }
                Section {
                    Toggle("Soften background in portraits", isOn: $settings.backgroundBlur)
                } header: {
                    Text("Editing")
                } footer: {
                    Text("Applies to photos of one person when the outline is clear.")
                }
                Section {
                    Toggle("Show live readout", isOn: $settings.showsReadout)
                    LabeledContent("Ultra-wide lens", value: model.facts.hasUltraWide ? "Available" : "Not available")
                    LabeledContent("Zoom limit", value: String(format: "%.0f×", model.facts.maximumZoom))
                } header: {
                    Text("Diagnostics")
                } footer: {
                    Text("The readout shows the detected scene, the light level and how long each analysis took.")
                }
                Section("Privacy") {
                    Text("Analysis and editing run on this iPhone. Kadr has no account and never uploads anything.")
                        .font(.subheadline)
                }
            }
            .onChange(of: settings.autoExposure) { model.exposurePreferenceChanged() }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
        .preferredColorScheme(.dark)
    }
}
