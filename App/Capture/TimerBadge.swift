import AVKit
import SwiftUI

/// iOS only lets a camera keep running behind other apps while a small floating window is showing.
/// That window ends up in the screen recording, so it is a slim timer instead of a second copy of your face.
@MainActor
final class TimerBadge: NSObject {
    private var controller: AVPictureInPictureController?
    private let label = UILabel()
    private var ticker: Timer?

    func arm(from view: UIView, since start: Date) {
        guard AVPictureInPictureController.isPictureInPictureSupported() else { return }
        disarm()
        let content = AVPictureInPictureVideoCallViewController()
        content.preferredContentSize = CGSize(width: 300, height: 100)
        content.view.backgroundColor = .black
        let dot = UIView()
        dot.backgroundColor = UIColor(named: "AccentColor")
        dot.layer.cornerRadius = 8
        label.font = .monospacedDigitSystemFont(ofSize: 30, weight: .semibold)
        label.textColor = .white
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.3
        let row = UIStackView(arrangedSubviews: [dot, label])
        row.spacing = 10
        row.alignment = .center
        row.translatesAutoresizingMaskIntoConstraints = false
        content.view.addSubview(row)
        NSLayoutConstraint.activate([
            dot.widthAnchor.constraint(equalToConstant: 16), dot.heightAnchor.constraint(equalToConstant: 16),
            row.centerXAnchor.constraint(equalTo: content.view.centerXAnchor),
            row.centerYAnchor.constraint(equalTo: content.view.centerYAnchor),
            row.widthAnchor.constraint(lessThanOrEqualTo: content.view.widthAnchor, constant: -16),
        ])
        let c = AVPictureInPictureController(contentSource: .init(activeVideoCallSourceView: view, contentViewController: content))
        c.canStartPictureInPictureAutomaticallyFromInline = true
        controller = c
        label.text = clock(Date().timeIntervalSince(start))
        ticker = .scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.label.text = clock(Date().timeIntervalSince(start)) }
        }
    }

    func dismiss() {
        if controller?.isPictureInPictureActive == true { controller?.stopPictureInPicture() }
    }

    func disarm() {
        dismiss()
        ticker?.invalidate()
        ticker = nil
        controller = nil
    }
}
