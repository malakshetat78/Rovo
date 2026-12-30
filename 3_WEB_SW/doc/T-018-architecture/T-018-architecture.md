# Rovo T-018: architecture and work guide

Owner: Nourseen Tarek. Updated: 2026-12-27. Checked by reading the code of `malakshetat78/Rovo`, `main` at `3758e53`.
The numbers in the diagram are the part numbers in section 3. Its source is
[T-018-architecture.drawio](T-018-architecture.drawio).

![T-018 architecture diagram](T-018-architecture.png)

**How to review this in five minutes:** read section 1, follow the diagram, then check the Status and Proof columns in
section 3. The diagram shows the target. Section 3 says what exists today.

## 1. What T-018 delivers

A car hits a pothole or speed bump. The ECU detects it, and the report reaches the backend through the phone without
being lost. The trust engine decides if it is real, and the next driver on that road is warned.

- **In scope:** hazard reports, beacons, the trust decision, alerts, and the tests that prove the chain.
- **Out of scope:** AI on the camera photos, BLE pairing and the rest of security (T-020 / T-021), app redesign, the road
  map with existing bump data, spoken alerts.
- **Decision A1 (team, 2026-11-29):** the phone app is the only gateway. The ECU's Wi-Fi stays off.

## 2. The three flows

### F1. Hazard report (red)

1. The detector (3) finds a jolt and classifies it, when the speed is 8 km/h or more and GNSS time is valid.
2. The ECU builds event v2 and signs it once (4). These bytes never change again.
3. The report store (7) saves it in flash before it is sent.
4. The BLE sender (9) sends it. The phone saves it (10, 11), then sends the ACK. Only then does the ECU delete it.
5. The uploader (12) sends the same bytes to `POST /reports` (14). The backend checks and stores them, then answers.
6. The trust engine (17) uses the report in its next run, within about a minute.

### F2. Beacon (blue)

1. The beacon builder (5) makes one point for each GNSS second with a valid position. A car standing still
   makes none.
2. Ten points form one signed batch, kept in the beacon ring (8).
3. Batches within 10 s of a report are also saved in flash next to it. The later ones are added when they exist: the
   report never waits for them.
4. Batches use the same BLE path, ACK and upload as reports, after them, and go to `POST /beacons/device` (15).

**Why beacons are needed:** the engine multiplies a report's consistency by 0.6 if the car has no beacon within 5 s of
it. Beacons also show that a car drove over a place and felt nothing.

### F3. Alert (green)

1. During a trip the poller (19) asks `POST /hazards/ahead` (18) every 5 s, or every 100 m if that comes first.
2. The backend returns published hazards on the same road and direction, and says whether to alert now.
3. The phone alerts with screen, sound and vibration (20), and the backend remembers who was warned.
4. The car's own detection is also shown at once, even with no internet.

## 3. Parts: what, why, status and proof

Status words:

- **Done:** on `main`, with a test that covers it.
- **Partial:** on `main`, but something T-018 needs is missing.
- **Branch:** the code exists but is not on `main`.
- **To build:** no code yet.

Paths are short: `ECU` = `1_XAIO_SW/code`, `APP` = `2_FLUTTER_SW/code/lib`, `WEB` = `3_WEB_SW/code`.

