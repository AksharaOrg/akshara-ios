import Foundation
import CoreGraphics
import SQLite3

// Reproduce UIKit's Objective-C nil document ID before an input session is
// attached, after detachment, and while a different field becomes current.
final class DocumentIdentityProxyFixture: NSObject {
    @objc var documentIdentifier: NSUUID?
}
do {
    let proxy = DocumentIdentityProxyFixture()
    precondition(KeyboardDocumentIdentity.read(from: proxy) == nil)
    let document = UUID()
    proxy.documentIdentifier = document as NSUUID
    precondition(KeyboardDocumentIdentity.read(from: proxy) == document)
    proxy.documentIdentifier = nil
    precondition(KeyboardDocumentIdentity.read(from: proxy) == nil)
    let nextDocument = UUID()
    proxy.documentIdentifier = nextDocument as NSUUID
    precondition(KeyboardDocumentIdentity.read(from: proxy) == nextDocument)
}
print("Document identity bridges safely before attachment, after detachment and across fields")

// Existing composition fixtures describe the classic engine. Restore the user's choice afterwards.
let originalPhoneticV2 = KeyboardPreferences.defaults.object(forKey: KeyboardPreferences.smartPhoneticV2Key)
KeyboardPreferences.defaults.set(false, forKey: KeyboardPreferences.smartPhoneticV2Key)
KeyboardPreferences.reload()
defer {
    if let originalPhoneticV2 { KeyboardPreferences.defaults.set(originalPhoneticV2, forKey: KeyboardPreferences.smartPhoneticV2Key) }
    else { KeyboardPreferences.defaults.removeObject(forKey: KeyboardPreferences.smartPhoneticV2Key) }
    KeyboardPreferences.reload()
}

// Overlapping keys share a preview, but only its current owner can hide it.
do {
    let first = NSObject(), second = NSObject()
    var owner = KeyboardPressOwner()
    owner.claim(ObjectIdentifier(first))
    owner.claim(ObjectIdentifier(second))
    precondition(!owner.release(ObjectIdentifier(first)))
    precondition(owner.release(ObjectIdentifier(second)))
    precondition(!owner.release(ObjectIdentifier(second)))
    owner.claim(ObjectIdentifier(first))
    owner.reset() // Layout teardown/dismissal invalidates both lifts.
    precondition(!owner.release(ObjectIdentifier(first)))
}

// Exercise actual pending-action state across overlapping input callbacks,
// obsolete queue closures, field changes, callbacks with nil IDs and teardown.
do {
    struct Context: Equatable { var document: UUID?; var edit = 0; var layout = 0 }
    var context = Context(document: UUID())
    var pending = DeferredKeyboardAction<Context>()
    var text = "ab"
    func drain(_ token: UInt64? = nil) {
        if pending.take(token: token, context: context) {
            text.removeLast()
            context.edit += 1
        }
    }
    let first = pending.enqueue(context: context)
    drain() // New letter begins before the first queued closure runs.
    text += "c"; context.edit += 1
    drain(first)
    precondition(text == "ac")
    let second = pending.enqueue(context: context)
    drain() // A second Delete must preserve the first deletion.
    let third = pending.enqueue(context: context)
    drain(second) // Old closure must leave the new action pending.
    precondition(pending.hasPending && text == "a")
    drain(third)
    precondition(text.isEmpty && !pending.hasPending)
    text = "new field"
    let previousField = pending.enqueue(context: context)
    context.document = UUID()
    drain(previousField)
    precondition(text == "new field")
    let previousLayout = pending.enqueue(context: context)
    context.layout += 1
    drain(previousLayout)
    precondition(text == "new field")
    context.document = nil
    let reset = pending.enqueue(context: context)
    pending.cancel() // Host callback or dismissal with no document identifier.
    drain(reset)
    precondition(text == "new field")
    let interveningEdit = pending.enqueue(context: context)
    context.edit += 1
    drain(interveningEdit)
    precondition(text == "new field")
}

do {
    let bounds = CGRect(x: 0, y: 0, width: 228, height: 52)
    let anchor = CGRect(x: 4, y: 59, width: 44, height: 44)
    var picker = AlternatePickerSelection(count: 5)
    picker.update(at: CGPoint(x: 49, y: 25), bounds: bounds, anchor: anchor)
    precondition(picker.selectedIndex == 0, "Small boundary drift changed the alternate")
    picker.update(at: CGPoint(x: 56, y: 25), bounds: bounds, anchor: anchor)
    precondition(picker.selectedIndex == 1)
    picker.update(at: CGPoint(x: 47, y: 25), bounds: bounds, anchor: anchor)
    precondition(picker.selectedIndex == 1, "Reverse drift flickered across the boundary")
    picker.update(at: CGPoint(x: 40, y: 75), bounds: bounds, anchor: anchor)
    precondition(picker.selectedIndex == 0, "The held key/corridor must stay usable")
    picker.update(at: CGPoint(x: 500, y: 25), bounds: bounds, anchor: anchor)
    precondition(picker.selectedIndex == nil, "A distant release selected an end alternate")
    picker.update(at: CGPoint(x: 116, y: 25), bounds: bounds, anchor: anchor)
    precondition(picker.selectedIndex == 2, "Returning to the popup must restore selection")
    picker.update(at: CGPoint(x: 116, y: 220), bounds: bounds, anchor: anchor)
    precondition(picker.selectedIndex == nil)
    picker.update(at: CGPoint(x: CGFloat.nan, y: 25), bounds: bounds, anchor: anchor)
    precondition(picker.selectedIndex == nil)
    var empty = AlternatePickerSelection(count: 0)
    empty.update(at: .zero, bounds: .zero, anchor: .zero)
    precondition(empty.selectedIndex == nil)
    var clamped = AlternatePickerSelection(count: 8, selectedIndex: 7)
    clamped.update(at: CGPoint(x: 120, y: 75), bounds: CGRect(x: 0, y: 0, width: 340, height: 52),
                   anchor: CGRect(x: 100, y: 59, width: 44, height: 44))
    precondition(clamped.selectedIndex == 7, "A stationary hold selected an accent after screen clamping")
}
print("Overlapping preview ownership, deferred Delete ordering/invalidation and alternate intent passed")

// Operation-scoped snapshots reuse nil as well as text; every mutation or
// callback must invalidate before a subsequent authoritative read.
do {
    var beforeReads = 0, afterReads = 0, selectionReads = 0
    var before: String? = "ක"
    let snapshot = DocumentContextSnapshot(before: { beforeReads += 1; return before },
        after: { afterReads += 1; return nil }, selection: { selectionReads += 1; return nil })
    precondition(snapshot.before == "ක" && snapshot.before == "ක" && beforeReads == 1)
    precondition(snapshot.after == nil && snapshot.after == nil && afterReads == 1)
    precondition(snapshot.selection == nil && snapshot.selection == nil && selectionReads == 1)
    before = "කා"
    snapshot.invalidate()
    precondition(snapshot.before == "කා" && beforeReads == 2 && snapshot.generation == 1)
    snapshot.invalidate() // Host reset during an extension-owned mutation.
    before = ""
    precondition(snapshot.before == "" && beforeReads == 3 && snapshot.generation == 2)
    let nextOperation = DocumentContextSnapshot(before: { beforeReads += 1; return before },
        after: { nil }, selection: { nil })
    precondition(nextOperation.before == "" && beforeReads == 4)
}

// A blocked active job must not build up obsolete pending work.
do {
    let worker = LatestRequestWorker(label: "lk.org.akshara.latest-test")
    let began = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
    let finished = DispatchSemaphore(value: 0)
    let lock = NSLock()
    var delivered: [Int] = []
    worker.submit { began.signal(); release.wait() }
    precondition(began.wait(timeout: .now() + 5) == .success)
    for value in 0..<100 {
        worker.submit { lock.lock(); delivered.append(value); lock.unlock(); finished.signal() }
    }
    release.signal()
    precondition(finished.wait(timeout: .now() + 5) == .success)
    lock.lock(); precondition(delivered == [99]); lock.unlock()
}
print("Document snapshots and bounded latest-request worker passed")

do {
    let document = UUID()
    let identity = SinhalaCorrectionIdentity(document: document, generation: 1, word: "වරද",
        mode: .smartPhonetic, language: .sinhala, protectionRevision: 0)
    let ready = ReadySinhalaCorrection(identity: identity,
        result: .init(suggestions: [], replacement: "නිවැරදි"))
    precondition(ready.replacement(for: identity) == "නිවැරදි")
    let stale = [
        SinhalaCorrectionIdentity(document: UUID(), generation: 1, word: "වරද", mode: .smartPhonetic, language: .sinhala, protectionRevision: 0),
        .init(document: document, generation: 2, word: "වරද", mode: .smartPhonetic, language: .sinhala, protectionRevision: 0),
        .init(document: document, generation: 1, word: "වචනය", mode: .smartPhonetic, language: .sinhala, protectionRevision: 0),
        .init(document: document, generation: 1, word: "වරද", mode: .sls, language: .sinhala, protectionRevision: 0),
        .init(document: document, generation: 1, word: "වරද", mode: .smartPhonetic, language: .english, protectionRevision: 0),
        .init(document: document, generation: 1, word: "වරද", mode: .smartPhonetic, language: .sinhala, protectionRevision: 1)
    ]
    precondition(stale.allSatisfy { ready.replacement(for: $0) == nil })
    let unavailable: ReadySinhalaCorrection? = nil
    precondition(unavailable?.replacement(for: identity) == nil)
    // Rail visibility is deliberately absent from correction eligibility.
}
print("Ready-only correction rejects stale sessions and works independently of rail visibility")

let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let fixtureURL = root.appendingPathComponent("Scripts/SinhalaPredictionFixture.tsv")
let frequencyURL = root.appendingPathComponent("AksharaKeyboard/Resources/SinhalaFrequencyModel.tsv")
let nextWordURL = root.appendingPathComponent("AksharaKeyboard/Resources/SinhalaNextWordModel.tsv")
let trigramURL = root.appendingPathComponent("AksharaKeyboard/Resources/SinhalaTrigramModel.tsv")
let sentenceStartURL = root.appendingPathComponent("AksharaKeyboard/Resources/SinhalaSentenceStartModel.tsv")
let suiteName = "lk.org.akshara.prediction-fixture"
let defaults = UserDefaults(suiteName: suiteName)!
defaults.removePersistentDomain(forName: suiteName)

let provider = SinhalaFrequencyListPredictionProvider(
    modelURL: frequencyURL,
    nextWordURL: nextWordURL,
    trigramURL: trigramURL,
    sentenceStartURL: sentenceStartURL,
    defaults: defaults
)
let fixture = try String(contentsOf: fixtureURL, encoding: .utf8)
var passed = true

for line in fixture.split(whereSeparator: \.isNewline) where !line.hasPrefix("#") {
    let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
    guard fields.count == 3 else {
        fputs("Malformed fixture line: \(line)\n", stderr)
        passed = false
        continue
    }
    let prefix = String(fields[0])
    let precedingWords = fields[1].isEmpty ? [] : fields[1].split(separator: " ").map(String.init)
    let expected = fields[2].split(separator: ",").map(String.init)
    let actual = provider.candidates(for: .init(
        composingText: prefix,
        precedingWords: precedingWords,
        maximumResults: expected.count
    )).map(\.text)
    guard actual == expected else {
        fputs("FAIL prefix=\(prefix) context=\(fields[1]): expected \(expected), got \(actual)\n", stderr)
        passed = false
        continue
    }
}

guard passed else { exit(1) }
print("Sinhala prediction fixtures passed")

let firstHop = provider.candidates(for: .init(
    composingText: "",
    precedingWords: ["අතර"],
    maximumResults: 3
)).map(\.text)
let secondHop = provider.candidates(for: .init(
    composingText: "",
    precedingWords: firstHop.first.map { [$0] } ?? [],
    maximumResults: 3
)).map(\.text)
guard !firstHop.isEmpty else {
    fputs("FAIL chained next-word: missing first hop after අතර\n", stderr)
    exit(1)
}
guard !secondHop.isEmpty else {
    fputs("FAIL chained next-word: missing second hop after \(firstHop[0])\n", stderr)
    exit(1)
}
guard secondHop != firstHop else {
    fputs("FAIL chained next-word: second hop repeated \(firstHop)\n", stderr)
    exit(1)
}
guard !secondHop.contains(firstHop[0]) else {
    fputs("FAIL chained next-word: repeated committed word \(firstHop[0]) in \(secondHop)\n", stderr)
    exit(1)
}
print("Sinhala chained next-word predictions passed (\(firstHop[0]) → \(secondHop.joined(separator: ",")))")

