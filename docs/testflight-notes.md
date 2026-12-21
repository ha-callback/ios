# TestFlight notes: Callback 1.0.0

Drafts to paste into App Store Connect > TestFlight. Fill in everything in
[SQUARE BRACKETS] yourself in App Store Connect; don't commit real passwords
to this file.

---

## 1. What to Test (1.0.0)

Paste into: TestFlight > the 1.0.0 build > Test Details > What to Test (limit 4,000 characters).

```text
Thanks for testing Callback, the first release. Callback lets Home Assistant ring your phone like a real call, speak to you and act on your answer.

You need a Home Assistant with the Callback integration (from Home Assistant's Marketplace) and an Assist pipeline with speech-to-text and text-to-speech. Please test on a real device: calls can't ring in the simulator.

SIGNING IN
- Press "Log in with Home Assistant", enter your address and sign in on Home Assistant's own login page. Try two-factor codes if you use them.
- Try an address without https://, and a local http:// address (you should be warned that it isn't encrypted).
- Add a second home with "Add home" on the Settings tab, rename this device in a home, and sign out of one home.

RINGING
- Press the "Test call" button for your phone in Home Assistant, or run callback.announce from an automation.
- Try it with the app open, in the background, closed (swiped away), and with the phone locked.
- Answer, decline, and let it ring out. Does the subject (e.g. "Question") show while it rings?
- With two phones signed in, run callback.announce with no target: both ring, and when you answer one, the other should stop ("answered elsewhere").

TALKING
- Run callback.ask_question with a yes/no question and answer it. Did Home Assistant hear you and do the right thing?
- Try callback.start_conversation if you have an AI conversation agent.
- Talk over Home Assistant while it's speaking a long message: it should stop and listen.
- The "your turn" beep should only play when Home Assistant asks for it, not on every turn.
- Try Mute, Speaker, a Bluetooth headset or car, and AirPods.
- Speech should start playing quickly, not after a long pause.

CALLING HOME
- On the Call tab, press "Call home" and ask something like "How many lights are on?". The call stays open until you hang up or stay quiet.

CALL HISTORY AND SETTINGS
- The Calls tab lists each call with what was said. Tap a line to hear it again (Settings > Save call audio, on by default).
- Settings > Show calls in Recents: calls appear in the Phone app, or not.
- iPad, Mac and Apple Vision Pro: please try the same things. On the Mac a call is a notification with Answer and Decline, plus a call window.

IF SOMETHING GOES WRONG
Please send feedback through TestFlight (take a screenshot and choose Share Beta Feedback, or use the TestFlight app) and say:
- what you did, what you expected and what happened
- your device and iOS version, and your Home Assistant and Callback integration versions
- how you reach Home Assistant (Home Assistant Cloud, your own https address, or local only)
Settings > Debug > Share debug log helps a lot. It has no passwords or tokens, and only says how long each spoken line was, not the words. If a call wasn't understood, turn on Full logging (30 minutes) first.
```

---

## 2. Beta App Description

Paste into: TestFlight > Test Information > Beta App Description.

```text
Callback lets your Home Assistant phone you.

When an automation needs you, Home Assistant rings your iPhone like a real call, even when it's locked. Answer, and it speaks to you with Home Assistant's own text-to-speech, listens to your reply with its speech-to-text, and acts on what you say.

"Nobody is home and the living room air conditioning is still on. Should I turn it off?" "Yes please." Done.

- Rings with the normal iPhone call screen, on the lock screen too
- Announcements, yes/no questions and open conversations with your Home Assistant's assistant (including AI conversation agents)
- Call one phone, several, or everyone; the first to answer gets the call
- Call your Home Assistant yourself from the app and ask it anything it can do
- Call history with what was said, and optional recordings kept encrypted on your device
- Several homes in one app
- iPhone, iPad, Mac and Apple Vision Pro

Sign in with Home Assistant's own login page, so the app never sees your password. Audio goes straight between your phone and your Home Assistant.

Needs Home Assistant 2026.12 or newer with the free Callback integration (from Home Assistant's Marketplace) and a voice assistant with speech-to-text and text-to-speech.

Callback is an independent, open-source project and isn't made by or affiliated with Home Assistant or the Open Home Foundation.
```

---

## 3. Beta App Review Information

Paste into: TestFlight > Test Information > Beta App Review Information.

- **Sign-in required**: yes
- **User name**: [REVIEWER USERNAME]
- **Password**: [REVIEWER PASSWORD]
- **Contact**: [FIRST NAME] [LAST NAME], [PHONE], [EMAIL]

**Review Notes:**

```text
Callback needs a Home Assistant server (home automation software that people run at home). We have set up a demo Home Assistant for you, with fake devices, so no hardware is needed. Please use a real iPhone: calls are rung with a VoIP push, which doesn't work in the simulator.

SIGN IN
1. Open Callback and press "Log in with Home Assistant".
2. Enter this address: callback-demo.clouddotdot.com
3. Home Assistant's own login page opens. Sign in with the user name and password above.
4. Allow notifications and the microphone when asked. You're now on the Call tab.

SEE AN INCOMING CALL (the main feature)
1. In Safari (on the same iPhone or any other device), open https://callback-demo.clouddotdot.com and sign in with the same user name and password.
2. Open the "Try Callback" dashboard in the sidebar and press "Ring my phone".
3. Within a few seconds the iPhone rings with the normal call screen (lock the phone first to see it on the lock screen). Answer it.
4. Home Assistant speaks a short message, then hangs up. The call then appears on the app's Calls tab with what was said; tap a line to hear it again.

CALL HOME FROM THE APP
On the Call tab, press "Call home" and ask "How many lights are on?" or "Turn on the kitchen lights." Home Assistant answers by voice. Hang up, or stay quiet and it ends the call.

WHY CALLKIT AND VOIP PUSH
Callback's purpose is a phone call from your home: Home Assistant rings the phone, speaks and listens to the answer. Every VoIP push is reported to CallKit right away and shows a call. Audio goes directly between the phone and the user's own Home Assistant, never through our servers. The app is not available in China.

A short video of a call: [VIDEO LINK]

Callback is an independent, open-source project (https://github.com/ha-callback) and is not made by or affiliated with Home Assistant or the Open Home Foundation.
```

---

## 4. Feedback email and marketing URL

- **Feedback email** (Test Information): [FEEDBACK EMAIL]. A separate address
  like a `callback@` alias keeps tester mail apart from your own.
- **Marketing URL**: https://github.com/ha-callback (or the iOS repo,
  https://github.com/ha-callback/ios, which has the README for the app).
- **Privacy policy URL**: needed for external testing. [PRIVACY POLICY URL]

## Before submitting for Beta App Review

- Sign your own phones out of the demo Home Assistant: "Ring my phone" rings
  every phone signed in there.
- Check the reviewer user can sign in at https://callback-demo.clouddotdot.com
  and that "Ring my phone" rings a TestFlight build.
- Check "How many lights are on?" works on the demo with Call home.
- Record the short call video and put its link in the review notes.
