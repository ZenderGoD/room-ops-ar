import SwiftUI

/// Tactical landscape/portrait FPS HUD (v2) with live IN COVER shield badge, 1-tap TAG CHAIR cover locker,
/// GRID cover scanner toggle, ADS scope vignette, 2–8P scoreboard, and pixel-accurate crosshair status.
struct GameHUDView: View {
    @ObservedObject var store: GameStore

    var body: some View {
        GeometryReader { geo in
            ZStack {
                // Live Vision Person & Headshot Lock Boxes (Live Tag & Area Ops 2-8P)
                if store.mode == .liveTag || store.mode == .areaOps {
                    ForEach(store.detectedPeople) { person in
                        let rect = CGRect(
                            x: person.boundingBox.minX * geo.size.width,
                            y: person.boundingBox.minY * geo.size.height,
                            width: person.boundingBox.width * geo.size.width,
                            height: person.boundingBox.height * geo.size.height
                        )
                        ZStack {
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(Color.red.opacity(0.85), lineWidth: 2)
                                .frame(width: rect.width, height: rect.height)
                                .position(x: rect.midX, y: rect.midY)

                            Circle()
                                .stroke(Color.yellow, lineWidth: 2)
                                .frame(width: 28, height: 28)
                                .position(
                                    x: person.headPoint.x * geo.size.width,
                                    y: person.headPoint.y * geo.size.height
                                )
                        }
                    }
                }

                // Subtle Tactical ADS Scope Vignette
                if store.isADS {
                    RadialGradient(
                        colors: [.clear, .clear, Color.black.opacity(0.55)],
                        center: .center,
                        startRadius: min(geo.size.width, geo.size.height) * 0.22,
                        endRadius: max(geo.size.width, geo.size.height) * 0.60
                    )
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                }

                // Red Damage Vignette Flash
                if store.damageFlashOpacity > 0.01 {
                    RadialGradient(
                        colors: [.clear, Color.red.opacity(0.75)],
                        center: .center,
                        startRadius: min(geo.size.width, geo.size.height) * 0.25,
                        endRadius: max(geo.size.width, geo.size.height) * 0.62
                    )
                    .opacity(store.damageFlashOpacity)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                }

                // Dynamic Center Crosshair + Hit-Marker
                if !store.isRespawning {
                    CrosshairOverlay(store: store)
                        .allowsHitTesting(false)
                }

                // Respawn Banner (3s auto-respawn in 2–8P Area Ops)
                if store.isRespawning {
                    VStack(spacing: 8) {
                        Text("TAGGED — RESPAWNING")
                            .font(.system(size: 20, weight: .black, design: .monospaced))
                            .foregroundStyle(.red)
                        Text("Back in action in 3s…")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.8))
                    }
                    .padding(.horizontal, 24)
                    .padding(.vertical, 16)
                    .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 16))
                    .overlay(RoundedRectangle(cornerRadius: 16).stroke(.red.opacity(0.6), lineWidth: 1.5))
                }

                // Live 2–8 Player Scoreboard Drawer
                if store.showScoreboard && store.mode == .areaOps {
                    ScoreboardOverlay(store: store)
                }

                // Top & Bottom Tactical Controls
                VStack(spacing: 6) {
                    topBar
                    if let latest = store.killFeed.first {
                        HStack {
                            Text(latest)
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.92))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(.black.opacity(0.52), in: Capsule())
                            Spacer()
                        }
                        .padding(.horizontal, 16)
                    }
                    if store.mode == .areaOps && store.rivalPlayers.count > 1 {
                        rivalTargetBar
                    }
                    Spacer()
                    bottomControls
                }
                .padding(.vertical, 12)
            }
        }
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            // Pause / Menu + Timer + HP Bar
            HStack(spacing: 8) {
                Button {
                    store.returnToMenu()
                } label: {
                    Image(systemName: "pause.fill")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 32, height: 32)
                        .background(.black.opacity(0.55), in: Circle())
                        .overlay(Circle().stroke(.white.opacity(0.22), lineWidth: 1))
                }
                .accessibilityLabel("Pause match")

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(String(format: "%02d:%02d", max(0, store.timeRemaining) / 60, max(0, store.timeRemaining) % 60))
                            .font(.system(size: 13, weight: .heavy, design: .monospaced))
                            .foregroundStyle(store.timeRemaining <= 10 ? .red : .white)
                        Text("HP \(store.hp)")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundStyle(store.hp > 35 ? .green : .red)
                    }
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.18)).frame(width: 104, height: 6)
                        Capsule()
                            .fill(store.hp > 35 ? Color.green : Color.red)
                            .frame(width: max(4, 104 * CGFloat(store.hp) / 100.0), height: 6)
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.ultraThinMaterial.opacity(0.75), in: Capsule())
            .overlay(Capsule().stroke(.white.opacity(0.18), lineWidth: 1))

            Spacer()

            // Center Status: Live IN COVER Shield / Area Ops Ping / Cover Count
            if store.mode == .areaOps {
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        store.showScoreboard.toggle()
                    }
                } label: {
                    HStack(spacing: 6) {
                        Circle().fill(.green).frame(width: 7, height: 7)
                        Text("\(max(1, store.area.players.count))/8")
                            .font(.system(size: 11, weight: .black, design: .monospaced))
                        if let ms = store.area.rttMs {
                            Text("\(ms)ms")
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundStyle(.cyan)
                        } else if store.area.role == .hosting {
                            Text("HOST")
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundStyle(.yellow)
                        }
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(.black.opacity(0.6), in: Capsule())
                    .overlay(Capsule().stroke(.cyan.opacity(0.45), lineWidth: 1))
                }
            } else if store.mode == .botBreach {
                if store.isInCover {
                    Label("IN COVER", systemImage: "shield.fill")
                        .font(.system(size: 11, weight: .black, design: .monospaced))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color.green, in: Capsule())
                        .shadow(color: .green.opacity(0.55), radius: 8)
                } else {
                    Label("COVER \(store.coverSurfaceCount)", systemImage: "shield")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(.cyan)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(.black.opacity(0.55), in: Capsule())
                        .overlay(Capsule().stroke(.cyan.opacity(0.35), lineWidth: 1))
                }
            } else if store.isSimulatorMode {
                Text("SIM ARENA")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(.cyan)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(.black.opacity(0.55), in: Capsule())
            }

            Spacer()

            // Kills + Compact Weapon Switcher
            HStack(spacing: 6) {
                HStack(spacing: 3) {
                    Image(systemName: "scope")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(store.weapon.accentColor)
                    Text("\(store.kills)")
                        .font(.system(size: 13, weight: .heavy, design: .monospaced))
                        .foregroundStyle(.white)
                }

                ForEach(WeaponType.allCases) { w in
                    Button {
                        store.selectWeapon(w)
                    } label: {
                        Text(String(w.label.prefix(3)).uppercased())
                            .font(.system(size: 10, weight: .heavy, design: .monospaced))
                            .foregroundStyle(store.weapon == w ? .black : .white.opacity(0.85))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 5)
                            .background(store.weapon == w ? w.accentColor : .white.opacity(0.12), in: Capsule())
                    }
                    .accessibilityLabel("Select \(w.label)")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.ultraThinMaterial.opacity(0.75), in: Capsule())
            .overlay(Capsule().stroke(.white.opacity(0.18), lineWidth: 1))
        }
        .padding(.horizontal, 14)
    }

    private var rivalTargetBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                Button {
                    store.selectedTargetId = nil
                } label: {
                    Text("AUTO LOCK")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(store.selectedTargetId == nil ? .black : .white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(store.selectedTargetId == nil ? .cyan : .black.opacity(0.55), in: Capsule())
                }
                ForEach(store.rivalPlayers) { p in
                    Button {
                        store.selectedTargetId = p.id
                    } label: {
                        Text("\(p.name) (\(p.hp))")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundStyle(store.selectedTargetId == p.id ? .black : .white)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(store.selectedTargetId == p.id ? .yellow : .black.opacity(0.55), in: Capsule())
                    }
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private var bottomControls: some View {
        VStack(spacing: 10) {
            // Quick Real-World Chair/Furniture Cover Tools (Bot Breach)
            if store.mode == .botBreach {
                HStack(spacing: 8) {
                    Button {
                        store.triggerTagCover()
                    } label: {
                        Label("TAG CHAIR COVER", systemImage: "shield.lefthalf.filled")
                            .font(.system(size: 10, weight: .black, design: .monospaced))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(Color.cyan, in: Capsule())
                    }

                    Button {
                        store.showCoverGrid.toggle()
                    } label: {
                        Label(store.showCoverGrid ? "GRID ON" : "GRID", systemImage: "square.grid.3x3")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundStyle(store.showCoverGrid ? .black : .white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(store.showCoverGrid ? Color.yellow : .black.opacity(0.55), in: Capsule())
                            .overlay(Capsule().stroke(.white.opacity(0.25), lineWidth: 1))
                    }
                    Spacer()
                }
                .padding(.horizontal, 20)
            }

            HStack(alignment: .bottom) {
                // Left thumb: ADS + Reload
                HStack(spacing: 12) {
                    Button {
                        withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
                            store.isADS.toggle()
                        }
                    } label: {
                        VStack(spacing: 2) {
                            Image(systemName: "viewfinder")
                                .font(.system(size: 19, weight: .bold))
                            Text("AIM")
                                .font(.system(size: 9, weight: .heavy, design: .monospaced))
                        }
                        .foregroundStyle(store.isADS ? .black : .white)
                        .frame(width: 58, height: 58)
                        .background(store.isADS ? store.weapon.accentColor : .black.opacity(0.55), in: Circle())
                        .overlay(Circle().stroke(.white.opacity(0.35), lineWidth: 1.5))
                    }
                    .accessibilityLabel("Toggle aim")

                    Button {
                        store.triggerReload()
                    } label: {
                        VStack(spacing: 2) {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 17, weight: .bold))
                            Text("RELOAD")
                                .font(.system(size: 8, weight: .heavy, design: .monospaced))
                        }
                        .foregroundStyle(.white)
                        .frame(width: 52, height: 52)
                        .background(.black.opacity(0.55), in: Circle())
                        .overlay(Circle().stroke(.white.opacity(0.3), lineWidth: 1.5))
                    }
                    .accessibilityLabel("Reload weapon")
                }

                Spacer()

                // Center-bottom Ammo Readout
                VStack(spacing: 4) {
                    if store.isReloading {
                        Text("RELOADING")
                            .font(.system(size: 11, weight: .heavy, design: .monospaced))
                            .foregroundStyle(.yellow)
                        ProgressView(value: store.reloadProgress)
                            .tint(.yellow)
                            .frame(width: 92)
                    } else {
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text("\(store.ammo)")
                                .font(.system(size: 26, weight: .black, design: .monospaced))
                                .foregroundStyle(store.ammo <= 5 ? .orange : .white)
                            Text("/ \(store.weapon.magazineSize)")
                                .font(.system(size: 13, weight: .bold, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.65))
                        }
                        Text(store.weapon.rawValue)
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundStyle(store.weapon.accentColor)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(.black.opacity(0.52), in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(.white.opacity(0.16), lineWidth: 1))

                Spacer()

                // Right thumb: Hold-to-Fire Trigger
                ZStack {
                    Circle()
                        .fill(store.isFiring ? Color.red.opacity(0.85) : store.weapon.accentColor.opacity(0.32))
                        .frame(width: 80, height: 80)
                        .overlay(Circle().stroke(store.isFiring ? Color.white : store.weapon.accentColor, lineWidth: 3))
                        .shadow(color: store.weapon.accentColor.opacity(0.5), radius: store.isFiring ? 16 : 6)

                    VStack(spacing: 2) {
                        Image(systemName: "flame.fill")
                            .font(.system(size: 21, weight: .black))
                        Text("FIRE")
                            .font(.system(size: 10, weight: .black, design: .monospaced))
                    }
                    .foregroundStyle(.white)
                }
                .contentShape(Circle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { _ in
                            if !store.isFiring { store.beginFiring() }
                        }
                        .onEnded { _ in
                            store.endFiring()
                        }
                )
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Fire weapon")
                .accessibilityAddTraits(.isButton)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 6)
        }
    }
}

