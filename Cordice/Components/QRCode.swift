import CoreImage.CIFilterBuiltins
import SwiftUI
import UIKit

/// A crisp QR code for a string (sign-in by QR, «мой QR» in the profile, invites).
struct QRCodeView: View {
    var text: String
    var foreground: Color = Color(hex: 0x17163A)
    var background: Color = .white

    var body: some View {
        if let image = Self.image(text) {
            Image(uiImage: image)
                .interpolation(.none)
                .resizable()
                .scaledToFit()
                .colorMultiply(foreground == Color(hex: 0x17163A) ? .white : foreground)
                .padding(14)
                .background(background, in: RoundedRectangle(cornerRadius: Cd.Radius.lg, style: .continuous))
                .accessibilityLabel("QR-код")
        }
    }

    static func image(_ text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 12, y: 12))
        let colored = scaled.applyingFilter("CIFalseColor", parameters: [
            "inputColor0": CIColor(red: 0x17 / 255, green: 0x16 / 255, blue: 0x3A / 255),
            "inputColor1": CIColor(red: 1, green: 1, blue: 1),
        ])
        guard let cg = CIContext().createCGImage(colored, from: colored.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}
