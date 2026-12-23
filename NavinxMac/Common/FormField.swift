import AppCore
import SwiftUI

/// The iPhone's `FormField` (`Navinx/Common/FormField.swift`) on the Mac: the same floating label, icon,
/// outlined or filled box, reveal button and error line; no keyboard types (a Mac has one keyboard).
struct FormField<Field: Hashable>: View {
    enum Style { case outlined, filled }

    let label: String
    let systemImage: String?
    @Binding var text: String
    let field: Field
    var focus: FocusState<Field?>.Binding
    var style: Style = .outlined
    var hint: String?
    var isSecure = false
    /// Add Server's eye shows the hidden state, the sign-in screen's the action (as on the iPhone).
    var eyeShowsHiddenState = false
    var contentType: NSTextContentType?
    var error: String?
    var identifier: String?

    @State private var revealed = false

    private var isFocused: Bool { focus.wrappedValue == field }
    private var floats: Bool { isFocused || !text.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 14) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 18))
                        .foregroundStyle(isFocused ? Palette.accent : .secondary)
                        .frame(width: 24)
                }
                VStack(alignment: .leading, spacing: 2) {
                    if floats {
                        Text(label)
                            .font(.system(size: 11))
                            .foregroundStyle(error != nil ? Color.red : isFocused ? Palette.accent : Palette.secondaryText)
                    }
                    input
                        .textFieldStyle(.plain)
                        .font(.system(size: 15))
                        .focused(focus, equals: field)
                        .autocorrectionDisabled()
                        .textContentType(contentType)
                        .accessibilityIdentifier(identifier ?? label)
                }
                if isSecure {
                    Button {
                        revealed.toggle()
                    } label: {
                        Image(systemName: (revealed != eyeShowsHiddenState) ? "eye.slash" : "eye")
                            .font(.system(size: 15))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(revealed ? "Hide password" : "Show password")
                }
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 46)
            .background { background }
            .contentShape(.rect)
            .onTapGesture { focus.wrappedValue = field }

            if let error {
                Text(error)
                    .font(.system(size: 11))
                    .foregroundStyle(.red)
                    .padding(.leading, 12)
            }
        }
    }

    @ViewBuilder private var input: some View {
        let prompt = Text(floats ? (hint ?? "") : label).foregroundStyle(Palette.secondaryText)
        if isSecure && !revealed {
            SecureField(label, text: $text, prompt: prompt)
        } else {
            TextField(label, text: $text, prompt: prompt)
        }
    }

    @ViewBuilder private var background: some View {
        let shape = RoundedRectangle(cornerRadius: 10)
        switch style {
        case .outlined:
            shape.strokeBorder(
                error != nil ? Color.red : isFocused ? Palette.accent : Color.primary.opacity(0.35),
                lineWidth: isFocused ? 2 : 1
            )
        case .filled:
            shape.fill(Palette.fieldFill)
                .overlay { if isFocused { shape.strokeBorder(Palette.accent, lineWidth: 2) } }
        }
    }
}

/// The iPhone's warning under a plain http:// address off the home network (C2).
struct InsecureHTTPWarning: View {
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.shield.fill")
                .font(.system(size: 15))
                .foregroundStyle(Color(hex: 0xFFC107))
            Text("Insecure HTTP: Passwords and streaming traffic are not encrypted over public networks. HTTPS is recommended.")
                .font(.system(size: 11))
                .foregroundStyle(Color(light: 0xFF6F00, dark: 0xFFE082))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(hex: 0xFFC107, opacity: 0.12), in: .rect(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Color(hex: 0xFFC107, opacity: 0.3)) }
    }
}
