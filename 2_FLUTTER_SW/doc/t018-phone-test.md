# T-018: app test on a real phone (not run with the ECU yet)

Covers the Bluetooth link, the warnings and the work with the screen off. The ECU cases are in
[ECU-all-in-one-test-cases.md](../../5_TESTING/doc/ecu_all_in_one/ECU-all-in-one-test-cases.md).

## Setup

- An Android phone and the ECU flashed with the production build (`python build.py prod`).
- The app, built in `2_FLUTTER_SW/code`. Get the three values from the team; never commit them:

  ```
  flutter build apk --debug --dart-define=API_BASE_URL=... --dart-define=SUPABASE_URL=... --dart-define=SUPABASE_PUBLISHABLE_KEY=...
  ```

- Sign in, then open **My devices** and press **Connect car device**. Accept the Bluetooth permission.
- Write down the phone model, the Android version and the commit. Do not save coordinates.

## Test cases

| ID | Test | Steps | Expected | Result |
|---|---|---|---|---|
| TC-APP-01 | First connection | Fresh install, press Connect, accept the permission | The app stays open and says `Connected to your car device`. The notification `ROVO is running` appears | not run |
| TC-APP-02 | Permission refused | Fresh install, press Connect, refuse the permission | The app stays open, says `ROVO needs your permission.`, shows **Open settings**, and does not ask again by itself | partly run, see below |
| TC-APP-03 | Link comes back | Unplug the ECU for 1 min, plug it in, do not touch the phone | Connected again by itself. The app waits at most 30 s between two attempts | not run |
| TC-APP-04 | Only the same ECU | With two ECUs: connect to one, switch it off, leave the other on | The app keeps searching and does not connect to the other one | not run |
| TC-APP-05 | App restart | Connect, close the app, open it | It connects to the same ECU by itself | not run |
| TC-APP-06 | Disconnect | Press **Disconnect**, wait 1 min, restart the app | It stays disconnected and the notification is gone | not run |
| TC-APP-07 | Warning, screen on | New report from the ECU | Warning screen and sound | not run |
| TC-APP-08 | Warning, screen off | Lock the phone, new report from the ECU | Sound only. No old warning screen appears after unlocking | not run |
| TC-APP-09 | Screen off for 30 min | Connect, start a trip, lock the phone for 30 min, reports arriving meanwhile | Still connected, and the backend has every report once | not run |
| TC-APP-10 | No Internet | Flight mode with Bluetooth on, receive reports, then go online | The reports wait on the phone, then upload once | not run |
| TC-APP-11 | Road alert sound | During a trip, a confirmed hazard ahead | Alert screen and sound, also with the screen off | not run |
| TC-APP-12 | Beacon batches | ECU built with `ICVSP_ECU_BEACONS` on, drive with a trip started | The trip card says `Your car device shares your position.` The backend answers 201 | not run |

## First run without the ECU, 2026-12-29

Realme RMX3630, Android 13, debug build:

- The app opens, and a new account can be created.
- With the permission given, the app searches, says that no device was found and tries again. The notification appears.
- TC-APP-02: with the permission refused, the app stays open, and **Open settings** opens the phone settings.
  Not checked: a fresh install, and that the app does not ask again.

The connection, the warnings, the sound and the work with the screen off were not tested.

## Known limits

- Swiping the app away stops the link. The ECU then keeps its reports until the app is opened.
- iOS has no such service here: the app works only while it is open.
- Any nearby phone can still connect to the ECU (open point O3 of the
  [architecture](../../3_WEB_SW/doc/T-018-architecture/T-018-architecture.md)).
