<p align="center"><img src="screenshots/icon.png" width="96" alt="Moth app icon"></p>

<h1 align="center">Moth — Light Your Life</h1>

<p align="center">
Like Whoop or Oura, but for your phone: one daily score for how you use your screen, and locks that make scrolling cost something.<br>
<a href="https://apps.apple.com/app/id6800103620">App Store</a> · <a href="https://mothflame.app">mothflame.app</a> · <a href="#demo">Demo video</a>
</p>

---

## What it is

Moth turns Apple Screen Time into **one number a day, the Focus Score**, and a set of locks you choose yourself. You put your scroll apps in a daily allowance; Moth prices the time at your own hourly rate, guards a streak, and locks the apps when the allowance runs out. A short "pause page" asks whether you really meant to open Instagram before it lets you in.

The score has five weighted parts (Scroll Control, Habits, Balance, Body, Progress) built from Screen Time, Apple Health (sleep, steps, the Move ring) and your own goals. Each day is sealed at midnight and never re-scored, the way a recovery score works.

Around that sit friends and a leaderboard, group challenges, badges, weekly/monthly/yearly reviews written as short stories, home-screen widgets and a Dynamic Island timer.

## Why I built it

I wanted something that treats screen time the way Whoop treats recovery: one honest number, measured for you, with a reason to protect it. The Screen Time tools on the iPhone show you a graph and let you snooze the limit. I wanted the limit to cost something, and to see the progress add up over weeks.

## Status

**Live on the App Store with early users and being commercialized** (free core, Pro subscription at $9.99/month or $59.99/year, web checkout through Stripe). English, German, French, Spanish and Italian.

The source is private. **I'm happy to walk you through the real code on a screen share.**

| | |
|---|---|
| Built | Solo, August 2026 to now, ~1,250 commits |
| iOS | ~86k lines of Swift across the app and 6 extensions |
| Backend | ~16k lines of Node.js |
| Tests | ~2,400 iOS unit tests, plus end-to-end server tests against a real Postgres |

## Screenshots

<p>
<img src="screenshots/1-dashboard.jpg" width="200" alt="Dashboard with the Focus Score">
<img src="screenshots/2-pause-screen.jpg" width="200" alt="Pause page before opening a locked app">
<img src="screenshots/3-focus-score.jpg" width="200" alt="Focus Score detail">
</p>
<p>
<img src="screenshots/6-history.jpg" width="200" alt="History chart">
<img src="screenshots/5-friends.jpg" width="200" alt="Friends and leaderboard">
<img src="screenshots/8-review-story.jpg" width="200" alt="Weekly review story">
</p>

<sub>Dashboard · Pause page · Focus Score · History · Friends leaderboard · Weekly review. Screenshots use demo data.</sub>

## Demo

<a id="demo"></a>
**[▶ 2-minute walkthrough on Loom](LOOM_LINK_HERE)**

## Tech stack

| Layer | What |
|---|---|
| iOS app | Swift, SwiftUI, Swift Concurrency, iOS 17+ (direct Screen Time data API on iOS 26.4+) |
| Screen Time | FamilyControls, DeviceActivity (monitor + report extensions), ManagedSettings (shields) |
| Other Apple frameworks | WidgetKit, ActivityKit (Live Activities / Dynamic Island), HealthKit, App Intents (Shortcuts, Control Center, Focus filters), StoreKit 2, Sign in with Apple, APNs, MetricKit, BackgroundTasks |
| Backend | Node.js + Express on Vercel (serverless), PostgreSQL on Neon, schema that migrates itself at boot |
| Web | Server-rendered website, account pages and an admin portal (analytics, challenges, crash reports, testers) |
| Payments | StoreKit 2 + App Store Server Notifications v2 in the app, Stripe on the web |
| Tooling | XcodeGen, App Store Connect API scripts for upload/listing/submission, a launchd job that publishes ad-hoc builds to testers |

## Architecture

```mermaid
flowchart LR
    subgraph Phone["iPhone"]
        direction TB
        ST["Apple Screen Time<br/>(DeviceActivity)"]
        HK["Apple Health<br/>(sleep, steps, Move ring)"]
        MON["Monitor extension<br/>threshold events → usage ledgers"]
        SH["Shield extensions<br/>pause pages + locks"]
        APP["SwiftUI app<br/>Focus Score engine"]
        W["Widgets ·<br/>Live Activity"]
        ST --> MON
        MON -- "App Group store" --> APP
        HK --> APP
        APP --> SH
        APP --> W
    end

    subgraph Cloud["Backend (Vercel + Postgres)"]
        direction TB
        API["Express API<br/>auth · sync · scores"]
        DB[("Postgres")]
        AN["Analytics, feature use,<br/>crash reports"]
        API --> DB --> AN
    end

    subgraph Out["Dashboards"]
        direction TB
        WEB["Website account<br/>+ history"]
        ADM["Admin portal"]
        PUSH["Push: challenges,<br/>friends, island timer"]
    end

    APP -- "sealed days, buckets,<br/>goals (HTTPS + JWT)" --> API
    AN --> ADM
    DB --> WEB
    API --> PUSH --> Phone
```

