# Notification Policy: When Sanad Notifies, Where, and Why

**Status:** approved by the product owner on 2026-12-30 and implemented in
[1175](../plans/tasks/1175-notification-policy.md). `docs/technical/communication_protocols.md`
§7.5 and §7.14 describe the shipped behavior.

This page owns the *policy and its reasons*. The wire format lives in
`docs/technical/communication_protocols.md` §7, phone rendering in
`docs/technical/mobile_push_delivery.md`, and code ownership in
`client/lib/features/notifications/AGENTS.md`. Read "Decisions and reasons" before changing
any rule: each one replaces a simpler rule that failed in real use.

## 1. The one question

When something needs the user (a final reply, an Agent question, a permission request),
Sanad asks: **is the user present and seeing it right now?**

- **Yes:** no notification on any device.
- **No:** notify the *first device* at once. If the user has not reacted after 90 seconds,
  the other devices follow. When the first device is a desktop, that step is account-wide
  (a desktop gets no system push and drops an item it already showed, so it does not
  ring twice); when it is a phone or the web, each other known device is notified
  individually and the first device is never repeated. For a named 90-second alert,
  the Agent applies the device's mute and urgency choices only while it is connected.
  A disconnected device gets the alert at the Agent's urgency, using its remembered
  locale; it applies its own choices where the platform allows. A kind that requires
  explicit opt-in still needs a known opt-in.

Replies, questions, and permission requests follow this one path. They differ only in what
ends it (section 4).

## 2. "Seeing it"

All three conditions must hold on one device:

1. **The conversation is in front:** it is the open conversation, and Sanad is neither
   hidden, minimized, in the background, nor behind a locked screen.
2. **The thing itself is on screen:** the end of the reply, or the question or permission
   card. Scrolled up to older messages does not count.
3. **The user is present:**
   - *Phone:* conditions 1 and 2 are enough. A phone locks itself when left alone, and a
     long reply is read without touching the screen.
   - *Desktop and web:* an interaction inside the Sanad window (pointer move, scroll, key,
     send) within the last **1 minute**.

The conditions are evaluated continuously, not only on arrival. If they become true after a
notification was shown (the user returns and moves the pointer), the item counts as seen
from that moment and its notification disappears from every device.

Evaluation stays inside the Client. The Agent learns only that an item is seen or no longer
seen, and which device was used last; no pointer, scroll, or key data leaves the Client.

## 3. The first device

The first device is **the device on which the user last used Sanad**, not the one that sent
the message. Using Sanad means sending a message, opening a conversation, or interacting
again after being away.

If that device is not connected, or none is known, there is nothing to start with: all
devices are notified at once and there is no second step.

## 4. What ends it

| Item | Ends when |
|---|---|
| Final reply | it is seen on any device |
| Question, permission request | it is answered, cancelled, or expires, on any device |

Ending cancels the 90-second step and removes the notification from every device.

A question that is seen but not answered stays silent while the user keeps seeing it. When
the user leaves (section 2 stops holding) and it is still open, the normal path starts then:
first device at once, the others after 90 seconds. If the device that reported "seen"
disconnects, the user counts as having left.

## 5. What it says

- **Title:** the conversation title. When a new conversation's title is still being
  generated, the first notification waits for it for at most **3 seconds**, then goes out
  with the title available. The 90-second step always reads the title again.
- **Body of a final reply:** the first sentence of the reply, as plain text, with the usual
  redaction and length limit. If no readable sentence exists (for example only a code
  block), the fixed "reply ready" text is used.
- **One entry per item per device.** A phone can receive one item by two routes (the open
  connection and the push service); both must carry the same identity so the system shows one.
- **Before the first alert:** the Agent silently asks each connected policy-capable Client
  whether the item is on screen, waiting at most **1 second** alongside the title wait; the
  first "seen" answer stops the alert and the question itself displays nothing. The check is
  needed because a dispatch alone was what let a watching device report seen, so the phone
  could ring before the desktop answered.

## 6. Cases

