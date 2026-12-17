import SwiftUI

/// Shared top bar: logo, tabs and the player's name and settings.
struct TopBar: View {
    @EnvironmentObject var app: AppModel
    @Binding var showSettings: Bool
    var body: some View {
        HStack(spacing: 0) {
            PrismMark(size: 30)
            Text("PRISM RIFT").font(Theme.label(13, .black)).foregroundStyle(.white).padding(.leading, 8)
            Spacer(minLength: 12)
            HStack(spacing: 26) {
                tab("HOME", .home)
                tab("ARMORY", .armory)
                tab("HOW TO PLAY", .howTo)
            }
            Spacer(minLength: 12)
            Button { showSettings = true; app.sfx.play("ui") } label: {
                HStack(spacing: 8) {
                    Image(systemName: "person.fill").font(.system(size: 13, weight: .bold))
                    Text(app.name.isEmpty ? "SET NAME" : app.name.uppercased()).font(Theme.label(13, .heavy)).lineLimit(1)
                }
                .foregroundStyle(app.name.isEmpty ? Theme.gold : .white)
                .padding(.horizontal, 14).frame(height: 34)
                .background(Capsule().fill(Color.black.opacity(0.35)))
                .overlay(Capsule().stroke(app.name.isEmpty ? Theme.gold : Color.white.opacity(0.25), lineWidth: 1))
            }
            .accessibilityLabel("Player name and settings")
            Button { showSettings = true; app.sfx.play("ui") } label: {
                Image(systemName: "gearshape.fill").font(.system(size: 17, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Settings")
        }
        .frame(height: 48)
    }

    private func tab(_ title: String, _ s: Screen) -> some View {
        let on = app.screen == s
        return Button {
            guard !on else { return }
            if app.screen != .home { app.pop() }
            if s != .home { app.push(s) }
        } label: {
            VStack(spacing: 5) {
                Text(title).font(Theme.label(14, .black)).foregroundStyle(on ? .white : Theme.text2)
                Rectangle().fill(on ? Theme.accent : .clear).frame(height: 3)
            }
            .fixedSize()
            .frame(minHeight: 44)
        }
    }
}

struct HomeView: View {
    @EnvironmentObject var app: AppModel
    @State private var code = ""
    @State private var showSettings = false
    @State private var choosingRoom = false
    @FocusState private var codeFocused: Bool

    var body: some View {
        ZStack {
            GameBackground()
            GunShowcase(model: app.weapon.model)
                .padding(.horizontal, 160)
                .padding(.vertical, 50)
                .ignoresSafeArea()
            VStack(spacing: 0) {
                TopBar(showSettings: $showSettings)
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(app.weapon.name).font(Theme.display(34)).foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.4), radius: 6, y: 3).lineLimit(1).minimumScaleFactor(0.6)
                        Text(app.weapon.type.uppercased()).font(Theme.label(12, .heavy)).foregroundStyle(Theme.gold)
                        Button { app.push(.armory) } label: {
                            Label("CHANGE GUN", systemImage: "arrow.triangle.2.circlepath").font(Theme.label(11, .heavy))
                                .foregroundStyle(.white).padding(.horizontal, 12).frame(height: 30)
                                .background(Capsule().fill(Color.white.opacity(0.12)))
                        }
                        .padding(.top, 8)
                    }
                    Spacer()
                    ModeCard()
                        .frame(width: 230)
                }
                .padding(.top, 6)
                Spacer()
                HStack(alignment: .bottom, spacing: 16) {
                    joinBox
                    Spacer()
                    SlantButton(title: app.selectedMode == .solo ? "PLAY" : "CREATE ROOM",
                                height: 64, font: Theme.display(app.selectedMode == .solo ? 30 : 24)) {
                        if app.selectedMode == .solo { app.play() } else { app.sfx.play("ui"); choosingRoom = true }
                    }
                        .frame(width: 300)
                        .accessibilityHint(app.selectedMode == .solo ? "Starts a solo drone hunt" : "Opens a room on this network")
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
            if showSettings { SettingsPanel(show: $showSettings) }
            if choosingRoom { RoomKindPicker(show: $choosingRoom) }
        }
    }

    private var joinBox: some View {
        HStack(spacing: 10) {
            TextField("", text: $code, prompt: Text("ROOM CODE").foregroundColor(.white.opacity(0.45)))
                .font(Theme.label(18, .black))
                .foregroundStyle(.white)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .focused($codeFocused)
                .submitLabel(.join)
                .onSubmit { app.joinRoom(code: code) }
                .padding(.horizontal, 16)
                .frame(width: 190, height: 48)
                .background(Slant(skew: 10).fill(Color.black.opacity(0.4)))
                .overlay(Slant(skew: 10).stroke(Color.white.opacity(0.3), lineWidth: 1))
            GhostButton(title: "JOIN ROOM", height: 48) { codeFocused = false; app.joinRoom(code: code) }
        }
    }
}

/// Mode picker card: the gradient, title and rules of the selected mode, with arrows to change it.
struct ModeCard: View {
    @EnvironmentObject var app: AppModel
    var body: some View {
        let m = app.selectedMode
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("MODE").font(Theme.label(11, .heavy)).foregroundStyle(.white.opacity(0.8))
                Spacer()
                arrow("chevron.left", -1)
                arrow("chevron.right", 1)
            }
            Text(m.title).font(Theme.display(22)).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.6)
            Text(m.blurb).font(Theme.body(12)).foregroundStyle(.white.opacity(0.9)).fixedSize(horizontal: false, vertical: true)
            if m == .solo {
                Text("BEST WAVE \(app.bestWave)").font(Theme.label(11, .black)).foregroundStyle(Theme.gold).padding(.top, 2)
            } else {
                Text("UP TO 8 PHONES · SAME WI-FI").font(Theme.label(10, .black)).foregroundStyle(.white.opacity(0.85)).padding(.top, 2)
            }
            HStack(spacing: 6) {
                ForEach(GameMode.allCases, id: \.self) { g in
                    Capsule().fill(g == m ? Color.white : Color.white.opacity(0.3)).frame(width: g == m ? 18 : 6, height: 6)
                }
            }
            .padding(.top, 2)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 16).fill(LinearGradient(colors: m.colors, startPoint: .topLeading, endPoint: .bottomTrailing)))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(0.35), lineWidth: 1))
        .shadow(color: m.colors[0].opacity(0.5), radius: 18, y: 6)
        .animation(.spring(response: 0.3, dampingFraction: 0.75), value: m)
    }

    private func arrow(_ icon: String, _ d: Int) -> some View {
        Button {
            let all = GameMode.allCases
            let i = all.firstIndex(of: app.selectedMode) ?? 0
            app.selectedMode = all[(i + d + all.count) % all.count]
            app.sfx.play("switch"); app.feel.uiTick()
        } label: {
            Image(systemName: icon).font(.system(size: 14, weight: .black)).foregroundStyle(.white)
                .frame(width: 36, height: 36).background(Circle().fill(Color.black.opacity(0.25)))
        }
        .accessibilityLabel(d < 0 ? "Previous mode" : "Next mode")
    }
}

