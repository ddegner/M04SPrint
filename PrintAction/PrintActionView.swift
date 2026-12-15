import M04SCore
import SwiftUI

struct PrintActionView: View {
    @ObservedObject var model: PrintActionModel
    @ObservedObject var printerSetup: SettingsModel
    let dismiss: () -> Void
    @State private var showOptions = false

    private var loadedRoll: Binding<RollWidth> {
        Binding(get: { model.settings.roll }, set: { width in
            printerSetup.settings.roll = width
            model.settings.roll = printerSetup.settings.roll
        })
    }

    var body: some View {
        let request = model.previewRequest
        NavigationStack {
            Form {
                if !model.finished {
                    Section("Printer") {
                        PrinterControls(model: printerSetup)
                        Picker("Loaded roll", selection: loadedRoll) {
                            ForEach(RollWidth.allCases) { Text($0.label).tag($0) }
                        }
                    }
                    .disabled(model.printing)
                }
                if model.isPhoto, !model.finished {
                    PhotoOrientationPicker(selection: $model.photoOrientation, roll: model.settings.roll,
                                           horizontal: model.photoLayout(for: .horizontal),
                                           vertical: model.photoLayout(for: .vertical))
                        .disabled(model.printing)
                }
                if let preview = model.preview {
                    Section("Preview") {
                        Image(decorative: preview, scale: 1)
                            .resizable()
                            .interpolation(.none)
                            .scaledToFit()
                            .frame(maxWidth: .infinity, maxHeight: 300)
                            .background(.white)
                            .accessibilityLabel("Monochrome print preview")
                        if let length = model.printedLengthMM {
                            LabeledContent("Print length", value: "\(length.formatted(.number.precision(.fractionLength(0...1)))) mm")
                        }
                    }
                } else if model.pageCount > 0, model.message.isEmpty {
                    Section("Preview") {
                        ProgressView("Preparing preview…")
                    }
                }
                if model.loading || model.printing || !model.message.isEmpty {
                    Section {
                        if model.loading || model.printing {
                            ProgressView(model.message)
                        } else {
                            Text(model.message)
                        }
                    }
                    .accessibilityIdentifier("printStatus")
                }
                if model.pageCount > 0, !model.finished {
                    Section {
                        DisclosureGroup("Print Options", isExpanded: $showOptions) {
                            Picker("Roll Length", selection: $model.rollLength) {
                                ForEach(RollLengthChoice.allCases) { Text($0.rawValue).tag($0) }
                            }
                            if model.rollLength == .custom {
                                LabeledContent("Length (mm)") {
                                    TextField("Length in millimeters", value: $model.customLengthMM, format: .number)
                                        .keyboardType(.decimalPad)
                                        .multilineTextAlignment(.trailing)
                                }
                            }
                            if model.pageCount > 1 {
                                Stepper("First page \(model.startPage)", value: $model.startPage, in: 1...model.lastPage)
                                Stepper("Last page \(model.lastPage)", value: $model.lastPage,
                                        in: model.startPage...model.pageCount)
                            }
                            Stepper("Copies \(model.copies)", value: $model.copies, in: 1...10)
                            ThermalControls(settings: $model.settings)
                        }
                        .disabled(model.printing)
                    }
                }
            }
            .navigationTitle("Print to M04S")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(model.finished ? "Done" : "Cancel") {
                        if model.printing { model.cancelPrinting() } else { dismiss() }
                    }
                }
                if !model.finished {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Print") {
                            guard let printer = printerSetup.configuration.printer, !printerSetup.working else { return }
                            model.printDocument(using: printer)
                        }
                        .disabled(!model.canPrint || printerSetup.configuration.printer == nil || printerSetup.working)
                    }
                }
            }
            .task { await model.load() }
            .task(id: request) {
                await model.renderPreview(for: request)
            }
        }
    }
}
