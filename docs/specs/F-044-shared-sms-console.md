# F-044 — Shared SMS Console (NFeat-122)

> **Status:** 🔧 Desktop console in the v2.5 betas; Android sync source and iOS viewer merged into `release/v2.6` (unreleased). **Not run against a live Firebase project or a real phone.** Status as of 2026-12-25; current tracking in `FEATURE_ROADMAP.md`. · **Platform:** Desktop (console) + Mobile (sync source)
>
> **v2.6 hardening cross-references (added 2026-11-01; no behaviour change to this spec).** The status line above is historical — current status is in `FEATURE_ROADMAP.md` Pipeline Status (desktop merged in v2.5; **not run against a live Firebase project or a real phone**). v2.6 hardening that touches this feature, all **merged into `release/v2.6`** (unreleased) and tracked in [`../V2_6_PLAN.md`](../V2_6_PLAN.md) §6: **H-14** poison-row quarantine + "Retry skipped" (#61) · **H-20** wire-contract fixture `docs/specs/wire-contract/phone-nodes.v1.json`, Swift side #60, Kotlin side #61 · **H-21** line-node changes reach a live Mac — `lineVersion`/`updatedAt` written by the phone (#61), re-delivery by `observeChildAddedOrChanged` on the desktop (#60) · **H-18** rules-file drift check (#56) · **F-057** per-path database check, Devices last-seen + retire (#63) · **H-12** (passphrase typed twice, D-01) is merged in v2.5. Verification debt: V-1, V-2, V-4, V-5.
> **Depends on:** [00-foundations](00-foundations.md) (BYOB Firebase), F-049 (Halo Mobile)
> **Reference:** *SMSArchiver* project

---

## 1. Summary

Display, on the Halo **desktop** app, the SMS messages from the user's phone. The
Halo **mobile** app reads device SMS and syncs them to the user's **own,
configurable Firebase** database; the desktop reads from that same database and
renders a searchable, threaded SMS console. No shared backend — every user uses
their own Firebase project.

## 2. Goals / Non-Goals

**Goals**
- Mobile → Firebase one-way sync of SMS, tagged by **device + SIM line + contact thread**.
- Desktop console grouped by **Device → Line (own number + carrier) → contact thread**, supporting **N devices**, **dual-SIM**, and **any number of carriers**; plus search/filter and "All lines".
- Fully configurable Firebase on both apps; zero default backend.
- Incremental, deduplicated, resumable, **per-device** sync.

**Non-Goals (v1)**
- Sending/replying to SMS from desktop (read-only console).
- MMS/attachments (deferred; see Open Questions).
- iOS as a sync source (platform blocker — Android-only sync).
- Real-time push to desktop is desirable but polling fallback acceptable.

## 3. Decisions & Assumptions

> **Confirmed 2026-07 (discussion rounds 1–4):** D1–D30 locked.
> Backend = **Firebase Realtime Database**; auth = **Email/Password (auto-provisioned)**; encryption
> = client-side E2E, **one shared key** across cloud features, **re-key by
> wipe+re-sync** (phone is source of truth); **inbox only**, default backfill
> **90 days**, cloud keeps everything, **mirror phone deletions**; read-only;
> cadence = real-time receiver + periodic + on-open; grouping = **Device → SIM
> line → per-line contact thread**; wipe = all/per-device/per-line; per-line sync toggle; new-SMS notification (disableable).

| # | Decision | Note |
|---|----------|------|
| D1 | **Android-only** SMS sync | iOS has no SMS-read API. Desktop console still works for any user with an Android sync source. |
| D2 | **Firebase Realtime Database**, path `sms/{uid}/{messageId}` ✅ *confirmed* | Matches the SMSArchiver reference (proven, cheaper write path). `messageId = {smsId}_{timestamp}` (D14). Desktop searches/paginates over its **local decrypted cache** rather than server-side queries. |
| D3 | **Read-only** desktop console in v1 ✅ *confirmed* | Reply/send is a large scope + carrier/permission concerns. Sync stays one-way. |
| D4 | **Client-side E2E encryption** of message body + address ✅ *confirmed* | Passphrase-derived key (Argon2/PBKDF2 → AES-GCM). RTDB stores ciphertext only. **Passphrase loss is NOT fatal (D24 re-key):** the phone is the source of truth, so the user sets a new key, the cloud data is wiped, and the device re-syncs. No escrow needed. |
| D5 | Sync is **one-way** (device → cloud → desktop) ✅ *confirmed* | Desktop never writes messages. |
| D6 | Grouping by **normalized phone number** (E.164 where possible) | Threads keyed by contact number. |
| D7 | **Sync scope: configurable, default all** ✅ *confirmed* | All SMS sync by default; user allow/deny list by sender/number. Also captures bank SMS for F-048. |
| D8 | **Cadence: real-time receiver + periodic + on-open** ✅ *confirmed (refined)* | Real-time `SmsReceiver` → immediate worker (per reference), **plus** WorkManager periodic safety net **plus** sync on app open. Desktop updates live via RTDB `.observe` value/child listeners (polling fallback). |
| D9 | **Text-only (SMS)** in v1 ✅ *confirmed* | MMS/attachments deferred (needs Cloud Storage). |
| D10 | **Numbers, not contact names** in v1 ✅ *confirmed* | Avoids `READ_CONTACTS`. Optional contact-name resolution later. |
| D11 | **Two-secret model; only the E2E passphrase is user-held** ✅ *confirmed (revised)* | **Auth credential** (email + random password) = *connection* secret, auto-generated and carried in the pairing QR. **E2E passphrase** = *data* secret, typed by the user, **never** in the QR. A leaked QR exposes only ciphertext (attacker still lacks the passphrase). See §7.1. |
| D12 | **App auth = Email/Password (auto-provisioned), NOT anonymous/Google** ✅ *confirmed (revised)* | Both devices sign into the user's Firebase with an email/password credential **auto-created during assisted provisioning** (email = their Google email; password = random, Keychain-stored, moved to the phone via the pairing QR). Chosen over Google Sign-In because it's **fully API-provisionable** (no OAuth-client step — see [firebase-setup.md](firebase-setup.md) §4). Shared `uid` across devices. The one-time *provisioning* still uses a Google login (unavoidable). |
| D13 | **Local offline queue + flush-first** ✅ *adopt from ref* | Mirror SMSArchiver's Room-queue pattern: on upload failure, queue locally; each sync flushes the queue before uploading new. Resilience against flaky networks. |
| D14 | **`documentId = smsId_timestamp`, write-overwrite dedup** ✅ *adopt from ref* | Proven idempotent dedup (`setValue`/`setData` overwrites). Preferred over hashing body (survives identical bodies; `id` alone is unsafe since Android reuses SMS ids after deletion). |
| D15 | **Capture dual-SIM + richer fields** ✅ *adopt from ref* | Add `subscriptionId` (SIM), `threadId`, full `type` enum, `seen`, `serviceCenter`. See §7 schema. |
| D16 | **1200 ms persistence delay after receiver trigger** ✅ *adopt from ref* | Avoids the real race where the SMS_RECEIVED broadcast fires before the row is queryable via ContentResolver. |
| D17 | **SMS categorization via shared `SmsClassifier`** ✅ *adopt from Hamza* | Beyond by-number threads, label each message into 8 categories (OTP, Personal, Government, Transactional, Service, Promotional, DLT-suffix fallback, Uncategorized). Same classifier F-048 reuses for its transactional filter. See §7.4. |
| D18 | **Namespace messages by `deviceId`** ✅ *required* | Path `sms/{uid}/{deviceId}/messages/{messageId}`. Android `smsId` is device-local, so `{smsId}_{timestamp}` collides across phones — device namespacing fixes it and enables **per-device delete-sync**. |
| D19 | **Line identity = SIM `subscriptionId` → (own number + carrier)** ✅ *decided* | Each SIM is a "line". Capture the SIM's **own phone number** and **carrier/service provider**. Supports **dual-SIM** (2 lines per phone) and **N devices** → N×lines. |
| D20 | **Manual SIM/line labeling fallback** ✅ *decided* | `SubscriptionInfo.number` is often empty (carriers don't provision it). During pairing/setup the user **labels each SIM** (own number + friendly name, e.g. "Personal · Airtel"). Auto-read when available, else manual. Needs `READ_PHONE_STATE`/`READ_PHONE_NUMBERS`. |
| D21 | **Grouping hierarchy: Device → Line → contact thread; threads are per-line** ✅ *decided* | Desktop groups by device, then SIM line (own number + carrier), then by-contact threads. **Thread identity = (deviceId, subscriptionId, contactNumber)** — a contact texting both SIMs = **two separate threads**, never merged, even in "All lines". See §7.5. |
| D22 | **Device & line registries in RTDB** ✅ *decided* | `devices/{uid}/{deviceId}` (name/platform/lastSeen) and `sms/{uid}/{deviceId}/lines/{subscriptionId}` (own-number label + carrier) so the desktop can render/filter lines without scanning messages. |
| D23 | **Inbox only** in v1 ✅ *confirmed* | Sync received messages only (`type = 1`). Threads show the incoming side; sent-message sync deferred. Also keeps F-048 (bank alerts are inbound) fully covered. |
| D24 | **Re-key = wipe + re-sync** (not escrow) ✅ *confirmed* | The device SMS store is the **source of truth**; the cloud is a derived, encrypted extension. Forgotten passphrase → set a new key → **wipe `sms/{uid}` (and device subtrees)** → devices re-sync from their inboxes under the new key. Same flow doubles as key-rotation. No recovery key needed. |
| D25 | **Mirror phone deletions (periodic reconcile)** ✅ *confirmed* | Phone is source of truth: a periodic full reconcile compares the device inbox to `sms/{uid}/{deviceId}` and **removes cloud/desktop entries no longer on the device** (Hamza replaceAll model, scoped per device). Real-time receiver handles adds; reconcile handles deletes. |
| D26 | **Cloud keeps everything (no TTL)** ✅ *confirmed* | The 90-day figure (D-history) is only the *initial* backfill depth; thereafter the cloud retains all synced (still-on-phone) messages indefinitely — the user's own quota. Deletions still propagate via D25. |
| D27 | **One shared E2E key across cloud features (F-044 + F-045)** ✅ *confirmed* | A single passphrase/key set once at pairing protects SMS and clipboard alike. Simpler UX; both live in the same user's Firebase. |
| D28 | **Wipe granularity: all / per-device / per-line** ✅ *confirmed* | Wipe everything, one device's subtree (retire an old phone), or a single SIM line. |
| D29 | **Per-line sync toggle** ✅ *confirmed* | Sync can be enabled/disabled **per SIM line** (e.g. sync Personal, exclude Work). Stored in the line registry; the excluded line's messages are never read/uploaded. |
| D30 | **New-SMS desktop notification (on by default, disableable)** ✅ *confirmed* | Desktop fires a Halo notification for each new synced SMS (reuses existing `AlertManager`/`AlertLog`). A **Settings toggle disables** it. (Category-level muting — e.g. skip OTP/Promotional — is a possible refinement.) |

## 4. User Stories

- **US-1** As a user, I connect my Firebase project on both phone and desktop so my SMS appear on my Mac.
- **US-2** As a user, I see my SMS grouped into threads by sender/number, newest first.
- **US-3** As a user, I search across all messages and filter to one number.
- **US-4** As a user, my messages are encrypted so even my Firebase stores only ciphertext.
- **US-5** As a user, re-running sync doesn't create duplicates and resumes where it left off.
- **US-6** As a user, I can disable/enable the feature and wipe synced data.
- **US-7** As a **dual-SIM** user, I see my two lines separately (each with its own number + carrier), and I can tell which SIM a message came in on.
- **US-8** As a user with **multiple phones**, I see each device's messages grouped by device, and an "All lines" view that merges everything with source badges.
- **US-9** As a user, I can **label each SIM** (own number + name like "Personal/Work") when my carrier doesn't expose the number.

## 5. Functional Requirements

**Mobile (sync source — detailed in F-049)**
- **FR-1** Request `READ_SMS` permission (Android) with clear rationale.
- **FR-0a** **Per-line sync toggle (D29):** each line in the registry has an enabled flag; disabled lines are skipped by the reader/uploader.
- **FR-0** **Register the device** in `devices/{uid}/{deviceId}` (stable install id + friendly name + platform) and **enumerate SIM lines** via `SubscriptionManager` (`READ_PHONE_STATE`/`READ_PHONE_NUMBERS`): capture `subscriptionId`, carrier, and own number **if provisioned**; otherwise prompt the user to **label each SIM** (own number + name). Write to `sms/{uid}/{deviceId}/lines/{subscriptionId}` (D19/D20/D22).
- **FR-2** Read SMS via content resolver; map to the schema, tagging each with its `subscriptionId` (SIM/line) and writing under `sms/{uid}/{deviceId}/messages/…` (D18).
- **FR-2b** **Inbox only** (`type=1`, D23). Default backfill **last 90 days**, with a control to extend older history on demand.
- **FR-2c** **Periodic reconcile (D25):** on a schedule, full-compare the device inbox to the cloud subtree and delete cloud entries absent from the device (mirrors phone deletions).
- **FR-3** Encrypt body+address; `setValue` to RTDB at `sms/{uid}/{messageId}` (overwrite dedup).
- **FR-4** Track a **high-water mark** (last synced date/id) for incremental sync.
- **FR-5** Configurable sync trigger: manual, on-open, and/or periodic (WorkManager).
- **FR-6** Respect a user allow/deny list of numbers to sync (optional).

**Desktop (console)**
- **FR-7** Read messages for the signed-in `uid` from RTDB, decrypt locally into the cache.
- **FR-8** Render **Threads** (grouped by contact number, last message + unread count) and a **Messages** pane.
- **FR-8b** **Categorize** each message via the shared `SmsClassifier` (D17); offer category filters/labels (OTP, Transactional, Promotional, …) in addition to by-contact threading.
- **FR-8c** **Group by Device → Line → contact thread** (D21): a device/line selector (e.g. "Pixel 8 · Personal · +91 98… · Airtel") scoping the thread list, plus an **"All lines"** view. **Threads are per line** — a contact who texts two SIMs yields **two separate threads** (one per line), each badged with its line; the "All lines" view lists them side by side (never merged).
- **FR-9** **Search** (full-text over decrypted cache) and **filter** by contact/date/category **and by device/line**.
- **FR-10** Live updates via RTDB `.observe` (`child_added`/`value`) listener; **polling fallback** if unavailable.
- **FR-11** Pagination for large histories (lazy-load older messages).
- **FR-12** "Wipe synced data" — **all / per-device / per-line** (D28), with confirmation.
- **FR-13** **New-SMS notification (D30):** fire a Halo alert (via `AlertManager`) on each newly-synced message; **on by default**, disableable in Settings.
- **FR-12b** **Re-key** action (D24): set a new passphrase → wipe cloud SMS → trigger re-sync from devices. Doubles as key rotation. No data loss (source is the phone).

**Config (both)**
- **FR-13** Firebase config + encryption passphrase set in Settings (per foundations).
- **FR-14** "Test connection" validates read/write before enabling.

## 6. Non-Functional Requirements

- **Privacy:** message bodies/addresses encrypted client-side (D4). Only the user's Firebase holds data.
- **Security:** RTDB rules restrict `sms/{uid}` to owner `uid`. Passphrase never leaves device; key derived via Argon2/PBKDF2.
- **Performance:** desktop handles 50k+ messages via pagination + local cache index; search stays responsive.
- **Reliability:** incremental sync resumes after interruption; idempotent upserts.
- **Config-first:** nothing works until the user attaches their Firebase (no default).

## 7. Architecture & Data Model

```
Android device                Firebase RTDB (user-owned)       macOS desktop
┌───────────────┐  encrypt    ┌──────────────────────┐ observe ┌───────────────┐
│ SmsReceiver   │────────────►│ Realtime Database    │────────►│ SMSSyncClient │
│ +SmsReader    │  setValue    │ sms/{uid}/{msgId}     │ value/  │ (decrypt+cache)│
│ +Room queue   │  (overwrite) │ + security rules      │ child   │ SMSConsoleView │
└───────────────┘             └──────────────────────┘         └───────────────┘
```

**RTDB layout** (device-namespaced — D18/D22):
```
devices/{uid}/{deviceId}                     → { name:"Pixel 8", platform:"android", lastSeen }
sms/{uid}/{deviceId}/lines/{subscriptionId}  → { label:"Personal", ownNumberEnc, carrier:"Airtel" }   (D19/D20)
sms/{uid}/{deviceId}/messages/{messageId}    → message node below  ('messageId = {smsId}_{timestamp}', unique within a device)
```

**Message node** `sms/{uid}/{deviceId}/messages/{messageId}`, `setValue` (idempotent overwrite):
```json
{
  "addressEnc": "…",        // AES-GCM ciphertext of the CONTACT number (the other party)
  "bodyEnc": "…",           // AES-GCM ciphertext
  "threadKey": "hash(deviceId | subscriptionId | normalizedContactNumber)",  // per-line thread (D21)
  "threadId": 12,           // native device thread id (D15)
  "subscriptionId": 0,      // which SIM/line on THIS device received/sent it (D19); -1 unknown
  "date": 1720000000000,
  "type": 1,                // inbox only in v1 (D23); field kept for future sent-sync
  "read": true,
  "seen": true,             // (D15)
  "serviceCenter": null,    // (D15, optional)
  "syncedAt": 1720000001000,
  "schema": 1
}
```
> **Identity axes.** A message is located by **`deviceId` → `subscriptionId` (line)
> → `threadKey` (contact)**. `subscriptionId` links to the per-device `lines`
> registry that carries the SIM's own number + carrier — so the desktop groups by
> the user's *own* lines, not just by the contact. `ownNumber` is PII → encrypted
> (or stored only as a user label).
> Only `addressEnc`/`bodyEnc` are ciphertext; structural fields (ids, timestamps,
> flags, SIM) stay plaintext so the desktop can thread/sort/paginate over its
> **local decrypted cache** without decrypting on every scroll. `threadKey` is a
> keyed hash so grouping works without exposing the number. RTDB `.indexOn`
> `date` enables `orderByChild("date")` range pulls for pagination/backfill.

Desktop maintains a **local decrypted cache** (SQLite/Core Data) for search + offline; search/filter run over that cache (D2 — RTDB has no server-side text query).

**Desktop components:** `FirebaseRTDBClient` (actor), `SMSSyncClient` (actor: observe + decrypt + local cache), `SMSConsoleViewModel` (@MainActor), `SMSConsoleView` (new `AppModule.smsConsole`).

### 7.1 Pairing & key setup (the security core)

The whole model rests on two secrets that must reach both devices: the **Firebase
config** (which project) and the **E2E passphrase** (how to decrypt). Both are
established once, on the desktop, and carried to the phone via **QR pairing**.

```
1. Desktop → "Set up cloud sync" → one-time Google login (PROVISIONING only). Halo assisted-provisions
   the user's project: RTDB + rules + an email/password AUTH USER (email = their Google email, password
   = random). Config + auth credential land in the desktop Keychain. (See firebase-setup.md §5.)
2. Desktop → sets an E2E passphrase. Key = Argon2id(passphrase, salt).  Salt stored in the user's
   RTDB at meta/{uid} (public-ish; salt is not secret). Passphrase itself never stored anywhere.
3. Desktop shows a PAIRING QR = { firebaseConfig, authEmail, authPassword, salt, checksum } — NOT the E2E passphrase.
4. Phone scans QR → configures Firebase → signs in with authEmail/authPassword (same uid) → user TYPES
   the E2E passphrase once → derives the identical key. A test record confirms it matches.
5. Both devices hold the same AES-GCM key; the QR carried the *auth* secret but never the E2E passphrase.
```

Key points (two-secret model, D11):
- **The E2E passphrase is never transmitted or stored** — only the non-secret salt (and the separate auth credential) travel in the QR. The user re-types the passphrase on the phone. Zero-knowledge for *data* even against someone who films the QR (they'd get account access → ciphertext only).
- The **auth credential** (email + random password) is a connection secret, auto-managed (Keychain + QR) so the user never manually handles a Firebase login.
- **Passphrase loss is recoverable by re-key (D24), because the phone is the source of truth.** Flow: set a new passphrase → **wipe the cloud SMS data** (`sms/{uid}` + device subtrees) → each device **re-syncs from its inbox** under the new key. The original SMS on the phone are never touched — the cloud is just a derived, encrypted extension of them. The desktop still offers optional **macOS Keychain** storage for convenience.
- **Key rotation** uses the same wipe-and-re-sync path, so there's never mixed-key ciphertext to reconcile.

### 7.2 Realtime Database security rules (deployable)

Ships in the user setup guide; scopes everything to the owner and indexes `date` for range pulls.
**The canonical, deployable copy is [`firebase-rules.json`](firebase-rules.json)** — edit that file, not this block (this block previously omitted `clipboard/{uid}`, which F-045 needs, so a project set up from it denied clipboard sync):

```json
{
  "rules": {
    "sms": {
      "$uid": {
        ".read":  "auth != null && auth.uid === $uid",
        ".write": "auth != null && auth.uid === $uid",
        "$deviceId": {
          "messages": { ".indexOn": ["date"] }
        }
      }
    },
    "devices": {
      "$uid": {
        ".read":  "auth != null && auth.uid === $uid",
        ".write": "auth != null && auth.uid === $uid"
      }
    },
    "meta": {
      "$uid": {
        ".read":  "auth != null && auth.uid === $uid",
        ".write": "auth != null && auth.uid === $uid"
      }
    },
    "clipboard": {
      "$uid": {
        ".read":  "auth != null && auth.uid === $uid",
        ".write": "auth != null && auth.uid === $uid"
      }
    }
  }
}
```
(Owner-scoped across `sms/{uid}/{deviceId}/…`, `devices/{uid}`, `meta/{uid}` and `clipboard/{uid}/…`; `date` indexed per device for range pulls.)
(Read-only desktop is enforced app-side; rules stay symmetric so the same account works if two-way is added later. A stricter variant that only allows writes bearing a "phone" custom-claim is noted as a future hardening.)

### 7.3 Realtime Database cost (user's own account)

- RTDB bills by **data downloaded + stored + simultaneous connections** (not per-doc reads like Firestore). Ciphertext-text payloads are small.
- **Default backfill = last 90 days** (D-history), extendable on demand — keeps the first-sync cost small on the user's account. The one-time backfill of a *large* history (the reference saw ~40k messages) is the main spike, so pulling older history warns + estimates first.
- Steady state is cheap: the desktop keeps a local cache and only receives `child_added` deltas via `.observe`. The cloud **keeps everything** (no TTL, D26) so storage grows over time — the user's own quota; a periodic **reconcile** (D25) also removes anything deleted on the phone.

### 7.5 Multi-device / multi-SIM grouping model

Users have **N devices**, each with **1–2 SIMs (dual-SIM)**, each SIM on **any
carrier** — so the console must group by the user's *own* lines, not only by the
contacts they talk to.

**Identity hierarchy (the grouping key):**
```
uid (the user)
└─ device            (Pixel 8, OnePlus 12, …)            ← deviceId, from devices/{uid}
   └─ line / SIM     (Personal +91 98… · Airtel,          ← subscriptionId → lines registry
                      Work +91 90… · Jio)                    (own number + carrier + label)
      └─ thread      (conversation with a contact number)  ← threadKey (hash of contact)
         └─ message
```

**Why each axis exists:**
- **Device** — namespaces `smsId` (device-local) so two phones never collide (D18); enables per-device delete-sync and "which phone" provenance.
- **Line (SIM)** — the user's *own* number + carrier for that SIM. Dual-SIM = two lines on one device; the same person can have the *same contact* messaging both lines.
- **Thread** — by-contact grouping **scoped within a line**. Thread identity is **(deviceId, subscriptionId, contactNumber)**, so the same contact on two SIMs is two distinct threads (decided: *separate*, not merged).

**Desktop UI grouping styles (D21):**
- **Sidebar / picker of lines:** each entry shows device + SIM label + own number + carrier, e.g. `Pixel 8 · Personal · +91 98xxx · Airtel`. Selecting one scopes the thread list to that line.
- **"All lines" view:** every line's threads listed together, each row badged with its source line. Threads are **still per-line** — a contact who messaged two SIMs appears as two separate rows, never merged.
- **Filters:** by device, by line/own-number, by carrier — composable with the category (§7.4) and search filters.
- **Line management:** rename a line, set/correct its own number (fallback for empty `SubscriptionInfo.number`), hide a line.

**Data sources:** the `devices/{uid}` and `sms/{uid}/{deviceId}/lines/*` registries (D22) let the desktop build the sidebar without scanning messages; message-level `subscriptionId` maps each message to its line.

### 7.4 SMS categorization (shared `SmsClassifier`, from *Hamza*)

Adopted from the Hamza reference (`~/CW/Hamza`, see F-048 §11.2). A content-first,
**first-match-wins** classifier labels every message, giving the console category
filters/labels on top of by-number threads:

```
1. OTP           — "OTP"/"verification code"/"NNNN is your …"
2. Personal      — sender is a bare phone number (7–15 digits, no letters) = a human
3. Government     — UIDAI/EPFO/NDMA/COWIN/… or "-G" sender, emergency wording
   ├─ (-P sender) — DLT promotional-only header → short-circuits to Promotional
4. Transactional — debited/credited/UPI/NEFT/IMPS or money token + verb  ← feeds F-048
5. Service        — delivered/shipped/order/booking/statement/due-date
6. Promotional    — offer/sale/discount/unsubscribe/links
7. DLT-suffix fallback — trust the registered -S/-T/-P/-G suffix
8. Uncategorized
```

- **Content signals beat the suffix** (a `-S` sender with promo copy → Promotional), except `-P` which is trusted as promo-only.
- The classifier is **one shared component** used by both the console (label/filter) and F-048 (keep only Transactional) — build once, in whichever layer both can reach (desktop Swift port and/or the mobile app).
- **DLT sender semantics** (India): `-P` promotional, `-T`/`-S` transactional/service, `-G` government; sender-core (e.g. `INDUSB` from `VM-INDUSB-S`) is reusable for per-bank filtering.
- Exact keyword lists live in the shared pattern pack [`india-bank-sms.v1.json`](pattern-packs/india-bank-sms.v1.json) (`classifier` section).

## 8. Acceptance Criteria

- With Firebase configured on both apps, SMS from the Android device appear on desktop within the chosen sync cadence.
- Threads grouped correctly; search + number filter work.
- RTDB stores only ciphertext for address/body (verified in the Firebase console).
- Re-sync creates no duplicates; resumes from high-water mark.
- Disable + wipe removes local cache and cloud docs.
- Security review passed (rules, encryption, key handling).

## 9. Open Questions & Risks

- MMS/attachments — include, or text-only v1? (default: text-only.)
- RTDB free-tier quota (download/storage) for heavy SMS users; backfill cost on the user's account.
- Key management UX: passphrase loss = unrecoverable data (acceptable? recovery hint?).
- Contact-name resolution (show names vs. numbers) — needs contacts permission too.
- iOS console-only users (no sync source) — acceptable partial experience.

## 10. Execution Plan

### Phase 0 — Spike (foundational, shared with F-045/F-049)
- Validate **firebase-ios-sdk on macOS** (Realtime Database + Auth) via SPM; sandbox/network entitlements.
- Prototype **client-side AES-GCM + Argon2** encryption helper.
- Deliverable: go/no-go on macOS Firebase; reusable `FirebaseClient` + crypto util.

### Phase 1 — Config & foundation
- Settings **Cloud (Firebase)** pane (config, Keychain storage, Test connection) — shared with F-045.
- QR pairing helper (encode/scan Firebase config).
- RTDB **security rules** + **`.indexOn` date** template documented for users.

### Phase 2 — Desktop console (read side)
- `FirebaseRTDBClient` (auth + Realtime DB), `SMSSyncClient` (observe + decrypt + local cache).
- `AppModule.smsConsole` + `SMSConsoleView` (threads/messages/search/filter, pagination).
- Snapshot-listener live updates + polling fallback; "Wipe synced data".

### Phase 3 — Mobile sync source (lands with F-049)
- Android `READ_SMS` flow, content-resolver reader, encrypt + upsert, high-water mark, periodic sync (WorkManager), number allow/deny list.

### Phase 4 — Hardening
- Load test (50k messages), pagination + search perf.
- **Security review** (rules, crypto, key handling, no PII in logs).
- Docs: user setup guide (create Firebase, deploy rules, connect both apps).

### Test plan
- Unit: messageId dedup, high-water incremental logic, encrypt/decrypt round-trip, thread grouping/number normalization.
- Integration: end-to-end Android→Firebase→desktop with a test project.
- Manual: search/filter/pagination, disable+wipe, connection failure states.

### Rough effort
Spike ~2 d · Config ~2 d · Desktop console ~4 d · Mobile sync ~3 d (within F-049) · Hardening/review ~2 d. **~13 d** excluding mobile-app shell.

---

## 11. Reference Implementation Analysis — *SMSArchiver*

Analysed `~/Github/SMSArchiver` (Kotlin/Android, `com.prasad.smsarchiver`), a
working SMS→Firebase uploader by the same author. It is the proven baseline for
the **mobile sync-source** half of F-044. Summary of what it does and how Halo
diverges.

### What SMSArchiver does (and we adopt)

| Area | SMSArchiver approach | Halo decision |
|------|---------------------|---------------|
| Capture | `SmsReceiver` (BroadcastReceiver, `SMS_RECEIVED`, priority 999) → WorkManager `SmsUploadWorker` | **Adopt** — real-time receiver → immediate worker (see cadence note below) |
| Read | `ContentResolver` on `content://sms`, projection `_id,address,body,date,type,…`, `date DESC`; `getMessagesAfter(timestamp)` | **Adopt** — same reader; incremental via high-water mark |
| Dedup | `documentId = "{smsId}_{timestamp}"`, `setValue()` overwrites | **Adopt** (D14) |
| Resilience | Room `QueuedSmsEntity` + Dao; on failure enqueue; each run **flushes queue first**, then uploads new | **Adopt** (D13) |
| Race fix | `delay(1200)` before reading (row not yet persisted when broadcast fires) | **Adopt** (D16) |
| Dual-SIM | `subscriptionId` per message | **Adopt** (D15) |
| Fields | `id, threadId, address, body, timestamp, type(1–6), read, seen, protocol, serviceCenter, subscriptionId` | **Adopt** richer schema (§7) |
| Backend | **Firebase Realtime Database**, path `users/{uid}/sms/{documentId}` (migrated from Cloud Storage JSON blobs) | **Reconsider** — see below |
| Auth | `signInAnonymously()` | **Reject for Halo** — see below |
| Encryption | none (plaintext maps) | **Improve** — Halo adds client-side E2E (D4) |
| Config | hardcoded `google-services.json` | **Improve** — Halo makes Firebase user-configurable (BYOB) |
| Scale seen | ~40,244 messages read from a real device | Confirms backfill cost concern (§7.3) — batch + cap history |

### Where Halo must improve on the reference (the console changes everything)

SMSArchiver is **write-only** (phone → cloud, no reader). Halo adds a **desktop
reader**, which forces three upgrades:

1. **Stable shared identity (D12).** Anonymous auth mints a *per-install* uid, so
   the desktop could never find the phone's data. Halo requires **email/password
   (or linked) Firebase Auth** so both devices resolve the **same `uid`**. This
   is the single most important divergence.
2. **E2E encryption (D4).** A readable cloud console of your SMS is a juicy
   target; SMSArchiver stores plaintext. Halo encrypts `address`+`body` before
   upload (structural fields stay queryable, §7).
3. **User-configurable Firebase (BYOB).** SMSArchiver ships one hardcoded
   project; Halo lets each user attach their own (foundations §1), which is the
   whole open-source privacy premise.

### Two decisions this analysis re-opens

- **RTDB vs Firestore.** The reference proved **Realtime Database** works for the
  append-heavy write path and cheap `setValue` dedup. Halo's spec chose
  **Firestore** for the *console* (richer queries, pagination, offline cache,
  snapshot listeners) — still the recommendation, but RTDB is a viable, cheaper
  fallback if Firestore-on-macOS proves heavy (validated in the Phase 0 spike).
  *The `{smsId}_{timestamp}` overwrite-dedup pattern ports to either.*
- **Cadence refinement (revisit D8).** The reference shows the real-time
  `SmsReceiver` is cheap (it only schedules a worker) and gives instant "SMS
  appears on my Mac" UX. **Proposed refinement:** combine the receiver
  (near-real-time) **with** the periodic WorkManager safety net **and** on-open —
  rather than periodic-only. This strictly improves freshness at negligible
  battery cost. *Pending your confirmation.*

### Concrete FRs added from the reference

- **FR-15** Mobile: maintain a **local Room upload queue**; on upload failure, enqueue; each sync **flushes the queue before** uploading new messages (D13).
- **FR-16** Mobile: apply a **≥1200 ms delay** after a `SMS_RECEIVED` trigger before querying the provider (D16).
- **FR-17** Mobile: capture **`subscriptionId` (SIM)**, `threadId`, full `type`, `seen`, `serviceCenter` (D15).
- **FR-18** Mobile: real-time `SmsReceiver` → immediate worker, **in addition to** periodic + on-open (proposed cadence refinement).

---

## 13. Desktop implementation blueprint

Concrete component map for the macOS side, following Halo conventions (actors for
concurrent/IO work; `@MainActor` ViewModels owned by views as `@StateObject`;
background→main via `MainActor.run`; new module in `AppModule`).

### 13.1 New module + files

```
AppModule.smsConsole            // new sidebar module (title "Messages", SF Symbol "message.fill")

Halo/Core/Cloud/                 (shared across F-044/F-045/F-048)
├─ FirebaseRTDBClient.swift      actor — runtime FirebaseApp.configure(options:), auth, .observe, read/remove
├─ FirebaseProvisioningService.swift  actor — assisted provisioning (REST, §13.4)
├─ CloudConfigStore.swift        Keychain-backed config + auth credential storage
├─ CryptoService.swift           Argon2id KDF + AES-GCM encrypt/decrypt (final class, @unchecked Sendable)
└─ CloudSetupViewModel.swift     @MainActor — wizard state (provision → passphrase → QR)

Halo/Features/SMSConsole/
├─ SMSSyncClient.swift           actor — subscribe sms/{uid}/*, decrypt, upsert cache, reconcile deletes
├─ SMSLocalCache.swift           actor — SQLite (decrypted) : messages, lines, devices; search/paginate
├─ SMSConsoleViewModel.swift     @MainActor ObservableObject — lines, threads, messages, filters
├─ SMSConsoleView.swift          line sidebar + thread list + message pane (§7.5)
├─ CloudSetupView.swift          the setup wizard (provision, passphrase, "Test connection")
└─ PairingQRView.swift           renders the pairing QR (config + auth cred + salt)

Halo/Features/Settings/
└─ CloudSettingsPane.swift       Firebase status, re-key, wipe (all/device/line), per-line toggles, notif toggle
```

### 13.2 Responsibilities

| Component | Does | Notes |
|-----------|------|-------|
| `FirebaseRTDBClient` | Configure Firebase at runtime; Email/Password sign-in; `.observe(child_added/removed)`; read/remove nodes | One instance, shared. Reused by F-045. |
| `FirebaseProvisioningService` | Google-OAuth token → create project/RTDB/rules/auth-user → return config + auth cred | §13.4. Fallback: guided wizard. |
| `CryptoService` | `key = Argon2id(passphrase, salt)`; `AES-GCM` seal/open of address+body | Salt from `meta/{uid}`; key cached in memory + optional Keychain. |
| `SMSLocalCache` | Decrypted SQLite mirror for fast search/sort/paginate + offline | Indexed by (deviceId, subscriptionId, threadKey, date). |
| `SMSSyncClient` | Merge remote adds into cache; run periodic **reconcile** to mirror deletes (D25) | Fires `AlertManager` on new msg (D30). |
| `SMSConsoleViewModel` | Expose lines (from registries), threads (per-line), messages; drive filters/search | Pure `@MainActor`. |

### 13.3 Data flow (desktop, steady state)

```
FirebaseRTDBClient.observe(sms/{uid})
   └─ child_added ─► CryptoService.decrypt ─► SMSLocalCache.upsert ─► VM publishes ─► SMSConsoleView
   └─ (timer) reconcile: diff device subtree vs cache ─► remove deletes (D25)
   └─ new message ─► AlertManager.notify (if enabled, D30)
SMSConsoleView: pick line (from devices/{uid} + lines) ─► cache query (per-line threads) ─► messages
```

### 13.4 Assisted-provisioning call sequence (`FirebaseProvisioningService`)

Runs client-side with the user's OAuth token (never leaves the machine). All calls
are REST to Google/Firebase Management APIs:

```
0. OAuth (browser, PKCE) → access token with cloud-platform scope.       [user consent, once]
1. POST cloudresourcemanager.googleapis.com/v3/projects            → create GCP project
2. POST firebase.googleapis.com/v1beta1/projects/{p}:addFirebase   → add Firebase
3. POST firebasedatabase.googleapis.com/v1beta/.../instances       → create RTDB instance → databaseURL
4. PUT  {databaseURL}/.settings/rules.json                         → deploy security rules (§7.2)
5. PATCH identitytoolkit.googleapis.com/admin/v2/.../config        → enable Email/Password provider
6. POST identitytoolkit .../accounts (or Admin)                    → create auth user (email + random pwd)
7. POST firebase.googleapis.com/.../{platform}Apps + :getConfig    → register app, pull FirebaseOptions
8. return { firebaseOptions, authEmail, authPassword } → CloudConfigStore (Keychain) → configure live app
```
On any failure → surface a clear error and offer the **guided-wizard fallback** (manual steps for the failed resource, automated rules deploy still applies).

### 13.5 Reuse / sequencing

- `Halo/Core/Cloud/*` is built **once** and shared by F-045 (clipboard) and F-048 (reads the cache).
- Build order within F-044: Cloud core + provisioning (Phase 0/1) → `SMSLocalCache` + `SMSSyncClient` → `SMSConsoleView` + grouping → Settings (re-key/wipe/toggles) → notifications.
- Existing Halo pieces reused: `AlertManager`/`AlertLog` (D30 notifications), Settings window, `AppModule` sidebar, DesignSystem components.
