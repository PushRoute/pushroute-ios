# Widgets that the backend has drawn again

A silent message may say that the widgets of the app are to be drawn again, now, because what they show has changed. The widget then
gets its content from where it always does. The message brings none, and nothing shows.

## What it does

- **iOS 26 and later**: Apple has pushes for widgets, with a token of their own. The platform sends one, and the system draws the widgets
  again. Neither the app nor the SDK runs.
- **iOS 18 and later**: the same for a control in Control Center, with a token for each one placed.
- **Before iOS 26**: the platform sends a silent message with `push.refresh`, the app wakes, and the SDK calls
  `WidgetCenter.reloadAllTimelines()` and, from iOS 18 on, `ControlCenter.reloadAllControls()`. It does not go to `onSilent`: on iOS 26
  the app would not hear of it, and an app that counted on it would stop working there.

## What the SDK tells the platform

`PUT device/widgets`, always the whole of it: `{"widgets": true, "token": "…", "controls": ["…"]}`. `widgets` says that there is one of
the app on the phone; not which, nor what it shows. Up to 16 controls.

It is read from the system at launch and when the app comes to the front, and told when it is not what was told last, when the device
registers again, and once a week: the platform forgets a token that Apple calls dead. **An app with no extension of widgets asks the
system nothing, and one whose widgets nobody placed makes no call.**

## What is kept

In the app's preferences, under `pushroute.sdk.widgets`: what was told, when, and of which device. `Push.eraseData()` deletes it.

## No public API

The app adds `.pushHandler(...)` to the configuration of its widget, which Apple asks for and which no library can do from outside.
The handler may be empty: the app itself reads the token, with `WidgetCenter.currentPushInfo` and `ControlCenter.currentControls()`.

## An app built with Xcode 16

It has all but the token of the widgets, which is in the SDK of iOS from Xcode 26 on, as `WidgetPushHandler` is. On iOS 26 its widgets
are drawn again as before iOS 26: the message wakes the app, which needs "Remote notifications". The controls are as with Xcode 26.

## An old app, and an old server

- An app with an earlier version tells nothing of its widgets, and the platform sends it nothing of this.
- A platform that does not know the call answers 404. The SDK logs it, and tries again a day later.

## Known gaps

- When the system does not say which controls there are, the platform goes on with those it was told, until the next time.
- A widget placed or taken away is told the next time the app is opened.
- The system decides when a widget is drawn, and gives each one some tens of times a day.
- One widget of many cannot be chosen: all are drawn again.
