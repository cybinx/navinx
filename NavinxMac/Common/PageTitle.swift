import SwiftUI

/// A page's own large title, for the iPhone views the Mac shares (the Admin's pages, M6): the iPhone's
/// `PageTitle`, at the Mac's page-heading size.
struct PageTitle: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.system(size: 26, weight: .bold))
            .accessibilityAddTraits(.isHeader)
            .padding(.horizontal, 16)
            .padding(.top, 3)
            .padding(.bottom, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
