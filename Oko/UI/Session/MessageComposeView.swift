import MessageUI
import SwiftUI

/// Presents a pre-filled `MFMessageComposeViewController`. The user taps Send.
struct MessageComposeView: UIViewControllerRepresentable {
    let request: MessageComposeRequest
    let onFinish: (MessageComposeRequest.Delivery) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onFinish: onFinish) }

    func makeUIViewController(context: Context) -> MFMessageComposeViewController {
        let controller = MFMessageComposeViewController()
        controller.recipients = request.recipients
        controller.body = request.body
        controller.messageComposeDelegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ uiViewController: MFMessageComposeViewController, context: Context) {}

    final class Coordinator: NSObject, MFMessageComposeViewControllerDelegate {
        let onFinish: (MessageComposeRequest.Delivery) -> Void
        private var finished = false

        init(onFinish: @escaping (MessageComposeRequest.Delivery) -> Void) {
            self.onFinish = onFinish
        }

        func messageComposeViewController(_ controller: MFMessageComposeViewController, didFinishWith result: MessageComposeResult) {
            guard !finished else { return }
            finished = true
            switch result {
            case .sent: onFinish(.sent)
            case .failed: onFinish(.failed)
            default: onFinish(.cancelled)
            }
        }
    }
}