/// Name and game-feel settings, as a modal panel over the current screen.
struct SettingsPanel: View {
    @EnvironmentObject var app: AppModel
    @Binding var show: Bool
    @FocusState private var nameFocused: Bool
    var body: some View {
        ZStack {
            Color.black.opacity(0.6).ignoresSafeArea().onTapGesture { show = false }
            VStack(alignment: .leading, spacing: 10) {
                Text("SETTINGS").font(Theme.display(22)).foregroundStyle(.white)
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("YOUR NAME").font(Theme.label(11, .heavy)).foregroundStyle(Theme.text2)
                        TextField("", text: $app.name, prompt: Text("Type your name").foregroundColor(.white.opacity(0.4)))
                            .font(Theme.label(16, .heavy)).foregroundStyle(.white)
                            .focused($nameFocused)
                            .submitLabel(.done)
                            .padding(.horizontal, 12).frame(height: 44)
                            .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.1)))
                            .onChange(of: app.name) { _, v in if v.count > 16 { app.name = String(v.prefix(16)) } }
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("ONLINE SERVER").font(Theme.label(11, .heavy)).foregroundStyle(Theme.text2)
                        TextField("", text: $app.onlineServer, prompt: Text("wss://… or host:port").foregroundColor(.white.opacity(0.4)))
                            .font(Theme.label(14, .heavy)).foregroundStyle(.white)
                            .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                            .submitLabel(.done)
                            .padding(.horizontal, 12).frame(height: 44)
                            .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.1)))
                            .accessibilityHint("Address of the server used for large area rooms")
                    }
                }
                Text("GAME FEEL").font(Theme.label(11, .heavy)).foregroundStyle(Theme.text2)
                HStack(spacing: 8) {
                    ForEach(0..<3) { i in
                        Button { app.feelPreset = i; app.feel.uiTick() } label: {
                            Text(Feel.presetNames[i]).font(Theme.label(10, .heavy)).multilineTextAlignment(.center)
                                .foregroundStyle(app.feelPreset == i ? .black : .white)
                                .padding(8).frame(maxWidth: .infinity, minHeight: 52)
                                .background(RoundedRectangle(cornerRadius: 10).fill(app.feelPreset == i ? Theme.accent : Color.white.opacity(0.1)))
                        }
                    }
                }
                SlantButton(title: "DONE", height: 46, font: Theme.display(18)) { show = false }
            }
            .padding(22)
            .frame(width: 520)
            .background(RoundedRectangle(cornerRadius: 20).fill(Theme.navy).shadow(radius: 30))
            .overlay(RoundedRectangle(cornerRadius: 20).stroke(Color.white.opacity(0.2), lineWidth: 1))
        }
        .onAppear { if app.name.isEmpty { nameFocused = true } }
    }
}