// Exercise the controller's request gate as well as the provider. Empty
// composition is a valid next-word request after Space or a candidate tap.
do {
    let blank = SinhalaPredictionRequest(composingText: "", precedingWords: [], maximumResults: 3)
    precondition(!blank.hasInputContext, "Blank fields must not show sentence openers")
    precondition(SinhalaPredictionRequest(composingText: "පො", precedingWords: [], maximumResults: 3).hasInputContext)
    for preceding in [["අතර"], ["එක"], ["එක", "පොඩියට"]] {
        let request = SinhalaPredictionRequest(composingText: "", precedingWords: preceding, maximumResults: 3)
        precondition(request.hasInputContext, "Next-word request blocked after \(preceding)")
        let ranked = provider.candidates(for: request).map(\.text)
        precondition(!ranked.isEmpty && !ranked.contains(preceding.last!))
        let displayed = SinhalaCandidateRanking.words(composingText: "", ranked: ranked, corrections: [])
        precondition(CandidateRailLayout.words(typed: "", ranked: displayed)[1] == ranked.first,
            "Next-word centre slot lost its first bigram/trigram result")
        let nextRequest = SinhalaPredictionRequest(composingText: "",
            precedingWords: Array((preceding + [ranked[0]]).suffix(2)), maximumResults: 3)
        precondition(nextRequest.hasInputContext && !provider.candidates(for: nextRequest).isEmpty,
            "Next-word suggestion chain stopped after a selection")
    }
    precondition(!blank.hasInputContext, "New empty-field request reused preceding context")
    print("Empty-field suppression, next-word request eligibility and contextual rail chains passed")
}

var autocorrectPassed = true
func expectAutocorrect(_ condition: Bool, label: String) {
    guard condition else {
        fputs("FAIL autocorrect \(label)\n", stderr)
        autocorrectPassed = false
        return
    }
}

let autocorrectURL = root.appendingPathComponent("AksharaKeyboard/Resources/SinhalaAutocorrect.lexicon")
let autocorrect = SinhalaAutocorrectionService(artifactURL: autocorrectURL)
expectAutocorrect(autocorrect.isVerified("ගෙදර"), label: "verified word")
expectAutocorrect(autocorrect.correction(for: "ගෙදරා") == "ගෙදර", label: "one extra grapheme")
expectAutocorrect(autocorrect.correction(for: "ගෙදර") == nil, label: "verified word unchanged")
expectAutocorrect(autocorrect.correction(for: "abc") == nil, label: "Latin excluded")
expectAutocorrect(autocorrect.suggestions(for: "ගෙදරා").first?.text == "ගෙදර", label: "correction suggestion")
for word in ["විද්‍යාව", "ක්‍රියා", "ක්‍රමයේ", "අධ්‍යාපන", "ප්‍රශ්න", "ශ්‍රී"] {
    expectAutocorrect(autocorrect.isVerified(word), label: "joined verified spelling \(word)")
    expectAutocorrect(autocorrect.correction(for: word) == nil, label: "joined spelling retained \(word)")
}
expectAutocorrect(autocorrect.correction(for: "විද්යාව") == "විද්‍යාව", label: "missing yansaya join")
expectAutocorrect(autocorrect.correction(for: "ක්රියා") == "ක්‍රියා", label: "missing rakaransaya join")
expectAutocorrect(autocorrect.correction(for: "කර්‍මයේ") == nil, label: "optional repaya retained")
expectAutocorrect(autocorrect.correction(for: "අක්‍ෂර") == nil, label: "classical conjunct retained")
guard autocorrectPassed else { exit(1) }
print("Sinhala autocorrect fixtures passed")

// A live prefix is not yet a misspelling. The old controller put every
// correction before completions, and learned one-edit words could also evict
// them from the provider's bounded result set.
do {
    func display(_ prefix: String, after context: [String] = ["එක"], limit: Int = 3) -> [String] {
        SinhalaCandidateRanking.words(composingText: prefix,
            ranked: provider.candidates(for: .init(composingText: prefix, precedingWords: context,
                maximumResults: limit)).map(\.text),
            corrections: autocorrect.suggestions(for: prefix).map(\.text), maximumResults: limit)
    }
    precondition(autocorrect.suggestions(for: "පොඩිය").first?.text == "වැඩිය",
        "The reported spelling-correction collision was not reproduced")
    for prefix in ["පොඩි", "පොඩිය"] {
        precondition(display(prefix).first == "පොඩියට", "Reported prefix \(prefix): \(display(prefix))")
        for context in [[], ["එක"], ["මම", "එක"]] {
            let ranked = provider.candidates(for: .init(composingText: prefix, precedingWords: context,
                maximumResults: 3)).map(\.text)
            precondition(display(prefix, after: context).first == ranked.first,
                "Contextual completion displaced by a correction")
        }
    }
    let suite = "lk.org.akshara.prefix-priority.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    // Force the unrelated near-match to have a much higher personal/context score.
    defaults.set(["වැඩිය": 1000], forKey: "prediction.learnedWords.v1")
    defaults.set(["එක": ["වැඩිය": 1000]], forKey: "prediction.learnedBigrams.v1")
    let learnedProvider = SinhalaFrequencyListPredictionProvider(modelURL: frequencyURL,
        nextWordURL: nextWordURL, trigramURL: trigramURL, sentenceStartURL: nil, defaults: defaults)
    for limit in [1, 2, 3, 24] {
        let ranked = learnedProvider.candidates(for: .init(composingText: "පොඩිය",
            precedingWords: ["එක"], maximumResults: limit)).map(\.text)
        precondition(ranked.first == "පොඩියට", "Learned near-match displaced a completion at limit \(limit)")
        var reachedFallback = false
        for word in ranked {
            if !SinhalaEngine.hasUnicodeScalarPrefix(word, "පොඩිය") { reachedFallback = true }
            else { precondition(!reachedFallback, "Completions must precede every fuzzy learned match") }
        }
    }
    precondition(display("ගෙදරා").first == "ගෙදර", "Typo correction without completions regressed")
    precondition(display("විද්යාව").first == "විද්‍යාව", "Joined-letter correction regressed")
    precondition(SinhalaCandidateRanking.words(composingText: "ක", ranked: ["කා", "කාරය"],
        corrections: ["ගා", "කා"]) == ["කා", "කාරය", "ගා"], "Scalar prefix/deduplication regressed")
    precondition(SinhalaCandidateRanking.words(composingText: "ක්‍", ranked: ["ක්‍ෂර"],
        corrections: ["අක්‍ෂර"]).first == "ක්‍ෂර", "Partial conjunct lost its completion")
    precondition(SinhalaCandidateRanking.words(composingText: "පොඩිය", ranked: ["පොඩියට"],
        corrections: ["වැඩිය"], maximumResults: 0).isEmpty)
    // Audit every proper grapheme prefix (three or more letters) in the
    // bundled corpus, covering where spelling suggestions first become eligible.
    let rows = try String(contentsOf: frequencyURL, encoding: .utf8)
    var prefixes = Set<String>()
    for row in rows.split(whereSeparator: \.isNewline) where !row.hasPrefix("#") {
        let word = String(row.split(separator: "\t")[0])
        let letters = Array(word)
        guard letters.count > 3 else { continue }
        for length in 3..<letters.count { prefixes.insert(String(letters.prefix(length))) }
    }
    var collisions = 0
    for prefix in prefixes.sorted() {
        let ranked = provider.candidates(for: .init(composingText: prefix, precedingWords: ["එක"], maximumResults: 3)).map(\.text)
        precondition(!ranked.isEmpty && ranked.allSatisfy { SinhalaEngine.hasUnicodeScalarPrefix($0, prefix) },
            "Corpus completion missing for \(prefix)")
        let corrections = autocorrect.suggestions(for: prefix).map(\.text)
        let merged = SinhalaCandidateRanking.words(composingText: prefix, ranked: ranked, corrections: corrections)
        precondition(merged.first == ranked.first, "Correction displaced corpus completion for \(prefix)")
        if corrections.contains(where: { !SinhalaEngine.hasUnicodeScalarPrefix($0, prefix) }) { collisions += 1 }
    }
    print("Sinhala prefix priority passed: \(prefixes.count) corpus prefixes, \(collisions) spelling collisions, bounded learned rankings and correction fallbacks")
}

// A swap of complete Sinhala graphemes may be suggested, but never expands
// automatic correction. Include a conjunct containing a joiner.
do {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".lexicon")
    defer { try? FileManager.default.removeItem(at: url) }
    let verified = ["ගෙදර", "ක්‍රමයේ"]
    var data = Data("AKSHARA_AUTOCORRECT_V1\0".utf8)
    func appendInteger(_ value: Int, bytes: Int) {
        for index in 0..<bytes { data.append(UInt8((value >> (index * 8)) & 0xff)) }
    }
    appendInteger(verified.count, bytes: 4)
    for word in verified {
        appendInteger(word.utf8.count, bytes: 2)
        data.append(contentsOf: word.utf8)
        appendInteger(100, bytes: 4)
    }
    try data.write(to: url)
    let service = SinhalaAutocorrectionService(artifactURL: url)
    for word in verified {
        var graphemes = Array(word)
        precondition(graphemes.count >= 3)
        graphemes.swapAt(0, 1)
        let typo = String(graphemes)
        precondition(service.suggestions(for: typo).contains { $0.text == word })
        precondition(service.correction(for: typo) == nil)
        precondition(service.suggestions(for: word).isEmpty)
    }
}

var easterEggPassed = true
func expectTrueName(rendered: String, phonetic: String, expected: Bool, label: String) {
    let actual = AksharaEasterEgg.isCompleteTrueName(rendered: rendered, phoneticSource: phonetic)
    guard actual == expected else {
        fputs("FAIL easter egg \(label): expected \(expected), got \(actual) rendered=\(rendered) phonetic=\(phonetic)\n", stderr)
        easterEggPassed = false
        return
    }
}

let phoneticAkshara = SinhalaEngine.transliterate("akshara", mode: .phonetic)
let smartAkshara = SinhalaEngine.transliterate("akshara", mode: .smartPhonetic)
let phoneticAkShara = SinhalaEngine.transliterate("akShara", mode: .phonetic)
expectTrueName(rendered: phoneticAkshara, phonetic: "akshara", expected: true, label: "phonetic akshara")
expectTrueName(rendered: smartAkshara, phonetic: "akshara", expected: true, label: "smart phonetic akshara")
expectTrueName(rendered: phoneticAkShara, phonetic: "akShara", expected: true, label: "phonetic akShara")
expectTrueName(rendered: "අක්ෂර", phonetic: "", expected: true, label: "wijesekara akshara")
expectTrueName(rendered: SinhalaEngine.transliterate("akshar", mode: .phonetic), phonetic: "akshar", expected: false, label: "incomplete akshar")
expectTrueName(rendered: SinhalaEngine.transliterate("aksharaya", mode: .phonetic), phonetic: "aksharaya", expected: false, label: "aksharaya")
expectTrueName(rendered: "අක්ෂරය", phonetic: "", expected: false, label: "wijesekara aksharaya")
expectTrueName(rendered: "", phonetic: "", expected: false, label: "empty")

guard easterEggPassed else { exit(1) }
print("Akshara easter-egg true-name matches passed (phonetic=\(phoneticAkshara) akShara=\(phoneticAkShara) smart=\(smartAkshara))")

var compositionPassed = true
func expectComposition(_ actual: Bool, _ expected: Bool, label: String) {
    guard actual == expected else {
        fputs("FAIL composition \(label): expected \(expected), got \(actual)\n", stderr)
        compositionPassed = false
        return
    }
}
func expectRendered(_ input: String, _ expected: String, label: String) {
    let actual = SinhalaEngine.normalizeSLS(input)
    guard actual == expected else {
        fputs("FAIL composition \(label): expected \(expected), got \(actual)\n", stderr)
        compositionPassed = false
        return
    }
}

