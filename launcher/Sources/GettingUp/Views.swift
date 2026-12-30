import SetupCore
import SwiftUI
import UniformTypeIdentifiers

struct LauncherView: View {
    @ObservedObject var model: LauncherModel
    @State private var isTarget = false

    var body: some View {
        VStack(spacing: 0) {
            Banner()
            Group {
                if let p = model.progress { SetupProgress(progress: p, stop: model.stopSetup) }
                else {
                    switch model.state {
                    case .nothing: Welcome(model: model, isTarget: isTarget)
                    case .needsBuild: Rebuild(model: model)
                    case .ready: Ready(model: model)
                    }
                }
            }
            .padding(24)
        }
        .background(Color.wall)
        .onDrop(of: [.fileURL], isTargeted: $isTarget) { items in
            guard model.state == .nothing, model.hasCompiler, !model.isBusy, let item = items.first else { return false }
            _ = item.loadObject(ofClass: URL.self) { url, _ in
                if let url { Task { @MainActor in model.install(url) } }
            }
            return true
        }
        .alert(item: $model.failure) { f in
            if let log = f.log {
                Alert(title: Text(f.title), message: Text(f.message),
                      primaryButton: .default(Text("OK")),
                      secondaryButton: .default(Text("Show Log")) { NSWorkspace.shared.activateFileViewerSelecting([log]) })
            } else {
                Alert(title: Text(f.title), message: Text(f.message))
            }
        }
    }
}

/// A brick wall at night with the name sprayed on it. Drawn here: nothing of the game's art is in the app.
struct Banner: View {
    var body: some View {
        ZStack {
            Canvas { g, size in
                var random = SystemRandomNumberGeneratorSeeded(7)
                let h: CGFloat = 20, w: CGFloat = 58
                for row in 0...Int(size.height / h) {
                    for col in -1...Int(size.width / w) {
                        let x = CGFloat(col) * w + (row % 2 == 0 ? 0 : w / 2)
                        let r = CGRect(x: x + 1, y: CGFloat(row) * h + 1, width: w - 2, height: h - 2)
                        let v = Double(random.next() % 100) / 100
                        g.fill(Path(roundedRect: r, cornerRadius: 1.5), with: .color(Color(red: 0.24 + 0.08 * v, green: 0.13 + 0.05 * v, blue: 0.12 + 0.04 * v)))
                    }
                }
            }
            RadialGradient(colors: [.spray.opacity(0.55), .clear], center: .init(x: 0.3, y: 0.45), startRadius: 0, endRadius: 330)
            LinearGradient(colors: [.clear, .wall], startPoint: .init(x: 0.5, y: 0.55), endPoint: .bottom)
            VStack(alignment: .leading, spacing: -6) {
                Text("GETTING UP")
                    .font(.system(size: 68, weight: .black, design: .rounded).italic())
                    .foregroundStyle(LinearGradient(colors: [.white, Color(red: 1, green: 0.85, blue: 0.4)], startPoint: .top, endPoint: .bottom))
                    .shadow(color: .black.opacity(0.9), radius: 0, x: 4, y: 4)
                    .shadow(color: .spray, radius: 18)
                Text("Contents Under Pressure, native on Apple silicon")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(.top, 8)
            }
            .rotationEffect(.degrees(-2))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 36)
        }
        .frame(height: 190)
        .clipped()
        .accessibilityElement(children: .combine)
    }
}

/// The same wall every time.
struct SystemRandomNumberGeneratorSeeded: RandomNumberGenerator {
    private var s: UInt64
    init(_ seed: UInt64) { s = seed }
    mutating func next() -> UInt64 {
        s = s &* 6364136223846793005 &+ 1442695040888963407
        return s >> 33
    }
}

struct Welcome: View {
    @ObservedObject var model: LauncherModel
    let isTarget: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Bring your own copy of the game. This app turns it into a Mac game, here on your Mac. It takes several minutes, once.")
                .fixedSize(horizontal: false, vertical: true)
            if !model.hasCompiler {
                HStack {
                    Label("Apple's command line tools are needed to compile the game (about 2 GB, free).", systemImage: "wrench.and.screwdriver")
                    Spacer()
                    Button("Install...") { CompilerTools.startInstall() }
                }
                .padding(12)
                .background(.yellow.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
            }
            Button(action: model.chooseSource) {
                VStack(spacing: 8) {
                    Image(systemName: "opticaldisc").font(.system(size: 34))
                    Text("Drop your disc image here, or click to choose it").font(.headline)
                    Text("The PC DVD as an .iso file, the disc itself, or a folder with the installed game (also from Steam)")
                        .font(.callout).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 26)
                .contentShape(Rectangle())
                .background(isTarget ? Color.spray.opacity(0.18) : .white.opacity(0.04), in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(isTarget ? Color.spray : .white.opacity(0.25), style: .init(lineWidth: 1.5, dash: [7, 5])))
            }
            .buttonStyle(.plain)
            .disabled(!model.hasCompiler)
            Text("Needs about 8 GB of free space while it works; the game takes 3 GB. Your copy is only read.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}

struct SetupProgress: View {
    let progress: SetupStatus
    let stop: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Step.allCases, id: \.self) { step in
                HStack(spacing: 12) {
                    Group {
                        if step.rawValue < progress.step.rawValue { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                        else if step == progress.step { ProgressView().controlSize(.small) }
                        else { Image(systemName: "circle").foregroundStyle(.tertiary) }
                    }
                    .frame(width: 20)
                    Text(step.title).foregroundStyle(step.rawValue > progress.step.rawValue ? .secondary : .primary)
                    Spacer()
                    if step == progress.step, let f = progress.fraction {
                        ProgressView(value: f).frame(width: 220)
                        Text("\(Int(f * 100))%").monospacedDigit().frame(width: 42, alignment: .trailing).foregroundStyle(.secondary)
                    }
                }
                .frame(height: 22)
            }
            HStack {
                Text("You can use your Mac meanwhile.").font(.footnote).foregroundStyle(.secondary)
                Spacer()
                Button("Stop", action: stop)
            }
            .padding(.top, 6)
        }
    }
}

struct Rebuild: View {
    @ObservedObject var model: LauncherModel
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("The game has to be translated for this version of the app. Your game files are already here, and your saves stay.")
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Choose Another Copy...", action: model.chooseSource)
                Spacer()
                Button("Continue", action: model.rebuild).keyboardShortcut(.defaultAction).controlSize(.large).disabled(!model.hasCompiler)
            }
        }
    }
}

