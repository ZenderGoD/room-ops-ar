import SwiftUI

struct LobbyView: View {
    @ObservedObject var store: GameStore

    var body: some View {
        GeometryReader { geo in
            let isLandscape = geo.size.width > geo.size.height

            ZStack {
                LinearGradient(
                    colors: [
                        Color(red: 0.04, green: 0.06, blue: 0.12),
                        Color(red: 0.07, green: 0.10, blue: 0.18),
                        Color(red: 0.03, green: 0.04, blue: 0.08)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .ignoresSafeArea()

                ScrollView(showsIndicators: false) {
                    VStack(spacing: isLandscape ? 14 : 18) {
                        // Header
                        HStack(alignment: .center) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("ROOM OPS AR")
                                    .font(.system(size: isLandscape ? 26 : 28, weight: .black, design: .monospaced))
                                    .foregroundStyle(.white)
                                Text("Real-world AR FPS · 2–8P Local Area (Wi-Fi + Apple P2P)")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(.cyan.opacity(0.9))
                            }
                            Spacer()
                            Label(store.area.discoveredRooms.isEmpty ? "AREA RADAR" : "\(store.area.discoveredRooms.count) LIVE", systemImage: "antenna.radiowaves.left.and.right")
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundStyle(store.area.discoveredRooms.isEmpty ? .white.opacity(0.8) : .green)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(.white.opacity(0.1), in: Capsule())
                        }

                        // Responsive Mode Cards
                        if isLandscape {
                            HStack(spacing: 12) {
                                ForEach(GameMode.allCases) { m in
                                    modeCard(m, compact: false)
                                }
                            }
                        } else {
                            VStack(spacing: 10) {
                                ForEach(GameMode.allCases) { m in
                                    modeCard(m, compact: true)
                                }
                            }
                        }

                        // ALO-Style Local Area 2–8 Player Room Browser / Host Lobby
                        if store.mode == .areaOps {
                            areaLobbyCard
                        }

                        // Loadout + Deploy
                        if isLandscape {
                            HStack(spacing: 14) {
                                weaponPicker
                                Spacer()
                                deployButton(fullWidth: false)
                            }
                        } else {
                            VStack(spacing: 14) {
                                weaponPicker
                                deployButton(fullWidth: true)
                            }
                        }
                    }
                    .padding(.horizontal, isLandscape ? 24 : 18)
                    .padding(.vertical, isLandscape ? 16 : 24)
                }
            }
        }
    }