expectComposition(SinhalaEngine.canExtendPrebase("ෙ", with: "ක"), true, label: "kombuwa plus ka")
expectComposition(SinhalaEngine.canExtendPrebase("ෙ", with: "ෙ"), true, label: "double kombuwa")
expectComposition(SinhalaEngine.canExtendPrebase("ෙක", with: "්"), true, label: "ke plus virama")
expectComposition(SinhalaEngine.canExtendPrebase("ෙක", with: "ා"), true, label: "ke plus aa")
expectComposition(SinhalaEngine.canExtendPrebase("ෙකා", with: "්"), true, label: "ko plus virama")
expectComposition(SinhalaEngine.canExtendPrebase("ෙක්", with: "ක"), false, label: "finished kee does not take ka")
expectComposition(SinhalaEngine.isIndependentVowel("අ"), true, label: "a is independent")
expectComposition(SinhalaEngine.combinesWithIndependentVowel("අ", suffix: "ා"), true, label: "a plus aa")
expectComposition(SinhalaEngine.combinesWithIndependentVowel("ක", suffix: "ා"), false, label: "ka does not combine as independent")
expectRendered("ෙක", "කෙ", label: "kombuwa ka")
expectRendered("ෙක්", "කේ", label: "kombuwa ka virama")
expectRendered("ෙකා", "කො", label: "kombuwa ka aa")
expectRendered("අා", "ආ", label: "independent aa")
let rakaranshaya = "\u{E004}"
let yansaya = "\u{E005}"
expectRendered("ෙප\(rakaranshaya)්", "ප්‍රේ", label: "kombuwa pa rakaranshaya virama")
expectRendered("ෙප\(rakaranshaya)", "ප්‍රෙ", label: "kombuwa pa rakaranshaya")
expectRendered("ෙක\(yansaya)්", "ක්‍යේ", label: "kombuwa ka yansaya virama")
expectRendered("ක්\(yansaya)", "ක්‍ය", label: "yansaya after hal")
expectRendered("ක්‍\(rakaranshaya)", "ක්‍ර", label: "rakaransaya after hal and joiner")
expectRendered("කි\(rakaranshaya)", "ක්‍රි", label: "rakaransaya after vowel")
expectRendered("ක්\u{E000}ෂ", "ක්‍ෂ", label: "conjunct after existing hal")
expectRendered("ක\u{E001}ෂ", "ක්‍ෂ", label: "touching conjunct")
expectRendered("කි\u{E000}ෂ", "ක්‍ෂි", label: "late conjunct before vowel")
expectRendered("කි\u{E000}", "කි", label: "pending late conjunct retains finished vowel")
let joinedEdit = SinhalaEngine.slsClusterEdit(entries: ["වි", "ද", "්"], sources: ["වි", "ද", "්"], adding: yansaya)!
precondition(joinedEdit.start == 1 && joinedEdit.rendered == "ද්‍ය")
precondition(SinhalaEngine.slsClusterEdit(entries: ["කෙ"], sources: ["ෙක"], adding: rakaranshaya)?.rendered == "ක්‍රෙ")
precondition(SinhalaEngine.slsClusterEdit(entries: ["කි"], sources: ["කි"], adding: "\u{E002}")?.rendered == "ර්‍කි")
precondition(SinhalaEngine.slsClusterEdit(entries: [], sources: [], adding: yansaya) == nil)
precondition(SinhalaEngine.slsClusterEdit(entries: ["ක", "."], sources: ["ක", "."], adding: yansaya) == nil)
expectComposition(SinhalaEngine.canExtendPrebase("ෙප", with: rakaranshaya), true, label: "ke pa plus rakaranshaya")
expectComposition(SinhalaEngine.canExtendPrebase("ෙප" + rakaranshaya, with: "්"), true, label: "pre plus virama")

guard compositionPassed else { exit(1) }
print("Wijesekara composition helpers passed")

var backspacePassed = true
func expectBackspace(_ actual: String, _ expected: String, label: String) {
    guard actual == expected else {
        fputs("FAIL backspace \(label): expected \(expected), got \(actual)\n", stderr)
        backspacePassed = false
        return
    }
}

if let split = NativeBackspace.lastGrapheme(in: "කා") {
    expectBackspace(split.cluster, "කා", label: "ka+aa cluster")
    expectBackspace(split.remaining, "", label: "ka+aa remaining")
} else {
    fputs("FAIL backspace ka+aa missing grapheme\n", stderr)
    backspacePassed = false
}
if let split = NativeBackspace.lastGrapheme(in: "කට") {
    expectBackspace(split.cluster, "ට", label: "kata last cluster")
    expectBackspace(split.remaining, "ක", label: "kata remaining")
} else {
    fputs("FAIL backspace kata missing grapheme\n", stderr)
    backspacePassed = false
}
expectBackspace(NativeBackspace.lastWordSegment(in: "hello world"), "world", label: "latin words")
expectBackspace(NativeBackspace.lastWordSegment(in: "hello world "), "world ", label: "trailing space plus word")
expectBackspace(NativeBackspace.lastWordSegment(in: "hello,"), "hello,", label: "word with comma")
expectBackspace(NativeBackspace.lastWordSegment(in: "අම්මා ගෙදර"), "ගෙදර", label: "sinhala words")
expectBackspace(NativeBackspace.removingSuffix("xyzකා", suffix: "කා") ?? "nil", "xyz", label: "remove sinhala cluster suffix")
if !NativeBackspace.endsWith("xyzකා", suffix: "කා") {
    fputs("FAIL backspace endsWith sinhala cluster\n", stderr)
    backspacePassed = false
}
if NativeBackspace.endsWith("xyzකා", suffix: "ක") {
    fputs("FAIL backspace endsWith must not split the කා cluster into ක\n", stderr)
    backspacePassed = false
}
if NativeBackspace.endsWith("xyzක්‍ර", suffix: "ක්‍ර") == false {
    fputs("FAIL backspace endsWith rakaransaya cluster\n", stderr)
    backspacePassed = false
}
// Suggestion ranking matches Unicode scalars, but String.hasPrefix does not:
// "කා".hasPrefix("ක") is false because කා is one grapheme. Selection must
// therefore insert the visible candidate rather than requiring hasPrefix.
if "කා".hasPrefix("ක") {
    fputs("FAIL documented grapheme: String.hasPrefix unexpectedly split කා\n", stderr)
    backspacePassed = false
}
if "ක්‍රමය".hasPrefix("ක") {
    fputs("FAIL documented grapheme: String.hasPrefix unexpectedly split ක්‍ර\n", stderr)
    backspacePassed = false
}

guard backspacePassed else { exit(1) }
print("Native backspace helpers passed")

var touchWeightPassed = true
func expectTouch(_ condition: Bool, label: String) {
    guard condition else {
        fputs("FAIL touch weights \(label)\n", stderr)
        touchWeightPassed = false
        return
    }
}

let akshaRendered = SinhalaEngine.transliterate("aksha", mode: .phonetic)
let akShaRendered = SinhalaEngine.transliterate("akSha", mode: .phonetic)
let akshaRanked = provider.candidates(for: .init(
    composingText: akshaRendered,
    precedingWords: [],
    maximumResults: 64
))
let akShaRanked = provider.candidates(for: .init(
    composingText: akShaRendered,
    precedingWords: [],
    maximumResults: 64
))
let akshaWeights = provider.nextKeyWeights(
    latinBuffer: "aksha",
    mode: .phonetic,
    shifted: false,
    from: akshaRanked,
    precedingWords: []
)
let akShaWeights = provider.nextKeyWeights(
    latinBuffer: "akSha",
    mode: .phonetic,
    shifted: false,
    from: akShaRanked,
    precedingWords: []
)
// Phonetic `sh` renders ශ; the frequency list's අක්ෂර uses ෂ (`akSha`).
expectTouch(
    (akshaWeights["r"] ?? 0) > 0 || (akShaWeights["r"] ?? 0) > 0,
    label: "aksha/akSha → r"
)

let sRendered = SinhalaEngine.transliterate("s", mode: .phonetic)
let sRanked = provider.candidates(for: .init(
    composingText: sRendered,
    precedingWords: [],
    maximumResults: 64
))
let sWeights = provider.nextKeyWeights(
    latinBuffer: "s",
    mode: .phonetic,
    shifted: false,
    from: sRanked,
    precedingWords: []
)
expectTouch((sWeights["h"] ?? 0) > 0, label: "s → h rewrite")

let startRanked = provider.candidates(for: .init(
    composingText: "",
    precedingWords: [],
    maximumResults: 64
))
let startWeights = provider.nextKeyWeights(
    latinBuffer: "",
    mode: .phonetic,
    shifted: false,
    from: startRanked,
    precedingWords: []
)
expectTouch(startWeights.isEmpty, label: "empty buffer does not inflate keys")

let afterAthara = provider.candidates(for: .init(
    composingText: "",
    precedingWords: ["අතර"],
    maximumResults: 64
))
let afterAtharaWeights = provider.nextKeyWeights(
    latinBuffer: "",
    mode: .phonetic,
    shifted: false,
    from: afterAthara,
    precedingWords: ["අතර"]
)
expectTouch(afterAtharaWeights.isEmpty, label: "no inflation without a composing letter")

let smartSRendered = SinhalaEngine.transliterate("s", mode: .smartPhonetic)
let smartSRanked = provider.candidates(for: .init(
    composingText: smartSRendered,
    precedingWords: [],
    maximumResults: 64
))
let smartSWeights = provider.nextKeyWeights(
    latinBuffer: "s",
    mode: .smartPhonetic,
    shifted: false,
    from: smartSRanked,
    precedingWords: []
)
expectTouch((smartSWeights["h"] ?? 0) > 0, label: "smart phonetic s → h")

guard touchWeightPassed else { exit(1) }
print("Phonetic next-key touch weights passed (akSha r=\(akShaWeights["r"] ?? 0) s→h=\(sWeights["h"] ?? 0))")

var hygienePassed = true
func expectHygiene(_ condition: Bool, label: String) {
    guard condition else {
        fputs("FAIL composition hygiene \(label)\n", stderr)
        hygienePassed = false
        return
    }
}

for event in CompositionHygieneEvent.allCases {
    expectHygiene(
        CompositionHygiene.shouldCancelWithoutCommit(for: event),
        label: "\(event.rawValue) cancels"
    )
    expectHygiene(
        !CompositionHygiene.shouldCommitLeftoverBuffer(for: event),
        label: "\(event.rawValue) does not commit leftover buffer"
    )
}