| # | Part | Why it exists | Code | Status | Proof, or what is missing |
|---|---|---|---|---|---|
| 1 | IMU | Feels the jolt | `ECU/components/icvsp_imu` | Done | T-010 on the board |
| 2 | GNSS | Time, place and speed | `ECU/components/icvsp_gnss` | Done | T-014 on the board |
| 3 | Detector + fusion | Decides pothole or speed bump | `ECU/components/icvsp_core` | Partial | Limits come from simulated drives. No road test yet |
| 4 | Hazard report | One signed, fixed message | `ECU/components/icvsp_core/device.cpp`, `signer.cpp` | Done | T-016 TC-BLE-10: 7 of 7 signed test reports |
| 5 | Beacon builder | Shows where the car was | `ECU/components/icvsp_core/beacon_builder.cpp` | Partial | `test_beacons`, and the backend accepts its batches. Switched off until the app accepts them. Not run on the board |
| 6 | Device identity | Signs reports and beacons | `nvs` partition | Done | Used in TC-BLE-10 |
| 7 | Report store | A power cut must not lose reports | `ECU/components/icvsp_board/report_store.cpp`, `ECU/main/nvs_report_flash.cpp` | Partial | `test_report_store` on the laptop. Based on the NVS queue in `feat/ble-durable-nvs-queue`. Missing: a run on the board (TC-ECU-11 to 13) |
| 8 | Beacon ring | Holds beacons while the phone is away | `ECU/components/icvsp_board/beacon_ring.cpp` | Partial | `test_phone_outbox`. One hour of driving, in RAM. Not run on the board |
| 9 | BLE sender | Delivers one message at a time | `ECU/components/icvsp_ble/ble_test.cpp` | Partial | Reports pass T-016. A report the phone refuses is set aside and tried again later. Beacons go after reports (`test_phone_outbox`). Not run on the board |
| 10 | BLE receiver | Saves, then sends the ACK | `shahesta/t018-app-ble` | Branch | #48, with unit tests. The version before it passed T-016 run 2. Missing: beacon batches |
| 11 | Phone store | Keeps data when there is no internet | `APP/services/report_queue.dart` | Partial | Section 5, rules 3 and 4. Missing: beacon batches |
| 12 | Uploader | Sends the same bytes, with retry | `APP/services/report_uploader.dart` | Partial | `report_upload_test.dart`. Missing: beacon batches |
| 13 | Background service | Android stops the app when the screen is off | none | To build | Needs Bluetooth and foreground-service permissions. Step 7 |
| 14 | `POST /reports` | Checks and stores a report | `WEB/backend_sw/icvsp_backend/service.py` | Done | `test_backend.py`, `test_postgres.py` |
| 15 | `POST /beacons/device` | Checks and stores a signed batch | `WEB/backend_sw/icvsp_backend/service.py` | Done | `test_backend.py`, `test_postgres.py`. `POST /beacons` still takes unsigned phone positions |
| 16 | Database | Reports, beacons, hazards, devices, who was warned | `WEB/database/supabase` | Done | No new table is needed |
| 17 | Trust engine | One report must not warn everyone | `WEB/engine/icvsp` | Done | Engine tests, including the two rules in section 6 |
| 18 | `POST /hazards/ahead` | Warns only the drivers concerned | `WEB/backend_sw/icvsp_backend/ahead.py` | Done | `test_backend.py` |
| 19 | Poller | Asks for hazards during a trip | `APP/services/hazard_alert_service.dart` | Partial | `hazard_alert_service_test.dart` exists, but CI does not run it. Step 2 |
| 20 | Alert | Reaches the driver | `APP/screens/alert_screen.dart` | Partial | `alert_screen_test.dart`. Missing: the car's own detection, which arrives with part 10 |

**Checked on 2026-12-27:** the last CI run on `main` (`3758e53`) passed, and the 54 engine tests passed again in a
local run. CI covers the engine, the backend and the firmware logic. **CI does not run the app's
tests**, and they were not run for this review, so part 19 is not Done yet.

**The largest unproven point:** all ECU parts run together in one firmware that has never run on the board. Its 15
test cases (TC-ECU-01 to 15) are still "not run".

## 4. Messages

| Message | Format | Signed text starts with | Status |
|---|---|---|---|
| Hazard report | `{"event":{…},"sender","msg_id","utc_ms","signature"}` | `ICVSP-v1` | Exists, does not change |
| Beacon batch | `{"beacons":{"schema_version","device_id","boot_id","batch_seq","points":[…]},"sender","msg_id","utc_ms","signature"}` | `ICVSP-beacon-v1` | Backend and device done, switched off on the device until the app accepts it |

- A point is `[utc_ms, lat, lon, speed_mps, heading_deg, detector_on]`.
- `detector_on` is true only when the IMU is healthy and calibrated, GNSS time is valid, the speed is 8 km/h or more and
  the position is good to 12 m. It must hold for the whole time since the point before, because the engine reads two
  neighbouring "on" points as a silent pass.
- `msg_id` of a batch is `<device_id>-<boot_id>-b<batch_seq>`.
- The first JSON key tells the phone which message it received.
- The different signed prefix means a beacon can never pass as a report.
- **Limits:** a report is under 1,100 characters on the ECU, and the phone receiver and backend accept 2,048 bytes.