The app is seven processes sharing one `Shared/` module: the app, a background monitor, a report extension, two shield extensions, the widgets and a Control Center control. iOS runs each in its own sandbox with tight memory limits, so they talk through an App Group store, and the shared code makes sure every process computes money, time and lock state the same way.

## Three problems worth talking about

### 1. Building a score when Apple won't give you the data

Apple only lets an app *read* exact per-app usage on EU accounts. Everywhere else, the usage stays inside a sandboxed report extension that can draw on screen but can't send anything out, not even to the app's own widgets.

So outside the EU I rebuilt usage from the one signal that does leave the sandbox: **threshold events**. The monitor arms around 2,000 "you've reached N minutes" events per day (one-minute steps on the scroll apps, ladders per app) and records each one as a *floor*: a lower bound that is guaranteed true. The score, the streak, the widgets and the account history are all built on those floors. Where the exact number matters for display, the app hands the drawing to Apple's report extension and overlays its own buttons on top.

That split, "full data" vs "proof by floors", runs through the whole design, and I measured Apple's undocumented limits (events per activity, activities per app, delivery delay) with probe builds on real phones before committing to it.

### 2. Not trusting the operating system's events

On one test phone iOS delivered **275 threshold events within one minute**, every step of the day at once, after six real minutes of use. Before the fix, that one burst locked the apps, recorded four hours of scrolling, and broke a user's streak.

I treat every event as a claim that needs a witness: an aggregate claim must fit the day's age and the per-app floors (which are tracked on a separate activity) before it counts. Suspicious marks wait 60 seconds in quarantine, clock jumps are guarded, and every rejection is logged so a bad day can be found and repaired from the device's own log. A broken streak can also be sent for review and restored from the admin portal.

### 3. A lock screen that showed the wrong page

When a lock lands on an app that's *already open*, iOS doesn't ask for a new pause page. It re-shows the last page it drew (an Apple bug open since 2022). Users finishing a timed visit saw the red "go ahead" page instead of the black "time's up" one.

Two fixes based on store tricks failed on real phones, and the phone's own logs showed why. The fix that held asks iOS to redraw the page first (`.defer`), opens the app behind the fresh black page, and only then lifts the lock, so the page that comes back later is always the right one. I checked it against logs from real phones before it shipped.

### Smaller ones

- **Async reads that can't overlap.** Two Screen Time streams read at the same time sometimes come back empty, and an empty read used to overwrite real history. A small FIFO gate now serializes every read and handles cancellation ([sample below](samples/ios/AsyncSerialGate.swift)).
- **Surviving a database outage.** When the hosted database went down, Live Activities stopped starting. Now the server hands each phone a sealed, encrypted key, so the timer works even when the database doesn't answer.
- **Sealed, frozen history.** A day's score and every part of it is final after midnight, and the server and the phone agree on it, so reinstalling the app never changes or loses your past.

## Code samples

A few small, non-core files to show how I write code. They're copied as they are from the app.

| File | What it shows |
|---|---|
| [`samples/ios/AsyncSerialGate.swift`](samples/ios/AsyncSerialGate.swift) | A FIFO async lock with cancellation, built on checked continuations |
| [`samples/ios/AsyncSerialGateTests.swift`](samples/ios/AsyncSerialGateTests.swift) | Its tests: ordering, cancellation and release on throw |
| [`samples/ios/EvenTabBar.swift`](samples/ios/EvenTabBar.swift) | A SwiftUI component: a custom Liquid Glass tab bar with a fallback before iOS 26 |
| [`samples/server/rateLimit.js`](samples/server/rateLimit.js) | Express middleware for rate limiting on serverless hosting |

## How I work

- **Measure the platform before building on it.** Probe builds on real phones settled questions the docs didn't answer.
- **Tests sit beside features.** Every feature folder has its tests, and a test fails the build if a file is filed in the wrong place.
- **Ship often, behind real tester feedback.** TestFlight plus an ad-hoc install link that updates itself. More than 130 builds so far.
- **Track what's used.** Every screen and button reports a feature event to the admin portal, so I can decide what to build next from real use.

---

<p align="center"><b>Want to see the real code?</b> I'm happy to do a 15-minute screen share and walk through any part of it.</p>
