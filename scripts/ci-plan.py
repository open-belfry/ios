#!/usr/bin/env python3
"""What a CI run has to do (Xavier, 2026-11-18: "only test what could likely be impacted"; 2026-11-24:
"Stop this full screenshot on iOS and android. It takes too long. Remove that from the process.").

Reads the changed files (git diff BASE..HEAD) and prints GitHub outputs:
  core=true|false     run the core tests (BelfryCore, its tests, the vectors)
  app=true|false      app code changed: main uploads to TestFlight (after the core tests)
  parts=<JSON list>   simulator jobs: {name, shots, shard, uitests, uimodes}; [] = none
  why=<one line>

There is no full suite any more, for any trigger (no tag, version change or input asks for every
screen). The screens and UI tests mapped from the changed files
(MAP below: keep it current when a screen moves to another file), a small smoke set for shared code.
"""
import json, math, os, re, subprocess, sys

SMOKE = "home|feed|drawer|pulldown|event|charter|members|composer"
SMOKE_TESTS = "testKeyboardComposer testMessageMenu"
# file (regex on its path) → screens (regex on the screenshot script's screen names), UI tests
MAP = [
    (r"App/Sources/(ConvMenuUI|PullDown|MessagesView)", "conversation|details", "testConversationMenu testChannelMenuOrder testDmMenu"),
    (r"(App/Sources/AppModel\.swift|Sources/BelfryCore/Model/(SnapshotLine|Derive))", "", "testABurstInTheApp testABurstLeavesTheReaderAlone"),
    (r"App/Sources/Theme", "brand.*|feed|home", ""),
    (r"App/Sources/(InviteSheet|AgentUI)", "invite.*|membersinvite.*|addagent|myprofile", ""),
    (r"App/Sources/(AgentPromptUI|AppModel\+AgentPrompt)", "agentprompt.*|myagent|agentrename", ""),
    (r"App/Sources/(CharterUI|AppModel\+Charter)", "charter|whoagreed|agreement|welcomecharter|guest-apply|home|mytodos.*", "testMyTodosSwipe"),
    (r"App/Sources/WelcomeUI", "welcome.*", ""),
    (r"App/Sources/(Composer|MessageField)", "composer.*|feed|thread|mailreply", "testKeyboardComposer testAttachAndAdd testEventChatTyping"),
    (r"App/Sources/(ChannelView|MessageRow|MarkdownText|MessageButtons|RefBox)", "feed|reactors|thread|threadscreen|website|reqclose|reqcloseconfirm|composer|mailfeed|town|linkboxes|backdropchannel", "testMessageMenu testKeyboardComposer testReactorsLongPress testTownOpensAtEnd testRefInThread testMessageOpensOnTap testWaitingForADecision testComposerTallAndPublicLine testPublicLineInAThread"),
    (r"App/Sources/MessageActions", "menu|delete|edit|feed|thread|threadscreen|steward.*", "testMessageMenu"),
    (r"App/Sources/DmThreadUI", "dmthread|conversation", "testDmMenu"),
    (r"App/Sources/ThreadView", "thread|threadscreen|threadlong|mentions", "testThreadMention"),
    (r"App/Sources/(OneShapeUI|ChannelHeader|ActivityPreview|ActivityRunsUI)", "activityfolded|activityopen|feed|thread|threadscreen|pulldown|mailfeed|inbox.*|town|todos", ""),
    (r"App/Sources/(FilesScreen|Lightbox)", "files.*", "testPullDownStaysOpen"),
    (r"App/Sources/(ChannelDetails|MailForwardScreen)", "chsettings", "testGroupTags testReachableByEmail"),
    (r"App/Sources/ApplicationUI", "application", "testApplicationAnswers testApplicationRows testHostScreensOff"),
    (r"(App/Sources/EventsUI|Sources/BelfryCore/Model/EventChanges)", "", "testTellThePeopleGoing"),
    (r"App/Sources/(WalletUI|Tickets|SafariView)", "ticket", "testAddToWallet testATicketOfTheParentEvent"),
    (r"(Sources/BelfryCore/Model/AppGroups|App/Sources/AppModel\+AppGroups)", "", "testEveryKindOfConversationOpens testApplyButtonOpensTheWebPage"),
    (r"App/Sources/SafariView", "", "testApplyOpensTheWebPageInsideTheApp"),
    (r"App/Sources/MeetingUI", "meeting.*", "testMeetingLink"),
    (r"App/Sources/(PullDown|ChannelPlaces|ChannelDetails|NotifySheet)", "inbox.*|pull.*|member-pulldown|pinned|chsettings|chvisibility|chpublic|notify|members|membersinvitech|todos|files|log|closedrequests|steward.*", "testStewardOutside"),
    (r"App/Sources/(TodoScreen|TodoMoveUI|AppModel\+Due|AssignUI)", "todo.*|mytodos", "testTodoAssign testTodoEditByAnyone testTodoOneList testTodoAddFile testTodoMineButtons testTodoMove"),
    (r"App/Sources/ConvTodosUI", "todos|dmtodos.*|profiletodos.*", "testTodoAssign testTodoEverybodyAtOnce"),
    (r"App/Sources/PersonalTodosUI", "mytodos.*|e3notes", ""),
    (r"App/Sources/(PanesUI|TownUI|Tabs|HomeView)", "home|town|townall|calendar|groups|messagestab", "testNativeTabBar testAnOpenedPlaceStays testTabBarCounts testGuestTabBar testTownOpensAtEnd testEveryPlaceWithoutTheMenu testTownIsOneConversation testWaysInForGuestsAndNewcomers testOneBarForThePlaces testSearchComesWithAPull"),
    (r"App/Sources/(Nav2UI|AppModel\+Nav)", "bellsheet|addchannel.*|channelpreview|channelpin|member-channelpin|.*drawer|messagestab|feed", "testEveryPlaceWithoutTheMenu"),
    (r"App/Sources/(HomeView|AppModel\+Home)", "home|guest-home|guest-applied|mytodos", "testEveryPlaceWithoutTheMenu"),
    (r"App/Sources/TodayHeader", "home|today.*", "testTodayMenu testTodayMenu2"),
    (r"App/Sources/(TownUI|PlusSheet)", "", "testTownPlus testMeetingStaysInItsChannel testTownIsOneConversation testRoundPlus testRowOfDays"),
    (r"App/Sources/AllCommunities|Sources/BelfryCore/Model/KeptLists", "", "testAllCommunities"),
    (r"App/Sources/CalendarView|Sources/BelfryCore/Model/CalendarDays", "calendar.*|guest-calendar", "testRowOfDays"),
    (r"App/Sources/CohostInvitesUI", "cohost.*|calendar", ""),
    (r"App/Sources/(GroupsView|GroupPage|NewGroupUI|ArchiveUI|AppModel\+Archive)", "groups.*|group.*|pod|archivedlist", ""),
    (r"App/Sources/(EventScreen|EventInviteUI|EventsUI|Tickets|AppModel\+Events|AppModel\+Checkin|GroupRoles)", "event.*|events|ticket|checkin.*|calendar|cohost.*|codes|checkoutcode", "testEventPage testEventChatTyping testEventParts"),
    (r"Sources/BelfryCore/Model/EventShape", "event.*", ""),
    (r"App/(Sources/EventLive|Live/|LiveActivity/)", "eventlive|event", ""),
    (r"App/Sources/(CodesUI|AppModel\+Codes)|Sources/BelfryCore/Net/EventCodes", "codes.*|checkoutcode.*", ""),
    (r"App/Sources/(MeetingUI|AppModel\+Meetings)", "meeting.*", ""),
    (r"App/Sources/(GuestUI|JoinUI|AppModel\+Guest|AppModel\+MemberLink|AppModel\+Apply)", "guest-.*|join-member|card-TPCHAT", "testMemberLinkSignUp"),
    (r"App/Sources/(CardUI|AppModel\+Cards)", "card-.*|feed|chsettings", ""),
    (r"App/Sources/LinkPreviewUI", "og.*|feed|thread", "testKeyboardComposer"),
    (r"App/Sources/(SignInView|EventGateUI|AppModel\+SignIn|NoLinkUI|WayInUI|AppModel\+WayIn)", "signin.*", ""),
    (r"App/Sources/ConflictUI", "conflict.*", ""),
    (r"App/Sources/(PeopleUI|ProfileParts|MembersDirectory|RequestsView|AppModel\+People)", "profileqr|profileqremail|myagent|agentrename|agentprompt|agentpromptedit|profile|guestprofile|guestagentprofile|editprofile|me|meplace|enconlydevice|mycard|myprofile|members.*|directory|requests|requestlist|rolepicker|eventrole|profiletodos.*", "testProfileQR"),
    (r"App/Sources/(JoinRequests|JoinRequestsUI)", "requests|request.*|vouchwho|closedrequests|members", "testRequestSwipe"),
    (r"App/Sources/(BelfrySettings|RolesSettings|ChannelEnd)", "settings.*|channelend.*|channelarchive|rolepicker|backdroprow", "testDeleteEmptyChannel"),
    (r"App/Sources/(MailUI|AppModel\+MailReply)", "mail.*|fullmail", ""),
    (r"App/Sources/MailSwipe", "mailfeed", "testMailSwipe"),
    (r"App/Sources/UnverifiedMail", "inboxpull|unverified.*", "testUnverifiedSwipe"),
    (r"App/Sources/ProposalScreen", "proposal.*", ""),
    (r"App/Sources/PicturesUI", "mailpictures|feed|mailfeed|mailthread|thread|conversation|website|event", "testMessageMenu"),
    (r"App/Sources/(MessagesView|MentionsView)", "messages|newmessage|notesempty|notesunsealed|homemessages|conversation|dmthread|mentions|mail|mailpictures|enc.*|sendstill|sendnotyet|tickssheet|dmfiles|dmfilessending|dmtodos.*", "testPushedHasNoDrawer testDmMenu"),
    (r"App/Sources/(OutsideUI|AppModel\+Outside)", "outside.*|mail", ""),
    (r"App/Sources/(MailClientUI|AppModel\+MailClient)", "mailclient.*", ""),
    (r"App/Sources/(BackdropUI|BackdropView|AppModel\+Backdrop)", "backdrop.*", ""),
    (r"Sources/BelfryCore/Net/Backdrop", "backdrop.*", ""),
    (r"Sources/BelfryCore/Net/MailClient", "mailclient.*", ""),
    (r"App/Sources/LockPathUI", "outsidelock|e2elock|maillock|mailthreadlock|encthread|mailthread", ""),
    (r"App/Sources/(SendLine|SendMarks)", "sendstill|sendnotyet|sendwhy|tickssheet|conversation|diagnostics|feed|dmfilessending", ""),
    (r"App/Sources/AppModel\+Receipts", "receipts.*|tickssheet|feed", ""),
    (r"App/Sources/DmFilesUI", "dmfiles|dmfilessending|conversation|dmtodos.*", ""),
    (r"App/Sources/(ConvTodosUI|AppModel\+ConvTodos)", "dmtodos.*|profiletodos.*|profile", ""),
    (r"Sources/BelfryCore/Model/PersonActivity", "profile|profiletodos.*", ""),
    (r"App/Sources/TypingUI", "typing.*", ""),
    (r"App/Sources/(AccountsSheet|AppModel\+Accounts|AboutScreen)", "accounts|about|diagnostics|enclinked", ""),
    (r"App/Sources/(Sealed|EncryptionUI|Enc3UI|AppModel\+Enc|DeviceRows)", "enc.*|e3.*|messages|conversation", ""),
    (r"App/Sources/CreateMenu", "create|add", "testAddMenu"),
    (r"App/Sources/AppModel\+Push", "notifications", ""),
]
DOCS = re.compile(r"(\.md$|^LICENSE|^\.gitignore$|^tools/)")
# a change to the workflow itself runs the core tests and the app build (and TestFlight on main)
CORE = re.compile(r"^(Sources/|Tests/|vectors/|\.github/workflows/|Package\.(swift|resolved)$)")
APP = re.compile(r"^(App/Sources/|App/NotificationService/|App/Live/|App/LiveActivity/|Sources/|\.github/workflows/|project\.yml$|Package\.(swift|resolved)$)")
PER_JOB = 45  # app launches one simulator job takes in about ten minutes


