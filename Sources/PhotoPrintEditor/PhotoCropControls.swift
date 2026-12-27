import SwiftUI

struct PhotoCropControls: View {
    @EnvironmentObject private var settings: AppSettings
    @State private var showsCrop = false
    let image: NSImage
    let edits: PhotoEdits
    let onChange: (PhotoEdits) -> Void

    var body: some View {
        HStack {
            Button { rotate(clockwise: false) } label: { Image(systemName: "rotate.left") }
                .help(settings.text("Повернуть налево", "Rotate left"))
                .accessibilityLabel(settings.text("Повернуть налево", "Rotate left"))
            Button { rotate(clockwise: true) } label: { Image(systemName: "rotate.right") }
                .help(settings.text("Повернуть направо", "Rotate right"))
                .accessibilityLabel(settings.text("Повернуть направо", "Rotate right"))
            Button { showsCrop = true } label: {
                Label(settings.text("Обрезать…", "Crop…"), systemImage: "crop")
            }
        }
        .sheet(isPresented: $showsCrop) {
            PhotoCropSheet(image: image, edits: edits, onApply: onChange)
        }
    }

    private func rotate(clockwise: Bool) {
        var next = edits
        next.rotate(clockwise: clockwise)
        onChange(next)
    }
}

private struct PhotoCropSheet: View {
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.dismiss) private var dismiss
    @State private var selection: CGRect
    @State private var draft: CGRect?
    let image: NSImage
    let edits: PhotoEdits
    let onApply: (PhotoEdits) -> Void

    init(image: NSImage, edits: PhotoEdits, onApply: @escaping (PhotoEdits) -> Void) {
        self.image = image
        self.edits = edits
        self.onApply = onApply
        _selection = State(initialValue: edits.crop)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(settings.text("Кадрирование фото", "Crop photo")).font(.headline)
            Text(settings.text("Мышью нарисуйте рамку вокруг области, которую хотите оставить.",
                               "Drag a rectangle around the area you want to keep."))
                .foregroundStyle(.secondary)
            GeometryReader { proxy in
                let oriented = edits.orientedSize(image.size)
                let scale = min(proxy.size.width / oriented.width, proxy.size.height / oriented.height)
                let size = CGSize(width: oriented.width * scale, height: oriented.height * scale)
                let crop = draft ?? selection
                let rect = CGRect(x: crop.minX * size.width, y: crop.minY * size.height,
                                  width: crop.width * size.width, height: crop.height * size.height)
                ZStack {
                    Image(nsImage: image)
                        .resizable()
                        .frame(width: image.size.width * scale, height: image.size.height * scale)
                        .rotationEffect(.degrees(Double(edits.turns) * 90))
                    Path { path in
                        path.addRect(CGRect(origin: .zero, size: size))
                        path.addRect(rect)
                    }
                    .fill(.black.opacity(0.58), style: FillStyle(eoFill: true))
                    Path { $0.addRect(rect) }.stroke(.white, lineWidth: 1.5)
                }
                .frame(width: size.width, height: size.height)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 2)
                    .onChanged { value in draft = cropRect(value, in: size) }
                    .onEnded { value in
                        let next = cropRect(value, in: size)
                        if next.width >= 0.01 && next.height >= 0.01 { selection = next }
                        draft = nil
                    })
                .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
            }
            .frame(width: 620, height: 420)

            HStack {
                Button(settings.text("Весь кадр", "Full image")) { selection = PhotoEdits.full }
                Spacer()
                Button(settings.text("Отмена", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(settings.text("Применить", "Apply")) {
                    var next = edits
                    next.crop = selection
                    onApply(next)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
    }

    private func cropRect(_ value: DragGesture.Value, in size: CGSize) -> CGRect {
        func clamped(_ n: CGFloat) -> CGFloat { min(1, max(0, n)) }
        let x1 = clamped(value.startLocation.x / size.width), x2 = clamped(value.location.x / size.width)
        let y1 = clamped(value.startLocation.y / size.height), y2 = clamped(value.location.y / size.height)
        return CGRect(x: min(x1, x2), y: min(y1, y2), width: abs(x2 - x1), height: abs(y2 - y1))
    }
}
