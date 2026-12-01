//
//  UnmatchedMarksTests.swift
//  Swash
//
//  Conformance tests for unmatched quotes and brackets (#267).
//

import Foundation
import PixerateMarkdown

private struct UnmatchedExpected: Decodable {
    var opener: String
    var openerLocation: Int
    var closing: String
    var result: String
}

private struct UnmatchedScenario: Decodable {
    var name: String
    var markdown: String
    var flavor: String
    var expected: [UnmatchedExpected]
}

func runUnmatchedMarksTests() {
    let fixtureURL = URL(fileURLWithPath: "Tests/WritingPartner/Fixtures/unmatched-marks.json")
    guard let data = try? Data(contentsOf: fixtureURL),
          let scenarios = try? JSONDecoder().decode([UnmatchedScenario].self, from: data) else {
        check(false, "Could not load Tests/WritingPartner/Fixtures/unmatched-marks.json")
        return
    }

    for scenario in scenarios {
        let flavor: MarkdownFlavor = scenario.flavor == "slack" ? .slack : .github
        let ns = scenario.markdown as NSString
        let doc = MarkdownDocument.parse(scenario.markdown)
        let findings = UnmatchedMarks.findings(in: ns, document: doc, flavor: flavor)
        check(findings.count == scenario.expected.count,
              "[\(scenario.name)] expected \(scenario.expected.count) findings, got \(findings.count): \(findings)")
        for (finding, exp) in zip(findings, scenario.expected) {
            check(finding.opener == exp.opener,
                  "[\(scenario.name)] expected opener '\(exp.opener)', got '\(finding.opener)'")
            check(finding.openerRange.location == exp.openerLocation,
                  "[\(scenario.name)] expected openerLocation \(exp.openerLocation), got \(finding.openerRange.location)")
            check(finding.closing == exp.closing,
                  "[\(scenario.name)] expected closing '\(exp.closing)', got '\(finding.closing)'")
            let applied = ns.replacingCharacters(in: finding.editRange, with: finding.replacement)
            check(applied == exp.result,
                  "[\(scenario.name)] expected result '\(exp.result)', got '\(applied)'")
        }
    }

    // Split markRange vs. edit.range semantics in PartnerMarks.moved and keepKey
    let text = "He said \"I'll be there." as NSString
    let doc = MarkdownDocument.parse(text as String)
    let findings = UnmatchedMarks.findings(in: text, document: doc)
    if let first = findings.first {
        let mark = first.toUncertainMark(id: 1)
        check(mark.range == first.openerRange, "Split mark range anchors at opening mark")
        check(mark.edit.range != mark.range, "Split edit.range is at sentence end")
        check(PartnerMarks.key(for: mark) != "\"", "keepKey is scoped to clause, not bare quote")

        // Typing between opener and sentence end keeps opener anchored and shifts edit.range
        let (midMoved, midEdited) = PartnerMarks.moved([mark], through: NSRange(location: 14, length: 0), replacement: "really ")
        check(midEdited.isEmpty && midMoved.count == 1, "Typing mid-clause keeps split mark")
        check(midMoved[0].range == first.openerRange, "Mid-clause typing keeps openerRange anchored")
        check(midMoved[0].edit.range.location == first.editRange.location + 7, "Mid-clause typing shifts edit.range")

        // Typing the closing quote manually settles the mark immediately
        let (_, closeEdited) = PartnerMarks.moved([mark], through: NSRange(location: text.length, length: 0), replacement: "\"")
        check(closeEdited.count == 1, "Typing closing quote settles unmatched mark immediately")
    } else {
        check(false, "Expected finding for split-range test")
    }
}