def git(*a):
    return subprocess.run(["git", *a], capture_output=True, text=True).stdout.strip()


def screens():
    out = []
    for line in open("scripts/screenshots.sh", encoding="utf-8"):
        p = line.split()
        if len(p) >= 4 and p[0] == "shot" and p[2] not in out:
            out.append(p[2])
    return out


def plan(changed, shots="", uitests=""):
    code = [f for f in changed if not DOCS.search(f)]
    core = any(CORE.search(f) for f in code)
    app = any(APP.search(f) for f in code)
    # every screen at once is never taken (Xavier, 2026-11-24): "all" asks for nothing
    if shots.strip().lower() == "all":
        shots = ""
    want, tests, why = [], [], []
    if shots or uitests:
        want, tests, why = [shots] if shots else [], uitests.split(), ["asked for"]
    else:
        for f in code:
            hit = [m for m in MAP if re.match(m[0], f)]
            if hit:
                for _, s, t in hit:
                    want.append(s); tests += t.split()
                why.append(os.path.basename(f))
            elif f.startswith("App/UITests/"):
                tests = ["all"]; why.append("the UI tests")
            elif APP.search(f) or f.startswith(("scripts/", ".github/")):
                want.append(SMOKE); tests += SMOKE_TESTS.split(); why.append(os.path.basename(f) + " (shared: smoke)")
    rx = "|".join(dict.fromkeys(want))
    n = len([s for s in screens() if rx and re.fullmatch(rx, s)])
    ui = "all" if "all" in tests else " ".join(dict.fromkeys(tests)) or "none"
    if n == 0 and ui == "none":
        return core, app, [], "no screen touched" if code else "documentation only"
    jobs = min(3, max(1, math.ceil(n / PER_JOB)))
    parts = [{"name": f"selected-{i}" if jobs > 1 else "selected", "shots": rx or "none", "shard": f"{i}/{jobs}",
              "uitests": ui if i == 1 else "none", "uimodes": "light"} for i in range(1, jobs + 1)]
    return core, app, parts, f"{n} screens, UI tests: {ui} ({', '.join(dict.fromkeys(why))[:300]})"