/// Asked when creating a room: play on one Wi-Fi (fast, no internet) or online over mobile data (any distance).
struct RoomKindPicker: View {
    @EnvironmentObject var app: AppModel
    @Binding var show: Bool
    var body: some View {
        ZStack {
            Color.black.opacity(0.65).ignoresSafeArea().onTapGesture { show = false }
            VStack(alignment: .leading, spacing: 14) {
                Text("CREATE ROOM").font(Theme.display(24)).foregroundStyle(.white)
                HStack(spacing: 14) {
                    option(icon: "wifi", title: "LOCAL", tag: "RECOMMENDED INDOORS",
                           text: "Everyone on the same Wi-Fi or one phone's hotspot. Fastest, no internet needed.",
                           colors: [Theme.play, Theme.play2]) { show = false; app.createRoom(app.selectedMode.rawValue, online: false) }
                    option(icon: "antenna.radiowaves.left.and.right", title: "LARGE AREA", tag: "MOBILE DATA · ONLINE",
                           text: "Play outdoors over a big area. Each phone uses its own mobile data or any internet.",
                           colors: [Color(hex: 0x2E9BFF), Color(hex: 0x1C63C9)]) { show = false; app.createRoom(app.selectedMode.rawValue, online: true) }
                }
                GhostButton(title: "CANCEL", height: 40) { show = false }
            }
            .padding(22)
            .frame(maxWidth: 620)
            .background(RoundedRectangle(cornerRadius: 18).fill(Theme.navy))
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.white.opacity(0.18)))
        }
    }

    private func option(icon: String, title: String, tag: String, text: String, colors: [Color], action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: icon).font(.system(size: 26, weight: .bold)).foregroundStyle(.white)
                Text(title).font(Theme.display(22)).foregroundStyle(.white)
                Text(tag).font(Theme.label(10, .heavy)).foregroundStyle(Theme.gold)
                Text(text).font(Theme.body(12)).foregroundStyle(.white.opacity(0.85))
                    .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(16)
            .frame(maxWidth: .infinity, minHeight: 170, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 14).fill(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.white.opacity(0.3), lineWidth: 1))
        }
        .buttonStyle(PressScale())
        .accessibilityLabel("\(title), \(tag). \(text)")
    }
}
