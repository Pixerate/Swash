// Clicks once at a point on screen (in points, from the top left), then moves the pointer to a
// second point, out of the recorded area. Used by drive.js to give Swash's text view the keyboard.
// Usage: click <x> <y> <park x> <park y>
import CoreGraphics
import Foundation

let a = CommandLine.arguments.dropFirst().compactMap { Double($0) }
guard a.count == 4 else { FileHandle.standardError.write("usage: click x y parkX parkY\n".data(using: .utf8)!); exit(1) }
let at = CGPoint(x: a[0], y: a[1]), park = CGPoint(x: a[2], y: a[3])
for type in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
    CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: at, mouseButton: .left)?.post(tap: .cghidEventTap)
    usleep(60_000)
}
CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: park, mouseButton: .left)?.post(tap: .cghidEventTap)
