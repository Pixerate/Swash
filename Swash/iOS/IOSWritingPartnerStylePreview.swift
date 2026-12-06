//
//  IOSWritingPartnerStylePreview.swift
//  Swash
//
//  Settings › Writing › Partner style on iPhone and iPad (#229): the same Flair text
//  treatments and level-aware sample as the Mac's (WritingPartnerStyleSettings.swift), drawn in a
//  UIView. Off shows the sentence as typed; Copyedit fixes a misspelt word; Ghostwrite rewrites
//  rough notes as prose.
//

#if os(iOS)
import FlairEffects
import SwiftUI
import UIKit

/// The "Partner style" picker and its preview of `level`. `header` and `note` let Settings make it
/// the Writing Partner section itself while the partner is off and its other preferences are hidden.
struct IOSWritingPartnerStyleSection: View {
    var level: WritingPartnerMode
    var header: String?
    var note: String?
    @AppStorage(WritingPartnerDefaults.style) private var style = WritingPartnerDefaults.defaultStyle

    /// Every treatment, the partner's default first.
    private var styles: [FlairTextTreatment] {
        FlairTextTreatments.all.sorted { a, b in
            (a.id == WritingPartnerDefaults.defaultStyle ? 0 : 1) < (b.id == WritingPartnerDefaults.defaultStyle ? 0 : 1)
        }
    }

    var body: some View {
        Section {
            Picker("Partner style", selection: $style) {
                ForEach(styles, id: \.id) { treatment in
                    Text(treatment.name).tag(treatment.id)
                }
            }
            IOSWritingPartnerStylePreview(style: style, level: level)
                .frame(height: 56)
                .listRowInsets(EdgeInsets())
                .accessibilityElement()
                .accessibilityLabel(WritingPartnerPreviewScript.script(for: level).accessibilityLabel)
        } header: {
            if let header {
                Text(header)
            }
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                if let note {
                    Text(note)
                }
                Text(FlairTextTreatments.treatment(id: style)?.description ?? "")
            }
        }
    }
}

/// What a writing partner mode does, the first time it's chosen from the Writing menu (#314).
struct IOSWritingPartnerModeIntroduction: View {
    let mode: WritingPartnerMode
    var onDone: () -> Void = {}
    @AppStorage(WritingPartnerDefaults.style) private var style = WritingPartnerDefaults.defaultStyle

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Label(mode.title, image: mode.symbolName)
                    .font(.headline)
                Text(mode.summary)
                IOSWritingPartnerStylePreview(style: style, level: mode)
                    .frame(height: 56)
                    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
                    .accessibilityElement()
                    .accessibilityLabel(WritingPartnerPreviewScript.script(for: mode).accessibilityLabel)
                Text("Every fix is its own undo. Undo one and the partner learns to make it less often.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if mode == .ghostwrite {
                    Text(WritingPartnerPrivacy.footer("When you pause, the paragraph you just wrote goes to Pixerate to be rewritten. Code, math and tables are never sent."))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Button("Got It", action: onDone)
                    .buttonStyle(.borderedProminent)
                    .frame(maxWidth: .infinity)
            }
            .padding(20)
        }
    }
}

#Preview("Mode introduction - Copyedit") {
    IOSWritingPartnerModeIntroduction(mode: .copyedit)
}

#Preview("Mode introduction - Ghostwrite") {
    IOSWritingPartnerModeIntroduction(mode: .ghostwrite)
}

struct IOSWritingPartnerStylePreview: UIViewRepresentable {
    let style: String
    let level: WritingPartnerMode

    func makeUIView(context: Context) -> IOSWritingPartnerStylePreviewView { IOSWritingPartnerStylePreviewView() }

    func updateUIView(_ view: IOSWritingPartnerStylePreviewView, context: Context) {
        view.style = style
        view.level = level
    }
}

/// A sample sentence the partner's cursor changes in the chosen style, as the chosen level would.
final class IOSWritingPartnerStylePreviewView: UIView {
    /// The line starts empty and the writer types the sample before the partner steps in.
    private static let writeMs: Double = 45
    private static let writePause: Double = 500
    private static let selectAt: Double = 700
    private static let selectMs: Double = 180
    private static let typeMs: Double = 70
    private static let hold: Double = 2600

    var style = WritingPartnerDefaults.defaultStyle {
        didSet { if style != oldValue { stages = nil; restart() } }
    }

    var level: WritingPartnerMode = .copyedit {
        didSet {
            guard level != oldValue else { return }
            script = WritingPartnerPreviewScript.script(for: level)
            restart()
        }
    }

    private var script = WritingPartnerPreviewScript.script(for: .copyedit)
    private let renderer = FlairTextTreatmentRenderer()
    private let label = CATextLayer()
    /// The writer's own caret while the sample is typed in.
    private let writerCaret = CALayer()
    private var stages: FlairJSON?
    private var start = CACurrentMediaTime() * 1000
    private var link: CADisplayLink?
    private let font = UIFont.preferredFont(forTextStyle: .body)

    private var writingDuration: Double {
        Self.writeMs * Double(script.original.count) + Self.writePause
    }