private struct ScoreboardOverlay: View {
    @ObservedObject var store: GameStore

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Text("LIVE SCOREBOARD · \(store.area.roomName.uppercased())")
                    .font(.system(size: 13, weight: .black, design: .monospaced))
                    .foregroundStyle(.cyan)
                Spacer()
                Button("CLOSE") { store.showScoreboard = false }
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.75))
            }
            ForEach(Array(store.rankedPlayers.enumerated()), id: \.element.id) { idx, p in
                HStack(spacing: 10) {
                    Text("#\(idx + 1)")
                        .font(.system(size: 12, weight: .black, design: .monospaced))
                        .foregroundStyle(idx == 0 ? .yellow : .white.opacity(0.6))
                        .frame(width: 24, alignment: .leading)
                    Text(p.name)
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(p.id == store.area.localPlayerId ? .cyan : .white)
                    if store.area.isTeamMode {
                        Text(p.team.rawValue)
                            .font(.system(size: 9, weight: .black, design: .monospaced))
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(p.team == .alpha ? Color.blue.opacity(0.6) : Color.orange.opacity(0.6), in: Capsule())
                    }
                    Spacer()
                    Text("\(p.kills)K / \(p.deaths)D")
                        .font(.system(size: 12, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.85))
                    Text("\(p.score) PTS")
                        .font(.system(size: 12, weight: .black, design: .monospaced))
                        .foregroundStyle(.green)
                        .frame(width: 68, alignment: .trailing)
                }
                .padding(.vertical, 4)
            }
        }
        .padding(16)
        .frame(maxWidth: 460)
        .background(.black.opacity(0.86), in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(.cyan.opacity(0.45), lineWidth: 1.5))
    }
}

