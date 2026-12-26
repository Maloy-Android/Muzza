import SwiftUI

struct MuzzaConfirmationRequest {
    let title: LocalizedStringKey
    let message: Text?
    let confirmTitle: LocalizedStringKey
    let action: () -> Void
}

private struct MuzzaConfirmationPresenter: ViewModifier {
    @Binding var request: MuzzaConfirmationRequest?

    func body(content: Content) -> some View {
        content.alert(
            request?.title ?? "Confirm",
            isPresented: Binding(
                get: { request != nil },
                set: { if !$0 { request = nil } }
            )
        ) {
            Button(request?.confirmTitle ?? "Confirm", role: .destructive) {
                let action = request?.action
                request = nil
                action?()
            }
            Button("Cancel", role: .cancel) {
                request = nil
            }
        } message: {
            if let message = request?.message {
                message
            }
        }
    }
}

extension View {
    func muzzaConfirmation(request: Binding<MuzzaConfirmationRequest?>) -> some View {
        modifier(MuzzaConfirmationPresenter(request: request))
    }
}