    private var areaLobbyCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("LOCAL AREA LOBBY (2–8 PLAYERS)")
                    .font(.system(size: 12, weight: .black, design: .monospaced))
                    .foregroundStyle(.cyan)
                Spacer()
                Text(store.area.statusText)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.75))
            }

            if store.area.role == .idle {
                HStack(spacing: 10) {
                    TextField("Callsign", text: $store.callsign)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))

                    Button {
                        store.preferTeams.toggle()
                    } label: {
                        Text(store.preferTeams ? "SQUADS" : "FFA")
                            .font(.system(size: 11, weight: .black, design: .monospaced))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(store.preferTeams ? Color.orange : Color.cyan, in: RoundedRectangle(cornerRadius: 10))
                    }

                    Button {
                        store.hostAreaRoom()
                    } label: {
                        Text("HOST ROOM")
                            .font(.system(size: 12, weight: .black, design: .monospaced))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(Color.green, in: RoundedRectangle(cornerRadius: 10))
                    }
                }

                // Nearby discovered rooms in the area
                if !store.area.discoveredRooms.isEmpty {
                    VStack(spacing: 8) {
                        ForEach(store.area.discoveredRooms) { room in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(room.name)
                                        .font(.system(size: 13, weight: .bold))
                                        .foregroundStyle(.white)
                                    Text("\(room.modeText) · \(room.playerCountText) players")
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(.cyan.opacity(0.85))
                                }
                                Spacer()
                                Button("JOIN") {
                                    store.joinAreaRoom(room)
                                }
                                .font(.system(size: 12, weight: .black, design: .monospaced))
                                .foregroundStyle(.black)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 7)
                                .background(Color.cyan, in: Capsule())
                            }
                            .padding(10)
                            .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
                        }
                    }
                }
            } else {
                // Active Room Roster (2–8 players)
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(store.area.players) { p in
                        HStack {
                            Circle().fill(.green).frame(width: 7, height: 7)
                            Text(p.name)
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(p.id == store.area.localPlayerId ? .cyan : .white)
                            if p.isHost {
                                Text("HOST")
                                    .font(.system(size: 9, weight: .black, design: .monospaced))
                                    .foregroundStyle(.yellow)
                            }
                            Spacer()
                            Text(p.team.rawValue)
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.7))
                        }
                    }
                }
                HStack {
                    if let ms = store.area.rttMs {
                        Text("PING \(ms) ms")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundStyle(.green)
                    }
                    Spacer()
                    Button("LEAVE ROOM") {
                        store.area.leaveRoom()
                    }
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundStyle(.red)
                }
            }
        }
        .padding(14)
        .background(.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(.cyan.opacity(0.3), lineWidth: 1))
    }

    private func modeCard(_ m: GameMode, compact: Bool) -> some View {
        Button {
            store.mode = m
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: m.icon)
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(store.mode == m ? .cyan : .white.opacity(0.7))
                    Text(m.rawValue.uppercased())
                        .font(.system(size: 14, weight: .black, design: .monospaced))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Spacer()
                    Text(m == .areaOps ? "2–8P" : "\(m.targetKills) KILLS")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.65))
                        .fixedSize()
                }
                Text(m.subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.75))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(13)
            .frame(maxWidth: .infinity, minHeight: compact ? 74 : 100, alignment: .topLeading)
            .background(
                store.mode == m ? Color.cyan.opacity(0.18) : Color.white.opacity(0.06),
                in: RoundedRectangle(cornerRadius: 16)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16)
                    .stroke(store.mode == m ? Color.cyan : Color.white.opacity(0.14), lineWidth: store.mode == m ? 2 : 1)
            )
        }
        .buttonStyle(.plain)
    }

    private var weaponPicker: some View {
        HStack(spacing: 8) {
            ForEach(WeaponType.allCases) { w in
                Button {
                    store.selectWeapon(w)
                } label: {
                    VStack(spacing: 3) {
                        Text(w.rawValue)
                            .font(.system(size: 12, weight: .black, design: .monospaced))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        Text("\(w.label) · \(w.magazineSize)")
                            .font(.system(size: 10, weight: .medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .opacity(0.85)
                    }
                    .foregroundStyle(store.weapon == w ? .black : .white)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 10)
                    .background(store.weapon == w ? w.accentColor : .white.opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
                }
            }
        }
    }

    private func deployButton(fullWidth: Bool) -> some View {
        let waitingForHost = store.mode == .areaOps && store.area.role == .client
        let label = waitingForHost ? "WAITING FOR HOST…" : (store.mode == .areaOps ? "START MATCH" : "DEPLOY")
        return Button {
            store.startMatch()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: waitingForHost ? "clock.fill" : "play.fill")
                Text(label)
                    .font(.system(size: 15, weight: .black, design: .monospaced))
            }
            .foregroundStyle(.black)
            .frame(maxWidth: fullWidth ? .infinity : nil)
            .padding(.horizontal, 28)
            .padding(.vertical, 15)
            .background(
                LinearGradient(
                    colors: waitingForHost ? [.gray, .gray.opacity(0.8)] : [.cyan, Color(red: 0.35, green: 0.72, blue: 1.0)],
                    startPoint: .leading,
                    endPoint: .trailing
                ),
                in: Capsule()
            )
            .shadow(color: waitingForHost ? .clear : .cyan.opacity(0.45), radius: 14)
        }
        .disabled(waitingForHost)
        .accessibilityLabel("Deploy into AR match")
    }
}

