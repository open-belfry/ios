import BelfryCore
import SwiftUI

@main
struct BelfryApp: App {
    @StateObject private var model = AppModel()
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @Environment(\.scenePhase) private var scenePhase

    init() {
        StartMarks.begin()
        #if targetEnvironment(simulator)
        PretendBelfry.begin() // UI tests: before the model reads the phone
        #endif
        // offline first: what was fetched once stays on the phone (images also in ImageCache)
        URLCache.shared = URLCache(memoryCapacity: 32 * 1024 * 1024, diskCapacity: 512 * 1024 * 1024)
    }

    var body: some Scene {
        WindowGroup {
            SwiftUI.Group {
                if let o = model.opening {
                    // a guest link: one loading screen until its channel can be drawn (SPEC 19.26)
                    OpeningScreen(opening: o)
                } else if model.phase == .signedOut, model.pendingCode == nil, let c = model.pendingCard {
                    // a printed card scanned signed out: start its group or topic, or a dead end
                    // (a claimed card became a guest link at once: the loading screen above)
                    CardScreen(card: c).id(c.key)
                } else if model.phase == .signedOut, let mi = model.memberInvite {
                    // a member link, not used yet: sign up or log in, no channel behind it (SPEC 19.43)
                    MemberInviteScreen(invite: mi)
                } else {
                    switch model.phase {
                    case .signedOut:
                        // a code is on its way: that screen first, a guest link waits behind it
                        if model.pendingCode == nil, !model.inviteSignInFirst, let invite = model.pendingInvite {
                            if let p = model.inviteProblem { InviteProblemScreen(problem: p) }
                            else { OpeningScreen(opening: Opening()).onAppear { model.openInvite(invite) } }
                        } else if let p = model.closedNow {
                            // signed out elsewhere: its messages wait here for the same account
                            if model.closedLogin || model.pendingCode != nil { SignInView(domainHint: p.entry.domain, onCancel: { model.cancelClosedLogin() }, community: p.entry.community) }
                            else { ClosedScreen(place: p).id(p.id) }
                        } else {
                            SignInView(domainHint: model.signInDomainHint ?? model.pendingInvite?.domain)
                        }
                    case .ready:
                        if model.guestReading, model.sessionMemberLink != nil { MemberInviteScreen() }
                        else if model.launch.screen == "eventlive" { EventLivePreview() }
                        else { RootView().id(model.activeSlot) }
                    }
                }
            }
            .overlay(alignment: .top) {
                if let t = model.toast {
                    Text(t).font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .background(.regularMaterial, in: Capsule())
                        .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
                        .padding(.top, 8)
                        .transition(.move(edge: .top).combined(with: .opacity))
                        .accessibilityIdentifier("toast")
                        // the burst test reads how the feed moved
                        .accessibilityHint(FeedPosition.trace.map { $0.joined(separator: " ") } ?? "")
                        .accessibilityValue(FeedPosition.trace.map { $0.joined(separator: " ") } ?? "")
                        .accessibilityAddTraits(.isStaticText)
                }
            }
            .animation(.snappy, value: model.toast)
            // over whatever comes after: the next account, the sign-in, a closed account
            .alert("This device was removed", isPresented: Binding(get: { model.removedNotice != nil }, set: { if !$0 { model.removedNotice = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(model.removedNotice ?? "") }
            .environmentObject(model)
            .tint(Theme.accent)
            .onOpenURL { model.handle(url: $0) }
            // signed in after a members-only event link: the event opens
            .onChange(of: model.phase) { _, p in if p == .ready { model.openRememberedEvent() } }
            .onAppear {
                AppDelegate.model = model
                StartMarks.follow(model)
                if let t = AppDelegate.pendingTap { AppDelegate.pendingTap = nil; model.openPush(t) }
            }
            .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { act in if let u = act.webpageURL { model.handle(url: u) } }
            .onChange(of: scenePhase) { _, phase in
                if phase == .background { model.flushHeldDecisions(); model.backgroundFlush() }
                if phase == .active {
                    StartMarks.reached(.front)
                    model.wake()
                    // belfry.json again (ETag; at most every 30 s): a moved relay is used without a restart (SRV-78)
                    if model.phase == .ready { Task { await model.checkPush(); await model.revalidateConfig() } }
                    // the Lock Screen cards of the events I'm going to (EventLive.swift)
                    model.syncEventLiveSoon()
                }
            }
            .onChange(of: model.version) { _, _ in if scenePhase == .active { model.syncEventLiveSoon() } }
        }
    }
}