struct Ready: View {
    @ObservedObject var model: LauncherModel

    static let sizes: [GameSettings.Size] = [.init(1280, 720), .init(1600, 900), .init(1920, 1080), .init(2560, 1440), .init(3840, 2160), .init(2560, 1080), .init(3440, 1440), .init(1280, 960), .init(1600, 1200)]

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 28) {
                VStack(alignment: .leading, spacing: 12) {
                    Heading("Picture")
                    Picker("Show in", selection: $model.settings.fullscreen) {
                        Text("Full screen").tag(true)
                        Text("Window").tag(false)
                    }
                    Picker("Resolution", selection: $model.settings.size) {
                        Text(model.settings.fullscreen ? "Same as the display" : "1600 x 900").tag(GameSettings.Size?.none)
                        Divider()
                        ForEach(Self.sizes.filter { model.settings.fullscreen || $0 != .init(1600, 900) }, id: \.self) { s in
                            Text(verbatim: "\(s.width) x \(s.height)").tag(Optional(s))
                        }
                    }
                    Toggle("Smooth edges (anti-aliasing)", isOn: $model.settings.antialiasing)
                    Toggle("Frame rate display", isOn: $model.settings.showFrameRate)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .leading, spacing: 12) {
                    Heading("Game")
                    Picker("Button prompts", selection: $model.settings.prompts) {
                        Text("Match my controller").tag(GameSettings.Prompts.automatic)
                        Text("PlayStation").tag(GameSettings.Prompts.playStation)
                        Text("Xbox").tag(GameSettings.Prompts.xbox)
                        Text("Keyboard").tag(GameSettings.Prompts.keyboard)
                    }
                    Toggle("Subtitles", isOn: $model.settings.subtitles)
                    Toggle("Black bars in cutscenes", isOn: $model.settings.cutsceneBars)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Textures(model: model)
            HStack {
                Menu("More") {
                    Button("Show Game Files") { NSWorkspace.shared.activateFileViewerSelecting([model.places.game]) }
                    Button("Show Game Log") { NSWorkspace.shared.activateFileViewerSelecting([model.places.gameLog]) }
                    Divider()
                    Button("Set Up from Another Copy...", action: model.chooseSource).disabled(model.isBusy)
                }
                .fixedSize()
                Spacer()
                Button(action: model.play) {
                    Text(model.isPlaying ? "Playing" : "Play").font(.title3.bold()).frame(width: 150).padding(.vertical, 5)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(model.isPlaying)
            }
        }
    }
}

struct Heading: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.headline).foregroundStyle(Color.spray) }
}

struct Textures: View {
    @ObservedObject var model: LauncherModel
    @State private var askRemove = false

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "wand.and.stars").font(.title2).foregroundStyle(Color.spray).frame(width: 28)
            if let t = model.textures {
                VStack(alignment: .leading, spacing: 5) {
                    Text(t.total > 0 ? "Upscaling textures: \(t.done) of \(t.total)" : "Preparing the textures")
                    ProgressView(value: t.total > 0 ? Double(t.done) / Double(t.total) : nil)
                    Text("You can stop and go on later.").font(.footnote).foregroundStyle(.secondary)
                }
                Button("Stop", action: model.stopTextures)
            } else if model.hasTextures {
                VStack(alignment: .leading, spacing: 2) {
                    Toggle("Upscaled textures", isOn: $model.settings.upscaledTextures)
                    Text("Four times as sharp, made from your copy's own textures.").font(.footnote).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Delete...") { askRemove = true }
                    .confirmationDialog("Delete the upscaled textures?", isPresented: $askRemove) {
                        Button("Delete", role: .destructive, action: model.removeTextures)
                    } message: { Text("The game goes back to its original ones. You can make them again.") }
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Upscaled textures")
                    Text("AI on this Mac redraws the game's textures four times as sharp. Takes half an hour or more and about 5 GB; nothing is sent anywhere.")
                        .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button(model.hasPartTextures ? "Continue" : "Make Them", action: model.upscale)
            }
        }
        .padding(14)
        .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
    }
}
