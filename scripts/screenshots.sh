#!/usr/bin/env bash
# Boots an iPhone simulator, installs the built app and captures the main screens in demo mode
# (seeded data, nothing leaves the device). Usage: scripts/screenshots.sh <path to Belfry.app> <out dir>
set -euo pipefail
APP="$1"
OUT="$2"
BUNDLE=sh.belfry.app
mkdir -p "$OUT"

pick() {
  xcrun simctl list devices available -j | python3 -c '
import json, sys
d = json.load(sys.stdin)["devices"]
names = ["iPhone 17 Pro", "iPhone 16 Pro", "iPhone 17", "iPhone 16", "iPhone 15 Pro"]
for want in names:
    for rt, devs in sorted(d.items(), reverse=True):
        for x in devs:
            if x["name"] == want and "iOS" in rt:
                print(x["udid"]); sys.exit(0)
for rt, devs in d.items():
    for x in devs:
        if x["name"].startswith("iPhone") and "iOS" in rt:
            print(x["udid"]); sys.exit(0)
'
}
# UDID: a simulator the workflow booted already (while the app compiled); else one is picked here
UDID="${UDID:-$(pick)}"
echo "simulator $UDID"
xcrun simctl boot "$UDID" 2>/dev/null || true
xcrun simctl bootstatus "$UDID" -b | tail -2
xcrun simctl status_bar "$UDID" override --time "9:41" --batteryState charged --batteryLevel 100 --cellularBars 4 --wifiBars 3 || true
xcrun simctl install "$UDID" "$APP"

# The screens: each `shot <name> <screen> <light|dark>` line below is only listed here; scripts/shots.py
# captures them after the list (one launch per screen, its dark picture without launching again,
# SHOTS = which screens, SHARD = i/n of parallel jobs).
LIST="$(mktemp)"
shot() { echo "$1 $2 $3" >> "$LIST"; }

