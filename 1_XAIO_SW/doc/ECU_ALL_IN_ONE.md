# All-in-one ECU firmware (NOT YET TESTED ON THE BOARD)

One firmware where every part of the ECU runs at the same time: IMU, GNSS, camera, BLE to the phone and, if set
up, Wi-Fi to the backend. It is the **production** build (`python build.py prod`; in VS Code "PRODUCTION: ..."), and the **development** build (`python build.py dev`) is the same firmware with debug checks.
Main file: `1_XAIO_SW/code/main/ecu_main.cpp`.

**Status:** every pull request that changes the firmware compiles it with ESP-IDF v5.5.6 (`firmware-build` on GitHub).
It has **not been run on the board yet**. Each part was tested alone (T-010, T-012, T-014, T-016); running them
together is what the test cases in
[5_TESTING/doc/ecu_all_in_one](../../5_TESTING/doc/ecu_all_in_one/ECU-all-in-one-test-cases.md) must show.

## How the parts work together

```
L76K GNSS (UART, D6/D7) --NMEA--> parser: UTC time, position, speed --\
MPU6050 IMU (I2C, D4/D5) --100 Hz--------------------------------------> EcuApp -> detect pothole/speed bump
                                                                            -> add place and time -> sign (Ed25519)
                                                     signed report --+--> flash store -> BLE -> phone app (ACK)
                                                                     +--> Wi-Fi -> backend POST /reports (HTTPS)
OV3660 camera: one photo every 5 s, checked as a JPEG (runs alongside; no hazard detection from photos yet)
```

| Task | Core | What |
|---|---|---|
| ecu_app | 1 | every 5 ms: GNSS bytes, IMU sample (100 Hz, only new ones), detection, signing, status line every 5 s |
| store | 0 | saves each signed report in flash, removes expired ones, retries failed flash writes |
| BLE (NimBLE) | 1 | phone link, same GATT service and ACK rules as T-016 |
| delivery | 0 | only with a Wi-Fi name in `sdkconfig.local`: Wi-Fi link and upload, oldest report first |
| camera | 0 | one QVGA photo every 5 s (`ICVSP_ECU_CAMERA_PERIOD_MS`), restart after 3 bad photos |

## Rules it follows

- **Nothing is simulated.** Time and position come only from GNSS. Until the L76K gives a UTC time, no report is
  made (status `app=waiting-for-gnss-time`). The pothole detector ignores jolts below **8 km/h** (GNSS speed), so
  **reports need a real drive**; tapping the board on a desk does not make one.
- **Coordinates are never printed** (the status line shows only `fix=yes/no`).
- The same signed report goes to the phone and to the backend, byte for byte.
- The system clock is set from GNSS before any HTTPS upload (the certificate dates need a real clock).
- After the IMU is lost or has a gap over 100 ms, the detector starts again, so old and new samples are not mixed.
- The key, IMU calibration and boot counter are read from NVS, which is never erased. The IMU calibration made
  with the T-010 firmware (type C there) is used here.
- **A report for the phone is saved in flash first and deleted only after the phone's ACK** (128 reports, partition
  `reports`). After a restart the waiting reports are sent again. If the power goes just after an ACK, one report is
  sent twice, and the backend answers `duplicate`.
- A report the phone does not acknowledge is tried 3 times, then set aside so the reports behind it can go. It stays in
  flash. When no other report is waiting, one such report is tried again about every 30 s.
- Reports the backend would refuse as too old are deleted and counted: potholes after 47 hours, others after 13
  days. When the store is full, the oldest speed bump goes first: potholes are more dangerous.
- **Beacons** (`ICVSP_ECU_BEACONS`, off by default): one signed position a second while the car moves, ten in a batch, to
  the phone only. They wait in RAM (one hour of driving, then the oldest is overwritten) and go after every report.
  `detector_on` is true only if the detector worked during the whole time since the point before.

## The status line (every 5 s)

```
ECU t=..s | IMU ok 100/s used=../s gaps=.. clipped=.. lost=.. | GNSS bytes=.. sentences=.. sats=.. quality=..
fix=yes/no time=yes/no speed=..km/h | app=running | CAM ok=.. fail=.. restarts=.. | BLE subscribed acked=..
| STORE waiting=.. unsaved=.. expired=.. dropped=.. missed=.. flash_errors=..
| BEACONS waiting=.. dropped=.. | WIFI online stored=.. ... | signed=.. | RAM internal=.. min=.. block=.. psram=..
| stack app=.. store=.. cam=.. net=.. | worst_loop=..us
```

`IMU 100/s` with `gaps` staying low shows the IMU keeps its rate while everything else runs. `RAM min` must stay
well above 0 and `stack` values above ~500 bytes. `STORE unsaved`, `missed` and `flash_errors` should stay 0.

## Settings

- IMU mounting (menuconfig, **All-in-one ECU: how the IMU sits in the car**): flat with the sensor's X arrow
  forward (default) or Y arrow forward.
- Camera period: **All-in-one ECU: milliseconds between camera photos**.
- Beacons: **All-in-one ECU: send the car's signed positions (beacons) to the phone**. Turn it on only with an app that
  accepts beacon batches: without its ACK, every try can delay the next report by a few seconds.
- Wi-Fi: `sdkconfig.local` (copy `sdkconfig.local.example`). Empty Wi-Fi name: phone only.

## Known limits

- No hazard detection from the camera on the chip yet (needs the AI model on the ESP32-S3).
- The flash store has laptop tests only. A real power cut and the effect of flash writes on the IMU rate (`gaps`) are
  not measured yet. A report signed in the last moment before a power cut can still be lost.
- Reports waiting for Wi-Fi are kept in RAM only: lost on a reboot. The copy for the phone is safe in flash.
- Beacons have laptop tests only. Signing a batch every 10 s runs in the IMU loop, and its time on the chip is not
  measured yet.
- Stored reports contain positions and are not encrypted in flash.
- The new partition table must be flashed with the app (`idf.py flash` does it). With the old table the ECU prints
  `RAM ONLY` at start and works as before. The device key and the IMU calibration are kept.
- Detector thresholds are first guesses from simulated drives; real drives are needed to tune them.
- The BLE link has no pairing or owner check yet (as in T-016).