let fieldA = UUID(uuidString: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA")!
let fieldB = UUID(uuidString: "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB")!
expectHygiene(
    !CompositionHygiene.documentIdentifierChanged(previous: nil, current: fieldA),
    label: "first document identity is recorded, not a switch"
)
expectHygiene(
    !CompositionHygiene.documentIdentifierChanged(previous: fieldA, current: fieldA),
    label: "same document keeps composition"
)
expectHygiene(
    CompositionHygiene.documentIdentifierChanged(previous: fieldA, current: fieldB),
    label: "new documentIdentifier is a field switch"
)

let amma = SinhalaEngine.transliterate("amma", mode: .smartPhonetic)
expectHygiene(
    !CompositionHygiene.documentContextInvalidatedComposition(
        renderedWord: amma,
        documentContextBeforeInput: nil
    ),
    label: "nil context is inconclusive without an identifier change"
)
expectHygiene(
    CompositionHygiene.documentContextInvalidatedComposition(
        renderedWord: amma,
        documentContextBeforeInput: nil,
        contextIsExpected: true
    ),
    label: "missing context invalidates composition when Full Access is enabled"
)
expectHygiene(
    CompositionHygiene.documentContextInvalidatedComposition(
        renderedWord: amma,
        documentContextBeforeInput: ""
    ),
    label: "empty field invalidates leftover composition"
)
expectHygiene(
    !CompositionHygiene.documentContextInvalidatedComposition(
        renderedWord: amma,
        documentContextBeforeInput: "hello " + amma
    ),
    label: "matching caret suffix keeps composition"
)
expectHygiene(
    CompositionHygiene.documentContextInvalidatedComposition(
        renderedWord: amma,
        documentContextBeforeInput: "other"
    ),
    label: "unrelated context invalidates leftover composition"
)
expectHygiene(
    !CompositionHygiene.documentContextInvalidatedComposition(
        renderedWord: "",
        documentContextBeforeInput: ""
    ),
    label: "idle session is not invalidated by an empty field"
)

var wordPrefixPassed = true
func expectWordPrefix(_ actual: String, _ expected: String, label: String) {
    guard actual == expected else {
        fputs("FAIL word prefix \(label): expected \(expected), got \(actual)\n", stderr)
        wordPrefixPassed = false
        return
    }
}
expectWordPrefix(
    NativeBackspace.wordPrefixBeforeCaret(in: "මම ගෙද"),
    "ගෙද",
    label: "keeps the word before an accidental space"
)
expectWordPrefix(
    NativeBackspace.wordPrefixBeforeCaret(in: "මම ගෙද, "),
    "",
    label: "does not cross whitespace or punctuation"
)
expectWordPrefix(
    NativeBackspace.wordPrefixBeforeCaret(in: "මම ගෙදර"),
    "ගෙදර",
    label: "reads the prefix at a moved caret"
)
guard wordPrefixPassed else { exit(1) }

var session = KeyboardCompositionSession()
session.phoneticBuffer = "amma"
session.lastPhoneticRendered = amma
session.phoneticCompositionAnchor = "previous field"
session.committedPhoneticSegments = [.init(source: "am", rendered: SinhalaEngine.transliterate("am", mode: .smartPhonetic))]
session.rawBuffer = "amma"
session.visibleEntries = [amma]
session.visibleSources = ["amma"]
session.pendingSource = "ෙ"
session.pendingKind = .prebase
session.pendingHostRendered = "ෙ"
session.pendingHostAnchor = "anchor"
session.pendingAnchorKey = "f"
session.predictionPrefix = amma
let leaked = session.phoneticPreviewIfTyping("a", mode: .smartPhonetic)
expectHygiene(
    leaked != SinhalaEngine.transliterate("a", mode: .smartPhonetic),
    label: "unhygienic session would replay the previous word"
)

session.apply(.documentIdentifierChanged)
expectHygiene(!session.hasLocalComposition, label: "identifier change clears every local buffer")
expectHygiene(session.droppedPredictionDebounceCount == 1, label: "identifier change drops prediction debounce")
expectHygiene(session.predictionGeneration == 1, label: "identifier change invalidates in-flight ranking")
expectHygiene(
    session.phoneticPreviewIfTyping("a", mode: .smartPhonetic)
        == SinhalaEngine.transliterate("a", mode: .smartPhonetic),
    label: "next Smart Phonetic letter does not include the previous word"
)
expectHygiene(
    !CompositionHygiene.shouldCommitLeftoverBuffer(for: .documentIdentifierChanged),
    label: "identifier change must not insert leftover marked text"
)

func seedSmartPhoneticSession() -> KeyboardCompositionSession {
    var seeded = KeyboardCompositionSession()
    seeded.phoneticBuffer = "amma"
    seeded.lastPhoneticRendered = amma
    seeded.rawBuffer = "amma"
    seeded.predictionPrefix = amma
    return seeded
}

for event in [
    CompositionHygieneEvent.returnOrSend,
    .keyboardWillDisappear,
    .inputModeChanged,
    .documentContextChangedUnexpectedly
] {
    var seeded = seedSmartPhoneticSession()
    seeded.apply(event)
    expectHygiene(!seeded.hasLocalComposition, label: "\(event.rawValue) clears local composition")
    expectHygiene(
        seeded.phoneticPreviewIfTyping("k", mode: .smartPhonetic)
            == SinhalaEngine.transliterate("k", mode: .smartPhonetic),
        label: "\(event.rawValue) does not replay leftover Smart Phonetic text"
    )
}

guard hygienePassed else { exit(1) }
print("Composition field-switch hygiene passed")

var unmarkedPassed = true
func expectUnmarked(_ actual: Bool, label: String) {
    guard actual else {
        fputs("FAIL unmarked rewrite \(label)\n", stderr)
        unmarkedPassed = false
        return
    }
}
func expectUnmarkedEqual<T: Equatable>(_ actual: T, _ expected: T, label: String) {
    guard actual == expected else {
        fputs("FAIL unmarked rewrite \(label): expected \(expected), got \(actual)\n", stderr)
        unmarkedPassed = false
        return
    }
}

let smartA = SinhalaEngine.transliterate("a", mode: .smartPhonetic)
let smartAm = SinhalaEngine.transliterate("am", mode: .smartPhonetic)
let smartAmm = SinhalaEngine.transliterate("amm", mode: .smartPhonetic)
let smartAmma = SinhalaEngine.transliterate("amma", mode: .smartPhonetic)
let smartAmmak = SinhalaEngine.transliterate("ammak", mode: .smartPhonetic)
let smartAmmaka = SinhalaEngine.transliterate("ammaka", mode: .smartPhonetic)
let smartS = SinhalaEngine.transliterate("s", mode: .smartPhonetic)
let smartSh = SinhalaEngine.transliterate("sh", mode: .smartPhonetic)
let smartK = SinhalaEngine.transliterate("k", mode: .smartPhonetic)
let smartKa = SinhalaEngine.transliterate("ka", mode: .smartPhonetic)
let smartKak = SinhalaEngine.transliterate("kak", mode: .smartPhonetic)

expectUnmarkedEqual(
    UnmarkedCompositionRewrite.plan(from: "", to: smartA),
    .insertOnly(smartA),
    label: "first letter is insert-only"
)
expectUnmarkedEqual(
    UnmarkedCompositionRewrite.plan(from: smartA, to: smartAm),
    .insertOnly(UnmarkedCompositionRewrite.unicodeScalarSuffix(smartAm, afterPrefix: smartA)),
    label: "a → am appends"
)
expectUnmarkedEqual(
    UnmarkedCompositionRewrite.plan(from: smartAm, to: smartAmm),
    .insertOnly(UnmarkedCompositionRewrite.unicodeScalarSuffix(smartAmm, afterPrefix: smartAm)),
    label: "am → amm appends"
)
expectUnmarked(
    {
        if case .reconcile = UnmarkedCompositionRewrite.plan(from: smartAmm, to: smartAmma) { return true }
        return false
    }(),
    label: "amm → amma strips the trailing virama"
)
expectUnmarkedEqual(
    UnmarkedCompositionRewrite.plan(from: smartAmma, to: smartAmmak),
    .insertOnly(UnmarkedCompositionRewrite.unicodeScalarSuffix(smartAmmak, afterPrefix: smartAmma)),
    label: "amma → ammak appends even after a long prefix"
)
expectUnmarked(
    {
        if case .reconcile = UnmarkedCompositionRewrite.plan(from: smartAmmak, to: smartAmmaka) { return true }
        return false
    }(),
    label: "ammak → ammaka rewrites only the last syllable"
)
expectUnmarked(
    {
        if case .reconcile = UnmarkedCompositionRewrite.plan(from: smartS, to: smartSh) { return true }
        return false
    }(),
    label: "s → sh rewrites ස් to ශ්"
)
expectUnmarked(
    {
        if case .reconcile = UnmarkedCompositionRewrite.plan(from: smartK, to: smartKa) { return true }
        return false
    }(),
    label: "k → ka strips the provisional virama"
)

enum SimulatedDeleteUnit { case unicodeScalar, graphemeCluster }
struct SimulatedHost {
    var beforeInput: String
    var deleteUnit: SimulatedDeleteUnit
    var deleteCount = 0
    var insertCount = 0
    var contextReads = 0

    mutating func apply(_ plan: UnmarkedCompositionRewrite.Plan) {
        switch plan {
        case .none:
            return
        case .insertOnly(let text):
            guard !text.isEmpty else { return }
            beforeInput += text
            insertCount += 1
        case .reconcile(let old, let new, let maximumDeletes):
            UnmarkedCompositionRewrite.reconcile(
                old: old,
                new: new,
                maximumDeletes: maximumDeletes,
                context: {
                    self.contextReads += 1
                    return self.beforeInput
                },
                deleteBackward: {
                    self.deleteCount += 1
                    switch self.deleteUnit {
                    case .graphemeCluster:
                        if !self.beforeInput.isEmpty { self.beforeInput.removeLast() }
                    case .unicodeScalar:
                        if !self.beforeInput.unicodeScalars.isEmpty {
                            self.beforeInput.unicodeScalars.removeLast()
                        }
                    }
                },
                insert: { text in
                    guard !text.isEmpty else { return }
                    self.beforeInput += text
                    self.insertCount += 1
                }
            )
        }
    }
}

func typeSmartPhonetic(
    _ source: String,
    onto prefix: String = "",
    deleteUnit: SimulatedDeleteUnit,
    maximumLiveSourceLength: Int = PhoneticLiveWindow.defaultMaximumSourceLength
) -> (host: SimulatedHost, session: KeyboardCompositionSession) {
    var host = SimulatedHost(beforeInput: prefix, deleteUnit: deleteUnit)
    var session = KeyboardCompositionSession()
    session.phoneticCompositionAnchor = prefix
    for character in source {
        session.phoneticBuffer.append(character)
        let rendered = SinhalaEngine.transliterate(session.phoneticBuffer, mode: .smartPhonetic)
        host.apply(UnmarkedCompositionRewrite.plan(from: session.lastPhoneticRendered, to: rendered))
        session.lastPhoneticRendered = rendered
        session.commitStablePhoneticPrefixIfNeeded(
            mode: .smartPhonetic,
            maximumLiveSourceLength: maximumLiveSourceLength
        )
    }
    return (host, session)
}

for unit in [SimulatedDeleteUnit.unicodeScalar, .graphemeCluster] {
    let unitName = unit == .unicodeScalar ? "scalar" : "grapheme"
    let typed = typeSmartPhonetic("amma", onto: "hello ", deleteUnit: unit)
    expectUnmarkedEqual(
        typed.host.beforeInput,
        "hello " + smartAmma,
        label: "\(unitName) host renders amma"
    )
    let sh = typeSmartPhonetic("sh", deleteUnit: unit)
    expectUnmarkedEqual(sh.host.beforeInput, smartSh, label: "\(unitName) host renders sh")
    let virama = typeSmartPhonetic("ka", deleteUnit: unit)
    expectUnmarkedEqual(virama.host.beforeInput, smartKa, label: "\(unitName) host renders ka")
    let backspace = typeSmartPhonetic("kak", deleteUnit: unit)
    var shrinking = backspace.host
    shrinking.apply(UnmarkedCompositionRewrite.plan(from: smartKak, to: smartKa))
    expectUnmarkedEqual(shrinking.beforeInput, smartKa, label: "\(unitName) host backspaces kak → ka")
}

let longAppend = typeSmartPhonetic("amma", onto: "hello ", deleteUnit: .unicodeScalar)
let beforeK = longAppend.host
var grow = beforeK
grow.apply(UnmarkedCompositionRewrite.plan(from: smartAmma, to: smartAmmak))
expectUnmarkedEqual(grow.deleteCount, beforeK.deleteCount, label: "amma → ammak does not delete")
expectUnmarkedEqual(grow.contextReads, beforeK.contextReads, label: "amma → ammak does not poll the host")
expectUnmarkedEqual(grow.beforeInput, "hello " + smartAmmak, label: "amma → ammak inserts the last cluster")

var lastSyllable = grow
lastSyllable.apply(UnmarkedCompositionRewrite.plan(from: smartAmmak, to: smartAmmaka))
expectUnmarkedEqual(lastSyllable.beforeInput, "hello " + smartAmmaka, label: "ammak → ammaka keeps the earlier syllables")
expectUnmarked(
    lastSyllable.deleteCount - grow.deleteCount < smartAmmak.unicodeScalars.count,
    label: "ammak → ammaka deletes fewer scalars than the whole word"
)

let capped = typeSmartPhonetic(
    "aksharaya",
    onto: "prev ",
    deleteUnit: .unicodeScalar,
    maximumLiveSourceLength: 4
)
expectUnmarked(
    !capped.session.committedPhoneticSegments.isEmpty,
    label: "long Smart Phonetic words commit a stable prefix"
)
expectUnmarked(
    capped.session.phoneticBuffer.count <= 4,
    label: "live Latin window stays at the cap"
)
expectUnmarkedEqual(
    capped.session.phoneticCompositionAnchor,
    "prev " + capped.session.committedPhoneticSegments.map(\.rendered).joined(),
    label: "prefix commit advances the live anchor"
)
expectUnmarkedEqual(
    capped.host.beforeInput,
    "prev " + SinhalaEngine.transliterate("aksharaya", mode: .smartPhonetic),
    label: "prefix commit does not change visible text"
)
expectUnmarkedEqual(
    capped.session.committedPhoneticSegments.map(\.rendered).joined() + capped.session.lastPhoneticRendered,
    SinhalaEngine.transliterate("aksharaya", mode: .smartPhonetic),
    label: "committed prefix plus live suffix stay the full word"
)

let noSplit = PhoneticLiveWindow.prefixCommitIfNeeded(
    source: "amma",
    anchor: "x",
    mode: .smartPhonetic,
    maximumLiveSourceLength: 8
)
expectUnmarked(noSplit == nil, label: "short words stay entirely live")

guard unmarkedPassed else { exit(1) }
print("Unmarked phonetic rewrite passed")

var spacingPassed = true
func expectSpacing(_ actual: String, _ expected: String, label: String) {
    if actual != expected {
        fputs("FAIL spacing \(label): expected \(expected), got \(actual)\n", stderr)
        spacingPassed = false
    }
}

expectSpacing(
    SmartPunctuationSpacing.applied(inserting: ".", before: "hello "),
    "hello. ",
    label: "space before period collapses and a sentence space follows"
)
expectSpacing(
    SmartPunctuationSpacing.applied(inserting: ".", before: "hello"),
    "hello. ",
    label: "period after a word inserts a following space"
)
expectSpacing(
    SmartPunctuationSpacing.applied(inserting: "?", before: "hello"),
    "hello? ",
    label: "question mark inserts a following space"
)
expectSpacing(
    SmartPunctuationSpacing.applied(inserting: "!", before: "hello"),
    "hello! ",
    label: "exclamation mark inserts a following space"
)
expectSpacing(
    SmartPunctuationSpacing.applied(inserting: ")", before: "hello "),
    "hello)",
    label: "space before a closing paren collapses"
)
expectSpacing(
    SmartPunctuationSpacing.applied(inserting: ",", before: "hello "),
    "hello,",
    label: "space before a comma collapses without adding another"
)
expectSpacing(
    SmartPunctuationSpacing.applied(inserting: "h", before: "\" "),
    "\"h",
    label: "space after an opening quote collapses"
)
expectSpacing(
    SmartPunctuationSpacing.applied(inserting: "h", before: "( "),
    "(h",
    label: "space after an opening paren collapses"
)
expectSpacing(
    SmartPunctuationSpacing.applied(inserting: ".", before: "3"),
    "3.",
    label: "decimal point does not insert a sentence space"
)
expectSpacing(
    SmartPunctuationSpacing.applied(inserting: ".", before: "www", field: .suppressesSentenceSpacing),
    "www.",
    label: "URL fields do not auto-space after a period"
)
expectSpacing(
    SmartPunctuationSpacing.applied(inserting: ".", before: "hello\n"),
    "hello\n.",
    label: "a newline before a period is not eaten"
)
expectSpacing(
    SmartPunctuationSpacing.applied(inserting: ".", before: "ක "),
    "ක. ",
    label: "Sinhala letters collapse space before a period"
)
expectSpacing(
    SmartPunctuationSpacing.applied(inserting: "෴", before: "ක"),
    "ක෴ ",
    label: "kundaliya inserts a following space"
)
expectSpacing(
    SmartPunctuationSpacing.applied(inserting: ".", before: "hello. "),
    "hello..",
    label: "a second period eats the auto-space instead of stacking spaces"
)

if !SmartPunctuationSpacing.hasTrailingSentenceSpace("hello. ") {
    fputs("FAIL spacing trailing sentence space not detected\n", stderr)
    spacingPassed = false
}
if SmartPunctuationSpacing.hasTrailingSentenceSpace("hello ") {
    fputs("FAIL spacing ordinary space is not a sentence space\n", stderr)
    spacingPassed = false
}

guard spacingPassed else { exit(1) }
print("Smart punctuation spacing passed")

let emojiIndexURL = root.appendingPathComponent("AksharaKeyboard/Resources/SinhalaEmojiIndex.json")
guard let emojiIndex = SinhalaEmojiSuggestions.loadIndex(from: emojiIndexURL) else {
    fputs("FAIL emoji index: could not load \(emojiIndexURL.path)\n", stderr)
    exit(1)
}

var emojiPassed = true
func expectEmoji(
    composing: String,
    bestWord: String? = nil,
    contains expected: String,
    label: String
) {
    let actual = SinhalaEmojiSuggestions.emoji(
        forComposing: composing,
        bestWord: bestWord,
        index: emojiIndex
    )
    guard actual.contains(expected) else {
        fputs("FAIL emoji \(label): expected \(expected) in \(actual) for composing=\(composing) best=\(bestWord ?? "nil")\n", stderr)
        emojiPassed = false
        return
    }
    guard actual.count <= 2 else {
        fputs("FAIL emoji \(label): expected at most 2 results, got \(actual)\n", stderr)
        emojiPassed = false
        return
    }
}

func expectNoEmoji(composing: String, bestWord: String? = nil, label: String) {
    let actual = SinhalaEmojiSuggestions.emoji(
        forComposing: composing,
        bestWord: bestWord,
        index: emojiIndex
    )
    guard actual.isEmpty else {
        fputs("FAIL emoji \(label): expected [], got \(actual)\n", stderr)
        emojiPassed = false
        return
    }
}

expectEmoji(composing: "හරි", contains: "👍", label: "හරි → thumbs up")
expectEmoji(composing: "හිනා", contains: "😊", label: "හිනා overlay smile")
expectEmoji(composing: "ආදරෙයි", contains: "❤️", label: "ආදරෙයි overlay heart")
expectEmoji(composing: "ආදරය", contains: "❤️", label: "ආදරය heart")
expectEmoji(composing: "හර", bestWord: "හරි", contains: "👍", label: "prefix of best word")
expectNoEmoji(composing: "", label: "empty prefix")
expectNoEmoji(composing: "ක්ෂ්ම්ප්ට්", label: "unknown word")

let uniqueEmoji = SinhalaEmojiSuggestions.uniqueEmojiCount(index: emojiIndex)
if uniqueEmoji < 200 {
    fputs("FAIL emoji unique count: expected >= 200, got \(uniqueEmoji)\n", stderr)
    emojiPassed = false
}

let hari = SinhalaEmojiSuggestions.emoji(forComposing: "හරි", bestWord: nil, index: emojiIndex)
if hari.count != 2 {
    fputs("FAIL emoji හරි should return two chips, got \(hari)\n", stderr)
    emojiPassed = false
}

guard emojiPassed else { exit(1) }
print("Sinhala emoji suggestions passed (\(uniqueEmoji) unique emoji)")

func expectSkinTone(
    _ emoji: String,
    tone: KeyboardPreferences.EmojiSkinTone,
    expected: String,
    label: String
) {
    let actual = EmojiSkinToneApplicator.withPreferredSkinTone(emoji, tone: tone)
    guard actual == expected else {
        fputs("FAIL skin tone \(label): expected \(expected) scalars=\(expected.unicodeScalars.map { String($0.value, radix: 16) }), got \(actual) scalars=\(actual.unicodeScalars.map { String($0.value, radix: 16) })\n", stderr)
        exit(1)
    }
}

expectSkinTone("👍", tone: .standard, expected: "👍", label: "thumbs up default")
expectSkinTone("👍", tone: .light, expected: "👍🏻", label: "thumbs up light")
expectSkinTone("👍", tone: .dark, expected: "👍🏿", label: "thumbs up dark")
expectSkinTone("👍🏻", tone: .dark, expected: "👍🏿", label: "existing light becomes dark")
expectSkinTone("😀", tone: .dark, expected: "😀", label: "smiley has no modifier")
expectSkinTone("👩‍💻", tone: .light, expected: "👩🏻‍💻", label: "technologist light")

let mixed = EmojiSkinToneApplicator.applyingPreferredSkinTone(
    to: ["👍", "👍🏻", "😀", "👏"],
    tone: .dark
)
guard mixed == ["👍🏿", "😀", "👏🏿"] else {
    fputs("FAIL skin tone catalog: expected [👍🏿, 😀, 👏🏿], got \(mixed)\n", stderr)
    exit(1)
}
print("Emoji skin tone application passed")

let blockedURL = root.appendingPathComponent("Scripts/SinhalaBlockedWords.txt")
let blockedSource = try String(contentsOf: blockedURL, encoding: .utf8)
let blockedWords = Set(
    blockedSource.split(whereSeparator: \.isNewline)
        .map(String.init)
        .filter { !$0.isEmpty && !$0.hasPrefix("#") }
)
func modelContainsBlockedToken(at url: URL, wordFields: Int) throws -> [String] {
    let text = try String(contentsOf: url, encoding: .utf8)
    var hits: [String] = []
    for line in text.split(whereSeparator: \.isNewline) {
        let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        guard fields.count > wordFields else { continue }
        for word in fields.prefix(wordFields) where blockedWords.contains(word) {
            hits.append(word)
        }
    }
    return hits
}
let frequencyHits = try modelContainsBlockedToken(at: frequencyURL, wordFields: 1)
let nextWordHits = try modelContainsBlockedToken(at: nextWordURL, wordFields: 2)
let trigramHits = try modelContainsBlockedToken(at: trigramURL, wordFields: 3)
let sentenceHits = try modelContainsBlockedToken(at: sentenceStartURL, wordFields: 1)
if !frequencyHits.isEmpty || !nextWordHits.isEmpty || !trigramHits.isEmpty || !sentenceHits.isEmpty {
    fputs("FAIL blocked tokens still present in models: frequency=\(frequencyHits) next=\(nextWordHits) trigram=\(trigramHits) sentence=\(sentenceHits)\n", stderr)
    exit(1)
}
print("Blocked suggestion tokens absent from models (\(blockedWords.count) exact tokens)")

// A cancelled request queued behind a busy ranking must never start work.
let rankingQueue = DispatchQueue(label: "prediction-cancellation-test")
let unblockRanking = DispatchSemaphore(value: 0)
let obsolete = PredictionCancellationToken()
let newest = PredictionCancellationToken()
var completedRequests: [String] = []
rankingQueue.async { unblockRanking.wait() }
rankingQueue.async {
    if !obsolete.isCancelled { completedRequests.append("obsolete") }
}
obsolete.cancel()
rankingQueue.async {
    if !newest.isCancelled { completedRequests.append("newest") }
}
unblockRanking.signal()
rankingQueue.sync {}
precondition(completedRequests == ["newest"], "Obsolete ranking was not skipped")
print("Queued prediction cancellation passed")

let cacheSuite = "lk.org.akshara.prediction-cache-test"
let cacheDefaults = UserDefaults(suiteName: cacheSuite)!
cacheDefaults.removePersistentDomain(forName: cacheSuite)
let cacheProvider = SinhalaFrequencyListPredictionProvider(
    modelURL: nil, nextWordURL: nil, trigramURL: nil,
    sentenceStartURL: nil, defaults: cacheDefaults
)
let cacheRequest = SinhalaPredictionRequest(composingText: "ගෙ", precedingWords: [], maximumResults: 3)
precondition(cacheProvider.candidates(for: cacheRequest).isEmpty)
cacheProvider.recordCommittedWord("ගෙදර", after: nil)
let learned = cacheProvider.candidates(for: cacheRequest)
precondition(learned.first?.text == "ගෙදර", "Learning failed to invalidate cached empty result")
precondition(cacheProvider.candidates(for: cacheRequest) == learned)
cacheProvider.recordSelection("ගෙදර", after: nil)
precondition(cacheProvider.candidates(for: cacheRequest)[0].score > learned[0].score,
             "Selection failed to invalidate cached score")
precondition(cacheProvider.candidates(for: .init(composingText: "ගෙ", precedingWords: [], maximumResults: 0)).isEmpty)
cacheProvider.flushPendingPersistence()
cacheDefaults.removePersistentDomain(forName: cacheSuite)
print("Prediction cache learning and result-limit regressions passed")

// Report desktop lookup timings, without imposing hardware-specific thresholds.
let timingRequest = SinhalaPredictionRequest(composingText: "ක", precedingWords: ["එය"], maximumResults: 24)
let uncachedStart = DispatchTime.now().uptimeNanoseconds
let expectedTimingResults = provider.candidates(for: timingRequest)
let uncachedMS = Double(DispatchTime.now().uptimeNanoseconds - uncachedStart) / 1_000_000
let cachedStart = DispatchTime.now().uptimeNanoseconds
for _ in 0..<1000 {
    precondition(provider.candidates(for: timingRequest) == expectedTimingResults)
}
let cachedMS = Double(DispatchTime.now().uptimeNanoseconds - cachedStart) / 1_000_000 / 1000
print(String(format: "Desktop lookup timing: uncached %.3f ms; repeated cached mean %.4f ms", uncachedMS, cachedMS))

// English model, casing, context and learning are independent of Sinhala.
let englishSuite = "lk.org.akshara.english-tests.\(UUID().uuidString)"
let englishDefaults = UserDefaults(suiteName: englishSuite)!
let englishStart = DispatchTime.now().uptimeNanoseconds
let english = EnglishPredictionProvider(
    databaseURL: root.appendingPathComponent("AksharaKeyboard/Resources/EnglishPrediction.sqlite3"),
    defaults: englishDefaults)
let constructionMS = Double(DispatchTime.now().uptimeNanoseconds - englishStart) / 1_000_000
let loadStart = DispatchTime.now().uptimeNanoseconds
english.prepareIfNeeded()
let coldMS = Double(DispatchTime.now().uptimeNanoseconds - loadStart) / 1_000_000
func englishCandidates(_ prefix: String, after: [String] = [], limit: Int = 3) -> [String] {
    english.candidates(for: .init(composingText: prefix, precedingWords: after, maximumResults: limit)).map(\.text)
}
precondition(englishCandidates("the").contains("the"))
precondition(englishCandidates("h", after: ["hello"]).contains("how"))
precondition(englishCandidates("", after: ["thank"]).first == "you")
precondition(englishCandidates("").isEmpty)
precondition(englishCandidates("", limit: 0).isEmpty)
precondition(englishCandidates("සිං").isEmpty)
precondition(englishCandidates("don't").isEmpty)
precondition(englishCandidates("The").allSatisfy { $0.first?.isUppercase == true })
precondition(englishCandidates("THE").allSatisfy { $0 == $0.uppercased() })
precondition(english.correction(for: "the") == nil)
precondition(english.correction(for: "don't") == nil)
precondition(english.correction(for: "userName") == nil)
precondition(english.correction(for: "ab") == nil)
precondition(english.transpositionSuggestions(for: "hte").contains("the"))
// The corpus contains "teh"; a known word must retain literal treatment.
precondition(english.transpositionSuggestions(for: "teh").isEmpty)
let weights = english.nextKeyWeights(latinBuffer: "he", mode: .sls, shifted: false,
    from: [.init(text: "hello", score: 1)], precedingWords: [])
precondition(weights == ["l": 1])
precondition(!english.emoji(for: "happy", bestWord: nil).isEmpty)

let fixtureDirectory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try FileManager.default.createDirectory(at: fixtureDirectory, withIntermediateDirectories: true)
let tinyURL = fixtureDirectory.appendingPathComponent("EnglishPrediction.sqlite3")
var tinyHandle: OpaquePointer?
precondition(sqlite3_open(tinyURL.path, &tinyHandle) == SQLITE_OK)
let tinySchema = """
CREATE TABLE metadata(key TEXT PRIMARY KEY, value TEXT NOT NULL) WITHOUT ROWID;
CREATE TABLE words(word TEXT PRIMARY KEY, rank INTEGER NOT NULL) WITHOUT ROWID;
CREATE TABLE bigrams(previous TEXT NOT NULL, next TEXT NOT NULL, count INTEGER NOT NULL, PRIMARY KEY(previous,next)) WITHOUT ROWID;
CREATE TABLE deletions(deletion TEXT NOT NULL, word TEXT NOT NULL, PRIMARY KEY(deletion,word)) WITHOUT ROWID;
CREATE TABLE emoji(token TEXT NOT NULL, emoji TEXT NOT NULL, ordinal INTEGER NOT NULL, PRIMARY KEY(token,emoji)) WITHOUT ROWID;
INSERT INTO metadata VALUES('schema_version','1');
INSERT INTO words VALUES('hello',0),('cat',1),('cot',2),('dog',3);
INSERT INTO deletions VALUES
('ello','hello'),('hllo','hello'),('helo','hello'),('hell','hello'),
('at','cat'),('ct','cat'),('ca','cat'),('ot','cot'),('ct','cot'),('co','cot'),
('og','dog'),('dg','dog'),('do','dog');
INSERT INTO emoji VALUES('happy','😊',0);
"""
precondition(sqlite3_exec(tinyHandle, tinySchema, nil, nil, nil) == SQLITE_OK)
// A personal follower outside the SQL top-48 shortlist must retain its
// corpus score when personal learning promotes it into the visible rail.
for index in 0..<50 {
    let word = "filler" + String(UnicodeScalar(97 + index / 26)!) + String(UnicodeScalar(97 + index % 26)!)
    precondition(sqlite3_exec(tinyHandle,
        "INSERT INTO bigrams VALUES('hello','\(word)',100)", nil, nil, nil) == SQLITE_OK)
}
precondition(sqlite3_exec(tinyHandle, "INSERT INTO bigrams VALUES('hello','zorb',10)", nil, nil, nil) == SQLITE_OK)
sqlite3_close(tinyHandle)
let tiny = EnglishPredictionProvider(databaseURL: tinyURL, defaults: englishDefaults)
precondition(tiny.correction(for: "helllo") == "hello")
precondition(tiny.correction(for: "Helllo") == "Hello")
precondition(tiny.correction(for: "HELLLO") == "HELLO")
precondition(tiny.correction(for: "hElllo") == nil)
precondition(tiny.correction(for: "cut") == nil, "Ambiguous typo was corrected")
precondition(tiny.correction(for: "he-lo") == nil)
precondition(tiny.transpositionSuggestions(for: "hlelo") == ["hello"])
precondition(tiny.transpositionSuggestions(for: "Helol") == ["Hello"])
precondition(tiny.transpositionSuggestions(for: "HLELO") == ["HELLO"])
precondition(tiny.transpositionSuggestions(for: "hLelo").isEmpty)
precondition(tiny.transpositionSuggestions(for: "hello").isEmpty)
precondition(tiny.transpositionSuggestions(for: "hel-ol").isEmpty)
precondition(tiny.transpositionSuggestions(for: "hlelo", maximumResults: 0).isEmpty)
precondition(tiny.correction(for: "hlelo") == nil, "Swap suggestions broadened automatic replacement")
let cancelledSwapLookup = PredictionCancellationToken()
cancelledSwapLookup.cancel()
precondition(tiny.transpositionSuggestions(for: "hlelo", cancellation: cancelledSwapLookup).isEmpty)
let learnedRequest = SinhalaPredictionRequest(composingText: "z", precedingWords: [], maximumResults: 3)
precondition(tiny.candidates(for: learnedRequest).isEmpty)
tiny.recordCommittedWord("zorb", after: "hello")
let personalFollower = tiny.candidates(for: .init(composingText: "", precedingWords: ["hello"], maximumResults: 3))
precondition(personalFollower.first?.text == "zorb")
precondition(personalFollower.first!.score > 100_010_000, "SQL shortlist lost the personal follower's corpus score")
precondition(tiny.candidates(for: learnedRequest).first?.text == "zorb")
precondition(tiny.correction(for: "zorb") == nil)
let learnedBefore = tiny.candidates(for: learnedRequest)[0].score
tiny.recordSelection("zorb", after: "hello")
precondition(tiny.candidates(for: learnedRequest)[0].score > learnedBefore)
precondition(tiny.candidates(for: .init(composingText: "z", precedingWords: ["hello"], maximumResults: 3))[0].score > learnedBefore)
tiny.flushPendingPersistence()
precondition(englishDefaults.object(forKey: "prediction.learnedWords.v1") == nil)
let reloaded = EnglishPredictionProvider(databaseURL: nil, defaults: englishDefaults)
precondition(reloaded.candidates(for: learnedRequest).first?.text == "zorb")
let unavailableDefaults = UserDefaults(suiteName: englishSuite + ".empty")!
let unavailable = EnglishPredictionProvider(databaseURL: nil, defaults: unavailableDefaults)
unavailable.flushPendingPersistence()
precondition(unavailableDefaults.object(forKey: "prediction.english.words.v1") == nil,
             "An unchanged model should not write learning data on dismissal")
precondition(unavailable.candidates(for: .init(composingText: "he", precedingWords: ["hello"], maximumResults: 3)).isEmpty)
precondition(unavailable.correction(for: "helllo") == nil)

let middle = EnglishWordContext(before: "hello wor", after: "ld!")
precondition(middle.prefix == "wor" && middle.suffix == "ld" && !middle.canReplace)
precondition(middle.wholeWord == "world" && middle.canReplaceWholeWord)
precondition(!middle.canAutocorrectAtBoundary)
precondition(middle.preceding == ["hello"])
let selectedEnglish = EnglishWordContext(before: "hello", after: "", hasSelection: true)
precondition(!selectedEnglish.canReplace && !selectedEnglish.canReplaceWholeWord)
let middleSinhala = EnglishWordContext(before: "මම සිං", after: "හල ලියමි")
precondition(middleSinhala.prefix == "සිං" && middleSinhala.suffix == "හල")
precondition(middleSinhala.wholeWord == "සිංහල" && middleSinhala.canReplaceWholeWord)
precondition(EnglishWordContext(before: "don't", after: "").prefix == "don't")
precondition(EnglishWordContext(before: "hello සිංහල wor", after: "").preceding.isEmpty)
precondition(EnglishWordContext(before: "hello. wor", after: "").preceding.isEmpty)
precondition(EnglishWordContext(before: "hello", after: "") != EnglishWordContext(before: "x hello", after: ""))

// Restore shared preferences after testing enable/disable and saved-word rules.
do {
    let keys = [KeyboardPreferences.englishKeyboardKey, KeyboardPreferences.activeLanguageKey,
                KeyboardPreferences.layoutKey, KeyboardPreferences.autocorrectProtectedWordsKey,
                KeyboardPreferences.autocorrectReversalCountsKey,
                KeyboardPreferences.spaceAcceptsSuggestionKey]
    let original = Dictionary(uniqueKeysWithValues: keys.map { ($0, KeyboardPreferences.defaults.object(forKey: $0)) })
    defer {
        for key in keys {
            if let value = original[key] ?? nil { KeyboardPreferences.defaults.set(value, forKey: key) }
            else { KeyboardPreferences.defaults.removeObject(forKey: key) }
        }
        KeyboardPreferences.refreshHotPathCache()
    }
    keys.forEach { KeyboardPreferences.defaults.removeObject(forKey: $0) }
    precondition(!KeyboardPreferences.englishKeyboardEnabled())
    precondition(!KeyboardPreferences.spaceAcceptsSuggestionEnabled())
    precondition(!KeyboardPreferences.hotPath.spaceAcceptsSuggestionEnabled)
    KeyboardPreferences.setSpaceAcceptsSuggestionEnabled(true)
    precondition(KeyboardPreferences.spaceAcceptsSuggestionEnabled())
    precondition(KeyboardPreferences.hotPath.spaceAcceptsSuggestionEnabled)
    KeyboardPreferences.setSpaceAcceptsSuggestionEnabled(false)
    precondition(!KeyboardPreferences.hotPath.spaceAcceptsSuggestionEnabled)
    precondition(KeyboardPreferences.activeLanguage() == .sinhala)
    for mode in SinhalaEngine.Mode.allCases {
        KeyboardPreferences.setSelectedMode(mode)
        KeyboardPreferences.setEnglishKeyboardEnabled(true)
        KeyboardPreferences.setActiveLanguage(.english)
        KeyboardPreferences.reload()
        precondition(KeyboardPreferences.activeLanguage() == .english)
        precondition(KeyboardPreferences.selectedMode() == mode)
        KeyboardPreferences.setEnglishKeyboardEnabled(false)
        precondition(KeyboardPreferences.activeLanguage() == .sinhala)
        KeyboardPreferences.setEnglishKeyboardEnabled(true)
        precondition(KeyboardPreferences.activeLanguage() == .sinhala)
    }
    KeyboardPreferences.protectFromAutocorrect("HeLlLo")
    precondition(KeyboardPreferences.isAutocorrectProtected("HELLLO"))
    precondition(tiny.correction(for: "Helllo") == nil)
    KeyboardPreferences.removeAutocorrectProtection("helllo")
    precondition(tiny.correction(for: "Helllo") == "Hello")
    for _ in 0..<3 { KeyboardPreferences.recordAutocorrectionReversal(for: "HeLlLo") }
    precondition(tiny.correction(for: "helllo") == nil)
}
let warmStart = DispatchTime.now().uptimeNanoseconds
for _ in 0..<1000 { _ = englishCandidates("hel", after: ["say"]) }
let warmMS = Double(DispatchTime.now().uptimeNanoseconds - warmStart) / 1_000_000 / 1000
print(String(format: "English desktop timing: construction %.3f ms, cold load %.3f ms, repeated lookup %.4f ms", constructionMS, coldMS, warmMS))
print("English resources, correction, context, casing, learning isolation, preferences and protection passed")

// Inject spelling decisions to exercise UK behavior independently of the
// desktop's lack of UIKit. The simulator exercises the real UITextChecker.
struct BritishSpellingFixture: EnglishSpellingChecking {
    let words: Set<String> = ["the", "hello", "don't", "i'm", "colour", "colourful", "color", "café", "cat", "cot"]
    func isCorrect(_ word: String) -> Bool { words.contains(word.lowercased()) }
    func guesses(for word: String) -> [String] {
        ["teh": ["the"], "hlelo": ["hello"], "dont": ["don't"], "im": ["I'm"],
         "colourr": ["colour"], "zzzzz": ["hello"]][word.lowercased()] ?? []
    }
    func completions(for prefix: String) -> [String] { words.filter { $0.hasPrefix(prefix.lowercased()) }.sorted() }
}
let ukDefaults = UserDefaults(suiteName: englishSuite + ".uk")!
defer { ukDefaults.removePersistentDomain(forName: englishSuite + ".uk") }
let uk = EnglishPredictionProvider(databaseURL: root.appendingPathComponent("AksharaKeyboard/Resources/EnglishPrediction.sqlite3"),
    defaults: ukDefaults, spellingChecker: BritishSpellingFixture())
for (source, expected) in [("teh", "the"), ("Teh", "The"), ("TEH", "THE"), ("hlelo", "hello"),
                           ("dont", "don't"), ("im", "I'm"), ("i", "I"), ("colourr", "colour")] {
    precondition(uk.correction(for: source) == expected, "UK correction failed: \(source)")
}
for source in ["colour", "color", "don't", "café", "userName", "zzzzz", "foo_bar", "සිංහල"] {
    precondition(uk.correction(for: source) == nil, "UK correction changed literal: \(source)")
}
precondition(uk.candidates(for: .init(composingText: "don't", precedingWords: [], maximumResults: 3)).contains { $0.text == "don't" })
uk.recordCommittedWord("teh", after: nil)
precondition(uk.correction(for: "teh") == "the", "Natural learning promoted a misspelling")
KeyboardPreferences.protectFromAutocorrect("teh")
precondition(uk.correction(for: "teh") == nil)
KeyboardPreferences.removeAutocorrectProtection("teh")
var englishShift = EnglishShiftState()
englishShift.tap(at: 1, currentlyShifted: false)
precondition(englishShift.shifted(automatic: false))
englishShift.consumeLetter()
precondition(!englishShift.shifted(automatic: false))
englishShift.tap(at: 2, currentlyShifted: false)
englishShift.tap(at: 2.2, currentlyShifted: true)
precondition(englishShift.capsLocked)
englishShift.consumeLetter()
precondition(englishShift.shifted(automatic: false))
englishShift.tap(at: 3, currentlyShifted: true)
precondition(!englishShift.capsLocked && !englishShift.shifted(automatic: false))
englishShift.tap(at: 4, currentlyShifted: false)
englishShift.interruptDoubleTap()
englishShift.tap(at: 4.1, currentlyShifted: true)
precondition(!englishShift.capsLocked)
precondition(EnglishKeyAlternates.letters["e"]!.contains("é"))
print("UK spelling authority, contractions, swaps, pronoun, literal protection and caps lock passed")
tiny.flushPendingPersistence()
englishDefaults.removePersistentDomain(forName: englishSuite)
unavailableDefaults.removePersistentDomain(forName: englishSuite + ".empty")
try FileManager.default.removeItem(at: fixtureDirectory)

for isPad in [false, true] {
    for emoji in [false, true] {
        for language in [false, true] {
            for globe in [false, true] {
                for punctuation in [[], ["@", "."]] as [[String]] {
                    let keys = KeyboardBottomRow.keys(isPad: isPad, emoji: emoji, language: language, globe: globe, punctuation: punctuation)
                    if language { precondition(keys[1] == "language") }
                    if language && emoji { precondition(keys[2] == "emoji") }
                    for width: CGFloat in [256, 320, 393, 402, 600, 1024] {
                        let gap: CGFloat = 6
                        let small: CGFloat = isPad ? 60 : 44
                        let enter: CGFloat = 94
                        let scale = KeyboardBottomRow.controlScale(keys: keys, availableWidth: width, gap: gap, smallWidth: small, returnWidth: enter)
                        let budget = width - CGFloat(keys.count - 1) * gap
                        let controls = keys.reduce(CGFloat.zero) { $0 + ($1 == "space" ? 0 : $1 == "return" ? enter : small) * scale }
                        precondition(budget - controls >= budget * 0.32 - 0.001, "Space was squeezed by bottom controls")
                        precondition(scale > 0 && scale <= 1)
                    }
                }
            }
        }
    }
}
print("Bottom-row key order and Space width budgets passed (phone, iPad, one-handed, URL, optional keys)")

// Explicit suggestion separators participate in two *physical* Space taps.
for word in ["hello", "සිංහල"] {
    let before = word + " "
    precondition(KeyboardSpaceAction.resolve(before: before, hasSelection: false, compositionIsIdle: true,
        suggestionSpacePending: true, lastTap: nil, now: 10, periodEnabled: true) == .useSuggestionSpace)
    precondition(KeyboardSpaceAction.resolve(before: before, hasSelection: false, compositionIsIdle: true,
        suggestionSpacePending: false, lastTap: 10, now: 10.2, periodEnabled: true) == .replaceWithPeriod)
    precondition(KeyboardSpaceAction.resolve(before: before, hasSelection: false, compositionIsIdle: true,
        suggestionSpacePending: false, lastTap: 10, now: 11, periodEnabled: true) == .insert)
    precondition(KeyboardSpaceAction.resolve(before: before, hasSelection: true, compositionIsIdle: true,
        suggestionSpacePending: true, lastTap: 10, now: 10.2, periodEnabled: true) == .insert)
    precondition(KeyboardSpaceAction.resolve(before: before, hasSelection: false, compositionIsIdle: false,
        suggestionSpacePending: false, lastTap: 10, now: 10.2, periodEnabled: true) == .insert)
    precondition(KeyboardSpaceAction.resolve(before: before, hasSelection: false, compositionIsIdle: true,
        suggestionSpacePending: false, lastTap: 10, now: 10.2, periodEnabled: false) == .insert)
}
for before in ["", " ", "hello", "hello  ", "hello. ", "hello! ", "hello\n"] {
    precondition(KeyboardSpaceAction.resolve(before: before, hasSelection: false, compositionIsIdle: true,
        suggestionSpacePending: false, lastTap: 10, now: 10.2, periodEnabled: true) == .insert)
}
precondition(KeyboardSpaceAction.resolve(before: "“hello” ", hasSelection: false, compositionIsIdle: true,
    suggestionSpacePending: false, lastTap: 10, now: 10.2, periodEnabled: true) == .replaceWithPeriod)
for before in ["", " ", "Hello. ", "Hello!  ", "Hello? ", "Hello\n", "Hello\n  ", "“", "Hello. “"] {
    precondition(EnglishCapitalization.shouldShift(before: before, mode: .sentences), "Missing sentence capital: \(before)")
}
for before in ["h", "hello ", "example.", "Hello. w", "don't "] {
    precondition(!EnglishCapitalization.shouldShift(before: before, mode: .sentences), "Unexpected sentence capital: \(before)")
}
precondition(!EnglishCapitalization.shouldShift(before: "", mode: .none))
precondition(EnglishCapitalization.shouldShift(before: "hello ", mode: .words))
precondition(!EnglishCapitalization.shouldShift(before: "hello", mode: .words))
precondition(EnglishCapitalization.shouldShift(before: "hello", mode: .allCharacters))
print("Sinhala/English suggestion spacing, double-space period, and English capitalization passed")

for (before, after, replacement, expected) in [
    ("hello wor", "ld again", "world ", "hello world again"),
    ("hello wor", "ld", "world ", "hello world "),
    ("hello world", " again", "word ", "hello word again"),
    ("මම සිං", "හල ලියමි", "සිංහල ", "මම සිංහල ලියමි")
] {
    let context = EnglishWordContext(before: before, after: after)
    let span = context.replacementSpan(for: replacement)
    let left = before + after.prefix(span.advance)
    precondition(left.hasSuffix(span.text))
    let result = left.dropLast(span.text.count) + replacement + after.dropFirst(span.advance)
    precondition(result == expected, "Suggestion replacement damaged adjacent text: \(result)")
}
print("Suggestion replacement preserves adjacent words and reuses existing separators")

// The Space path may only use a completed ranking for the current Sinhala
// composition, never the visible chips left over from an asynchronous pass.
for (typed, selected) in [("දුර", "දුරකථනය"), ("දුර", "දුර"), ("සිං", "සිංහල")] {
    precondition(SpaceSuggestionEligibility.accepts(candidate: selected, displayedPrefix: typed,
        displayedGeneration: 7, currentPrefix: typed, currentGeneration: 7))
    precondition(!SpaceSuggestionEligibility.accepts(candidate: selected, displayedPrefix: typed,
        displayedGeneration: 7, currentPrefix: typed + "ක", currentGeneration: 8))
}
for candidate in [nil, "", "📞", "✦ අක්ෂර", "hello"] as [String?] {
    precondition(!SpaceSuggestionEligibility.accepts(candidate: candidate, displayedPrefix: "දුර",
        displayedGeneration: 7, currentPrefix: "දුර", currentGeneration: 7))
}
precondition(!SpaceSuggestionEligibility.accepts(candidate: "දුරකථනය", displayedPrefix: nil,
    displayedGeneration: nil, currentPrefix: "දුර", currentGeneration: 7))
precondition(!SpaceSuggestionEligibility.accepts(candidate: "දුරකථනය", displayedPrefix: "දුර",
    displayedGeneration: 6, currentPrefix: "දුර", currentGeneration: 7))
precondition(!SpaceSuggestionEligibility.accepts(candidate: "දුරකථනය", displayedPrefix: "",
    displayedGeneration: 7, currentPrefix: "", currentGeneration: 7))
precondition(KeyboardSpaceAction.resolve(before: "දුරකථනය ", hasSelection: false,
    compositionIsIdle: true, suggestionSpacePending: false, lastTap: 10,
    now: 10.2, periodEnabled: true) == .replaceWithPeriod)
print("Space suggestion preference, current-ranking eligibility, and period handoff passed")

// Live caches and pending writes must not resurrect personal data after reset.
do {
    let resetSuite = "lk.org.akshara.learning-reset-test"
    let store = UserDefaults(suiteName: resetSuite)!
    store.removePersistentDomain(forName: resetSuite)
    defer { store.removePersistentDomain(forName: resetSuite) }
    let si = SinhalaFrequencyListPredictionProvider(modelURL: nil, nextWordURL: nil,
        trigramURL: nil, sentenceStartURL: nil, defaults: store)
    let en = EnglishPredictionProvider(databaseURL: nil, defaults: store)
    let siRequest = SinhalaPredictionRequest(composingText: "දුර", precedingWords: [], maximumResults: 3)
    let enRequest = SinhalaPredictionRequest(composingText: "zzak", precedingWords: [], maximumResults: 3)
    si.recordCommittedWord("දුරකථනය", after: "මගේ")
    en.recordCommittedWord("zzakshara", after: "my")
    precondition(si.candidates(for: siRequest).contains { $0.text == "දුරකථනය" })
    precondition(en.candidates(for: enRequest).contains { $0.text == "zzakshara" })
    precondition(KeyboardPreferences.clearLearnedWords(in: store))
    si.flushPendingPersistence()
    en.flushPendingPersistence()
    precondition(si.candidates(for: siRequest).isEmpty)
    precondition(en.candidates(for: enRequest).isEmpty)
    precondition(KeyboardPreferences.learnedDataKeys.allSatisfy { store.object(forKey: $0) == nil })
    si.recordCommittedWord("දුරකථනය", after: nil)
    en.recordCommittedWord("zzakshara", after: nil)
    si.flushPendingPersistence()
    en.flushPendingPersistence()
    precondition(!si.candidates(for: siRequest).isEmpty)
    precondition(!en.candidates(for: enRequest).isEmpty)
}
print("Learning reset clears both live caches and pending saves; new learning resumes")

// The literal word must remain selectable even with no dictionary match or emoji.
precondition(CandidateRailLayout.words(typed: "ගෙදරා", ranked: ["ගෙදර", "ගෙදරට", "ගෙදරින්"])
             == ["ගෙදරා", "ගෙදර", "ගෙදරට"])
precondition(CandidateRailLayout.words(typed: "teh", ranked: ["the", "ten", "tea"])
             == ["teh", "the", "ten"])
precondition(CandidateRailLayout.words(typed: "customname", ranked: []) == ["customname", nil, nil])
precondition(CandidateRailLayout.words(typed: "word", ranked: ["word", "words", "words", "wording"])
             == ["word", "word", "words"])
precondition(CandidateRailLayout.words(typed: "", ranked: ["one", "two", "three"])
             == ["two", "one", "three"])
var withEmoji = CandidateRailLayout.words(typed: "ආදරෙ", ranked: ["ආදරය", "ආදරෙයි"])
withEmoji[2] = nil
precondition(withEmoji[0] == "ආදරෙ" && withEmoji[1] == "ආදරය")

// One undo must prevent the same automatic replacement on the next boundary,
// including when the user deletes and retypes the word during the session.
var rejectedCorrections = AutocorrectionRejection()
precondition(!rejectedCorrections.contains("ගෙදරා"))
rejectedCorrections.reject("ගෙදරා")
precondition(rejectedCorrections.contains("ගෙදරා"))
precondition(!rejectedCorrections.contains("ගෙදරට"))
rejectedCorrections.reject("Teh")
precondition(rejectedCorrections.contains("TEH"))
precondition(rejectedCorrections.contains("ගෙදරා"))
rejectedCorrections.reset()
precondition(!rejectedCorrections.contains("ගෙදරා") && !rejectedCorrections.contains("teh"))
print("Literal suggestion slots and immediate autocorrection rejection passed")

// Sidecars must preserve the runtime fallback exactly, and corrupted/stale
// artifacts must never change rankings or correction decisions.
do {
    let resources = root.appendingPathComponent("AksharaKeyboard/Resources")
    let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("akshara-sidecars-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
    let suite = "lk.org.akshara.sidecar-tests.\(UUID().uuidString)"
    let store = UserDefaults(suiteName: suite)!
    defer { try? FileManager.default.removeItem(at: temporary); store.removePersistentDomain(forName: suite) }
    let source = resources.appendingPathComponent("SinhalaNextWordModel.tsv")
    let fallbackSource = temporary.appendingPathComponent("SinhalaNextWordModel.tsv")
    try FileManager.default.copyItem(at: source, to: fallbackSource)
    func makeProvider(_ next: URL) -> SinhalaFrequencyListPredictionProvider {
        .init(modelURL: frequencyURL, nextWordURL: next, trigramURL: trigramURL,
              sentenceStartURL: sentenceStartURL, defaults: store)
    }
    let indexed = makeProvider(source), fallback = makeProvider(fallbackSource)
    indexed.prepareBundledModelsIfNeeded(); fallback.prepareBundledModelsIfNeeded()
    precondition(indexed.usesPrebuiltBigramIndex && !fallback.usesPrebuiltBigramIndex)
    for line in fixture.split(whereSeparator: \.isNewline) where !line.hasPrefix("#") {
        let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
        let request = SinhalaPredictionRequest(composingText: String(fields[0]),
            precedingWords: fields[1].split(separator: " ").map(String.init), maximumResults: 24)
        precondition(indexed.candidates(for: request) == fallback.candidates(for: request))
    }
    let cancelled = PredictionCancellationToken(); cancelled.cancel()
    let request = SinhalaPredictionRequest(composingText: "ක", precedingWords: ["එය"], maximumResults: 24)
    precondition(indexed.candidates(for: request, cancellation: cancelled).isEmpty)
    precondition(indexed.candidates(for: request) == fallback.candidates(for: request))
    precondition(indexed.nextKeyWeights(latinBuffer: "s", mode: .smartPhonetic, shifted: false,
        from: indexed.candidates(for: request), precedingWords: [], cancellation: cancelled).isEmpty)

    var broken = try Data(contentsOf: resources.appendingPathComponent("SinhalaNextWordModel.offsets"))
    broken[broken.count - 1] ^= 1
    let offsets = temporary.appendingPathComponent("SinhalaNextWordModel.offsets")
    try broken.write(to: offsets)
    let corrupted = makeProvider(fallbackSource)
    corrupted.prepareBundledModelsIfNeeded()
    precondition(!corrupted.usesPrebuiltBigramIndex && corrupted.candidates(for: request) == fallback.candidates(for: request))
    try Data(contentsOf: resources.appendingPathComponent("SinhalaNextWordModel.offsets")).write(to: offsets)
    var staleSource = try Data(contentsOf: fallbackSource); staleSource.append(10); try staleSource.write(to: fallbackSource)
    let stale = makeProvider(fallbackSource); stale.prepareBundledModelsIfNeeded()
    precondition(!stale.usesPrebuiltBigramIndex && stale.candidates(for: request) == fallback.candidates(for: request))

    let lexiconURL = resources.appendingPathComponent("SinhalaAutocorrect.lexicon")
    let fallbackLexicon = temporary.appendingPathComponent("SinhalaAutocorrect.lexicon")
    try FileManager.default.copyItem(at: lexiconURL, to: fallbackLexicon)
    let indexedCorrection = SinhalaAutocorrectionService(artifactURL: lexiconURL)
    let fallbackCorrection = SinhalaAutocorrectionService(artifactURL: fallbackLexicon)
    indexedCorrection.prepareIfNeeded(); fallbackCorrection.prepareIfNeeded()
    precondition(indexedCorrection.usesPrebuiltDeletionIndex && !fallbackCorrection.usesPrebuiltDeletionIndex)
    let lexicon = try Data(contentsOf: lexiconURL)
    var cursor = "AKSHARA_AUTOCORRECT_V1\0".utf8.count
    func integer(_ bytes: Int) -> Int {
        defer { cursor += bytes }
        return (0..<bytes).reduce(0) { $0 | (Int(lexicon[cursor + $1]) << (8 * $1)) }
    }
    let count = integer(4)
    var checked = 0
    for _ in 0..<count {
        let size = integer(2)
        let word = String(decoding: lexicon[cursor..<(cursor + size)], as: UTF8.self)
        cursor += size; _ = integer(4)
        if word.count >= 4, checked < 512 {
            for query in [String(word.dropLast()), String(word.dropFirst()), word + "ක"] {
                precondition(indexedCorrection.evaluate(query) == fallbackCorrection.evaluate(query))
            }
            checked += 1
        }
    }
    var damagedPostings = try Data(contentsOf: resources.appendingPathComponent("SinhalaAutocorrect.postings"))
    damagedPostings[damagedPostings.count - 1] ^= 1
    try damagedPostings.write(to: temporary.appendingPathComponent("SinhalaAutocorrect.postings"))
    let damagedCorrection = SinhalaAutocorrectionService(artifactURL: fallbackLexicon)
    damagedCorrection.prepareIfNeeded()
    precondition(!damagedCorrection.usesPrebuiltDeletionIndex)
}
print("Indexed/fallback rankings, correction postings, corruption, source hashes and cancellation passed")

do {
    let table = SinhalaEmojiSuggestions.loadIndex(from: root.appendingPathComponent("AksharaKeyboard/Resources/SinhalaEmojiIndex.json"))!
    let indexed = SinhalaEmojiPrefixIndex(index: table)
    func scanned(_ query: String) -> [String]? {
        if let hit = table[query], !hit.isEmpty { return hit }
        let scalars = Array(query.unicodeScalars)
        guard scalars.count >= 2 else { return nil }
        return table.filter { !$0.value.isEmpty && Array($0.key.unicodeScalars).starts(with: scalars) }
            .sorted { lhs, rhs in
                lhs.key.unicodeScalars.count == rhs.key.unicodeScalars.count
                    ? lhs.key < rhs.key : lhs.key.unicodeScalars.count < rhs.key.unicodeScalars.count
            }.first?.value
    }
    for token in table.keys.sorted().prefix(200) {
        for length in [2, 3, token.unicodeScalars.count] {
            let query = String(String.UnicodeScalarView(token.unicodeScalars.prefix(length)))
            precondition(indexed.lookup(query) == scanned(query))
        }
    }
    let search = EmojiKeywordSearchIndex(index: ["❤️": ["red heart"], "😂": ["face crying"],
        "🙏": ["pray"], "👍": ["thumbs up"], "👍🏽": ["thumbs up"]], locale: Locale(identifier: "en_US"))
    precondition(search.search("heart!") == ["❤️"])
    precondition(search.search("face/crying") == ["😂"])
    precondition(search.search("prayer") == ["🙏"])
    precondition(search.search("thumbs").count == 1)
    let token = PredictionCancellationToken(); token.cancel()
    precondition(search.search("heart", cancellation: token).isEmpty)
}
print("Indexed Sinhala emoji matches scanner; asynchronous keyword search semantics passed")

// Cancel at the first scan checkpoint, rather than before lookup starts.
do {
    let suite = "lk.org.akshara.mid-scan-test"
    let store = UserDefaults(suiteName: suite)!
    store.removePersistentDomain(forName: suite)
    defer { store.removePersistentDomain(forName: suite) }
    let provider = SinhalaFrequencyListPredictionProvider(modelURL: frequencyURL, nextWordURL: nextWordURL,
        trigramURL: trigramURL, sentenceStartURL: sentenceStartURL, defaults: store)
    provider.prepareBundledModelsIfNeeded()
    var checks = 0
    var token: PredictionCancellationToken!
    token = PredictionCancellationToken(onCheck: { checks += 1; if checks == 3 { token.cancel() } })
    let request = SinhalaPredictionRequest(composingText: "ක", precedingWords: [], maximumResults: 24)
    precondition(provider.candidates(for: request, cancellation: token).isEmpty && checks == 3)
    let expected = provider.candidates(for: request)
    precondition(expected.count == 24, "Cancelled results must not enter the cache")
    var weightChecks = 0
    var weightToken: PredictionCancellationToken!
    weightToken = PredictionCancellationToken(onCheck: { weightChecks += 1; if weightChecks == 3 { weightToken.cancel() } })
    precondition(provider.nextKeyWeights(latinBuffer: "k", mode: .smartPhonetic, shifted: false,
        from: expected, precedingWords: [], cancellation: weightToken).isEmpty)
    precondition(!provider.nextKeyWeights(latinBuffer: "k", mode: .smartPhonetic, shifted: false,
        from: expected, precedingWords: []).isEmpty)
}
print("Mid-scan cancellation and subsequent complete cache entries passed")

// A writer blocked on the interprocess lock must not block ranking or learning.
// New revisions remain dirty; reset generations reject snapshots captured earlier.
for englishMode in [false, true] {
    let suite = "lk.org.akshara.persistence-race-test.\(englishMode)"
    let store = UserDefaults(suiteName: suite)!
    store.removePersistentDomain(forName: suite)
    let englishProvider = EnglishPredictionProvider(defaults: store)
    let sinhalaProvider = SinhalaFrequencyListPredictionProvider(modelURL: frequencyURL, nextWordURL: nextWordURL,
        trigramURL: trigramURL, sentenceStartURL: sentenceStartURL, defaults: store)
    sinhalaProvider.prepareBundledModelsIfNeeded()
    let provider: SinhalaPredictionProviding = englishMode ? englishProvider : sinhalaProvider
    let initial = englishMode ? "aksharafirst" : "අක්ෂරමුල"
    let newer = englishMode ? "aksharanewer" : "අක්ෂරඅලුත්"
    let wordsKey = englishMode ? "prediction.english.words.v1" : "prediction.learnedWords.v1"
    func flush() {
        if englishMode { englishProvider.flushPendingPersistence() }
        else { sinhalaProvider.flushPendingPersistence() }
    }
    for reset in [false, true] {
        let locked = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        let unlocked = DispatchSemaphore(value: 0), flushed = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            precondition(KeyboardPreferences.withLearningPersistenceLock {
                locked.signal(); release.wait()
            })
            unlocked.signal()
        }
        precondition(locked.wait(timeout: .now() + 5) == .success)
        provider.recordCommittedWord(initial, after: nil)
        DispatchQueue.global(qos: .utility).async { flush(); flushed.signal() }
        // Allow the worker to reach the held disk lock; do not time disk speed.
        precondition(flushed.wait(timeout: .now() + 0.1) == .timedOut)
        let responsive = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            provider.recordCommittedWord(newer, after: nil)
            let request = SinhalaPredictionRequest(composingText: newer, precedingWords: [], maximumResults: 24)
            _ = provider.candidates(for: request)
            responsive.signal()
        }
        precondition(responsive.wait(timeout: .now() + 2) == .success, "Disk waits held the model lock")
        if reset {
            // Simulate the containing app resetting under the same held lock.
            store.set(UUID().uuidString, forKey: KeyboardPreferences.learningResetKey)
            for key in KeyboardPreferences.learnedDataKeys { store.removeObject(forKey: key) }
            store.synchronize()
        }
        release.signal()
        precondition(unlocked.wait(timeout: .now() + 5) == .success)
        precondition(flushed.wait(timeout: .now() + 5) == .success)
        flush()
        let saved = store.dictionary(forKey: wordsKey) ?? [:]
        if reset { precondition(saved.isEmpty, "A stale snapshot resurrected reset learning") }
        else { precondition(saved[newer] != nil, "A save cleared the dirty state of a newer revision") }
    }
    store.removePersistentDomain(forName: suite)
}
print("Sinhala/English persistence lock responsiveness, newer revisions and reset races passed")
