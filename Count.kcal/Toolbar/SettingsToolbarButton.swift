import SwiftUI

struct SettingsToolbarButton: View {

    @Binding var showSettings: Bool

    var body: some View {
        Button(action: openSettings) {
            Label("Settings", systemImage: "gearshape.fill")
                .foregroundStyle(Color("TextColor"))
                .fontWeight(.medium)
        }
        .labelStyle(.iconOnly)
    }

}

extension SettingsToolbarButton {

    private func openSettings() {
        showSettings = true
    }

}