# 2026-11-17 round 3: Home with the date and ☰, the drawer (Today, Members, categories with ＋,
# the gear), Settings → Channels, the channel header (subtitle, attention line) and its pull-down
# menu, the channel's pushed screens (Members with Invite, Settings, Pinned)
# 2026-11-18 round 7: a to-do's own screen (claim / assign / unassign, discussion), Assign to…,
# a belfry member link's own screen (no channel behind it)
shot 140-todos todos light
shot 141-todo todo light
shot 141b-todo-dark todo dark
shot 142-todo-assign todoassign light
shot 141c-todo-pulled todo-pulled light
shot 141d-todo-pulled-dark todo-pulled dark
shot 141e-todo-done todo-done light
shot 141g-todo-long todo-long light
shot 141h-todo-text todo-text light
shot 141i-todo-text-open todo-text-open light
shot 141j-todo-files todo-files light
shot 141k-todo-everybody todo-everybody light
shot 141l-todo-text-dark todo-text dark
shot 141m-todo-allopen todo-allopen light
shot 143-member-invite join-member light
shot 210-og-preview ogpreview light
shot 211-long-feed longfeed light
shot 211b-long-message-seen longfeedseen light
shot 210b-og-preview-dark ogpreview dark
shot 211-og-composer ogcomposer light
shot 212-og-dm ogdm light
shot 200-card-start-group card-K7Q2MX light
shot 200b-card-start-group-dark card-K7Q2MX dark
shot 201-card-start-topic card-T9PC4H light
shot 202-card-code card-code light
shot 203-card-taken card-taken light
shot 203b-card-confirmed card-confirmed light
shot 204-card-retired card-RETRDX light
shot 205-card-archived card-ARCH9V light
shot 206-card-unknown card-XXXXXX light
shot 207-card-start-signed-in card-in-K7Q2MX light
shot 208-card-start-topic-signed-in card-in-T9PC4H light
shot 209-card-guest-topic card-TPCHAT light
shot 209b-card-guest-topic-dark card-TPCHAT dark
shot 143b-member-invite-dark join-member dark
shot 130-home home light
shot 130b-home-dark home dark
shot 131c-home-messages homemessages light
shot 133-messages-tab messagestab light
shot 133b-messages-tab-dark messagestab dark
shot 134-add-channel addchannel light
shot 134b-add-channel-typing addchanneltyping light
shot 134c-add-channel-typing-dark addchanneltyping dark
shot 135-channel-preview channelpreview light
shot 135b-channel-pin channelpin light
shot 135c-channel-pin-member member-channelpin light
shot 133-settings-channels settingschannels light
shot 133b-settings-channels-dark settingschannels dark
shot 133c-channel-delete channelend light
shot 133d-channel-delete-confirm channelendconfirm light
shot 133e-channel-archive channelarchive light
shot 133f-channel-delete-confirm-dark channelendconfirm dark
shot 134-header feed light
shot 135-reactors reactors light
shot 135b-reactors-dark reactors dark
shot 134b-header-calm pullemptyclosed light
shot 135-pulldown-admin pulldown light
shot 135b-pulldown-member member-pulldown light
shot 135c-pulldown-dark pulldown dark
shot 136-channel-members members light
shot 136b-channel-members-invite membersinvitech light
shot 137-channel-settings chsettings light
shot 137b-channel-settings-end chsettingsend light
shot 137c-channel-settings-end-dark chsettingsend dark
shot 162-application application light
shot 162b-applications applications light
# 2026-11-18 round 6: the Notifications sheet, "Who can read it" (+ the Public question), a closed
# channel (Ask to join as a member, the requests for its steward), the proposal at the top of its
# chat (half, folded, full), the e-mail thread's two modes (mailreply / mailcomment above)
shot 160-notify notify light
shot 160b-notify-dark notify dark
shot 161-visibility chvisibility light
shot 161b-visibility-dark chvisibility dark
shot 162-visibility-public chpublic light
shot 163-closed-ask member-closedask light
shot 163b-closed-requests closedrequests light
shot 164b-proposal-dark proposal dark
shot 165-proposal-folded proposalup light
shot 166-proposal-full proposalfull light
# 2026-11-17 round 5: buttons on messages (#website: to approve, an error, published), links,
# the channel settings (Save + Archive link) and a refused settings change (the mark, its alert)
shot 150-website-buttons website light
shot 150b-website-buttons-dark website dark
# 2026-11-21 SPEC 19.50: a direct message not out yet (after 5 s, after 30 s) and About → Diagnostics
shot 060c-send-still sendstill light
shot 060d-send-not-yet sendnotyet light
shot 060e-send-not-yet-dark sendnotyet dark
shot 060f-send-why sendwhy light
shot 060g-ticks-sheet tickssheet light
shot 060h-receipts-some receiptssome light
shot 060i-receipts-all receiptsall light
shot 060j-receipts-off receiptsoff light
shot 061-bell-sheet bellsheet light
shot 062-activity-folded activityfolded light
shot 062b-activity-open activityopen light
shot 060f-diagnostics diagnostics light
# 2026-11-21 pictures, files and a recording in a direct message (boards messages/attach-thread, attach-sending)
shot 061-dm-files dmfiles light
shot 061b-dm-files-dark dmfiles dark
shot 061c-dm-files-sending dmfilessending light
# 2026-11-21 typing indicators (boards messages/typing-*)
shot 062-typing-channel typing light
shot 062b-typing-channel-dark typing dark
shot 062c-typing-two typingtwo light
shot 062d-typing-many typingmany light
shot 062e-typing-dm typingdm light
shot 062f-typing-list typinglist light
shot 062g-messages-agents messagesagents light
shot 062h-new-message newmessage light
shot 062h-messages-no-agent messagesnoagent light
shot 062i-messages-no-agent-dark messagesnoagent dark
shot 062g-typing-setting typingsetting light
# 2026-12-13 outside messages (Messages canvas v75, boards messages/outside-*)
shot 211a-outside-row outsiderow light
shot 211b-outside-requests outsiderequests light
shot 211c-outside-request outsiderequest light
shot 211d-outside-block outsideblock light
shot 211e-outside-thread outsidethread light
shot 211f-outside-thread-dark outsidethread dark
shot 211g-outside-marks outsidemarks light
shot 211h-outside-failed outsidefailed light
shot 211i-outside-lock outsidelock light
shot 211j-outside-new outsidenew light
shot 211k-outside-privacy outsideprivacy light
# 2026-12-16 mail client access (Home canvas, boards home/mail-client-*; SPEC 19.78)
shot 213a-mailclient-account mailclientaccount light
shot 213b-mailclient-off mailclientoff light
shot 213c-mailclient-name mailclientname light
shot 213d-mailclient-password mailclientpassword light
shot 213e-mailclient-copied mailclientcopied light
shot 213f-mailclient-setup mailclientsetup light
shot 213g-mailclient-setup-dark mailclientsetup dark
shot 213h-mailclient-on mailclienton light
shot 213i-mailclient-on-dark mailclienton dark
shot 213j-mailclient-turnoff mailclientturnoff light
shot 213k-mailclient-more mailclientmore light
shot 213l-mailclient-details mailclientdetails light
shot 213m-mailclient-devices mailclientdevices light
shot 213n-mailclient-unlock-wrong mailclientunlockwrong light
shot 213o-mailclient-remove mailclientremove light
shot 213p-mailclient-remove-last mailclientremovelast light
# 2026-12-14 the lock sheets (APPROVED, still path sketch) and the MSG-104 locks
shot 212a-lock-outside-dark outsidelock dark
shot 212b-lock-e2e e2elock light
shot 212c-lock-e2e-dark e2elock dark
shot 212d-lock-mail maillock light
shot 212e-lock-mailthread mailthreadlock light
shot 212f-lock-mailthread-dark mailthreadlock dark
# 2026-11-21: Close on a request card (belfry:request-close) and its question
shot 150c-request-close reqclose light
shot 150d-request-close-dark reqclose dark
shot 150e-request-close-confirm reqcloseconfirm light
# 2026-12-23: UI-100 the tall composer, PRIV-54 the Public line, MSG-113 waiting for a decision
shot 160a-public-line publicline light
shot 160b-public-line-dark publicline dark
shot 160c-public-lines publiclines light
shot 160d-public-lines-dark publiclines dark
shot 160e-public-sheet publicsheet light
shot 160f-public-sheet-dark publicsheet dark
shot 160g-public-long publiclong light
shot 161a-composer-attach composerattach light
shot 161b-composer-attach-dark composerattach dark
shot 162a-waiting-sheet waitingsheet light
shot 162b-waiting-sheet-dark waitingsheet dark
shot 151-settings-failed settingsfailed light
shot 153-conflict-one conflictone light
shot 153b-conflict-one-dark conflictone dark
shot 154-conflict-several conflictseveral light
shot 154b-conflict-several-dark conflictseveral dark
shot 155-conflict-picture conflictpicture light
shot 155b-conflict-picture-dark conflictpicture dark
shot 152-settings-failed-alert settingsfailedalert light
shot 152b-settings-failed-alert-dark settingsfailedalert dark
shot 138-pinned pinned light
# 2026-11-16: the bottom bar (Home · Calendar · Create · Groups · Town), the charter, Add an agent, guests' places
# 2026-11-16 round 2: e-mail threads in a channel, a guest's request, the first minutes
shot 120-mail-feed mailfeed light
shot 120b-mail-feed-dark mailfeed dark
shot 120c-inbox-pulldown inboxpull light
shot 120d-inbox-emails inboxemails light
shot 120e-inbox-emails-dark inboxemails dark
shot 120f-unverified-list unverified light
shot 120g-unverified-thread unverifiedthread light
shot 121c-mail-pulled mailpulled light
# 0.8.0 (g) one shape: the thread pulled (e-mails on top, Cc line, reply-all icon; the draft in the
# conversation), Reply all (the compose sheet), the thread folded (mailcomment)
shot 121-mail-thread mailthread light
shot 121b-mail-thread-dark mailthread dark
shot 122-mail-reply mailreply light
shot 122b-mail-reply-dark mailreply dark
shot 122c-mail-folded mailcomment light
shot 122d-mail-folded-dark mailcomment dark
shot 123-full-mail fullmail light
shot 124-welcome welcome light
shot 124b-welcome-charter welcomecharter light
shot 124d-welcome-charter-dark welcomecharter dark
shot 125-guest-applied guest-applied light
shot 125b-guest-applied-dark guest-applied dark
shot 100-home home light
# the accounts switcher, three native ways (Xavier, 26 Nov)
shot 56a-today-sheet todaysheet light
shot 56b-today-sheet-dark todaysheet dark
shot 56c-today-popover todaypopover light
shot 56d-today-popover-dark todaypopover dark
shot 100b-home-dark home dark
shot 101-calendar calendar light
shot 101b-calendar-dark calendar dark
shot 101d-cohost-cal-many cohostcalmany light
shot 101e-cohost-list cohostlist light
shot 101f-cohost-list-dark cohostlist dark
shot 101g-cohost-list-undo cohostundo light
shot 101h-cohost-list-open cohostopen light
shot 102-groups groups light
shot 136-group-new groupnew light
shot 136b-group-new-dark groupnew dark
shot 136c-group-new-pick groupnewpick light
shot 102b-groups-all groupsall light
shot 102d-groups-tag groupstag light
shot 102c-groups-dark groups dark
shot 103-create create light
shot 103b-create-dark create dark
shot 104-town town light
shot 104b-town-dark town dark
shot 106-my-todos mytodos light
# CH-102 (boards todos/my-todos-justme): a personal to-do, "Just me"; the ＋ with the place picker
shot 106b-my-todos-dark mytodos dark
shot 106c-my-todos-add mytodosadd light
shot 106d-open-todos mytodosopen light
shot 107-charter charter light
shot 107b-charter-dark charter dark
shot 108-charter-who whoagreed light
shot 108b-agreement-form agreement light
shot 109-my-profile-agent myprofile light
shot 109f-profile-qr profileqr light
shot 109g-profile-qr-email profileqremail light
shot 109d-my-agent myagent light
shot 109e-agent-rename agentrename light
# SPEC 19.78 (boards home/agent-prompt*): my agent's Name and Prompt rows, its Prompt screen
shot 109h-agent-prompt agentprompt light
shot 109i-agent-prompt-edit agentpromptedit light
shot 109j-agent-prompt-error agentprompterror light
shot 109k-agent-prompt-long agentpromptlong light
shot 109l-agent-prompt-discard agentpromptdiscard light
shot 109m-agent-prompt-empty agentpromptempty light
shot 109n-agent-prompt-empty-edit agentpromptemptyedit light
shot 109b-add-agent addagent light
shot 109c-add-agent-dark addagent dark
shot 110-me meplace light
shot 111-guest-home guest-home light
shot 111b-guest-home-dark guest-home dark
shot 112-guest-calendar guest-calendar light
shot 113-guest-drawer guest-drawer light
shot 114-guest-apply guest-apply light
shot 42-composer composer light
shot 43-composer-dark composer dark
shot 46-pulldown-dark pulldown dark
shot 47-pulldown-full pullfull light
shot 47b-pulldown-full-dark pullfull dark
shot 47c-pulldown-empty pullempty light
shot 47d-pulldown-empty-dark pullempty dark
shot 48-invite-dark invite dark
shot 48b-invite-external-dark inviteexternal dark
shot 49-mentions mentions light
shot 54-group group light
shot 55-members-requests requests light
shot 55k-request-list requestlist light
# 2026-12-09 requests as messages (UI-78, ONB-84; boards home/members-request-*, -accepted, -failed, -vouch-who)
shot 55a-request-open requestopen light
shot 55b-request-undo requestundo light
shot 55c-request-accepted requestaccepted light
shot 55d-request-failed requestfailed light
shot 55e-request-failed-dark requestfailed dark
shot 55f-vouch-who vouchwho light
# ONB-85/86: a request as a message (other emoji, replies, the thread, Reply to …)
shot 55i-request-thread requestthread light
shot 55j-request-thread-dark requestthread dark
shot 56-log log light
shot 57-settings settings light
shot 58-members directory light
shot 58b-members-dark directory dark
# 2026-11-21: a member's agents folded into the member's row; a search by an agent's name
shot 58c-members-agents membersagents light
shot 58d-members-agents-dark membersagents dark
shot 58e-members-search-agent memberssearch light
shot 59-my-card mycard light
shot 59b-role-picker rolepicker light
shot 59c-profile-dark profile dark
shot 176-profile-guest guestprofile light
shot 176b-profile-guest-dark guestprofile dark
shot 177-profile-guest-agent guestagentprofile light
shot 62-accounts accounts light
shot 155-about about light
shot 155b-about-dark about dark
shot 60-meeting meeting light
shot 60b-meeting-people meetingpeople light
shot 61-meeting-form meetingform light
shot 63-event-dark event dark
shot 64-event-up eventup light
# 0.8.0 one shape (boards one-shape/event-default, -online, -tiny, -full)
shot 64b-event-tiny eventtiny light
shot 64c-event-tiny-dark eventtiny dark
shot 64d-event-online eventonline light
shot 64e-event-online-dark eventonline dark
shot 64f-event-plus eventplus light
shot 65-event-full eventfull light
shot 65b-event-full-dark eventfull dark
shot 65c-event-address eventaddress light
shot 65d-event-qr eventqr light
# the Lock Screen cards of events I'm going to (EventLive.swift), drawn in the app: the Lock Screen can't be captured
shot 65e-event-live eventlive light
shot 210a-steward-outside stewardoutside light
shot 210b-steward-none stewardnone light
shot 210c-steward-hold stewardhold light
shot 210d-steward-delete stewarddelete light
shot 65e-cohost-banner cohostbanner light
shot 65f-cohost-banner-dark cohostbanner dark
shot 65g-cohost-accepted cohostaccepted light
# 2026-12-16 discount codes for an event (EV-73, boards events/codes-*, events/code-*)
shot 65h-codes codes light
shot 65i-codes-dark codes dark
shot 65j-codes-empty codesempty light
shot 65k-codes-new codesnew light
shot 65l-codes-new-dark codesnew dark
shot 65m-codes-new-taken codesnewtaken light
shot 65n-codes-detail codesdetail light
shot 65o-codes-paused codespaused light
shot 65p-codes-delete codesdelete light
shot 65q-checkout-code checkoutcode light
shot 65r-checkout-code-applied checkoutcodeapplied light
shot 65s-checkout-code-applied-dark checkoutcodeapplied dark
shot 65t-checkout-code-paused checkoutcodepaused light
# 2026-12-17 a community's own backdrop (UI-87, boards branding/backdrop-*)
shot 214a-backdrop-channel backdropchannel light
shot 214b-backdrop-channel-dark backdropchannel dark
shot 214c-backdrop-live-channel backdroplivechannel light
shot 214d-backdrop-row backdroprow light
shot 214e-backdrop-kind backdropkind light
shot 214f-backdrop-picture backdroppicture light
shot 214g-backdrop-picture-custom backdroppicturecustom light
shot 214h-backdrop-saving backdropsaving light
shot 214i-backdrop-video backdropvideo light
shot 214j-backdrop-live backdroplive light
shot 214k-backdrop-preview backdroppreview light
shot 214l-backdrop-preview-dark backdroppreview dark
shot 65d-event-invite eventinvite light
shot 66-event-photos eventphotos light
shot 67-event-people eventpeople light
shot 67b-event-people-dark eventpeople dark
shot 68-my-ticket ticket light
shot 68b-my-ticket-dark ticket dark
shot 69-check-in checkin light
shot 69b-check-in-dark checkin dark
shot 70-check-in-card checkincard light
shot 71-profile-in-event eventrole light
shot 72-members-invite membersinvite light
shot 178-link-boxes linkboxes light
shot 178b-link-boxes-dark linkboxes dark
# 2026-11-20: end-to-end encrypted conversations (boards messages/encryption-*), demo data only
shot 179-notes-empty notesempty light
shot 179b-notes-empty-dark notesempty dark
shot 179c-notes-unsealed notesunsealed light
# format 3 (Encrypted canvas JrubHFFVtgRHFCGp1ePTqq, approved boards)
shot 200-e3-notes e3notes light
shot 200b-e3-notes-dark e3notes dark
shot 201-e3-notes-who e3noteswho light
shot 202-e3-who e3who light
shot 202b-e3-who-dark e3who dark
shot 203-e3-card e3card light
shot 203b-e3-card-dark e3card dark
shot 204-e3-card-remove e3cardremove light
shot 205-e3-earlier e3earlier light
shot 206-e3-earlier-thread e3earlierthread light
shot 207-e3-asked e3asked light
shot 208-e3-fork e3fork light
shot 209-e3-full e3full light
shot 180-enc-thread encthread light
shot 180b-enc-thread-dark encthread dark
shot 181-enc-devices encdevices light
shot 181b-enc-devices-dark encdevices dark
shot 181c-enc-devices-waiting encdeviceswaiting light
shot 182-enc-group encgroup light
shot 183-enc-mail encmail light
shot 184-enc-mail-devices encmaildevices light
shot 185-enc-new-device encnewdevice light
shot 185b-enc-new-device-dark encnewdevice dark
shot 185c-enc-locked-thread enclocked light
shot 185d-enc-locked-thread-dark enclocked dark
shot 185h-enc-waiting-list encwaitinglist light
shot 185i-enc-waiting-list-dark encwaitinglist dark
shot 185j-enc-checking encchecking light
shot 186-enc-how enchow light
shot 187-enc-allow encallow light
shot 187b-enc-allow-dark encallow dark
shot 187c-enc-allow-full encallowfull light
shot 187d-enc-allow-waiting encallowwaiting light
shot 185e-enc-waiting encwaiting light
shot 185f-enc-waiting-dark encwaiting dark
shot 185g-enc-held encheld light
shot 188-enc-linked enclinked light
shot 189-enc-share encshare light
shot 189b-enc-share-dark encshare dark
shot 190-enc-remove encremove light
shot 190b-enc-devices-not-allowed encdevicesnotallowed light
shot 190c-enc-device-added encdeviceadded light
shot 190d-enc-device-added-dark encdeviceadded dark
shot 190e-enc-devices-added encdevicesadded light
shot 191-enc-shared encshared light
shot 191b-enc-shared-dark encshared dark
shot 192-enc-shared-why encsharedwhy light
shot 193-enc-only-device enconlydevice light
shot 194-enc-start-fresh encfresh light
shot 194b-enc-start-fresh-dark encfresh dark
shot 195-enc-start-fresh-confirm encfreshconfirm light
shot 196-enc-fresh-elsewhere encelsewhere light
shot 196b-enc-fresh-elsewhere-dark encelsewhere dark
shot 197-enc-fresh-elsewhere-done encelsewheredone light
shot 197b-enc-fresh-elsewhere-done-dark encelsewheredone dark
shot 193b-enc-only-device-dark enconlydevice dark
# 2026-11-20: a belfry with a dark brand colour: the tint per appearance (never the raw primary)
shot 179-brand-feed brandfeed light
shot 179b-brand-feed-dark brandfeed dark
shot 179c-brand-new-channel brandnewchannel light
shot 179d-brand-new-channel-dark brandnewchannel dark
shot 73-group-cards groupcards light
shot 73b-group-cards-dark groupcards dark
shot 74-group-deleted groupdeleted light
shot 75-group-archived grouparchived light
shot 75b-group-archived-dark grouparchived dark
shot 76-archived-list archivedlist light
shot 77-group-page group light
shot 01-sign-in signin light
shot 02-channels channels light
shot 03-feed feed light
shot 04-thread thread light
shot 05-details details light
shot 06-invite invite light
shot 42b-composer-mention composermention light
shot 42c-composer-mention-dark composermention dark
shot 06b-invite-search invitesearch light
shot 06c-invite-external inviteexternal light
shot 07-messages messages light
shot 08-conversation conversation light
shot 08b-dm-thread dmthread light
shot 210-dm-todos dmtodos light
shot 210b-dm-todos-dark dmtodos dark
shot 211-dm-todos-pulled dmtodospulled light
shot 212-dm-todos-add dmtodosadd light
shot 213-dm-todos-assign dmtodosassign light
shot 214-dm-todos-group dmtodosgroup light
shot 215-dm-todos-group-pulled dmtodosgrouppulled light
shot 216-dm-todos-group-add dmtodosgroupadd light
shot 217-dm-todos-agent dmtodosagent light
shot 218-dm-todos-agent-pulled dmtodosagentpulled light
shot 219-dm-todos-group-filter dmtodosgroupfilter light
shot 220-profile-todos profiletodos light
shot 220b-profile-todos-all profiletodosall light
shot 08c-dm-thread-dark dmthread dark
shot 09-email mail light
shot 09c-mail-pictures mailpictures light
shot 09d-mail-pictures-dark mailpictures dark
shot 13-pulldown pulldown light
shot 14-message-menu menu light
shot 15-delete-confirm delete light
shot 16-edit edit light
shot 17-thread-screen threadscreen light
shot 17b-thread-long threadlong light
shot 18-channel-search chsearch light
shot 19-add-menu add light
shot 20-pod pod light
shot 21-proposal proposal light
shot 22-event event light
shot 23-profile profile light
shot 24-edit-profile editprofile light
shot 25-me me light
shot 26-members members light
shot 27-todos todos light
shot 28-files files light
shot 28b-files-images filesimages light
shot 28c-files-files filesfiles light
shot 28c-files-dark files dark
shot 31-all-events events light
shot 32-event-host eventhost light
shot 33-event-form eventform light
# 2026-12-04 (Xavier): Tickets as a list, a ticket's page, its form with labels and the price
shot 33b-tickets eventtickets light
shot 33c-ticket eventticket light
shot 33d-ticket-edit eventticketedit light
shot 33e-ticket-edit-dark eventticketedit dark
shot 34-notifications notifications light
shot 11-feed-dark feed dark
shot 12-channels-dark channels dark
shot 30-guest-opening guest-opening light
shot 38-guest-mode guest-feed light
shot 39-guest-join guest-join light
shot 40-guest-code guest-code light
shot 41-guest-mode-dark guest-feed dark
shot 35-sign-in-code signin-code light
shot 36-sign-in-older-belfry signin-older light
shot 38-members-event signin-members light
shot 38b-members-event-dark signin-members dark
shot 37-sign-in-code-dark signin-code dark
shot 150-welcome-belfry signin-welcome light
shot 151-signed-out signin-closed light
shot 151b-signed-out-dark signin-closed dark
shot 152-signed-out-clear signin-closed-clear light
shot 153-signed-out-clear-other signin-closed-other light
shot 150b-welcome-belfry-dark signin-welcome dark
shot 151-apply-form signin-apply light
shot 151b-apply-form-dark signin-apply dark
shot 152-apply-sent signin-sent light
shot 153-invite-code signin-invitecode light
shot 154-log-in signin-login light
shot 170-wayin-login signin-wayin-login light
shot 171-wayin-code signin-wayin-code light
shot 172-wayin-unknown signin-wayin-unknown light
shot 173-wayin-apply signin-wayin-apply light
shot 173b-wayin-apply-dark signin-wayin-apply dark
shot 174-wayin-pending signin-wayin-pending light
shot 174b-wayin-pending-dark signin-wayin-pending dark
shot 175-wayin-declined signin-wayin-declined light
# 2026-12-09 the person asking reads and answers members' replies (ONB-85 §4)
shot 174c-wayin-thread signin-wayin-thread light
shot 174d-wayin-thread-empty signin-wayin-threadempty light
python3 "$(dirname "$0")/shots.py" "$UDID" "$BUNDLE" "$OUT" "$LIST"

