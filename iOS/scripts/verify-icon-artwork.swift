import AppKit
import Foundation

func samples(_ path: String) throws -> [Double] {
    let data = try Data(contentsOf: URL(fileURLWithPath: path))
    guard let image = NSBitmapImageRep(data: data) else { throw CocoaError(.fileReadCorruptFile) }
    var result = [Double]()
    for y in 0..<24 {
        for x in 0..<24 {
            guard let color = image.colorAt(x: (2*x+1)*image.pixelsWide/48,
                                            y: (2*y+1)*image.pixelsHigh/48)?.usingColorSpace(.sRGB)
            else { throw CocoaError(.fileReadCorruptFile) }
            result += [Double(color.redComponent), Double(color.greenComponent), Double(color.blueComponent)]
        }
    }
    return result
}

let reference = try samples(CommandLine.arguments[1])
for path in CommandLine.arguments.dropFirst(2) {
    let pixels = try samples(path)
    let difference = zip(reference, pixels).reduce(0.0) { $0 + abs($1.0 - $1.1) } / Double(reference.count)
    guard difference < 0.035 else {
        FileHandle.standardError.write(Data(("Incorrect iTamas artwork in " + path + "\n").utf8))
        exit(1)
    }
}
