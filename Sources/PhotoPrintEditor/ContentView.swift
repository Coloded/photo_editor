import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum WorkspaceSection: String, CaseIterable, Identifiable {
    case editor = "Одно фото"
    case mosaic = "Мозаика"

    var id: String { rawValue }

    func displayName(_ language: AppLanguage) -> String {
        switch self {
        case .editor: language == .ru ? "Одно фото" : "Single photo"
        case .mosaic: language == .ru ? "Мозаика" : "Mosaic"
        }
    }
}

struct ContentView: View {
    @EnvironmentObject private var settings: AppSettings
    @Binding var section: WorkspaceSection
    @ObservedObject var editorModel: EditorModel
    @ObservedObject var mosaicModel: MosaicModel

    var body: some View {
        VStack(spacing: 0) {
            Picker(settings.text("Режим", "Mode"), selection: $section) {
                ForEach(WorkspaceSection.allCases) { item in
                    Text(item.displayName(settings.language)).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .frame(width: 320)
            .padding(.vertical, 10)

            Divider()

            switch section {
            case .editor:
                SinglePhotoEditorView(model: editorModel, mosaic: mosaicModel, section: $section)
            case .mosaic:
                MosaicView(model: mosaicModel)
            }
        }
    }
}

private struct SinglePhotoEditorView: View {
    @EnvironmentObject private var settings: AppSettings
    @ObservedObject var model: EditorModel
    let mosaic: MosaicModel
    @Binding var section: WorkspaceSection
    @State private var isImporterPresented = false
    @State private var addingPhotos = false

    var body: some View {
        HStack(spacing: 0) {
            editorArea
            Divider()
            settingsPanel
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .disabled(model.isExporting)
        .fileImporter(
            isPresented: $isImporterPresented,
            allowedContentTypes: [.image],
            allowsMultipleSelection: true
        ) { result in
            guard case .success(let urls) = result, let first = urls.first else { return }
            if urls.count == 1 && !addingPhotos { model.loadImage(from: first) }
            else { addToMosaic { mosaic.loadImages(from: urls) } }
        }
        .onDrop(of: DropImageLoader.acceptedTypes, isTargeted: $model.isDropTargeted) { providers in
            receive(providers, paste: false)
        }
        .onPasteCommand(of: DropImageLoader.acceptedTypes) { providers in
            _ = receive(providers, paste: true)
        }
        .onChange(of: settings.language) { _ in model.refreshLanguage() }
    }

    private func receive(_ providers: [NSItemProvider], paste: Bool) -> Bool {
        guard let first = providers.first else { return false }
        if providers.count == 1 && model.previewImage == nil && !model.isImporting {
            model.loadImage(from: first, isPaste: paste)
        } else {
            addToMosaic { mosaic.loadImages(from: providers) }
        }
        return true
    }

    private func addToMosaic(_ load: @escaping @MainActor () -> Void) {
        Task { @MainActor in
            if model.isImporting {
                for await loading in model.$isImporting.values {
                    if !loading { break }
                }
            }
            do {
                try mosaic.includeEditorPhoto(model)
                section = .mosaic
                load()
            } catch {
                model.statusMessage = error.localizedDescription
            }
        }
    }

    private var editorArea: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Photo_Editor")
                        .font(.title2.weight(.semibold))
                    if model.previewImage != nil, model.validatedOutputSize != nil {
                        let paper = model.previewPaper
                        let label = model.zoomToOutput ? settings.text("Увеличено", "Zoomed")
                            : settings.text("Лист", "Paper") + " \(Int((paper.width * 25.4 / 72).rounded())) × \(Int((paper.height * 25.4 / 72).rounded())) " + settings.text("мм", "mm")
                        Text(label).foregroundStyle(.secondary)
                    } else {
                        Text(settings.text("Размер для печати и редактирование", "Print sizing and editing"))
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if let image = model.previewImage {
                    Button {
                        model.zoomToOutput.toggle()
                    } label: {
                        Image(systemName: model.zoomToOutput ? "minus.magnifyingglass" : "plus.magnifyingglass")
                    }
                    .help(model.zoomToOutput ? settings.text("Показать лист", "Show paper") : settings.text("Увеличить для редактирования", "Zoom to edit"))
                    .onChange(of: model.outputPoints) { _ in model.zoomToOutput = false }
                    PhotoCropControls(image: image, edits: model.photoEdits) { model.photoEdits = $0 }
                }
                Button {
                    addingPhotos = false
                    isImporterPresented = true
                } label: {
                    Label(model.previewImage == nil ? settings.text("Обзор…", "Browse…") : settings.text("Заменить…", "Replace…"), systemImage: "folder")
                }
                .keyboardShortcut("o", modifiers: .command)
            }
            .padding(20)

            ZStack {
                RoundedRectangle(cornerRadius: 18)
                    .fill(model.isDropTargeted ? Color.accentColor.opacity(0.10) : Color(nsColor: .controlBackgroundColor))
                    .overlay {
                        RoundedRectangle(cornerRadius: 18)
                            .strokeBorder(
                                model.isDropTargeted ? Color.accentColor : Color(nsColor: .separatorColor),
                                style: StrokeStyle(lineWidth: model.isDropTargeted ? 2 : 1, dash: model.previewImage == nil ? [8] : [])
                            )
                    }

                if model.previewImage != nil {
                    BlurCanvasView(model: model)
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                        .padding(14)
                } else {
                    VStack(spacing: 14) {
                        Image(systemName: "photo.badge.plus")
                            .font(.system(size: 54, weight: .light))
                            .foregroundStyle(Color.accentColor)
                        Text(settings.text("Перетащите фотографию", "Drop a photo"))
                            .font(.title3.weight(.semibold))
                        Text(settings.text(
                            "или выберите файл либо вставьте изображение через ⌘V",
                            "or choose a file or paste an image with ⌘V"
                        ))
                            .foregroundStyle(.secondary)
                        Button(settings.text("Выбрать фото…", "Choose photo…")) { isImporterPresented = true }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.large)
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 14)

            HStack {
                Image(systemName: model.previewImage == nil ? "info.circle" : "checkmark.circle.fill")
                    .foregroundStyle(model.previewImage == nil ? Color.secondary : Color.green)
                Text(model.statusMessage)
                    .lineLimit(1)
                Spacer()
                Text(model.sourceDescription)
                    .foregroundStyle(.secondary)
            }
            .font(.callout)
            .padding(.horizontal, 22)
            .padding(.bottom, 16)
        }
        .frame(minWidth: 600)
    }

    private var positionPicker: some View {
        let names = [
            settings.text("Сверху слева", "Top left"), settings.text("Сверху", "Top"), settings.text("Сверху справа", "Top right"),
            settings.text("Слева", "Left"), settings.text("По центру", "Center"), settings.text("Справа", "Right"),
            settings.text("Снизу слева", "Bottom left"), settings.text("Снизу", "Bottom"), settings.text("Снизу справа", "Bottom right")
        ]
        let icons = ["arrow.up.left", "arrow.up", "arrow.up.right", "arrow.left", "circle.fill",
                     "arrow.right", "arrow.down.left", "arrow.down", "arrow.down.right"]
        return HStack {
            VStack(alignment: .leading, spacing: 5) {
                Text(settings.text("Положение на листе", "Position on paper"))
                Text(names[model.sheetPosition.rawValue]).foregroundStyle(.secondary)
            }
            Spacer()
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(32), spacing: 4), count: 3), spacing: 4) {
                ForEach(SheetPosition.allCases, id: \.self) { position in
                    let selected = model.sheetPosition == position
                    Button {
                        model.sheetPosition = position
                        model.zoomToOutput = false
                    } label: {
                        Image(systemName: icons[position.rawValue])
                            .frame(width: 32, height: 24)
                            .foregroundStyle(selected ? Color.white : Color.primary)
                            .background(selected ? Color.accentColor : Color.secondary.opacity(0.15),
                                        in: RoundedRectangle(cornerRadius: 5))
                    }
                    .buttonStyle(.plain)
                    .help(names[position.rawValue])
                    .accessibilityLabel(names[position.rawValue])
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .frame(width: 104)
        }
    }

    private var settingsPanel: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                panelHeader(settings.text("Лист", "Paper"), systemImage: "doc")
                Picker(settings.text("Формат листа", "Paper size"), selection: $model.paperPresetID) {
                    ForEach(PaperPreset.all) { paper in
                        Text(paper.id.uppercased()).tag(paper.id)
                    }
                }
                Picker(settings.text("Формат фото", "Photo size"), selection: Binding(
                    get: { model.selectedPresetID }, set: { model.applyPreset($0) }
                )) {
                    ForEach(model.photoPresets) { preset in
                        Text(preset.id.hasPrefix("paper_") ? String(preset.id.dropFirst(6)).uppercased() : preset.displayName(settings.language)).tag(preset.id)
                    }
                }
                if model.selectedPresetID == "custom" {
                    Picker(settings.text("Единицы", "Units"), selection: Binding(
                        get: { model.unit }, set: { model.setUnit($0) }
                    )) {
                        ForEach(PrintUnit.allCases) { Text($0.displayName(settings.language)).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    HStack(spacing: 12) {
                        numberField(settings.text("Ширина", "Width"), value: $model.width)
                        numberField(settings.text("Высота", "Height"), value: $model.height)
                    }
                }
                if model.previewImage != nil {
                    Button {
                        addingPhotos = true
                        isImporterPresented = true
                    } label: {
                        Label(settings.text("Добавить фото в мозаику…", "Add photos to mosaic…"), systemImage: "plus")
                    }
                    Text(settings.text("Можно перетащить ещё фото на лист. Если места мало, снимки уменьшатся.",
                                       "Drop more photos onto the sheet. Photos shrink if needed to fit."))
                        .font(.caption).foregroundStyle(.secondary)
                }

                positionPicker

                Button {
                    model.swapDimensions()
                } label: {
                    Label(settings.text("Поменять местами", "Swap dimensions"), systemImage: "arrow.left.arrow.right")
                }
                .buttonStyle(.borderless)

                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        Text(settings.text("Разрешение", "Resolution"))
                        Spacer()
                        Text("\(model.dpi) DPI").foregroundStyle(.secondary)
                    }
                    Slider(value: Binding(
                        get: { Double(model.dpi) },
                        set: { model.dpi = Int($0.rounded()) }
                    ), in: 72...600, step: 1)
                    HStack {
                        Button("150") { model.dpi = 150 }
                        Button("300") { model.dpi = 300 }
                        Button("600") { model.dpi = 600 }
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                }

                Picker(settings.text("Кадрирование", "Cropping"), selection: $model.resizeMode) {
                    ForEach(ResizeMode.allCases) { Text($0.displayName(settings.language)).tag($0) }
                }
                if model.resizeMode == .fill {
                    Text(settings.text("При разных пропорциях края будут обрезаны. Чтобы сохранить весь кадр, выберите «Вписать с полями».",
                                       "If aspect ratios differ, the edges are cut off. Choose Fit with margins to keep the whole image."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Divider()
                panelHeader(settings.text("Полотно", "Canvas"), systemImage: "rectangle")
                Picker(settings.text("Размер полотна", "Canvas size"), selection: $model.customCanvas) {
                    Text(settings.text("По размеру фото", "Match photo")).tag(false)
                    Text(settings.text("Произвольный", "Custom")).tag(true)
                }
                if model.customCanvas {
                    HStack(spacing: 12) {
                        numberField(settings.text("Ширина", "Width"), value: $model.canvasWidth, changesPreset: false)
                        numberField(settings.text("Высота", "Height"), value: $model.canvasHeight, changesPreset: false)
                    }
                    Text(settings.text("В режиме «Вписать с полями» снимок целиком помещается на полотне.",
                                       "Fit with margins keeps the whole photo on the canvas."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                Divider()
                panelHeader(settings.text("Инструменты", "Tools"), systemImage: "pencil.and.outline")

                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 7) {
                    ForEach(EditorTool.allCases) { tool in
                        Button {
                            model.activeTool = tool
                        } label: {
                            Label(tool.displayName(settings.language), systemImage: tool.systemImage)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.bordered)
                        .tint(model.activeTool == tool ? Color.accentColor : Color.secondary)
                    }
                }

                if model.activeTool == .blur {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(settings.text("Размер кисти", "Brush size"))
                            Spacer()
                            Text(settings.text("\(model.brushLevel) из 10", "\(model.brushLevel) of 10"))
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: Binding(
                            get: { Double(model.brushLevel) },
                            set: { model.brushLevel = Int($0.rounded()) }
                        ), in: 1...10, step: 1)
                        Text(settings.text(
                            "Проведите мышью по фотографии, чтобы размыть выбранное место.",
                            "Drag over the photo to blur an area."
                        ))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    HStack {
                        Button(settings.text("Отменить размытие", "Undo blur")) { model.undoBlur() }
                            .disabled(model.previewImage == nil)
                        Button(settings.text("Сбросить", "Reset")) { model.resetBlur() }
                            .disabled(model.previewImage == nil)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 9) {
                        HStack {
                            Text(settings.text("Толщина линии", "Line width"))
                            Spacer()
                            Text(settings.text("\(model.lineWidth) из 10", "\(model.lineWidth) of 10"))
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: Binding(
                            get: { Double(model.lineWidth) },
                            set: { model.lineWidth = Int($0.rounded()) }
                        ), in: 1...10, step: 1)
                        ColorPicker(
                            settings.text("Цвет линии", "Line color"),
                            selection: Binding(
                                get: { Color(nsColor: model.drawingColor) },
                                set: { model.drawingColor = NSColor($0) }
                            ),
                            supportsOpacity: true
                        )
                        Text(settings.text(
                            "Нажмите на фотографию и протяните мышь до конечной точки фигуры.",
                            "Click the photo and drag to the shape's end point."
                        ))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    HStack {
                        Button(settings.text("Отменить фигуру", "Undo shape")) { model.undoAnnotation() }
                        Button(settings.text("Очистить фигуры", "Clear shapes")) { model.resetAnnotations() }
                    }
                }

                Divider()
                panelHeader(settings.text("Экспорт", "Export"), systemImage: "square.and.arrow.down")

                Picker(settings.text("Формат", "Format"), selection: $model.exportFormat) {
                    ForEach(ExportFormat.allCases) { Text($0.rawValue).tag($0) }
                }

                if model.exportFormat == .jpeg || model.exportFormat == .heic {
                    VStack(alignment: .leading, spacing: 7) {
                        HStack {
                            Text(settings.text("Качество", "Quality"))
                            Spacer()
                            Text("\(Int(model.jpegQuality * 100))%")
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $model.jpegQuality, in: 0.5...1.0, step: 0.01)
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(settings.text("Итоговый файл", "Output file"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(model.outputDescription)
                        .font(.system(.body, design: .monospaced).weight(.medium))
                    Text(settings.text(
                        "Ожидаемый размер: ≈ \(model.estimatedFileSizeText)",
                        "Estimated size: ≈ \(model.estimatedFileSizeText)"
                    ))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }

                HStack {
                    Button {
                        model.save()
                    } label: {
                        Label(settings.text("Сохранить как…", "Save as…"), systemImage: "square.and.arrow.down")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(!model.canSave)
                    .keyboardShortcut("s", modifiers: .command)
                    Button {
                        model.printPhoto()
                    } label: {
                        Label(settings.text("Печать…", "Print…"), systemImage: "printer")
                    }
                    .controlSize(.large)
                    .disabled(!model.canSave)
                    .keyboardShortcut("p", modifiers: .command)
                }
            }
            .padding(22)
        }
        .frame(width: 320)
        .background(.ultraThinMaterial)
    }

    private func panelHeader(_ title: String, systemImage: String) -> some View {
        Label(title, systemImage: systemImage)
            .font(.headline)
    }

    private func numberField(_ title: String, value: Binding<Double>, changesPreset: Bool = true) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 5) {
                TextField(title, value: Binding(get: { value.wrappedValue }, set: {
                    value.wrappedValue = $0
                    if changesPreset { model.markSizeAsCustom() }
                }), format: .number.precision(.fractionLength(0...2)))
                    .textFieldStyle(.roundedBorder)
                Text(model.unit.displayName(settings.language)).foregroundStyle(.secondary)
            }
        }
    }
}