# native menus only a touch opens: UI tests (App/UITests) write their own PNGs.
# UITESTS: "all" (default), "none", or test names ("testAddMenu testTodoAssign"); UIMODES: "light dark".
UITESTS="${UITESTS:-all}"
UITESTS="${UITESTS//,/ }" # commas do too
ONLY=""
if [ "$UITESTS" != "all" ] && [ "$UITESTS" != "none" ]; then
  for t in $UITESTS; do ONLY="$ONLY -only-testing:BelfryUITests/MenuShots/$t"; done
fi
if [ "$UITESTS" != "none" ] && [ -n "${XCTESTRUN:-}" ] && [ -f "$XCTESTRUN" ]; then
  ABS="$(cd "$OUT" && pwd)"
  for mode in ${UIMODES:-light dark}; do
    xcrun simctl ui "$UDID" appearance "$mode" || true
    xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
    # when the app's watchdog reports a stall, sample the app's threads (simulator apps are host
    # processes) to see where its main thread is busy
    ( xcrun simctl spawn "$UDID" log stream --style compact --predicate 'subsystem == "sh.belfry.app.watchdog"' 2>/dev/null \
        | grep --line-buffered "STALL main" | while read -r _; do
            pid=$(pgrep -n -f "Belfry.app/Belfry" || true)
            [ -n "$pid" ] && sample "$pid" 3 -file "$ABS/sample-$mode-$(date +%s).txt" >/dev/null 2>&1
          done ) &
    SAMPLER=$!
    FILMING=""
    # the tests as a film (-f film=yes): what moves, and how, no picture shows
    if [ "${FILM:-}" = "yes" ]; then xcrun simctl io "$UDID" recordVideo --codec h264 --force "$ABS/film-$mode.mp4" >/dev/null 2>&1 & FILMING=$!; fi
    set +e
    TEST_RUNNER_SHOTS_DIR="$ABS" TEST_RUNNER_SHOTS_SUFFIX="$mode" \
      xcodebuild test-without-building -xctestrun "$XCTESTRUN" -destination "id=$UDID" $ONLY ${TIMES:+-test-iterations $TIMES -run-tests-until-failure} \
      -resultBundlePath "ui-$mode.xcresult" > "ui-$mode.log" 2>&1
    code=$?
    if [ -n "$FILMING" ]; then kill -INT $FILMING 2>/dev/null; wait $FILMING 2>/dev/null; fi
    kill $SAMPLER 2>/dev/null; pkill -f "log stream --style compact --predicate subsystem" 2>/dev/null
    set -e
    grep -E "Test Case|error:" "ui-$mode.log" | tail -30 || true
    # the failures always, wherever they are (a long run's first ones fell out of the tail)
    grep -E "Test Case .* failed|error:|Restarting after unexpected exit|crashed" "ui-$mode.log" | grep -v "grep -E" | head -40 || true
    # every test asked for by name must have passed: a name xcodebuild does not know runs nothing and is no error
    if [ "$UITESTS" != "all" ]; then
      for t in $UITESTS; do
        grep -qE "Test Case .*MenuShots $t\]' passed" "ui-$mode.log" || { UI_FAILED=1; echo "UI test $t ($mode): did not pass or never ran"; }
      done
    fi
    if [ $code -ne 0 ]; then UI_FAILED=1; echo "UI tests ($mode) failed"; fi
    # a failed test may print what was on screen (…-TREE-BEGIN / …-TREE-END): into the artifact
    if [ $code -ne 0 ]; then
      sed -n '/-TREE-BEGIN/,/-TREE-END/p' "ui-$mode.log" | head -400 > "$OUT/ui-tree-$mode.txt" || true
      ls -t ~/Library/Logs/DiagnosticReports 2>/dev/null | grep -i belfry | head -5 > "$OUT/crashes-$mode.txt" || true
      # (no crash to show is no reason to stop: the next appearance was never run after a failed test)
      f=$(ls -t ~/Library/Logs/DiagnosticReports/*elfry* 2>/dev/null | head -1 || true); [ -n "$f" ] && head -120 "$f" >> "$OUT/crashes-$mode.txt" || true
    fi
    # the app's watchdog (App/Sources/LoopWatch.swift): redraw loops and main-thread stalls
    xcrun simctl spawn "$UDID" log show --last 30m --style compact --predicate 'subsystem == "sh.belfry.app.watchdog"' 2>/dev/null | grep -E 'STALL|LOOP|MARK' | tail -200 | tee "$OUT/watchdog-$mode.txt" || true
  done
  xcrun simctl ui "$UDID" appearance light || true
  # a menu the tests could not open is a failure of the job (the shots would be missing)
  if [ "${UI_FAILED:-0}" = 1 ]; then exit 1; fi
fi
