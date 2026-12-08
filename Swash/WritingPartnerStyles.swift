//
//  WritingPartnerStyles.swift
//  Swash
//
//  The writing partner's styles (Settings › Writing › Partner style) on Mac, iPhone and iPad: every
//  text treatment the adopted Flair release offers, read from `FlairTextTreatments.all` at run time,
//  so taking a new Flair release adds its new treatments to the picker with no change here.
//  Ribbon curl (`WritingPartnerDefaults.defaultStyle`) stays the default and comes first, and a
//  stored style that Flair no longer offers falls back to it.
//

import FlairEffects
import SwiftUI

enum WritingPartnerStyles {
    /// Every treatment in `catalogue`, the partner's default first, then in Flair's own order.
    static func all(in catalogue: [FlairTextTreatment] = FlairTextTreatments.all) -> [FlairTextTreatment] {
        catalogue.filter { $0.id == WritingPartnerDefaults.defaultStyle }
            + catalogue.filter { $0.id != WritingPartnerDefaults.defaultStyle }
    }

    /// `id` if `catalogue` offers it; otherwise the default, so a style a newer Flair dropped (or
    /// an empty or garbled preference) shows and plays as ribbon curl.
    static func resolved(_ id: String?, in catalogue: [FlairTextTreatment] = FlairTextTreatments.all) -> String {
        guard let id, catalogue.contains(where: { $0.id == id }) else { return WritingPartnerDefaults.defaultStyle }
        return id
    }

    /// The chosen style's treatment, falling back as `resolved` does.
    static func treatment(_ id: String?) -> FlairTextTreatment? {
        FlairTextTreatments.treatment(id: resolved(id))
    }

    /// A picker selection over a stored style: it reads a style Flair no longer offers as the default,
    /// so the picker never shows a blank selection.
    static func selection(_ stored: Binding<String>) -> Binding<String> {
        Binding(get: { resolved(stored.wrappedValue) }, set: { stored.wrappedValue = $0 })
    }
}

/// The "Partner style" picker itself, shared by the Mac's and iOS's Settings › Writing.
struct WritingPartnerStylePicker: View {
    @Binding var style: String

    var body: some View {
        Picker("Partner style", selection: WritingPartnerStyles.selection($style)) {
            ForEach(WritingPartnerStyles.all(), id: \.id) { treatment in
                Text(treatment.name).tag(treatment.id)
            }
        }
    }
}

#Preview("Partner style picker") {
    @Previewable @State var style = WritingPartnerDefaults.defaultStyle
    Form {
        WritingPartnerStylePicker(style: $style)
        Text(WritingPartnerStyles.treatment(style)?.description ?? "")
    }
}

#Preview("Partner style picker - style Flair no longer offers") {
    @Previewable @State var style = "retired-style"
    Form {
        WritingPartnerStylePicker(style: $style)
        Text("Shows \(WritingPartnerStyles.resolved(style))")
    }
}
