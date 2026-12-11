import SwiftUI

struct ContentView: View {
    @StateObject private var model = BenchModel()
    @State private var copied = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Audio") {
                    TextField("RSS feed or audio URL", text: $model.source)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    Picker("Length", selection: $model.clip) {
                        ForEach(ClipLength.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }

                Section("Engines") {
                    ForEach(Engine.allCases) { engine in
                        Toggle(engine.rawValue, isOn: Binding(
                            get: { model.enabled.contains(engine) },
                            set: { on in
                                if on { model.enabled.insert(engine) } else { model.enabled.remove(engine) }
                            }))
                    }
                }

                Section {
                    Button(model.running ? "Running…" : "Run benchmark") {
                        Task { await model.run() }
                    }
                    .disabled(model.running || model.enabled.isEmpty)
                    Text(model.status).font(.footnote).foregroundStyle(.secondary)
                } footer: {
                    Text("Keep the app open and the phone plugged in. The screen stays on while it runs. First runs download models (≈1.5 GB for large-v3-turbo).")
                }

                if !model.results.isEmpty {
                    Section("Results") {
                        if !model.episodeTitle.isEmpty {
                            Text(model.episodeTitle).font(.footnote)
                        }
                        ForEach(model.results) { r in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(r.engine.rawValue).font(.headline)
                                Text(String(format: "%.1f× real time  ·  RTF %.3f", r.speed, r.rtf))
                                    .font(.title3.monospacedDigit())
                                Text(String(format: "%.0f s audio in %.1f s · load %.1f s · %d words · thermal %@",
                                            r.audioSeconds, r.transcribeSeconds, r.loadSeconds, r.words, r.thermal))
                                    .font(.caption).foregroundStyle(.secondary)
                                Text(r.preview).font(.caption2).lineLimit(3)
                            }
                        }
                        Button(copied ? "Copied" : "Copy results") {
                            UIPasteboard.general.string = model.report
                            copied = true
                        }
                    }
                }
            }
            .navigationTitle("Offload Bench")
        }
    }
}
