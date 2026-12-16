import Foundation

/// The text front end of the MGVoca voice: Malagasy text to letter tokens with a stress feature.
///
/// A Swift port of `mg_text.py` (front end "mg-4") from Hugging Face `darioooooo0o/malagasy-tts-mgvoca`,
/// revision 9474e447c0a9b63b44fea19e833f2999038738bf, Apache-2.0, itself based on tiny-voca by n4ze3m (Apache-2.0).
/// Changes: written in Swift, and the alignment fields used for training are left out.
/// `Tests/MalagasyText` checks this port against the original's output.
///
/// Malagasy spelling is close to one letter per sound, so a token is one letter of the normalised text.
/// Stress comes from rules: a grave accent marks it; otherwise it falls on the penultimate vowel, or on the
/// antepenultimate before a weak final syllable (-ka, -tra, -na). Numbers are spelt out, units first.
/// The scanning works on Unicode scalars, as Python works on code points.
enum MalagasyText {
    struct Tokens: Equatable {
        var ids: [Int64]
        var stress: [Int64]
        /// Letters the voice has no token for; they are left out.
        var unknown: [String]
    }

    // MARK: Symbols (the model's table, in order)

    static let specials = ["<pad>", "<bos>", "<eos>", "<sp>", "<unk>"]
    static let punctuation = [",", ".", "?", "!", ";", ":", "\"", "'", "(", ")", "\u{2014}", "\u{2026}"]
    static let vowels = ["a", "e", "i", "y", "o", "\u{F4}", "u"]
    static let consonants = ["b", "d", "f", "g", "h", "j", "k", "l", "m", "n", "\u{F1}", "p", "r", "s", "t", "v", "z",
                             "c", "q", "w", "x"]
    static let phones = consonants + vowels
    static let symbols = specials + punctuation + phones

    private static let symbolID: [String: Int64] = {
        var table: [String: Int64] = [:]
        for (index, symbol) in symbols.enumerated() { table[symbol] = Int64(index) }
        return table
    }()
    private static let phoneSet = Set(phones)
    private static let vowelSet = Set(vowels)
    private static let punctuationScalars = Set(punctuation.map { $0.unicodeScalars.first! })
    private static let weakEndings = ["ka", "tra", "na"]

    /// Letter to token and the stress its accent gives. A grave accent marks stress; ô is a vowel of its own.
    private static let letters: [String: (String, Int64)] = {
        var table: [String: (String, Int64)] = [:]
        for phone in phones { table[phone] = (phone, 0) }
        let accented: [(String, String, Int64)] = [
            ("\u{E0}", "a", 1), ("\u{E1}", "a", 1), ("\u{E2}", "a", 0), ("\u{E4}", "a", 0),
            ("\u{E8}", "e", 1), ("\u{E9}", "e", 0), ("\u{EA}", "e", 0), ("\u{EB}", "e", 0),
            ("\u{EC}", "i", 1), ("\u{ED}", "i", 1), ("\u{EE}", "i", 0), ("\u{EF}", "i", 0),
            ("\u{1EF3}", "y", 1), ("\u{FD}", "y", 1),
            ("\u{F2}", "o", 1), ("\u{F3}", "o", 1), ("\u{F6}", "o", 0),
            ("\u{F9}", "u", 1), ("\u{FA}", "u", 1), ("\u{FB}", "u", 0), ("\u{FC}", "u", 0),
            ("\u{E7}", "s", 0), ("\u{14B}", "\u{F1}", 0),
        ]
        for (letter, token, stress) in accented { table[letter] = (token, stress) }
        return table
    }()

    private static let quotes: [Unicode.Scalar: String] = [
        "\u{2018}": "'", "\u{2019}": "'", "\u{201A}": "'", "\u{201B}": "'", "`": "'", "\u{B4}": "'",
        "\u{201C}": "\"", "\u{201D}": "\"", "\u{201E}": "\"", "\u{201F}": "\"", "\u{AB}": "\"", "\u{BB}": "\"",
        "\u{2013}": "\u{2014}", "\u{2015}": "\u{2014}", "[": "(", "{": "(", "]": ")", "}": ")",
    ]