def main():
    ref, event, before = os.environ.get("GITHUB_REF", ""), os.environ.get("GITHUB_EVENT_NAME", ""), os.environ.get("BEFORE", "")
    base = ""
    if event == "push" and re.fullmatch(r"[0-9a-f]{40}", before) and set(before) != {"0"} and git("cat-file", "-t", before) == "commit":
        base = before
    if not base:
        mb = git("merge-base", "origin/main", "HEAD")
        base = mb if mb and mb != git("rev-parse", "HEAD") else git("rev-parse", "HEAD~1")
    changed = [f for f in git("diff", "--name-only", base, "HEAD").splitlines() if f]
    core, app, parts, why = plan(changed, os.environ.get("INPUT_SHOTS", "").strip(), os.environ.get("INPUT_UITESTS", "").strip())
    if os.environ.get("INPUT_UPLOAD", "").strip().lower() == "yes":
        core, app = True, True  # the upload itself still asks for main and a green core (ci.yml)
    lines = [f"core={'true' if core else 'false'}", f"app={'true' if app else 'false'}", "parts=" + json.dumps(parts), f"why={why}"]
    print(f"base {base[:9]}: {len(changed)} files changed")
    print("\n".join(lines))
    if os.environ.get("GITHUB_OUTPUT"):
        open(os.environ["GITHUB_OUTPUT"], "a").write("\n".join(lines) + "\n")
    if os.environ.get("GITHUB_STEP_SUMMARY"):
        open(os.environ["GITHUB_STEP_SUMMARY"], "a").write(f"**Plan**: core tests {core}, app changed {app}, {len(parts)} simulator job(s): {why}\n")


if __name__ == "__main__":
    main()
