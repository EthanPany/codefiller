// Draws fake versions of Apple's code dialog (and a decoy) for the OCR test.
import Cocoa

func make(_ lines: [String], _ path: String) {
    let img = NSImage(size: NSSize(width: 520, height: 260))
    img.lockFocus()
    NSColor(white: 0.93, alpha: 1).setFill()
    NSRect(x: 0, y: 0, width: 520, height: 260).fill()
    var y: CGFloat = 210
    for (i, l) in lines.enumerated() {
        let font = i == 1 ? NSFont.boldSystemFont(ofSize: 30) : NSFont.systemFont(ofSize: 15)
        (l as NSString).draw(at: NSPoint(x: 30, y: y), withAttributes: [.font: font, .foregroundColor: NSColor.black])
        y -= i == 1 ? 55 : 30
    }
    img.unlockFocus()
    let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
}

let dir = CommandLine.arguments[1]
make(["Enable Password AutoFill", "499 645", "Enter this verification code in your browser", "to use Passwords with Chrome.", "Done"], dir + "/dialog.png")
make(["Enable Password AutoFill", "1234 5678", "Enter this verification code", "Done"], dir + "/eight-digits.png")
make(["Meeting at 499 645", "some other window", "Done"], dir + "/decoy.png")