    // MARK: Tokens

    /// The voice's input for one sentence, or nil when the text has nothing to pronounce.
    static func tokens(for text: String) -> Tokens? {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let normalised = normalize(text)
        var symbols = ["<bos>"]
        var stress: [Int64] = [0]
        var unknown: [String] = []

        for word in words(in: normalised) {
            if word.count == 1, punctuationScalars.contains(word[0]) {
                let mark = String(word[0])
                if symbols.last != mark {
                    symbols.append(mark)
                    stress.append(0)
                }
                continue
            }
            if let last = symbols.last, phoneSet.contains(last) || last == "<unk>" {
                symbols.append("<sp>")
                stress.append(0)
            }
            var found: [(String, Int64)] = []
            let lower = String(String.UnicodeScalarView(word)).lowercased()
            for scalar in lower.unicodeScalars {
                if scalar == "'" || scalar == "-" { continue }
                let letter = String(scalar)
                if let token = letters[letter] {
                    found.append(token)
                    continue
                }
                let base = String(String.UnicodeScalarView(
                    letter.decomposedStringWithCanonicalMapping.unicodeScalars.filter {
                        $0.properties.canonicalCombiningClass.rawValue == 0
                    }))
                if let token = letters[base] {
                    found.append(token)
                } else {
                    unknown.append(letter)
                }
            }
            for ((token, _), mark) in zip(found, wordStress(found)) {
                symbols.append(token)
                stress.append(mark)
            }
        }
        symbols.append("<eos>")
        stress.append(0)
        guard symbols.contains(where: { phoneSet.contains($0) }) else { return nil }
        return Tokens(ids: symbols.map { symbolID[$0] ?? 4 }, stress: stress, unknown: unknown)
    }

    /// Words (letters joined by ' or -) and single punctuation marks, as `re.findall` gives them.
    private static func words(in text: String) -> [[Unicode.Scalar]] {
        let scalars = Array(text.unicodeScalars)
        var result: [[Unicode.Scalar]] = []
        var index = 0
        while index < scalars.count {
            if isLetter(scalars[index]) {
                var end = index
                while end < scalars.count, isLetter(scalars[end]) { end += 1 }
                while end + 1 < scalars.count, scalars[end] == "'" || scalars[end] == "-", isLetter(scalars[end + 1]) {
                    end += 1
                    while end < scalars.count, isLetter(scalars[end]) { end += 1 }
                }
                result.append(Array(scalars[index..<end]))
                index = end
            } else {
                if punctuationScalars.contains(scalars[index]) { result.append([scalars[index]]) }
                index += 1
            }
        }
        return result
    }

