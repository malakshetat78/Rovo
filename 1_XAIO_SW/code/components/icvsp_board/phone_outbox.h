#pragma once
#include <cstdint>

#include "beacon_ring.h"
#include "report_store.h"

namespace icvsp {

// Decides what the ECU sends to the phone next, one message at a time:
//   1. the oldest report the phone has not refused
//   2. after a pause, one report it did not accept before
//   3. the oldest beacon batch
// So positions never hold up a hazard, and one refused message never blocks the rest.
// Not thread safe: the caller locks it.
class PhoneOutbox {
public:
    PhoneOutbox(ReportStore& reports, BeaconRing& beacons, uint32_t retry_ms)
        : reports_(reports), beacons_(beacons), retry_ms_(retry_ms) {}

    // Copies the next message into out (ReportStore::kMaxLine bytes). False when there is nothing to send now.
    // Then call acked() or not_acked() before the next call.
    bool next(uint32_t now_ms, char* out);
    void acked();                      // the phone has saved the message: delete it
    void not_acked(uint32_t now_ms);   // keep it and send the others first

private:
    enum class Sending { Nothing, Report, RetriedReport, Beacon };

    ReportStore& reports_;
    BeaconRing& beacons_;
    uint32_t retry_ms_;
    Sending sending_ = Sending::Nothing;
    uint32_t id_ = 0;
    uint32_t report_refused_ms_ = 0, beacon_refused_ms_ = 0;
    bool retry_reports_now_ = false;   // the phone took a refused report: try the next one without a pause
    bool beacons_paused_ = false;
};

}  // namespace icvsp
