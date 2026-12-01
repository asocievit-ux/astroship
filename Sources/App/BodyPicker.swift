import simd
import SwiftUI
import UIKit
import AstroCore

/// Fly-to picker: the Sun and planets as a horizontal row of round thumbnails in solar-system order,
/// then dwarf planets & asteroids, moons grouped under their planet, and comets. Thumbnails are
/// rendered from the app's own textures (tools/make_thumbs.py, Solar System Scope CC BY 4.0).
struct BodyPicker: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    private static let planets: [BodyID] = [.sun, .mercury, .venus, .earth, .mars, .jupiter, .saturn, .uranus, .neptune]
    private static let small: [BodyID] = [.ceres, .vesta, .pluto, .eris, .haumea, .makemake]
    private static let moonParents: [BodyID] = [.earth, .mars, .jupiter, .saturn, .uranus, .neptune, .pluto]

    var body: some View {
        NavigationStack {
            List {
                Section(L("picker.planets")) { row(Self.planets, size: 62) }
                Section(L("picker.dwarfs")) { row(Self.small, size: 50) }
                Section(L("picker.moons")) {
                    ForEach(Self.moonParents, id: \.self) { p in
                        let moons = Catalog.all.filter { $0.kind == .moon && $0.parent == p }.map(\.id)
                        if !moons.isEmpty {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(p.localizedName).font(.caption).foregroundStyle(.secondary)
                                row(moons, size: 44, inset: false)
                            }
                            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 4, trailing: 0))
                        }
                    }
                }
                Section(L("picker.comets")) {
                    row(Catalog.all.filter { $0.kind == .comet }.map(\.id), size: 44)
                }
            }
            .navigationTitle(L("picker.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button(L("common.done")) { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func row(_ ids: [BodyID], size: CGFloat, inset: Bool = true) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: 14) {
                ForEach(ids, id: \.self) { id in
                    Button {
                        model.select(id)
                        dismiss()
                    } label: {
                        VStack(spacing: 5) {
                            // Saturn's asset includes rings, so the globe is only 0.41 of the
                            // square (other planets 0.92). Scale the thumb so the globe matches,
                            // let the rings extend, and keep the row's layout height at `size`.
                            let scale: CGFloat = id == .saturn ? (0.92 / 0.41) : 1
                            let drawn = size * scale
                            BodyThumb(id: id)
                                .frame(width: drawn, height: drawn)
                                .frame(width: drawn, height: size)
                                .overlay {
                                    if id == model.focus {
                                        Image(systemName: "checkmark.circle.fill")
                                            .font(.system(size: 14)).foregroundStyle(Color.accentColor)
                                            .background(Circle().fill(Color.black))
                                            .frame(width: size, height: size, alignment: .bottomTrailing)
                                    }
                                }
                            Text(id.localizedName).font(.caption2).foregroundStyle(.primary)
                                .lineLimit(1).fixedSize()
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(id.localizedName)
                }
            }
            .padding(.vertical, 10)
            .padding(.trailing, 16)
        }
        .listRowInsets(inset ? EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 0) : EdgeInsets())
    }
}