    /// Python's `[^\W\d_]`: letters, and numeric characters that are not decimal digits.
    private static func isLetter(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter:
            return true
        default:
            if let type = scalar.properties.numericType, type != .decimal { return true }
            return false
        }
    }

    /// One stressed vowel per word of two or more vowels, unless an accent already marks stress.
    private static func wordStress(_ letters: [(String, Int64)]) -> [Int64] {
        if letters.contains(where: { $0.1 != 0 }) { return letters.map(\.1) }
        let tokens = letters.map(\.0)
        let nuclei = tokens.indices.filter { vowelSet.contains(tokens[$0]) }
        var marks = [Int64](repeating: 0, count: tokens.count)
        guard nuclei.count >= 2 else { return marks }
        let word = tokens.joined()
        var pick = nuclei.count - 2
        if nuclei.count >= 3 && weakEndings.contains(where: { word.hasSuffix($0) }) { pick = nuclei.count - 3 }
        marks[nuclei[pick]] = 1
        return marks
    }

    // MARK: Normalisation

    static func normalize(_ text: String) -> String {
        var value = text.precomposedStringWithCompatibilityMapping.precomposedStringWithCanonicalMapping
        value = String(value.unicodeScalars.map { quotes[$0] ?? String($0) }.joined())
        value = substitute(dots, in: value) { _ in "\u{2026}" }
        value = substitute(dashes, in: value) { _ in "\u{2014}" }
        value = expandNumbers(value)
        value = respell(value)
        value = substitute(spaces, in: value) { _ in " " }
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func regex(_ pattern: String, _ options: NSRegularExpression.Options = []) -> NSRegularExpression {
        // The patterns are constants, so a failure here is a programming error.
        try! NSRegularExpression(pattern: pattern, options: options)
    }

    private static let dots = regex(#"\.{3,}"#)
    private static let dashes = regex(#"-{2,}|\s-\s"#)
    private static let spaces = regex(#"\s+"#)
    private static let phonePattern = regex(#"\b0\d{2}(?: \d{2,3}){2,4}\b"#)
    private static let ordinalPattern = regex(#"\bfaha-?\s?(\d+)\b"#, .caseInsensitive)
    private static let abbreviationPattern = regex(#"\b(atoa|rtoa|rtsk|dr|pr)\.?(?=\s|$)"#, .caseInsensitive)
    private static let keptDotPattern = regex(#"\b(sns)\b"#, .caseInsensitive)
    private static let ariaryFirst = regex(#"\b(?:Ar|MGA)\.?\s?(\d[\d .,]*\d|\d)"#)
    private static let thousands = regex(#"\b\d{1,3}(?:[ .]\d{3})+\b"#)
    private static let datePattern = regex(#"\b(\d{1,2})[/.](\d{1,2})[/.](\d{2}|\d{4})\b"#)
    private static let ariaryAfter = regex(#"(\d)\s?(?:Ar|MGA)\b"#)
    private static let timePattern = regex(#"(\d{1,2})[:h](\d{2})"#)
    private static let percentPattern = regex(#"(\d+)\s?%"#)
    private static let numberPattern = regex(#"\d+(?:[.,]\d+)?"#)
    private static let separators = regex(#"[ .]"#)

    private static let abbreviations = ["atoa": "Andriamatoa", "rtoa": "Ramatoa", "rtsk": "Ramatoakely", "dr": "Dokotera",
                                        "pr": "Profesora"]
    private static let keptDot = ["sns": "sy ny sisa"]

    private static func expandNumbers(_ input: String) -> String {
        var text = input
        text = substitute(phonePattern, in: text) { groups in
            (groups[0] ?? "").split(separator: " ").map { group in
                group.hasPrefix("0")
                    ? group.unicodeScalars.map { units[digitValue($0)] }.joined(separator: " ")
                    : numberWords(integer(String(group)))
            }.joined(separator: ", ")
        }
        text = substitute(ordinalPattern, in: text) { ordinal(integer($0[1] ?? "")) }
        text = substitute(abbreviationPattern, in: text) { abbreviations[($0[1] ?? "").lowercased()] ?? ($0[0] ?? "") }
        text = substitute(keptDotPattern, in: text) { keptDot[($0[1] ?? "").lowercased()] ?? ($0[0] ?? "") }
        text = substitute(ariaryFirst, in: text) { ($0[1] ?? "") + " Ar" }
        text = substitute(thousands, in: text) { groups in
            let whole = groups[0] ?? ""
            return separators.stringByReplacingMatches(in: whole, range: NSRange(whole.startIndex..., in: whole), withTemplate: "")
        }
        text = substitute(datePattern, in: text, date)
        text = substitute(ariaryAfter, in: text) { ($0[1] ?? "") + " ariary" }
        text = substitute(timePattern, in: text) {
            "\(numberWords(integer($0[1] ?? ""))) ora sy \(numberWords(integer($0[2] ?? ""))) minitra"
        }
        text = substitute(percentPattern, in: text) { "\(numberWords(integer($0[1] ?? ""))) isan-jato" }
        text = substitute(numberPattern, in: text) { groups in
            let digits = (groups[0] ?? "").replacingOccurrences(of: " ", with: "")
            if let cut = digits.firstIndex(where: { $0 == "." || $0 == "," }) {
                let whole = String(digits[..<cut])
                let fraction = digits[digits.index(after: cut)...]
                return "\(numberWords(integer(whole))) faingo " + fraction.unicodeScalars.map { units[digitValue($0)] }.joined(separator: " ")
            }
            if digits.unicodeScalars.count <= 12 { return numberWords(integer(digits)) }
            return digits.unicodeScalars.map { units[digitValue($0)] }.joined(separator: " ")
        }
        return text
    }

    private static let months = ["Janoary", "Febroary", "Martsa", "Aprily", "Mey", "Jona", "Jolay", "Aogositra",
                                 "Septambra", "Oktobra", "Novambra", "Desambra"]

    private static func date(_ groups: [String?]) -> String {
        let day = integer(groups[1] ?? ""), month = integer(groups[2] ?? "")
        guard (1...31).contains(day), (1...12).contains(month) else { return groups[0] ?? "" }
        let yearText = groups[3] ?? ""
        var year = 0
        if !yearText.isEmpty { year = integer(yearText) + (yearText.unicodeScalars.count == 2 ? 2000 : 0) }
        let dayWords = day == 1 ? "voalohany" : numberWords(day)
        return "\(dayWords) \(months[month - 1])" + (year != 0 ? " \(numberWords(year))" : "")
    }

    // MARK: Numbers (units first: 21 = iraika amby roapolo)

    private static let units = ["aotra", "iray", "roa", "telo", "efatra", "dimy", "enina", "fito", "valo", "sivy"]
    private static let unitsJoined = ["", "iraika", "roa", "telo", "efatra", "dimy", "enina", "fito", "valo", "sivy"]
    private static let tens = ["", "folo", "roapolo", "telopolo", "efapolo", "dimampolo", "enimpolo", "fitopolo",
                               "valopolo", "sivifolo"]
    private static let hundreds = ["", "zato", "roanjato", "telonjato", "efajato", "dimanjato", "eninjato", "fitonjato",
                                   "valonjato", "sivinjato"]

    static func numberWords(_ n: Int) -> String {
        if n < 10 { return units[max(n, 0)] }
        var parts: [String] = []
        let u = n % 10, t = (n / 10) % 10, h = (n / 100) % 10
        let low: String
        if t == 1 && u != 0 {
            low = "\(unitsJoined[u]) ambin'ny folo"
        } else {
            let unit = u != 0 && (t != 0 || h != 0 || n >= 1000) ? unitsJoined[u] : (u != 0 ? units[u] : "")
            low = [unit, tens[t]].filter { !$0.isEmpty }.joined(separator: " amby ")
        }
        if !low.isEmpty { parts.append(low) }
        if h != 0 { parts.append(hundreds[h]) }
        let rest = n / 1000
        var big: [String] = []
        if rest != 0 {
            let k = rest % 10
            if k != 0 { big.append(k == 1 ? "arivo" : "\(units[k]) arivo") }
            for (value, word) in [(10, "alina"), (100, "hetsy")] {
                let d = (rest / value) % 10
                if d != 0 { big.append("\(d > 1 ? units[d] : "iray") \(word)") }
            }
            let millions = n / 1_000_000
            if millions != 0 { big.append("\(numberWords(millions)) tapitrisa") }
        }
        let joined = parts.joined(separator: n < 1000 ? " amby " : " sy ")
        return ([joined] + big).filter { !$0.isEmpty }.joined(separator: " sy ")
    }

    /// faha- and the number; numbers that start with a vowel elide (fahefatra); 1st is voalohany.
    static func ordinal(_ n: Int) -> String {
        if n == 1 { return "voalohany" }
        let words = numberWords(n)
        return "aeiouy".contains(words.first ?? " ") ? "fah" + words : "faha" + words
    }

    /// The value of a decimal digit in any script, as Python's int() reads it.
    private static func digitValue(_ scalar: Unicode.Scalar) -> Int {
        Int(scalar.properties.numericValue ?? 0)
    }

    private static func integer(_ text: String) -> Int {
        var value = 0
        for scalar in text.unicodeScalars {
            let (product, overflow) = value.multipliedReportingOverflow(by: 10)
            if overflow { return value }
            value = product + digitValue(scalar)
        }
        return value
    }

    // MARK: Respelling (French and English words as Malagasy speakers say them)

    private static let respellings: [(String, String)] = [
        ("param\u{E8}tres", "param\u{E8}tra"), ("param\u{E8}tre", "param\u{E8}tra"), ("parametres", "param\u{E8}tra"),
        ("wifi", "waify"), ("wi-fi", "waify"), ("bluetooth", "blotota"), ("email", "imely"), ("e-mail", "imely"),
        ("mail", "mely"), ("whatsapp", "watsapy"), ("facebook", "fesboky"), ("messenger", "mesenjera"),
        ("mvola", "emvola"), ("orange", "oranjy"), ("money", "mony"), ("airtel", "ertely"), ("telma", "telma"),
        ("cr\u{E9}dit", "kredy"), ("credit", "kredy"), ("code", "kaody"), ("pin", "piny"), ("promo", "pir\u{F4}m\u{F4}"),
        ("panier", "panie"), ("ok", "okey"), ("okay", "okey"), ("internet", "internety"), ("application", "aplikasi\u{F4}"),
        ("app", "apy"), ("mode", "m\u{F4}da"), ("bonjour", "bonjora"), ("merci", "mersy"), ("taxi", "taksy"),
        ("gps", "jy py esy"), ("sms", "esy emy esy"), ("pdf", "py dy efa"), ("selfie", "selfy"), ("video", "vid\u{E9}o"),
        ("vid\u{E9}o", "vide\u{F4}"), ("photo", "f\u{F4}t\u{F4}"), ("contact", "k\u{F4}ntakta"), ("menu", "meny"),
        ("kg", "kilao"), ("km", "kilometatra"), ("cm", "santimetatra"), ("mn", "minitra"),
    ]
    private static let respellTable = Dictionary(respellings, uniquingKeysWith: { first, _ in first })
    private static let respellPattern: NSRegularExpression = {
        let keys = respellings.map { $0.0 }.enumerated()
            .sorted { $0.element.count != $1.element.count ? $0.element.count > $1.element.count : $0.offset < $1.offset }
            .map { NSRegularExpression.escapedPattern(for: $0.element) }
        return regex(#"(?<![\w-])("# + keys.joined(separator: "|") + #")(?![\w-])"#, .caseInsensitive)
    }()

    private static func respell(_ text: String) -> String {
        substitute(respellPattern, in: text) { groups in
            let word = groups[0] ?? ""
            return respellTable[word.lowercased()] ?? word
        }
    }

    // MARK: Regular expressions

    /// Replaces every match left to right, as Python's re.sub does with a function. Groups that did not take part are nil.
    private static func substitute(_ pattern: NSRegularExpression, in text: String,
                                   _ replacement: ([String?]) -> String) -> String {
        let source = text as NSString
        var output = ""
        var last = 0
        for match in pattern.matches(in: text, range: NSRange(location: 0, length: source.length)) {
            output += source.substring(with: NSRange(location: last, length: match.range.location - last))
            var groups: [String?] = []
            for index in 0..<match.numberOfRanges {
                let range = match.range(at: index)
                groups.append(range.location == NSNotFound ? nil : source.substring(with: range))
            }
            output += replacement(groups)
            last = match.range.location + match.range.length
        }
        output += source.substring(from: last)
        return output
    }
}