| Situation | Result |
|---|---|
| Watching the reply finish | nothing anywhere |
| Window minimized, other conversation open, or phone locked | first device at once; others after 90 s |
| Conversation left open on the desktop, user gone for over a minute | the desktop at once; others after 90 s |
| Conversation open, scrolled up to old messages | that device at once; seen when the end is reached |
| Sent from the phone, then watching the same conversation on the desktop | nothing anywhere |
| Sent from the phone, then using another conversation on the desktop | the desktop at once; the phone after 90 s |
| Sent from the phone, sitting at the desktop without using Sanad there | the phone first; the desktop after 90 s |
| Last used device is closed or disconnected | all devices at once |
| Question seen, not answered, user leaves | first device then; others 90 s later |
| Turn completes while a question, permission, or secret request of the same conversation is still open (also one moved to the background) | no finished-work notification; the open request's own notification is enough. After the answer, the next turn notifies as usual; a failed turn still notifies |

## 7. Decisions and reasons

| Decision | Reason | Rejected alternative |
|---|---|---|
| "Seen" needs proof, not an open conversation | An open conversation on an unattended desktop would count as read and the phone would stay silent | Open conversation = seen |
| A visible reply counts as seen at once | A new conversation never reads its history, so the Agent never learned that its first reply was read and notified every device after 90 s while the user was looking at it (owner's trials, 2026-12-30) | Seen only when the conversation is opened again |
| No touch required on the phone | A reader of a long reply does not touch the screen; the lock screen already proves absence | Interaction required everywhere |
| Desktop proof is 1 minute, not 2 | Someone who sends and walks away must not miss a quick reply. One extra banner while reading is cheaper than a missed reply | 2 minutes |
| An open but unattended conversation notifies its own device at once | If the user is not there, silence on the device in front of them has no purpose | Stay silent there and only tell the others later |
| One path for replies, questions, and permissions | One rule to understand and to test | Separate rules per kind |
| Questions end by the answer, not by being seen | The Agent is stopped until the answer; a question seen and forgotten would block the work for hours | Seen ends both (simpler) |
| First device = last used, not the sender | A user who moves from the phone to the desktop should be told at the desktop | The sending device |
| The others follow after 90 s | They are a fallback for a user who left, not a second alarm | All devices at once |
| First sentence as the body | A fixed "reply ready" says nothing; the first sentence tells whether to come back now. The owner accepts that it shows on the lock screen | Fixed text |
| Wait up to 3 s for the title | A quick reply went out 0.75 s before its title existed and showed the user's own message as title | Send at once with the provisional title |
| No finished-work alert while an open question, permission, or secret request waits | The open request already says the work waits on the user; a second alert for the same blocked conversation arrives with it and adds nothing. A failed turn still alerts so a broken run is never hidden | A finished-work alert beside the open request |

## 8. Known limits

- No application can prove that someone looked at the screen. These rules infer it and, in
  doubt, notify.
- Reading on the desktop for over a minute without any interaction raises a banner; it
  disappears with the first interaction.
- A user who sends and leaves the desktop at once is still counted as present for up to a
  minute; a reply that ends within it is treated as seen.
- Sitting down at another device without using Sanad there is invisible to Sanad.
- An Agent restart between the first alert and the 90-second step loses that pending step;
  the other devices are not reminded until a new item is raised.
- Device facts (locale, preferences, platform family) live in the Agent's memory and
  survive a disconnect, so a later 90-second step can still name a closed phone; an
  Agent restart or the bounded registry capacity forgets them. After a restart with a
  phone first and another phone never seen, that other phone is not reached by the
  90-second step.

## 9. Constants

| Constant | Value |
|---|---|
| Presence proof on desktop and web | 1 minute |
| Step to the other devices | 90 seconds |
| Longest wait for a generated title | 3 seconds |
| Longest wait for a visibility answer before the first alert | 1 second |

## 10. Boundaries

The Agent decides; the Client reports what is seen and displays; the cloud relay only
forwards and needs no change. A Client or Agent known to be older and without these reports
keeps the earlier behavior: the sending device first, the others after 90 seconds, and a reply
counts as seen when its conversation is opened. A Client with a cold capability cache treats
an unlearned Agent as current and sends no legacy conversation-opened marker. Per-kind and
per-conversation notification switches apply before this policy.
