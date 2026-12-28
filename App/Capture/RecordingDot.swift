import AVKit

/// Keep camera capture eligible for multitasking while a camera is recording.
@MainActor
final class RecordingDot {
    private var controller: AVPictureInPictureController?

    func arm(from source: UIView) {
        guard controller == nil, AVPictureInPictureController.isPictureInPictureSupported() else { return }
        let content = AVPictureInPictureVideoCallViewController()
        // iOS chooses the actual window size and may supply an opaque backdrop.
        content.preferredContentSize = CGSize(width: 1, height: 1)
        content.view.backgroundColor = .clear
        content.view.isOpaque = false

        let dot = UIView()
        dot.backgroundColor = .systemRed
        dot.layer.cornerRadius = 4
        dot.translatesAutoresizingMaskIntoConstraints = false
        dot.isAccessibilityElement = true
        dot.accessibilityLabel = "Recording"
        content.view.addSubview(dot)
        NSLayoutConstraint.activate([
            dot.widthAnchor.constraint(equalToConstant: 8),
            dot.heightAnchor.constraint(equalToConstant: 8),
            dot.centerXAnchor.constraint(equalTo: content.view.centerXAnchor),
            dot.centerYAnchor.constraint(equalTo: content.view.centerYAnchor)
        ])

        let pip = AVPictureInPictureController(contentSource: .init(
            activeVideoCallSourceView: source, contentViewController: content))
        pip.canStartPictureInPictureAutomaticallyFromInline = true
        controller = pip
    }

    func dismiss() {
        if controller?.isPictureInPictureActive == true { controller?.stopPictureInPicture() }
    }

    func disarm() {
        controller?.canStartPictureInPictureAutomaticallyFromInline = false
        dismiss()
        controller = nil
    }
}
