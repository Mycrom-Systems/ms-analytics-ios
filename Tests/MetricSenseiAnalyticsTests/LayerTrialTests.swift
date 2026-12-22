// A trial, never merged: prints the layers SwiftUI draws for common screens, to see what can be outlined.
#if canImport(UIKit) && os(iOS)
import SwiftUI
import UIKit
import XCTest

private struct Form1: View {
    @State var name = "Jane Typed"
    @State var pin = "4711"
    @State var on = true
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Short title").font(.title)
            Text("A longer paragraph of text that certainly wraps over several lines on a phone screen, so that line bars can be judged.")
            Text("Red \(Text("bold").bold()) mix").foregroundColor(.red)
            Button("Plain button") {}
            Button("Filled") {}.buttonStyle(.borderedProminent)
            RoundedRectangle(cornerRadius: 12).fill(Color.blue).frame(width: 120, height: 40)
            Text("On colour").padding().background(Color.green).cornerRadius(8)
            Image(systemName: "star.fill")
            Circle().stroke(Color.red).frame(width: 30, height: 30)
            TextField("Placeholder", text: $name)
            if #available(iOS 16.0, *) { TextField("Multi", text: $name, axis: .vertical) }
            SecureField("Pin", text: $pin)
            Toggle("Notify me", isOn: $on)
            Divider()
            Text("Group").drawingGroup()
            Text("Faded").opacity(0.5)
            Text("Blur").blur(radius: 2)
        }.padding()
    }
}

private struct List1: View {
    var body: some View {
        NavigationView {
            List(0..<6) { i in HStack { Image(systemName: "person"); Text("Row \(i)"); Spacer(); Text("$\(i)") } }
                .navigationTitle("Orders")
        }.navigationViewStyle(.stack)
    }
}

private struct Pad1: View {
    var body: some View {
        VStack { ForEach(0..<4) { r in HStack { ForEach(0..<3) { c in
            Button { } label: { Text("\(r * 3 + c)").font(.title).frame(width: 70, height: 70).background(Circle().fill(Color.gray.opacity(0.2))) }
        } } } }
    }
}

final class LayerTrialTests: XCTestCase {
    func dump(_ layer: CALayer, _ depth: Int, _ root: CALayer, _ count: inout Int) {
        count += 1
        let r = layer.convert(layer.bounds, to: root)
        var s = String(repeating: " ", count: depth) + String(describing: type(of: layer))
        s += String(format: " [%.1f %.1f %.1f %.1f]", r.minX, r.minY, r.width, r.height)
        if let d = layer.delegate { s += " d=\(String(describing: type(of: d)).prefix(60))" + ((d as? UIView)?.layer === layer ? " VIEW" : "") }
        if layer.contents != nil { s += " CONTENTS" }
        if let c = layer.backgroundColor { s += " bg=\(c.components?.map { String(format: "%.2f", $0) } ?? [])" }
        if layer.cornerRadius > 0 { s += " r=\(layer.cornerRadius)" }
        if layer.borderWidth > 0 { s += " bw=\(layer.borderWidth)" }
        if layer.opacity < 1 { s += " o=\(layer.opacity)" }
        if layer.isHidden { s += " HIDDEN" }
        if layer.mask != nil { s += " MASK" }
        if layer.masksToBounds { s += " CLIP" }
        if let sh = layer as? CAShapeLayer { s += " SHAPE fill=\(sh.fillColor?.components?.map { String(format: "%.2f", $0) } ?? [])" }
        print("L| " + s)
        for sub in layer.sublayers ?? [] { dump(sub, depth + 1, root, &count) }
    }

    func show<V: View>(_ name: String, _ view: V) {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = UIHostingController(rootView: view)
        window.isHidden = false
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        CATransaction.flush()
        print("L| ===== \(name) iOS \(UIDevice.current.systemVersion)")
        var n = 0
        let t = CACurrentMediaTime()
        dump(window.layer, 0, window.layer, &n)
        print("L| layers \(n) in \(Int((CACurrentMediaTime() - t) * 1000)) ms with printing")
        window.isHidden = true
    }

    func testForm() { show("form", Form1()) }
    func testList() { show("list", List1()) }
    func testPad() { show("pad", Pad1()) }
    func testRTLLarge() {
        show("rtl-xxl", Text("Hello there, a line that wraps a bit further")
            .environment(\.layoutDirection, .rightToLeft).environment(\.sizeCategory, .accessibilityExtraLarge))
    }
}
#endif