/// Post-match VICTORY / DEFEAT card with full 2–8 player rankings when in Area Ops.
struct MatchResultView: View {
    @ObservedObject var store: GameStore

    var body: some View {
        let won = store.phase == .victory
        ZStack {
            Color(red: 0.04, green: 0.07, blue: 0.16).opacity(0.92).ignoresSafeArea()

            ScrollView(showsIndicators: false) {
                VStack(spacing: 16) {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(won ? "VICTORY" : "MATCH OVER")
                                .font(.system(size: 34, weight: .black, design: .monospaced))
                                .foregroundStyle(won ? Color.cyan : Color.red)
                            Text("\(store.mode.rawValue.uppercased()) · \(store.weapon.rawValue)")
                                .font(.system(size: 13, weight: .bold, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.72))
                        }
                        Spacer()
                        Text("+\(store.xpEarned) XP")
                            .font(.system(size: 18, weight: .black, design: .monospaced))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(Color.green, in: Capsule())
                    }

                    HStack(spacing: 10) {
                        StatTile(title: "KILLS", value: "\(store.kills)", accent: .cyan)
                        StatTile(title: "HEADS", value: "\(store.headshots)", accent: .yellow)
                        StatTile(title: "ACC", value: "\(store.accuracyPercent)%", accent: .green)
                        StatTile(title: "SCORE", value: "\(store.score)", accent: .purple)
                    }

                    if store.mode == .areaOps && !store.rankedPlayers.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("FINAL RANKINGS")
                                .font(.system(size: 11, weight: .black, design: .monospaced))
                                .foregroundStyle(.cyan)
                            ForEach(Array(store.rankedPlayers.enumerated()), id: \.element.id) { idx, p in
                                HStack {
                                    Text("#\(idx + 1)")
                                        .font(.system(size: 12, weight: .black, design: .monospaced))
                                        .foregroundStyle(idx == 0 ? .yellow : .white.opacity(0.65))
                                        .frame(width: 26, alignment: .leading)
                                    Text(p.name)
                                        .font(.system(size: 13, weight: .bold))
                                        .foregroundStyle(p.id == store.area.localPlayerId ? .cyan : .white)
                                    Spacer()
                                    Text("\(p.kills)K · \(p.deaths)D · \(p.score) PTS")
                                        .font(.system(size: 12, weight: .bold, design: .monospaced))
                                        .foregroundStyle(.white.opacity(0.85))
                                }
                                .padding(.vertical, 3)
                            }
                        }
                        .padding(14)
                        .background(.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 14))
                    }

                    HStack(spacing: 12) {
                        Button {
                            store.startMatch()
                        } label: {
                            Text("PLAY AGAIN")
                                .font(.system(size: 15, weight: .black, design: .monospaced))
                                .foregroundStyle(.black)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 14)
                                .background(Color.cyan, in: RoundedRectangle(cornerRadius: 14))
                        }

                        Button {
                            store.returnToMenu()
                        } label: {
                            Text("CHANGE MODE")
                                .font(.system(size: 15, weight: .bold, design: .monospaced))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 14)
                                .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
                        }
                    }
                }
                .padding(22)
                .frame(maxWidth: 680)
                .background(Color(red: 0.08, green: 0.12, blue: 0.24), in: RoundedRectangle(cornerRadius: 24))
                .overlay(RoundedRectangle(cornerRadius: 24).stroke(Color.cyan.opacity(0.35), lineWidth: 1.5))
                .padding(18)
            }
        }
    }
}

private struct StatTile: View {
    let title: String
    let value: String
    let accent: Color

    var body: some View {
        VStack(spacing: 4) {
            Text(value)
                .font(.system(size: 22, weight: .black, design: .monospaced))
                .foregroundStyle(accent)
            Text(title)
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundStyle(.white.opacity(0.68))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .background(.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 14))
    }
}