private struct CrosshairOverlay: View {
    @ObservedObject var store: GameStore

    var body: some View {
        let spread: CGFloat = store.isFiring ? 15 : (store.isADS ? 4 : 10)
        let color: Color = {
            if let fb = store.hitFeedback {
                if fb.isCoverBlock { return .cyan }
                return fb.isHeadshot ? .yellow : .red
            }
            if (store.mode == .liveTag || store.mode == .areaOps), store.centerPixelIsPerson == true {
                return .green
            }
            return .white.opacity(0.92)
        }()

        ZStack {
            Rectangle().fill(color).frame(width: 2, height: 10).offset(y: -spread - 5)
            Rectangle().fill(color).frame(width: 2, height: 10).offset(y: spread + 5)
            Rectangle().fill(color).frame(width: 10, height: 2).offset(x: -spread - 5)
            Rectangle().fill(color).frame(width: 10, height: 2).offset(x: spread + 5)
            Circle().fill(store.weapon.accentColor).frame(width: 4, height: 4)

            if let fb = store.hitFeedback {
                Image(systemName: fb.isCoverBlock ? "shield.fill" : "xmark")
                    .font(.system(size: fb.isHeadshot ? 26 : 20, weight: .black))
                    .foregroundStyle(fb.isCoverBlock ? .cyan : (fb.isHeadshot ? .yellow : .red))
                Text(fb.label)
                    .font(.system(size: 13, weight: .black, design: .monospaced))
                    .foregroundStyle(fb.isCoverBlock ? .cyan : (fb.isHeadshot ? .yellow : .white))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(.black.opacity(0.72), in: Capsule())
                    .offset(y: -44)
            }
        }
        .animation(.easeOut(duration: 0.08), value: spread)
    }
}