| Backend answer | Meaning | The phone then |
|---|---|---|
| 201 accepted or duplicate | It is stored | Marks it sent |
| 400, 401, 403, 409, 413, 422 | Refused, and a retry would get the same answer | Marks it rejected, with the reason |
| Anything else, or no answer | Temporary problem | Keeps it and retries: 2 s, doubling up to 5 min |

## 5. Rules that keep data safe

1. **Delete only after the next step confirms it saved the data.** The exceptions are expired and overwritten data
   (rules 6 and 7), and both are counted.
2. Reports go before beacons.
3. **Phone store full:** the phone sends no ACK, so the ECU keeps the report. The queue on `main` deletes an older report
   instead, after the ECU has already deleted its own copy. The branch version is correct.
4. **Bad message** (unreadable, or the same ID with different content): the phone saves it as rejected and **does** send
   the ACK. Without this, one bad message blocks every report behind it. Neither version does this today.
5. **No ACK:** 3 tries, then again every 30 s and after every reconnect. Today the ECU stops until the next reconnect.
6. **Expiry on the ECU and phone:** pothole 47 h, speed bump 13 days, just inside the backend limits of 48 h and 14
   days. Beacon batches on the phone: 13 days.
7. **Full on the ECU:** the ring overwrites the oldest batch. The report store holds 128 reports
   and drops the oldest speed bump first: a pothole is more dangerous, and a speed bump is easy to find again.
8. **One beacon source per car:** the app stops sending its own GPS positions when the car has an ECU.

## 6. Trust engine: two rules to add

**Problem.** A driver who steers around a pothole feels nothing, and the engine counts that as "no pothole here". The
phone always sends `detector_on = false`, so this is hidden today. ECU beacons will expose it.

Simulated with the current engine: three trusted cars report a pothole.

| Cars that avoid it | Result |
|---|---|
| 0 | CONFIRMED |
| 1 or 2 | CORROBORATED |
| 3 | SUPPRESSED (no warning) |

| Rule | Detail |
|---|---|
| **R1. Warned drivers** (potholes only) | If the backend has ever warned a driver about this pothole, a silent pass by that driver's devices counts at 25 % and costs no reputation. It uses `alert_deliveries` and `user_devices`, so no database change is needed |
| **R2. GNSS gap** | Two points more than 3 s apart do not count as a pass. 3 s is a starting value, set by the test |

- **Why "ever warned" and not "warned just before":** the table keeps only the last warning per driver. A later warning
  would erase the earlier one, and an old pass would count again. A pass that was counted before the first warning
  keeps its full weight, so our own warnings never strengthen a pothole.
- **Why 25 % and not 0 %:** simulated with 30 cars passing after three trusted reports, one every 5 minutes, all warned
  by the app, 70 % of warned drivers steering around the hole:

  | Weight of a warned driver's silent pass | Cars warned, real pothole | Cars warned, false report |
  |---|---|---|
  | 100 % (before) | 52 % | 10 % |
  | **25 %** | **98 %** | **34 %** |
  | 0 % | 100 % | 100 % |

- **Why not ignore all silent passes:** missed potholes fell from 44.6 % to 9.1 %, but wrong warnings rose from 0 % to
  30.6 %. This was simulated, 1,000 runs per setting, assuming that 20 % of cars are attackers with new identities and
  that 30 % of drivers avoid the hole.
- **Known limits:** a driver who avoids the hole without our warning still counts against it. A false or repaired
  pothole keeps its warning for longer, because warned drivers count less.
- **Status:** R1 and R2 have unit tests and simulated results, not road results. Each has its own pull request. They must
  be on the server before ECU beacons are switched on.

## 7. Work order

Each step is one branch and one pull request, reviewed by the owner of that code.

