import SwiftUI

// Keep an input surface visible even inside macOS grouped Forms, whose automatic
// text-field style can otherwise blend into the surrounding row.
struct ScreenGuardTextFieldStyle: TextFieldStyle {
    func _body(configuration: TextField<Self._Label>) -> some View {
        configuration
            .labelsHidden()
            .textFieldStyle(.plain)
            .modifier(ScreenGuardInputSurface())
    }
}

/// The label belongs to the form row, outside the editable surface. Use a blank
/// native title so Form cannot move the label inside a custom field style.
struct ScreenGuardTextInput: View {
    let title: String
    @Binding var text: String
    var axis: Axis = .horizontal

    init(_ title: String, text: Binding<String>, axis: Axis = .horizontal) {
        self.title = title; _text = text; self.axis = axis
    }

    var body: some View {
        if axis == .vertical {
            VStack(alignment: .leading, spacing: 7) {
                Text(title)
                field
            }
        } else {
            LabeledContent { field.frame(minWidth: 180, maxWidth: 340) } label: { Text(title) }
        }
    }

    private var field: some View {
        TextField("", text: $text, axis: axis)
            .textFieldStyle(ScreenGuardTextFieldStyle())
            .multilineTextAlignment(.leading)
            .accessibilityLabel(title)
    }
}

struct ScreenGuardSecureInput: View {
    let title: String
    @Binding var text: String

    init(_ title: String, text: Binding<String>) { self.title = title; _text = text }

    var body: some View {
        LabeledContent {
            SecureField("", text: $text)
                .textFieldStyle(ScreenGuardTextFieldStyle())
                .multilineTextAlignment(.leading)
                .accessibilityLabel(title)
                .frame(minWidth: 180, maxWidth: 340)
        } label: { Text(title) }
    }
}

struct ScreenGuardSearchInput: View {
    let title: String
    @Binding var text: String
    init(_ title: String, text: Binding<String>) { self.title = title; _text = text }
    var body: some View {
        TextField("", text: $text, prompt: Text(title))
            .textFieldStyle(ScreenGuardTextFieldStyle())
            .accessibilityLabel(title)
    }
}

private struct ScreenGuardInputSurface: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        content
            .focused($focused)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(focused ? Color.accentColor : borderColor, lineWidth: focused ? 2 : 1)
                    .allowsHitTesting(false)
            }
            .opacity(isEnabled ? 1 : 0.6)
    }

    private var borderColor: Color { Color(white: colorScheme == .dark ? 0.62 : 0.48) }
}

extension View {
    func screenGuardEditorSurface() -> some View {
        scrollContentBackground(.hidden).modifier(ScreenGuardInputSurface())
    }
}
