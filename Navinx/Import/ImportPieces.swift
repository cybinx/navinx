import SwiftUI

// The import's pieces drawn at the iPhone's sizes (moved out of `ImportFlowView.swift` in M6, unchanged, when the
// flow was shared with the Mac, which has its own at a Mac's sizes).

/// The step's one button at the bottom, full width, with a line under it.
struct ImportBottomBar: View {
    let title: String
    let isEnabled: Bool
    let note: String?
    let identifier: String
    let action: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            Button(action: action) {
                Text(title)
                    .font(.system(size: 16, weight: .semibold))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent)
            .tint(Palette.accent)
            .disabled(!isEnabled)
            .accessibilityIdentifier(identifier)
            if let note {
                Text(note)
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.secondaryText)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .background(Palette.background)
    }
}

extension View {
    /// A step's explaining text, as the import page's.
    func importNote() -> some View {
        font(.system(size: 15))
            .foregroundStyle(Palette.secondaryText)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
    }
}