| Step | Work | Parts | Needs hardware | Finished when |
|---|---|---|---|---|
| 1 | Agree this document and the message formats | all | No | The ECU, app and backend owners approve sections 4 and 5 |
| 2 | Add the app tests to CI. Move the BLE receiver to the current app, with rules 3 and 4 | 10, 11, 19, 20 | Board and phone, at the end | App tests pass in CI, then a signed test report reaches the backend from the board |
| 3 | Trust engine rules R1 and R2 | 17 | No | All old tests pass, and the before and after simulation is attached |
| 4 | Report store in flash, retry and expiry | 7, 9 | Board, at the end | 5 waiting reports survive a power cut and arrive once |
| 5 | Beacons: format, builder, ring, endpoint | 5, 8, 9, 11, 12, 15 | Board, at the end | A changed, old or repeated batch gets the right answer. Every report has a beacon within 5 s |
| 6 | Run the all-in-one firmware | 1 to 9 | Board and a drive | TC-ECU-01 to 08 and 10 to 15 have results (09 needs Wi-Fi, which is off) |
| 7 | Background service | 13 | Phone | Reports arrive with the screen off for 30 minutes |
| 8 | End-to-end test | all | Two boards and a drive | Section 8 has a result for every check |

Step 6 can start as soon as the board is free. Steps 2 and 3 do not depend on each other.

## 8. Final checks

| # | Check | Plan item | Result |
|---|---|---|---|
| E1 | A report from the board is stored in the backend | F-02, F-05, F-06 | Not run |
| E2 | Phone offline: data waits, then uploads | F-10 | Not run |
| E3 | Phone away for 1 h: every report arrives once | F-07, F-10 | Not run |
| E4 | ECU power cut with 5 waiting reports: all 5 arrive | F-10 | Not run |
| E5 | An expired report is dropped and counted | F-08 | Not run |
| E6 | Every report has a beacon of the same car within 5 s | F-01, F-11 | Not run |
| E7 | A changed or repeated beacon batch gets the documented answer | F-04, F-07, F-16 | Not run |
| E8 | Warned drivers who avoid a real pothole do not remove it | F-11, F-12 | Not run |
| E9 | The next driver is alerted, and a driver in the other direction is not | F-13, F-14 | Not run |

Every result must say **physical** or **simulated** and give the commit it ran on (F-17).

E9 needs at least two trusted devices, in different cars or at different times: one device alone never causes a warning.
At least one of the reports must be of medium severity or higher.

## 9. Why this design

| Choice | Rejected option | Reason |
|---|---|---|
| Phone as the only gateway | ECU over Wi-Fi or 4G | Team decision A1. The board has no 4G |
| Beacons from the ECU | Phone GPS | Only the ECU knows if its detector was working |
| Beacons signed by the device | Existing `POST /beacons` | The backend can check that they come from the ECU and were not changed |
| Ten points in a batch | One message per second | One signature and one ACK for every 10 s |
| Reports in flash, beacons in RAM | Everything in flash | Reports are rare and must not be lost. Beacons come every second and would wear the flash |
| The same BLE channel for both | A second channel | No change to the transfer rules already tested in T-016 |

## 10. Open points

| # | Point | Who decides | Recommendation |
|---|---|---|---|
| O1 | The task text and F-03 still ask for direct ECU-to-backend HTTPS | Task owner | Change them to the phone gateway, or T-018 fails F-03 on paper |
| O2 | Who moves the BLE receiver to `main` | App owner | Ask before step 2, so two people do not do the same work |
| O3 | Any nearby phone can connect and send an ACK, and the ECU then deletes the report | T-020 owner | Must be closed before road tests |
| O4 | The flash size (8 MB) is configured, not measured | T-018 | Measure it before step 4 |
| O5 | The alert needs the app open on the screen | T-018 | Accept it for T-018 and write it in the user guide |

## 11. Keeping this guide true

- Each pull request updates the Status and Proof cells of its parts.
- **Done** needs a test or a run that anyone can open. "It worked for me" is not proof.
- If the code has to differ from the design, change this document in the same pull request and say why.

| Date | Change |
|---|---|
| 2026-12-27 | Report store: 128 reports, and the oldest speed bump is dropped first. A pass before the first warning keeps its full weight |
| 2026-11-29 | First version |
| 2026-12-27 | R1 changed after simulation: a warned driver's silent pass counts at 25 %, not 0 % |
| 2026-12-27 | Later-phase items removed. Status and proof added for each part. Rules added for bad messages, a full phone store, stalled sending and warned drivers |
