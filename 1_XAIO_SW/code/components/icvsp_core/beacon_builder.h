#pragma once
#include <cstddef>
#include <cstdint>

#include "types.h"

namespace icvsp {

// Collects the car's positions into batches of up to ten points (backend-mobile-contract.md, "Beacon batches").
//
// The backend reads two neighbouring points with detector_on=true as "this car drove here and felt nothing", which is
// evidence against a hazard. So detector_on is true only if the detector worked during the whole time since the point
// before: a lost sample, a skipped point or a restart in between makes the next point false.
//
// Not sent: a car standing still, no trusted GNSS time or position, or a position too poor to place on a road.
class BeaconBuilder {
public:
    static constexpr size_t kMaxPoints = 10;
    static constexpr uint32_t kMinStepMs = 700;      // about one point a second, also with a faster receiver
    static constexpr uint32_t kMaxStepMs = 1500;     // longer: a position was missed
    static constexpr uint32_t kMaxWaitMs = 15000;    // a batch that does not fill (the car stopped) is sent after this
    static constexpr uint32_t kMaxImuGapMs = 100;    // the IMU driver restarts the detector after the same gap
    static constexpr float kMovingKmh = 3.0f;        // below this GNSS speed is mostly noise
    static constexpr float kMaxAccM = 30.0f;         // the engine cannot place a worse position (max_acc_m)
    static constexpr float kPassAccM = 12.0f;        // the engine's pass_radius_m: worse may be the next street

    BeaconBuilder(const char* device_id, uint32_t boot_id) : device_id_(device_id), boot_id_(boot_id) {}

    void on_imu(uint32_t t_ms);                      // every sample the detector used
    void detector_restarted() { working_ = false; }
    // Call once for every new GNSS position.
    void on_position(uint32_t now_ms, const GnssFix& fix, bool calibrated);
    bool ready(uint32_t now_ms) const;
    bool empty() const { return n_ == 0; }

    // Writes the "beacons" object into buf and starts the next batch. Returns the length, or 0 if there is no point or
    // buf is too small. utc_ms receives the time of the last point.
    size_t build(char* buf, size_t cap, char* msg_id, size_t msg_id_cap, int64_t& utc_ms);

private:
    struct Point {
        int64_t utc_ms;
        double lat, lon;
        float speed_mps, heading_deg;
        bool detector_on;
    };

    const char* device_id_;
    uint32_t boot_id_;
    uint32_t seq_ = 1;
    Point points_[kMaxPoints] = {};
    size_t n_ = 0;
    uint32_t first_ms_ = 0;         // device time of the first point in the batch
    bool working_ = false;          // the detector worked without a break since the last point
    bool have_position_ = false, have_imu_ = false;
    uint32_t last_position_ms_ = 0, last_imu_ms_ = 0;
};

}  // namespace icvsp