    private var typeEnd: Double {
        Self.selectAt + Self.selectMs + Self.typeMs * Double(script.right.count + 1)
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = false
        label.font = font
        label.fontSize = font.pointSize
        label.actions = ["contents": NSNull(), "string": NSNull(), "foregroundColor": NSNull()]
        layer.addSublayer(renderer.behindLayer)
        layer.addSublayer(label)
        layer.addSublayer(renderer.aboveLayer)
        writerCaret.actions = ["position": NSNull(), "bounds": NSNull(), "hidden": NSNull(), "backgroundColor": NSNull()]
        layer.addSublayer(writerCaret)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _: UITraitCollection) in
            self.stages = nil
            self.draw()
        }
        // Reduce Motion shows a still frame, the partner's change made (#379)
        NotificationCenter.default.addObserver(self, selector: #selector(reduceMotionChanged),
                                               name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
    }

    required init?(coder: NSCoder) { nil }

    /// Nonisolated: an isolated deinit crashes on the iOS Simulator (GOTCHAS #103).
    nonisolated deinit {}

    override func didMoveToWindow() {
        super.didMoveToWindow()
        restart()
    }

    private func restart() {
        link?.invalidate()
        link = nil
        start = CACurrentMediaTime() * 1000
        draw()
        guard window != nil, script.plays, !UIAccessibility.isReduceMotionEnabled else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    override func removeFromSuperview() {
        link?.invalidate()
        link = nil
        super.removeFromSuperview()
    }

    @objc private func tick() { draw() }

    @objc private func reduceMotionChanged() { restart() }

    private func width(_ text: String) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: font]).width
    }

    private static func rgba(_ color: UIColor, in traits: UITraitCollection) -> FlairRGBA {
        IOSWritingPartnerOverlay.rgba(color, in: traits)
    }

    /// The editor overlay's look for the chosen style, so the preview matches it.
    private func resolvedStages() -> FlairJSON? {
        if let stages { return stages }
        stages = IOSWritingPartnerOverlay.look(id: style, traits: traitCollection)?.stages
        return stages
    }

    private func draw() {
        guard let stages = resolvedStages() else { return }
        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        let plan = { (stage: FlairTextTreatmentStage, time: Double, target: FlairTreatmentTarget) in
            FlairTextTreatments.planResolved(stages, stage: stage, time: max(0, time), target: target, reduceMotion: reduceMotion)
        }
        let ink = UIColor.label.resolvedColor(with: traitCollection)
        let background = UIColor.secondarySystemGroupedBackground.resolvedColor(with: traitCollection)
        backgroundColor = background

        let lineHeight = font.lineHeight
        let origin = CGPoint(x: 16, y: max(4, (bounds.height - lineHeight) / 2))
        let wordX = origin.x + width(script.before)
        let line = { (word: String) in CGRect(x: wordX, y: origin.y, width: self.width(word), height: lineHeight) }
        let caret = { (x: CGFloat) in FlairTreatmentCaret(x: Double(x), y: Double(origin.y), height: Double(lineHeight)) }

        var time = CACurrentMediaTime() * 1000 - start
        if reduceMotion {
            // A still frame: the sample as the partner leaves it
            time = writingDuration + typeEnd + Self.hold
        } else if time > writingDuration + typeEnd + Self.hold {
            start = CACurrentMediaTime() * 1000
            time = 0
        }

        // First the writer types the sample into an empty line, with an ordinary caret
        var written: String?
        if script.plays && time < writingDuration {
            written = String(script.original.prefix(min(script.original.count, Int(time / Self.writeMs))))
        }
        time -= script.plays ? writingDuration : 0

        var plans: [FlairTextTreatmentPlan] = []
        var shown = script.wrong
        if written != nil {
            // The partner hasn't stepped in yet
        } else if !script.plays {
            // Off: the sentence as typed, and no partner
        } else if time < Self.selectAt {
            plans.append(plan(.caret, time, FlairTreatmentTarget(caret: caret(wordX + width(script.wrong)))))
        } else if time < Self.selectAt + Self.selectMs {
            let target = FlairTreatmentTarget(lines: [line(script.wrong)], caret: caret(wordX + width(script.wrong)))
            plans.append(plan(.selecting, time - Self.selectAt, target))
            plans.append(plan(.caret, time, FlairTreatmentTarget(caret: target.caret)))
        } else if time < typeEnd {
            let typing = time - Self.selectAt - Self.selectMs
            let typed = String(script.right.prefix(min(script.right.count, Int(typing / Self.typeMs))))
            let head = caret(wordX + width(typed))
            let target = FlairTreatmentTarget(lines: [line(script.wrong)], caret: head, text: typed,
                                              color: Self.rgba(ink, in: traitCollection),
                                              background: Self.rgba(background, in: traitCollection))
            plans.append(plan(.typing, typing, target))
            plans.append(plan(.caret, time, FlairTreatmentTarget(caret: head)))
        } else {
            shown = script.right
            let target = FlairTreatmentTarget(lines: [line(script.right)], caret: caret(wordX + width(script.right)))
            let landed = plan(.landed, time - typeEnd, target)
            if !landed.done { plans.append(landed) }
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        label.contentsScale = window?.screen.scale ?? 2
        label.foregroundColor = ink.cgColor
        label.string = written ?? (script.before + shown + script.after)
        writerCaret.isHidden = written == nil
        if let written {
            writerCaret.backgroundColor = ink.cgColor
            writerCaret.frame = CGRect(x: origin.x + width(written), y: origin.y, width: 2, height: lineHeight)
        }
        label.frame = CGRect(x: origin.x, y: origin.y, width: max(120, bounds.width - origin.x * 2), height: lineHeight + 2)
        CATransaction.commit()
        renderer.contentsScale = label.contentsScale
        renderer.draw(plans, font: font as CTFont)
    }
}

#Preview("Partner style", traits: .sizeThatFitsLayout) {
    @Previewable @State var level = WritingPartnerMode.copyedit
    Form {
        Picker("Level", selection: $level) {
            ForEach(WritingPartnerMode.allCases) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
        IOSWritingPartnerStyleSection(level: level)
    }
}
#endif
