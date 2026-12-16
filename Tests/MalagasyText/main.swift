// Checks MalagasyText.swift against the output of the original mg_text.py, recorded in cases.json.
//
//   swiftc Sources/FalooLite/MalagasyText.swift Tests/MalagasyText/main.swift -o mgcheck
//   ./mgcheck Tests/MalagasyText/cases.json [speech-case.txt]
//
// With a second argument it also writes the first case's tokens for Tests/Speech.
import Foundation

struct Case: Decodable {
    let text: String
    let normalized: String
    let ids: [Int64]?
    let stress: [Int64]?
    let unknown: [String]?
    let error: String?
}

struct CaseFile: Decodable {
    let source: String
    let cases: [Case]
}

func scalars(_ text: String) -> [UInt32] { text.unicodeScalars.map(\.value) }

let arguments = CommandLine.arguments
let file = try JSONDecoder().decode(CaseFile.self, from: Data(contentsOf: URL(fileURLWithPath: arguments[1])))
var failures = 0

for item in file.cases {
    let normalized = MalagasyText.normalize(item.text)
    if scalars(normalized) != scalars(item.normalized) {
        failures += 1
        print("Normalised text differs for \(item.text.debugDescription)\n  want \(item.normalized)\n  got  \(normalized)")
        continue
    }
    let tokens = MalagasyText.tokens(for: item.text)
    if item.error != nil {
        if let tokens {
            failures += 1
            print("Expected nothing to pronounce for \(item.text.debugDescription), got \(tokens.ids)")
        }
        continue
    }
    guard let tokens, let ids = item.ids, let stress = item.stress, let unknown = item.unknown else {
        failures += 1
        print("Got nothing to pronounce for \(item.text.debugDescription)")
        continue
    }
    if tokens.ids != ids || tokens.stress != stress || tokens.unknown != unknown {
        failures += 1
        print("Tokens differ for \(item.text.debugDescription)")
        print("  want ids \(ids)\n  got  ids \(tokens.ids)")
        print("  want stress \(stress)\n  got  stress \(tokens.stress)")
        print("  want unknown \(unknown), got \(tokens.unknown)")
    }
}

if arguments.count > 2, let first = file.cases.first, let tokens = MalagasyText.tokens(for: first.text) {
    let lines = [
        tokens.ids.map(String.init).joined(separator: " "),
        tokens.stress.map(String.init).joined(separator: " "),
        first.normalized,
    ]
    try (lines.joined(separator: "\n") + "\n").write(toFile: arguments[2], atomically: true, encoding: .utf8)
}

print("\(file.cases.count - failures) of \(file.cases.count) cases match \(file.source)")
exit(failures == 0 ? 0 : 1)
