// sectr-pointer move|click|doubleclick|rightclick|glide|glideclick|glidedoubleclick <x> <y>: synthetic pointer events at global points.
// "move" ends with a few small steps so tracking areas see real mouseMoved events.
// "glide" eases the pointer from where it is to the target over about 0.7 s (for screen recordings);
// "glideclick" glides, then clicks. "doubleclick" sends two clicks with click counts 1 and 2, like a real
// double click (Sectr: the first selects, the second opens a folder).
// Note: a first click on an inactive window only activates it; synthetic right-clicks don't open NSMenus.
import CoreGraphics
import Foundation

let args = CommandLine.arguments
guard args.count == 4, let x = Double(args[2]), let y = Double(args[3]) else {
    FileHandle.standardError.write("usage: sectr-pointer move|click|doubleclick|rightclick|glide|glideclick|glidedoubleclick <x> <y>\n".data(using: .utf8)!)
    exit(2)
}
let target = CGPoint(x: x, y: y)

func move(to p: CGPoint) {
    for i in 0..<6 {
        let step = CGPoint(x: p.x - Double(5 - i) * 4, y: p.y)
        CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: step, mouseButton: .left)?.post(tap: .cghidEventTap)
        usleep(40_000)
    }
}

func glide(to p: CGPoint) {
    let start = CGEvent(source: nil)?.location ?? p
    let steps = 42
    for i in 1...steps {
        let t = Double(i) / Double(steps)
        let e = t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2   // ease in-out
        let q = CGPoint(x: start.x + (p.x - start.x) * e, y: start.y + (p.y - start.y) * e)
        CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: q, mouseButton: .left)?.post(tap: .cghidEventTap)
        usleep(16_000)
    }
}

func press(_ down: CGEventType, _ up: CGEventType, _ button: CGMouseButton, count: Int64 = 1) {
    for type in [down, up] {
        let e = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: target, mouseButton: button)
        e?.setIntegerValueField(.mouseEventClickState, value: count)
        e?.post(tap: .cghidEventTap)
        usleep(80_000)
    }
}

/// Two quick clicks whose click counts are 1 and 2, so AppKit sees a real double click.
func doublePress() {
    press(.leftMouseDown, .leftMouseUp, .left, count: 1)
    usleep(60_000)
    press(.leftMouseDown, .leftMouseUp, .left, count: 2)
}

switch args[1] {
case "move": move(to: target)
case "click": move(to: target); press(.leftMouseDown, .leftMouseUp, .left)
case "glide": glide(to: target)
case "glideclick": glide(to: target); usleep(150_000); press(.leftMouseDown, .leftMouseUp, .left)
case "doubleclick": move(to: target); doublePress()
case "glidedoubleclick": glide(to: target); usleep(150_000); doublePress()
case "rightclick": move(to: target); press(.rightMouseDown, .rightMouseUp, .right)
default:
    FileHandle.standardError.write("unknown action \(args[1])\n".data(using: .utf8)!)
    exit(2)
}
